#if os(macOS)
import AppKit
#endif
import SwiftUI

// LANPlay's look, the same as on Windows: the chosen game's cover lights the whole window, its colours
// paint the buttons, and the pages (Jogar, Biblioteca, Sessões, Ajustes) are tabs, not sheets.

// MARK: - Colours

/// Three colours taken from a cover: the background, a step above it, and the light.
struct LookPalette: Equatable {
    var base = SIMD3<Double>(0.050, 0.078, 0.130)
    var mid = SIMD3<Double>(0.106, 0.165, 0.259)
    var luz = SIMD3<Double>(0.560, 0.760, 1.0)

    static let own = LookPalette()

    var baseColor: Color { Self.color(base) }
    var midColor: Color { Self.color(mid) }
    var luzColor: Color { Self.color(luz) }
    /// Secondary text.
    var soft: Color { Self.color(mid + (SIMD3(repeating: 1) - mid) * 0.74) }
    /// Text on the light and on white.
    static let ink = Color(red: 21 / 255, green: 19 / 255, blue: 26 / 255)

    private static func color(_ c: SIMD3<Double>) -> Color { Color(red: c.x, green: c.y, blue: c.z) }

    /// The palette of a cover; a picture without colour keeps LANPlay's own. Safe on any thread.
    static func from(_ image: CGImage) -> LookPalette {
        let side = 64
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return .own }
        // The vivid colour that fills the most of the picture, by hue.
        var bins = [(weight: Double, h: Double, s: Double)](repeating: (0, 0, 0), count: 18)
        var left = SIMD3<Double>(repeating: 0), leftCount = 0.0
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let c = SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2])) / 255
                let (h, s, v) = hsv(c), k = s * s * v, b = min(17, Int(h * 18))
                bins[b].weight += k; bins[b].h += h * k; bins[b].s += s * k
                if x < side * 3 / 10 { left += c; leftCount += 1 }
            }
        }
        guard let best = bins.max(by: { $0.weight < $1.weight }), best.weight > 0.0001 else { return .own }
        let hue = best.h / best.weight, sat = best.s / best.weight
        // The background continues the left edge of the cover, darkened.
        var (lh, ls, _) = hsv(left / leftCount)
        if ls < 0.12 { lh = hue; ls = 0.25 }
        var p = LookPalette()
        p.base = rgb(h: lh, s: min(0.62, ls + 0.15), v: 0.13)
        p.mid = rgb(h: lh, s: min(0.60, ls + 0.10), v: 0.26)
        // The light: lightened until it reads on the background (8:1).
        var l = 0.6
        let s = min(max(sat, 0.35), 0.8)
        p.luz = rgb(h: hue, l: l, s: s)
        while (luminance(p.luz) + 0.05) / (luminance(p.base) + 0.05) < 8, l < 0.92 {
            l += 0.02
            p.luz = rgb(h: hue, l: l, s: s)
        }
        return p
    }

    private static func hsv(_ c: SIMD3<Double>) -> (Double, Double, Double) {
        let hi = c.max(), lo = c.min(), d = hi - lo
        guard hi > 0, d > 0 else { return (0, 0, hi) }
        var h = c.x == hi ? (c.y - c.z) / d : c.y == hi ? 2 + (c.z - c.x) / d : 4 + (c.x - c.y) / d
        h /= 6
        return (h < 0 ? h + 1 : h, d / hi, hi)
    }

    private static func rgb(h: Double, s: Double, v: Double) -> SIMD3<Double> {
        func f(_ n: Double) -> Double {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        return SIMD3(f(5), f(3), f(1))
    }

    private static func rgb(h: Double, l: Double, s: Double) -> SIMD3<Double> {
        func f(_ n: Double) -> Double {
            let k = (n + h * 12).truncatingRemainder(dividingBy: 12)
            return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
        }
        return SIMD3(f(0), f(8), f(4))
    }

    static func luminance(_ c: SIMD3<Double>) -> Double {
        func l(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * l(c.x) + 0.7152 * l(c.y) + 0.0722 * l(c.z)
    }
}

private struct LookKey: EnvironmentKey { static let defaultValue = LookPalette.own }
extension EnvironmentValues {
    /// The colours of the page now; read it with `@Environment(\.look) private var look`.
    var look: LookPalette {
        get { self[LookKey.self] }
        set { self[LookKey.self] = newValue }
    }
}

// MARK: - Pages and the controller

enum HomeTab: Int, CaseIterable, Identifiable {
    case play, library, sessions, settings
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .play: "Jogar"
        case .library: "Biblioteca"
        case .sessions: "Sessões"
        case .settings: "Ajustes"
        }
    }
}

/// Which page is on, and who gets the controller's buttons there. L1/R1 change pages; the rest goes
/// to `onButton`, set by the page on screen. Ignored with a sheet open or with LANPlay in the background
/// (the controller also reports there, and the player may be using it in another app).
@MainActor
final class HomeNav: ObservableObject {
    @Published var tab = HomeTab.play
    /// The controller was the last thing used: show where it is, and the button hints.
    @Published var usingPad = false
    /// A sheet or dialog is over the page.
    @Published var covered = false
    /// The category Ajustes should open at (SettingsCategory's raw value); the page clears it.
    @Published var settingsCategory: String?
    /// What ○ does with a sheet over the page, by who opens them; the rest of the controller waits.
    var onClose: [String: () -> Void] = [:]
    /// Keyed by page, so a page leaving the screen cannot take the handler of the one arriving.
    var onButton: [HomeTab: (PSButton) -> Void] = [:]

