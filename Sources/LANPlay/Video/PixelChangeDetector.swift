import CoreVideo

/// Tells new images from repeated ones by looking at the decoded picture.
///
/// A 30 fps game streamed at 60 fps repeats every image once. The PS5 encoder may spend
/// spare bitrate refining a repeated frame, so it is not always small on the wire, but its
/// pixels barely move. This samples a 64×36 grid of luma values and calls the frame new when
/// enough samples changed by more than a few levels, which encoder refinement does not do.
final class PixelChangeDetector {
    static let columns = 64, rows = 36
    /// A sample "moved" when it changed by more than this, on a 0...255 scale.
    static let levelThreshold = 4
    /// The frame is new when at least this share of samples moved (0.5%, about 12 samples).
    static let movedShare = 0.005

    private var previous: [UInt8]?

    /// True when the picture changed since the previous call.
    func isChanged(_ frame: CVPixelBuffer) -> Bool {
        guard let samples = Self.sample(frame) else { return true }
        defer { previous = samples }
        guard let previous, previous.count == samples.count else { return true }
        var moved = 0
        for i in 0..<samples.count where abs(Int(samples[i]) - Int(previous[i])) > Self.levelThreshold {
            moved += 1
        }
        return Double(moved) >= Double(samples.count) * Self.movedShare
    }

    /// Luma on a grid, as 8-bit values (10-bit planes keep their top 8 bits).
    static func sample(_ frame: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(frame, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(frame, 0)
        let height = CVPixelBufferGetHeightOfPlane(frame, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let tenBit = CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        var out = [UInt8](repeating: 0, count: columns * rows)
        for r in 0..<rows {
            let y = (r * 2 + 1) * height / (rows * 2)
            let row = base.advanced(by: y * stride)
            for c in 0..<columns {
                let x = (c * 2 + 1) * width / (columns * 2)
                out[r * columns + c] = tenBit
                    ? UInt8(row.load(fromByteOffset: x * 2, as: UInt16.self) >> 8)
                    : row.load(fromByteOffset: x, as: UInt8.self)
            }
        }
        return out
    }
}
