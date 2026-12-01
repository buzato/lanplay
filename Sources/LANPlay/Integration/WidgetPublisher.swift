import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Keeps the widget snapshot current: writes it when something the widget shows changes and
/// asks WidgetKit to redraw.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()
    private var lastKey = ""

    func publish(console: String, state: String, game: String?, titleID: String?, since: Date?, cover: Data?) {
        guard let dir = WidgetSnapshot.container else { return }
        let key = [console, state, game ?? "", titleID ?? "", since.map { "\($0.timeIntervalSince1970)" } ?? "", cover == nil ? "" : "c"].joined(separator: "|")
        guard key != lastKey else { return } // nothing the widget shows has changed
        let snap = WidgetSnapshot(console: console, state: state, game: game, titleID: titleID, since: since, updated: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snap) else { return }
        try? data.write(to: dir.appendingPathComponent(WidgetSnapshot.fileName), options: .atomic)
        let url = dir.appendingPathComponent(WidgetSnapshot.coverName)
        if let cover { try? cover.write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
        lastKey = key
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
