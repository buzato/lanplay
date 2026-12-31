import SwiftUI

// The Jogar tab. Everything here takes plain values: `PlayWorld` (what the app knows) becomes `PlayData`
// (what the page shows) in `PlayLogic`, and `PlayPageView` draws it and answers with a `PlayAction`.

// MARK: - Plain values

/// A game of the shelf.
struct PlayGame: Equatable, Identifiable {
    var titleID: String
    var name: String
    var platform: String      // "PS5", "PS4" or "" when unknown
    var imageURL: URL?
    var minutes = 0
    var lastPlayed: Date?
    var id: String { titleID }
}

/// How the chosen console answers now.
enum PlayLink: Equatable { case on, standby, answering, searching, away }

/// A paired console, as the page needs it.
struct PlayConsole: Equatable, Identifiable {
    var id: UUID
    var name: String
    var ps5 = true
    var address = ""
    var system = ""
    /// Has an address outside the home.
    var external = false
    var ownSettings = false
    var autoConnect = false
    var lastGame: PlayGame?
    /// When the game it is running was first seen.
    var openSince: Date?
    var platform: String { ps5 ? "PS5" : "PS4" }
}

/// A console on the network that is not paired.
struct PlayFound: Equatable {
    var name: String
    var address: String
    var ps5 = true
    var on = true
}

/// Everything the page depends on.
struct PlayWorld {
    var consoles: [PlayConsole] = []
    var selected: UUID?
    var link = PlayLink.searching
    var open: PlayGame?
    var library: [PlayGame] = []
    /// Games played through LANPlay on the chosen console, for when there is no library.
    var history: [PlayGame] = []
    /// The title the user picked by hand; nil is the automatic choice.
    var chosen: String?
    /// PSN login for internet play.
    var remotePlay = false
    /// PSN login of the PlayStation app (opens games).
    var psnApp = false
    var waking = false
    var opening = false
    /// Being looked for in the PSN account.
    var reaching = false
    var networkHeadline = ""
    var networkDetail = ""
    var profile: String?
    var lastSession: String?
    var lastSessionDetail: String?
    var dualSense = false
    var found: [PlayFound] = []
    /// Addresses the user does not want to be told about again.
    var hiddenFound: Set<String> = []
    var update: (version: String, notes: String)?
    var updateLater = false
    var expired = false
    var signInLater = false
    var message: String?
}

/// What the page asks the app to do.
enum PlayAction: Hashable {
    case play, open, connectOnly, controller, voice, wake, internet, cancel
    case menu, consoleSettings, resetSettings, testNetwork, awayAccess, autoConnect, remove, testTriggers
    case pairPS5, pairPS4, pairManual, pairFound(String)
    case updateNow, updateLater, signIn, signInLater, hideFound
    case choose(String), openShelf(String), showAll
    case console(UUID), nextConsole, dismissMessage
}

struct PlayButton: Equatable {
    var action: PlayAction
    var title: String
    var icon: String
}

struct PlayMenuItem: Equatable {
    var action: PlayAction
    var title: String
    var checked = false
    var enabled = true
    var destructive = false
}

struct PlayNotice: Equatable {
    var text: String
    var detail = ""
    var buttons: [PlayButton]
}

enum PlayWire: Equatable { case on, away, off }

/// What the page shows.
struct PlayData {
    var welcome = false
    var consoles: [PlayConsole] = []
    var selected: UUID?
    var title = ""
    var status = ""
    var profile: String?
    /// The first is the main one.
    var buttons: [PlayButton] = []
    var busy = false
    var shelf: [PlayGame] = []
    var selectedGame: String?
    var openGame: String?
    var covers: [String: CGImage] = [:]
    var wire = PlayWire.off
    var wireConsole = ""
    var wireLabel = ""
    var wireHelp = ""
    var lastSession: String?
    var lastSessionDetail: String?
    var menu: [PlayMenuItem] = []
    var menuTitle = ""
    var menuInfo: [String] = []
    var notice: PlayNotice?
    var found: [PlayFound] = []
    var message: String?
}

// MARK: - Decisions

enum PlayLogic {
    /// "PPSA01284_00" and "ppsa01284" are the same game.
    static func base(_ titleID: String) -> String {
        String(titleID.uppercased().split(separator: "_").first ?? "")
    }

