// Draws the LANPlay icon (1024×1024, full bleed: macOS and iOS round the corners themselves)
// and writes every size the asset catalog needs. Run: swift scripts/make-icon.swift
import AppKit

let out = URL(fileURLWithPath: "apple/Resources/Assets.xcassets/AppIcon.appiconset")
let size: CGFloat = 1024

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let cg = NSGraphicsContext.current!.cgContext
    cg.scaleBy(x: CGFloat(px) / size, y: CGFloat(px) / size)

    // Background: navy to PlayStation blue, top-left to bottom-right.
    let colors = [CGColor(red: 0.02, green: 0.09, blue: 0.20, alpha: 1), CGColor(red: 0.0, green: 0.36, blue: 0.78, alpha: 1)]
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

    // Soft light behind the symbol.
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [CGColor(red: 0.45, green: 0.75, blue: 1, alpha: 0.35), CGColor(red: 0.45, green: 0.75, blue: 1, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    cg.drawRadialGradient(glow, startCenter: CGPoint(x: 430, y: 512), startRadius: 0,
                          endCenter: CGPoint(x: 430, y: 512), endRadius: 520, options: [])

    // Play triangle with rounded corners.
    let tri = CGMutablePath()
    let a = CGPoint(x: 300, y: 300), b = CGPoint(x: 300, y: 724), c = CGPoint(x: 640, y: 512)
    tri.move(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
    tri.addArc(tangent1End: b, tangent2End: c, radius: 60)
    tri.addArc(tangent1End: c, tangent2End: a, radius: 60)
    tri.addArc(tangent1End: a, tangent2End: b, radius: 60)
    tri.closeSubpath()
    cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(gray: 0, alpha: 0.35))
    cg.setFillColor(CGColor(gray: 1, alpha: 1))
    cg.addPath(tri)
    cg.fillPath()

    // Three signal arcs to the right of the triangle.
    cg.setShadow(offset: .zero, blur: 0, color: nil)
    cg.setLineCap(.round)
    for (i, r) in [CGFloat(110), 190, 270].enumerated() {
        cg.setStrokeColor(CGColor(gray: 1, alpha: 0.95 - CGFloat(i) * 0.22))
        cg.setLineWidth(52)
        cg.addArc(center: CGPoint(x: 560, y: 512), radius: r, startAngle: -.pi / 4.2, endAngle: .pi / 4.2, clockwise: false)
        cg.strokePath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for s in scales {
        let name = "mac-\(pt)@\(s)x.png"
        try! render(pt * s).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(s)x", "filename": name])
    }
}
try! render(1024).write(to: out.appendingPathComponent("ios-1024.png"))
images.append(["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "ios-1024.png"])
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
try! Data(#"{"info":{"version":1,"author":"xcode"}}"#.utf8)
    .write(to: out.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Ícone gerado em \(out.path)")
