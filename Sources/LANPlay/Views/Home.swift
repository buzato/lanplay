import AppKit
import CoreWLAN
import SwiftUI

/// The home screen: the frame with the tabs (Jogar, Biblioteca, Sessões, Ajustes), lit by the chosen
/// game's cover. With nothing paired, Jogar shows the welcome with the pairing steps and the consoles found.
struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var discovery: ConsoleDiscovery
    @EnvironmentObject var psn: PSNSession
    var gamepadName: String?
    var battery: Gamepad.Battery?
    var onTestTriggers: () -> Void = {}
    var onConnect: (Console) -> Void

    @StateObject private var nav = HomeNav()

    var body: some View {
        HomeShell(psnApp: model.psnApp, library: model.library, gamepadName: gamepadName, battery: battery,
                  onTestTriggers: onTestTriggers, onConnect: onConnect)
            .environmentObject(nav)
            .frame(minWidth: 1000, minHeight: 720)
            // The controller drives the screen while it is up.
            .onAppear {
                guard model.session == nil else { return }
                model.gamepad.dialogHandler = { [weak nav] button in nav?.press(button) }
                model.gamepad.stickSideways = true
            }
            .onDisappear {
                // A session's own question or menu may already hold the controller: leave it there.
                if model.quickMenuSelection == nil, !model.askingToLeave { model.gamepad.dialogHandler = nil }
            }
    }

    static func shortName(_ vendor: String) -> String {
        vendor.contains("DualSense") ? "DualSense" : vendor.contains("DUALSHOCK") ? "DualShock 4" : vendor
    }

    /// "agora", "há 5 min", "hoje, 20:41", "ontem, 22:10", "12 de nov., 22:10".
    nonisolated static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 90 { return "agora" }
        if s < 3600 { return "há \(Int(s / 60)) min" }
        let when = SessionText.when(date, now: now)
        return when.prefix(1).lowercased() + when.dropFirst()
    }

    static func batteryIcon(_ b: Gamepad.Battery) -> String {
        if b.charging { return "battery.100percent.bolt" }
        return switch b.level {
        case ..<0.15: "battery.0percent"
        case ..<0.4: "battery.25percent"
        case ..<0.65: "battery.50percent"
        case ..<0.9: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

// MARK: - Frame

/// The backdrop, the bar with the tabs and the page under it.
struct HomeFrame<Page: View>: View {
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var art: CGImage?
    var palette = LookPalette.own
    var bar = HomeBar()
    @ViewBuilder var page: Page

    var body: some View {
        ZStack {
            LookBackdrop(art: art, strength: nav.tab == .play ? 1 : 0.22)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: art.map(ObjectIdentifier.init))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: nav.tab)
            VStack(spacing: 0) {
                bar
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.look, palette)
        .foregroundStyle(.white)
        .tint(palette.luzColor)
        .preferredColorScheme(.dark)
    }
}

/// The name, the tabs, the controller and the PSN. The title bar is hidden, so the window's buttons
/// sit in the safe area above it.
struct HomeBar: View {
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look
    var controller: String?
    var battery: Gamepad.Battery?
    var psn = false
    /// The sign-in that lists and opens the games is no longer valid.
    var psnExpired = false
    var onTestTriggers: () -> Void = {}
    @State private var aboutController = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Capsule().fill(look.luzColor).frame(width: 22, height: 5)
                Text("LANPlay").font(.system(size: 20, weight: .heavy)).fixedSize()
            }
            .padding(.trailing, 18)
            if nav.usingPad { key("L1") }
            ForEach(HomeTab.allCases) { tab in
                LookChip(title: tab.title, on: nav.tab == tab, quiet: true) { nav.tab = tab }
                    .help("\(tab.title) (⌘\(tab.rawValue + 1))")
            }
            if nav.usingPad { key("R1") }
            Spacer(minLength: 12)
            controllerChip
            if psn {
                chip {
                    Circle().fill(psnExpired ? Color.lookWarning : Color(red: 0.239, green: 0.863, blue: 0.518)).frame(width: 7, height: 7)
                    Text(psnExpired ? "PSN vencida" : "PSN conectada").fixedSize()
                }
            }
        }
        .padding(.horizontal, 48)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func key(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .bold)).foregroundStyle(LookPalette.ink)
            .fixedSize().padding(.horizontal, 7).frame(height: 20).background(.white, in: Capsule())
            .accessibilityHidden(true)
    }

    @ViewBuilder private var controllerChip: some View {
        if let controller {
            let name = HomeView.shortName(controller)
            Button { aboutController = true } label: {
                chip {
                    Image(systemName: "gamecontroller")
                    Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: 150).fixedSize(horizontal: true, vertical: false)
                    if let battery {
                        Image(systemName: HomeView.batteryIcon(battery))
                        Text(battery.label).fixedSize()
                    }
                }
                .foregroundStyle(battery?.low == true ? Color(red: 1, green: 0.5, blue: 0.45) : .white)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Controle \(name)\(battery.map { ", bateria \($0.label)" } ?? "")")
            .popover(isPresented: $aboutController, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(controller).font(.headline)
                    Text("Vibração fina: ligue o cabo USB").font(.callout).foregroundStyle(.secondary)
                    if controller.contains("DualSense") {
                        Button("Testar gatilhos") { onTestTriggers() }
                            .help("Por 5 segundos: R2 fica duro como um gatilho de arma e L2 vibra")
                    }
                }
                .padding(14)
            }
        } else {
            chip { Image(systemName: "gamecontroller"); Text("Nenhum controle").fixedSize() }
                .foregroundStyle(look.soft)
                .help("Ligue o controle pelo Bluetooth ou cabo")
        }
    }

    private func chip<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 7, content: content)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12).frame(height: 32)
            .background(look.midColor.opacity(0.7), in: Capsule())
    }
}

