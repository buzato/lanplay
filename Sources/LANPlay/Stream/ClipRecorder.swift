import AVFoundation
import CoreMedia
import Photos
import QuartzCore

/// Keeps the last stretch of the stream so "save clip" can write the past 30 s (or 1 or 2 min), like the
/// PS5's Create button. Video is kept as it arrives (compressed, no re-encoding); audio is kept
/// as PCM and encoded to AAC only when a clip is saved.
///
/// A clip must start on a keyframe, and the PS5 sends very few, so while recording it asks the
/// console for one every 10 seconds.
final class ClipRecorder: @unchecked Sendable {
    static let keyframeEvery: Double = 10
    /// How long a clip is (30, 60 or 120 s).
    let clipSeconds: Double
    /// Never hold more than this, whatever the bitrate: 450 MB for 30 s, about 8 MB per second above.
    let maxBytes: Int

    init(seconds: Double = 30) {
        clipSeconds = seconds
        maxBytes = max(450, Int(seconds) * 8) * 1024 * 1024
    }

    struct VideoSample {
        let time: Double
        let sample: CMSampleBuffer
        let format: CMVideoFormatDescription
        let keyframe: Bool
        let bytes: Int
    }

    private let lock = NSLock()
    private var video: [VideoSample] = []
    private var videoBytes = 0
    private var audio: [(time: Double, pcm: [Int16])] = []
    private var audioChannels = 2
    private var audioRate = 48_000.0
    private var lastKeyframe = -Double.infinity

    /// Asks the console for a keyframe (rate limited by the caller's own guard too).
    var requestKeyframe: (() -> Void)?

    // MARK: Feeding (video queue / audio thread)

    func pushVideo(_ sample: CMSampleBuffer, format: CMVideoFormatDescription, keyframe: Bool, at time: Double = CACurrentMediaTime()) {
        let bytes = CMSampleBufferGetTotalSampleSize(sample)
        lock.lock()
        video.append(VideoSample(time: time, sample: sample, format: format, keyframe: keyframe, bytes: bytes))
        videoBytes += bytes
        if keyframe { lastKeyframe = time }
        trim(now: time)
        let wantKeyframe = time - lastKeyframe > Self.keyframeEvery
        lock.unlock()
        if wantKeyframe { requestKeyframe?() }
    }

    func pushAudio(_ pcm: UnsafePointer<Int16>, frames: Int, channels: Int, rate: Double, at time: Double = CACurrentMediaTime()) {
        let chunk = Array(UnsafeBufferPointer(start: pcm, count: frames * channels))
        lock.lock()
        audioChannels = channels
        audioRate = rate
        audio.append((time, chunk))
        let oldest = time - clipSeconds - Self.keyframeEvery - 5
        if let cut = audio.firstIndex(where: { $0.time >= oldest }), cut > 0 { audio.removeFirst(cut) }
        lock.unlock()
    }

    /// Drops what no clip can use: everything before the newest keyframe that is at least
    /// `clipSeconds` old (a clip starts there), and the oldest stretch if memory runs over.
    private func trim(now: Double) {
        if let start = video.lastIndex(where: { $0.keyframe && $0.time <= now - clipSeconds }), start > 0 {
            videoBytes -= video[..<start].reduce(0) { $0 + $1.bytes }
            video.removeFirst(start)
        }
        while videoBytes > maxBytes, video.count > 1 {
            // Cut up to the next keyframe so the buffer still starts on one.
            let next = video.dropFirst().firstIndex(where: \.keyframe) ?? 1
            videoBytes -= video[..<next].reduce(0) { $0 + $1.bytes }
            video.removeFirst(next)
        }
    }

