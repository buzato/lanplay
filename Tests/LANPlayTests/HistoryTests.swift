import Foundation
import Testing
@testable import LANPlay

@MainActor @Suite struct HistoryTests {
    private func history(seconds: Int) -> [(time: Date, stats: StreamStats)] {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return (0..<seconds).map { i in
            var s = StreamStats()
            s.rttMs = i < 60 ? 5 : 15         // second minute is slower
            s.packetLossPct = i < 60 ? 0 : 1
            s.bitrateMbps = 40
            s.fps = 60
            s.totalFramesLost = i / 30
            s.profile = "1920×1080 @ 60 · 50 Mbps"
            return (start.addingTimeInterval(Double(i)), s)
        }
    }

    @Test func summaryHasTotalsAndOnePointPerMinute() throws {
        let r = try #require(SessionRecord.summarize(console: "PS5", game: "Astro Bot", history: history(seconds: 120)))
        #expect(r.seconds == 120 && r.game == "Astro Bot")
        #expect(abs(r.avgRttMs - 10) < 0.001 && r.maxRttMs == 15)
        #expect(abs(r.avgLossPct - 0.5) < 0.001)
        #expect(r.framesLost == 3)
        #expect(r.points.count == 2 && r.points[0].rttMs == 5 && r.points[1].rttMs == 15)
        #expect(SessionRecord.summarize(console: "PS5", game: nil, history: history(seconds: 5)) == nil)
    }

    @Test func historyIsSavedNewestFirstAndReloaded() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = try #require(SessionRecord.summarize(console: "A", game: nil, history: history(seconds: 30)))
        let b = try #require(SessionRecord.summarize(console: "B", game: nil, history: history(seconds: 30)))
        let h = SessionHistory(url: url)
        h.add(a)
        h.add(b)
        let reloaded = SessionHistory(url: url)
        #expect(reloaded.records.map(\.console) == ["B", "A"])
        #expect(reloaded.records.first == b)
    }
}

struct GameTotalTests {
    private func record(_ game: String?, _ seconds: Int, _ day: Double, titleID: String? = nil) -> SessionRecord {
        SessionRecord(console: "PS5", game: game, start: Date(timeIntervalSince1970: day * 86_400), seconds: seconds,
                      network: "local", avgRttMs: 6, maxRttMs: 9, avgLossPct: 0, avgBitrateMbps: 40, avgFps: 60,
                      framesLost: 0, profile: "", points: [], titleID: titleID)
    }

    @Test func totalsPerGameMostPlayedFirst() {
        let t = SessionRecord.totals([record("GTA VI", 3600, 3), record("Astro Bot", 600, 2, titleID: "PPSA1"),
                                      record("GTA VI", 1800, 1, titleID: "PPSA01547_00"), record(nil, 900, 1)])
        #expect(t.map(\.name) == ["GTA VI", "Astro Bot"])
        #expect(t[0].seconds == 5400 && t[0].sessions == 2 && t[0].titleID == "PPSA01547_00")
        #expect(t[0].last == Date(timeIntervalSince1970: 3 * 86_400))
    }

    @Test func titleIDFromTheConsolesLastGame() {
        var c = Console(nickname: "PS5", host: "1", ps5: true, registKey: Data(), rpKey: Data(), mac: Data(), accountID: Data())
        c.lastGame = SeenGame(titleID: "PPSA01547_00", name: "GTA VI", firstSeen: Date(), lastSeen: Date())
        #expect(SessionRecord.titleID(game: "GTA VI", console: c, presence: nil) == "PPSA01547_00")
        #expect(SessionRecord.titleID(game: "Outro", console: c, presence: nil) == nil)
    }
}
