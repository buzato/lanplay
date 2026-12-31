import AppKit
import SwiftUI
import Testing
@testable import LANPlay

/// Draws a screen in a window that is never shown and saves it as a PNG, to look at the screens without the app:
///   LANPLAY_SHOTS=<folder> LANPLAY_COVERS=<folder with TITLEID.bmp> swift test --filter Shots
/// Never build AppModel, PSNSession or PSNAppSession here: they read the Keychain and the network.
@MainActor enum Shots {
    static var folder: URL? { ProcessInfo.processInfo.environment["LANPLAY_SHOTS"].map { URL(fileURLWithPath: $0) } }

    static func cover(_ titleID: String) -> CGImage? {
        guard let dir = ProcessInfo.processInfo.environment["LANPLAY_COVERS"] else { return nil }
        return NSImage(contentsOfFile: "\(dir)/\(titleID).bmp")?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func save<V: View>(_ name: String, width: CGFloat = 1280, height: CGFloat = 800, _ view: V) async throws {
        guard let folder else { return }
        _ = NSApplication.shared
        let size = NSSize(width: width, height: height)
        let host = NSHostingView(rootView: view.frame(width: width, height: height).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400)) // tasks and first animations
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
        window.contentView = nil
        window.close()
    }
}

@MainActor @Suite struct LookShots {
    @Test func pieces() async throws {
        guard Shots.folder != nil else { return }
        let art = Shots.cover("PPSA01547") ?? Shots.cover("PPSA01325")
        let palette = art.map(LookPalette.from) ?? .own
        let nav = HomeNav(); nav.usingPad = true
        try await Shots.save("base", ZStack(alignment: .bottomLeading) {
            LookBackdrop(art: art)
            VStack(alignment: .leading, spacing: 20) {
                HStack { LookChip(title: "Jogar", on: true, quiet: true) {}; LookChip(title: "Biblioteca", quiet: true) {}; LookChip(title: "Todos", on: true) {}; LookChip(title: "PS5") {} }
                HStack(spacing: 12) {
                    Button("Abrir e jogar") {}.buttonStyle(LookButtonStyle(primary: true, focused: true))
                    Button("Só controle") {}.buttonStyle(LookButtonStyle())
                }
                HStack { CoverTile(image: art, name: "x", size: 130); CoverTile(image: nil, name: "Um jogo sem capa", size: 130) }
                PadHints(hints: [("✕", "Escolher"), ("L1 R1", "Trocar de aba")])
            }.padding(48)
        }.environment(\.look, palette).environmentObject(nav))
    }
}

@Suite struct LookTests {
    /// The light must read on the background, whatever the cover.
    @Test func paletteKeepsTheLightReadable() throws {
        for (r, g, b) in [(0.9, 0.1, 0.1), (0.1, 0.2, 0.9), (0.9, 0.9, 0.1), (0.4, 0.1, 0.5)] {
            let ctx = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let p = LookPalette.from(try #require(ctx.makeImage()))
            #expect(p != .own)
            #expect((LookPalette.luminance(p.luz) + 0.05) / (LookPalette.luminance(p.base) + 0.05) >= 7)
        }
    }
}
