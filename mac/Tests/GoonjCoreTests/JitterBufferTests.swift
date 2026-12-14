import XCTest
@testable import GoonjCore

/// Plays a simulated phone stream through the jitter buffer: 2.5 ms slices (each packet also
/// carries the slice before it) and 128-frame reads, like the Mac's audio thread.
final class StreamSim {
    let buffer: JitterBuffer
    let rate = 48_000.0
    let slice = 120
    let block = 128
    private(set) var output: [Float] = []
    private var sent = 0
    private var readerFrames = 0.0
    private var held: [Int] = []

    init(mode: JitterBuffer.Mode, driftCorrection: Bool = true) {
        buffer = JitterBuffer(sampleRate: 48_000, mode: mode)
        buffer.driftCorrection = driftCorrection
    }

    static func value(_ p: Int64) -> Int16 {
        Int16((p * 37) % 20_000 - 10_000)
    }

    private func deliver(pos: Int64, frames: Int, backup: Bool) {
        var bytes = [UInt8]()
        bytes.reserveCapacity(frames * 4)
        for i in 0..<frames {
            let v = StreamSim.value(pos + Int64(i))
            let l = UInt16(bitPattern: v)
            let r = UInt16(bitPattern: -v)
            bytes += [UInt8(l & 0xFF), UInt8(l >> 8), UInt8(r & 0xFF), UInt8(r >> 8)]
        }
        bytes.withUnsafeBytes { raw in
            buffer.write(pos: pos, frames: frames, pcm: raw, isBackup: backup)
        }
    }

    private func send(_ index: Int) {
        let pos = Int64(index * slice)
        deliver(pos: pos, frames: slice, backup: false)
        if index > 0 { deliver(pos: pos - Int64(slice), frames: slice, backup: true) }
    }

    /// Runs for `seconds` of Mac time. `speed` > 1 means the phone's clock runs fast.
    /// Packets made inside `hold` (seconds) arrive together at its end; `drop` loses packets.
    func run(seconds: Double, speed: Double = 1, hold: ClosedRange<Double>? = nil, drop: (Int) -> Bool = { _ in false }) {
        let end = readerFrames + seconds * rate
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        while readerFrames < end {
            let now = readerFrames
            while Double((sent + 1) * slice) / speed <= now {
                let index = sent
                sent += 1
                let producedAt = Double((index + 1) * slice) / speed / rate
                if drop(index) { continue }
                if let hold, hold.contains(producedAt) {
                    held.append(index)
                    continue
                }
                send(index)
            }
            if let hold, now / rate >= hold.upperBound, !held.isEmpty {
                for index in held { send(index) }
                held.removeAll()
            }
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    buffer.read(left: l.baseAddress!, right: r.baseAddress!, frames: block)
                }
            }
            output += left
            readerFrames += Double(block)
        }
    }

    /// Counts output frames that differ from the phone's frames, from the first sound on.
    func mismatches(ignoring skipped: Range<Int64> = 0..<0) -> Int {
        guard let start = output.firstIndex(where: { $0 != 0 }) else { return Int.max }
        var bad = 0
        for p in 0..<(output.count - start) where !skipped.contains(Int64(p)) {
            if output[start + p] != Float(StreamSim.value(Int64(p))) / 32768 { bad += 1 }
        }
        return bad
    }
}

final class JitterBufferTests: XCTestCase {
    func testSteadyStreamPlaysEveryFrameExactly() {
        let sim = StreamSim(mode: .smooth, driftCorrection: false)
        sim.run(seconds: 2)
        let s = sim.buffer.stats()
        XCTAssertEqual(sim.mismatches(), 0)
        XCTAssertEqual(s.concealedFrames, 0)
        XCTAssertEqual(s.underruns, 0)
        XCTAssertTrue(s.playing)
        XCTAssertEqual(s.depthMs, 80, accuracy: 8)
    }

    func testBackupCopyCoversASingleLostPacket() {
        let sim = StreamSim(mode: .smooth, driftCorrection: false)
        sim.run(seconds: 2, drop: { $0 % 10 == 5 })
        XCTAssertEqual(sim.mismatches(), 0)
        XCTAssertEqual(sim.buffer.stats().concealedFrames, 0)
    }

    func testTwoLostPacketsInARowAreFadedThenPlayResumes() {
        let sim = StreamSim(mode: .smooth, driftCorrection: false)
        sim.run(seconds: 2, drop: { $0 == 100 || $0 == 101 })
        // Slice 100 is gone (its backup rode in packet 101); slice 101 comes back from packet 102.
        XCTAssertEqual(sim.buffer.stats().concealedFrames, 120)
        XCTAssertEqual(sim.mismatches(ignoring: 12_000..<12_120), 0)
    }

    func testOutOfOrderPacketsLandInPlace() {
        let sim = StreamSim(mode: .smooth, driftCorrection: false)
        sim.run(seconds: 2, hold: 0.5...0.52)
        XCTAssertEqual(sim.mismatches(), 0)
        XCTAssertEqual(sim.buffer.stats().concealedFrames, 0)
    }

    func testLateAudioRaisesTheBalancedTarget() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 3, hold: 1.0...1.06)
        let s = sim.buffer.stats()
        XCTAssertGreaterThanOrEqual(s.underruns, 1)
        XCTAssertGreaterThan(s.targetMs, 30)
        sim.run(seconds: 3)
        XCTAssertTrue(sim.buffer.stats().playing)
    }

    func testABigBurstOfOldAudioSkipsAhead() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 1)
        sim.run(seconds: 4, hold: 1.5...2.0)
        let s = sim.buffer.stats()
        XCTAssertGreaterThanOrEqual(s.skips, 1)
        XCTAssertTrue(s.playing)
        XCTAssertLessThan(s.depthMs, s.targetMs + 10)
    }

    func testALongOutageStartsFresh() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 1)
        sim.run(seconds: 5, drop: { $0 >= 600 && $0 < 1_400 })
        let s = sim.buffer.stats()
        XCTAssertGreaterThanOrEqual(s.skips, 1)
        XCTAssertTrue(s.playing)
        XCTAssertLessThan(s.depthMs, s.targetMs + 10)
    }

    func testFastPhoneClockDoesNotMakeTheDelayCreep() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 60, speed: 1.0005)
        let s = sim.buffer.stats()
        XCTAssertEqual(s.underruns, 0)
        XCTAssertEqual(s.skips, 0)
        XCTAssertTrue(s.playing)
        XCTAssertEqual(s.depthMs, s.targetMs, accuracy: 8)
    }

    func testSlowPhoneClockDoesNotRunDry() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 60, speed: 0.9995)
        let s = sim.buffer.stats()
        XCTAssertEqual(s.underruns, 0)
        XCTAssertEqual(s.skips, 0)
        XCTAssertTrue(s.playing)
        XCTAssertEqual(s.depthMs, s.targetMs, accuracy: 8)
    }

    func testLowestModeHoldsAShortBuffer() {
        let sim = StreamSim(mode: .lowest)
        sim.run(seconds: 5)
        let s = sim.buffer.stats()
        XCTAssertEqual(s.underruns, 0)
        XCTAssertTrue(s.playing)
        XCTAssertLessThan(s.depthMs, 20)
    }

    func testResetEmptiesTheBuffer() {
        let sim = StreamSim(mode: .balanced)
        sim.run(seconds: 1)
        sim.buffer.reset(sampleRate: 44_100)
        let s = sim.buffer.stats()
        XCTAssertFalse(s.playing)
        XCTAssertEqual(s.underruns, 0)
        XCTAssertEqual(sim.buffer.sampleRate, 44_100)
    }
}
