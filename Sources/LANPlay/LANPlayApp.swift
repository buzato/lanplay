import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import CChiaki

@main
struct LANPlayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()
    @StateObject private var model = AppModel()

    var body: some Scene {
        // A single window: connecting from the menu bar brings this one back instead of opening a second.
        Window("LANPlay", id: "main") {
            RootView()
                .environmentObject(store)
                .environmentObject(model)
                .onOpenURL { url in model.open(url, store: store) }
        }
        .handlesExternalEvents(matching: ["lanplay"])
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("Jogo") {
                Button("Painel de diagnóstico") { store.settings.showOverlay.toggle() }
                    .keyboardShortcut("d")
                Button("Tela cheia") { NSApp.keyWindow?.toggleFullScreen(nil) }
                    .keyboardShortcut("f", modifiers: [.command, .control])
                Button("Teclado e mouse como controle") { model.toggleKeyboardMouse() }
                    .keyboardShortcut("k")
                    .disabled(model.session == nil)
                Button("Exportar diagnóstico da sessão…") { model.exportDiagnostics() }
                    .disabled(model.session == nil)
                Button("Microfone") { model.session?.toggleMicrophone() }
                    .keyboardShortcut("m")
                    .disabled(model.session == nil)
                Button("Ajuste da imagem: \((model.session?.video.scaling ?? store.settings.scaling).next.shortLabel)") {
                    model.cycleScaling(store: store)
                }
                .keyboardShortcut("i")
                .disabled(model.session == nil)
                Button("Menu rápido") { model.toggleQuickMenu() }
                    .keyboardShortcut("j")
                    .disabled(model.session == nil)
                Button("Interpolação: desligar, ligar, comparar") { model.session?.cycleInterpolation() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(model.session == nil)
                Button("Salvar clipe (últimos 30 s)") { model.session?.saveClip() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(model.session == nil)
                Button("Picture in Picture") { model.session?.togglePictureInPicture() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(model.session == nil)
                Button("Capturar tela") { model.session?.captureScreenshot() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.session == nil)
                Button("Sair da sessão…") { model.requestLeave() }
                    .keyboardShortcut(.escape, modifiers: [.command])
                    .disabled(model.session == nil)
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(store)
                .environmentObject(model)
                .environmentObject(model.discovery)
                .environmentObject(model.psn)
        } label: {
            Image(systemName: model.session == nil ? "gamecontroller" : "gamecontroller.fill")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // One LANPlay at a time: two copies would fight over the controller and the console.
        // The copy opened last wins, so opening a new build replaces the old one.
        let me = NSRunningApplication.current
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where other.processIdentifier != me.processIdentifier {
            other.terminate()
        }
        lp_init()
        MainActor.assumeIsolated { ConsoleNotifier.shared.setUp() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    // The menu bar icon keeps working with the window closed; quit from its menu or with ⌘Q.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AWDLGuard.shared.release() }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var session: StreamSession?
    /// Console being woken up before connecting, and what the home screen should say about it.
    @Published var waking: UUID?
    @Published var status: String?
    let gamepad = Gamepad()
    let discovery = ConsoleDiscovery()
    let psn = PSNSession()
    /// Optional PlayStation-app login, for presence (the game open) and catalog covers.
    let psnApp = PSNAppSession()
    /// The account's games, for the home screen and the library.
    let library = GameLibrary()
    private var activity: NSObjectProtocol?
    private var wakeTask: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()

    init() {
        discovery.start()
        AppUpdater.shared.start()
        gamepad.onHotkey = { [weak self] action in self?.hotkey(action) }
        // Remember which game each console runs (home screen: "open since", "last game").
        discovery.$consoles.sink { [weak self] found in
            self?.recordGames(found)
            DispatchQueue.main.async { self?.refreshIntegrations() } // after the new value lands
        }.store(in: &cancellables)
        GameArt.shared.$covers.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshIntegrations() } }.store(in: &cancellables)
        $session.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshIntegrations() } }.store(in: &cancellables)
        let psnApp = self.psnApp
        GameArt.shared.psnToken = { try await psnApp.validToken() }
        library.token = { try await psnApp.validToken() }
        psnApp.onAccountChange = { [weak self] in
            // Another account: the games of the last one must not stay to be opened.
            guard let self else { return }
            self.library.forget()
            if self.psnApp.isConnected { Task { await self.library.load(force: true) } }
        }
        // Never leave the mouse captured when switching to another app.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.setKeyboardMouse(false) }
        }
    }

    @Published var overlayToggles = 0

    /// Saves the session's per-second history as CSV wherever the user picks.
    func exportDiagnostics() {
        guard let session else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        panel.nameFieldStringValue = "LANPlay \(session.console.nickname) \(f.string(from: Date())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try session.diagnosticsCSV().write(to: url, atomically: true, encoding: .utf8)
            session.show(notice: "Diagnóstico salvo: \(url.lastPathComponent)")
        } catch {
            session.show(notice: "Não foi possível salvar: \(error.localizedDescription)")
        }
    }

    func toggleKeyboardMouse() {
        guard let session else { return }
        session.setKeyboardMouse(!session.keyboardMouse)
    }

    private func hotkey(_ action: HotkeyAction) {
        switch action {
        case .toggleOverlay: overlayToggles += 1
        case .toggleFullScreen: NSApp.keyWindow?.toggleFullScreen(nil)
        case .endSession: requestLeave()
        case .screenshot: session?.captureScreenshot()
        case .toggleMicrophone: session?.toggleMicrophone()
        case .cycleInterpolation: session?.cycleInterpolation()
        case .quickMenu: toggleQuickMenu()
        case .saveClip: session?.saveClip()
        }
    }

    /// Next picture fit (whole, fill, stretch), saved with the settings the session is using.
    func cycleScaling(store: Store) {
        guard let session else { return }
        let next = session.video.scaling.next
        session.setScaling(next)
        if let i = store.consoles.firstIndex(where: { $0.id == session.console.id }), store.consoles[i].settings != nil {
            store.consoles[i].settings?.scaling = next
        } else {
            store.settings.scaling = next
        }
    }

    /// The quick menu's vertical sync choice is kept, like the picture fit: in the console's own
    /// settings when it has them, else in the general ones.
    func saveVsync(_ on: Bool, console: Console) {
        guard let store else { return }
        if let i = store.consoles.firstIndex(where: { $0.id == console.id }), store.consoles[i].settings != nil {
            store.consoles[i].settings?.vsync = on
        } else {
            store.settings.vsync = on
        }
    }

    /// Set by the root view, so actions started from the controller can save settings.
    weak var store: Store?

    // MARK: Quick menu

    /// Highlighted line of the in-game menu; nil while it is closed.
    @Published var quickMenuSelection: Int?

    func toggleQuickMenu() {
        if quickMenuSelection != nil { return closeQuickMenu() }
        guard session?.phase == .streaming, !askingToLeave else { return }
        quickMenuSelection = 0
        gamepad.dialogHandler = { [weak self] button in self?.quickMenuButton(button) }
    }

    func closeQuickMenu() {
        quickMenuSelection = nil
        if !askingToLeave { gamepad.dialogHandler = nil }
    }

    private func quickMenuButton(_ button: PSButton) {
        guard let selection = quickMenuSelection else { return }
        let items = quickMenuItems()
        switch QuickMenuNavigation.handle(button, selection: selection, count: items.count) {
        case .move(let i): quickMenuSelection = i
        case .run(let i): runQuickMenuItem(i)
        case .close: closeQuickMenu()
        case .none: break
        }
    }

    func runQuickMenuItem(_ index: Int) {
        let items = quickMenuItems()
        guard items.indices.contains(index) else { return }
        quickMenuSelection = index
        if items[index].run() { closeQuickMenu() } else { objectWillChange.send() } // refresh the values shown
    }

    /// What the menu offers right now, with each setting's current value.
    func quickMenuItems() -> [QuickMenuItem] {
        guard let session else { return [] }
        var items: [QuickMenuItem] = []
        if let mode = session.interpolationMode {
            let label = switch mode { case .off: "desligada"; case .on: "ligada"; case .compare: "comparando" }
            items.append(QuickMenuItem(id: "interp", icon: "film.stack", title: "Interpolação", value: label) {
                session.cycleInterpolation(); return false
            })
        }
        items.append(QuickMenuItem(id: "scale", icon: "arrow.up.left.and.arrow.down.right", title: "Ajuste da imagem",
                                   value: session.video.scaling.shortLabel) { [weak self] in
            if let store = self?.store { self?.cycleScaling(store: store) }
            return false
        })
        items.append(QuickMenuItem(id: "psbutton", icon: "playstation.logo", title: "Botão PS (menu do PS5)") { [weak self] in
            self?.closeQuickMenu()
            self?.gamepad.sendPSTap()
            return false
        })
        items.append(QuickMenuItem(id: "vsync", icon: "rectangle.split.1x2", title: "Sincronia vertical",
                                   value: session.video.output.vsync ? "ligada" : "desligada (menor latência)") { [weak self] in
            session.toggleVsync()
            self?.saveVsync(session.video.output.vsync, console: session.console)
            return false
        })
        let sharp = session.video.output.sharpness
        items.append(QuickMenuItem(id: "sharp", icon: "wand.and.stars", title: "Nitidez",
                                   value: sharp == 0 ? "desligada" : "\(Int(sharp * 100)) %") {
            session.cycleSharpness(); return false
        })
        if session.stats.dynamicRange.hasPrefix("HDR") {
            items.append(QuickMenuItem(id: "hdr", icon: "sun.max", title: "Brilho do HDR",
                                       value: "\(Int(session.video.output.hdrBrightness * 100)) %") {
                session.cycleHDRBrightness(); return false
            })
        }
        items.append(QuickMenuItem(id: "mic", icon: session.microphoneOn ? "mic.fill" : "mic.slash", title: "Microfone",
                                   value: session.microphoneOn ? "ligado" : "desligado") {
            session.toggleMicrophone(); return false
        })
        items.append(QuickMenuItem(id: "overlay", icon: "gauge.with.dots.needle.33percent", title: "Painel de diagnóstico",
                                   value: (store?.settings.showOverlay ?? false) ? "visível" : "oculto") { [weak self] in
            self?.store?.settings.showOverlay.toggle(); return false
        })
        items.append(QuickMenuItem(id: "kbm", icon: "keyboard", title: "Teclado e mouse como controle",
                                   value: session.keyboardMouse ? "ligado" : "desligado") { [weak self] in
            self?.toggleKeyboardMouse(); return true
        })
        items.append(QuickMenuItem(id: "shot", icon: "camera", title: "Capturar tela") {
            // After the menu is gone, so it is not in the picture (it is not: the capture is the stream).
            session.captureScreenshot(); return true
        })
        if let game = session.game {
            let saved = store?.gameProfiles[game] != nil
            items.append(QuickMenuItem(id: "profile", icon: "gamecontroller", title: "Salvar configurações para \(game)",
                                       value: saved ? "substituir" : nil) { [weak self] in
                self?.saveGameProfile(); return true
            })
            if saved {
                items.append(QuickMenuItem(id: "unprofile", icon: "trash", title: "Apagar perfil de \(game)") { [weak self] in
                    self?.store?.gameProfiles[game] = nil
                    session.show(notice: "Perfil de \(game) apagado")
                    return true
                })
            }
        }
        items.append(QuickMenuItem(id: "clip", icon: "film", title: "Salvar clipe (últimos 30 s)",
                                   value: session.clips == nil ? "desligado" : nil) {
            session.saveClip(); return true
        })
        if session.pip != nil {
            items.append(QuickMenuItem(id: "pip", icon: "pip", title: "Picture in Picture",
                                       value: session.pipActive ? "ligado" : "desligado") {
                session.togglePictureInPicture(); return true
            })
        }
        items.append(QuickMenuItem(id: "full", icon: "arrow.up.backward.and.arrow.down.forward", title: "Tela cheia") {
            NSApp.keyWindow?.toggleFullScreen(nil); return true
        })
        items.append(QuickMenuItem(id: "leave", icon: "rectangle.portrait.and.arrow.right", title: "Sair do jogo…") { [weak self] in
            self?.closeQuickMenu()
            self?.requestLeave()
            return false
        })
        return items
    }

    private func recordGames(_ found: [FoundConsole]) {
        guard let store else { return }
        for (i, console) in store.consoles.enumerated() {
            guard let live = ConsoleDiscovery.match(console, in: found),
                  let game = runningGame(for: console, live: live),
                  let next = SeenGame.update(console.lastGame, titleID: game.titleID, name: game.name) else { continue }
            store.consoles[i].lastGame = next
        }
    }

    // MARK: Opening a game

    /// A game PSN was asked to open, to be connected to once PSN accepts the request.
    struct Opening: Equatable {
        let serial = UUID()
        let console: UUID
        let titleID: String
    }
    /// Cleared by any connection that starts meanwhile, so this one does not start on top of it.
    @Published private(set) var opening: Opening?
    private var openTask: Task<Void, Never>?
    /// The console being looked for in the PSN account, for internet play.
    @Published private(set) var reaching: UUID?
    private var reachTask: Task<Void, Never>?

    /// Opens a game of the library: asks PSN to start it on the PS5 and connects. With the game
    /// already open, on a PS4 or without the PSN login, only connects.
    func openGame(_ game: PSNLibrary.Game, on console: Console, store: Store) {
        let live = discovery.match(console)
        let open = runningGame(for: console, live: live)?.titleID ?? (live == nil ? presence?.titleID : nil)
        guard PlayLogic.canAsk(ps5: console.ps5, platform: game.platform, signedIn: psnApp.isConnected,
                               open: open.map { PlayLogic.same($0, game.titleID) } ?? false) else {
            cancelConnect()
            status = nil
            connectWhenReady(console, store: store)
            return
        }
        if opening?.console == console.id, opening?.titleID == game.titleID { return } // already on its way
        cancelConnect()
        let request = Opening(console: console.id, titleID: game.titleID)
        opening = request
        status = "Abrindo \(game.name) no \(console.nickname)…"
        let psnApp = self.psnApp
        openTask = Task { [weak self] in
            // Connects once, and only while this request is still the one wanted.
            @MainActor func connect(opened: Bool) {
                guard let self, self.opening?.serial == request.serial else { return }
                self.opening = nil
                self.status = nil
                guard self.session == nil, self.waking == nil else { return }
                self.connectWhenReady(store.consoles.first { $0.id == console.id } ?? console, store: store,
                                      asked: opened ? game.name : nil)
            }
            var failure: String?
            do {
                let token = try await psnApp.validToken()
                try Task.checkCancellation()
                try await PSNLibrary.launch(titleID: game.titleID, console: console.nickname, token: token) { connect(opened: true) }
            } catch {
                if Task.isCancelled { return }
                failure = error.localizedDescription
                SessionLog.shared.write("Abrir jogo: \(error.localizedDescription)")
            }
            if Task.isCancelled { return }
            connect(opened: failure == nil) // even when PSN refused: the console may still be reached
            if let failure {
                self?.status = failure
                self?.session?.show(notice: failure)
            }
        }
    }

    /// Gives up a game being opened or a console being woken.
    func cancelConnect() {
        let asked = opening != nil
        openTask?.cancel()
        dropPending()
        restOnConnect = false
        status = nil
        if asked { status = "Cancelado. Se a PSN já recebeu o pedido, o jogo ainda pode abrir no console." }
    }

    /// Stops whatever was on its way to a connection: a new request, a connection or "Cancelar"
    /// replaces it. A task clears its own mark before connecting, so it does not cancel itself.
    private func dropPending() {
        if opening != nil || reaching != nil || waking != nil { status = nil } // it told about that one
        if opening != nil { openTask?.cancel() }
        opening = nil
        if reaching != nil { reachTask?.cancel() }
        reaching = nil
        wakeTask?.cancel()
        waking = nil
        cancelAutoConnect()
    }

    /// The favourite console is not connected to after all.
    func cancelAutoConnect() {
        guard let task = autoTask else { return }
        task.cancel()
        autoTask = nil
        status = nil // it said the console was being opened
    }

    // MARK: PSN presence

    /// What the logged-in PSN account plays (the PS5's LAN answer no longer says).
    @Published private(set) var presence: PSNPresence.Game?
    private var presenceTask: Task<Void, Never>?
    private var lastPresenceLog = ""

    /// The game open on a console: what the LAN search says, else the PSN account's presence when
    /// the console is on and of the same kind.
    func runningGame(for console: Console, live: FoundConsole?) -> (titleID: String, name: String)? {
        guard let live, live.state == .on else { return nil }
        if !live.runningTitleID.isEmpty { return (live.runningTitleID, live.runningApp.isEmpty ? live.runningTitleID : live.runningApp) }
        guard let p = presence, p.platform.isEmpty || p.platform.uppercased() == (console.ps5 ? "PS5" : "PS4") else { return nil }
        return (p.titleID, p.name)
    }

    /// Every 30 s while logged in and not streaming. Logs the token's scopes once per launch and
    /// each change of the presence answer (never the token).
    func startPresence() {
        guard presenceTask == nil else { return }
        presenceTask = Task { [weak self] in
            var loggedScopes = false
            while !Task.isCancelled {
                guard let self else { return }
                let b64 = self.psn.tokens?.accountIDBase64 ?? self.store?.accountIDBase64 ?? ""
                if self.session == nil, self.psnApp.isConnected,
                   let account = PSNPresence.accountNumber(fromBase64: b64),
                   let token = try? await self.psnApp.validToken() {
                    if !loggedScopes, self.psn.isLoggedIn, let rp = try? await self.psn.validAccessToken() {
                        loggedScopes = true
                        SessionLog.shared.write("Token PSN (Remote Play): \(await PSNPresence.tokenScopes(token: rp))")
                    }
                    let (game, status) = await PSNPresence.fetch(token: token, account: account)
                    let line = "Presença PSN: HTTP \(status)" + (game.map { " · \($0.name) (\($0.titleID), \($0.platform))" } ?? " · sem jogo")
                    if line != self.lastPresenceLog { SessionLog.shared.write(line); self.lastPresenceLog = line }
                    if status == 200 || status == 404 { self.presence = game; self.refreshIntegrations() }
                    if let game, let icon = game.iconURL { GameArt.shared.hint(icon, for: game.titleID) }
                    self.recordGames(self.discovery.consoles)
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    // MARK: Widget, notifications and the menu bar

    private var watch = ConsoleWatch()

    /// The console the widget and menu bar show: the favourite, else the first.
    var primaryConsole: Console? {
        guard let store else { return nil }
        return store.consoles.first { $0.id == store.autoConnectID } ?? store.consoles.first
    }

    /// What a console is doing now, for the widget and the menu bar.
    func glance(_ console: Console) -> (state: String, game: (titleID: String, name: String)?, since: Date?) {
        if let session, session.console.id == console.id {
            let titleID = presence?.name == session.game ? presence?.titleID : console.lastGame?.titleID
            return ("on", session.game.map { (titleID ?? "", $0) }, console.lastGame?.firstSeen)
        }
        let live = discovery.match(console)
        let game = runningGame(for: console, live: live)
        let state = switch live?.state { case .on?: "on"; case .standby?: "standby"; default: "away" }
        let since = game.flatMap { g in console.lastGame?.titleID == g.titleID ? console.lastGame?.firstSeen : nil }
        return (state, game, since)
    }

    /// Updates the widget and posts notifications for what changed on the consoles.
    func refreshIntegrations() {
        guard let store else { return }
        for console in store.consoles where session?.console.id != console.id {
            let live = discovery.match(console)
            let on: Bool? = switch live?.state { case .on?: true; case .standby?: false; default: nil }
            let events = watch.update(id: console.id, name: console.nickname, on: on, game: runningGame(for: console, live: live))
            guard store.notifyConsole, session == nil, waking != console.id else { continue }
            for event in events {
                var cover: Data?
                if case .startedGame(_, _, let titleID) = event { cover = GameArt.shared.cachedData(for: titleID) }
                ConsoleNotifier.shared.post(event, cover: cover)
            }
        }
        guard let console = primaryConsole else { return }
        let g = glance(console)
        let cover = g.game.flatMap { game -> Data? in
            _ = GameArt.shared.cover(for: game.titleID) // starts the download when not cached
            return GameArt.shared.cachedData(for: game.titleID)
        }
        WidgetPublisher.shared.publish(console: console.nickname, state: g.state, game: g.game?.name,
                                       titleID: g.game?.titleID, since: g.since, cover: cover)
    }

    /// Saves what the session uses now as the running game's profile.
    func saveGameProfile() {
        guard let session, let game = session.game, let store else { return }
        var s = session.currentSettings
        // Interpolation only works on 8-bit SDR, so a profile that wants it asks for SDR.
        if s.interpolation { s.hdr = false }
        store.gameProfiles[game] = s
        session.show(notice: "Configurações salvas para \(game)\(s.interpolation ? " (com HDR desligado, para a interpolação)" : "")."
                     + " Valem a partir da próxima conexão.")
    }

    // MARK: lanplay:// links

    /// Runs a `lanplay://` link (Shortcuts, Siri, Terminal).
    func open(_ url: URL, store: Store) {
        autoConnectDone = true // a link decides what to do, not the favourite
        guard let link = AppLink(url) else { return status = "Link não reconhecido: \(url.absoluteString)" }
        func pick(_ name: String?) -> Console? {
            let c = AppLink.console(named: name, in: store.consoles, favourite: store.autoConnectID)
            if c == nil { status = name.map { "Nenhum console chamado \($0)." } ?? "Nenhum console pareado." }
            return c
        }
        switch link {
        case .connect(let name): if let c = pick(name) { connectWhenReady(c, store: store) }
        case .controller(let name): if let c = pick(name) { connectWhenReady(c, store: store, kind: .controllerOnly) }
        case .voice(let name): if let c = pick(name) { connectWhenReady(c, store: store, kind: .voiceOnly) }
        case .wake(let name):
            if let c = pick(name) { status = c.sendWakeup() ? "Sinal enviado para \(c.nickname)." : "Não foi possível enviar o sinal." }
        case .rest(let name):
            guard let c = pick(name) else { return }
            if let session, session.console.id == c.id, session.phase == .streaming {
                leave(rest: true)
            } else {
                // A short session without video, only to deliver the request.
                connectWhenReady(c, store: store, kind: .controllerOnly, rest: true)
            }
        case .leave:
            cancelConnect() // what is on its way too
            endSession()
        case .clip: session?.saveClip()
        case .screenshot: session?.captureScreenshot()
        case .open: NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Set by lanplay://repouso: as soon as the session is up, ask for rest mode and leave.
    /// Belongs to that request: any other one clears it.
    private var restOnConnect = false

    // MARK: Discord

    private var discord: DiscordPresence?

    private func updateDiscord(_ session: StreamSession?) {
        let id = store?.discordAppID ?? ""
        if discord == nil || id.isEmpty { discord = id.isEmpty ? nil : DiscordPresence(appID: id) }
        guard let discord else { return }
        guard let session, session.kind == .full else { return discord.clear() }
        discord.update(details: session.game ?? "Jogando no \(session.console.ps5 ? "PS5" : "PS4")",
                       state: session.viaInternet ? "Remote Play pela internet" : "Remote Play no Mac",
                       since: Date())
    }

    private var autoConnectDone = false
    /// Waiting for the network search before connecting to the favourite.
    private var autoTask: Task<Void, Never>?

    /// Connects to the favourite console once, right after launch. Holding ⌥ while the app
    /// opens skips it. Waits a few seconds for the network search, so a console in rest mode
    /// is woken up and a console away from home goes over PSN.
    func autoConnectOnLaunch(store: Store) {
        guard !autoConnectDone else { return }
        autoConnectDone = true
        guard let id = store.autoConnectID, let console = store.consoles.first(where: { $0.id == id }),
              session == nil, !NSEvent.modifierFlags.contains(.option) else { return }
        status = "Abrindo \(console.nickname)… (segure ⌥ ao abrir o app para ficar no menu)"
        autoTask = Task {
            for _ in 0..<10 where discovery.match(console) == nil {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled, session == nil, waking == nil, opening == nil, reaching == nil else { return }
            autoTask = nil
            status = nil
            connectWhenReady(store.consoles.first(where: { $0.id == id }) ?? console, store: store)
        }
    }

    /// Connects, waking the console first when the network search sees it in rest mode.
    /// Also follows the console to a new IP if DHCP moved it. `asked` is the game PSN was just told to
    /// open: its profile is the one to use, whatever the console still says is open.
    func connectWhenReady(_ console: Console, store: Store, kind: StreamSession.Kind = .full, asked: String? = nil,
                          rest: Bool = false) {
        dropPending()
        restOnConnect = rest
        var console = console
        if let found = discovery.match(console), found.address != console.host,
           let i = store.consoles.firstIndex(where: { $0.id == console.id }) {
            store.consoles[i].host = found.address
            console.host = found.address
        }
        // Not on this network: the home's own address first (ports forwarded), then PSN.
        if discovery.match(console) == nil, let external = console.externalHost?.trimmingCharacters(in: .whitespaces),
           !external.isEmpty {
            var away = console
            away.host = external
            let chosen = store.settings(for: console, game: asked)
            connect(away, settings: chosen.settings, game: asked, profile: chosen.profile, kind: kind)
            return
        }
        if discovery.match(console) == nil, psn.isLoggedIn {
            connectOverInternet(console, store: store, kind: kind, asked: asked, rest: rest)
            return
        }
        guard discovery.match(console)?.state == .standby else {
            // The game open: the LAN answer when it says, else PSN presence (the PS5 no longer says).
            let game = asked ?? runningGame(for: console, live: discovery.match(console))?.name
            let chosen = store.settings(for: console, game: game)
            connect(console, settings: chosen.settings, game: game, profile: chosen.profile, kind: kind)
            return
        }
        guard console.sendWakeup() else {
            status = "Não foi possível enviar o sinal para \(console.host)."
            return
        }
        waking = console.id
        status = "Acordando \(console.nickname)…"
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            // The PS5 usually answers as "on" 15 to 25 s after the wake-up packet.
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.discovery.match(console)?.state == .on {
                    // Remote Play needs a few more seconds after the console reports itself on.
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self.waking = nil
                    self.status = nil
                    let game = asked ?? self.runningGame(for: console, live: self.discovery.match(console))?.name
                    let chosen = store.settings(for: console, game: game)
                    self.connect(console, settings: chosen.settings, game: game, profile: chosen.profile, kind: kind)
                    return
                }
            }
            self?.waking = nil
            self?.status = "\(console.nickname) não ligou em 60 segundos."
        }
    }

    /// Pushes the light bar preference to the controller.
    func applyControllerSettings(_ s: StreamSettings) {
        gamepad.lightMode = s.lightMode
        gamepad.mapping = s.mapping
        if s.lightColor.count == 3 { gamepad.lightColor = SIMD3(s.lightColor[0], s.lightColor[1], s.lightColor[2]) }
    }

    /// Reaches the console through PSN (away from home, or when the LAN search cannot see it).
    /// The console must be on or in rest mode with "stay connected to the internet" enabled.
    func connectOverInternet(_ console: Console, store: Store, kind: StreamSession.Kind = .full, asked: String? = nil,
                             rest: Bool = false) {
        dropPending()
        restOnConnect = rest
        reaching = console.id
        status = "Procurando \(console.nickname) na sua conta PSN…"
        reachTask = Task {
            do {
                let duid = try await psn.deviceID(for: console)
                if Task.isCancelled { return }
                reaching = nil
                if console.duid != duid, let i = store.consoles.firstIndex(where: { $0.id == console.id }) {
                    store.consoles[i].duid = duid // remembered: next time skips the lookup
                }
                status = nil
                let psn = self.psn
                let chosen = store.settings(for: console, game: asked)
                connect(console, settings: chosen.settings,
                        internet: StreamSession.Internet(token: { try await psn.validAccessToken() }, duid: duid),
                        game: asked, profile: chosen.profile, kind: kind)
            } catch {
                if Task.isCancelled { return }
                reaching = nil
                status = error.localizedDescription
            }
        }
    }

    func connect(_ console: Console, settings: StreamSettings, internet: StreamSession.Internet? = nil,
                 game: String? = nil, profile: String? = nil, kind: StreamSession.Kind = .full) {
        // Whatever else was on its way stops here, and the controller is the game's.
        dropPending()
        endSession()
        askingToLeave = false
        gamepad.dialogHandler = nil
        var settings = settings
        let screen = ScreenChoice.screen(named: settings.playScreen)
        // On a screen without HDR, the PS5's own tone mapping looks better than showing HDR there.
        if settings.hdr, settings.sdrOnNonHDRScreens, !ScreenChoice.supportsHDR(screen ?? NSApp.keyWindow?.screen ?? NSScreen.main) {
            settings.hdr = false
        }
        if let screen, kind == .full { ScreenChoice.goFullScreen(on: screen) }
        applyControllerSettings(settings) // this console's mapping and light, if it has its own
        discovery.stop()
        // Ask macOS not to throttle us (App Nap, timer coalescing) while streaming.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled],
            reason: "Streaming do console")
        let session = StreamSession(console: console, settings: settings, gamepad: gamepad, internet: internet,
                                    game: game.flatMap { $0.isEmpty ? nil : $0 }, gameProfileApplied: profile != nil,
                                    kind: kind)
        self.session = session
        if let profile { session.show(notice: "Configurações de \(profile) aplicadas") }
        session.onPhaseChange = { [weak self, weak session] phase in
            guard let self, let session, self.session === session else { return }
            if phase == .streaming, self.restOnConnect {
                self.restOnConnect = false
                self.leave(rest: true)
                return
            }
            self.updateDiscord(phase == .streaming ? session : nil)
            if phase == .streaming, session.kind == .full {
                self.companion.onState = { [weak session] state in session?.desktop.companionChanged(state) }
                self.companion.onNotice = { [weak session] text in session?.show(notice: text) }
                self.companion.start()
            }
        }
        if settings.disableAWDL {
            AWDLGuard.shared.engage { [weak session] error in session?.show(notice: error.localizedDescription) }
        }
    }

    /// Shown while the "leave the game?" question is open.
    @Published var askingToLeave = false

    /// Every way out of a running game asks first: just leave, or leave and put the console to rest.
    /// Before the game is up (connecting, dropped) it leaves straight away.
    func requestLeave() {
        if quickMenuSelection != nil { closeQuickMenu() }
        guard let session, session.phase == .streaming else {
            endSession()
            return
        }
        askingToLeave = true
        gamepad.dialogHandler = { [weak self] button in
            switch button {
            case .cross: self?.leave(rest: false)
            case .triangle: self?.leave(rest: true)
            case .circle: self?.cancelLeave()
            default: break
            }
        }
    }

    func cancelLeave() {
        askingToLeave = false
        gamepad.dialogHandler = nil
    }

    func leave(rest: Bool) {
        askingToLeave = false
        gamepad.dialogHandler = nil
        guard rest, let session else {
            endSession()
            return
        }
        session.sendConsoleToRest()
        // Give the request a moment to reach the console before the connection is closed.
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            endSession()
        }
    }

    /// The iPhone as touchpad and gyroscope while a game streams (see CompanionPad).
    let companion = CompanionServer()

    func endSession() {
        if quickMenuSelection != nil { closeQuickMenu() }
        companion.stop(reset: true)
        if let session, let record = SessionRecord.summarize(console: session.console.nickname, game: session.game,
                                                             titleID: SessionRecord.titleID(game: session.game, console: session.console, presence: presence),
                                                             history: session.history) {
            SessionHistory.shared.add(record)
        }
        session?.stop()
        session = nil
        discord?.clear()
        AWDLGuard.shared.release()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        discovery.start()
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel

    var body: some View {
        content
            .onChange(of: model.overlayToggles) { _, _ in store.settings.showOverlay.toggle() }
            .onChange(of: model.session == nil) { _, ended in if ended { model.applyControllerSettings(store.settings) } }
            .onAppear {
                model.store = store
                IntentRouter.handler = { [weak model, weak store] url in
                    guard let model, let store else { return }
                    model.open(url, store: store)
                }
                model.startPresence()
                model.refreshIntegrations()
                model.applyControllerSettings(store.settings)
                model.autoConnectOnLaunch(store: store)
            }
            .onChange(of: store.settings) { _, new in model.applyControllerSettings(new) }
    }

    @ViewBuilder private var content: some View {
        Group {
            if let session = model.session {
                StreamView(session: session, showOverlay: $store.settings.showOverlay,
                           overlayFields: store.settings.overlayFields.map(Set.init) ?? OverlayField.defaults,
                           overlayAtBottom: store.settings.overlayAtBottom,
                           askingToLeave: model.askingToLeave,
                           quickMenu: model.quickMenuSelection.map { ($0, model.quickMenuItems()) },
                           onQuickMenu: { model.runQuickMenuItem($0) },
                           onCloseQuickMenu: { model.closeQuickMenu() },
                           onLeave: { model.requestLeave() },
                           onAnswer: { rest in if let rest { model.leave(rest: rest) } else { model.cancelLeave() } }) {
                    model.endSession()
                }
                .frame(minWidth: 960, minHeight: 540)
            } else {
                HomeScreen(gamepad: model.gamepad) { console in
                    model.connectWhenReady(console, store: store)
                }
                .environmentObject(model.discovery)
                .environmentObject(model.psn)
            }
        }
    }
}

/// Observes the gamepad so the connected controller name stays current.
struct HomeScreen: View {
    @ObservedObject var gamepad: Gamepad
    var onConnect: (Console) -> Void
    var body: some View {
        HomeView(gamepadName: gamepad.name, battery: gamepad.battery, onTestTriggers: gamepad.testTriggers, onConnect: onConnect)
    }
}

/// Menu bar: every paired console with its live status, one click to (wake and) connect.
/// The menu bar panel: the favourite console with the game open and its cover, a button to play,
/// the other consoles, and the session's controls while playing.
struct MenuBarContent: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var discovery: ConsoleDiscovery
    @ObservedObject private var art = GameArt.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let console = model.primaryConsole {
                glanceCard(console)
            } else {
                Text("Nenhum console pareado").foregroundStyle(.secondary)
            }
            if let session = model.session {
                HStack(spacing: 8) {
                    Button { session.saveClip() } label: { Label("Clipe", systemImage: "film") }
                    Button { session.captureScreenshot() } label: { Label("Captura", systemImage: "camera") }
                    Spacer()
                    Button("Sair da sessão…") { showMain(); model.requestLeave() }
                }
                .controlSize(.small)
                Label("Controle no iPhone: código \(model.companion.code)", systemImage: "iphone")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let others = store.consoles.filter { $0.id != model.primaryConsole?.id }
            if !others.isEmpty {
                Divider()
                ForEach(others) { console in
                    HStack {
                        Circle().fill(color(model.glance(console).state)).frame(width: 7, height: 7)
                        Text(console.nickname)
                        Text(stateText(model.glance(console))).foregroundStyle(.secondary).font(.caption)
                        Spacer()
                        Button("Jogar") { play(console) }.controlSize(.small)
                            .disabled(model.session != nil || model.waking != nil)
                    }
                }
            }
            if let status = model.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            Divider()
            HStack {
                Button("Abrir LANPlay") { showMain() }
                Spacer()
                Button("Sair do LANPlay") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 330)
    }

    private func glanceCard(_ console: Console) -> some View {
        let g = model.glance(console)
        let cover = g.game.flatMap { art.covers[GameArt.normalized($0.titleID)] }
        let playing = model.session?.console.id == console.id
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(red: 0, green: 0.44, blue: 0.82))
                if let cover {
                    Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: g.state == "standby" ? "moon.fill" : "gamecontroller.fill").font(.title2).foregroundStyle(.white)
                }
            }
            .frame(width: 72, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(color(g.state)).frame(width: 7, height: 7)
                    Text(playing ? "Jogando agora" : stateText(g)).font(.caption.weight(.semibold)).foregroundStyle(color(g.state))
                }
                Text(g.game?.name ?? console.nickname).font(.headline).lineLimit(2)
                if g.game != nil {
                    Text(console.nickname + (g.since.map { " · desde \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if !playing {
                    HStack(spacing: 6) {
                        Button(g.game != nil ? "Continuar jogando" : g.state == "standby" ? "Acordar e jogar" : "Jogar") { play(console) }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.session != nil || model.waking != nil)
                        if g.state == "standby" {
                            Button("Só acordar") { _ = console.sendWakeup() }
                        }
                    }
                    .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func stateText(_ g: (state: String, game: (titleID: String, name: String)?, since: Date?)) -> String {
        if g.game != nil { return "Jogo aberto" }
        return switch g.state { case "on": "Ligado"; case "standby": "Em repouso"; default: "Não encontrado" }
    }

    private func color(_ state: String) -> Color { state == "on" ? .green : state == "standby" ? .orange : .gray }

    private func showMain() {
        dismiss()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func play(_ console: Console) {
        showMain()
        model.connectWhenReady(console, store: store)
    }
}
