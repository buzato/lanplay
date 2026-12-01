import CoreMedia
import Foundation
import Metal
import Testing
import simd
@testable import LANPlay

/// Decodes the fixtures through the real path (VideoToolbox → Metal) and checks the pixels.
@Suite struct MetalRendererTests {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)"))
    }

    private func decode(_ name: String) throws -> CVPixelBuffer {
        let nals = AnnexB.split(try fixture(name))
        let sets = nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }
        let payload = nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) }
        let format = try #require(VideoPipeline.makeFormat(sets, hevc: true))
        let sample = try #require(VideoPipeline.makeSample(payload, format: format))
        return try #require(try HardwareDecoder(format: format).decode(sample))
    }

    private func render(_ frame: CVPixelBuffer, width: Int, height: Int, format: MTLPixelFormat,
                        upscaling: Bool) throws -> (MetalRenderer, MTLTexture) {
        let r = try MetalRenderer()
        r.upscaling = upscaling
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = try #require(r.device.makeTexture(descriptor: d))
        let cb = try #require(r.makeCommandBuffer())
        r.encode(frame, into: target, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        #expect(cb.status == .completed)
        return (r, target)
    }

    @Test func sdrColoursMatchFFmpeg() throws {
        let frame = try decode("sdr.hevc")
        #expect(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let (_, tex) = try render(frame, width: 320, height: 180, format: .bgra8Unorm, upscaling: false)
        var bgra = [UInt8](repeating: 0, count: 320 * 180 * 4)
        tex.getBytes(&bgra, bytesPerRow: 320 * 4, from: MTLRegionMake2D(0, 0, 320, 180), mipmapLevel: 0)
        let ref = [UInt8](try fixture("sdr-reference.rgb"))
        var total = 0
        for p in 0..<(320 * 180) {
            total += abs(Int(bgra[p * 4 + 2]) - Int(ref[p * 3]))
            total += abs(Int(bgra[p * 4 + 1]) - Int(ref[p * 3 + 1]))
            total += abs(Int(bgra[p * 4]) - Int(ref[p * 3 + 2]))
        }
        let mean = Double(total) / Double(320 * 180 * 3)
        #expect(mean < 3, "diferença média por canal: \(mean)")
    }

    @Test func upscalesWithMetalFXAndLetterboxes() throws {
        let frame = try decode("sdr.hevc")
        // 16:9 frame into a 16:10 target: bars top and bottom.
        let (r, tex) = try render(frame, width: 1600, height: 1000, format: .bgra8Unorm, upscaling: true)
        if r.supportsUpscaling {
            #expect(r.lastPath == "MetalFX 320→1600")
        } else {
            #expect(r.lastPath == "Bilinear 320→1600")
        }
        var px = [UInt8](repeating: 0, count: 4)
        tex.getBytes(&px, bytesPerRow: 4, from: MTLRegionMake2D(800, 5, 1, 1), mipmapLevel: 0)
        #expect(px[0] == 0 && px[1] == 0 && px[2] == 0) // black bar
        tex.getBytes(&px, bytesPerRow: 4, from: MTLRegionMake2D(800, 500, 1, 1), mipmapLevel: 0)
        #expect(Int(px[0]) + Int(px[1]) + Int(px[2]) > 0) // picture
    }

    @Test func hdrDecodesToTenBitPQ() throws {
        let frame = try decode("hdr10.hevc")
        #expect(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        #expect(MetalRenderer.matrixKind(for: frame) == .bt2020)
        let transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        #expect(transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        let (_, tex) = try render(frame, width: 320, height: 180, format: .rgba16Float, upscaling: false)
        var half = [Float16](repeating: 0, count: 320 * 180 * 4)
        tex.getBytes(&half, bytesPerRow: 320 * 8, from: MTLRegionMake2D(0, 0, 320, 180), mipmapLevel: 0)
        let values = half.enumerated().filter { $0.offset % 4 != 3 }.map { Float($0.element) }
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(values.max()! > 0.5) // bright parts of the test pattern survive
    }

    @Test func colorMatrixMapsReferencePoints() {
        let m = MetalRenderer.colorMatrix(kind: .bt709, tenBit: false)
        func rgb(_ y: Float, _ cb: Float, _ cr: Float) -> SIMD3<Float> {
            let v = m * SIMD4(y / 255, cb / 255, cr / 255, 1)
            return SIMD3(v.x, v.y, v.z)
        }
        let black = rgb(16, 128, 128), white = rgb(235, 128, 128)
        #expect(abs(black.x) < 1e-4 && abs(black.y) < 1e-4 && abs(black.z) < 1e-4)
        #expect(abs(white.x - 1) < 1e-4 && abs(white.y - 1) < 1e-4 && abs(white.z - 1) < 1e-4)
    }
}

/// A 30 fps source encoded at 60 fps (every image twice), decoded through the real path.
@Suite struct PixelChangeTests {
    private func frames() throws -> [CVPixelBuffer] { try Self.decodeFixture() }

    static func decodeFixture() throws -> [CVPixelBuffer] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/30in60.hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let sets = nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }
        let format = try #require(VideoPipeline.makeFormat(sets, hevc: true))
        let decoder = try HardwareDecoder(format: format)
        // One slice per frame in this fixture; skip SEI/AUD (types 35, 39, 40).
        let slices = nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) && (($0[0] >> 1) & 0x3F) < 32 }
        return try slices.map { slice in
            let sample = try #require(VideoPipeline.makeSample([slice], format: format))
            return try #require(decoder.decode(sample))
        }
    }

    @Test func findsTheRepeatedImages() throws {
        let decoded = try frames()
        #expect(decoded.count == 8)
        let detector = PixelChangeDetector()
        let changed = decoded.map { detector.isChanged($0) }
        #expect(changed == [true, false, true, false, true, false, true, false])
    }

    @Test func sameFrameTwiceIsNotNew() throws {
        let f = try frames()[0]
        let detector = PixelChangeDetector()
        #expect(detector.isChanged(f))
        #expect(!detector.isChanged(f))
    }
}
