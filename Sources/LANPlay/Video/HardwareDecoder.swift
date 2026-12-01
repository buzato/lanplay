import CoreMedia
import CoreVideo
import VideoToolbox

/// Hardware H.264/HEVC decoding into Metal-readable pixel buffers (IOSurface backed, no copy).
/// Decodes synchronously on the caller's queue, so each frame is ready as soon as `decode` returns.
final class HardwareDecoder {
    enum Failure: Error { case session(OSStatus) }

    let format: CMVideoFormatDescription
    let tenBit: Bool
    private var session: VTDecompressionSession?

    init(format: CMVideoFormatDescription) throws {
        self.format = format
        tenBit = Self.isTenBit(format)
        session = try Self.makeSession(format: format, tenBit: tenBit)
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// 10-bit streams (HEVC Main10, used for HDR) decode to 10-bit buffers so no precision is lost.
    static func isTenBit(_ format: CMVideoFormatDescription) -> Bool {
        if let bits = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int {
            return bits > 8
        }
        return VideoPipeline.dynamicRange(of: format) != "SDR"
    }

    private static func makeSession(format: CMVideoFormatDescription, tenBit: Bool) throws -> VTDecompressionSession {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: tenBit
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        let spec: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true,
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: spec as CFDictionary,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &session)
        guard status == noErr, let session else { throw Failure.session(status) }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return session
    }

    /// Returns the decoded frame, or nil when the decoder needs a keyframe to continue.
    func decode(_ sample: CMSampleBuffer) -> CVPixelBuffer? {
        if session == nil { session = try? Self.makeSession(format: format, tenBit: tenBit) }
        guard let session else { return nil }
        var result: CVPixelBuffer?
        var callbackStatus: OSStatus = noErr
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            callbackStatus = status
            result = image
        }
        if status == kVTInvalidSessionErr {
            // The session dies when the GPU changes or the Mac sleeps; rebuild it on the next frame.
            VTDecompressionSessionInvalidate(session)
            self.session = nil
            return nil
        }
        guard status == noErr, callbackStatus == noErr else { return nil }
        return result
    }
}
