import AVFoundation
import CoreMedia
import QuartzCore

/// Turns the Annex B stream from the console into sample buffers and hands them to a
/// `VideoOutput` (Metal with optional MetalFX upscaling, or AVSampleBufferDisplayLayer).
///
/// `submit` is called from the network thread and only hops to a private queue,
/// so the socket is never blocked by decoding.
final class VideoPipeline: @unchecked Sendable {
    let output: VideoOutput
    var layer: CALayer { output.layer }
    var scaling: VideoScaling {
        get { output.scaling }
        set { output.scaling = newValue }
    }

    private let queue = DispatchQueue(label: "lanplay.video", qos: .userInteractive)
    private let hevc: Bool
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var lastIDRRequest = Date.distantPast

    /// Called (on the video queue) when the decoder needs a fresh keyframe.
    var requestKeyframe: (() -> Void)?

    /// Each compressed frame, before decoding (on the video queue): clips and Picture in Picture.
    /// Set before frames flow or from the main thread; the lock makes the hand-over safe.
    private let tapLock = NSLock()
    private var _taps: [String: (CMSampleBuffer, CMVideoFormatDescription, Bool) -> Void] = [:]
    func setTap(_ name: String, _ tap: ((CMSampleBuffer, CMVideoFormatDescription, Bool) -> Void)?) {
        tapLock.lock(); _taps[name] = tap; tapLock.unlock()
    }

    /// True when the access unit starts a new picture sequence (IDR / IRAP).
    static func isKeyframe(_ nals: [Data], hevc: Bool) -> Bool {
        nals.contains { nal in
            guard let b = nal.first else { return false }
            return hevc ? (16...21).contains((b >> 1) & 0x3F) : (b & 0x1F) == 5
        }
    }

    private let statsLock = NSLock()
    private var framesShown = 0
    private var decoderResets = 0
    private var pending = 0
    private var dynamicRange = "—"
    private var changedFrames = 0
    private let changeDetector = FrameChangeDetector()

    init(hevc: Bool, hdr: Bool = false, mode: VideoRendererMode = .superResolution,
         pacing: FramePacing = .immediate, fps: Int = 60, interpolate: Bool = false) {
        self.hevc = hevc
        switch mode {
        case .superResolution, .metal:
            do {
                output = try MetalVideoOutput(upscaling: mode == .superResolution, pacing: pacing, fps: fps,
                                              interpolate: interpolate)
            } catch {
                NSLog("LANPlay: Metal indisponível (%@), usando AVFoundation", String(describing: error))
                output = SystemVideoOutput(hdr: hdr, fps: fps)
            }
        case .system:
            output = SystemVideoOutput(hdr: hdr, fps: fps)
        }
    }

