import CoreVideo
import Metal
#if !targetEnvironment(simulator) // the iOS and tvOS simulators have no MetalFX
import MetalFX
#endif
import simd

/// Turns decoded YCbCr frames into RGB with Metal and optionally upscales them with
/// MetalFX ("Super Resolution") before drawing them letterboxed into the target.
///
/// HDR frames stay PQ-encoded in BT.2020: the target layer is tagged with the
/// ITU-R 2100 PQ colour space, so macOS maps them to the display's EDR range.
final class MetalRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let convertPipelines: [MTLPixelFormat: MTLRenderPipelineState]
    private let drawPipelines: [MTLPixelFormat: MTLRenderPipelineState]
    private let sampler: MTLSamplerState

    private var rgb: MTLTexture?
    private var upscaled: MTLTexture?
    #if !targetEnvironment(simulator)
    private var scaler: MTLFXSpatialScaler?
    #endif

    /// Upscale with MetalFX when the frame is shown larger than it was streamed.
    var upscaling = true
    /// How the 16:9 picture fills a window or screen of another shape.
    var scaling: VideoScaling = .fit
    /// Contrast-adaptive sharpening on the final picture, 0 (off) to 1.
    var sharpness: Float = 0
    /// HDR only: multiplies the real light level (1 = as the console sends it).
    var hdrBrightness: Float = 1

    /// Must match `DrawParams` in the shader.
    struct DrawParams {
        var sharpness: Float
        var hdrGain: Float
        var texel: SIMD2<Float>
    }

    /// Last frame's path, for the diagnostics panel ("MetalFX 1920→4112", "Bilinear").
    private(set) var lastPath = "—"

    static let workingFormats: [MTLPixelFormat] = [.bgra8Unorm, .rgba16Float]

    struct SetupError: Error, CustomStringConvertible { let description: String }

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw SetupError(description: "sem GPU Metal") }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw SetupError(description: "CVMetalTextureCache")
        }
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        self.device = device
        self.queue = queue
        textureCache = cache

        func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "lanplayQuad")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: d)
        }
        var convert: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        var draw: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for f in Self.workingFormats {
            convert[f] = try pipeline("ycbcrToRGB", f)
            draw[f] = try pipeline("drawTexture", f)
        }
        convertPipelines = convert
        drawPipelines = draw

        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { throw SetupError(description: "sampler") }
        self.sampler = sampler
    }

    #if targetEnvironment(simulator)
    var supportsUpscaling: Bool { false }
    #else
    var supportsUpscaling: Bool { MTLFXSpatialScalerDescriptor.supportsDevice(device) }
    #endif

    func makeCommandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// Encodes `frame` into `target`, placed according to `scaling` (black bars when it fits).
    /// `columns` limits the drawing to a vertical band of the target (fractions of its width),
    /// leaving the rest as it was: two calls side by side make a split-screen comparison.
    func encode(_ frame: CVPixelBuffer, into target: MTLTexture, commandBuffer: MTLCommandBuffer,
                columns: ClosedRange<Double> = 0...1) {
        let format = target.pixelFormat
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        guard let (luma, chroma) = planes(of: frame),
              let convert = convertPipelines[format], let draw = drawPipelines[format] else { return }

        // 1. YCbCr → RGB at stream resolution.
        let rgb = texture(&self.rgb, width: width, height: height, format: format)
        var matrix = Self.colorMatrix(for: frame)
        var full = SIMD4<Float>(-1, -1, 1, 1)
        if let pass = renderPass(rgb, clear: false),
           let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(convert)
            enc.setVertexBytes(&full, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            enc.setFragmentTexture(luma, index: 0)
            enc.setFragmentTexture(chroma, index: 1)
            enc.setFragmentBytes(&matrix, length: MemoryLayout<simd_float4x4>.size, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }

        // 2. Where the frame lands in the target (it may overflow the edges when zoomed).
        let fit = Self.place(source: (width, height), target: (target.width, target.height), scaling: scaling)
        var source: MTLTexture = rgb
        #if targetEnvironment(simulator)
        lastPath = "Bilinear \(width)→\(fit.width)"
        #else
        if upscaling, fit.width > width, fit.height > height,
           let scaler = scaler(input: rgb, outputWidth: fit.width, outputHeight: fit.height) {
            scaler.colorTexture = rgb
            scaler.outputTexture = upscaled
            scaler.inputContentWidth = width
            scaler.inputContentHeight = height
            scaler.encode(commandBuffer: commandBuffer)
            source = upscaled!
            lastPath = "MetalFX \(width)→\(fit.width)"
        } else {
            lastPath = "Bilinear \(width)→\(fit.width)"
        }
        #endif

        // 3. Draw into the target with black bars.
        var rect = Self.ndcRect(fit, target: (target.width, target.height))
        let whole = columns == 0...1
        if let pass = renderPass(target, clear: whole || columns.lowerBound == 0, keep: !whole),
           let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(draw)
            if !whole {
                let x0 = Int(columns.lowerBound * Double(target.width)), x1 = Int(columns.upperBound * Double(target.width))
                enc.setScissorRect(MTLScissorRect(x: x0, y: 0, width: max(1, x1 - x0), height: target.height))
            }
            enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            enc.setFragmentTexture(source, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            let pq = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
                == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
            var params = DrawParams(sharpness: max(0, min(1, sharpness)), hdrGain: pq ? hdrBrightness : 1,
                                    texel: SIMD2(1 / Float(source.width), 1 / Float(source.height)))
            enc.setFragmentBytes(&params, length: MemoryLayout<DrawParams>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }
    }

    /// Renders `frame` at its own size into a CGImage: 8-bit sRGB-ish BT.709 for SDR,
    /// 16-bit BT.2100 PQ for HDR (so an HDR-aware viewer shows the real highlights).
    func snapshot(_ frame: CVPixelBuffer, hdr: Bool) -> CGImage? {
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let format: MTLPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d), let cb = makeCommandBuffer() else { return nil }
        encode(frame, into: target, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()

        if hdr {
            var half = [Float16](repeating: 0, count: width * height * 4)
            target.getBytes(&half, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            var pixels = half.map { UInt16(max(0, min(1, Float($0))) * 65_535) }
            guard let space = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else { return nil }
            return pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)?
                    .makeImage()
            }
        }
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bgra, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let space = CGColorSpace(name: CGColorSpace.itur_709) else { return nil }
        return bgra.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .makeImage()
        }
    }

    // MARK: - Helpers

    private func planes(of frame: CVPixelBuffer) -> (MTLTexture, MTLTexture)? {
        let tenBit = CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        func plane(_ i: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            var tex: CVMetalTexture?
            let w = CVPixelBufferGetWidthOfPlane(frame, i), h = CVPixelBufferGetHeightOfPlane(frame, i)
            guard CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, frame, nil, format, w, h, i, &tex) == kCVReturnSuccess,
                  let tex else { return nil }
            return CVMetalTextureGetTexture(tex)
        }
        guard let y = plane(0, tenBit ? .r16Unorm : .r8Unorm),
              let c = plane(1, tenBit ? .rg16Unorm : .rg8Unorm) else { return nil }
        return (y, c)
    }

    private func texture(_ slot: inout MTLTexture?, width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture {
        if let t = slot, t.width == width, t.height == height, t.pixelFormat == format { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)!
        slot = t
        return t
    }

    #if !targetEnvironment(simulator)
    private func scaler(input: MTLTexture, outputWidth: Int, outputHeight: Int) -> MTLFXSpatialScaler? {
        guard supportsUpscaling else { return nil }
        let out = texture(&upscaled, width: outputWidth, height: outputHeight, format: input.pixelFormat)
        if let s = scaler, s.inputWidth == input.width, s.inputHeight == input.height,
           s.outputWidth == out.width, s.outputHeight == out.height, s.colorTextureFormat == input.pixelFormat {
            return s
        }
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = input.width
        d.inputHeight = input.height
        d.outputWidth = out.width
        d.outputHeight = out.height
        d.colorTextureFormat = input.pixelFormat
        d.outputTextureFormat = out.pixelFormat
        // Both SDR (gamma) and HDR (PQ) values are perceptually encoded in 0...1.
        d.colorProcessingMode = .perceptual
        scaler = d.makeSpatialScaler(device: device)
        return scaler
    }
    #endif

    /// `keep`: load what is already in the texture instead of discarding it (when not clearing).
    private func renderPass(_ texture: MTLTexture, clear: Bool, keep: Bool = false) -> MTLRenderPassDescriptor? {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = texture
        p.colorAttachments[0].loadAction = clear ? .clear : (keep ? .load : .dontCare)
        p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        p.colorAttachments[0].storeAction = .store
        return p
    }

    static func aspectFit(source: (Int, Int), target: (Int, Int)) -> (x: Int, y: Int, width: Int, height: Int) {
        place(source: source, target: target, scaling: .fit)
    }

    /// Fit: whole picture, bars on the sides that are left over. Zoom: fills the target and
    /// crops what overflows (the rect is larger than the target). Stretch: fills it exactly.
    static func place(source: (Int, Int), target: (Int, Int), scaling: VideoScaling) -> (x: Int, y: Int, width: Int, height: Int) {
        guard source.0 > 0, source.1 > 0, scaling != .stretch else { return (0, 0, target.0, target.1) }
        let sx = Double(target.0) / Double(source.0), sy = Double(target.1) / Double(source.1)
        let scale = scaling == .zoom ? max(sx, sy) : min(sx, sy)
        let w = Int((Double(source.0) * scale).rounded()), h = Int((Double(source.1) * scale).rounded())
        return ((target.0 - w) / 2, (target.1 - h) / 2, w, h)
    }

    /// Fit rect in normalized device coordinates: (left, bottom, right, top).
    private static func ndcRect(_ r: (x: Int, y: Int, width: Int, height: Int), target: (Int, Int)) -> SIMD4<Float> {
        let tw = Float(target.0), th = Float(target.1)
        let left = Float(r.x) / tw * 2 - 1, right = Float(r.x + r.width) / tw * 2 - 1
        let top = 1 - Float(r.y) / th * 2, bottom = 1 - Float(r.y + r.height) / th * 2
        return SIMD4(left, bottom, right, top)
    }

    // MARK: - Colour

    enum Matrix { case bt601, bt709, bt2020 }

    static func matrixKind(for frame: CVPixelBuffer) -> Matrix {
        let m = CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, nil) as? String
        if m == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String { return .bt2020 }
        if m == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String { return .bt601 }
        return .bt709
    }

    /// Limited-range YCbCr (as sampled from the planes, 0...1) → non-linear RGB, as one 4×4 matrix.
    static func colorMatrix(for frame: CVPixelBuffer) -> simd_float4x4 {
        let tenBit = CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        return colorMatrix(kind: matrixKind(for: frame), tenBit: tenBit)
    }

    static func colorMatrix(kind: Matrix, tenBit: Bool) -> simd_float4x4 {
        // 10-bit planes keep the value in the top 10 of 16 bits, so normalize against 65535.
        let yOffset: Float, yScale: Float, cOffset: Float, cScale: Float
        if tenBit {
            yOffset = 64 * 64 / 65535; yScale = 65535 / (876 * 64)
            cOffset = 512 * 64 / 65535; cScale = 65535 / (896 * 64)
        } else {
            yOffset = 16 / 255; yScale = 255 / 219
            cOffset = 128 / 255; cScale = 255 / 224
        }
        let (rv, gu, gv, bu): (Float, Float, Float, Float) = switch kind {
        case .bt601: (1.402, -0.344136, -0.714136, 1.772)
        case .bt709: (1.5748, -0.187324, -0.468124, 1.8556)
        case .bt2020: (1.4746, -0.164553, -0.571353, 1.8814)
        }
        // rgb = M · (y', cb', cr') with y' = (Y - yOffset)·yScale, c' = (C - cOffset)·cScale
        let m = simd_float3x3(columns: (
            SIMD3(yScale, yScale, yScale),
            SIMD3(0, gu * cScale, bu * cScale),
            SIMD3(rv * cScale, gv * cScale, 0)))
        let offset = -(m * SIMD3(yOffset, cOffset, cOffset))
        return simd_float4x4(columns: (
            SIMD4(m.columns.0, 0), SIMD4(m.columns.1, 0), SIMD4(m.columns.2, 0), SIMD4(offset, 1)))
    }

    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Varyings { float4 position [[position]]; float2 uv; };

    // Triangle strip over rect = (left, bottom, right, top) in NDC.
    vertex Varyings lanplayQuad(uint id [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
        float2 pos[4] = { float2(rect.x, rect.y), float2(rect.z, rect.y), float2(rect.x, rect.w), float2(rect.z, rect.w) };
        float2 uv[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };
        Varyings out;
        out.position = float4(pos[id], 0, 1);
        out.uv = uv[id];
        return out;
    }

    fragment float4 ycbcrToRGB(Varyings in [[stage_in]],
                               texture2d<float> luma [[texture(0)]],
                               texture2d<float> chroma [[texture(1)]],
                               constant float4x4 &matrix [[buffer(0)]],
                               sampler s [[sampler(0)]]) {
        float4 ycbcr = float4(luma.sample(s, in.uv).r, chroma.sample(s, in.uv).rg, 1);
        return float4(saturate((matrix * ycbcr).rgb), 1);
    }

    struct DrawParams { float sharpness; float hdrGain; float2 texel; };

    // SMPTE ST 2084 (PQ): signal 0...1 <-> linear light 0...1 (= 0...10000 nits).
    constant float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 pqToLinear(float3 v) {
        float3 p = pow(max(v, 0.0), 1.0 / m2);
        return pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1);
    }
    float3 linearToPQ(float3 l) {
        float3 p = pow(max(l, 0.0), m1);
        return pow((c1 + c2 * p) / (1.0 + c3 * p), m2);
    }

    fragment float4 drawTexture(Varyings in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]],
                                constant DrawParams &p [[buffer(0)]]) {
        float3 c = tex.sample(s, in.uv).rgb;
        if (p.sharpness > 0.0) {
            // AMD's contrast-adaptive sharpening: sharpen less where the contrast is already high,
            // so edges do not ring and noise is not boosted.
            float3 n = tex.sample(s, in.uv + float2(0, -p.texel.y)).rgb;
            float3 so = tex.sample(s, in.uv + float2(0, p.texel.y)).rgb;
            float3 e = tex.sample(s, in.uv + float2(p.texel.x, 0)).rgb;
            float3 w = tex.sample(s, in.uv + float2(-p.texel.x, 0)).rgb;
            float3 mn = min(c, min(min(n, so), min(e, w)));
            float3 mx = max(c, max(max(n, so), max(e, w)));
            float3 amp = sqrt(saturate(min(mn, 2.0 - mx) / max(mx, 1e-4)));
            float3 wgt = amp * (-1.0 / mix(8.0, 5.0, p.sharpness));
            c = saturate((c + (n + so + e + w) * wgt) / (1.0 + 4.0 * wgt));
        }
        if (p.hdrGain != 1.0) {
            c = linearToPQ(pqToLinear(c) * p.hdrGain);
        }
        return float4(c, 1);
    }
    """
}
