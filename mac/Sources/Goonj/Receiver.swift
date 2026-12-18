import Foundation
import Network
import GoonjCore

/// Listens for the phone on UDP, answers HELLOs, checks pairing, and feeds audio into the
/// jitter buffer. All state lives on one serial queue; the UI hears about changes on main.
final class Receiver {
    enum Event {
        case listening(port: UInt16)
        case listenerFailed(String)
        case sessionStarted(phone: String, sampleRate: Double)
        case sessionResumed(count: Int)
        case sessionEnded(reason: String)
    }

    struct Snapshot {
        var streaming = false
        var phoneName: String?
        var rttMs: Double?
        var lossPercent = 0.0
        var resumes = 0
        var buffer: JitterBuffer.Stats?
    }

    let buffer = JitterBuffer()
    /// Always called on the main thread.
    var onEvent: ((Event) -> Void)?

    private let store: PairingStore
    private let macName: String
    private let queue = DispatchQueue(label: "app.goonj.network", qos: .userInteractive)
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var lastHeard: [ObjectIdentifier: UInt64] = [:]
    private var timer: DispatchSourceTimer?

    private var active: NWConnection?
    private var activeDevice: Data?
    private var session: UInt32 = 0
    private var phoneName: String?
    /// Last time anything came from the phone in this session: audio, a PONG or a HELLO.
    private var lastHeardFromPhone: UInt64 = 0
    private var resumes = 0
    private var rtt: Double?
    /// The port the listener got. After a network change it restarts on the same port,
    /// because the phone keeps sending there.
    private var boundPort: UInt16?

    // Packet loss over the last few seconds, from sequence numbers.
    private var windowFirstSeq: UInt32?
    private var windowLastSeq: UInt32 = 0
    private var windowReceived = 0
    private var windowStartedAt: UInt64 = 0
    private var lossPercent = 0.0