    /// The controller also reports with another app in front, or with the window closed.
    var inFront: () -> Bool = {
        #if os(macOS)
        return NSApp.map { $0.isActive && $0.mainWindow != nil } ?? true
        #else
        return true
        #endif
    }

    func press(_ button: PSButton) {
        guard inFront() else { return }
        if covered {
            if button == .circle { onClose.values.forEach { $0() } }
            return
        }
        if !usingPad {
            usingPad = true
            // Outside Jogar nothing showed where the controller was: the first press only shows it.
            if tab != .play, ![.l1, .r1, .circle].contains(button) { return }
        }
        switch button {
        case .l1: move(-1)
        case .r1: move(1)
        default: onButton[tab]?(button)
        }
    }

    func move(_ by: Int) {
        let n = HomeTab.allCases.count
        tab = HomeTab(rawValue: (tab.rawValue + by + n) % n) ?? .play
    }

    func openSettings(_ category: String) {
        settingsCategory = category
        tab = .settings
    }
}

// MARK: - Pieces

/// The cover at the right, fading to the left and downwards into the background.
struct LookBackdrop: View {
    @Environment(\.look) private var look
    var art: CGImage?
    /// 1 on Jogar; about 0.25 behind lists.
    var strength = 1.0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                look.baseColor
                if let art {
                    Image(decorative: art, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width * 0.64, height: geo.size.height * 0.70, alignment: .top)
                        .clipped()
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.35), location: 0.22),
                                                     .init(color: .black, location: 0.55)], startPoint: .leading, endPoint: .trailing))
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                        .opacity(strength)
                        .id(ObjectIdentifier(art))
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The white ring around what the controller is on.
struct PadRing: ViewModifier {
    var on: Bool
    var radius: CGFloat
    func body(content: Content) -> some View {
        content.overlay {
            if on { RoundedRectangle(cornerRadius: radius + 5, style: .circular).stroke(.white, lineWidth: 3).padding(-5) }
        }
    }
}
extension View {
    func padRing(_ on: Bool, radius: CGFloat) -> some View { modifier(PadRing(on: on, radius: radius)) }
}

/// The big rounded buttons: filled with the light when `primary`.
struct LookButtonStyle: ButtonStyle {
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled
    var primary = false
    var focused = false
    var height: CGFloat = 50

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, style: self, look: look, enabled: enabled) }

    private struct Face: View {
        let configuration: Configuration, style: LookButtonStyle, look: LookPalette, enabled: Bool
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: style.height >= 44 ? 16 : 14, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, style.height >= 44 ? 24 : 16).frame(height: style.height)
                .foregroundStyle(style.primary ? LookPalette.ink : .white)
                .background(style.primary ? look.luzColor : look.midColor.opacity(0.92), in: Capsule())
                .overlay { if hover, enabled { Capsule().fill(.white.opacity(style.primary ? 0.22 : 0.10)) } }
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
                .contentShape(Capsule())
                .padRing(style.focused, radius: style.height / 2)
                #if !os(tvOS)
                .onHover { hover = $0 }
                #endif
        }
    }
}

/// A small pill that can be on (filters, page tabs).
struct LookChip: View {
    @Environment(\.look) private var look
    let title: String
    var on = false
    var focused = false
    /// Tabs use the quiet step instead of the light.
    var quiet = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 16).frame(height: 34)
                .foregroundStyle(on ? (quiet ? .white : LookPalette.ink) : quiet ? look.soft : .white)
                .background(on ? (quiet ? look.midColor : look.luzColor) : quiet ? .clear : look.midColor.opacity(0.7), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padRing(focused, radius: 17)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A square cover, or the game's name when there is none.
struct CoverTile: View {
    @Environment(\.look) private var look
    var image: CGImage?
    var name: String
    var size: CGFloat
    var radius: CGFloat = 12

    var body: some View {
        ZStack {
            look.midColor
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
            } else {
                Text(name).font(.system(size: max(11, size * 0.095), weight: .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(4).padding(size * 0.08)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// The controller's hints at the bottom; shown only while the controller is in use.
struct PadHints: View {
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look
    let hints: [(key: String, label: String)]

    var body: some View {
        if nav.usingPad {
            HStack(spacing: 22) {
                ForEach(hints, id: \.key) { hint in
                    HStack(spacing: 8) {
                        Text(hint.key).font(.system(size: 12, weight: .bold)).foregroundStyle(LookPalette.ink)
                            .padding(.horizontal, 8).frame(minWidth: 24, minHeight: 24).background(.white, in: Capsule())
                        Text(hint.label).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 48).frame(height: 44)
            .background(look.baseColor.opacity(0.85))
            .accessibilityHidden(true)
        }
    }
}
