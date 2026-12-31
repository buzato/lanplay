import AppKit
import SwiftUI
import Testing
@testable import LANPlay

/// The Jogar tab drawn from made-up facts, and its decisions. See Shots for how to run.
@MainActor private enum Sample {
    static let ps5 = UUID(), ps4 = UUID()
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func game(_ id: String, _ name: String, _ hours: Int = 0, platform: String = "PS5") -> PlayGame {
        PlayGame(titleID: id, name: name, platform: platform, minutes: hours * 60)
    }

    static let gta = game("PPSA01547_00", "Grand Theft Auto VI", 16)
    static let ghost = game("PPSA05030_00", "Ghost of Tsushima", 41)
    static let library = [gta, ghost, game("PPSA08329_00", "God of War Ragnarök", 38), game("PPSA34970_00", "Hollow Knight", 22),
                          game("PPSA03396_00", "The Last of Us Part I", 19), game("PPSA01748_00", "Guardiões da Galáxia", 9),
                          game("CUSA10237_00", "Horizon Zero Dawn", 33, platform: "PS4"), game("PPSA01411_00", "Spider-Man: Miles Morales", 12),
                          game("PPSA24662_00", "F1 25", 7), game("PPSA14251_00", "Mafia: The Old Country", 14)]

    static var console: PlayConsole {
        PlayConsole(id: ps5, name: "PS5 da sala", address: "192.168.1.20", system: "14.23", lastGame: gta,
                    openSince: now.addingTimeInterval(-1800))
    }

    static var world: PlayWorld {
        var w = PlayWorld()
        w.consoles = [console]
        w.selected = ps5
        w.link = .on
        w.library = library
        w.psnApp = true
        w.remotePlay = true
        w.networkHeadline = "Wi-Fi 5 GHz, 8,8 ms"
        w.networkDetail = "Recomendado: 20 Mbps, ritmo imediato"
        w.lastSession = "ontem, 22:10, 1 h 20 min"
        w.lastSessionDetail = "Latência 8,8 ms, perda 0,1 %, 19 Mbps"
        w.dualSense = true
        return w
    }

    static func shot(_ name: String, _ world: PlayWorld, width: CGFloat, height: CGFloat, pad: Bool = true, menu: Bool = false) async throws {
        var data = PlayLogic.data(world, now: now)
        for g in data.shelf { data.covers[g.titleID] = Shots.cover(String(g.titleID.prefix(9))) }
        let art = data.selectedGame.flatMap { data.covers[$0] }
        let nav = HomeNav(); nav.usingPad = pad
        let controller = PlayController()
        if menu { controller.data = data; controller.openMenu(highlighting: true) }
        try await Shots.save("\(name)-\(Int(width))", width: width, height: height,
                             HomeFrame(art: art, palette: art.map(LookPalette.from) ?? .own,
                                       bar: HomeBar(controller: "DualSense Wireless Controller",
                                                    battery: .init(level: 0.82, charging: false, full: false), psn: true)) {
            PlayPageView(data: data, controller: controller) { _ in }
        }
        // The hidden title bar's safe area, with the window's buttons.
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) { ForEach(0..<3, id: \.self) { _ in Circle().fill(.gray).frame(width: 12, height: 12) }; Spacer() }
                .padding(.leading, 9).frame(height: 28)
        }
        .environmentObject(nav))
    }
}

@MainActor @Suite struct HomeShots {
    @Test func states() async throws {
        guard Shots.folder != nil else { return }
        var open = Sample.world
        open.open = Sample.gta
        var other = open
        other.chosen = Sample.library[3].titleID
        other.profile = "Perfil do jogo: HDR, ritmo suave, 25 Mbps"
        var rest = Sample.world
        rest.link = .standby
        rest.expired = true
        rest.psnApp = false
        var away = Sample.world
        away.link = .away
        var waking = rest
        waking.expired = false
        waking.waking = true
        var empty = Sample.world
        empty.library = []
        empty.consoles[0].lastGame = nil
        empty.lastSession = nil
        var welcome = PlayWorld()
        welcome.found = [PlayFound(name: "PS5-123", address: "192.168.1.20"), PlayFound(name: "PS4-456", address: "192.168.1.31", ps5: false, on: false)]
        var two = open
        two.consoles.append(PlayConsole(id: Sample.ps4, name: "PS4 do quarto", ps5: false, address: "192.168.1.31"))
        two.update = ("0.9.0", "Visual novo, com abas e navegação pelo controle.")
        var long = Sample.world
        long.library.insert(Sample.game("PPSA99999_00", "The Legend of the Extraordinarily Long Game Name: Definitive Director's Cut Anniversary Edition", 3), at: 0)
        long.message = "A PSN recusou o pedido para abrir o jogo (HTTP 500)."
        long.consoles.append(PlayConsole(id: Sample.ps4, name: "PS4 do quarto", ps5: false))
        long.found = [PlayFound(name: "PS5-123", address: "192.168.1.40")]
        long.expired = true

        let states: [(String, PlayWorld)] = [("aberto", open), ("estante", other), ("repouso", rest), ("fora", away), ("acordando", waking),
                                             ("sem-jogos", empty), ("boas-vindas", welcome), ("dois", two), ("longo", long)]
        for (width, height) in [(CGFloat(1000), CGFloat(720)), (1280, 800), (1728, 1080)] {
            for (name, world) in states { try await Sample.shot(name, world, width: width, height: height) }
            try await Sample.shot("menu", open, width: width, height: height, menu: true)
        }
        try await Sample.shot("mouse", other, width: 1280, height: 800, pad: false)
    }
}