// MARK: - The app's side

/// What the home screen keeps between sessions, until the app quits.
@MainActor
private enum HomeMemory {
    static var console: UUID?
    static var updateLater = false
    static var signInLater = false
    static var hiddenFound: Set<String> = []
}

/// Reads the app's objects, turns them into the plain values the pages take, and does what they ask.
private struct HomeShell: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var discovery: ConsoleDiscovery
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var nav: HomeNav
    @ObservedObject var psnApp: PSNAppSession
    @ObservedObject var library: GameLibrary
    @ObservedObject var art = GameArt.shared
    @ObservedObject var history = SessionHistory.shared
    @ObservedObject var updater = AppUpdater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var gamepadName: String?
    var battery: Gamepad.Battery?
    var onTestTriggers: () -> Void
    var onConnect: (Console) -> Void

    private enum Sheet: Identifiable {
        case network(Console), away(Console), settings(Console), pair(host: String, ps5: Bool), signIn
        var id: String {
            switch self {
            case .network: "network"
            case .away: "away"
            case .settings: "settings"
            case .pair: "pair"
            case .signIn: "signIn"
            }
        }
    }

    @State private var sheet: Sheet?
    @State private var selected = HomeMemory.console
    @State private var chosen: String?
    @State private var message: String?
    /// The network search had time to answer.
    @State private var settled = false
    @State private var palette = LookPalette.own
    /// Dismissed notices live in HomeMemory; this redraws them.
    @State private var dismissals = 0
    @State private var mouse = CGPoint.zero
    @StateObject private var glance = NetworkGlance()

    /// With a PS4 around, its edition of a game also counts.
    private var hasPS4: Bool { store.consoles.contains { !$0.ps5 } }

    private var console: Console? {
        store.consoles.first { $0.id == selected } ?? model.primaryConsole ?? store.consoles.first
    }

    var body: some View {
        let data = page()
        let cover = data.selectedGame.flatMap { data.covers[$0] }
        let consoleID = console?.id
        HomeFrame(art: cover, palette: palette,
                  bar: HomeBar(controller: gamepadName, battery: battery, psn: psn.isLoggedIn || psnApp.isConnected || psnApp.expired, psnExpired: psnApp.expired,
                               onTestTriggers: onTestTriggers)) {
            switch nav.tab {
            case .play:
                PlayPageView(data: data, perform: perform)
            case .library:
                LibraryPage(library: library, signedIn: psnApp.isConnected, expired: psnApp.expired, openTitleID: openTitleID,
                            onPlay: play, onSignIn: { sheet = .signIn })
            case .sessions:
                SessionsPage()
            case .settings:
                SettingsPage()
            }
        }
        .background { shortcuts }
        .onContinuousHover(coordinateSpace: .global) { phase in
            // The mouse moved: the controller's ring and hints go away.
            guard case .active(let point) = phase, point != mouse else { return }
            mouse = point
            if nav.usingPad { nav.usingPad = false }
        }
        .task(id: cover.map(ObjectIdentifier.init)) {
            // The cover's colours, off the main thread; kept per picture by the task's identity.
            let next: LookPalette
            if let cover { next = await Task.detached { LookPalette.from(cover) }.value } else { next = .own }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { palette = next }
        }
        .task(id: psnApp.isConnected) { await library.load() }
        .task(id: consoleID) {
            settled = false
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { settled = true }
        }
        .onAppear {
            glance.watch(console)
            library.keepBothEditions = hasPS4
            nav.onClose["home"] = { sheet = nil }
        }
        .onChange(of: hasPS4) { _, both in library.keepBothEditions = both }
        .onChange(of: console?.host) { _, _ in glance.watch(console) }
        .onDisappear {
            glance.watch(nil)
            nav.onClose["home"] = nil
        }
        // A game that has just opened on the console takes the screen.
        .onChange(of: openHere) { old, new in if old.console == new.console, new.title != nil { chosen = nil } }
        .onChange(of: model.waking) { _, id in if let id { select(id) } }
        .onChange(of: model.reaching) { _, id in if let id { select(id) } }
        .onChange(of: sheet != nil) { _, open in nav.covered = open }
        .sheet(item: $sheet, content: sheetView)
    }

    private var shortcuts: some View {
        Group {
            ForEach(HomeTab.allCases) { tab in
                Button("") { nav.tab = tab }.keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")))
            }
            Button("") { nav.tab = .settings }.keyboardShortcut(",")
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .network(let c): NetworkTestSheet(console: c)
        case .away(let c): AwayAccessSheet(console: c)
        case .settings(let c):
            ConsoleSettingsSheet(console: c, initial: c.settings ?? store.settings) { new in update(c) { $0.settings = new } }
        case .pair(let host, let ps5):
            PairSheet(initialHost: host, initialPS5: ps5) { console in
                store.consoles.append(console)
                select(console.id)
                self.sheet = nil
            }
            .environmentObject(store).environmentObject(psn).environmentObject(model)
        case .signIn:
            SonyLoginSheet()
                .environmentObject(psn).environmentObject(store).environmentObject(model)
                .onDisappear {
                    model.objectWillChange.send()
                    Task { await library.load() } // signing in already read it again
                }
        }
    }

    // MARK: What the page shows

    private struct OpenGame: Equatable { var console: UUID?; var title: String? }

    private var openHere: OpenGame {
        OpenGame(console: console?.id, title: console.flatMap { model.runningGame(for: $0, live: discovery.match($0))?.titleID })
    }

    /// The game open on the chosen console, else on any other (for the library).
    private var openTitleID: String? {
        ([console].compactMap { $0 } + store.consoles).lazy
            .compactMap { model.runningGame(for: $0, live: discovery.match($0))?.titleID }.first
    }

    private func game(_ g: PSNLibrary.Game) -> PlayGame {
        PlayGame(titleID: g.titleID, name: g.name, platform: g.platform, imageURL: g.imageURL,
                 minutes: g.minutesPlayed, lastPlayed: g.lastPlayed)
    }

    private func world(chosen: String?) -> PlayWorld {
        var w = PlayWorld()
        w.consoles = store.consoles.map { c in
            let live = discovery.match(c)
            let running = model.runningGame(for: c, live: live)
            let seen = c.lastGame
            return PlayConsole(
                id: c.id, name: c.nickname, ps5: c.ps5, address: live?.address ?? c.host,
                system: FoundConsole.readableVersion(live?.systemVersion ?? ""),
                external: !(c.externalHost?.trimmingCharacters(in: .whitespaces).isEmpty ?? true),
                ownSettings: c.settings != nil, autoConnect: store.autoConnectID == c.id,
                lastGame: seen.map { PlayGame(titleID: $0.titleID, name: $0.name, platform: c.ps5 ? "PS5" : "PS4",
                                              lastPlayed: $0.lastSeen) },
                openSince: seen.flatMap { s in running.map { PlayLogic.same($0.titleID, s.titleID) } == true ? s.firstSeen : nil })
        }
        w.library = library.games.map(game)
        w.chosen = chosen
        w.remotePlay = psn.isLoggedIn
        w.psnApp = psnApp.isConnected
        w.expired = psnApp.expired
        w.signInLater = HomeMemory.signInLater
        w.updateLater = HomeMemory.updateLater
        if case let .ready(version, notes) = updater.state { w.update = (version, notes) }
        w.dualSense = gamepadName?.contains("DualSense") == true
        w.hiddenFound = HomeMemory.hiddenFound
        w.found = discovery.unpaired(store.consoles)
            .map { PlayFound(name: $0.name, address: $0.address, ps5: $0.ps5, on: $0.state == .on) }
        // Waking and opening have their own line on the page.
        let own = model.opening != nil || model.reaching != nil || (model.waking != nil && model.status?.hasPrefix("Acordando") == true)
        w.message = (own ? nil : model.status) ?? message

        guard let console else { return w }
        w.selected = console.id
        let live = discovery.match(console)
        w.link = switch live?.state {
        case .on?: .on
        case .standby?: .standby
        case .unknown?: .answering
        case nil: settled ? .away : .searching
        }
        if let running = model.runningGame(for: console, live: live) {
            w.open = PlayGame(titleID: running.titleID, name: running.name, platform: console.ps5 ? "PS5" : "PS4")
        }
        w.history = SessionRecord.totals(history.records.filter { $0.console == console.nickname })
            .sorted { $0.last > $1.last }
            .compactMap { t in
                t.titleID.map { PlayGame(titleID: $0, name: t.name, platform: console.ps5 ? "PS5" : "PS4",
                                         minutes: t.seconds / 60, lastPlayed: t.last) }
            }
        w.waking = model.waking == console.id
        w.opening = model.opening?.console == console.id
        w.reaching = model.reaching == console.id
        w.networkHeadline = glance.headline
        w.networkDetail = glance.detail.trimmingCharacters(in: .whitespaces)
        if let last = history.records.first(where: { $0.console == console.nickname }) {
            w.lastSession = "\(HomeView.relative(last.start)), \(SessionText.duration(last.seconds))"
            w.lastSessionDetail = String(format: "Latência %.1f ms, perda %.2g %%, %.0f Mbps",
                                         last.avgRttMs, last.avgLossPct, last.avgBitrateMbps)
        }
        return w
    }

    /// The settings the next session would use, when they are not the general ones.
    private func profile(_ game: String?) -> String? {
        let own = game.flatMap { store.gameProfiles[$0] }
        guard let s = own ?? console?.settings else { return nil }
        var parts = [s.hevc && s.hdr ? "HDR" : "SDR", s.pacing == .smooth ? "ritmo suave" : "ritmo imediato",
                     "\(s.bitrateKbps / 1000) Mbps"]
        if s.interpolation { parts.append("interpolação ligada") }
        return "\(own != nil ? "Perfil do jogo" : "Configurações deste console"): \(parts.joined(separator: ", "))"
    }

    private func page() -> PlayData {
        _ = dismissals
        var data = PlayLogic.data(world(chosen: chosen))
        // Only the profile the session would really use: of the game open, or of the one to be opened.
        let used = data.buttons.first?.action == .open || (data.openGame != nil && data.openGame == data.selectedGame)
        data.profile = profile(used ? data.shelf.first { $0.titleID == data.selectedGame }?.name : nil)
        for g in data.shelf {
            if let url = g.imageURL { art.hint(url, for: g.titleID) }
            data.covers[g.titleID] = art.cover(for: g.titleID)
        }
        return data
    }

    // MARK: What the page asks

    private func select(_ id: UUID) {
        guard id != console?.id else { return }
        selected = id
        HomeMemory.console = id
        chosen = nil
    }

    private func perform(_ action: PlayAction) {
        switch action {
        case .choose(let id):
            chosen = id
        case .openShelf(let id):
            // Picked with the hand: do what the main button would say for it.
            chosen = id
            var w = world(chosen: id)
            w.waking = false
            w.opening = false
            w.reaching = false
            let data = PlayLogic.data(w)
            if let main = data.buttons.first?.action { run(main, game: data.shelf.first { PlayLogic.same($0.titleID, id) }) }
        case .showAll:
            nav.tab = .library
        case .console(let id):
            select(id)
        case .nextConsole:
            guard let i = store.consoles.firstIndex(where: { $0.id == console?.id }) else { return }
            select(store.consoles[(i + 1) % store.consoles.count].id)
        case .pairPS5: sheet = .pair(host: "", ps5: true)
        case .pairPS4: sheet = .pair(host: "", ps5: false)
        case .pairManual: sheet = .pair(host: "", ps5: true)
        case .pairFound(let address):
            sheet = .pair(host: address, ps5: discovery.consoles.first { $0.address == address }?.ps5 ?? true)
        case .hideFound:
            HomeMemory.hiddenFound.formUnion(discovery.unpaired(store.consoles).map(\.address))
            dismissals += 1
        case .updateNow: updater.installNow()
        case .updateLater:
            HomeMemory.updateLater = true
            dismissals += 1
        case .signIn: sheet = .signIn
        case .signInLater:
            HomeMemory.signInLater = true
            dismissals += 1
        case .testTriggers: onTestTriggers()
        case .dismissMessage:
            model.cancelAutoConnect() // its notice is the only thing on screen to close
            model.status = nil
            message = nil
        default:
            let data = page()
            run(action, game: data.shelf.first { $0.titleID == data.selectedGame })
        }
    }

    /// The actions on the chosen console.
    private func run(_ action: PlayAction, game: PlayGame?) {
        guard let console else { return }
        message = nil
        switch action {
        case .play, .connectOnly:
            model.status = nil
            onConnect(console)
        case .open:
            guard let game else { return onConnect(console) }
            model.openGame(PSNLibrary.Game(titleID: game.titleID, name: game.name, platform: game.platform, imageURL: game.imageURL,
                                           lastPlayed: game.lastPlayed, minutesPlayed: game.minutes),
                           on: console, store: store)
        case .controller: model.connectWhenReady(console, store: store, kind: .controllerOnly)
        case .voice: model.connectWhenReady(console, store: store, kind: .voiceOnly)
        case .internet: model.connectOverInternet(console, store: store)
        case .wake:
            message = console.sendWakeup() ? "Sinal enviado. O \(console.ps5 ? "PS5" : "PS4") leva uns 20 segundos para ligar."
                : "Não foi possível enviar o sinal para \(console.host)."
        case .cancel: model.cancelConnect()
        case .consoleSettings: sheet = .settings(console)
        case .resetSettings: update(console) { $0.settings = nil }
        case .testNetwork: sheet = .network(console)
        case .awayAccess: sheet = .away(console)
        case .autoConnect: store.autoConnectID = store.autoConnectID == console.id ? nil : console.id
        case .remove:
            if [model.waking, model.reaching, model.opening?.console].contains(console.id) { model.cancelConnect() }
            store.consoles.removeAll { $0.id == console.id }
            selected = nil
            chosen = nil
        default: break
        }
    }

    /// A game picked in the library.
    private func play(_ game: PSNLibrary.Game) {
        nav.tab = .play
        guard let id = PlayLogic.target(platform: game.platform, consoles: store.consoles.map { ($0.id, $0.ps5) },
                                        selected: console?.id),
              let target = store.consoles.first(where: { $0.id == id }) else {
            message = "Pareie um console primeiro."
            return
        }
        select(id)
        chosen = game.titleID
        message = nil
        model.openGame(game, on: target, store: store)
    }

    private func update(_ console: Console, _ change: (inout Console) -> Void) {
        guard let i = store.consoles.firstIndex(where: { $0.id == console.id }) else { return }
        change(&store.consoles[i])
    }
}

