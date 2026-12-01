import AppKit
import CoreWLAN
import SwiftUI

/// Colours of the home screen (dark, with PlayStation blue).
enum HomeStyle {
    static let background = Color(red: 0.059, green: 0.067, blue: 0.082)   // #0f1115
    static let card = Color(red: 0.090, green: 0.102, blue: 0.125)         // #171a20
    static let chip = Color(red: 0.106, green: 0.118, blue: 0.145)         // #1b1e25
    static let border = Color(red: 0.149, green: 0.165, blue: 0.200)       // #262a33
    static let blue = Color(red: 0, green: 0.439, blue: 0.820)             // #0070d1
    static let navy = Color(red: 0.043, green: 0.165, blue: 0.310)         // #0b2a4f
    static let secondaryText = Color(red: 0.765, green: 0.784, blue: 0.820)
    static let label = Color(red: 0.604, green: 0.639, blue: 0.710)
    static let on = Color(red: 0.239, green: 0.863, blue: 0.518)
    static let rest = Color(red: 1, green: 0.710, blue: 0.278)
}

/// The home screen: one big card per paired console showing what it is doing (the game open,
/// with its cover; resting; not on this network), then the last session, the network and the
/// controller. With nothing paired, a welcome with the pairing steps and the consoles found.
struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var discovery: ConsoleDiscovery
    @EnvironmentObject var psn: PSNSession
    @ObservedObject var art = GameArt.shared
    @ObservedObject var history = SessionHistory.shared
    @ObservedObject var updater = AppUpdater.shared
    var gamepadName: String?
    var battery: Gamepad.Battery?
    var onTestTriggers: () -> Void = {}
    var onConnect: (Console) -> Void

    @State private var adding = false
    @State private var pairHost = ""
    @State private var pairPS5 = true
    @State private var editing: Console?
    @State private var testing: Console?
    @State private var awayAccess: Console?
    @State private var showingHistory = false
    @State private var showingLibrary = false
    @State private var showingSettings = false
    @State private var message: String?
    @StateObject private var glance = NetworkGlance()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if case let .ready(version, notes) = updater.state {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LANPlay \(version) está pronto para instalar").font(.callout.weight(.semibold))
                            if !notes.isEmpty { Text(notes).font(.caption).foregroundStyle(HomeStyle.secondaryText) }
                        }
                        Spacer()
                        Button("Atualizar agora") { updater.installNow() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.green.opacity(0.12)))
                }
                if store.consoles.isEmpty {
                    WelcomeCard(onPair: { pair(host: "", ps5: true) }, onPS4: { pair(host: "", ps5: false) })
                    foundOnNetwork(always: true)
                } else {
                    ForEach(store.consoles) { console in hero(console) }
                    if let first = store.consoles.first { tiles(first) }
                    foundOnNetwork(always: false)
                    if let status = model.status ?? message {
                        Text(status).font(.callout).foregroundStyle(HomeStyle.secondaryText)
                    }
                    footer
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 12)
            .padding(.bottom, 40)
            .frame(maxWidth: 1400)
            .frame(maxWidth: .infinity)
        }
        .background(HomeStyle.background)
        .foregroundStyle(Color(white: 0.95))
        .preferredColorScheme(.dark)
        .frame(minWidth: 1000, minHeight: 720)
        .onAppear { glance.watch(store.consoles.first) }
        .onChange(of: store.consoles.first?.host) { _, _ in glance.watch(store.consoles.first) }
        .onDisappear { glance.watch(nil) }
        .sheet(item: $testing) { NetworkTestSheet(console: $0) }
        .sheet(item: $awayAccess) { AwayAccessSheet(console: $0) }
        .sheet(item: $editing) { console in
            ConsoleSettingsSheet(console: console, initial: console.settings ?? store.settings) { new in
                update(console) { $0.settings = new }
            }
        }
        .sheet(isPresented: $adding) {
            PairSheet(initialHost: pairHost, initialPS5: pairPS5) { console in
                store.consoles.append(console)
                adding = false
            }
            .environmentObject(store)
            .environmentObject(psn)
            .environmentObject(model)
        }
        .sheet(isPresented: $showingHistory) { HistorySheet() }
        .sheet(isPresented: $showingLibrary) {
            LibrarySheet { console, game in
                guard console.ps5, model.psnApp.isConnected,
                      model.presence.map({ $0.titleID.hasPrefix(game.titleID.prefix(9)) }) != true else {
                    onConnect(console) // a PS4, or the game is already open
                    return
                }
                message = "Abrindo \(game.name) no \(console.nickname)…"
                Task {
                    var connected = false
                    do {
                        try await PSNLibrary.launch(titleID: game.titleID, console: console.nickname,
                                                    token: try await model.psnApp.validToken()) {
                            connected = true
                            onConnect(console)
                        }
                    } catch {
                        message = error.localizedDescription
                        SessionLog.shared.write("Abrir jogo: \(error.localizedDescription)")
                    }
                    if !connected { onConnect(console) }
                }
            }
            .environmentObject(store).environmentObject(model).environmentObject(psn)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsWindow().environmentObject(store).environmentObject(psn).environmentObject(model)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("LANPlay").font(.system(size: 30, weight: .bold)).kerning(-0.5)
            Spacer()
            if let gamepadName {
                chip {
                    Image(systemName: "gamecontroller")
                    Text(battery.map { "\(Self.shortName(gamepadName)) · \($0.label)" } ?? Self.shortName(gamepadName))
                }
                .foregroundStyle(battery?.low == true ? Color.red : HomeStyle.secondaryText)
            } else {
                chip { Image(systemName: "gamecontroller"); Text("Nenhum controle") }.foregroundStyle(HomeStyle.label)
            }
            if psn.isLoggedIn {
                chip { Circle().fill(HomeStyle.on).frame(width: 8, height: 8); Text("PSN conectada") }
                    .foregroundStyle(HomeStyle.secondaryText)
            }
        }
    }

    private func chip<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8, content: content)
            .font(.system(size: 13))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(HomeStyle.chip, in: Capsule())
    }

    static func shortName(_ vendor: String) -> String {
        vendor.contains("DualSense") ? "DualSense" : vendor.contains("DUALSHOCK") ? "DualShock 4" : vendor
    }

    // MARK: Console card

    @ViewBuilder private func hero(_ console: Console) -> some View {
        let live = discovery.match(console)
        let running = model.runningGame(for: console, live: live)
        let titleID = running?.titleID ?? ""
        let playing = running != nil
        let cover = playing ? art.cover(for: titleID) : nil
        let gameName = running?.name

        // The content sets the card's size; the (square, blurred) cover only paints behind it.
        // As a ZStack sibling the cover took over the height and pushed the rest off screen.
        HStack(alignment: .center, spacing: 40) {
                heroArt(console: console, state: live?.state, playing: playing, cover: cover, gameName: gameName)
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        statePill(live?.state, playing: playing, waking: model.waking == console.id)
                        Text(consoleLine(console, live)).font(.system(size: 13)).foregroundStyle(HomeStyle.secondaryText)
                    }
                    Text(gameName ?? console.nickname)
                        .font(.system(size: 46, weight: .heavy)).kerning(-1).lineLimit(2).minimumScaleFactor(0.6)
                    subtitle(console, live: live, playing: playing)
                    profileChips(console, game: gameName)
                    actions(console, live: live)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(44)
        .frame(maxWidth: .infinity, minHeight: 400, alignment: .leading)
        .background { heroBackground(state: live?.state, playing: playing, cover: cover) }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(playing && cover == nil ? .clear : HomeStyle.border.opacity(0.6)))
    }

    @ViewBuilder private func heroBackground(state: FoundConsole.State?, playing: Bool, cover: CGImage?) -> some View {
        if let cover {
            ZStack {
                Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .blur(radius: 50).scaleEffect(1.3).opacity(0.9)
                    .clipped()
                LinearGradient(colors: [Color.black.opacity(0.92), Color.black.opacity(0.78), Color.black.opacity(0.4)],
                               startPoint: .leading, endPoint: .trailing)
            }
        } else if playing {
            ZStack(alignment: .topTrailing) {
                HomeStyle.navy
                Circle().stroke(.white.opacity(0.07), lineWidth: 2).frame(width: 420).offset(x: 60, y: -80)
            }
        } else {
            Color(red: 0.082, green: 0.094, blue: 0.118)
        }
    }

    @ViewBuilder private func heroArt(console: Console, state: FoundConsole.State?, playing: Bool,
                                      cover: CGImage?, gameName: String?) -> some View {
        Group {
            if let cover {
                Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else if playing, let gameName {
                // No cover anywhere: a card with the game's name.
                VStack(alignment: .leading) {
                    Text(console.ps5 ? "PS5" : "PS4").font(.system(size: 12, weight: .bold)).kerning(1.2).opacity(0.85)
                    Spacer()
                    Text(gameName).font(.system(size: 28, weight: .heavy)).lineLimit(5).minimumScaleFactor(0.6)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(HomeStyle.blue)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: state == .standby ? "moon" : state == .on ? "playstation.logo" : "wifi.slash")
                        .font(.system(size: 54, weight: .light))
                    Text(state == .standby ? "Em repouso" : state == .on ? "Tela inicial" : "Fora desta rede")
                        .font(.system(size: 14))
                }
                .foregroundStyle(HomeStyle.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.11, green: 0.125, blue: 0.16))
            }
        }
        .frame(width: 252, height: 316)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 20)
    }

    private func statePill(_ state: FoundConsole.State?, playing: Bool, waking: Bool) -> some View {
        let (text, color): (String, Color)
        if waking {
            (text, color) = ("Acordando…", HomeStyle.rest)
        } else if playing {
            (text, color) = ("Jogando agora", HomeStyle.on)
        } else {
            (text, color) = switch state {
            case .on?: ("Ligado", HomeStyle.on)
            case .standby?: ("Em repouso", HomeStyle.rest)
            case .unknown?: ("Respondendo", HomeStyle.rest)
            case nil: ("Não encontrado nesta rede", HomeStyle.label)
            }
        }
        return HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(color.opacity(0.16), in: Capsule())
    }

    private func consoleLine(_ console: Console, _ live: FoundConsole?) -> String {
        var parts = [console.nickname]
        if let v = live?.systemVersion, !v.isEmpty { parts.append("sistema \(FoundConsole.readableVersion(v))") }
        parts.append(live?.address ?? console.host)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func subtitle(_ console: Console, live: FoundConsole?, playing: Bool) -> some View {
        let seen = console.lastGame
        if playing, let seen, let running = model.runningGame(for: console, live: live),
           GameArt.normalized(seen.titleID) == GameArt.normalized(running.titleID) {
            Text("Aberto desde as \(seen.firstSeen.formatted(date: .omitted, time: .shortened)) · \(running.titleID)")
                .font(.system(size: 15)).foregroundStyle(HomeStyle.secondaryText)
        } else if !playing, let seen {
            HStack(spacing: 12) {
                Group {
                    if let cover = art.cover(for: seen.titleID) {
                        Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        HomeStyle.blue
                    }
                }
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Último jogo").font(.system(size: 13)).foregroundStyle(HomeStyle.label)
                    Text("\(seen.name) · \(Self.relative(seen.lastSeen))").font(.system(size: 16, weight: .semibold))
                }
            }
        } else if live?.state == .on {
            Text("Na tela inicial do \(console.ps5 ? "PS5" : "PS4")").font(.system(size: 15)).foregroundStyle(HomeStyle.secondaryText)
        } else if live == nil {
            Text(psn.isLoggedIn || console.externalHost != nil
                 ? "Fora de casa? Conectar vai pela internet."
                 : "Ligue o console ou entre na PSN para jogar de fora de casa.")
                .font(.system(size: 15)).foregroundStyle(HomeStyle.secondaryText)
        }
    }

    @ViewBuilder private func profileChips(_ console: Console, game: String?) -> some View {
        let profile = game.flatMap { store.gameProfiles[$0] }
        let s = profile ?? console.settings
        if let s {
            HStack(spacing: 10) {
                tag(profile != nil ? "Perfil do jogo" : "Configurações deste console")
                if s.interpolation { tag("Interpolação ligada") }
                tag(s.hevc && s.hdr ? "HDR" : "SDR")
                tag(s.pacing == .smooth ? "Ritmo suave" : "Ritmo imediato")
                tag("\(s.bitrateKbps / 1000) Mbps")
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(HomeStyle.secondaryText)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func actions(_ console: Console, live: FoundConsole?) -> some View {
        HStack(spacing: 12) {
            if model.waking == console.id {
                ProgressView().controlSize(.small)
                secondaryButton("Cancelar") { model.cancelWake() }
            } else {
                let title = live?.state == .standby ? "Acordar e jogar"
                    : model.runningGame(for: console, live: live) != nil ? "Continuar jogando"
                    : live == nil && (psn.isLoggedIn || console.externalHost != nil) ? "Conectar pela internet" : "Jogar"
                Button { onConnect(console) } label: {
                    Label(title, systemImage: live?.state == .standby ? "power" : "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .padding(.horizontal, 26).frame(height: 52)
                        .background(HomeStyle.blue, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(console.id == store.consoles.first?.id ? .defaultAction : nil)
                if live?.state == .standby {
                    secondaryButton("Só acordar") { wake(console) }
                } else {
                    secondaryButton("Só controle") { model.connectWhenReady(console, store: store, kind: .controllerOnly) }
                    secondaryButton("Só voz") { model.connectWhenReady(console, store: store, kind: .voiceOnly) }
                }
                consoleMenu(console)
            }
        }
        .padding(.top, 6)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 20).frame(height: 52)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.22)))
        }
        .buttonStyle(.plain)
    }

    private func consoleMenu(_ console: Console) -> some View {
        Menu {
            Button(console.settings == nil ? "Configurações só deste console…" : "Configurações deste console…") { editing = console }
            if console.settings != nil {
                Button("Voltar às configurações gerais") { update(console) { $0.settings = nil } }
            }
            Button("Conectar pela internet") { model.connectOverInternet(console, store: store) }.disabled(!psn.isLoggedIn)
            Button("Acordar") { wake(console) }
            Divider()
            Button("Testar a rede…") { testing = console }
            Button("Acesso fora de casa…") { awayAccess = console }
            Toggle("Conectar ao abrir o LANPlay", isOn: Binding(
                get: { store.autoConnectID == console.id },
                set: { store.autoConnectID = $0 ? console.id : nil }))
            Divider()
            Button("Remover", role: .destructive) { store.consoles.removeAll { $0.id == console.id } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold))
                .frame(width: 52, height: 52)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.22)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Mais opções")
    }

    // MARK: Tiles

    private func tiles(_ console: Console) -> some View {
        let last = history.records.first { $0.console == console.nickname }
        return HStack(alignment: .top, spacing: 18) {
            tile("Última sessão",
                 last.map { "\(Self.relative($0.start)) · \(HistorySheet.duration($0.seconds))" } ?? "Nenhuma ainda",
                 last.map { String(format: "Latência %.1f ms · perda %.2g %% · %.0f Mbps", $0.avgRttMs, $0.avgLossPct, $0.avgBitrateMbps) }
                    ?? "Aparece aqui depois do primeiro jogo")
            tile("Rede agora", glance.headline, glance.detail)
            VStack(alignment: .leading, spacing: 8) {
                tileLabel("Controle")
                Text(gamepadName.map { "\(Self.shortName($0))\(battery.map { " · \($0.label)" } ?? "")" } ?? "Nenhum controle")
                    .font(.system(size: 20, weight: .bold))
                HStack {
                    Text(gamepadName == nil ? "Ligue o controle pelo Bluetooth ou cabo" : "Vibração fina: ligue o cabo USB")
                        .font(.system(size: 14)).foregroundStyle(HomeStyle.secondaryText)
                    Spacer()
                    if gamepadName?.contains("DualSense") == true {
                        Button("Testar gatilhos", action: onTestTriggers).controlSize(.small)
                            .help("Por 5 segundos: R2 fica duro como um gatilho de arma e L2 vibra")
                    }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func tile(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            tileLabel(label)
            Text(value).font(.system(size: 20, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.system(size: 14)).foregroundStyle(HomeStyle.secondaryText).lineLimit(2)
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func tileLabel(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .semibold)).kerning(0.6).foregroundStyle(HomeStyle.label)
    }

    // MARK: Found on the network

    @ViewBuilder private func foundOnNetwork(always: Bool) -> some View {
        let unpaired = discovery.unpaired(store.consoles)
        if always || !unpaired.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    tileLabel("Encontrados na sua rede")
                    ProgressView().controlSize(.mini)
                    Text("procurando…").font(.system(size: 12)).foregroundStyle(HomeStyle.label)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
                    ForEach(unpaired) { found in
                        HStack(spacing: 16) {
                            Image(systemName: "playstation.logo").font(.system(size: 22)).foregroundStyle(Color(red: 0.44, green: 0.70, blue: 1))
                                .frame(width: 48, height: 48).background(HomeStyle.blue.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(found.name).font(.system(size: 17, weight: .bold))
                                HStack(spacing: 6) {
                                    Circle().fill(found.state == .on ? HomeStyle.on : HomeStyle.rest).frame(width: 7, height: 7)
                                    Text("\(found.state == .on ? "Ligado" : "Em repouso") · \(found.address)")
                                }
                                .font(.system(size: 13)).foregroundStyle(HomeStyle.secondaryText)
                            }
                            Spacer()
                            Button("Parear") { pair(host: found.address, ps5: found.ps5) }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 16)
                        .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(HomeStyle.border))
                    }
                    HStack(spacing: 16) {
                        Image(systemName: "plus.circle").font(.system(size: 22)).foregroundStyle(HomeStyle.label)
                            .frame(width: 48, height: 48).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Não aparece?").font(.system(size: 16, weight: .semibold))
                            Text("Ligue o console ou digite o IP dele").font(.system(size: 13)).foregroundStyle(HomeStyle.label)
                        }
                        Spacer()
                        Button("Digitar IP") { pair(host: "", ps5: true) }.controlSize(.large)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(Color(white: 0.22)))
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            footerButton("Parear outro console", icon: "plus.rectangle.on.rectangle", tint: Color(red: 0.44, green: 0.70, blue: 1),
                         fill: HomeStyle.blue.opacity(0.18)) { pair(host: "", ps5: true) }
            footerButton("Biblioteca", icon: "square.grid.2x2", tint: Color(red: 0.55, green: 0.85, blue: 0.6),
                         fill: Color.green.opacity(0.15)) { showingLibrary = true }
            footerButton("Histórico de sessões", icon: "clock.arrow.circlepath", tint: Color(red: 1, green: 0.78, blue: 0.44),
                         fill: HomeStyle.rest.opacity(0.15)) { showingHistory = true }
            footerButton("Configurações", icon: "gearshape", tint: HomeStyle.secondaryText,
                         fill: Color(red: 0.63, green: 0.67, blue: 0.75).opacity(0.16)) { showingSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
    }

    private func footerButton(_ title: String, icon: String, tint: Color, fill: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(tint)
                    .frame(width: 36, height: 36).background(fill, in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            .padding(.leading, 6).padding(.trailing, 18).frame(height: 48)
            .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(HomeStyle.border))
        }
        .buttonStyle(.plain)
    }

    // MARK: Helpers

    private func pair(host: String, ps5: Bool) {
        pairHost = host
        pairPS5 = ps5
        adding = true
    }

    private func update(_ console: Console, _ change: (inout Console) -> Void) {
        guard let i = store.consoles.firstIndex(where: { $0.id == console.id }) else { return }
        change(&store.consoles[i])
    }

    private func wake(_ c: Console) {
        message = c.sendWakeup() ? "Sinal enviado. O PS5 leva uns 20 segundos para ligar." : "Não foi possível enviar o sinal para \(c.host)."
    }

    /// "agora", "há 5 min", "hoje, 20:41", "ontem, 22:10", "12 de nov., 22:10".
    nonisolated static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 90 { return "agora" }
        if s < 3600 { return "há \(Int(s / 60)) min" }
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDate(date, inSameDayAs: now) { return "hoje, \(time)" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "ontem, \(time)" }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))), \(time)"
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