    static func same(_ a: String, _ b: String) -> Bool { !base(a).isEmpty && base(a) == base(b) }

    /// Whether PSN may be asked to open this game.
    static func canAsk(ps5: Bool, platform: String, signedIn: Bool, open: Bool) -> Bool {
        ps5 && platform != "PS4" && signedIn && !open
    }

    /// The buttons under the title, the main one first. PSN is only asked to open a game the user
    /// picked by hand (`byHand`); the automatic choice just connects.
    static func buttons(link: PlayLink, ps5: Bool, internet: Bool, signedIn: Bool, game: PlayGame?, open: Bool,
                        byHand: Bool, last: String?, waking: Bool, opening: Bool) -> [PlayButton] {
        if waking || opening { return [PlayButton(action: .cancel, title: "Cancelar", icon: "xmark")] }
        let controller = PlayButton(action: .controller, title: "Só controle", icon: "gamecontroller")
        let voice = PlayButton(action: .voice, title: "Só voz", icon: "mic")
        let connect = PlayButton(action: .connectOnly, title: "Só conectar", icon: "display")
        let running = open && link == .on
        // In rest mode the last game comes back by itself: waking is enough.
        let resumes = link == .standby && game != nil && last != nil && same(game!.titleID, last!)
        let launches = byHand && !resumes && game.map { canAsk(ps5: ps5, platform: $0.platform, signedIn: signedIn, open: running) } == true
        if running { return [PlayButton(action: .play, title: "Continuar jogando", icon: "play.fill"), controller, voice] }
        if link == .standby {
            var out = [PlayButton(action: launches ? .open : .play, title: "Acordar e jogar", icon: "power"),
                       PlayButton(action: .wake, title: "Só acordar", icon: "moon")]
            if launches { out.append(connect) }
            return out
        }
        if launches { return [PlayButton(action: .open, title: "Abrir e jogar", icon: "play.fill"), connect, controller, voice] }
        if link == .away, internet { return [PlayButton(action: .play, title: "Conectar pela internet", icon: "globe"), controller, voice] }
        return [PlayButton(action: .play, title: "Jogar", icon: "play.fill"), controller, voice]
    }

    static func played(_ game: PlayGame, now: Date = Date()) -> String {
        if game.minutes >= 120 { return "\(game.minutes / 60) horas jogadas. " }
        if game.minutes >= 60 { return "1 hora jogada. " }
        if game.minutes > 0 { return "\(game.minutes) min jogados. " }
        if let last = game.lastPlayed { return "Jogado \(HomeView.relative(last, now: now)). " }
        return ""
    }

    /// The line under the title.
    static func status(link: PlayLink, console: PlayConsole, internet: Bool, signedIn: Bool, game: PlayGame?, open: Bool,
                       action: PlayAction?, byHand: Bool, waking: Bool, opening: Bool, reaching: Bool = false, now: Date = Date()) -> String {
        let ps = console.platform
        if reaching { return "Procurando o \(ps) na sua conta PSN…" }
        if opening { return "Pedindo ao \(ps) para abrir o jogo…" }
        if waking { return "Acordando o \(ps). Costuma levar uns 20 segundos." }
        if open, link == .on {
            guard let since = console.openSince else { return "Aberto no \(ps)" }
            return "Aberto no \(ps) desde \(SessionText.time(since))"
        }
        let before = game.map { played($0, now: now) } ?? ""
        // Picked by hand, but LANPlay cannot open it from here: say why.
        var why = ""
        if byHand, game != nil, action != .open {
            if !ps5CanOpen(console, game!) { why = " O jogo é aberto no próprio console." }
            else if !signedIn { why = " Entre na PSN para abrir o jogo daqui." }
        }
        switch link {
        case .on:
            if action == .open { return before + "O \(ps) abre o jogo e o LANPlay já conecta." }
            return before + "O \(ps) está ligado." + why
        case .standby:
            if action == .open { return before + "O \(ps) acorda e abre este jogo." }
            return before + "O \(ps) está em repouso." + why
        case .answering: return before + "O \(ps) está respondendo."
        case .searching: return "Procurando o \(ps) na rede…"
        case .away:
            if internet || action == .open {
                return before + "O \(ps) não respondeu nesta rede: a conexão vai pela internet. Ele precisa estar ligado ou em repouso."
            }
            return "O \(ps) não respondeu nesta rede. Ligue o console ou entre na PSN para jogar de fora de casa."
        }
    }