/// The network now: a few pings to the console every 30 s plus the Mac's Wi-Fi link.
@MainActor
final class NetworkGlance: ObservableObject {
    @Published private(set) var headline = "Medindo…"
    @Published private(set) var detail = " "
    private var task: Task<Void, Never>?

    func watch(_ console: Console?) {
        task?.cancel()
        guard let console else { return }
        let host = console.host
        task = Task { [weak self] in
            while !Task.isCancelled {
                let rtts = await Task.detached { NetworkTest.ping(host: host, count: 5) }.value
                guard let self, !Task.isCancelled else { return }
                self.update(rtts: rtts)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func update(rtts: [Double?]) {
        var link: Double?, band: String?
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn(), wifi.ssid() != nil || wifi.rssiValue() != 0 {
            link = wifi.transmitRate()
            band = switch wifi.wlanChannel()?.channelBand {
            case .band2GHz?: "2,4 GHz"
            case .band5GHz?: "5 GHz"
            case .band6GHz?: "6 GHz"
            default: nil
            }
        }
        let medium = link == nil ? "Cabo" : band.map { "Wi-Fi \($0)" } ?? "Wi-Fi"
        guard let r = NetworkTest.analyse(rtts: rtts, linkMbps: link, band: band) else {
            headline = medium
            detail = "O console não respondeu ao ping"
            return
        }
        headline = "\(medium), \(r.rttMs.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "pt_BR")))) ms"
        let rec = r.recommendation
        detail = "Recomendado: \(rec.bitrateKbps / 1000) Mbps, ritmo \(rec.pacing == .smooth ? "suave" : "imediato")"
    }
}
