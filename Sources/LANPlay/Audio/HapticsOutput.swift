import AVFoundation
#if os(macOS)
import CoreAudio
#endif
import os

/// DualSense fine haptics over USB.
///
/// The PS5 sends haptics as a stereo audio signal (S16, 3 kHz). On USB the DualSense is a
/// 4-channel audio device whose channels 3 and 4 drive the left and right actuators, so
/// the signal is upsampled to 48 kHz and played there. Over Bluetooth macOS gives apps no
/// way to reach the actuators, so this stays off and the classic rumble is used instead.
final class HapticsOutput: @unchecked Sendable {
    enum Status: Equatable {
        case off
        case needsUSB           // controller is on Bluetooth (or not found as an audio device)
        case needsFourChannels  // found, but the device could not be switched to 4 channels
        case active(String)
    }

    static let inputRate = 3_000.0
    static let outputRate = 48_000.0
    static let upsample = Int(outputRate / inputRate) // 16

    private(set) var status: Status = .off
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var lock = os_unfair_lock()
    private var left: [Float] = []
    private var right: [Float] = []
    private var read = 0
    private var count = 0
    private let capacity = Int(outputRate * 0.25)
    /// Keep at most 60 ms queued so haptics never trail the picture after a network hiccup.
    private let maxQueued = Int(outputRate * 0.06)
    private var lastL: Float = 0, lastR: Float = 0

    /// Finds the DualSense audio device and starts the output. Returns the resulting status.
    @discardableResult
    func start() -> Status {
#if os(macOS)
        stop()
        guard let device = Self.findDualSense() else {
            status = .needsUSB
            return status
        }
        if Self.outputChannels(device.id) < 4, !Self.switchToFourChannels(device.id) {
            status = .needsFourChannels
            return status
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.outputRate, channels: 4) else {
            status = .needsFourChannels
            return status
        }
        os_unfair_lock_lock(&lock)
        left = [Float](repeating: 0, count: capacity)
        right = [Float](repeating: 0, count: capacity)
        read = 0
        count = 0
        os_unfair_lock_unlock(&lock)

        var id = device.id
        let unit = engine.outputNode.audioUnit!
        let set = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard set == noErr else {
            status = .needsUSB
            return status
        }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frames, buffers -> OSStatus in
            self?.render(frames: Int(frames), into: buffers)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.outputNode, format: format)
        self.node = node
        do {
            try engine.start()
            status = .active(device.name)
        } catch {
            status = .needsFourChannels
        }
        return status
#else
        // iOS and tvOS give apps no way to the DualSense actuators: classic rumble only.
        stop()
        status = .needsUSB
        return status
#endif
    }

    func stop() {
        engine.stop()
        if let node { engine.detach(node) }
        node = nil
        status = .off
    }

    /// Interleaved stereo S16 at 3 kHz from the console.
    func push(_ pcm: UnsafePointer<Int16>, frames: Int) {
        guard case .active = status else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for f in 0..<frames {
            let l = Float(pcm[f * 2]) / 32768, r = Float(pcm[f * 2 + 1]) / 32768
            // Linear interpolation from the previous sample: smoother than repeating it 16 times.
            for step in 1...Self.upsample {
                let t = Float(step) / Float(Self.upsample)
                let i = (read + count) % capacity
                left[i] = lastL + (l - lastL) * t
                right[i] = lastR + (r - lastR) * t
                if count < capacity { count += 1 } else { read = (read + 1) % capacity }
            }
            lastL = l
            lastR = r
        }
        if count > maxQueued {
            let drop = count - Int(Self.outputRate * 0.02)
            read = (read + drop) % capacity
            count -= drop
        }
    }

    var queuedMs: Double {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return Double(count) / Self.outputRate * 1000
    }

    private func render(frames: Int, into bufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard buffers.count >= 4 else { return }
        let out = (0..<4).map { buffers[$0].mData!.assumingMemoryBound(to: Float.self) }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for f in 0..<frames {
            out[0][f] = 0 // speaker / headphone jack: the console sends nothing for these
            out[1][f] = 0
            if count > 0 {
                out[2][f] = left[read]
                out[3][f] = right[read]
                read = (read + 1) % capacity
                count -= 1
            } else {
                out[2][f] = 0
                out[3][f] = 0
            }
        }
    }

    /// Strength of a haptics frame as a rumble level per side (0...1), the way chiaki-ng turns
    /// the signal into classic rumble: mean absolute amplitude, doubled, with a noise floor.
    static func rumbleLevels(_ pcm: UnsafePointer<Int16>, frames: Int) -> (left: Float, right: Float) {
        guard frames > 0 else { return (0, 0) }
        var l = 0, r = 0
        for f in 0..<frames {
            l += abs(Int(pcm[f * 2])) * 2
            r += abs(Int(pcm[f * 2 + 1])) * 2
        }
        func level(_ sum: Int) -> Float {
            let mean = sum / frames
            return mean > 100 ? min(1, Float(mean) / 65_534) : 0 // full scale: 32767 doubled
        }
        return (level(l), level(r))
    }

#if os(macOS) // the audio device (HAL) API exists only on the Mac
    // MARK: - CoreAudio

    struct Device { let id: AudioDeviceID; let name: String }

    static func findDualSense() -> Device? {
        allOutputDevices().first { $0.name.contains("DualSense") || $0.name.contains("Wireless Controller") }
    }

    static func allOutputDevices() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard outputChannels(id) > 0 else { return nil }
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &name) == noErr, let name else { return nil }
            return Device(id: id, name: name.takeRetainedValue() as String)
        }
    }

    static func outputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// The DualSense often shows up as stereo; its 4-channel mode is what exposes the actuators.
    /// This is the same change as picking "4ch" in Audio MIDI Setup.
    static func switchToFourChannels(_ id: AudioDeviceID) -> Bool {
        var streamsAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                        mScope: kAudioDevicePropertyScopeOutput,
                                                        mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streamsAddress, 0, nil, &size) == noErr, size > 0 else { return false }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &streamsAddress, 0, nil, &size, &streams) == noErr, let stream = streams.first else { return false }

        var formatsAddress = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(stream, &formatsAddress, 0, nil, &size) == noErr, size > 0 else { return false }
        var formats = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(),
                                                     count: Int(size) / MemoryLayout<AudioStreamRangedDescription>.size)
        guard AudioObjectGetPropertyData(stream, &formatsAddress, 0, nil, &size, &formats) == noErr,
              var four = formats.first(where: { $0.mFormat.mChannelsPerFrame == 4 })?.mFormat else { return false }
        if four.mSampleRate == 0 { four.mSampleRate = outputRate }

        var physicalAddress = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyPhysicalFormat,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(stream, &physicalAddress, 0, nil,
                                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &four)
        return status == noErr && outputChannels(id) >= 4
    }
#endif
}