@MainActor @Suite struct PlayTests {
    private func actions(_ w: PlayWorld) -> [PlayAction] { PlayLogic.data(w, now: Sample.now).buttons.map(\.action) }
    private func main(_ w: PlayWorld) -> String? { PlayLogic.data(w, now: Sample.now).buttons.first?.title }

    @Test func theAutomaticChoiceNeverAsksToOpen() {
        var w = Sample.world
        #expect(main(w) == "Jogar")
        #expect(!actions(w).contains(.open))
        w.link = .standby
        #expect(main(w) == "Acordar e jogar")
        #expect(actions(w).first == .play)
        w.link = .away
        #expect(main(w) == "Conectar pela internet")
        #expect(!actions(w).contains(.open))
    }

    @Test func theMainButtonFollowsTheConsoleAndTheChoice() {
        var w = Sample.world
        w.open = Sample.gta
        #expect(main(w) == "Continuar jogando")
        #expect(actions(w) == [.play, .controller, .voice])
        w.chosen = Sample.ghost.titleID
        #expect(main(w) == "Abrir e jogar")
        #expect(actions(w) == [.open, .connectOnly, .controller, .voice])
        w.link = .standby
        #expect(main(w) == "Acordar e jogar")
        #expect(actions(w) == [.open, .wake, .connectOnly])
        // The last game comes back from rest by itself.
        w.chosen = Sample.gta.titleID
        #expect(actions(w) == [.play, .wake])
        w.waking = true
        #expect(actions(w) == [.cancel])
        w.waking = false
        w.opening = true
        #expect(actions(w) == [.cancel])
    }

    @Test func openingNeedsAPS5GameAndThePSNLogin() {
        #expect(PlayLogic.canAsk(ps5: true, platform: "PS5", signedIn: true, open: false))
        #expect(!PlayLogic.canAsk(ps5: true, platform: "PS5", signedIn: true, open: true))
        #expect(!PlayLogic.canAsk(ps5: true, platform: "PS5", signedIn: false, open: false))
        #expect(!PlayLogic.canAsk(ps5: false, platform: "PS4", signedIn: true, open: false))
        #expect(!PlayLogic.canAsk(ps5: true, platform: "PS4", signedIn: true, open: false))
        var w = Sample.world
        w.chosen = Sample.ghost.titleID
        w.psnApp = false
        #expect(main(w) == "Jogar")
        #expect(PlayLogic.data(w).status.contains("Entre na PSN"))
    }

    @Test func theShelfStartsWithTheOpenGameAndKeepsPS4GamesOnThePS4() {
        let ps4 = Sample.game("CUSA10237_00", "Horizon Zero Dawn", platform: "PS4")
        let both = PlayLogic.shelf(open: Sample.ghost, library: [Sample.gta, ps4, Sample.ghost], last: nil, history: [],
                                   ps5: true, hasPS4: false, chosen: nil)
        #expect(both.map(\.name) == ["Ghost of Tsushima", "Grand Theft Auto VI", "Horizon Zero Dawn"])
        let five = PlayLogic.shelf(open: nil, library: [Sample.gta, ps4], last: nil, history: [], ps5: true, hasPS4: true, chosen: nil)
        #expect(five.map(\.name) == ["Grand Theft Auto VI"])
        let four = PlayLogic.shelf(open: nil, library: [Sample.gta, ps4], last: nil, history: [], ps5: false, hasPS4: true, chosen: nil)
        #expect(four.map(\.name) == ["Horizon Zero Dawn"])
    }

