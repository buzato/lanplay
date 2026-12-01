import SwiftUI

private enum MobileStyle {
    static let blue = Color(red: 0, green: 0.44, blue: 0.82)
    static let navy = Color(red: 0.04, green: 0.12, blue: 0.27)
    static let card = Color(red: 0.082, green: 0.094, blue: 0.118)
    static let on = Color(red: 0.2, green: 0.8, blue: 0.45)
    static let rest = Color(red: 1, green: 0.62, blue: 0.2)
    #if os(tvOS)
    static let artSize = CGSize(width: 300, height: 376)
    static let padding: CGFloat = 48
    #else
    static let artSize = CGSize(width: 150, height: 188)
    static let padding: CGFloat = 20
    #endif
}

/// The home screen: each console as a card with the game open and its cover, the controller,
/// and the way to settings, history and pairing.
struct MobileHome: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: MobileModel
    @ObservedObject private var art = GameArt.shared
    @State private var pairing = false
    @State private var editing: Console?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if store.consoles.isEmpty {
                        welcome
                    } else {
                        ForEach(store.consoles) { console in hero(console) }
                    }
                    if let status = model.status {
                        Text(status).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    footer
                }
                .padding(MobileStyle.padding)
            }
            .background(Color.black.ignoresSafeArea())
            .sheet(isPresented: $pairing) { MobilePairSheet() }
            .sheet(item: $editing) { console in
                NavigationStack {
                    MobileSettings(settings: Binding(
                        get: { store.consoles.first { $0.id == console.id }?.settings ?? store.settings },
                        set: { new in
                            if let i = store.consoles.firstIndex(where: { $0.id == console.id }) { store.consoles[i].settings = new }
                        }))
                    .navigationTitle(console.nickname)
                    .toolbar { Button("OK") { editing = nil } }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.fill").foregroundStyle(.white)
                .frame(width: 30, height: 30).background(MobileStyle.blue, in: RoundedRectangle(cornerRadius: 8))
            Text("LANPlay").font(.title2.weight(.bold))
            Spacer()
            Label(model.gamepad.name ?? "Sem controle", systemImage: "gamecontroller")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.white.opacity(0.08), in: Capsule())
            if let b = model.gamepad.battery {
                Label(b.label, systemImage: "battery.75percent").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "playstation.logo").font(.system(size: 54, weight: .light)).foregroundStyle(.secondary)
            Text("Nenhum console pareado").font(.title2.weight(.semibold))
            Text("Pareie o PS5 uma vez (no console: Configurações → Sistema → Uso remoto → Vincular dispositivo) e depois é só jogar.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Parear PS5") { pairing = true }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(36)
        .background(MobileStyle.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func hero(_ console: Console) -> some View {
        let state = model.states[console.id]
        let game = model.runningGame(for: console)
        let cover = game.flatMap { art.cover(for: $0.titleID) }
        let since = game.flatMap { g in console.lastGame?.titleID == g.titleID ? console.lastGame?.firstSeen : nil }
        let waking = model.waking == console.id
        return HStack(alignment: .center, spacing: 20) {
            artwork(state: state, cover: cover, gameName: game?.name)
            VStack(alignment: .leading, spacing: 8) {
                statePill(state, game: game != nil, waking: waking)
                Text(game?.name ?? console.nickname)
                    .font(.title.weight(.bold)).lineLimit(3).minimumScaleFactor(0.6)
                Text(subtitle(console, state: state, game: game != nil, since: since))
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if waking {
                    HStack { ProgressView(); Button("Cancelar") { model.cancelWake() } }
                } else {
                    Button {
                        model.connectWhenReady(console, store: store)
                    } label: {
                        Label(game != nil ? "Continuar jogando" : state == .standby ? "Acordar e jogar" : "Jogar",
                              systemImage: state == .standby ? "power" : "play.fill")
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MobileStyle.blue)
                    Menu {
                        Button("Configurações deste console") { editing = console }
                        if console.settings != nil {
                            Button("Voltar às configurações gerais") {
                                if let i = store.consoles.firstIndex(where: { $0.id == console.id }) { store.consoles[i].settings = nil }
                            }
                        }
                        Button("Conectar só como controle") { model.connectWhenReady(console, store: store, kind: .controllerOnly) }
                        #if os(iOS)
                        Button("Conectar só a voz (chat)") { model.connectWhenReady(console, store: store, kind: .voiceOnly) }
                        #endif
                        Button("Só acordar") { _ = console.sendWakeup() }
                        if model.psn.isLoggedIn {
                            Button("Jogar pela internet (PSN)") { model.connectOverInternet(console, store: store) }
                        }
                        Button("Esquecer este console", role: .destructive) { store.consoles.removeAll { $0.id == console.id } }
                    } label: {
                        Label("Mais", systemImage: "ellipsis.circle")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(MobileStyle.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { background(cover: cover, playing: game != nil) }
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private func artwork(state: FoundConsole.State?, cover: CGImage?, gameName: String?) -> some View {
        Group {
            if let cover {
                Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else if let gameName {
                Text(gameName).font(.title3.weight(.heavy)).foregroundStyle(.white).padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .background(MobileStyle.blue)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: state == .standby ? "moon" : state == .on ? "playstation.logo" : "wifi.slash")
                        .font(.system(size: 40, weight: .light))
                    Text(state == .standby ? "Em repouso" : state == .on ? "Tela inicial" : "Fora desta rede").font(.caption)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.11, green: 0.125, blue: 0.16))
            }
        }
        .frame(width: MobileStyle.artSize.width, height: MobileStyle.artSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
    }

    @ViewBuilder private func background(cover: CGImage?, playing: Bool) -> some View {
        if let cover {
            ZStack {
                Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .blur(radius: 40).scaleEffect(1.3).opacity(0.9).clipped()
                LinearGradient(colors: [.black.opacity(0.9), .black.opacity(0.7), .black.opacity(0.4)],
                               startPoint: .leading, endPoint: .trailing)
            }
        } else {
            playing ? MobileStyle.navy : MobileStyle.card
        }
    }

    private func statePill(_ state: FoundConsole.State?, game: Bool, waking: Bool) -> some View {
        let (text, color): (String, Color)
        if waking { (text, color) = ("Acordando…", MobileStyle.rest) }
        else if game { (text, color) = ("Jogo aberto", MobileStyle.on) }
        else {
            (text, color) = switch state {
            case .on?: ("Ligado", MobileStyle.on)
            case .standby?: ("Em repouso", MobileStyle.rest)
            case .unknown?: ("Respondendo", .gray)
            case nil: ("Não encontrado", .gray)
            }
        }
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.14), in: Capsule())
    }

    private func subtitle(_ console: Console, state: FoundConsole.State?, game: Bool, since: Date?) -> String {
        var parts = [console.nickname, console.host]
        if game, let since { parts.append("aberto desde \(since.formatted(date: .omitted, time: .shortened))") }
        if !game, state != .on, let last = console.lastGame { parts.append("último jogo: \(last.name)") }
        return parts.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 12) {
            NavigationLink { MobileSettings(settings: $store.settings) } label: { tile("Configurações", "gearshape") }
            NavigationLink { MobilePSNSettings() } label: { tile("Conta PSN", "person.crop.circle") }
            NavigationLink { MobileHistory() } label: { tile("Histórico", "clock.arrow.circlepath") }
            #if os(iOS)
            NavigationLink { MobilePadView() } label: { tile("Controle do Mac", "hand.point.up.left") }
            #endif
            Button { pairing = true } label: { tile("Parear", "plus.circle") }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title2)
            Text(title).font(.caption)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(MobileStyle.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// The PSN logins: Remote Play's (play away from home) and the PlayStation app's (the game open).
struct MobilePSNSettings: View {
    @EnvironmentObject var model: MobileModel
    @EnvironmentObject var store: Store
    @State private var redirect = ""
    @State private var npsso = ""
    @State private var presenceNpsso = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if let t = model.psn.tokens {
                    LabeledContent("Conta", value: PSNSession.label(t, index: model.psn.activeIndex))
                    Button("Sair desta conta", role: .destructive) { model.psn.logout(); model.objectWillChange.send() }
                } else {
                    #if os(iOS)
                    Link("1. Abrir o login da PSN", destination: PSNAccount.loginURL)
                    TextField("2. Cole o endereço da página em branco do fim", text: $redirect)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    #endif
                    SecureField("ou cole um npsso", text: $npsso)
                    Button(busy ? "Entrando…" : "Entrar") { login() }.disabled((redirect.isEmpty && npsso.isEmpty) || busy)
                }
            } header: {
                Text("Jogar fora de casa")
            } footer: {
                Text("Com a conta conectada, Jogar usa a internet quando o console não está nesta rede. No PS5: Configurações → Sistema → Economia de energia → Recursos no modo de repouso → Manter conectado à internet.")
            }
            Section {
                if model.psnApp.isConnected {
                    LabeledContent("Jogo aberto", value: model.presence?.name ?? "nenhum agora")
                    Button("Desligar", role: .destructive) { model.psnApp.disconnect(); model.objectWillChange.send() }
                } else {
                    #if os(iOS)
                    Link("Abrir página do npsso", destination: URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!)
                    #endif
                    SecureField("npsso", text: $presenceNpsso)
                    Button(busy ? "Conectando…" : "Conectar") { connectPresence() }.disabled(presenceNpsso.isEmpty || busy)
                }
            } header: {
                Text("Mostrar o jogo aberto")
            } footer: {
                Text("O PS5 não diz mais pela rede qual jogo está aberto: com esta conexão o LANPlay pergunta à PSN. Entre em playstation.com no navegador antes de abrir a página do npsso.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Conta PSN")
    }

    private func login() {
        busy = true
        error = nil
        Task {
            do {
                let tokens = npsso.isEmpty ? try await PSNAccount.login(fromRedirect: redirect)
                                           : try await PSNAccount.login(npsso: npsso)
                model.psn.store(tokens)
                if store.accountIDBase64.isEmpty { store.accountIDBase64 = tokens.accountIDBase64 }
                redirect = ""
                npsso = ""
                model.objectWillChange.send()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func connectPresence() {
        busy = true
        error = nil
        Task {
            do { try await model.psnApp.connect(npsso: presenceNpsso); presenceNpsso = ""; model.objectWillChange.send() } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// Pairing: the console's address, the PSN account ID and the 8-digit code from the PS5
/// (Settings → System → Remote Play → Pair Device).
struct MobilePairSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pairing = Pairing()
    @State private var host = ""
    @State private var ps5 = true
    @State private var pin = ""
    @State private var redirect = ""
    @State private var fetching = false
    @State private var accountError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ID da conta (base64, 12 caracteres)", text: $store.accountIDBase64)
                        .autocorrectionDisabled()
                    #if os(iOS)
                    Link("Entrar na PSN para obter o ID", destination: PSNAccount.loginURL)
                    TextField("Cole aqui o endereço da página em branco do fim do login", text: $redirect)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button(fetching ? "Obtendo…" : "Obter ID") { fetchAccountID() }.disabled(redirect.isEmpty || fetching)
                    #endif
                    if let accountError { Text(accountError).foregroundStyle(.red) }
                } header: {
                    Text("1. Conta PSN")
                } footer: {
                    Text("Se já pareou no Mac, o ID está nas configurações do LANPlay do Mac.")
                }
                Section("2. Console") {
                    Picker("Console", selection: $ps5) {
                        Text("PS5").tag(true)
                        Text("PS4").tag(false)
                    }
                    TextField("IP do console (ex.: 192.168.1.200)", text: $host)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                    TextField("Código de 8 dígitos da tela do console", text: $pin)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
                if let error = pairing.error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Parear console")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(pairing.busy ? "Pareando…" : "Parear") { pair() }
                        .disabled(pairing.busy || host.isEmpty || pin.count != 8 || store.accountIDBase64.isEmpty)
                }
            }
        }
    }

    private func fetchAccountID() {
        fetching = true
        accountError = nil
        Task {
            do { store.accountIDBase64 = try await PSNAccount.accountID(fromRedirect: redirect) } catch {
                accountError = error.localizedDescription
            }
            fetching = false
        }
    }

    private func pair() {
        guard let account = Data(base64Encoded: store.accountIDBase64.trimmingCharacters(in: .whitespaces)),
              let code = UInt32(pin) else { return pairing.error = "ID da conta ou código inválido." }
        pairing.start(host: host.trimmingCharacters(in: .whitespaces), ps5: ps5, accountID: account, pin: code) { console in
            store.consoles.append(console)
            dismiss()
        }
    }
}

/// The stream settings that make sense on iPhone, iPad and Apple TV.
struct MobileSettings: View {
    @Binding var settings: StreamSettings

    var body: some View {
        Form {
            Section("Imagem") {
                Picker("Resolução", selection: $settings.resolution) {
                    ForEach(StreamSettings.Resolution.allCases) { Text($0.label).tag($0) }
                }
                Picker("Quadros por segundo", selection: $settings.fps) {
                    Text("60").tag(60)
                    Text("30").tag(30)
                }
                Picker("Bitrate", selection: $settings.bitrateKbps) {
                    ForEach([10_000, 15_000, 20_000, 30_000, 40_000, 50_000], id: \.self) { Text("\($0 / 1000) Mbps").tag($0) }
                }
                Toggle("HEVC (H.265)", isOn: $settings.hevc)
                Toggle("HDR", isOn: $settings.hdr).disabled(!settings.hevc)
                Picker("Ajuste da imagem", selection: $settings.scaling) {
                    ForEach(VideoScaling.allCases) { Text($0.label).tag($0) }
                }
                Picker("Nitidez", selection: $settings.sharpness) {
                    ForEach([Float(0), 0.25, 0.5, 0.75, 1], id: \.self) { Text($0 == 0 ? "desligada" : "\(Int($0 * 100)) %").tag($0) }
                }
            }
            Section("Fluidez") {
                Picker("Renderizador", selection: $settings.renderer) {
                    ForEach(VideoRendererMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Ritmo de quadros", selection: $settings.pacing) {
                    ForEach(FramePacing.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Interpolação de quadros (experimental, só SDR)", isOn: $settings.interpolation)
                Picker("Buffer de áudio", selection: $settings.audioBufferMs) {
                    Text("20 ms").tag(20)
                    Text("30 ms").tag(30)
                    Text("60 ms").tag(60)
                    Text("100 ms").tag(100)
                }
            }
            Section("Jogo") {
                Toggle("Guardar os últimos segundos para clipes", isOn: $settings.clipBuffer)
                if settings.clipBuffer {
                    Picker("Duração do clipe", selection: $settings.clipSeconds) {
                        Text("30 s").tag(30)
                        Text("1 min").tag(60)
                        Text("2 min").tag(120)
                    }
                    Toggle("Pôr os clipes nas Fotos", isOn: $settings.clipsToPhotos)
                }
                Toggle("Mostrar painel de diagnóstico", isOn: $settings.showOverlay)
                Picker("Luz do controle", selection: $settings.lightMode) {
                    ForEach(LightMode.allCases) { Text($0.label).tag($0) }
                }
            }
        }
        .navigationTitle("Configurações")
    }
}

struct MobileHistory: View {
    @ObservedObject var history = SessionHistory.shared
    @ObservedObject private var art = GameArt.shared

    var body: some View {
        List {
            let totals = SessionRecord.totals(history.records)
            if !totals.isEmpty {
                Section("Por jogo") {
                    ForEach(totals) { t in
                        HStack(spacing: 12) {
                            Group {
                                if let id = t.titleID, let cover = art.cover(for: id) {
                                    Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    ZStack {
                                        Color(red: 0, green: 0.44, blue: 0.82)
                                        Image(systemName: "gamecontroller.fill").foregroundStyle(.white)
                                    }
                                }
                            }
                            .frame(width: 44, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t.name).font(.headline)
                                Text("\(Self.duration(t.seconds)) · \(t.sessions) \(t.sessions == 1 ? "sessão" : "sessões")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section("Sessões") {
                ForEach(history.records) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.game ?? r.console).font(.headline)
                        Text("\(r.start.formatted(date: .abbreviated, time: .shortened)) · \(r.seconds / 60) min")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(String(format: "Latência %.1f ms · perda %.2f %% · %.0f Mbps", r.avgRttMs, r.avgLossPct, r.avgBitrateMbps))
                            .font(.caption)
                    }
                }
            }
        }
        .overlay { if history.records.isEmpty { Text("Nenhuma sessão ainda.").foregroundStyle(.secondary) } }
        .navigationTitle("Histórico")
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(max(1, m)) min"
    }
}
