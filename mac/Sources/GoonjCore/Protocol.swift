import Foundation

/// Constants of the Goonj wire protocol. See docs/protocol.md.
public enum Wire {
    public static let port: UInt16 = 47390
    public static let serviceType = "_goonj._udp"
    public static let version: UInt8 = 1
    public static let noCode: UInt16 = 0xFFFF
    public static let audioHeaderSize = 24
    public static let bytesPerFrame = 4          // 16-bit stereo
    public static let maxNameBytes = 64

    public enum Kind: UInt8 {
        case hello = 1, welcome, denied, audio, ping, pong, bye
    }

    public enum DenyReason: UInt8 {
        case needCode = 1, wrongCode = 2, unsupported = 3
    }
}

public struct Hello: Equatable {
    public var probe: Bool
    public var deviceId: Data
    public var code: UInt16?
    public var sampleRate: UInt32
    public var channels: UInt8
    public var name: String

    public init(probe: Bool, deviceId: Data, code: UInt16?, sampleRate: UInt32, channels: UInt8, name: String) {
        self.probe = probe
        self.deviceId = deviceId
        self.code = code
        self.sampleRate = sampleRate
        self.channels = channels
        self.name = name
    }
}

public struct AudioHeader: Equatable {
    public var session: UInt32
    public var seq: UInt32
    public var pos: UInt64
    public var frames: Int
    public var prevFrames: Int

    public init(session: UInt32, seq: UInt32, pos: UInt64, frames: Int, prevFrames: Int) {
        self.session = session
        self.seq = seq
        self.pos = pos
        self.frames = frames
        self.prevFrames = prevFrames
    }

    /// Byte offset of this slice's samples in the packet.
    public var currentOffset: Int { Wire.audioHeaderSize }
    /// Byte offset of the backup copy of the previous slice.
    public var backupOffset: Int { Wire.audioHeaderSize + frames * Wire.bytesPerFrame }
    public var packetSize: Int { Wire.audioHeaderSize + (frames + prevFrames) * Wire.bytesPerFrame }
}

public enum Message: Equatable {
    case hello(Hello)
    case welcome(session: UInt32, name: String)
    case denied(Wire.DenyReason)
    case audio(AudioHeader)
    case ping(session: UInt32, time: UInt64)
    case pong(session: UInt32, time: UInt64)
    case bye(session: UInt32)
}

// MARK: - Parsing

private struct ByteReader {
    let bytes: [UInt8]
    var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - index }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { index += 1 }
        return bytes[index]
    }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { index += 2 }
        return UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        var value: UInt32 = 0
        for k in 0..<4 { value = value << 8 | UInt32(bytes[index + k]) }
        index += 4
        return value
    }

    mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        var value: UInt64 = 0
        for k in 0..<8 { value = value << 8 | UInt64(bytes[index + k]) }
        index += 8
        return value
    }

    mutating func take(_ count: Int) -> [UInt8]? {
        guard count >= 0, remaining >= count else { return nil }
        defer { index += count }
        return Array(bytes[index..<(index + count)])
    }
}

