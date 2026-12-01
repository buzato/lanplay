import AVFoundation
import CChiaki
import GameController
import SwiftUI

@main
struct LANPlayMobileApp: App {
    @StateObject private var store = Store()
    @StateObject private var model = MobileModel()

    init() {
        lp_init()
        // PSN play: curl here runs over Mbed TLS, which needs the root certificates as a file.
        if let ca = Bundle.main.path(forResource: "cacert", ofType: "pem") { lp_set_ca_bundle(ca) }
    }

    var body: some Scene {
        WindowGroup {
            MobileRoot()
                .environmentObject(store)
                .environmentObject(model)
                .onOpenURL { model.open($0, store: store) }
                .preferredColorScheme(.dark)
        }
    }
}

/// The iPhone, iPad and Apple TV app's state: consoles, the controller, the running session.
@MainActor
final class MobileModel: ObservableObject {
    @Published var session: StreamSession?
    @Published var status: String?
    @Published var waking: UUID?
    /// Live state per paired console (asked directly by address, see ConsoleProbe).
    @Published var states: [UUID: FoundConsole.State] = [:]
    /// The first round of asking the consoles finished (before it, "not found" means "not asked yet").
    private var probed = false
    @Published var askingToLeave = false
    @Published var quickMenuSelection: Int?
    let gamepad = Gamepad()
    weak var store: Store?
    private var probeTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    /// Remote Play's PSN login: play away from home (the console is reached through PSN).
    let psn = PSNSession()
    /// Optional PlayStation-app login, for the game open and its cover (see PSNAppLogin).
    let psnApp = PSNAppSession()
    @Published private(set) var presence: PSNPresence.Game?
    private var presenceTask: Task<Void, Never>?
    #if os(iOS)
    private let liveActivity = SessionActivity()
    #endif

    init() {
        gamepad.onHotkey = { [weak self] action in self?.hotkey(action) }
        let psnApp = self.psnApp
        GameArt.shared.psnToken = { try await psnApp.validToken() }
    }

    // MARK: The game open (PSN presence; the console's LAN answer no longer says)

    /// The game open on a console that is on, when the account's presence is on that kind of console.
    func runningGame(for console: Console) -> (titleID: String, name: String)? {
        guard states[console.id] == .on, let p = presence,
              p.platform.isEmpty || p.platform.uppercased() == (console.ps5 ? "PS5" : "PS4") else { return nil }
        return (p.titleID, p.name)
    }

