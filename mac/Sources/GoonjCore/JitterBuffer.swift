import Foundation
import os

/// A tiny lock for the audio thread: os_unfair_lock never allocates and is held only briefly.
final class UnfairLock {
    private let pointer: os_unfair_lock_t

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }
}

/// Holds incoming audio until the speakers need it.
///
/// Every slice carries its position (frame index) from the phone, so slices land in the right
/// place whatever order they arrive in. The play head starts once `target` frames are buffered,
/// then runs at the Mac's clock. A missing frame fades out instead of clicking. If the phone's
/// clock is a little faster or slower than the Mac's, the play head speeds up or slows down by
/// at most 0.2 % (inaudible) so the delay stays at the target instead of creeping.
///
/// In `.balanced` mode the target adapts: it grows when audio arrives too late and slowly
/// shrinks while every packet keeps arriving with time to spare.
public final class JitterBuffer {
    public enum Mode: String, CaseIterable {
        case lowest, balanced, smooth

        /// (minimum, starting, maximum) buffer in milliseconds.
        var range: (min: Double, start: Double, max: Double) {
            switch self {
            case .lowest: return (15, 15, 15)
            case .balanced: return (12, 30, 120)
            case .smooth: return (80, 80, 80)
            }
        }
    }

    public struct Stats: Equatable {
        public var playing: Bool
        public var depthMs: Double
        public var targetMs: Double
        public var underruns: Int
        public var concealedFrames: Int
        public var lateFrames: Int
        public var skips: Int
    }

    public static let capacity = 1 << 17                       // frames, ~2.7 s at 48 kHz
    private static let mask = Int64(capacity - 1)

    private let samples: UnsafeMutablePointer<Int16>           // interleaved L, R
    private let slots: UnsafeMutablePointer<Int64>             // position held by each slot
    private let lock = UnfairLock()

    /// Off only in tests that need bit-exact output.
    public var driftCorrection = true

    public private(set) var sampleRate: Double = 48_000
    public private(set) var mode: Mode = .balanced

    private var target = 0.0                                    // frames
    private var started = false
    private var playing = false
    private var readPos = 0.0                                   // fractional frame position
    private var writeHigh: Int64 = 0                            // one past the newest frame
    private var smoothedDepth = 0.0
    private var lastL: Float = 0
    private var lastR: Float = 0

    private var rendered: Int64 = 0
    private var windowStart: Int64 = 0
    private var windowMinMargin = Double.infinity
    private var lastTrouble: Int64 = -1_000_000_000

    private var underruns = 0
    private var concealed = 0
    private var late = 0
    private var skips = 0

    public init(sampleRate: Double = 48_000, mode: Mode = .balanced) {
        let s = UnsafeMutablePointer<Int16>.allocate(capacity: JitterBuffer.capacity * 2)
        s.initialize(repeating: 0, count: JitterBuffer.capacity * 2)
        let p = UnsafeMutablePointer<Int64>.allocate(capacity: JitterBuffer.capacity)
        p.initialize(repeating: -1, count: JitterBuffer.capacity)
        samples = s
        slots = p
        reset(sampleRate: sampleRate, mode: mode)
    }

    deinit {
        samples.deallocate()
        slots.deallocate()
    }

    private func ms(_ value: Double) -> Double { value * sampleRate / 1000 }

    /// Empties the buffer for a new stream.
    public func reset(sampleRate: Double, mode: Mode? = nil) {
        lock.lock()
        defer { lock.unlock() }
        self.sampleRate = sampleRate
        if let mode { self.mode = mode }
        target = ms(self.mode.range.start)
        slots.initialize(repeating: -1, count: JitterBuffer.capacity)
        restartLocked()
        rendered = 0
        windowStart = 0
        windowMinMargin = .infinity
        lastTrouble = -1_000_000_000
        underruns = 0
        concealed = 0
        late = 0
        skips = 0
    }

    /// Changes the delay mode without dropping the stream.
    public func setMode(_ newMode: Mode) {
        lock.lock()
        defer { lock.unlock() }
        mode = newMode
        let r = newMode.range
        target = min(max(target, ms(r.min)), ms(r.max))
        if newMode != .balanced { target = ms(r.start) }
    }

    private func restartLocked() {
        started = false
        playing = false
        readPos = 0
        writeHigh = 0
        smoothedDepth = 0
    }

