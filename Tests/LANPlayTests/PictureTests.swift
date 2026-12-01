import CoreVideo
import Foundation
import Metal
import Testing
@testable import LANPlay

@Suite struct PictureTests {
    /// 320×180 frame whose luma ramps from `left` to `right` over a few columns in the middle.
    private func edge(_ left: UInt8, _ right: UInt8, pq: Bool = false) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
        let f = b!
        CVPixelBufferLockBaseAddress(f, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(f, 0)!.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(f, 0)
        for row in 0..<180 {
            for col in 0..<320 {
                let t = Double(max(0, min(4, col - 158))) / 4 // soft 4-pixel edge at x 158...162
                y[row * ys + col] = UInt8(Double(left) + (Double(right) - Double(left)) * t)
            }
        }
        memset(CVPixelBufferGetBaseAddressOfPlane(f, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(f, 1) * 90)
        CVPixelBufferUnlockBaseAddress(f, [])
        CVBufferSetAttachment(f, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        if pq {
            CVBufferSetAttachment(f, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        }
        return f
    }

    /// Renders and returns one row of red values (0...1).
    private func row(_ frame: CVPixelBuffer, configure: (MetalRenderer) -> Void) throws -> [Float] {
        let r = try MetalRenderer()
        r.upscaling = false
        configure(r)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 320, height: 180, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        let target = try #require(r.device.makeTexture(descriptor: d))
        let cb = try #require(r.makeCommandBuffer())
        r.encode(frame, into: target, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        var half = [Float16](repeating: 0, count: 320 * 4)
        target.getBytes(&half, bytesPerRow: 320 * 8, from: MTLRegionMake2D(0, 90, 320, 1), mipmapLevel: 0)
        return (0..<320).map { Float(half[$0 * 4]) }
    }

    @Test func sharpeningSteepensEdgesAndLeavesFlatAreasAlone() throws {
        let frame = edge(60, 180)
        let soft = try row(frame) { $0.sharpness = 0 }
        let sharp = try row(frame) { $0.sharpness = 1 }
        // Flat areas stay the same.
        #expect(abs(soft[20] - sharp[20]) < 0.002 && abs(soft[300] - sharp[300]) < 0.002)
        // Where the ramp starts the dark side gets darker, where it ends the bright side brighter
        // (inside a straight ramp there is nothing to sharpen).
        #expect(sharp[158] < soft[158] - 0.005)
        #expect(sharp[162] > soft[162] + 0.005)
    }

    @Test func hdrBrightnessScalesTheRealLight() throws {
        func toLinear(_ v: Double) -> Double {
            let p = pow(v, 1 / 78.84375)
            return pow(max(p - 0.8359375, 0) / (18.8515625 - 18.6875 * p), 1 / 0.1593017578125)
        }
        let frame = edge(120, 120, pq: true)
        let base = try row(frame) { _ in }[100]
        let double = try row(frame) { $0.hdrBrightness = 2 }[100]
        #expect(abs(toLinear(Double(double)) / toLinear(Double(base)) - 2) < 0.05)
        // An SDR frame ignores the HDR setting.
        let sdr = edge(120, 120)
        #expect(try row(sdr) { _ in }[100] == row(sdr) { $0.hdrBrightness = 2 }[100])
    }
}

struct LatencyTrackerTests {
    @Test func averageAndP95() {
        let l = LatencyTracker.summarize(shown: (1...20).map(Double.init), decode: [2, 4])
        #expect(l?.avgMs == 10.5)
        #expect(l?.p95Ms == 19)
        #expect(l?.decodeMs == 3)
        #expect(LatencyTracker.summarize(shown: [], decode: [1]) == nil)
    }

    @Test func ignoresImpossibleSamples() {
        let t = LatencyTracker()
        t.frameShown(arrived: 10, presented: 9)      // presented before arriving
        t.frameShown(arrived: 10, presented: 12)     // a 2 s stall
        t.frameShown(arrived: 10, presented: 10.016)
        #expect(t.take().map { Int($0.avgMs.rounded()) } == 16)
        #expect(t.take() == nil)
    }

    @Test func arrivalTravelsWithTheFrame() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try #require(buffer)
        #expect(FrameClock.arrival(of: frame) == nil)
        FrameClock.stamp(frame, arrived: 123.5)
        #expect(FrameClock.arrival(of: frame) == 123.5)
    }
}
