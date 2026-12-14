import XCTest
@testable import GoonjCore

/// The golden bytes come from docs/protocol.md. The Android tests check the same bytes,
/// so the two apps can't drift apart.
final class ProtocolTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        var data = Data()
        var index = s.startIndex
        while index < s.endIndex {
            let next = s.index(index, offsetBy: 2)
            data.append(UInt8(s[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    let helloHex = "474A010101000102030405060708090A0B0C0D0E0F12D50000BB800207537061726B2038"
    let audioHex = "474A010401020304000000050000000100000002000200010100FFFF000100FFFF7F0080"
    let pongHex = "474A0106010203040102030405060708"
    let welcomeHex = "474A0102A1B2C3D4074D6163426F6F6B"
    let pingHex = "474A0105010203040102030405060708"
    let deniedHex = "474A010302"
    let byeHex = "474A010701020304"

    func testParsesHelloFromThePhone() {
        let expected = Hello(probe: true, deviceId: Data((0..<16).map { UInt8($0) }), code: 4821,
                             sampleRate: 48_000, channels: 2, name: "Spark 8")
        XCTAssertEqual(Message.parse(hex(helloHex)), .hello(expected))
        XCTAssertEqual(Message.hello(expected).encoded(), hex(helloHex))
    }

    func testParsesAudioAndFindsTheSamples() {
        let data = hex(audioHex)
        guard case .audio(let h)? = Message.parse(data) else { return XCTFail("not audio") }
        XCTAssertEqual(h, AudioHeader(session: 0x0102_0304, seq: 5, pos: 0x1_0000_0002, frames: 2, prevFrames: 1))
        let samples = data.withUnsafeBytes { raw -> [Int16] in
            (0..<6).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: h.currentOffset + $0 * 2, as: Int16.self)) }
        }
        XCTAssertEqual(samples, [1, -1, 256, -256, 32767, -32768])
        XCTAssertEqual(h.backupOffset, 32)
        XCTAssertEqual(h.packetSize, data.count)
    }

    func testRejectsAudioShorterThanItsHeaderSays() {
        XCTAssertNil(Message.parse(hex(audioHex).dropLast(1)))
    }

    func testParsesPong() {
        XCTAssertEqual(Message.parse(hex(pongHex)), .pong(session: 0x0102_0304, time: 0x0102_0304_0506_0708))
    }

    func testEncodesWhatTheMacSends() {
        XCTAssertEqual(Message.welcome(session: 0xA1B2_C3D4, name: "MacBook").encoded(), hex(welcomeHex))
        XCTAssertEqual(Message.ping(session: 0x0102_0304, time: 0x0102_0304_0506_0708).encoded(), hex(pingHex))
        XCTAssertEqual(Message.denied(.wrongCode).encoded(), hex(deniedHex))
        XCTAssertEqual(Message.bye(session: 0x0102_0304).encoded(), hex(byeHex))
    }

    func testRoundTripsEveryMessage() {
        let messages: [Message] = [
            .welcome(session: 7, name: "Café’s MacBook Pro"),
            .denied(.needCode),
            .ping(session: 1, time: 2),
            .bye(session: 9),
        ]
        for m in messages { XCTAssertEqual(Message.parse(m.encoded()), m) }
    }

    func testParsesFromADataSlice() {
        // Data from the network can be a slice whose indices don't start at 0.
        let padded = hex("FFFF" + byeHex)
        XCTAssertEqual(Message.parse(padded.dropFirst(2)), .bye(session: 0x0102_0304))
    }

    func testRejectsJunk() {
        XCTAssertNil(Message.parse(Data()))
        XCTAssertNil(Message.parse(hex("474A")))
        XCTAssertNil(Message.parse(hex("474A0207")))      // wrong version
        XCTAssertNil(Message.parse(hex("00000107")))      // wrong magic
        XCTAssertNil(Message.parse(hex("474A0163")))      // unknown type
    }

    func testNamesAreCutWithoutSplittingCharacters() {
        let long = String(repeating: "é", count: 40)   // 2 bytes each
        let bytes = Wire.utf8Prefix(long)
        XCTAssertEqual(bytes.count, 64)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), String(repeating: "é", count: 32))
    }
}
