import CoreVideo
import Metal
import QuartzCore
import Foundation
import Testing
@testable import LANPlay

@Suite struct FrameInterpolationTests {
    private func buffer(_ format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 36, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        return b!
    }

    /// 30 fps game in a 60 fps stream: A A' B B' C C' D.
    @Test func repeatsBecomeMiddleImagesOneFrameLate() {
        let mid = buffer()
        var pairs: [(CVPixelBuffer, CVPixelBuffer)] = []
        let interp = FrameInterpolation { a, b in pairs.append((a, b)); return mid }
        let a = buffer(), a2 = buffer(), b = buffer(), b2 = buffer(), c = buffer(), c2 = buffer(), d = buffer()
        let feed: [(CVPixelBuffer, Bool)] = [(a, true), (a2, false), (b, true), (b2, false), (c, true), (c2, false), (d, true)]
        let shown = feed.map { interp.next($0.0, isNewImage: $0.1).show }
        #expect(shown[0] == nil)       // nothing held yet: the previous image stays one more beat
        #expect(shown[1] === a)
        #expect(shown[2] === mid)      // in place of A', made from A and B
        #expect(shown[3] === b)
        #expect(shown[4] === mid)      // in place of B'
        #expect(shown[5] === c)
        #expect(shown[6] === mid)      // in place of C'
        #expect(pairs.count == 3 && pairs[0].0 === a && pairs[0].1 === b && pairs[2].0 === c && pairs[2].1 === d)
    }

