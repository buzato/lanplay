import SwiftUI

/// Ajustes: categories at the left, the options of one at the right. The shell draws the background.
struct SettingsPage: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look

    var body: some View { Text("Ajustes") }
}

/// What `HomeNav.openSettings` can ask for.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case picture = "Imagem", sound = "Som e vibração", controls = "Controles", screen = "Tela e rede"
    case panel = "Painel do jogo", profiles = "Perfis por jogo", clips = "Clipes", account = "Conta PSN"
    case integrations = "Atalhos e avisos", about = "Sobre"
    var id: String { rawValue }
}

/// "Configurações" from the home screen (⌘,): streaming settings, the PSN account, per-game
/// profiles, and Shortcuts / Discord, each in its own tab.
struct SettingsWindow: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var psn: PSNSession
    @Environment(\.dismiss) private var dismiss

    private enum Tab: String, CaseIterable, Identifiable {
        case streaming = "Streaming", panel = "Painel", account = "Conta PSN", profiles = "Perfis por jogo", integrations = "Atalhos e Discord"
        var id: Self { self }
    }
    @State private var tab = Tab.streaming

    // A segmented picker instead of a TabView: in a sheet, macOS squeezed the tab names to "St…".
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 16)
            .padding(.bottom, 8)
            Group {
                switch tab {
                case .streaming: ScrollView { SettingsForm(settings: $store.settings) }
                case .panel: OverlayPane(settings: $store.settings)
                case .account: PSNAccountPane()
                case .profiles: GameProfilesPane()
                case .integrations: IntegrationsPane()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 720, height: 820)
    }
}

/// What the status bar shows during a game (⌘D shows or hides it).
private struct OverlayPane: View {
    @Binding var settings: StreamSettings

    private var chosen: Set<String> { settings.overlayFields.map(Set.init) ?? OverlayField.defaults }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(key) }, set: { on in
            var set = chosen
            if on { set.insert(key) } else { set.remove(key) }
            // Keep the order of the list, so the bar reads the same way every time.
            settings.overlayFields = OverlayField.all.map(\.key).filter { set.contains($0) }
        })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Mostrar a barra durante o jogo (⌘D)", isOn: $settings.showOverlay)
                Picker("Posição", selection: $settings.overlayAtBottom) {
                    Text("No topo").tag(false)
                    Text("Embaixo").tag(true)
                }
            }
            ForEach(["Jogo", "Rede", "Controle", "Mac"], id: \.self) { group in
                Section(group) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                        ForEach(OverlayField.all.filter { $0.group == group }, id: \.key) { f in
                            Toggle(f.name, isOn: binding(f.key))
                        }
                    }
                }
            }
            Section {
                Button("Voltar ao padrão") { settings.overlayFields = nil }
            } footer: {
                Text("A temperatura do Mac não é liberada para apps: o \"Estado térmico\" é o resumo que o macOS dá (normal, morno, quente, crítico).")
            }
        }
        .formStyle(.grouped)
    }
}

