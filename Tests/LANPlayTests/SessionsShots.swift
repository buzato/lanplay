import AppKit
import SwiftUI
import Testing
@testable import LANPlay

@MainActor @Suite struct SessionsShots {
    /// Made-up sessions, in a temporary file.
    private func history(_ count: Int) -> SessionHistory {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lanplay-shots-\(UUID().uuidString)/history.json")
        let history = SessionHistory(url: url)
        let games = [("Grand Theft Auto VI", "PPSA01547"), ("Astro Bot", "PPSA01325"), ("Um jogo sem capa e de nome bem comprido", ""),
                     ("Grand Theft Auto VI", "PPSA01547")]
        for i in (0..<count).reversed() {
            let (game, id) = games[i % games.count]
            let points = (0..<30).map { Self.point($0, session: i) }
            history.add(SessionRecord(console: "PS5 da sala", game: game, start: Date().addingTimeInterval(-Double(i) * 47_000 - 600),
                                      seconds: 700 + (i * 1913) % 8000, network: i % 3 == 2 ? "internet (PSN)" : "local",
                                      avgRttMs: 7 + Double((i * 5) % 13), maxRttMs: 40, avgLossPct: Double((i * 3) % 7) / 10,
                                      avgBitrateMbps: 19.4, avgFps: 59, framesLost: i * 3, profile: "1920×1080 @ 60 · 20 Mbps",
                                      points: points, titleID: id.isEmpty ? nil : id, avgLocalMs: 12.4))
        }
        return history
    }

    private static func point(_ minute: Int, session: Int) -> SessionRecord.Point {
        let rtt: Int = 6 + (minute * 7 + session) % 9
        let loss: Double = minute % 11 == 0 ? 0.8 : 0.02
        let bitrate: Int = 18 + minute % 4
        return SessionRecord.Point(minute: minute, rttMs: Double(rtt), lossPct: loss, bitrateMbps: Double(bitrate), fps: 60)
    }

    private func save(_ name: String, _ width: CGFloat, _ height: CGFloat, _ history: SessionHistory,
                      selected: SessionRecord.ID? = nil, pad: Bool = false) async throws {
        let art = Shots.cover("PPSA01547") ?? Shots.cover("PPSA01325")
        let nav = HomeNav(); nav.usingPad = pad
        try await Shots.save(name, width: width, height: height, ZStack(alignment: .top) {
            LookBackdrop(art: art, strength: 0.25)
            VStack(spacing: 0) {
                Color.clear.frame(height: 76)
                SessionsPage(history: history, selected: selected, cover: { Shots.cover($0) })
            }
        }
        .foregroundStyle(.white)
        .environment(\.look, art.map(LookPalette.from) ?? .own)
        .environmentObject(nav))
    }

    @Test func pages() async throws {
        guard Shots.folder != nil else { return }
        let full = history(30)
        try await save("sessoes-1000", 1000, 720, full, pad: true)
        try await save("sessoes-1728", 1728, 1080, full)
        try await save("sessoes-detalhe-1000", 1000, 720, full, selected: full.records[1].id)
        try await save("sessoes-detalhe-1280", 1280, 800, full, selected: full.records[2].id, pad: true)
        try await save("sessoes-detalhe-1728", 1728, 1080, full, selected: full.records[0].id)
        try await save("sessoes-vazio", 1000, 720, history(0))
    }

    @Test func everydayDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: 10))!
        }
        let now = date(2026, 9, 15, 23)
        #expect(SessionText.when(date(2026, 9, 15, 8), now: now, calendar: calendar) == "Hoje, 08:10")
        #expect(SessionText.when(date(2026, 9, 14, 22), now: now, calendar: calendar) == "Ontem, 22:10")
        #expect(SessionText.when(date(2026, 9, 2, 22), now: now, calendar: calendar).hasPrefix("2 de set"))
        #expect(SessionText.when(date(2025, 9, 2, 22), now: now, calendar: calendar).contains("2025"))
    }
}
