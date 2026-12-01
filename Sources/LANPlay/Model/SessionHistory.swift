import Foundation

/// One finished session, for the history screen: totals plus one point per minute for charts.
struct SessionRecord: Codable, Identifiable, Equatable {
    struct Point: Codable, Equatable {
        var minute: Int
        var rttMs: Double
        var lossPct: Double
        var bitrateMbps: Double
        var fps: Double
    }

    var id = UUID()
    var console: String
    var game: String?
    var start: Date
    var seconds: Int
    var network: String          // "local" or "internet (PSN)"
    var avgRttMs: Double
    var maxRttMs: Double
    var avgLossPct: Double
    var avgBitrateMbps: Double
    var avgFps: Double
    var framesLost: Int
    var profile: String
    var points: [Point]
    /// The game's title ID, for its cover (older records lack it).
    var titleID: String?
    /// Average arrival → screen on the device (Metal outputs; older records lack it).
    var avgLocalMs: Double?

    /// Builds the record from the session's once-a-second snapshots. Nil for sessions under 10 s.
    static func summarize(console: String, game: String?, titleID: String? = nil,
                          history: [(time: Date, stats: StreamStats)]) -> SessionRecord? {
        guard history.count >= 10, let first = history.first, let last = history.last else { return nil }
        let stats = history.map(\.stats)
        func mean(_ f: (StreamStats) -> Double) -> Double { stats.map(f).reduce(0, +) / Double(stats.count) }
        let start = first.time
        let byMinute = Dictionary(grouping: history) { Int($0.time.timeIntervalSince(start) / 60) }
        let points = byMinute.keys.sorted().map { minute -> Point in
            let s = byMinute[minute]!.map(\.stats)
            func m(_ f: (StreamStats) -> Double) -> Double { s.map(f).reduce(0, +) / Double(s.count) }
            return Point(minute: minute, rttMs: m(\.rttMs), lossPct: m(\.packetLossPct),
                         bitrateMbps: m(\.bitrateMbps), fps: m { Double($0.fps) })
        }
        return SessionRecord(console: console, game: game, start: start,
                             seconds: Int(last.time.timeIntervalSince(start)) + 1, network: last.stats.network,
                             avgRttMs: mean(\.rttMs), maxRttMs: stats.map(\.rttMs).max() ?? 0,
                             avgLossPct: mean(\.packetLossPct), avgBitrateMbps: mean(\.bitrateMbps),
                             avgFps: mean { Double($0.fps) }, framesLost: last.stats.totalFramesLost,
                             profile: last.stats.profile, points: points, titleID: titleID,
                             avgLocalMs: Self.localLatency(stats))
    }

    /// Mean of the per-second arrival → screen averages, when the output measured them.
    static func localLatency(_ stats: [StreamStats]) -> Double? {
        let values = stats.compactMap { $0.pacing.latency?.avgMs }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Time played per game, most played first (sessions without a game are left out).
    struct GameTotal: Identifiable, Equatable {
        var name: String
        var titleID: String?
        var seconds: Int
        var sessions: Int
        var last: Date
        var id: String { name }
    }

    static func totals(_ records: [SessionRecord]) -> [GameTotal] {
        var out: [String: GameTotal] = [:]
        for r in records {
            guard let name = r.game, !name.isEmpty else { continue }
            var t = out[name] ?? GameTotal(name: name, titleID: nil, seconds: 0, sessions: 0, last: r.start)
            t.seconds += r.seconds
            t.sessions += 1
            t.last = max(t.last, r.start)
            t.titleID = t.titleID ?? r.titleID
            out[name] = t
        }
        return out.values.sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }

    /// The title ID of what a session played: the console's last seen game when the names match.
    static func titleID(game: String?, console: Console, presence: PSNPresence.Game?) -> String? {
        guard let game else { return nil }
        if console.lastGame?.name == game { return console.lastGame?.titleID }
        if presence?.name == game { return presence?.titleID }
        return nil
    }
}

/// Saved sessions, newest first, in ~/Library/Application Support/LANPlay/history.json.
@MainActor
final class SessionHistory: ObservableObject {
    static let shared = SessionHistory()
    static let limit = 300

    @Published private(set) var records: [SessionRecord] = []
    private let url: URL

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LANPlay/history.json")
        if let data = try? Data(contentsOf: self.url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            records = (try? decoder.decode([SessionRecord].self, from: data)) ?? []
        }
    }

    func add(_ record: SessionRecord) {
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
    }

    func clear() {
        records = []
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
