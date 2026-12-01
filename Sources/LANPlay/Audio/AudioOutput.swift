import AVFoundation
import os

/// One channel of decoded audio waiting to be played.
private final class ChannelRing {
    var samples: [Float]
    var read = 0
    var count = 0
    var primed = false
    init(capacity: Int) { samples = [Float](repeating: 0, count: capacity) }
}

/// Plays the decoded PCM with a small jitter buffer (30 ms target by default, capped at 4× the target).
/// When the buffer grows past the cap the oldest audio is dropped, so audio never drifts behind video.
///
/// Spatial mode: the console sends stereo, so the left and right channels become two virtual
/// speakers in front of the listener (±30°) rendered with HRTF. With AirPods that support head
/// tracking (macOS 15+), the sound stays anchored to the screen when you turn your head.
final class AudioOutput: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let spatial: Bool
    private var nodes: [AVAudioNode] = []
    private var environment: AVAudioEnvironmentNode?

    private var lock = os_unfair_lock()
    private var rings: [ChannelRing] = []
    private var rate = 48_000.0
    private var started = false

    /// Jitter buffer target. Less is lower latency, more is fewer gaps on an unsteady network.
    private let targetSeconds: Double
    private var targetFrames: Int { Int(rate * targetSeconds) }
    private var maxFrames: Int { Int(rate * targetSeconds * 4) }

    init(spatial: Bool = false, bufferMs: Int = 30) {
        self.spatial = spatial
        targetSeconds = Double(max(10, min(200, bufferMs))) / 1000
    }

    /// True when spatial rendering is actually active (stereo stream and spatial mode on).
    private(set) var isSpatialActive = false

    func configure(channels: Int, rate: Double) {
        stop()
        let channels = max(1, channels)
        os_unfair_lock_lock(&lock)
        self.rate = rate
        rings = (0..<channels).map { _ in ChannelRing(capacity: Int(rate)) } // 1 s of room per channel
        os_unfair_lock_unlock(&lock)

        if spatial, channels == 2 {
            buildSpatialGraph(rate: rate)
        } else {
            buildPlainGraph(channels: channels, rate: rate)
        }
        do {
            try engine.start()
            started = true
        } catch {
            started = false
        }
    }

    private func buildPlainGraph(channels: Int, rate: Double) {
        isSpatialActive = false
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)) else { return }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, bufferList -> OSStatus in
            self?.render(channels: Array(0..<channels), frames: Int(frameCount), into: bufferList)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        nodes = [node]
    }

    private func buildSpatialGraph(rate: Double) {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let env = AVAudioEnvironmentNode()
        env.outputType = .auto // headphones when AirPods or wired headphones are the output
        env.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        env.distanceAttenuationParameters.referenceDistance = 2 // speakers sit inside this: no volume loss
        env.reverbParameters.enable = false
        if #available(macOS 15.0, iOS 18.0, tvOS 18.0, *) { env.isListenerHeadTrackingEnabled = true }
        engine.attach(env)
        engine.connect(env, to: engine.mainMixerNode, format: nil)

        // Front left and front right, 30° off centre, 2 m away (the listener faces -Z).
        let positions = [AVAudio3DPoint(x: -1, y: 0, z: -1.73), AVAudio3DPoint(x: 1, y: 0, z: -1.73)]
        var made: [AVAudioNode] = []
        for (channel, position) in positions.enumerated() {
            let node = AVAudioSourceNode(format: mono) { [weak self] _, _, frameCount, bufferList -> OSStatus in
                self?.render(channels: [channel], frames: Int(frameCount), into: bufferList)
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: env, format: mono) // mono inputs are the ones that get spatialized
            node.renderingAlgorithm = .HRTFHQ
            node.position = position
            made.append(node)
        }
        environment = env
        nodes = made
        isSpatialActive = true
    }

    func push(_ pcm: UnsafePointer<Int16>, frames: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let channels = rings.count
        guard channels > 0 else { return }
        for (c, ring) in rings.enumerated() {
            let cap = ring.samples.count
            for f in 0..<frames {
                ring.samples[(ring.read + ring.count) % cap] = Float(pcm[f * channels + c]) / 32768.0
                if ring.count < cap { ring.count += 1 } else { ring.read = (ring.read + 1) % cap }
            }
            if ring.count > maxFrames {
                let drop = ring.count - targetFrames
                ring.read = (ring.read + drop) % cap
                ring.count -= drop
            }
        }
    }

    /// Milliseconds of audio waiting to be played.
    var bufferedMs: Double {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return Double(rings.first?.count ?? 0) / rate * 1000
    }

    /// Fills one buffer per requested channel, in order.
    private func render(channels: [Int], frames: Int, into bufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for (slot, channel) in channels.enumerated() where slot < buffers.count {
            let out = buffers[slot].mData!.assumingMemoryBound(to: Float.self)
            guard channel < rings.count else {
                for f in 0..<frames { out[f] = 0 }
                continue
            }
            let ring = rings[channel]
            let cap = ring.samples.count
            if !ring.primed, ring.count >= targetFrames { ring.primed = true }
            for f in 0..<frames {
                if ring.primed, ring.count > 0 {
                    out[f] = ring.samples[ring.read]
                    ring.read = (ring.read + 1) % cap
                    ring.count -= 1
                } else {
                    out[f] = 0
                }
            }
            if ring.count == 0 { ring.primed = false } // underrun: refill before playing again
        }
    }

    func stop() {
        if started { engine.stop() }
        for node in nodes { engine.detach(node) }
        if let environment { engine.detach(environment) }
        nodes = []
        environment = nil
        started = false
    }
}