    /// Stores one slice. `pcm` holds `frames` interleaved 16-bit little-endian stereo frames.
    /// `isBackup` marks the copy of an older slice that rides along in the next packet.
    public func write(pos: Int64, frames: Int, pcm: UnsafeRawBufferPointer, isBackup: Bool = false) {
        guard frames > 0, pcm.count >= frames * 4 else { return }
        lock.lock()
        defer { lock.unlock() }

        if !started {
            if isBackup { return }
            started = true
            readPos = Double(pos)
            writeHigh = pos
        }

        // The phone's position jumped far from ours (long Wi-Fi outage): start over from here.
        if !isBackup {
            let head = Int64(readPos.rounded(.down))
            if pos > head + Int64(sampleRate) || pos + Int64(frames) < head - Int64(sampleRate) {
                readPos = Double(pos)
                writeHigh = pos
                playing = false
                skips += 1
            }
        }

        if !isBackup && playing {
            let margin = Double(pos) - readPos
            if margin < windowMinMargin { windowMinMargin = margin }
            if margin < 0 {
                // Arrived after its turn. Grow the buffer, at most once per 100 ms of play.
                if mode == .balanced && Double(rendered - lastTrouble) > ms(100) {
                    target = min(ms(mode.range.max), target + ms(5))
                }
                lastTrouble = rendered
            }
        }

        let head = Int64(readPos.rounded(.down))
        for i in 0..<frames {
            let p = pos + Int64(i)
            if p < head {
                if !isBackup { late += 1 }
                continue
            }
            if p >= head + Int64(JitterBuffer.capacity) { continue }
            let slot = Int(p & JitterBuffer.mask)
            if slots[slot] == p { continue }
            let l = Int16(littleEndian: pcm.loadUnaligned(fromByteOffset: i * 4, as: Int16.self))
            let r = Int16(littleEndian: pcm.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self))
            samples[slot * 2] = l
            samples[slot * 2 + 1] = r
            slots[slot] = p
        }
        let end = pos + Int64(frames)
        if end > writeHigh { writeHigh = end }
    }

    @inline(__always)
    private func fetch(_ p: Int64) -> (Float, Float)? {
        let slot = Int(p & JitterBuffer.mask)
        guard slots[slot] == p else { return nil }
        return (Float(samples[slot * 2]) / 32768, Float(samples[slot * 2 + 1]) / 32768)
    }

    /// Fills `frames` samples per channel. Called on the audio thread.
    public func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.lock()
        defer { lock.unlock() }

        var rate = 1.0
        if playing && driftCorrection {
            let depth = Double(writeHigh) - readPos
            smoothedDepth += (depth - smoothedDepth) * 0.05
            let excess = smoothedDepth - target
            if excess > ms(40) {
                // A burst of old audio arrived at once: jump ahead instead of staying late.
                readPos = Double(writeHigh) - target
                smoothedDepth = target
                skips += 1
            } else if abs(excess) > ms(2) {
                rate = 1 + max(-0.002, min(0.002, excess / sampleRate * 0.2))
            }
        }

        for k in 0..<frames {
            if !playing {
                let depth = Double(writeHigh) - readPos
                if started && depth >= target {
                    playing = true
                    // After an outage the frames right at the play head are gone for good:
                    // start from the newest `target` frames rather than play the hole.
                    if fetch(Int64(readPos.rounded(.down))) == nil {
                        readPos = max(readPos, Double(writeHigh) - target)
                    }
                    smoothedDepth = Double(writeHigh) - readPos
                } else {
                    lastL *= 0.995
                    lastR *= 0.995
                    left[k] = lastL
                    right[k] = lastR
                    continue
                }
            }

            let base = readPos.rounded(.down)
            let ip = Int64(base)
            if ip + 1 >= writeHigh {
                // Nothing left to play: wait (silently) until the buffer refills to the target.
                playing = false
                underruns += 1
                lastTrouble = rendered + Int64(k)
                if mode == .balanced { target = min(ms(mode.range.max), target + ms(10)) }
                lastL *= 0.995
                lastR *= 0.995
                left[k] = lastL
                right[k] = lastR
                continue
            }

            var l0: Float, r0: Float
            if let s = fetch(ip) {
                (l0, r0) = s
            } else {
                // Lost and no backup arrived: fade the last sound out quickly.
                l0 = lastL * 0.97
                r0 = lastR * 0.97
                concealed += 1
            }
            var out = (l0, r0)
            let frac = Float(readPos - base)
            if frac > 0 {
                let (l1, r1) = fetch(ip + 1) ?? (l0, r0)
                out = (l0 + (l1 - l0) * frac, r0 + (r1 - r0) * frac)
            }
            left[k] = out.0
            right[k] = out.1
            lastL = out.0
            lastR = out.1
            readPos += rate
        }

        rendered += Int64(frames)
        adaptLocked()
    }

    private func adaptLocked() {
        guard mode == .balanced else { return }
        guard rendered - windowStart >= Int64(2 * sampleRate) else { return }
        if windowMinMargin.isFinite, rendered - lastTrouble > Int64(10 * sampleRate) {
            let spare = windowMinMargin - ms(6)
            if spare > 0 {
                target = max(ms(mode.range.min), target - min(spare, ms(2)))
            }
        }
        windowStart = rendered
        windowMinMargin = .infinity
    }

    public func stats() -> Stats {
        lock.lock()
        defer { lock.unlock() }
        let depth = playing ? max(0, Double(writeHigh) - readPos) : 0
        return Stats(playing: playing,
                     depthMs: depth / sampleRate * 1000,
                     targetMs: target / sampleRate * 1000,
                     underruns: underruns,
                     concealedFrames: concealed,
                     lateFrames: late,
                     skips: skips)
    }
}
