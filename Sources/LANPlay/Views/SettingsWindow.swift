import SwiftUI

/// Ajustes: categories at the left, the options of one at the right. The shell draws the background.
struct SettingsPage: View {
    @EnvironmentObject var store: Store
    // Only the Conta PSN category reads these two.
    @EnvironmentObject private var psn: PSNSession
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look

    @State private var category = SettingsCategory.picture
    @State private var pad = SettingsPad()
    @State private var fieldRequest: String?
    @State private var mapping = false
    @State private var editing: String?
    // Conta PSN
    @State private var signingIn = false
    @State private var otherWay = false
    @State private var renaming = false
    @State private var name = ""
    @State private var npsso = ""
    @State private var connecting = false
    @State private var connectError: String?

    private var covered: Bool { mapping || editing != nil || signingIn || otherWay || renaming }

    var body: some View {
        VStack(spacing: 0) {
            SettingsColumns(categories: SettingsCategory.allCases, category: category, groups: groups(category),
                            pad: nav.usingPad ? pad : nil, fieldRequest: $fieldRequest) {
                category = $0
                pad = SettingsPad()
                nav.usingPad = false
            }
            .padding(.horizontal, 42).padding(.top, 8)
            PadHints(hints: [("✕", "Mudar"), ("← →", "Ajustar"), ("○", "Voltar"), ("L1 R1", "Trocar de aba")])
        }
        .onAppear {
            openRequested()
            nav.onButton[.settings] = { press($0) }
        }
        .onDisappear { nav.onButton[.settings] = nil }
        .onChange(of: nav.settingsCategory) { _, _ in openRequested() }
        .onChange(of: covered) { _, new in nav.covered = new }
        .sheet(isPresented: $mapping) { MappingSheet(mapping: $store.settings.mapping) }
        .sheet(item: Binding(get: { editing.map(GameName.init) }, set: { editing = $0?.id })) { game in
            ConsoleSettingsSheet(title: "Configurações de \(game.id)",
                                 subtitle: "Valem quando você conecta com este jogo aberto.",
                                 initial: store.gameProfiles[game.id] ?? store.settings) { new in
                store.gameProfiles[game.id] = new
            }
        }
        .sheet(isPresented: $signingIn) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
        .sheet(isPresented: $otherWay) { PSNLoginSheet().environmentObject(psn).environmentObject(store) }
        .alert("Nome da conta", isPresented: $renaming) {
            TextField("Ex.: Eu, Irmão", text: $name)
            Button("Salvar") { psn.rename(psn.activeIndex, to: name) }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func openRequested() {
        guard let asked = nav.settingsCategory else { return }
        nav.settingsCategory = nil
        if let found = SettingsCategory(rawValue: asked) {
            category = found
            pad = SettingsPad()
        }
    }

    private func press(_ button: PSButton) {
        switch pad.press(button, rows: groups(category).flatMap(\.rows)) {
        case .none: break
        case .category(let by):
            let all = SettingsCategory.allCases
            let i = (all.firstIndex(of: category) ?? 0) + by
            if all.indices.contains(i) { category = all[i] }
        case .leave: nav.tab = .play
        case .field(let id): fieldRequest = id
        }
    }

    private func groups(_ category: SettingsCategory) -> [SettingGroup] {
        switch category {
        case .picture, .sound, .screen, .panel, .clips:
            return stream(category)
        case .controls:
            return stream(category) + [Self.phoneGroup(code: String(CompanionPad.storedCode()))]
        case .profiles:
            return Self.profileGroups(store.gameProfiles.keys.sorted(), edit: { editing = $0 },
                                      delete: { store.gameProfiles[$0] = nil })
        case .account:
            return Self.accountGroups(accountState, npsso: $npsso, actions: accountActions)
        case .integrations:
            return Self.integrationGroups(notify: $store.notifyConsole, discord: $store.discordAppID,
                                          console: store.consoles.first?.nickname ?? "PS5")
        case .about:
            return Self.aboutGroups(version: "\(AppUpdater.shared.currentVersion) (build \(AppUpdater.shared.currentBuild))",
                                    open: { NSWorkspace.shared.open($0) })
        }
    }

    private func stream(_ category: SettingsCategory) -> [SettingGroup] {
        SettingsForm.groups(category, $store.settings, perConsole: false,
                            screens: NSScreen.screens.map(\.localizedName)) { mapping = true }
    }

    // MARK: The other categories (plain data in, so they can be drawn without the app)

    static func phoneGroup(code: String) -> SettingGroup {
        SettingGroup(title: "iPhone como controle", rows: [
            SettingRow(id: "phoneCode", title: "Código deste Mac",
                       help: "Com um jogo aberto no Mac, abra Controle do Mac no LANPlay do iPhone e digite este código (só na primeira vez).",
                       control: .value(code)),
        ])
    }

    static func profileGroups(_ games: [String], edit: @escaping (String) -> Void,
                              delete: @escaping (String) -> Void) -> [SettingGroup] {
        var rows = games.map { game in
            SettingRow(id: "profile.\(game)", title: game,
                       control: .buttons(value: nil, [
                           .init(title: "Editar…") { edit(game) },
                           .init(title: "Apagar", destructive: true) { delete(game) },
                       ]))
        }
        if rows.isEmpty {
            rows = [SettingRow(id: "noProfiles", title: "Nenhum perfil ainda",
                               help: "Durante o jogo, abra o menu rápido (PS + L1) e escolha Salvar configurações para o jogo.")]
        }
        return [SettingGroup(rows: rows, footer: "Os perfis são aplicados ao conectar com o jogo aberto.")]
    }

    struct AccountState {
        /// One label per signed-in account; empty when signed out.
        var accounts: [String] = []
        var active = 0
        var gameConnected = false
        var game: String?
        var accountID = ""
        var connecting = false
        var error: String?
    }

    struct AccountActions {
        var use: (Int) -> Void = { _ in }
        var add: () -> Void = {}
        var rename: () -> Void = {}
        var signOut: () -> Void = {}
        var otherWays: () -> Void = {}
        var openNpsso: () -> Void = {}
        var connect: () -> Void = {}
        var disconnect: () -> Void = {}
    }

    static func accountGroups(_ state: AccountState, npsso: Binding<String>, actions: AccountActions) -> [SettingGroup] {
        var away: [SettingRow] = []
        if state.accounts.indices.contains(state.active) {
            if state.accounts.count > 1 {
                away.append(.choice("activeAccount", "Conta em uso",
                                    Binding(get: { state.active }, set: { actions.use($0) }),
                                    state.accounts.enumerated().map { ($0.offset, $0.element) }))
            } else {
                away.append(SettingRow(id: "account", title: "Conta", control: .value(state.accounts[state.active])))
            }
            away.append(SettingRow(id: "addAccount", title: "Adicionar outra conta",
                                   control: .buttons(value: nil, [.init(title: "Adicionar…", run: actions.add)])))
            away.append(SettingRow(id: "renameAccount", title: "Nome desta conta",
                                   control: .buttons(value: nil, [.init(title: "Renomear…", run: actions.rename)])))
            away.append(SettingRow(id: "signOut", title: "Sair desta conta",
                                   control: .buttons(value: nil, [.init(title: "Sair", destructive: true, run: actions.signOut)])))
        } else {
            away.append(SettingRow(id: "signIn", title: "Entrar na PSN",
                                   help: "Para jogar de qualquer lugar, ver o jogo aberto, a biblioteca e preencher o ID da conta.",
                                   control: .buttons(value: nil, [
                                       .init(title: "Entrar na PSN…", run: actions.add),
                                       .init(title: "Outras formas…", run: actions.otherWays),
                                   ])))
        }

        var presence: [SettingRow] = []
        if state.gameConnected {
            presence.append(SettingRow(id: "openGame", title: "Jogo aberto", control: .value(state.game ?? "nenhum agora")))
            presence.append(SettingRow(id: "disconnectGame", title: "Parar de mostrar o jogo aberto",
                                       control: .buttons(value: nil, [.init(title: "Desligar", destructive: true, run: actions.disconnect)])))
        } else {
            presence.append(SettingRow(id: "connectGame", title: "Conectar",
                                       help: "O PS5 não informa mais pela rede qual jogo está aberto. Com esta conexão, o LANPlay pergunta à PSN o que a sua conta está jogando, para mostrar o jogo e a capa na tela inicial.",
                                       control: .buttons(value: nil, [.init(title: "Entrar na PSN…", run: actions.add)])))
            presence.append(SettingRow(id: "openNpsso", title: "Ou copie o npsso",
                                       control: .buttons(value: nil, [.init(title: "Abrir página do npsso", run: actions.openNpsso)])))
            var field = SettingRow(id: "npsso", title: "npsso",
                                   control: .field(npsso, prompt: "Cole aqui", secure: true,
                                                   action: .init(title: state.connecting ? "Conectando…" : "Conectar",
                                                                 disabled: npsso.wrappedValue.isEmpty || state.connecting,
                                                                 run: actions.connect)))
            field.warning = state.error
            presence.append(field)
        }

        return [
            SettingGroup(title: "Jogar fora de casa", rows: away),
            SettingGroup(title: "Mostrar o jogo aberto", rows: presence,
                         footer: "Entrar na PSN abre a página da Sony aqui mesmo. Colar o npsso continua como alternativa. Fica guardado nas Chaves do Mac."),
            SettingGroup(title: "Pareamento", rows: [
                SettingRow(id: "accountID", title: "ID da conta",
                           help: "Use este ID para parear o console no iPhone, iPad ou Apple TV.",
                           control: .value(state.accountID.isEmpty ? "Ainda não há" : state.accountID)),
            ]),
        ]
    }

    private var accountState: AccountState {
        AccountState(accounts: psn.accounts.enumerated().map { PSNSession.label($0.element, index: $0.offset) },
                     active: psn.activeIndex, gameConnected: model.psnApp.isConnected, game: model.presence?.name,
                     accountID: store.accountIDBase64, connecting: connecting, error: connectError)
    }

    private var accountActions: AccountActions {
        AccountActions(
            use: { psn.activeIndex = $0 },
            add: { signingIn = true },
            rename: { name = psn.tokens?.name ?? ""; renaming = true },
            signOut: { psn.logout() },
            otherWays: { otherWay = true },
            openNpsso: { NSWorkspace.shared.open(URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!) },
            connect: { connect() },
            disconnect: { model.psnApp.disconnect(); model.objectWillChange.send() })
    }

    private func connect() {
        connecting = true
        connectError = nil
        Task {
            do { try await model.psnApp.connect(npsso: npsso); npsso = ""; model.objectWillChange.send() } catch {
                connectError = error.localizedDescription
            }
            connecting = false
        }
    }

    static func integrationGroups(notify: Binding<Bool>, discord: Binding<String>, console: String) -> [SettingGroup] {
        [
            SettingGroup(title: "Notificações", rows: [
                .toggle("notifyConsole", "Avisar quando o console ligar ou abrir um jogo",
                        help: "Não avisa enquanto você joga nem quando foi o LANPlay que acordou o console.", notify),
            ]),
            SettingGroup(title: "Atalhos e Siri", rows: [
                SettingRow(id: "shortcuts", title: "App Atalhos",
                           help: "Já mostra as ações do LANPlay (Jogar no PlayStation, Acordar, Pôr em repouso, Sair do jogo, Salvar clipe, Capturar a tela), e a Siri entende \"Jogar no LANPlay\"."),
                SettingRow(id: "links", title: "Links",
                           help: "Funcionam na ação Abrir URLs ou no Terminal com open.",
                           code: ["conectar", "acordar", "repouso", "controle", "voz", "sair", "clipe", "captura"]
                               .map { "lanplay://\($0)" }.joined(separator: "\n")),
                SettingRow(id: "consoleLink", title: "Escolher o console", code: "lanplay://conectar?console=\(console)"),
            ]),
            SettingGroup(title: "Discord", rows: [
                SettingRow(id: "discordAppID", title: "Application ID",
                           help: "Vazio desliga. Mostra no Discord o jogo aberto. Crie um aplicativo em discord.com/developers/applications com o nome que deve aparecer (por exemplo, PlayStation 5) e cole o Application ID dele aqui.",
                           control: .field(discord, prompt: "Vazio desliga", secure: false, action: nil)),
            ]),
        ]
    }

    static func aboutGroups(version: String, open: @escaping (URL) -> Void) -> [SettingGroup] {
        var rows = [
            SettingRow(id: "version", title: "Versão", control: .value(version)),
            SettingRow(id: "source", title: "Código do LANPlay",
                       control: .buttons(value: nil, [.init(title: "Ver o código") { open(Project.source) }])),
        ]
        if let support = Project.support {
            rows.append(SettingRow(id: "coffee", title: "Apoiar o projeto",
                                   control: .buttons(value: nil, [.init(title: "Pagar um café") { open(support) }])))
        }
        return [SettingGroup(rows: rows, footer: "O LANPlay é gratuito e de código aberto (AGPL-3.0), feito sobre o chiaki-ng.")]
    }
}

/// What `HomeNav.openSettings` can ask for.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case picture = "Imagem", sound = "Som e vibração", controls = "Controles", screen = "Tela e rede"
    case panel = "Painel do jogo", profiles = "Perfis por jogo", clips = "Clipes", account = "Conta PSN"
    case integrations = "Atalhos e avisos", about = "Sobre"
    var id: String { rawValue }
}

// MARK: - Rows

/// One option: its name, a short explanation and the control that changes it.
struct SettingRow: Identifiable {
    struct Action {
        var title: String
        var destructive = false
        var disabled = false
        var run: () -> Void
    }