    private static func ps5CanOpen(_ console: PlayConsole, _ game: PlayGame) -> Bool { console.ps5 && game.platform != "PS4" }

    /// The games of a console's shelf: the open one, then the library (without one, the last game and
    /// what was played through LANPlay). A PS4 game stays with the PS4 when there is one.
    static func shelf(open: PlayGame?, library: [PlayGame], last: PlayGame?, history: [PlayGame], ps5: Bool, hasPS4: Bool,
                      chosen: String?, limit: Int = 10) -> [PlayGame] {
        func fits(_ g: PlayGame) -> Bool { ps5 ? g.platform != "PS4" || !hasPS4 : g.platform != "PS5" }
        var source = library.filter(fits)
        if source.isEmpty { source = ((last.map { [$0] } ?? []) + history).filter(fits) }
        var out: [PlayGame] = []
        func known(_ g: PlayGame) -> Bool {
            out.contains { same($0.titleID, g.titleID) || $0.name.caseInsensitiveCompare(g.name) == .orderedSame }
        }
        if let open {
            var front = library.first { same($0.titleID, open.titleID) } ?? open
            front.titleID = open.titleID
            out.append(front)
        }
        for g in source where !base(g.titleID).isEmpty && !known(g) { out.append(g) }
        out = Array(out.prefix(limit))
        // Picked in the library, further back than the shelf goes.
        if let chosen, !out.contains(where: { same($0.titleID, chosen) }),
           let g = (library + history).first(where: { same($0.titleID, chosen) }) {
            if out.count >= limit { out.removeLast() }
            out.insert(g, at: min(open == nil ? 0 : 1, out.count))
        }
        return out
    }

    /// The console a game picked in the library goes to: the chosen one when it is of the game's
    /// kind, else the first of that kind, else the chosen one.
    static func target(platform: String, consoles: [(id: UUID, ps5: Bool)], selected: UUID?) -> UUID? {
        let current = consoles.first { $0.id == selected } ?? consoles.first
        if let current, platform.isEmpty || current.ps5 == (platform == "PS5") { return current.id }
        return (consoles.first { $0.ps5 == (platform == "PS5") } ?? current)?.id
    }

