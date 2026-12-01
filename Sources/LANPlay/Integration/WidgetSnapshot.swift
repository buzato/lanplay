import Foundation

/// What the widgets show, written by the app into the App Group container (the widget is
/// sandboxed and cannot reach the console or the app's own files).
struct WidgetSnapshot: Codable, Equatable {
    var console: String
    var state: String          // "on", "standby", "away"
    var game: String?
    var titleID: String?
    var since: Date?
    var updated: Date

    static let fileName = "widget.json"
    static let coverName = "widget-cover.img"

    /// The App Group shared by the app and its widgets: "<TEAMID>.dev.buzato.lanplay", read from
    /// the Info.plist (Xcode fills in the team) so it works for any signing team.
    static var groupID: String? { Bundle.main.object(forInfoDictionaryKey: "LANPlayAppGroup") as? String }

    static var container: URL? {
        guard let groupID, !groupID.isEmpty, !groupID.hasPrefix(".") else { return nil } // unsigned build: no team
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    static func load() -> WidgetSnapshot? {
        guard let url = container?.appendingPathComponent(fileName), let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    static var coverURL: URL? { container?.appendingPathComponent(coverName) }
}