    enum Control {
        /// Only text.
        case none
        case toggle(Binding<Bool>)
        case choice(labels: [String], index: Int, select: (Int) -> Void)
        case slider(Binding<Double>, range: ClosedRange<Double>, step: Double, text: String)
        /// `cycle` steps through preset colours, for the controller.
        case color(Binding<Color>, cycle: (Int) -> Void)
        case value(String)
        case buttons(value: String?, [Action])
        case field(Binding<String>, prompt: String, secure: Bool, action: Action?)
    }

    let id: String
    var title: String
    var help: String? = nil
    /// Selectable monospaced text under the help.
    var code: String? = nil
    var warning: String? = nil
    var disabled = false
    var control = Control.none

    static func toggle(_ id: String, _ title: String, help: String? = nil, disabled: Bool = false,
                       _ on: Binding<Bool>) -> SettingRow {
        SettingRow(id: id, title: title, help: help, disabled: disabled, control: .toggle(on))
    }

    static func choice<T: Equatable>(_ id: String, _ title: String, help: String? = nil, disabled: Bool = false,
                                     _ value: Binding<T>, _ options: [(T, String)]) -> SettingRow {
        SettingRow(id: id, title: title, help: help, disabled: disabled,
                   control: .choice(labels: options.map(\.1),
                                    index: options.firstIndex { $0.0 == value.wrappedValue } ?? 0) { value.wrappedValue = options[$0].0 })
    }