    @Test func withoutALibraryTheShelfUsesWhatLANPlaySaw() {
        let shelf = PlayLogic.shelf(open: nil, library: [], last: Sample.gta, history: [Sample.ghost, Sample.gta],
                                    ps5: true, hasPS4: false, chosen: nil)
        #expect(shelf.map(\.titleID) == [Sample.gta.titleID, Sample.ghost.titleID])
        var w = Sample.world
        w.library = []
        w.consoles[0].lastGame = nil
        #expect(PlayLogic.data(w).title == "PS5 da sala")
        #expect(PlayLogic.data(w).shelf.isEmpty)
    }

    @Test func aGameChosenFurtherBackJoinsTheShelf() {
        let shelf = PlayLogic.shelf(open: nil, library: Sample.library, last: nil, history: [], ps5: true, hasPS4: false,
                                    chosen: Sample.library[9].titleID, limit: 4)
        #expect(shelf.count == 4)
        #expect(shelf.first?.titleID == Sample.library[9].titleID)
    }

    @Test func aLibraryGameGoesToAConsoleOfItsKind() {
        let consoles = [(id: Sample.ps5, ps5: true), (id: Sample.ps4, ps5: false)]
        #expect(PlayLogic.target(platform: "PS4", consoles: consoles, selected: Sample.ps5) == Sample.ps4)
        #expect(PlayLogic.target(platform: "PS5", consoles: consoles, selected: Sample.ps4) == Sample.ps5)
        #expect(PlayLogic.target(platform: "PS4", consoles: [consoles[0]], selected: nil) == Sample.ps5)
        #expect(PlayLogic.target(platform: "PS5", consoles: [], selected: nil) == nil)
    }

    @Test func oneNoticeAtATime() {
        var w = Sample.world
        w.update = ("1.0", "")
        w.expired = true
        #expect(PlayLogic.data(w).notice?.buttons.first?.action == .updateNow)
        w.updateLater = true
        #expect(PlayLogic.data(w).notice?.buttons.first?.action == .signIn)
        w.signInLater = true
        #expect(PlayLogic.data(w).notice == nil)
    }

    @Test func aDismissedConsoleStaysInTheMenu() {
        var w = Sample.world
        w.found = [PlayFound(name: "PS5-123", address: "192.168.1.40")]
        #expect(PlayLogic.data(w).notice != nil)
        w.hiddenFound = ["192.168.1.40"]
        #expect(PlayLogic.data(w).notice == nil)
        #expect(PlayLogic.data(w).menu.contains { $0.action == .pairFound("192.168.1.40") })
    }

    @Test func theKeyboardWalksTheShelf() {
        let controller = PlayController()
        var done: [PlayAction] = []
        controller.perform = { done.append($0) }
        controller.data = PlayLogic.data(Sample.world)
        controller.step(-1)
        #expect(done.isEmpty)
        controller.step(1)
        #expect(done == [.choose(Sample.ghost.titleID)])
    }

    @Test func aCoverChosenWithTheMouseIsTheOneTheControllerOpens() {
        let controller = PlayController()
        var done: [PlayAction] = []
        var w = Sample.world
        controller.perform = { action in
            done.append(action)
            if case .choose(let id) = action { w.chosen = id; controller.data = PlayLogic.data(w) }
        }
        controller.data = PlayLogic.data(w)
        controller.press(.down)
        controller.press(.right)
        let first = controller.data.selectedGame
        #expect(controller.focus == first.map { .openShelf($0) })
        let other = controller.data.shelf.last!.titleID
        #expect(other != first)
        controller.run(.choose(other))
        controller.press(.cross)
        #expect(controller.data.selectedGame == other)
        #expect(done.last == controller.data.buttons.first?.action) // the main button, which is about that game
    }

    @Test func theControllerWalksThePage() {
        var w = Sample.world
        w.open = Sample.gta
        let controller = PlayController()
        var done: [PlayAction] = []
        controller.perform = { done.append($0) }
        controller.data = PlayLogic.data(w)
        controller.press(.cross)
        #expect(done == [.play])
        controller.press(.right)
        #expect(controller.focus == .controller)
        controller.press(.down)
        #expect(controller.focus == .openShelf(Sample.gta.titleID)) // lands on the chosen game
        controller.press(.right)
        #expect(done.last == .choose(Sample.ghost.titleID))
        controller.press(.cross)
        #expect(done.last == .openShelf(Sample.ghost.titleID))
        controller.press(.up)
        #expect(controller.focus == .play)
        // Options opens the menu; removing a console asks twice.
        controller.press(.options)
        #expect(controller.menuOpen && controller.highlight == 0)
        controller.press(.up)
        #expect(controller.data.menu[controller.highlight!].action == .remove)
        controller.press(.cross)
        #expect(controller.menuOpen && controller.removing && done.last != .remove)
        controller.press(.cross)
        #expect(!controller.menuOpen && done.last == .remove)
        controller.press(.options)
        controller.press(.circle)
        #expect(!controller.menuOpen)
    }
}