    /// Every 30 s while connected to the PlayStation app login and not streaming.
    func startPresence() {
        guard presenceTask == nil else { return }
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.session == nil, self.psnApp.isConnected,
                   let account = PSNPresence.accountNumber(fromBase64: self.store?.accountIDBase64 ?? ""),
                   let token = try? await self.psnApp.validToken() {
                    let (game, status) = await PSNPresence.fetch(token: token, account: account)
                    if status == 200 || status == 404 { self.presence = game }
                    if let game, let icon = game.iconURL { GameArt.shared.hint(icon, for: game.titleID) }
                    self.recordGames()
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// The Home Screen widget: the favourite (else first) console, its game and cover.
    func publishWidget() {
        guard let store, let console = store.consoles.first(where: { $0.id == store.autoConnectID }) ?? store.consoles.first else { return }
        let game = runningGame(for: console)
        let state = switch states[console.id] { case .on?: "on"; case .standby?: "standby"; default: "away" }
        let since = game.flatMap { g in console.lastGame?.titleID == g.titleID ? console.lastGame?.firstSeen : nil }
        let cover = game.flatMap { g -> Data? in
            _ = GameArt.shared.cover(for: g.titleID)
            return GameArt.shared.cachedData(for: g.titleID)
        }
        WidgetPublisher.shared.publish(console: console.nickname, state: state, game: game?.name, titleID: game?.titleID,
                                       since: since, cover: cover)
    }

    /// Remembers the game each console runs ("aberto desde", last game).
    private func recordGames() {
        guard let store else { return }
        for (i, console) in store.consoles.enumerated() {
            guard let game = runningGame(for: console),
                  let next = SeenGame.update(console.lastGame, titleID: game.titleID, name: game.name) else { continue }
            store.consoles[i].lastGame = next
        }
    }

    // MARK: Console states

    /// Asks every paired console for its state every 2 s while the home screen shows.
    func startProbing() {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let consoles = self.store?.consoles else { return }
                let found = await withTaskGroup(of: (UUID, FoundConsole.State?).self) { group in
                    for c in consoles {
                        group.addTask { (c.id, ConsoleProbe.state(host: c.host, ps5: c.ps5)) }
                    }
                    var out: [UUID: FoundConsole.State] = [:]
                    for await (id, state) in group { if let state { out[id] = state } }
                    return out
                }
                self.states = found
                self.probed = true
                self.recordGames()
                self.publishWidget()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stopProbing() { probeTask?.cancel() }

    // MARK: Connecting

    func connectWhenReady(_ console: Console, store: Store, kind: StreamSession.Kind = .full) {
        // Not on this network: through PSN when logged in (the console must stay connected in rest mode).
        if probed, states[console.id] == nil, psn.isLoggedIn {
            return connectOverInternet(console, store: store, kind: kind)
        }
        guard states[console.id] == .standby else {
            let game = runningGame(for: console)?.name
            let chosen = store.settings(for: console, game: game)
            return connect(console, settings: chosen.settings, kind: kind, game: game)
        }
        guard console.sendWakeup() else { return status = "Não foi possível enviar o sinal para \(console.host)." }
        waking = console.id
        status = "Acordando \(console.nickname)…"
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let state = await Task.detached { ConsoleProbe.state(host: console.host, ps5: console.ps5) }.value
                if state == .on {
                    try? await Task.sleep(for: .seconds(3)) // Remote Play starts a moment after "on"
                    self.waking = nil
                    self.status = nil
                    let game = self.runningGame(for: console)?.name
                    self.connect(console, settings: store.settings(for: console, game: game).settings, kind: kind, game: game)
                    return
                }
            }
            self?.waking = nil
            self?.status = "\(console.nickname) não ligou em 60 segundos."
        }
    }

    /// Reaches the console through PSN, away from home.
    func connectOverInternet(_ console: Console, store: Store, kind: StreamSession.Kind = .full) {
        status = "Procurando \(console.nickname) na sua conta PSN…"
        Task {
            do {
                let duid = try await psn.deviceID(for: console)
                if console.duid != duid, let i = store.consoles.firstIndex(where: { $0.id == console.id }) {
                    store.consoles[i].duid = duid
                }
                status = nil
                let psn = self.psn
                connect(console, settings: console.settings ?? store.settings, kind: kind,
                        internet: StreamSession.Internet(token: { try await psn.validAccessToken() }, duid: duid))
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func cancelWake() {
        wakeTask?.cancel()
        waking = nil
        status = nil
    }

    func connect(_ console: Console, settings: StreamSettings, kind: StreamSession.Kind = .full,
                 internet: StreamSession.Internet? = nil, game: String? = nil) {
        endSession()
        stopProbing()
        configureAudio(microphone: kind == .voiceOnly)
        gamepad.mapping = settings.mapping
        gamepad.lightMode = settings.lightMode
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        let session = StreamSession(console: console, settings: settings, gamepad: gamepad, internet: internet,
                                    game: game, kind: kind)
        self.session = session
        #if os(iOS)
        session.onPhaseChange = { [weak self, weak session] phase in
            guard let self, let session, self.session === session, phase == .streaming, session.kind == .full else { return }
            self.liveActivity.start(session)
        }
        #endif
    }

    /// Plays through the speaker or headphones; the microphone needs play-and-record.
    func configureAudio(microphone: Bool) {
        let audio = AVAudioSession.sharedInstance()
        #if os(iOS)
        try? audio.setCategory(.playAndRecord, mode: .default,
                               options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetoothHFP])
        #else
        try? audio.setCategory(.playback, mode: .default)
        #endif
        try? audio.setActive(true)
    }

    // MARK: Leaving

    func requestLeave() {
        if quickMenuSelection != nil { closeQuickMenu() }
        guard let session, session.phase == .streaming else { return endSession() }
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
        guard rest, let session else { return endSession() }
        session.sendConsoleToRest()
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            endSession()
        }
    }

    func endSession() {
        if quickMenuSelection != nil { closeQuickMenu() }
        if let session, let record = SessionRecord.summarize(console: session.console.nickname, game: session.game,
                                                             titleID: SessionRecord.titleID(game: session.game, console: session.console, presence: presence),
                                                             history: session.history) {
            SessionHistory.shared.add(record)
        }
        session?.stop()
        session = nil
        #if os(iOS)
        liveActivity.end()
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
        startProbing()
    }

    // MARK: Controller shortcuts and the quick menu

    private func hotkey(_ action: HotkeyAction) {
        switch action {
        case .endSession: requestLeave()
        case .quickMenu: toggleQuickMenu()
        case .screenshot: session?.captureScreenshot()
        case .toggleMicrophone: session?.toggleMicrophone()
        case .cycleInterpolation: session?.cycleInterpolation()
        case .saveClip: session?.saveClip()
        case .toggleOverlay: store?.settings.showOverlay.toggle()
        case .toggleFullScreen: break
        }
    }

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
        switch QuickMenuNavigation.handle(button, selection: selection, count: quickMenuItems().count) {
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
        if items[index].run() { closeQuickMenu() } else { objectWillChange.send() }
    }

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
                                   value: session.video.scaling.shortLabel) {
            session.setScaling(session.video.scaling.next); return false
        })
        items.append(QuickMenuItem(id: "psbutton", icon: "playstation.logo", title: "Botão PS (menu do PS5)") { [weak self] in
            self?.closeQuickMenu()
            self?.gamepad.sendPSTap()
            return false
        })
        let sharp = session.video.output.sharpness
        items.append(QuickMenuItem(id: "sharp", icon: "wand.and.stars", title: "Nitidez",
                                   value: sharp == 0 ? "desligada" : "\(Int(sharp * 100)) %") {
            session.cycleSharpness(); return false
        })
        #if os(iOS)
        items.append(QuickMenuItem(id: "mic", icon: session.microphoneOn ? "mic.fill" : "mic.slash", title: "Microfone",
                                   value: session.microphoneOn ? "ligado" : "desligado") {
            session.toggleMicrophone(); return false
        })
        #endif
        items.append(QuickMenuItem(id: "overlay", icon: "gauge.with.dots.needle.33percent", title: "Painel de diagnóstico",
                                   value: (store?.settings.showOverlay ?? false) ? "visível" : "oculto") { [weak self] in
            self?.store?.settings.showOverlay.toggle(); return false
        })
        items.append(QuickMenuItem(id: "clip", icon: "film", title: "Salvar clipe (últimos 30 s)",
                                   value: session.clips == nil ? "desligado" : nil) {
            session.saveClip(); return true
        })
        items.append(QuickMenuItem(id: "leave", icon: "rectangle.portrait.and.arrow.right", title: "Sair do jogo…") { [weak self] in
            self?.closeQuickMenu()
            self?.requestLeave()
            return false
        })
        return items
    }

    // MARK: lanplay:// links

    func open(_ url: URL, store: Store) {
        guard let link = AppLink(url) else { return }
        let pick = { (name: String?) in AppLink.console(named: name, in: store.consoles, favourite: store.autoConnectID) }
        switch link {
        case .connect(let n): if let c = pick(n) { connectWhenReady(c, store: store) }
        case .controller(let n): if let c = pick(n) { connectWhenReady(c, store: store, kind: .controllerOnly) }
        case .voice(let n): if let c = pick(n) { connectWhenReady(c, store: store, kind: .voiceOnly) }
        case .wake(let n): if let c = pick(n) { _ = c.sendWakeup() }
        case .rest: if session != nil { leave(rest: true) }
        case .leave: endSession()
        case .clip: session?.saveClip()
        case .screenshot: session?.captureScreenshot()
        case .open: break
        }
    }
}

struct MobileRoot: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: MobileModel

    var body: some View {
        Group {
            if let session = model.session {
                MobileStreamView(session: session)
            } else {
                MobileHome()
            }
        }
        .onAppear {
            model.store = store
            model.startProbing()
            model.startPresence()
        }
    }
}