    /// A true 60 fps game: nothing to make, each frame shown one beat late.
    @Test func sixtyFpsGamesAreOnlyDelayed() {
        let interp = FrameInterpolation { _, _ in Issue.record("should not interpolate"); return nil }
        let frames = (0..<20).map { _ in buffer() }
        let shown = frames.map { interp.next($0, isNewImage: true).show }
        #expect(shown[0] == nil)
        for i in 1..<20 { #expect(shown[i] === frames[i - 1]) }
        #expect(interp.takeStatus().contains("sem repetições"))
    }

    /// 45-60 fps: an odd repeat now and then still becomes a middle image (it used to be left as a hitch).
    @Test func occasionalRepeatsAreSmoothedToo() {
        let mid = buffer()
        let interp = FrameInterpolation { _, _ in mid }
        let news = [true, true, true, false, true, true, true, true, false, true]
        let frames = news.map { _ in buffer() }
        let shown = zip(frames, news).map { interp.next($0, isNewImage: $1).show }
        #expect(shown[4] === mid)   // the repeat at 3 is replaced when 4 arrives
        #expect(shown[9] === mid)   // and the one at 8
        #expect(shown[5] === frames[4] && shown[2] === frames[1])
    }

    @Test func compareHandsBackThePlainFrameForEachBeat() {
        let mid = buffer()
        let interp = FrameInterpolation { _, _ in mid }
        interp.mode = .compare
        let frames = (0..<6).map { _ in buffer() }
        let out = frames.enumerated().map { interp.next($0.1, isNewImage: $0.0 % 2 == 0) }
        // Beat 4: new image after a repeat → middle on the left, the repeat itself on the right.
        #expect(out[4].show === mid && out[4].plain === frames[3])
        #expect(out[5].show === frames[4] && out[5].plain === frames[4]) // same frame on both sides
        #expect(interp.takeStatus().hasPrefix("comparando"))
    }

    @Test func offPassesFramesThroughButKeepsFollowingTheRate() {
        let mid = buffer()
        let interp = FrameInterpolation { _, _ in mid }
        interp.mode = .off
        let frames = (0..<6).map { _ in buffer() }
        for (i, f) in frames.enumerated() {
            let o = interp.next(f, isNewImage: i % 2 == 0)
            #expect(o.show === f && o.plain == nil)
        }
        interp.mode = .on
        _ = interp.next(buffer(), isNewImage: true)
        #expect(interp.next(buffer(), isNewImage: false).show != nil)
    }

    @Test func switchesOffWhenTooSlow() {
        let interp = FrameInterpolation(budgetMs: 10) { _, b in
            Thread.sleep(forTimeInterval: 0.016) // slower than the 10 ms budget
            return b
        }
        for i in 0..<80 { _ = interp.next(buffer(), isNewImage: i % 2 == 0) }
        #expect(interp.takeStatus().hasPrefix("lenta demais"))
    }

    @Test func hdrFramesAreLeftAlone() {
        let interp = FrameInterpolation { _, _ in nil }
        let f = buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        #expect(interp.next(f, isNewImage: true).show === f)
        #expect(interp.takeStatus().hasPrefix("indisponível com HDR"))
    }

    @Test func aFailedMiddleShowsTheRepeatInstead() {
        let interp = FrameInterpolation { _, _ in nil }
        let frames = (0..<8).map { _ in buffer() }
        var shown: [CVPixelBuffer?] = []
        for (i, f) in frames.enumerated() { shown.append(interp.next(f, isNewImage: i % 2 == 0).show) }
        #expect(shown[7] === frames[6] || shown[7] === frames[5]) // never nil, never stuck
        #expect(shown[6] === frames[5]) // the repeat itself, since no middle could be made
    }

    /// 1080p frame with a white 200×200 square whose left edge is at `x` (black elsewhere).
    private func square(at x: Int) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                      kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &b)
        let f = b!
        CVPixelBufferLockBaseAddress(f, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(f, 0)!.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(f, 0)
        for row in 0..<1080 {
            for col in 0..<1920 {
                // Checkered square on a mid-grey background: texture the motion search can follow.
                let inside = (440..<640).contains(row) && (x..<x + 200).contains(col)
                y[row * ys + col] = inside ? (((row - 440) / 25 + (col - x) / 25) % 2 == 0 ? 235 : 60) : 16
            }
        }
        let c = CVPixelBufferGetBaseAddressOfPlane(f, 1)!.assumingMemoryBound(to: UInt8.self)
        memset(c, 128, CVPixelBufferGetBytesPerRowOfPlane(f, 1) * 540)
        CVPixelBufferUnlockBaseAddress(f, [])
        CVBufferSetAttachment(f, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return f
    }

    /// Horizontal centre of the bright pixels.
    private func centreX(_ f: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(f, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(f, .readOnly) }
        let y = CVPixelBufferGetBaseAddressOfPlane(f, 0)!.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(f, 0)
        var sum = 0.0, weight = 0.0
        for row in stride(from: 440, to: 640, by: 4) {
            for col in 0..<CVPixelBufferGetWidth(f) {
                let w = max(0, Double(y[row * ys + col]) - 16)
                sum += w * Double(col); weight += w
            }
        }
        return weight > 0 ? sum / weight : -1
    }

    /// The real macOS interpolator: a textured square moving 40 px (a fast pan) lands halfway.
    @Test func systemInterpolatorPutsMotionHalfway() throws {
        guard #available(macOS 26.0, *), SystemFrameInterpolator.isSupported else { return }
        let engine = SystemFrameInterpolator()
        for i in 0..<5 { _ = engine.midpoint(square(at: 100 + i * 10), square(at: 140 + i * 10)) } // warm-up
        let a = square(at: 500), b = square(at: 540)
        let start = Date()
        let mid = try #require(engine.midpoint(a, b), "\(engine.lastError ?? "?")")
        let ms = Date().timeIntervalSince(start) * 1000
        print("interpolação 1080p: \(String(format: "%.1f", ms)) ms; centros", centreX(a), centreX(mid), centreX(b))
        let ca = centreX(a), cb = centreX(b), cm = centreX(mid)
        #expect(cb - ca > 30)
        #expect(abs(cm - (ca + cb) / 2) < (cb - ca) / 4) // halfway, give or take a quarter of the move
        // Speed depends on what else the GPU is doing (a running stream more than doubles it),
        // so it is only reported here; the app switches itself off when it is too slow.
        _ = ms
    }

    /// Decoder output has padding rows; it must still be accepted.
    @Test func paddedDecoderFramesAreAccepted() throws {
        guard #available(macOS 26.0, *), SystemFrameInterpolator.isSupported else { return }
        let decoded = try PixelChangeTests.decodeFixture()
        let engine = SystemFrameInterpolator()
        let mid = engine.midpoint(decoded[0], decoded[2])
        #expect(mid != nil, "\(engine.lastError ?? "?")")
        #expect(mid.map(CVPixelBufferGetWidth) == 320)
    }

    /// Split screen: left half from one frame, right half from the other, nothing lost between.
    @Test func splitScreenDrawsEachHalfFromItsOwnFrame() throws {
        func flat(_ luma: UInt8) -> CVPixelBuffer {
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
            let f = b!
            CVPixelBufferLockBaseAddress(f, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(f, 0), Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(f, 0) * 180)
            memset(CVPixelBufferGetBaseAddressOfPlane(f, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(f, 1) * 90)
            CVPixelBufferUnlockBaseAddress(f, [])
            return f
        }
        let renderer = try MetalRenderer()
        renderer.upscaling = false
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 180, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: d))
        let cb = try #require(renderer.makeCommandBuffer())
        renderer.encode(flat(235), into: target, commandBuffer: cb, columns: 0...0.5)   // white
        renderer.encode(flat(16), into: target, commandBuffer: cb, columns: 0.5...1)    // black
        cb.commit()
        cb.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: 320 * 4)
        target.getBytes(&px, bytesPerRow: 320 * 4, from: MTLRegionMake2D(0, 90, 320, 1), mipmapLevel: 0)
        #expect(px[10 * 4] > 240 && px[150 * 4] > 240)   // left half white
        #expect(px[170 * 4] < 15 && px[310 * 4] < 15)    // right half black
    }

    /// Regression: switching interpolation off made the video thread ask the layer for a
    /// drawable while a display link drove it, which throws and crashed the app.
    @Test func cyclingInterpolationOffKeepsDrawingSafely() throws {
        guard #available(macOS 26.0, *), SystemFrameInterpolator.isSupported else { return }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/30in60.hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let format = try #require(VideoPipeline.makeFormat(nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }, hevc: true))
        let samples = try nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) && (($0[0] >> 1) & 0x3F) < 32 }
            .map { try #require(VideoPipeline.makeSample([$0], format: format)) }

        let output = try MetalVideoOutput(upscaling: false, pacing: .immediate, fps: 60, interpolate: true)
        (output.layer as! CAMetalLayer).drawableSize = CGSize(width: 320, height: 180)
        for mode in [FrameInterpolation.Mode.compare, .off, .on, .compare, .off] {
            #expect(output.cycleInterpolation() == mode)
            for sample in samples { _ = output.display(sample, format: format, arrived: CACurrentMediaTime(), newest: true) }
        }
        #expect(output.takePacing().mode == "suave")
    }

    /// When newer frames are already waiting, a frame is decoded but not drawn, and counted.
    @Test func framesBehindAreDecodedButNotDrawn() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/30in60.hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let format = try #require(VideoPipeline.makeFormat(nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }, hevc: true))
        let samples = try nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) && (($0[0] >> 1) & 0x3F) < 32 }
            .map { try #require(VideoPipeline.makeSample([$0], format: format)) }
        let output = try MetalVideoOutput(upscaling: false, pacing: .immediate, fps: 60)
        (output.layer as! CAMetalLayer).drawableSize = CGSize(width: 320, height: 180)
        for (i, sample) in samples.enumerated() {
            // Every frame but the last arrives with another one already queued behind it.
            #expect(output.display(sample, format: format, arrived: CACurrentMediaTime(), newest: i == samples.count - 1))
        }
        #expect(output.takePacing().skipped == samples.count - 1)
    }
}

