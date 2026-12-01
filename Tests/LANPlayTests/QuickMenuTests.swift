import Foundation
import Testing
@testable import LANPlay

@Suite struct QuickMenuTests {
    @Test func dpadWrapsAroundAndCrossRuns() {
        #expect(QuickMenuNavigation.handle(.down, selection: 0, count: 5) == .move(1))
        #expect(QuickMenuNavigation.handle(.down, selection: 4, count: 5) == .move(0))
        #expect(QuickMenuNavigation.handle(.up, selection: 0, count: 5) == .move(4))
        #expect(QuickMenuNavigation.handle(.cross, selection: 3, count: 5) == .run(3))
        #expect(QuickMenuNavigation.handle(.right, selection: 2, count: 5) == .run(2))
        #expect(QuickMenuNavigation.handle(.circle, selection: 2, count: 5) == .close)
        #expect(QuickMenuNavigation.handle(.l1, selection: 2, count: 5) == .close) // PS + L1 again
        #expect(QuickMenuNavigation.handle(.square, selection: 2, count: 5) == .none)
    }

    @Test func psPlusL1OpensTheMenu() {
        var f = HotkeyFilter()
        _ = f.filter([.ps], now: 0)
        let out = f.filter([.ps, .l1], now: 0.1)
        #expect(out.action == .quickMenu)
        #expect(!out.pressed.contains(.l1)) // the console does not get the L1
    }
}

@MainActor @Suite struct GameProfileTests {
    private func console(_ settings: StreamSettings? = nil) -> Console {
        Console(nickname: "PS5", host: "1.2.3.4", ps5: true, registKey: Data(count: 16), rpKey: Data(count: 16),
                mac: Data(count: 6), accountID: Data(count: 8), settings: settings)
    }

    @Test func gameProfileWinsThenConsoleThenGeneral() {
        let store = Store(inMemory: true)
        var general = StreamSettings(); general.bitrateKbps = 20_000
        var mine = StreamSettings(); mine.bitrateKbps = 30_000
        var gta = StreamSettings(); gta.bitrateKbps = 40_000; gta.interpolation = true
        store.settings = general
        store.gameProfiles["Grand Theft Auto VI"] = gta

        let a = store.settings(for: console(mine), game: "Grand Theft Auto VI")
        #expect(a.settings.bitrateKbps == 40_000 && a.profile == "Grand Theft Auto VI")
        #expect(store.settings(for: console(mine), game: "Astro Bot").settings.bitrateKbps == 30_000)
        #expect(store.settings(for: console(), game: nil).settings.bitrateKbps == 20_000)
        #expect(store.settings(for: console(), game: "").profile == nil)
    }
}
