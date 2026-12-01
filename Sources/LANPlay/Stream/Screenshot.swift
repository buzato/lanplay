import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Screenshot {
    static var folder: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("LANPlay")
    }

    /// Writes the image and returns where it went. HDR frames go to HEIC, which keeps the PQ signal.
    static func save(_ image: CGImage, hdr: Bool, game: String?, date: Date = Date()) -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "\(game ?? "LANPlay") \(f.string(from: date)).\(hdr ? "heic" : "png")"
        let url = folder.appendingPathComponent(name)
        let type = (hdr ? UTType.heic : UTType.png).identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? url : nil
    }
}