    static func slider(_ id: String, _ title: String, help: String? = nil, disabled: Bool = false,
                       value: Binding<Double>, range: ClosedRange<Double>, step: Double, text: String) -> SettingRow {
        SettingRow(id: id, title: title, help: help, disabled: disabled,
                   control: .slider(value, range: range, step: step, text: text))
    }
}

struct SettingGroup {
    var title: String? = nil
    var rows: [SettingRow]
    var footer: String? = nil
}

/// Where the controller is in the two columns, and what each button does there.
struct SettingsPad: Equatable {
    var inOptions = false
    var row: String?
    /// Which button of a row with several.
    var action = 0

    enum Effect: Equatable { case none, category(Int), leave, field(String) }

    /// The row the controller is on: the remembered one, or the first that can be changed.
    func current(_ rows: [SettingRow]) -> SettingRow? {
        let usable = rows.filter { !$0.disabled }
        return usable.first { $0.id == row } ?? usable.first
    }

    mutating func press(_ button: PSButton, rows: [SettingRow]) -> Effect {
        guard inOptions, let now = current(rows) else {
            inOptions = false
            switch button {
            case .up: return .category(-1)
            case .down: return .category(1)
            case .circle: return .leave
            case .right, .cross:
                if let first = current(rows) { inOptions = true; row = first.id; action = 0 }
            default: break
            }
            return .none
        }
        row = now.id
        let usable = rows.filter { !$0.disabled }
        switch button {
        case .up, .down:
            let i = (usable.firstIndex { $0.id == now.id } ?? 0) + (button == .up ? -1 : 1)
            if usable.indices.contains(i) { row = usable[i].id; action = 0 }
        case .circle:
            inOptions = false
        case .left, .right:
            let by = button == .left ? -1 : 1
            switch now.control {
            case .choice(let labels, let index, let select):
                if labels.indices.contains(index + by) { select(index + by) }
            case .slider(let value, let range, let step, _):
                let next = ((value.wrappedValue / step).rounded() + Double(by)) * step
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
            case .color(_, let cycle):
                cycle(by)
            case .buttons(_, let actions) where actions.indices.contains(action + by):
                action += by
            default:
                if by < 0 { inOptions = false }
            }
        case .cross:
            switch now.control {
            case .toggle(let on): on.wrappedValue.toggle()
            case .choice(let labels, let index, let select): select((index + 1) % labels.count)
            case .color(_, let cycle): cycle(1)
            case .buttons(_, let actions):
                if actions.indices.contains(action), !actions[action].disabled { actions[action].run() }
            case .field(_, _, _, let send):
                if let send, !send.disabled { send.run() } else { return .field(now.id) }
            case .none, .value, .slider: break
            }
        default: break
        }
        return .none
    }
}

// MARK: - Columns

/// Categories at the left, the chosen one's rows at the right: Ajustes and the console settings sheet.
struct SettingsColumns: View {
    @Environment(\.look) private var look
    let categories: [SettingsCategory]
    let category: SettingsCategory
    let groups: [SettingGroup]
    /// Where the controller is; nil when it is not being used.
    var pad: SettingsPad? = nil
    var categoryWidth: CGFloat = 220
    var fieldRequest: Binding<String?> = .constant(nil)
    var select: (SettingsCategory) -> Void

