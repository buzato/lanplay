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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).padding(.bottom, 6)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { onSelect(index) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 22)
                        Text(item.title)
                        Spacer(minLength: 16)
                        if let value = item.value {
                            Text(value).foregroundStyle(index == selection ? .white.opacity(0.85) : .secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == selection ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(index == selection ? .white : .primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("↑↓ escolhe · ✕ confirma · ○ fecha").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
        }
        .padding(18)
        .frame(width: 380)
        .background(StreamPanel.fill, in: RoundedRectangle(cornerRadius: 16))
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