    /// The whole page from what the app knows.
    static func data(_ w: PlayWorld, now: Date = Date()) -> PlayData {
        var d = PlayData()
        d.message = w.message
        d.found = w.found
        d.consoles = w.consoles
        if let update = w.update, !w.updateLater {
            d.notice = PlayNotice(text: "LANPlay \(update.version) está pronto para instalar.", detail: update.notes, buttons: [
                PlayButton(action: .updateNow, title: "Atualizar agora", icon: "arrow.down.circle"),
                PlayButton(action: .updateLater, title: "Depois", icon: "clock")])
        } else if w.expired, !w.signInLater {
            d.notice = PlayNotice(text: "A sua entrada na PSN venceu. Sem ela o LANPlay não atualiza os jogos nem abre um direto.", buttons: [
                PlayButton(action: .signIn, title: "Entrar na PSN", icon: "person.crop.circle"),
                PlayButton(action: .signInLater, title: "Agora não", icon: "xmark")])
        }
        guard let console = w.consoles.first(where: { $0.id == w.selected }) ?? w.consoles.first else {
            d.welcome = true
            return d
        }
        d.selected = console.id
        if d.notice == nil, let f = w.found.first(where: { !w.hiddenFound.contains($0.address) }) {
            d.notice = PlayNotice(text: "\(f.name) apareceu na sua rede.", detail: f.address, buttons: [
                PlayButton(action: .pairFound(f.address), title: "Parear", icon: "link"),
                PlayButton(action: .hideFound, title: "Agora não", icon: "xmark")])
        }
        let hasPS4 = w.consoles.contains { !$0.ps5 }
        let open = w.link == .on ? w.open : nil
        d.shelf = shelf(open: open, library: w.library, last: console.lastGame, history: w.history, ps5: console.ps5,
                        hasPS4: hasPS4, chosen: w.chosen)
        let picked = w.chosen.flatMap { c in d.shelf.first { same($0.titleID, c) } }
        let game = picked ?? d.shelf.first
        let byHand = picked != nil
        let isOpen = game.map { g in open.map { same($0.titleID, g.titleID) } ?? false } ?? false
        d.selectedGame = game?.titleID
        d.openGame = open?.titleID
        d.title = game?.name ?? console.name
        let internet = w.remotePlay || console.external
        d.buttons = buttons(link: w.link, ps5: console.ps5, internet: internet, signedIn: w.psnApp, game: game, open: isOpen,
                            byHand: byHand, last: console.lastGame?.titleID, waking: w.waking, opening: w.opening || w.reaching)
        d.busy = w.waking || w.opening || w.reaching
        d.status = status(link: w.link, console: console, internet: internet, signedIn: w.psnApp, game: game, open: isOpen,
                          action: d.buttons.first?.action, byHand: byHand, waking: w.waking, opening: w.opening, reaching: w.reaching, now: now)
        d.profile = w.profile

        d.wireConsole = w.consoles.count > 1 ? console.name : console.platform
        switch w.link {
        case .on, .answering:
            d.wire = .on
            d.wireLabel = w.networkHeadline.isEmpty ? "Na rede" : w.networkHeadline
        case .standby: d.wireLabel = "Em repouso"
        case .searching: d.wireLabel = "Procurando"
        case .away:
            d.wire = internet ? .away : .off
            d.wireLabel = internet ? "Pela internet" : "Sem resposta"
        }
        if w.waking { d.wireLabel = "Acordando" }
        d.lastSession = w.lastSession
        d.lastSessionDetail = w.lastSessionDetail

        d.menuTitle = console.name
        let where_ = [console.platform, console.system.isEmpty ? "" : "sistema \(console.system)", console.address].filter { !$0.isEmpty }
        d.menuInfo = [where_.joined(separator: ", ")]
        if !w.networkHeadline.isEmpty {
            d.menuInfo.append("Rede: \(w.networkHeadline). \(w.networkDetail)".trimmingCharacters(in: .whitespaces))
        }
        if let last = w.lastSession { d.menuInfo.append("Última sessão: \(last)") }
        if let detail = w.lastSessionDetail { d.menuInfo.append(detail) }
        d.wireHelp = d.menuInfo.joined(separator: "\n")

        var menu = [PlayMenuItem(action: .consoleSettings,
                                 title: console.ownSettings ? "Configurações deste console…" : "Configurações só deste console…")]
        if console.ownSettings { menu.append(PlayMenuItem(action: .resetSettings, title: "Voltar às configurações gerais")) }
        menu += [PlayMenuItem(action: .internet, title: "Conectar pela internet", enabled: w.remotePlay),
                 PlayMenuItem(action: .wake, title: "Acordar"),
                 PlayMenuItem(action: .testNetwork, title: "Testar a rede…"),
                 PlayMenuItem(action: .awayAccess, title: "Acesso fora de casa…"),
                 PlayMenuItem(action: .autoConnect, title: "Conectar ao abrir o LANPlay", checked: console.autoConnect)]
        if w.dualSense { menu.append(PlayMenuItem(action: .testTriggers, title: "Testar gatilhos")) }
        menu += w.found.map { PlayMenuItem(action: .pairFound($0.address), title: "Parear \($0.name) (\($0.address))…") }
        menu += [PlayMenuItem(action: .pairManual, title: "Parear outro console…"),
                 PlayMenuItem(action: .remove, title: "Remover \(console.name)", destructive: true)]
        d.menu = menu
        return d
    }

    /// The controller's focus, row by row; `fits` is how many covers the shelf shows.
    static func rows(_ d: PlayData, fits: Int) -> [[PlayAction]] {
        var rows: [[PlayAction]] = []
        if let notice = d.notice { rows.append(notice.buttons.map(\.action)) }
        if d.welcome {
            rows.append([.pairPS5, .pairPS4])
            rows.append(d.found.map { .pairFound($0.address) } + [.pairManual])
            return rows
        }
        if d.consoles.count > 1 { rows.append(d.consoles.map { .console($0.id) }) }
        rows.append(d.buttons.map(\.action) + [.menu])
        if !d.shelf.isEmpty { rows.append(visible(d, fits: fits).map { .openShelf($0.titleID) } + [.showAll]) }
        return rows
    }

