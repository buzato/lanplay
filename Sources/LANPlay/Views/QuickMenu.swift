import SwiftUI

/// One line of the in-game menu.
struct QuickMenuItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    var value: String?
    /// Runs the item. Returns true when the menu should close afterwards.
    let run: () -> Bool
}

/// The in-game menu (PS + L1 or ⌘J): everything the app can change mid-game, driven by the
/// controller's D-pad (✕ choose, ○ close) or the mouse.
struct QuickMenuView: View {
    let title: String
    let items: [QuickMenuItem]
    let selection: Int
    var onSelect: (Int) -> Void

    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                .padding(.bottom, 6).padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let on = index == selection
                Button { onSelect(index) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 22).accessibilityHidden(true)
                        Text(item.title).fontWeight(.medium)
                        Spacer(minLength: 16)
                        if let value = item.value {
                            Text(value).foregroundStyle(on ? LookPalette.ink.opacity(0.8) : look.soft)
                        }
                    }
                    .font(.system(size: 14))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(on ? look.luzColor : .white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(on ? LookPalette.ink : .white)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            HStack(spacing: 16) {
                Text("↑ ↓ escolhe")
                Text("✕ confirma")
                Text("○ fecha")
            }
            .font(.system(size: 12)).foregroundStyle(look.soft)
            .padding(.top, 6).padding(.horizontal, 4)
        }
        .padding(16)
        .frame(width: 440)
        // Solid, never a material (see StreamPanel): it sits on the video.
        .background(look.baseColor.opacity(0.97), in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.14)) }
        .environment(\.colorScheme, .dark)
    }
}

/// Moves through the menu: D-pad up/down wraps around, ✕ / → / ← run the item, ○ / L1 / PS close.
enum QuickMenuNavigation {
    enum Effect: Equatable { case move(Int), run(Int), close, none }

    static func handle(_ button: PSButton, selection: Int, count: Int) -> Effect {
        guard count > 0 else { return .close }
        switch button {
        case .up: return .move((selection - 1 + count) % count)
        case .down: return .move((selection + 1) % count)
        case .cross, .right, .left: return .run(selection)
        case .circle, .l1, .ps, .options: return .close
        default: return .none
        }
    }
}
