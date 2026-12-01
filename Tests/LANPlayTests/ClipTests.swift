import AVFoundation
import Foundation
import Testing
@testable import LANPlay

@Suite struct ClipTests {
    private func fixtureSamples() throws -> (samples: [CMSampleBuffer], format: CMVideoFormatDescription) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/30in60.hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let format = try #require(VideoPipeline.makeFormat(nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }, hevc: true))
        let slices = nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) && (($0[0] >> 1) & 0x3F) < 32 }
        #expect(VideoPipeline.isKeyframe([slices[0]], hevc: true))
        #expect(!VideoPipeline.isKeyframe([slices[1]], hevc: true))
        return (try slices.map { try #require(VideoPipeline.makeSample([$0], format: format)) }, format)
    }

    /// Keyframes every 15 s over 45 s: a clip saved at 45 s starts at the 15 s keyframe (30 s long),
    /// the newest one that still covers the last 30 s; older video is dropped.
    @Test func clipStartsOnTheKeyframeCoveringTheLast30Seconds() throws {
        let (samples, format) = try fixtureSamples()
        let rec = ClipRecorder()
        var asked = 0
        rec.requestKeyframe = { asked += 1 }
        for i in 0...(45 * 10) { // 10 frames a second is enough here
            let t = Double(i) / 10
            rec.pushVideo(samples[1], format: format, keyframe: i % 150 == 0, at: t)
        }
        let clip = rec.clipSamples(now: 45)
        #expect(clip.video.first?.time == 15)
        #expect(clip.video.first?.keyframe == true)
        #expect(asked > 0) // 15 s between keyframes is more than 10: asks for one
    }

    /// A 1-minute clip keeps a minute: saved at 100 s with keyframes every 15 s, it starts at 30 s.
    @Test func longerClipKeepsMoreVideo() throws {
        let (samples, format) = try fixtureSamples()
        let rec = ClipRecorder(seconds: 60)
        for i in 0...(100 * 10) {
            rec.pushVideo(samples[1], format: format, keyframe: i % 150 == 0, at: Double(i) / 10)
        }
        #expect(rec.clipSamples(now: 100).video.first?.time == 30)
        #expect(ClipRecorder(seconds: 30).maxBytes == 450 * 1024 * 1024)
        #expect(ClipRecorder(seconds: 120).maxBytes == 960 * 1024 * 1024)
    }

    @Test func savesAPlayableMP4WithVideoAndAudio() async throws {
        let (samples, format) = try fixtureSamples()
        let rec = ClipRecorder()
        let start = 1000.0
        for (i, s) in samples.enumerated() {
            rec.pushVideo(s, format: format, keyframe: i == 0, at: start + Double(i) / 60)
        }
        // 8 frames at 60 fps ≈ 0.13 s of audio: 480-frame chunks of a 440 Hz tone.
        for c in 0..<14 {
            var pcm = [Int16](repeating: 0, count: 480 * 2)
            for f in 0..<480 {
                let v = Int16(8000 * sin(Double(c * 480 + f) / 48_000 * 2 * .pi * 440))
                pcm[f * 2] = v; pcm[f * 2 + 1] = v
            }
            pcm.withUnsafeBufferPointer { rec.pushAudio($0.baseAddress!, frames: 480, channels: 2, rate: 48_000, at: start + Double(c) * 0.01) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try rec.save(to: url)

        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1 && audioTracks.count == 1)
        let codec = try await videoTracks[0].load(.formatDescriptions).first.map(CMFormatDescriptionGetMediaSubType)
        #expect(codec == kCMVideoCodecType_HEVC)
        let duration = try await asset.load(.duration).seconds
        #expect(duration > 0.1 && duration < 0.3)

        // And it decodes: the first frame comes out.
        let gen = AVAssetImageGenerator(asset: asset)
        let image = try await gen.image(at: .zero).image
        #expect(image.width == 320)
    }

    @Test func emptyBufferSaysSo() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("never.mp4")
        #expect(throws: ClipRecorder.Failure.self) { try ClipRecorder().save(to: url) }
    }
}

/// Picture in Picture's layer must start at a keyframe: before one, it shows nothing, and the
/// PiP window opened on an empty layer crashed the app (NaN frame).
@Suite struct PiPFeedTests {
    @Test func startsAtTheFirstKeyframeAndCountsFrames() {
        let feed = PiPFeed()
        #expect(!feed.admit(keyframe: true))           // off: nothing gets through
        feed.active = true
        #expect(!feed.admit(keyframe: false))          // mid-stream: wait
        #expect(!feed.admit(keyframe: false))
        #expect(feed.framesSinceKeyframe == 0)
        #expect(feed.admit(keyframe: true))            // the keyframe starts it
        #expect(feed.admit(keyframe: false))
        #expect(feed.admit(keyframe: false))
        #expect(feed.framesSinceKeyframe == 3)
        feed.active = false
        feed.active = true                             // reopening waits for a new keyframe
        #expect(!feed.admit(keyframe: false))
        #expect(feed.framesSinceKeyframe == 0)
    }
}
