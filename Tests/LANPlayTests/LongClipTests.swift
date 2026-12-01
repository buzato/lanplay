import AVFoundation
import Foundation
import Testing
@testable import LANPlay

/// Regression: feeding all the video before the audio deadlocked the MP4 writer after a few
/// seconds; the live clip stayed at 0 bytes and no second clip could be saved.
@Suite struct LongClipTests {
    @Test(.timeLimit(.minutes(1))) func tenSecondsWithAudioDoNotDeadlock() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/30in60.hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let format = try #require(VideoPipeline.makeFormat(nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }, hevc: true))
        let slices = nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) && (($0[0] >> 1) & 0x3F) < 32 }
        let samples = try slices.map { try #require(VideoPipeline.makeSample([$0], format: format)) }
        let rec = ClipRecorder()
        for i in 0..<600 { rec.pushVideo(samples[i % samples.count], format: format, keyframe: i == 0, at: 1000 + Double(i) / 60) }
        let pcm = [Int16](repeating: 100, count: 480 * 2)
        for c in 0..<1000 { pcm.withUnsafeBufferPointer { rec.pushAudio($0.baseAddress!, frames: 480, channels: 2, rate: 48_000, at: 1000 + Double(c) * 0.01) } }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result = "?"
        Thread.detachNewThread {
            do { result = "ok \(try rec.save(to: out))" } catch { result = "erro \(error)" }
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 15) == .success, "a gravação travou")
        #expect(result.hasPrefix("ok 9.9"), "\(result)")
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        #expect(size > 10_000)
    }
}