    /// The covers that fit, always with the chosen one.
    static func visible(_ d: PlayData, fits: Int) -> [PlayGame] {
        var out = Array(d.shelf.prefix(max(1, fits)))
        if let chosen = d.selectedGame, !out.contains(where: { $0.titleID == chosen }),
           let g = d.shelf.first(where: { $0.titleID == chosen }) { out[out.count - 1] = g }
        return out
    }
}

// MARK: - Controller and keyboard

/// Where the controller is on the page, and the options menu.
@MainActor
final class PlayController: ObservableObject {
    @Published private(set) var focused: PlayAction?
    @Published var menuOpen = false
    /// The highlighted line of the menu.
    @Published var highlight: Int?
    /// Removing a console asks twice.
    @Published private(set) var removing = false
    // Set by the view as it draws; not published.
    var data = PlayData()
    var perform: (PlayAction) -> Void = { _ in }
    var fits = 6

    private var rows: [[PlayAction]] { PlayLogic.rows(data, fits: fits) }

    /// What ✕ acts on: where the focus is, or the main button.
    var focus: PlayAction? {
        let rows = rows
        if let focused, rows.contains(where: { $0.contains(focused) }) { return focused }
        if data.welcome { return .pairPS5 }
        return data.buttons.first?.action
    }

    func openMenu(highlighting: Bool = false) {
        guard !data.menu.isEmpty else { return }
        removing = false
        highlight = highlighting ? 0 : nil
        menuOpen = true
    }

    func closeMenu() {
        menuOpen = false
        removing = false
    }

    func run(_ action: PlayAction) {
        if menuOpen {
            guard let item = data.menu.first(where: { $0.action == action }), item.enabled else { return }
            if action == .remove, !removing { removing = true; return }
            closeMenu()
        }
        // A cover chosen with the mouse: ✕ must not still act on the one the controller was on.
        if case .choose = action { focused = nil }
        if action == .menu { openMenu() } else { perform(action) }
    }

    /// The keyboard's left and right: the game before or after in the shelf.
    func step(_ by: Int) {
        guard !menuOpen, !data.welcome else { return }
        let games = PlayLogic.visible(data, fits: fits)
        guard let i = games.firstIndex(where: { $0.titleID == data.selectedGame }), games.indices.contains(i + by) else { return }
        focused = nil // Return stays on the main button
        perform(.choose(games[i + by].titleID))
    }

    func press(_ button: PSButton) {
        if menuOpen { return pressMenu(button) }
        switch button {
        case .options: openMenu(highlighting: true)
        case .square: if data.consoles.count > 1 { perform(.nextConsole) }
        case .circle: if data.message != nil { perform(.dismissMessage) }
        case .cross: if let focus { if focus == .menu { openMenu(highlighting: true) } else { perform(focus) } }
        case .left, .right, .up, .down: move(button)
        default: break
        }
    }

    private func pressMenu(_ button: PSButton) {
        switch button {
        case .up, .down:
            let n = data.menu.count
            guard n > 0 else { return }
            var i = highlight ?? (button == .down ? -1 : n)
            repeat { i = (i + (button == .down ? 1 : -1) + n) % n } while !data.menu[i].enabled
            highlight = i
            removing = false
        case .cross: if let highlight, data.menu.indices.contains(highlight) { run(data.menu[highlight].action) }
        case .circle, .options: closeMenu()
        default: break
        }
    }

    private func move(_ button: PSButton) {
        let rows = rows
        guard let now = focus, var r = rows.firstIndex(where: { $0.contains(now) }), var i = rows[r].firstIndex(of: now) else { return }
        switch button {
        case .left: i = max(0, i - 1)
        case .right: i = min(rows[r].count - 1, i + 1)
        default:
            let next = r + (button == .down ? 1 : -1)
            guard rows.indices.contains(next) else { return }
            r = next
            // Into the shelf, on the chosen game; into the consoles, on the current one.
            if let chosen = data.selectedGame, let c = rows[r].firstIndex(of: .openShelf(chosen)) { i = c }
            else if let selected = data.selected, let c = rows[r].firstIndex(of: .console(selected)) { i = c }
            else { i = 0 }
        }
        focused = rows[r][i]
        // Moving along the shelf chooses the game.
        if case .openShelf(let id) = rows[r][i], id != data.selectedGame { perform(.choose(id)) }
    }
}