public extension Message {
    /// Parses one datagram. For AUDIO only the header is parsed; the samples stay in `data`
    /// at `AudioHeader.currentOffset` and `AudioHeader.backupOffset`.
    static func parse(_ data: Data) -> Message? {
        guard data.count >= 4 else { return nil }
        let isAudio = data[data.startIndex + 3] == Wire.Kind.audio.rawValue
        // Copy at most what the header needs; audio samples are read in place later.
        let headBytes = isAudio ? [UInt8](data.prefix(Wire.audioHeaderSize)) : [UInt8](data.prefix(512))
        var r = ByteReader(headBytes)
        guard r.u8() == 0x47, r.u8() == 0x4A, r.u8() == Wire.version,
              let rawKind = r.u8(), let kind = Wire.Kind(rawValue: rawKind) else { return nil }

        switch kind {
        case .hello:
            guard let flags = r.u8(), let id = r.take(16), let code = r.u16(),
                  let rate = r.u32(), let channels = r.u8(), let nameLength = r.u8(),
                  let nameBytes = r.take(Int(nameLength)) else { return nil }
            return .hello(Hello(probe: flags & 1 == 1,
                                deviceId: Data(id),
                                code: code == Wire.noCode ? nil : code,
                                sampleRate: rate,
                                channels: channels,
                                name: String(decoding: nameBytes, as: UTF8.self)))
        case .welcome:
            guard let session = r.u32(), let nameLength = r.u8(),
                  let nameBytes = r.take(Int(nameLength)) else { return nil }
            return .welcome(session: session, name: String(decoding: nameBytes, as: UTF8.self))
        case .denied:
            guard let raw = r.u8(), let reason = Wire.DenyReason(rawValue: raw) else { return nil }
            return .denied(reason)
        case .audio:
            guard let session = r.u32(), let seq = r.u32(), let pos = r.u64(),
                  let frames = r.u16(), let prevFrames = r.u16() else { return nil }
            let header = AudioHeader(session: session, seq: seq, pos: pos,
                                     frames: Int(frames), prevFrames: Int(prevFrames))
            guard header.frames > 0, data.count >= header.packetSize else { return nil }
            return .audio(header)
        case .ping:
            guard let session = r.u32(), let time = r.u64() else { return nil }
            return .ping(session: session, time: time)
        case .pong:
            guard let session = r.u32(), let time = r.u64() else { return nil }
            return .pong(session: session, time: time)
        case .bye:
            guard let session = r.u32() else { return nil }
            return .bye(session: session)
        }
    }
}

// MARK: - Encoding

private struct ByteWriter {
    var bytes: [UInt8] = []

    init(kind: Wire.Kind) {
        bytes = [0x47, 0x4A, Wire.version, kind.rawValue]
    }

    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) { bytes += [UInt8(v >> 8), UInt8(v & 0xFF)] }
    mutating func u32(_ v: UInt32) { for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((v >> UInt32(shift)) & 0xFF)) } }
    mutating func u64(_ v: UInt64) { for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8((v >> UInt64(shift)) & 0xFF)) } }
    mutating func name(_ s: String) {
        let b = Wire.utf8Prefix(s)
        u8(UInt8(b.count))
        bytes += b
    }
}

public extension Wire {
    /// UTF-8 bytes of `s`, cut to at most 64 bytes without splitting a character.
    static func utf8Prefix(_ s: String, max: Int = Wire.maxNameBytes) -> [UInt8] {
        var out: [UInt8] = []
        for ch in s {
            let b = Array(String(ch).utf8)
            if out.count + b.count > max { break }
            out += b
        }
        return out
    }
}

public extension Message {
    /// Encodes the message. AUDIO encodes the header only; tests and tools add samples.
    func encoded() -> Data {
        switch self {
        case .hello(let h):
            var w = ByteWriter(kind: .hello)
            w.u8(h.probe ? 1 : 0)
            var id = [UInt8](h.deviceId.prefix(16))
            while id.count < 16 { id.append(0) }
            w.bytes += id
            w.u16(h.code ?? Wire.noCode)
            w.u32(h.sampleRate)
            w.u8(h.channels)
            w.name(h.name)
            return Data(w.bytes)
        case .welcome(let session, let name):
            var w = ByteWriter(kind: .welcome)
            w.u32(session)
            w.name(name)
            return Data(w.bytes)
        case .denied(let reason):
            var w = ByteWriter(kind: .denied)
            w.u8(reason.rawValue)
            return Data(w.bytes)
        case .audio(let a):
            var w = ByteWriter(kind: .audio)
            w.u32(a.session)
            w.u32(a.seq)
            w.u64(a.pos)
            w.u16(UInt16(a.frames))
            w.u16(UInt16(a.prevFrames))
            return Data(w.bytes)
        case .ping(let session, let time):
            var w = ByteWriter(kind: .ping)
            w.u32(session)
            w.u64(time)
            return Data(w.bytes)
        case .pong(let session, let time):
            var w = ByteWriter(kind: .pong)
            w.u32(session)
            w.u64(time)
            return Data(w.bytes)
        case .bye(let session):
            var w = ByteWriter(kind: .bye)
            w.u32(session)
            return Data(w.bytes)
        }
    }
}