/// First run: what LANPlay does and the three pairing steps.
struct WelcomeCard: View {
    var onPair: () -> Void
    var onPS4: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 48) {
            VStack(alignment: .leading, spacing: 18) {
                Text("BOAS-VINDAS").font(.system(size: 13, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(Color(red: 0.61, green: 0.78, blue: 1))
                Text("Jogue o seu PS5 no Mac").font(.system(size: 44, weight: .heavy)).kerning(-1)
                Text("Pareie o console uma vez. Depois, é só abrir o LANPlay e continuar o jogo de onde parou, em casa ou fora.")
                    .font(.system(size: 16)).foregroundStyle(Color(red: 0.82, green: 0.86, blue: 0.91)).lineSpacing(3)
                HStack(spacing: 12) {
                    Button(action: onPair) {
                        Label("Parear PS5", systemImage: "link").font(.system(size: 17, weight: .bold))
                            .padding(.horizontal, 26).frame(height: 52)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(HomeStyle.navy)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                    Button(action: onPS4) {
                        Text("Tenho um PS4").font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 20).frame(height: 52)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.3)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 8)
            }
            .frame(width: 520, alignment: .leading)
            VStack(spacing: 12) {
                step(1, "Entre na sua conta PSN", "Só para obter o ID da conta; a senha fica com a Sony.")
                step(2, "No PS5, abra Vincular dispositivo", "Configurações › Sistema › Reprodução Remota")
                step(3, "Digite o código de 8 dígitos", "O que aparece na tela da TV. Leva menos de um minuto.")
            }
        }
        .padding(44)
        .frame(maxWidth: .infinity, minHeight: 400, alignment: .leading)
        .background {
            ZStack(alignment: .topTrailing) {
                HomeStyle.navy
                Circle().stroke(.white.opacity(0.07), lineWidth: 2).frame(width: 420).offset(x: 60, y: -80)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.system(size: 15, weight: .heavy)).frame(width: 32, height: 32)
                .background(HomeStyle.blue, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .bold))
                Text(detail).font(.system(size: 14)).foregroundStyle(Color(red: 0.78, green: 0.83, blue: 0.90))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// "Rede agora": a few pings to the console every 30 s plus the Mac's Wi-Fi link.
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
        let medium = link == nil ? "Cabo" : "Wi-Fi \(band ?? "")"
        guard let r = NetworkTest.analyse(rtts: rtts, linkMbps: link, band: band) else {
            headline = medium
            detail = "O console não respondeu ao ping"
            return
        }
        headline = String(format: "%@ · %.1f ms", medium, r.rttMs)
        let rec = r.recommendation
        detail = "Recomendado: \(rec.bitrateKbps / 1000) Mbps, ritmo \(rec.pacing == .smooth ? "suave" : "imediato")"
    }
}
