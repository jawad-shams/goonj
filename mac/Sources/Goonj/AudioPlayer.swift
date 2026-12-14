import AVFoundation
import AudioToolbox
import CoreAudio
import GoonjCore

/// Plays the jitter buffer through the Mac's current output with a small hardware buffer.
final class AudioPlayer {
    private let engine = AVAudioEngine()
    private let buffer: JitterBuffer
    private var source: AVAudioSourceNode?
    private var observer: NSObjectProtocol?
    private(set) var sampleRate: Double = 0
    private let ioFrames: UInt32 = 128

    var volume: Float = 1 { didSet { applyVolume() } }
    var muted = false { didSet { applyVolume() } }

    init(buffer: JitterBuffer) {
        self.buffer = buffer
        // The Mac's output changed (headphones plugged in, speakers picked): rebuild.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restart()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var isRunning: Bool { engine.isRunning }

    func start(sampleRate: Double) {
        if source != nil, self.sampleRate == sampleRate, engine.isRunning { return }
        teardown()
        self.sampleRate = sampleRate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        let jitter = buffer
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard list.count >= 2,
                  let left = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            jitter.read(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        source = node
        setHardwareBuffer(frames: ioFrames)
        applyVolume()
        engine.prepare()
        do {
            try engine.start()
        } catch {
            NSLog("Goonj: audio engine failed to start: \(error)")
        }
    }

    func stop() {
        teardown()
        sampleRate = 0
    }

    private func teardown() {
        engine.stop()
        if let source {
            engine.disconnectNodeOutput(source)
            engine.detach(source)
        }
        source = nil
    }

    private func restart() {
        let rate = sampleRate
        guard rate > 0 else { return }
        teardown()
        start(sampleRate: rate)
    }

    private func applyVolume() {
        engine.mainMixerNode.outputVolume = muted ? 0 : volume
    }

    /// Asks the output device for a 128-frame buffer (about 2.7 ms) instead of the usual 512.
    private func setHardwareBuffer(frames: UInt32) {
        guard let unit = engine.outputNode.audioUnit else { return }
        var size = frames
        let status = AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize,
                                          kAudioUnitScope_Global, 0, &size,
                                          UInt32(MemoryLayout<UInt32>.size))
        if status != noErr { NSLog("Goonj: could not set a small output buffer (\(status))") }
    }

    /// Time from the buffer to the speaker: hardware buffer plus the device's own latency.
    var outputLatencyMs: Double {
        guard sampleRate > 0 else { return 0 }
        var size: UInt32 = 0
        var bytes = UInt32(MemoryLayout<UInt32>.size)
        if let unit = engine.outputNode.audioUnit,
           AudioUnitGetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &size, &bytes) != noErr {
            size = ioFrames
        }
        if size == 0 { size = ioFrames }
        return (engine.outputNode.presentationLatency + Double(size) / sampleRate) * 1000
    }
}