    @FocusState private var field: String?

    var body: some View {
        let focused = pad.flatMap { $0.inOptions ? $0.current(groups.flatMap(\.rows))?.id : nil }
        HStack(alignment: .top, spacing: 14) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(categories) { item in categoryButton(item).id(item) }
                    }
                    .padding(6)
                }
                .onChange(of: category) { _, new in proxy.scrollTo(new) }
            }
            .frame(width: categoryWidth)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                            if let title = group.title {
                                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(look.luzColor)
                                    .padding(.top, 8).padding(.horizontal, 4)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.rows) { row in
                                SettingRowView(row: row, focused: focused == row.id, action: pad?.action ?? 0, field: $field)
                                    .id(row.id)
                            }
                            if let footer = group.footer {
                                Text(footer).font(.system(size: 12.5)).foregroundStyle(look.soft)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 4).padding(.top, 2)
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(6)
                    .padding(.bottom, 10)
                }
                .onChange(of: focused) { _, new in
                    // The last row brings the footer under it into view too.
                    if let new { proxy.scrollTo(new == groups.last?.rows.last?.id ? "end" : new) }
                }
            }
            .id(category) // each category starts at its top
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(look.luzColor)
        .onChange(of: fieldRequest.wrappedValue) { _, new in
            guard let new else { return }
            field = new
            fieldRequest.wrappedValue = nil
        }
    }

    private func categoryButton(_ item: SettingsCategory) -> some View {
        let on = item == category
        return Button { select(item) } label: {
            Text(item.rawValue)
                .font(.system(size: 15, weight: on ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(on ? .white : look.soft)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .background(on ? look.midColor : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padRing(on && pad?.inOptions == false, radius: 12)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct SettingRowView: View {
    @Environment(\.look) private var look
    let row: SettingRow
    var focused: Bool
    var action: Int
    var field: FocusState<String?>.Binding

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let help = row.help { note(help, look.soft) }
                if let code = row.code {
                    Text(code).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                }
                if let warning = row.warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12.5)).foregroundStyle(Color.lookWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.opacity(row.disabled ? 0.45 : 1)
                .disabled(row.disabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .frame(minHeight: 46)
        .background(look.midColor.opacity(focused ? 0.95 : 0.55), in: RoundedRectangle(cornerRadius: 12))
        .padRing(focused, radius: 12)
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .none:
            EmptyView()
        case .toggle(let on):
            Toggle(row.title, isOn: on).labelsHidden().toggleStyle(.switch)
                .accessibilityHint(row.help ?? "")
        case .choice(let labels, let index, let select):
            Menu {
                Picker(row.title, selection: Binding(get: { index }, set: { select($0) })) {
                    ForEach(Array(labels.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Text(labels.indices.contains(index) ? labels[index] : "").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(look.luzColor)
                }
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 12).frame(height: 30)
                .background(.white.opacity(0.11), in: Capsule())
                .contentShape(Capsule())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(row.title)
            .accessibilityValue(labels.indices.contains(index) ? labels[index] : "")
            .accessibilityHint(row.help ?? "")
        case .slider(let value, let range, _, let text):
            HStack(spacing: 10) {
                Slider(value: value, in: range) { Text(row.title) }
                    .labelsHidden().frame(width: 170)
                    .accessibilityValue(text)
                Text(text).font(.system(size: 14, weight: .medium)).monospacedDigit()
                    .frame(width: 76, alignment: .trailing)
            }
        case .color(let color, _):
            ColorPicker(row.title, selection: color, supportsOpacity: false).labelsHidden()
        case .value(let value):
            Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(look.soft)
                .textSelection(.enabled).multilineTextAlignment(.trailing).lineLimit(3)
                .frame(maxWidth: 260, alignment: .trailing)
        case .buttons(let value, let actions):
            HStack(spacing: 8) {
                if let value { Text(value).font(.system(size: 14)).foregroundStyle(look.soft) }
                ForEach(Array(actions.enumerated()), id: \.offset) { i, item in
                    button(item, focused: focused && actions.count > 1 && i == action)
                        .accessibilityLabel(actions.count > 1 || item.destructive ? "\(item.title) \(row.title)" : item.title)
                }
            }
            .fixedSize()
        case .field(let text, let prompt, let secure, let send):
            HStack(spacing: 8) {
                Group {
                    if secure { SecureField(row.title, text: text, prompt: Text(prompt)) }
                    else { TextField(row.title, text: text, prompt: Text(prompt)) }
                }
                .labelsHidden().textFieldStyle(.plain)
                .focused(field, equals: row.id)
                .onSubmit { if let send, !send.disabled { send.run() } }
                .padding(.horizontal, 10).frame(width: 200, height: 30)
                .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
                if let send { button(send, focused: false) }
            }
        }
    }

    private func button(_ item: SettingRow.Action, focused: Bool) -> some View {
        Button(role: item.destructive ? .destructive : nil, action: item.run) {
            Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(focused ? LookPalette.ink : item.destructive ? Color.lookWarning : .white)
                .padding(.horizontal, 14).frame(height: 30)
                .background(focused ? look.luzColor : .white.opacity(0.14), in: Capsule())
                .contentShape(Capsule())
                .opacity(item.disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(item.disabled)
    }
}

extension Color {
    /// Warnings and destructive actions, readable on every cover's background.
    static let lookWarning = Color(red: 1, green: 0.66, blue: 0.45)
}

/// "Configurações" as a sheet, still opened by the home screen. Goes away when the branches are
/// joined: Ajustes (SettingsPage) is a tab.
struct SettingsWindow: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @StateObject private var nav = HomeNav()

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage().environmentObject(nav)
            HStack {
                Spacer()
                Button("OK") { dismiss() }.buttonStyle(LookButtonStyle(height: 40)).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 900, height: 700)
        .lookSheet(look)
    }
}

/// Where the project lives. `support` (a donation page) stays nil until there is one: then the
/// "Pagar um café" link is hidden.
enum Project {
    static let source = URL(string: "https://github.com/buzato/lanplay")!
    static let support: URL? = nil
}
