import AppKit
import Combine
import GoonjCore

/// Everything the popover shows. Lives on the main thread.
final class AppModel: ObservableObject {
    @Published private(set) var streaming = false
    @Published private(set) var phoneName: String?
    @Published private(set) var statusLine = "Starting…"
    @Published private(set) var delayMs: Int?
    @Published private(set) var lossPercent = 0.0
    @Published private(set) var gaps = 0
    /// Times the phone lost touch for a moment and picked the same stream up again.
    @Published private(set) var resumes = 0
    @Published private(set) var pairingCode: String
    @Published private(set) var addresses: [String] = []
    @Published private(set) var port: UInt16?
    @Published private(set) var pairedPhones: Int
    @Published var volume: Double = 1 {
        didSet { player.volume = Float(volume) }
    }
    @Published var muted = false {
        didSet { player.muted = muted }
    }

    let macName: String
    private let store: PairingStore
    private let receiver: Receiver
    private let player: AudioPlayer
    private var timer: Timer?
    /// Keeps macOS from napping the app (which delays its replies to the phone) at all times,
    /// and from sleeping the Mac while sound is streaming.
    private var awakeActivity: NSObjectProtocol?
    private var streamingActivity: NSObjectProtocol?

    init() {
        let name = Host.current().localizedName ?? "this Mac"
        let store = PairingStore()
        let receiver = Receiver(store: store, macName: name)
        self.macName = name
        self.store = store
        self.receiver = receiver
        self.player = AudioPlayer(buffer: receiver.buffer)
        self.pairingCode = store.code
        self.pairedPhones = store.trustedCount
        self.addresses = NetworkInfo.ipv4Addresses()

        awakeActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Answering the phone quickly")

        receiver.onEvent = { [weak self] event in self?.handle(event) }
        receiver.start()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func handle(_ event: Receiver.Event) {
        switch event {
        case .listening(let port):
            self.port = port
            if !streaming { statusLine = "Waiting for your phone" }
        case .listenerFailed(let message):
            statusLine = message
        case .sessionStarted(let phone, let sampleRate):
            streaming = true
            phoneName = phone
            statusLine = "Streaming"
            delayMs = nil
            resumes = 0
            pairedPhones = store.trustedCount
            player.start(sampleRate: sampleRate)
            beginStreamingActivity()
        case .sessionResumed(let count):
            resumes = count
            if !player.isRunning { player.start(sampleRate: player.sampleRate > 0 ? player.sampleRate : 48_000) }
        case .sessionEnded(let reason):
            streaming = false
            phoneName = nil
            delayMs = nil
            statusLine = reason
            player.stop()
            endStreamingActivity()
        }
    }

    private func beginStreamingActivity() {
        guard streamingActivity == nil else { return }
        streamingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .latencyCritical],
            reason: "Playing your phone's sound")
    }

    private func endStreamingActivity() {
        if let streamingActivity { ProcessInfo.processInfo.endActivity(streamingActivity) }
        streamingActivity = nil
    }

    private func refresh() {
        receiver.snapshot { [weak self] s in
            guard let self else { return }
            guard s.streaming, let b = s.buffer else { return }
            if b.playing {
                let network = (s.rttMs ?? 0) / 2
                self.delayMs = Int((network + b.depthMs + self.player.outputLatencyMs).rounded())
            } else {
                self.delayMs = nil
            }
            self.lossPercent = s.lossPercent
            self.resumes = s.resumes
            self.gaps = b.underruns + b.concealedFrames / 120
        }
    }

    // MARK: Actions

    func disconnect() {
        receiver.disconnect()
    }

    func makeNewCode() {
        store.newCode()
        pairingCode = store.code
    }

    func forgetPhones() {
        store.forgetAll()
        pairedPhones = 0
    }

    func refreshAddresses() {
        addresses = NetworkInfo.ipv4Addresses()
    }

    func quit() {
        receiver.disconnect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
    }
}