private struct PSNAccountPane: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var model: AppModel
    @State private var login = false
    @State private var otherWay = false
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                if psn.isLoggedIn {
                    if psn.accounts.count > 1 {
                        Picker("Conta em uso", selection: $psn.activeIndex) {
                            ForEach(Array(psn.accounts.enumerated()), id: \.offset) { i, t in
                                Text(PSNSession.label(t, index: i)).tag(i)
                            }
                        }
                    }
                    LabeledContent("Conta", value: psn.tokens.map { PSNSession.label($0, index: psn.activeIndex) } ?? "")
                    HStack {
                        Button("Adicionar outra conta…") { login = true }
                        Button("Renomear…") { name = psn.tokens?.name ?? ""; renaming = true }
                        Spacer()
                        Button("Sair desta conta", role: .destructive) { psn.logout() }
                    }
                } else {
                    Text("Entre na PSN para jogar de qualquer lugar, ver o jogo aberto, a biblioteca e preencher o ID da conta.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Entrar na PSN…") { login = true }.keyboardShortcut(.defaultAction)
                        Button("Outras formas…") { otherWay = true }
                    }
                }
            } header: {
                Text("Jogar fora de casa")
            }
            PresenceSection()
            Section {
                LabeledContent("ID da conta (pareamento)") {
                    Text(store.accountIDBase64.isEmpty ? "—" : store.accountIDBase64).textSelection(.enabled).monospaced()
                }
            } footer: {
                Text("Use este ID para parear o console no iPhone, iPad ou Apple TV.")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $login) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
        .sheet(isPresented: $otherWay) { PSNLoginSheet().environmentObject(psn).environmentObject(store) }
        .alert("Nome da conta", isPresented: $renaming) {
            TextField("Ex.: Eu, Irmão", text: $name)
            Button("Salvar") { psn.rename(psn.activeIndex, to: name) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Optional second login so the home screen can show the game open (see PSNAppLogin).
private struct PresenceSection: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var store: Store
    @State private var signingIn = false
    @State private var npsso = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            if model.psnApp.isConnected {
                LabeledContent("Jogo aberto", value: model.presence.map { $0.name } ?? "nenhum agora")
                Button("Desligar", role: .destructive) { model.psnApp.disconnect(); model.objectWillChange.send() }
            } else {
                Text("O PS5 não informa mais pela rede qual jogo está aberto. Com esta conexão, o LANPlay pergunta à PSN o que a sua conta está jogando, para mostrar o jogo e a capa na tela inicial.")
                    .foregroundStyle(.secondary)
                Button("Entrar na PSN…") { signingIn = true }
                HStack {
                    Button("Abrir página do npsso") { NSWorkspace.shared.open(URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!) }
                    SecureField("npsso", text: $npsso)
                    Button(busy ? "Conectando…" : "Conectar") { connect() }.disabled(npsso.isEmpty || busy)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        } header: {
            Text("Mostrar o jogo aberto")
        } footer: {
            Text("Entrar na PSN abre a página da Sony aqui mesmo. Colar o npsso continua como alternativa. Fica guardado nas Chaves do Mac.")
        }
        .sheet(isPresented: $signingIn) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
    }

    private func connect() {
        busy = true
        error = nil
        Task {
            do { try await model.psnApp.connect(npsso: npsso); npsso = ""; model.objectWillChange.send() } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct GameProfilesPane: View {
    @EnvironmentObject var store: Store
    @State private var editing: String?

    var body: some View {
        Form {
            Section {
                if store.gameProfiles.isEmpty {
                    Text("Nenhum perfil ainda. Durante o jogo, abra o menu rápido (PS + L1) e escolha Salvar configurações para o jogo.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.gameProfiles.keys.sorted(), id: \.self) { game in
                    HStack {
                        Image(systemName: "gamecontroller")
                        Text(game)
                        Spacer()
                        Button("Editar…") { editing = game }
                        Button("Apagar", role: .destructive) { store.gameProfiles[game] = nil }
                    }
                }
            } footer: {
                Text("Aplicados ao conectar com o jogo aberto.")
            }
        }
        .formStyle(.grouped)
        .sheet(item: Binding(get: { editing.map(GameName.init) }, set: { editing = $0?.id })) { game in
            ConsoleSettingsSheet(title: "Configurações de \(game.id)",
                                 subtitle: "Valem quando você conecta com este jogo aberto.",
                                 initial: store.gameProfiles[game.id] ?? store.settings) { new in
                store.gameProfiles[game.id] = new
            }
        }
    }
}

private struct IntegrationsPane: View {
    @EnvironmentObject var store: Store

    var body: some View {
        Form {
            Section {
                Toggle("Avisar quando o console ligar ou abrir um jogo", isOn: $store.notifyConsole)
            } header: {
                Text("Notificações")
            } footer: {
                Text("Não avisa enquanto você joga nem quando foi o LANPlay que acordou o console.")
            }
            Section {
                LabeledContent("Código deste Mac") { Text(String(CompanionPad.storedCode())).monospaced().textSelection(.enabled) }
            } header: {
                Text("iPhone como controle")
            } footer: {
                Text("Com um jogo aberto no Mac, abra Controle do Mac no LANPlay do iPhone e digite este código (só na primeira vez).")
            }
            Section("Atalhos e Siri") {
                Text("O app Atalhos já mostra as ações do LANPlay (Jogar no PlayStation, Acordar, Pôr em repouso, Sair do jogo, Salvar clipe, Capturar a tela), e a Siri entende \"Jogar no LANPlay\". Os links abaixo também funcionam, na ação Abrir URLs ou no Terminal com open.")
                    .foregroundStyle(.secondary)
                Text("lanplay://conectar · lanplay://acordar · lanplay://repouso · lanplay://controle · lanplay://voz · lanplay://sair · lanplay://clipe · lanplay://captura")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Text("Para escolher o console: lanplay://conectar?console=\(store.consoles.first?.nickname ?? "PS5")")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            Section {
                TextField("Application ID do Discord (vazio desliga)", text: $store.discordAppID)
            } header: {
                Text("Discord")
            } footer: {
                Text("Mostra no Discord o jogo aberto. Crie um aplicativo em discord.com/developers/applications com o nome que deve aparecer (ex.: PlayStation 5) e cole o Application ID dele aqui.")
            }
            Section {
                LabeledContent("Versão") {
                    Text("\(AppUpdater.shared.currentVersion) (build \(AppUpdater.shared.currentBuild))")
                }
                HStack {
                    Link("Ver o código", destination: Project.source)
                    if let support = Project.support {
                        Spacer()
                        Link("Pagar um café", destination: support)
                    }
                }
            } header: {
                Text("Sobre")
            } footer: {
                Text("O LANPlay é gratuito e de código aberto (AGPL-3.0), feito sobre o chiaki-ng.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Where the project lives. `support` (a donation page) stays nil until there is one: then the
/// "Pagar um café" link is hidden.
enum Project {
    static let source = URL(string: "https://github.com/buzato/lanplay")!
    static let support: URL? = nil
}
