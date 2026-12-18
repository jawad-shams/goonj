import XCTest
@testable import GoonjCore

final class SessionRulesTests: XCTestCase {
    private let phone = Data(repeating: 7, count: 16)
    private let otherPhone = Data(repeating: 9, count: 16)

    private func hello(_ id: Data, probe: Bool = false, rate: UInt32 = 48_000) -> Hello {
        Hello(probe: probe, deviceId: id, code: nil, sampleRate: rate, channels: 2, name: "Phone")
    }

    func testTheSamePhoneSayingHelloAgainResumesItsSession() {
        XCTAssertTrue(SessionRules.helloResumes(hello(phone), activeDevice: phone, session: 42, sampleRate: 48_000))
    }

    func testAnotherPhoneStartsANewSession() {
        XCTAssertFalse(SessionRules.helloResumes(hello(otherPhone), activeDevice: phone, session: 42, sampleRate: 48_000))
    }

    func testAPairingCheckNeverTouchesTheSession() {
        XCTAssertFalse(SessionRules.helloResumes(hello(phone, probe: true), activeDevice: phone, session: 42, sampleRate: 48_000))
    }

    func testNothingToResumeWithoutASession() {
        XCTAssertFalse(SessionRules.helloResumes(hello(phone), activeDevice: nil, session: 0, sampleRate: 48_000))
    }

    func testANewSampleRateStartsOver() {
        XCTAssertFalse(SessionRules.helloResumes(hello(phone, rate: 44_100), activeDevice: phone, session: 42, sampleRate: 48_000))
    }

    func testThePhoneIsGoneOnlyAfterFifteenSecondsOfSilence() {
        let start: UInt64 = 1_000_000_000_000
        XCTAssertFalse(SessionRules.phoneIsGone(lastHeard: start, now: start + 6_000_000_000))
        XCTAssertFalse(SessionRules.phoneIsGone(lastHeard: start, now: start + 14_900_000_000))
        XCTAssertTrue(SessionRules.phoneIsGone(lastHeard: start, now: start + 15_100_000_000))
    }
}