    func submit(_ data: Data) {
        let arrived = CACurrentMediaTime() // the frame is complete (assembled and FEC-repaired) now
        statsLock.lock(); pending += 1; statsLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.process(data, arrived: arrived)
            self.statsLock.lock(); self.pending -= 1; self.statsLock.unlock()
        }
    }

    /// Frames shown and decoder resets since the last call, frames waiting, the stream's
    /// dynamic range as signalled by the console ("HDR10 (PQ)", "HLG" or "SDR") and the render path.
    func takeStats() -> (frames: Int, changed: Int, resets: Int, queued: Int, dynamicRange: String, path: String,
                         pacing: PacingStats) {
        statsLock.lock(); defer { statsLock.unlock() }
        let pacing = output.takePacing()
        // Prefer the decoded-pixel count; the compressed-size guess is the fallback.
        let r = (framesShown, pacing.changedFrames ?? changedFrames, decoderResets, pending, dynamicRange,
                 output.pathDescription, pacing)
        framesShown = 0
        changedFrames = 0
        decoderResets = 0
        return r
    }

    // MARK: - Decoding

    private func process(_ data: Data, arrived: CFTimeInterval) {
        let nals = AnnexB.split(data)
        var sets: [Data] = []
        var payload: [Data] = []
        for nal in nals {
            guard let first = nal.first else { continue }
            if AnnexB.isParameterSet(first, hevc: hevc) {
                sets.append(nal)
            } else {
                payload.append(nal)
            }
        }

        if !sets.isEmpty, sets != parameterSets {
            if let f = Self.makeFormat(sets, hevc: hevc) {
                format = f
                parameterSets = sets
                let range = Self.dynamicRange(of: f)
                statsLock.lock(); dynamicRange = range; statsLock.unlock()
            }
        }
        guard !payload.isEmpty else { return }
        guard let format else {
            askForKeyframe()
            return
        }
        guard let sample = Self.makeSample(payload, format: format) else { return }
        tapLock.lock(); let taps = Array(_taps.values); tapLock.unlock()
        if !taps.isEmpty {
            let key = Self.isKeyframe(payload, hevc: hevc)
            taps.forEach { $0(sample, format, key) }
        }
        let changed = changeDetector.isChanged(size: payload.reduce(0) { $0 + $1.count })
        statsLock.lock(); let newest = pending <= 1; statsLock.unlock() // this frame is the only one queued
        if output.display(sample, format: format, arrived: arrived, newest: newest) {
            statsLock.lock(); framesShown += 1; if changed { changedFrames += 1 }; statsLock.unlock()
        } else {
            statsLock.lock(); decoderResets += 1; statsLock.unlock()
            askForKeyframe()
        }
    }

    private func askForKeyframe() {
        let now = Date()
        guard now.timeIntervalSince(lastIDRRequest) > 0.5 else { return }
        lastIDRRequest = now
        requestKeyframe?()
    }

    /// The colour signalling VideoToolbox read from the stream's VUI.
    static func dynamicRange(of format: CMFormatDescription) -> String {
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "HDR10 (PQ)" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "HLG" }
        return "SDR"
    }

    static func makeFormat(_ sets: [Data], hevc: Bool) -> CMVideoFormatDescription? {
        let buffers: [UnsafeMutablePointer<UInt8>] = sets.map { set in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var desc: CMFormatDescription?
        let status: OSStatus
        if hevc {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count,
                parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count,
                parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
        }
        return status == noErr ? desc : nil
    }

    static func makeSample(_ nals: [Data], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        // AVCC: each NAL prefixed with a 4-byte big-endian length.
        var avcc = Data(capacity: nals.reduce(0) { $0 + $1.count + 4 })
        for nal in nals {
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
            avcc.append(nal)
        }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample else { return nil }

        return sample
    }
}

enum AnnexB {
    /// Splits on 00 00 01 / 00 00 00 01 start codes.
    static func split(_ data: Data) -> [Data] {
        var result: [Data] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            var i = 0
            var start = -1
            while i + 2 < n {
                if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                    if start >= 0 {
                        var end = i
                        if end > start, b[end - 1] == 0 { end -= 1 } // 4-byte start code
                        if end > start { result.append(Data(bytes: b.baseAddress! + start, count: end - start)) }
                    }
                    i += 3
                    start = i
                } else {
                    i += 1
                }
            }
            if start >= 0, start < n {
                result.append(Data(bytes: b.baseAddress! + start, count: n - start))
            }
        }
        return result
    }

    static func isParameterSet(_ header: UInt8, hevc: Bool) -> Bool {
        if hevc {
            let type = (header >> 1) & 0x3F
            return type == 32 || type == 33 || type == 34 // VPS, SPS, PPS
        }
        let type = header & 0x1F
        return type == 7 || type == 8 // SPS, PPS
    }
}

/// Tells repeated frames from new ones by their compressed size.
///
/// The PS5 always streams at the profile's rate (60 fps). When a game renders at 30 fps,
/// every other streamed frame repeats the previous image, and the encoder turns that
/// repeat into a tiny frame of a few hundred bytes. Counting only the frames that are not
/// tiny gives an estimate of the game's own frame rate.
final class FrameChangeDetector {
    private var average: Double = 0

    func isChanged(size: Int) -> Bool {
        let s = Double(size)
        average = average == 0 ? s : average * 0.95 + s * 0.05
        return s >= max(1_500, average * 0.15)
    }
}