    init(store: PairingStore, macName: String) {
        self.store = store
        self.macName = macName
    }

    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }

    // MARK: Listening

    func start() {
        queue.async {
            self.startListener(port: Wire.port)
            self.startTimer()
        }
    }

    private func startListener(port: UInt16?) {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVoice
        do {
            let newListener: NWListener
            if let port, let fixed = NWEndpoint.Port(rawValue: port) {
                newListener = try NWListener(using: params, on: fixed)
            } else {
                newListener = try NWListener(using: params)
            }
            newListener.service = NWListener.Service(name: nil, type: Wire.serviceType)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let ready = newListener?.port?.rawValue ?? 0
                    if ready != 0 { self.boundPort = ready }
                    self.emit(.listening(port: ready))
                case .failed(let error):
                    newListener?.cancel()
                    if self.listener === newListener { self.listener = nil }
                    var portTaken = false
                    if case .posix(let code) = error, code == .EADDRINUSE { portTaken = true }
                    if portTaken && self.boundPort == nil && port != nil {
                        // Port 47390 belongs to another app: take any free port; Bonjour tells the phone which.
                        self.queue.asyncAfter(deadline: .now() + 0.3) { self.startListener(port: nil) }
                    } else {
                        // Usually the Mac's Wi-Fi reconnected. Listen again on the same port.
                        self.emit(.listenerFailed("Network changed. Reconnecting…"))
                        self.queue.asyncAfter(deadline: .now() + 1) {
                            if self.listener == nil { self.startListener(port: self.boundPort ?? port) }
                        }
                    }
                case .waiting(let error):
                    self.emit(.listenerFailed("Waiting for the network: \(error.localizedDescription)"))
                default:
                    break
                }
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            if port != nil && boundPort == nil {
                startListener(port: nil)
            } else {
                emit(.listenerFailed(error.localizedDescription))
                queue.asyncAfter(deadline: .now() + 2) {
                    if self.listener == nil { self.startListener(port: self.boundPort ?? port) }
                }
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        lastHeard[id] = Receiver.now
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                self.forget(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection else { return }
            if let data, !data.isEmpty {
                self.lastHeard[ObjectIdentifier(connection)] = Receiver.now
                self.handle(data, from: connection)
            }
            if error == nil {
                self.receive(on: connection)
            } else {
                connection.cancel()
            }
        }
    }

    private func forget(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = nil
        lastHeard[id] = nil
    }

    private func send(_ message: Message, to connection: NWConnection) {
        connection.send(content: message.encoded(), completion: .idempotent)
    }

    // MARK: Messages

    private func handle(_ data: Data, from connection: NWConnection) {
        guard let message = Message.parse(data) else { return }
        switch message {
        case .hello(let hello):
            handleHello(hello, from: connection)
        case .audio(let header):
            handleAudio(header, data: data, from: connection)
        case .pong(let s, let time):
            guard s == session, session != 0 else { return }
            lastHeardFromPhone = Receiver.now
            if active !== connection { active = connection }
            let sample = Double(Receiver.now &- time) / 1_000_000
            rtt = rtt.map { $0 * 0.8 + sample * 0.2 } ?? sample
        case .bye(let s):
            if s == session, session != 0 { endSession(reason: "Your phone stopped streaming.", tellPhone: false) }
        case .welcome, .denied, .ping:
            break
        }
    }

    private func handleHello(_ hello: Hello, from connection: NWConnection) {
        guard hello.channels == 2, (8_000...192_000).contains(hello.sampleRate) else {
            send(.denied(.unsupported), to: connection)
            return
        }
        if let code = hello.code {
            guard store.matches(code) else {
                send(.denied(.wrongCode), to: connection)
                return
            }
            store.trust(hello.deviceId)
        } else if !store.isTrusted(hello.deviceId) {
            send(.denied(.needCode), to: connection)
            return
        }

        if hello.probe {
            send(.welcome(session: 0, name: macName), to: connection)
            return
        }

        // The phone streaming now lost our pings for a moment and said hello again:
        // carry on with the same session and keep what is buffered, so nothing is cut.
        if SessionRules.helloResumes(hello, activeDevice: activeDevice, session: session, sampleRate: buffer.sampleRate) {
            active = connection
            lastHeardFromPhone = Receiver.now
            resumes += 1
            send(.welcome(session: session, name: macName), to: connection)
            emit(.sessionResumed(count: resumes))
            return
        }

        // A new session replaces whatever was playing. Another phone gets a BYE.
        if let old = active, old !== connection, activeDevice != hello.deviceId, session != 0 {
            send(.bye(session: session), to: old)
        }
        session = UInt32.random(in: 1...UInt32.max)
        active = connection
        activeDevice = hello.deviceId
        phoneName = hello.name.isEmpty ? "Your phone" : hello.name
        lastHeardFromPhone = Receiver.now
        resumes = 0
        rtt = nil
        resetLossWindow()
        lossPercent = 0
        buffer.reset(sampleRate: Double(hello.sampleRate))
        send(.welcome(session: session, name: macName), to: connection)
        emit(.sessionStarted(phone: phoneName ?? "Your phone", sampleRate: Double(hello.sampleRate)))
    }

    private func handleAudio(_ header: AudioHeader, data: Data, from connection: NWConnection) {
        guard session != 0, header.session == session else { return }
        if active !== connection {
            // Same session from a new address: the phone changed networks. Follow it.
            active = connection
        }
        lastHeardFromPhone = Receiver.now
        countForLoss(header.seq)

        let pos = Int64(truncatingIfNeeded: header.pos)
        data.withUnsafeBytes { raw in
            let current = UnsafeRawBufferPointer(rebasing: raw[header.currentOffset..<header.backupOffset])
            buffer.write(pos: pos, frames: header.frames, pcm: current, isBackup: false)
            if header.prevFrames > 0 {
                let backup = UnsafeRawBufferPointer(rebasing: raw[header.backupOffset..<header.packetSize])
                buffer.write(pos: pos - Int64(header.prevFrames), frames: header.prevFrames, pcm: backup, isBackup: true)
            }
        }
    }

    private func resetLossWindow() {
        windowFirstSeq = nil
        windowReceived = 0
        windowStartedAt = Receiver.now
    }

    private func countForLoss(_ seq: UInt32) {
        if windowFirstSeq == nil {
            windowFirstSeq = seq
            windowLastSeq = seq
        }
        windowReceived += 1
        if seq &- windowLastSeq < 0x8000_0000 { windowLastSeq = seq }
        if Receiver.now &- windowStartedAt > 3_000_000_000, let first = windowFirstSeq {
            let expected = Int(windowLastSeq &- first) + 1
            if expected > 0 {
                lossPercent = max(0, Double(expected - windowReceived) / Double(expected) * 100)
            }
            resetLossWindow()
        }
    }

    private func endSession(reason: String, tellPhone: Bool) {
        if tellPhone, let active, session != 0 {
            send(.bye(session: session), to: active)
        }
        session = 0
        active = nil
        activeDevice = nil
        phoneName = nil
        rtt = nil
        buffer.reset(sampleRate: buffer.sampleRate)
        emit(.sessionEnded(reason: reason))
    }

    // MARK: Timer: pings, timeouts, tidying

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let now = Receiver.now
        if let active, session != 0 {
            send(.ping(session: session, time: now), to: active)
            if SessionRules.phoneIsGone(lastHeard: lastHeardFromPhone, now: now) {
                endSession(reason: "Lost your phone for 15 seconds. Check that it's on the same Wi-Fi.", tellPhone: false)
            }
        }
        for (id, heard) in lastHeard where now &- heard > 30_000_000_000 {
            if let connection = connections[id], connection !== active {
                connection.cancel()
                connections[id] = nil
                lastHeard[id] = nil
            }
        }
    }

    // MARK: Called from the UI

    func disconnect() {
        queue.async {
            if self.session != 0 { self.endSession(reason: "Disconnected.", tellPhone: true) }
        }
    }

    func snapshot(_ completion: @escaping (Snapshot) -> Void) {
        queue.async {
            var s = Snapshot()
            s.streaming = self.session != 0
            s.phoneName = self.phoneName
            s.rttMs = self.rtt
            s.lossPercent = self.lossPercent
            s.resumes = self.resumes
            s.buffer = self.session != 0 ? self.buffer.stats() : nil
            DispatchQueue.main.async { completion(s) }
        }
    }
}