    /// Seconds of video a clip saved now would hold (0 until a keyframe has arrived).
    var availableSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        guard let first = video.first(where: \.keyframe), let last = video.last else { return 0 }
        return last.time - first.time
    }

    /// The samples a clip saved now would use: from the latest keyframe at or before
    /// `now - clipSeconds` (or the first keyframe), up to now, all in the newest format.
    func clipSamples(now: Double = CACurrentMediaTime()) -> (video: [VideoSample], audio: [(time: Double, pcm: [Int16])], channels: Int, rate: Double) {
        lock.lock(); defer { lock.unlock() }
        guard let format = video.last?.format else { return ([], [], audioChannels, audioRate) }
        let sameFormat = video.filter { CMFormatDescriptionEqual($0.format, otherFormatDescription: format) }
        let start = sameFormat.lastIndex(where: { $0.keyframe && $0.time <= now - clipSeconds })
            ?? sameFormat.firstIndex(where: \.keyframe)
        guard let start else { return ([], [], audioChannels, audioRate) }
        let clip = Array(sameFormat[start...])
        let from = clip.first!.time
        return (clip, audio.filter { $0.time >= from - 0.5 }, audioChannels, audioRate)
    }

    // MARK: Writing

    enum Failure: LocalizedError {
        case empty, writer(String)
        var errorDescription: String? {
            switch self {
            case .empty: "Ainda não há vídeo suficiente para um clipe (espere alguns segundos)."
            case .writer(let why): "Não foi possível gravar o clipe: \(why)"
            }
        }
    }

    /// Writes the clip as MP4 (video as received, audio in AAC). Slow work: call off the main thread.
    func save(to url: URL) throws -> Double {
        let (samples, audioChunks, channels, rate) = clipSamples()
        guard let first = samples.first else { throw Failure.empty }
        let origin = first.time

        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw Failure.writer(error.localizedDescription) }

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: first.format)
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)

        var audioIn: AVAssetWriterInput?
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(2 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(2 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
        var audioFormat: CMAudioFormatDescription?
        if !audioChunks.isEmpty,
           CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                          magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat) == noErr {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 192_000,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) { writer.add(input); audioIn = input }
        }

        guard writer.startWriting() else { throw Failure.writer(writer.error?.localizedDescription ?? "?") }
        writer.startSession(atSourceTime: .zero)

        // Build every buffer first: video retimed so each frame lasts until the next one, audio as
        // one buffer per received chunk at its arrival time.
        var videoBuffers: [CMSampleBuffer] = []
        for (i, s) in samples.enumerated() {
            let pts = CMTime(seconds: s.time - origin, preferredTimescale: 90_000)
            let next = i + 1 < samples.count ? samples[i + 1].time : s.time + 1.0 / 60
            var timing = CMSampleTimingInfo(duration: CMTime(seconds: next - s.time, preferredTimescale: 90_000),
                                            presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: s.sample, sampleTimingEntryCount: 1,
                                                     sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy {
                videoBuffers.append(copy)
            }
        }
        var audioBuffers: [CMSampleBuffer] = []
        if audioIn != nil, let audioFormat {
            var nextPTS = -Double.infinity
            for chunk in audioChunks where chunk.time >= origin {
                let frames = chunk.pcm.count / channels
                guard frames > 0 else { continue }
                // Arrival times jitter; keep chunks back to back once they are close.
                let start = max(chunk.time - origin, nextPTS)
                nextPTS = start + Double(frames) / rate
                if let buffer = Self.audioBuffer(chunk.pcm, frames: frames, format: audioFormat,
                                                 pts: CMTime(seconds: start, preferredTimescale: CMTimeScale(rate))) {
                    audioBuffers.append(buffer)
                }
            }
        }

        // The writer interleaves the tracks itself and stops taking one while the other lags, so
        // both are fed at the same time, each as fast as the writer asks. (Feeding all the video
        // and then the audio deadlocked after a few seconds: the clip stayed at 0 bytes.)
        let group = DispatchGroup()
        func feed(_ input: AVAssetWriterInput, _ buffers: [CMSampleBuffer], _ label: String) {
            group.enter()
            var index = 0
            var finished = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "lanplay.clip.\(label)")) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData, index < buffers.count, writer.status == .writing {
                    if !input.append(buffers[index]) { break }
                    index += 1
                }
                if index >= buffers.count || writer.status != .writing {
                    finished = true
                    input.markAsFinished()
                    group.leave()
                }
            }
        }
        feed(videoIn, videoBuffers, "video")
        if let audioIn { feed(audioIn, audioBuffers, "audio") }
        guard group.wait(timeout: .now() + 30) == .success else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw Failure.writer("a gravação passou de 30 segundos")
        }
        guard writer.status == .writing else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.writer(writer.error?.localizedDescription ?? "o gravador falhou")
        }

        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.writer(writer.error?.localizedDescription ?? "?")
        }
        return samples.last!.time - origin
    }

    private static func audioBuffer(_ pcm: [Int16], frames: Int, format: CMAudioFormatDescription, pts: CMTime) -> CMSampleBuffer? {
        let bytes = pcm.count * 2
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let ok = pcm.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                                                      offsetIntoDestination: 0, dataLength: bytes) }
        guard ok == noErr else { return nil }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    /// ~/Movies/LANPlay/LANPlay <console> <date>.mp4
    #if os(macOS)
    static let folderName = "Filmes › LANPlay"
    private static let baseDir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
    #else
    static let folderName = "Arquivos › LANPlay"
    private static let baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    #endif

    /// Adds a saved clip to the Photos library (asks once for permission to add). False when refused.
    static func addToPhotos(_ url: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            return true
        } catch {
            return false
        }
    }

    static func defaultURL(console: String) -> URL {
        let dir = baseDir.appendingPathComponent("LANPlay")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return dir.appendingPathComponent("LANPlay \(console) \(f.string(from: Date())).mp4")
    }
}
