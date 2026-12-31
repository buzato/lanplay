import AppKit
import Foundation
import Testing
@testable import LANPlay

@Suite struct HomeTests {
    @Test func seenGameStartsKeepsAndRestarts() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try #require(SeenGame.update(nil, titleID: "PPSA01284", name: "Returnal", now: t0))
        #expect(first.firstSeen == t0 && first.name == "Returnal")
        // Same game a few seconds later: nothing to save.
        #expect(SeenGame.update(first, titleID: "PPSA01284", name: "Returnal", now: t0.addingTimeInterval(5)) == nil)
        // A minute later: still the same run, last seen moves.
        let later = try #require(SeenGame.update(first, titleID: "PPSA01284", name: "Returnal", now: t0.addingTimeInterval(70)))
        #expect(later.firstSeen == t0 && later.lastSeen == t0.addingTimeInterval(70))
        // Seen again after the console slept: a new run.
        let again = try #require(SeenGame.update(later, titleID: "PPSA01284", name: "Returnal", now: t0.addingTimeInterval(3600)))
        #expect(again.firstSeen == t0.addingTimeInterval(3600))
        // Another game, or none.
        #expect(SeenGame.update(later, titleID: "PPSA99999", name: "Outro", now: t0.addingTimeInterval(80))?.name == "Outro")
        #expect(SeenGame.update(later, titleID: "", name: "", now: t0.addingTimeInterval(80)) == nil)
    }

    @Test func systemVersionReadsLikeTheConsoleShowsIt() {
        #expect(FoundConsole.readableVersion("14230000") == "14.23")
        #expect(FoundConsole.readableVersion("09400000") == "9.40")
        #expect(FoundConsole.readableVersion("") == "")
    }

    @Test func relativeDates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(HomeView.relative(now.addingTimeInterval(-30), now: now) == "agora")
        #expect(HomeView.relative(now.addingTimeInterval(-600), now: now) == "há 10 min")
        #expect(HomeView.relative(now.addingTimeInterval(-86_400), now: now).hasPrefix("ontem, "))
        #expect(HomeView.relative(now.addingTimeInterval(-40 * 86_400), now: now).contains(" de dez")) // Portuguese on any Mac
    }

    @Test func titleIDsGetTheirSuffix() {
        #expect(GameArt.normalized("ppsa01284") == "PPSA01284_00")
        #expect(GameArt.normalized("CUSA00419_00") == "CUSA00419_00")
        #expect(GameArt.normalized(" ") == "")
    }

    @Test func storeAndTmdbAndCatalogAnswersAreRead() throws {
        let store = Data(#"{"name":"Returnal","images":[{"type":10,"url":"https://vulcan.dl.playstation.net/ap/rnd/x.png"}]}"#.utf8)
        #expect(GameArt.storeImages(store).map(\.absoluteString) == ["https://vulcan.dl.playstation.net/ap/rnd/x.png"])

        let tmdb = Data(#"{"npTitleId":"CUSA00419_00","icons":[{"icon":"https://tmdb/icon0.png","type":"512x512"}]}"#.utf8)
        #expect(GameArt.tmdbImages(tmdb).map(\.absoluteString) == ["https://tmdb/icon0.png"])

        let catalog = Data(#"[{"id":1,"media":{"images":[{"type":"LOGO","url":"https://img/logo.png"},{"type":"MASTER","url":"https://img/master.jpg"},{"type":"GAMEHUB_COVER_ART","url":"https://img/cover.jpg"}]}}]"#.utf8)
        #expect(GameArt.catalogImages(catalog).map(\.absoluteString) == ["https://img/cover.jpg", "https://img/master.jpg"])

        // The PS4 metadata path carries an HMAC of the title ID (checked against a live answer).
        let url = try #require(GameArt.tmdbURL("CUSA00419_00"))
        #expect(url.absoluteString == "https://tmdb.np.dl.playstation.net/tmdb2/CUSA00419_00_9A8BBC358C8553675DAEEA212BD90EF8DFF25171/CUSA00419_00.json")
    }

    /// Live: LANPLAY_ONLINE=1 swift test --filter coverIsFound
    @MainActor @Test func coverIsFoundOnline() async throws {
        guard ProcessInfo.processInfo.environment["LANPLAY_ONLINE"] != nil else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("covers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let art = GameArt(cacheDir: dir)
        for id in ["PPSA01284", "CUSA00419"] {
            _ = art.cover(for: id)
            for _ in 0..<100 where art.covers[GameArt.normalized(id)] == nil { try await Task.sleep(for: .milliseconds(100)) }
            let image = try #require(art.covers[GameArt.normalized(id)], "\(id)")
            print("CAPA \(id): \(image.width)×\(image.height)")
        }
    }
}

@Suite struct PresenceTests {
    @Test func accountNumberFromTheStoredBase64() {
        var le = UInt64(1234567890123456789).littleEndian
        let b64 = withUnsafeBytes(of: &le) { Data($0) }.base64EncodedString()
        #expect(PSNPresence.accountNumber(fromBase64: b64) == "1234567890123456789")
        #expect(PSNPresence.accountNumber(fromBase64: "nope") == nil)
    }

    @Test func presenceAnswerIsRead() {
        let playing = Data(#"{"basicPresence":{"availability":"availableToPlay","primaryPlatformInfo":{"onlineStatus":"online","platform":"PS5"},"gameTitleInfoList":[{"npTitleId":"PPSA01284_00","titleName":"Returnal","format":"PS5","launchPlatform":"PS5","conceptIconUrl":"https://image.api.playstation.com/x.png"}]}}"#.utf8)
        let game = PSNPresence.parse(playing)
        #expect(game?.titleID == "PPSA01284_00" && game?.name == "Returnal" && game?.platform == "PS5")
        #expect(game?.iconURL?.absoluteString == "https://image.api.playstation.com/x.png")
        let idle = Data(#"{"basicPresence":{"availability":"availableToPlay","primaryPlatformInfo":{"onlineStatus":"online","platform":"PS5"}}}"#.utf8)
        #expect(PSNPresence.parse(idle) == nil)
    }
}

@Suite struct HomePadTests {
    @Test func stickIsOneStepPerPush() {
        #expect(Gamepad.stickDirection(x: 0.4, y: 0, last: nil) == nil)
        #expect(Gamepad.stickDirection(x: 0.8, y: 0.1, last: nil) == .right)
        #expect(Gamepad.stickDirection(x: 0, y: 0.9, last: nil) == .up)
        #expect(Gamepad.stickDirection(x: 0, y: -0.9, last: nil) == .down)
        #expect(Gamepad.stickDirection(x: 0.5, y: 0.6, last: .right) == .right) // still the same push
        #expect(Gamepad.stickDirection(x: 0.2, y: 0.1, last: .right) == nil)
    }

    @MainActor private func nav(_ tab: HomeTab = .play) -> HomeNav {
        let nav = HomeNav()
        nav.inFront = { true }
        nav.tab = tab
        return nav
    }

    @MainActor @Test func circleClosesASheetAndNothingElseGetsThrough() {
        let nav = nav()
        var closed = 0, pressed = 0
        nav.onClose["home"] = { closed += 1 }
        nav.onButton[.play] = { _ in pressed += 1 }
        nav.covered = true
        nav.press(.cross); nav.press(.r1)
        #expect(closed == 0 && pressed == 0 && nav.tab == .play)
        nav.press(.circle)
        #expect(closed == 1 && pressed == 0)
    }

    @MainActor @Test func firstPressInAListOnlyShowsWhereTheControllerIs() {
        let nav = nav(.library)
        var pressed: [PSButton] = []
        nav.onButton[.library] = { pressed.append($0) }
        nav.press(.cross)
        #expect(pressed.isEmpty && nav.usingPad)
        nav.press(.cross)
        #expect(pressed == [.cross])
        // On Jogar the main button is plain to see.
        let play = self.nav()
        play.onButton[.play] = { pressed.append($0) }
        play.press(.cross)
        #expect(pressed == [.cross, .cross])
    }

    @MainActor @Test func nothingHappensWithTheAppBehind() {
        let nav = nav()
        nav.inFront = { false }
        nav.press(.r1)
        #expect(nav.tab == .play && !nav.usingPad)
    }

    @Test func lookingForTheConsoleOnPSNCanBeCancelled() {
        var w = PlayWorld()
        let id = UUID()
        w.consoles = [PlayConsole(id: id, name: "PS5")]
        w.selected = id
        w.link = .away
        w.remotePlay = true
        w.reaching = true
        let d = PlayLogic.data(w)
        #expect(d.buttons.map(\.action) == [.cancel] && d.busy)
        #expect(d.status == "Procurando o PS5 na sua conta PSN…")
    }
}