// MARK: - The page

struct PlayPageView: View {
    var data: PlayData
    var perform: (PlayAction) -> Void
    @StateObject private var controller: PlayController
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look

    /// `controller` is for drawing the page in a given state.
    init(data: PlayData, controller: PlayController? = nil, perform: @escaping (PlayAction) -> Void) {
        self.data = data
        self.perform = perform
        _controller = StateObject(wrappedValue: controller ?? PlayController())
    }

    private func focused(_ action: PlayAction) -> Bool { nav.usingPad && !controller.menuOpen && controller.focus == action }

    var body: some View {
        controller.data = data
        controller.perform = perform
        return GeometryReader { geo in
            let height = geo.size.height - 44 // the hints' strip
            let tile = min(168, max(100, height * 0.18))
            let fits = max(1, Int((geo.size.width - 96 + 14) / (tile + 14)) - 1)
            VStack(spacing: 0) {
                Group {
                    if data.welcome {
                        WelcomeCard(found: data.found, focus: nav.usingPad ? controller.focus : nil, perform: controller.run)
                    } else {
                        page(height: height, width: geo.size.width - 96, tile: tile, fits: fits)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .topLeading) { banners }
                .padding(.horizontal, 48)
                // Always there, so the page does not jump when the controller is picked up.
                ZStack { PadHints(hints: hints) }.frame(height: 44)
            }
        }
        .overlay { if controller.menuOpen { menu } }
        .background { keys }
        .onAppear { nav.onButton[.play] = { [controller] in controller.press($0) } }
        .onDisappear { nav.onButton[.play] = nil }
    }

    private var hints: [(key: String, label: String)] {
        if controller.menuOpen { return [("✕", "Escolher"), ("○", "Fechar")] }
        var hints = [("✕", "Escolher")]
        if !data.welcome { hints.append(("Options", "Mais opções")) }
        if data.consoles.count > 1 { hints.append(("□", "Trocar de console")) }
        hints.append(("L1 R1", "Trocar de aba"))
        return hints
    }

    /// Arrows walk the shelf (or the open menu), Return is the main button, Esc closes the menu.
    private var keys: some View {
        Group {
            Button("") { controller.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { controller.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            if controller.menuOpen {
                Button("") { controller.press(.up) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { controller.press(.down) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("") { controller.press(.cross) }.keyboardShortcut(.defaultAction)
                Button("") { controller.closeMenu() }.keyboardShortcut(.cancelAction)
            } else if data.welcome {
                Button("") { controller.run(.pairPS5) }.keyboardShortcut(.defaultAction)
            }
        }
        .disabled(nav.covered)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Notices and messages

    private var banners: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = data.notice {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.text).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        if !notice.detail.isEmpty { Text(notice.detail).font(.system(size: 12)).foregroundStyle(look.soft).lineLimit(1) }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(notice.buttons.enumerated()), id: \.offset) { i, button in
                        Button(button.title) { controller.run(button.action) }
                            .buttonStyle(LookButtonStyle(primary: i == 0, focused: focused(button.action), height: 34))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(look.baseColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if let message = data.message {
                HStack(spacing: 10) {
                    Text(message).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Button { controller.run(.dismissMessage) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 22, height: 22).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fechar aviso")
                }
                .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
                .background(look.baseColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .frame(maxWidth: 700, alignment: .leading)
        .padding(.top, 4)
    }

    // MARK: Title, buttons, line and shelf

    private func page(height: CGFloat, width: CGFloat, tile: CGFloat, fits: Int) -> some View {
        controller.fits = fits
        let size = min(62, max(38, height * 0.075))
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                if data.consoles.count > 1 {
                    HStack(spacing: 10) {
                        ForEach(data.consoles) { c in
                            LookChip(title: c.name, on: c.id == data.selected, focused: focused(.console(c.id))) {
                                controller.run(.console(c.id))
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }
                Text(data.title)
                    .font(.system(size: size, weight: .heavy)).kerning(-1)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .shadow(color: look.baseColor.opacity(0.7), radius: 12)
                    .accessibilityAddTraits(.isHeader)
                Text(data.status)
                    .font(.system(size: 16)).foregroundStyle(look.soft).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let profile = data.profile {
                    Text(profile).font(.system(size: 12)).foregroundStyle(look.soft.opacity(0.85)).lineLimit(1)
                }
            }
            .frame(maxWidth: min(720, width * 0.72), alignment: .leading)
            buttonRow.padding(.top, 18)
            wire.padding(.top, 22)
            shelf(tile: tile, fits: fits)
        }
    }

    private var buttonRow: some View {
        HStack(spacing: 12) {
            if data.busy { ProgressView().controlSize(.small) }
            ForEach(Array(data.buttons.enumerated()), id: \.offset) { i, button in
                Button { controller.run(button.action) } label: {
                    Label(button.title, systemImage: button.icon).labelStyle(.titleAndIcon)
                }
                .buttonStyle(LookButtonStyle(primary: i == 0, focused: focused(button.action)))
                .keyboardShortcut(i == 0 && !controller.menuOpen && !nav.covered && button.action != .cancel ? .defaultAction : nil)
                .fixedSize()
            }
            Button { controller.openMenu() } label: {
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).frame(width: 50, height: 50)
                    .background(look.midColor.opacity(0.92), in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padRing(focused(.menu), radius: 25)
            .help("Mais opções")
            .accessibilityLabel("Mais opções")
        }
    }

    /// The link between the console and this Mac.
    private var wire: some View {
        HStack(spacing: 12) {
            Image(systemName: "playstation.logo").font(.system(size: 16))
            Text(data.wireConsole).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            WireLine()
                .stroke(data.wire == .off ? Color.white.opacity(0.2) : look.luzColor,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: data.wire == .away ? [8, 9] : []))
                .frame(height: 3)
            Text(data.wireLabel).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(data.wire == .off ? look.soft : .white)
            Image(systemName: "laptopcomputer").font(.system(size: 16))
        }
        .help(data.wireHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ligação com \(data.wireConsole): \(data.wireLabel)")
    }

    private func shelf(tile: CGFloat, fits: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(data.shelf.isEmpty ? "" : "Seus jogos").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                if let last = data.lastSession {
                    Text("Última sessão \(last)").font(.system(size: 12)).foregroundStyle(look.soft).lineLimit(1)
                        .help(data.lastSessionDetail ?? "")
                }
            }
            .frame(height: 18)
            HStack(spacing: 14) {
                if !data.shelf.isEmpty {
                    ForEach(PlayLogic.visible(data, fits: fits)) { game in cover(game, size: tile) }
                    Button { controller.run(.showAll) } label: {
                        Text("Ver tudo").font(.system(size: 15, weight: .semibold))
                            .frame(width: tile, height: tile)
                            .background(look.midColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padRing(focused(.showAll), radius: 12)
                }
                Spacer(minLength: 0)
            }
            .frame(height: tile)
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private func cover(_ game: PlayGame, size: CGFloat) -> some View {
        let selected = game.titleID == data.selectedGame
        let open = data.openGame.map { PlayLogic.same($0, game.titleID) } ?? false
        return Button {
            // A click chooses; a double click opens.
            let event = NSApp.currentEvent
            let double = event?.type == .leftMouseUp && (event?.clickCount ?? 1) >= 2
            controller.run(double ? .openShelf(game.titleID) : .choose(game.titleID))
        } label: {
            CoverTile(image: data.covers[game.titleID], name: game.name, size: size)
                .overlay(alignment: .bottom) { if open { look.luzColor.frame(height: 6) } }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.65), lineWidth: 2).padding(-3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padRing(focused(.openShelf(game.titleID)), radius: 12)
        .help(game.name)
        .accessibilityLabel(open ? "\(game.name), aberto no console" : game.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Abrir") { controller.run(.openShelf(game.titleID)) }
    }

    // MARK: Options menu

    private var menu: some View {
        ZStack {
            // Up over the tab bar too.
            Color.black.opacity(0.5).contentShape(Rectangle()).onTapGesture { controller.closeMenu() }
                .padding(.top, -120)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(data.menuTitle).font(.system(size: 20, weight: .bold)).lineLimit(1)
                ForEach(data.menuInfo, id: \.self) { line in
                    Text(line).font(.system(size: 12)).foregroundStyle(look.soft).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .vertical) {
                    menuList
                    ScrollViewReader { proxy in
                        ScrollView { menuList }
                            .onChange(of: controller.highlight) { _, i in if let i { proxy.scrollTo(i) } }
                    }
                }
                .padding(.top, 8)
            }
            .padding(20)
            .frame(width: 440)
            .background(look.baseColor, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(look.midColor))
            .padding(.vertical, 12)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { controller.closeMenu() }
        }
    }

    private var menuList: some View {
        VStack(spacing: 2) {
            ForEach(Array(data.menu.enumerated()), id: \.offset) { i, item in
                Button { controller.run(item.action) } label: {
                    HStack(spacing: 10) {
                        Text(item.action == .remove && controller.removing ? "Remover mesmo? Escolha de novo" : item.title)
                            .font(.system(size: 14, weight: .medium)).lineLimit(1)
                            .foregroundStyle(item.destructive ? Color(red: 1, green: 0.55, blue: 0.5) : .white)
                        Spacer(minLength: 0)
                        if item.checked { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(controller.highlight == i ? look.midColor : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.enabled)
                .opacity(item.enabled ? 1 : 0.4)
                .onHover { if $0, item.enabled { controller.highlight = i } }
                .accessibilityAddTraits(item.checked ? .isSelected : [])
                .id(i)
            }
        }
    }
}

private struct WireLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

// MARK: - First run

/// What LANPlay does, the three pairing steps and the consoles found.
struct WelcomeCard: View {
    @Environment(\.look) private var look
    var found: [PlayFound]
    var focus: PlayAction?
    var perform: (PlayAction) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Jogue o seu PS5 no Mac").font(.system(size: 42, weight: .heavy)).kerning(-1)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("Pareie o console uma vez. Depois, é só abrir o LANPlay e continuar o jogo de onde parou, em casa ou fora.")
                            .font(.system(size: 16)).foregroundStyle(look.soft).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            Button { perform(.pairPS5) } label: { Label("Parear PS5", systemImage: "link") }
                                .buttonStyle(LookButtonStyle(primary: true, focused: focus == .pairPS5))
                            Button("Tenho um PS4") { perform(.pairPS4) }
                                .buttonStyle(LookButtonStyle(focused: focus == .pairPS4))
                        }
                        .padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 10) {
                        step(1, "Entre na sua conta PSN", "Só para obter o ID da conta; a senha fica com a Sony.")
                        step(2, "No PS5, abra Vincular dispositivo", "Configurações, Sistema, Reprodução Remota")
                        step(3, "Digite o código de 8 dígitos", "O que aparece na tela da TV. Leva menos de um minuto.")
                    }
                    .frame(maxWidth: 440)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("Encontrados na sua rede").font(.system(size: 14, weight: .semibold))
                        ProgressView().controlSize(.mini)
                        Text("procurando…").font(.system(size: 12)).foregroundStyle(look.soft)
                    }
                    ForEach(found, id: \.address) { f in
                        row(f.name, "\(f.on ? "Ligado" : "Em repouso"), \(f.address)", "Parear", .pairFound(f.address))
                    }
                    row("Não aparece?", "Ligue o console ou digite o IP dele", "Digitar IP", .pairManual)
                }
            }
            .padding(.top, 72) // room for a notice
            .padding(.bottom, 16)
            .padding(.horizontal, 8)
        }
    }

    private func row(_ title: String, _ detail: String, _ button: String, _ action: PlayAction) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                Text(detail).font(.system(size: 13)).foregroundStyle(look.soft).lineLimit(1)
            }
            Spacer()
            Button(button) { perform(action) }.buttonStyle(LookButtonStyle(focused: focus == action, height: 34))
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(look.midColor.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.system(size: 15, weight: .heavy)).foregroundStyle(LookPalette.ink)
                .frame(width: 30, height: 30).background(look.luzColor, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .bold))
                Text(detail).font(.system(size: 13)).foregroundStyle(look.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(look.midColor.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }
}
