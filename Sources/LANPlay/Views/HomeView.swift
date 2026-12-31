import AppKit
import SwiftUI
import CChiaki

struct StatusBadge: View {
    let state: FoundConsole.State?

    var body: some View {
        let (label, color): (String, Color) = switch state {
        case .on?: ("Ligado", .green)
        case .standby?: ("Em repouso", .orange)
        case .unknown?: ("Respondendo", .yellow)
        case nil: ("Não encontrado", .secondary)
        }
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(color)
        }
    }
}

/// The StreamSettings options, by category: what Ajustes shows and what a console or game profile edits.
/// Each row's id is the property it changes, so a test can tell that none was left out.
struct SettingsForm: View {
    @Environment(\.look) private var look
    @Binding var settings: StreamSettings
    @Binding var mapping: Bool
    @State private var category = SettingsCategory.picture

    static let categories: [SettingsCategory] = [.picture, .sound, .controls, .screen, .panel, .clips]

    var body: some View {
        SettingsColumns(categories: Self.categories, category: category,
                        groups: Self.groups(category, $settings, perConsole: true,
                                            screens: NSScreen.screens.map(\.localizedName)) { mapping = true },
                        categoryWidth: 176) { category = $0 }
            .sheet(isPresented: $mapping) { MappingSheet(mapping: $settings.mapping) }
    }

    /// `perConsole` leaves out what is read only from the general settings (the panel's layout).
    static func groups(_ category: SettingsCategory, _ s: Binding<StreamSettings>, perConsole: Bool,
                       screens: [String], editMapping: @escaping () -> Void) -> [SettingGroup] {
        let v = s.wrappedValue
        let system = v.renderer == .system
        switch category {
        case .picture:
            var rows: [SettingRow] = [
                .choice("resolution", "Resolução", s.resolution, StreamSettings.Resolution.allCases.map { ($0, $0.label) }),
                .choice("fps", "Quadros por segundo", s.fps, [(60, "60"), (30, "30")]),
                .slider("bitrateKbps", "Taxa de bits",
                        value: Binding(get: { Double(s.wrappedValue.bitrateKbps) },
                                       set: { s.wrappedValue.bitrateKbps = Int($0 / 1000) * 1000 }),
                        range: 5_000...50_000, step: 1000, text: "\(v.bitrateKbps / 1000) Mbps"),
                .toggle("hevc", "HEVC", help: "H.265: mais qualidade pela mesma taxa de bits.", s.hevc),
                .toggle("hdr", "HDR", help: "Precisa de HEVC e do HDR ligado no PS5.", disabled: !v.hevc, s.hdr),
                .slider("hdrBrightness", "Brilho do HDR", disabled: !v.hdr || system,
                        value: s.hdrBrightness.asDouble, range: 0.5...2, step: 0.05,
                        text: "\(Int((v.hdrBrightness * 100).rounded())) %"),
                .choice("renderer", "Renderizador", s.renderer, VideoRendererMode.allCases.map { ($0, $0.label) }),
                .slider("sharpness", "Nitidez", disabled: system, value: s.sharpness.asDouble, range: 0...1, step: 0.05,
                        text: v.sharpness == 0 ? "desligada" : "\(Int((v.sharpness * 100).rounded())) %"),
                .choice("pacing", "Ritmo de quadros", disabled: system, s.pacing, FramePacing.allCases.map { ($0, $0.label) }),
                .toggle("vsync", "Sincronia vertical",
                        help: "Desligada, há até 1 quadro a menos de latência, mas a imagem pode rasgar. Vale no ritmo imediato sem interpolação. Compare pelo menu rápido (PS + L1) olhando Chegada→tela no painel.",
                        s.vsync),
                .toggle("interpolation", "Interpolação de quadros",
                        help: "Experimental: cria uma imagem no lugar de cada quadro repetido, num jogo a 30 fps ou nas quedas de um jogo a 60 (+16 ms, só SDR). PS + R1 liga, compara e desliga durante o jogo. Precisa do macOS 26 e do HDR desligado.",
                        disabled: system || v.fps != 60, s.interpolation),
            ]
            if v.interpolation, v.hdr, v.hevc {
                rows[rows.count - 1].warning = "A interpolação não funciona com HDR (o interpolador do macOS só aceita 8 bits). Desligue o HDR para usá-la."
            }
            return [SettingGroup(rows: rows)]
        case .sound:
            return [SettingGroup(rows: [
                .toggle("spatialAudio", "Áudio espacial", help: "Para fones. Com AirPods, acompanha o movimento da cabeça.", s.spatialAudio),
                .choice("audioBufferMs", "Buffer de áudio", s.audioBufferMs,
                        [(20, "20 ms, menor atraso"), (30, "30 ms, equilibrado"), (60, "60 ms, menos cortes"), (100, "100 ms, rede instável")]),
                .toggle("usbHaptics", "Vibração fina do DualSense", help: "Com o controle no cabo USB.", s.usbHaptics),
            ])]
        case .controls:
            let color = Binding<Color>(
                get: {
                    let c = s.wrappedValue.lightColor + [0, 0, 0]
                    return Color(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
                },
                set: { new in
                    let ns = NSColor(new).usingColorSpace(.sRGB) ?? .systemBlue
                    s.wrappedValue.lightColor = [Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent)]
                })
            return [SettingGroup(rows: [
                SettingRow(id: "mapping", title: "Botões", help: "O que o PS5 recebe de cada botão do controle.",
                           control: .buttons(value: v.mapping.isDefault ? "Padrão" : "\(v.mapping.remap.count) trocados",
                                             [.init(title: "Mapear…", run: editMapping)])),
                .choice("lightMode", "Luz do controle", s.lightMode, LightMode.allCases.map { ($0, $0.label) }),
                SettingRow(id: "lightColor", title: "Cor da luz", help: v.lightMode == .console ? "Usada fora do jogo." : nil,
                           disabled: v.lightMode == .off,
                           control: .color(color) { by in
                               let now = lightPresets.firstIndex(of: s.wrappedValue.lightColor) ?? (by > 0 ? -1 : 0)
                               s.wrappedValue.lightColor = lightPresets[(now + by + lightPresets.count) % lightPresets.count]
                           }),
                .toggle("trackpadTouchpad", "Trackpad como touchpad", help: "O trackpad do Mac faz o papel do touchpad do controle.",
                        s.trackpadTouchpad),
                .slider("mouseSensitivity", "Sensibilidade do mouse", help: "⌘K liga teclado e mouse como controle.",
                        value: s.mouseSensitivity.asDouble, range: 0.25...3, step: 0.25,
                        text: Double(v.mouseSensitivity).formatted(.number.precision(.fractionLength(0...2))
                            .locale(Locale(identifier: "pt_BR"))) + "×"),
            ])]
        case .screen:
            var places: [(String?, String)] = [(nil, "Janela atual")] + screens.map { ($0, "\($0), em tela cheia") }
            if let chosen = v.playScreen, !screens.contains(chosen) { places.append((chosen, "\(chosen), desconectada")) }
            return [SettingGroup(rows: [
                .choice("playScreen", "Jogar em", s.playScreen, places),
                .choice("scaling", "Ajuste da imagem", help: "⌘I troca durante o jogo.", s.scaling,
                        VideoScaling.allCases.map { ($0, $0.label) }),
                .toggle("sdrOnNonHDRScreens", "Pedir SDR em telas sem HDR", help: "O PS5 converte melhor que o Mac.",
                        disabled: !v.hdr, s.sdrOnNonHDRScreens),
                .toggle("disableAWDL", "Desligar o AWDL durante o jogo",
                        help: "Para o AirDrop e o Handoff e pede a senha de administrador. O AWDL faz o Wi-Fi trocar de canal várias vezes por segundo, o que causa perda de pacotes. Volta a ligar quando a sessão termina.",
                        s.disableAWDL),
            ])]
        case .panel:
            var first = [SettingRow.toggle("showOverlay", "Mostrar durante o jogo", help: "⌘D mostra ou esconde no jogo.", s.showOverlay)]
            guard !perConsole else { return [SettingGroup(rows: first)] }
            first.append(.choice("overlayAtBottom", "Posição", s.overlayAtBottom, [(false, "No topo"), (true, "Embaixo")]))
            let chosen = v.overlayFields.map(Set.init) ?? OverlayField.defaults
            var groups = [SettingGroup(rows: first)]
            for name in ["Jogo", "Rede", "Controle", "Mac"] {
                groups.append(SettingGroup(title: name, rows: OverlayField.all.filter { $0.group == name }.map { f in
                    .toggle("overlayFields.\(f.key)", f.name, Binding(get: { chosen.contains(f.key) }, set: { on in
                        var set = s.wrappedValue.overlayFields.map(Set.init) ?? OverlayField.defaults
                        if on { set.insert(f.key) } else { set.remove(f.key) }
                        // Keep the order of the list, so the bar reads the same way every time.
                        s.wrappedValue.overlayFields = OverlayField.all.map(\.key).filter { set.contains($0) }
                    }))
                }))
            }
            groups.append(SettingGroup(title: "Lista do painel", rows: [
                SettingRow(id: "overlayFields.reset", title: "Voltar ao padrão",
                           control: .buttons(value: nil, [.init(title: "Voltar") { s.wrappedValue.overlayFields = nil }])),
            ], footer: "A temperatura do Mac não é liberada para apps: o \"Estado térmico\" é o resumo que o macOS dá (normal, morno, quente, crítico)."))
            return groups
        case .clips:
            var rows: [SettingRow] = [
                .toggle("clipBuffer", "Guardar os últimos segundos",
                        help: "Para clipes: PS + ✕ salva. Para o clipe começar num quadro-chave, o app pede um ao PS5 a cada 10 s; a qualidade pode oscilar de leve nesse momento.",
                        s.clipBuffer),
            ]
            if v.clipBuffer {
                let memory = v.clipSeconds == 120 ? 960 : v.clipSeconds == 60 ? 480 : 450
                rows.append(.choice("clipSeconds", "Duração do clipe", help: "Usa até \(memory) MB de memória.", s.clipSeconds,
                                    [(30, "30 s"), (60, "1 min"), (120, "2 min")]))
                rows.append(.toggle("clipsToPhotos", "Pôr os clipes também nas Fotos", s.clipsToPhotos))
            }
            return [SettingGroup(rows: rows)]
        default:
            return []
        }
    }

    /// Colours the controller steps through; the mouse gets the full colour picker.
    static let lightPresets: [[Float]] = [[0, 0.35, 1], [1, 0.1, 0.1], [0.1, 0.9, 0.2], [0.6, 0.2, 1],
                                          [1, 0.2, 0.6], [1, 0.5, 0], [1, 1, 1]]
}

private extension Binding where Value == Float {
    var asDouble: Binding<Double> { Binding<Double>(get: { Double(wrappedValue) }, set: { wrappedValue = Float($0) }) }
}

struct PairSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var model: AppModel
    @State private var signingIn = false
    @State private var otherWay = false
    @StateObject private var pairing = Pairing()
    var initialHost = ""
    var initialPS5 = true
    var onDone: (Console) -> Void
    @State private var ps5 = true
    @Environment(\.dismiss) private var dismiss

    @State private var host = ""
    @State private var pin = ""
    @State private var redirect = ""
    @State private var fetching = false
    @State private var accountError: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Parear console").font(.system(size: 22, weight: .bold))
            SheetPart(title: "1. Conta PSN") {
                TextField("ID da conta (base64)", text: $store.accountIDBase64).sheetField()
                HStack(spacing: 10) {
                    Button("Entrar na PSN…") { signingIn = true }.buttonStyle(LookButtonStyle(height: 34))
                    Text("Preenche o ID sozinho (e já liga o jogo pela internet).")
                        .font(.system(size: 12.5)).foregroundStyle(look.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Outra forma: colar o endereço do login", isExpanded: $otherWay) {
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Abrir login no navegador") { NSWorkspace.shared.open(PSNAccount.loginURL) }
                            .buttonStyle(LookButtonStyle(height: 34))
                        HStack(spacing: 8) {
                            TextField("Endereço da página depois do login", text: $redirect).sheetField()
                            Button("Obter ID") { fetchAccountID() }.disabled(redirect.isEmpty || fetching)
                                .buttonStyle(LookButtonStyle(height: 34))
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 13))
                if let accountError { Text(accountError).font(.system(size: 12.5)).foregroundStyle(Color.lookWarning) }
            }
            SheetPart(title: "2. Console") {
                HStack(spacing: 8) {
                    LookChip(title: "PS5", on: ps5) { ps5 = true }
                    LookChip(title: "PS4", on: !ps5) { ps5 = false }
                }
                TextField("IP do console", text: $host, prompt: Text("IP do console, por exemplo 192.168.1.200")).sheetField()
                TextField("Código de 8 dígitos", text: $pin).sheetField()
                Text(ps5 ? "No PS5: Configurações → Sistema → Reprodução Remota → Vincular dispositivo."
                          : "No PS4: Configurações → Configurações da Conexão de Reprodução Remota → Adicionar dispositivo.")
                    .font(.system(size: 12.5)).foregroundStyle(look.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = pairing.error {
                Text(e).foregroundStyle(Color.lookWarning).font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancelar") { dismiss() }
                    .buttonStyle(LookButtonStyle(height: 40))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(pairing.busy ? "Pareando…" : "Parear") { pair() }
                    .buttonStyle(LookButtonStyle(primary: true, height: 40))
                    .keyboardShortcut(.defaultAction)
                    .disabled(pairing.busy || host.isEmpty || pin.count != 8 || store.accountIDBase64.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .lookSheet(look)
        .sheet(isPresented: $signingIn) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
        .onAppear {
            if host.isEmpty { host = initialHost }
            ps5 = initialPS5
        }
    }

    private func fetchAccountID() {
        fetching = true
        accountError = nil
        Task {
            do {
                store.accountIDBase64 = try await PSNAccount.accountID(fromRedirect: redirect)
                redirect = ""
            } catch {
                accountError = error.localizedDescription
            }
            fetching = false
        }
    }

    private func pair() {
        guard let account = Data(base64Encoded: store.accountIDBase64.trimmingCharacters(in: .whitespaces)),
              let code = UInt32(pin) else {
            pairing.error = "ID da conta ou código inválido."
            return
        }
        pairing.start(host: host.trimmingCharacters(in: .whitespaces), ps5: ps5, accountID: account, pin: code, completion: onDone)
    }
}

/// Settings that apply only when connecting to one console.
struct GameName: Identifiable { let id: String }

struct ConsoleSettingsSheet: View {
    let title: String
    let subtitle: String
    @State var settings: StreamSettings
    var onSave: (StreamSettings) -> Void
    @State private var mapping = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look

    init(console: Console, initial: StreamSettings, onSave: @escaping (StreamSettings) -> Void) {
        self.init(title: "Configurações de \(console.nickname)",
                  subtitle: "Valem só para este console. As gerais continuam valendo para os outros.",
                  initial: initial, onSave: onSave)
    }

    init(title: String, subtitle: String, initial: StreamSettings, onSave: @escaping (StreamSettings) -> Void) {
        self.title = title
        self.subtitle = subtitle
        _settings = State(initialValue: initial)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 22, weight: .bold)).lineLimit(2)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(look.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 10)
            SettingsForm(settings: $settings, mapping: $mapping)
                .padding(.horizontal, 18)
            HStack {
                Button("Cancelar") { dismiss() }
                    .buttonStyle(LookButtonStyle(height: 40))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Salvar") { onSave(settings); dismiss() }
                    .buttonStyle(LookButtonStyle(primary: true, height: 40))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 820, height: 640)
        .lookSheet(look)
    }
}

/// PSN login for internet play: same browser flow as pairing, keeping the tokens this time.
struct PSNLoginSheet: View {
    @EnvironmentObject var psn: PSNSession
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var redirect = ""
    @State private var npsso = ""
    @State private var useNpsso = false
    @State private var busy = false
    @State private var error: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Entrar na PSN").font(.system(size: 22, weight: .bold))
            HStack(spacing: 8) {
                LookChip(title: "Página de login", on: !useNpsso) { useNpsso = false }
                LookChip(title: "Token npsso", on: useNpsso) { useNpsso = true }
            }
            SheetPart {
                if useNpsso {
                    steps("1. Entre em playstation.com com a conta do console.\n2. Abra o endereço abaixo no mesmo navegador: ele mostra {\"npsso\":\"…\"}.\n3. Cole o valor (ou a linha inteira) aqui. Ele vale por cerca de 2 meses; o acesso guardado se renova sozinho.")
                    Button("Abrir página do npsso") {
                        NSWorkspace.shared.open(URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!)
                    }
                    .buttonStyle(LookButtonStyle(height: 34))
                    SecureField("npsso", text: $npsso).sheetField()
                } else {
                    steps("1. Clique em Abrir login e entre com a conta do console.\n2. No fim, o navegador abre uma página em branco: copie o endereço inteiro dela.\n3. Cole abaixo e clique em Entrar.")
                    Button("Abrir login") { NSWorkspace.shared.open(PSNAccount.loginURL) }
                        .buttonStyle(LookButtonStyle(height: 34))
                    TextField("Endereço da página em branco", text: $redirect).sheetField()
                }
            }
            Text("O acesso fica guardado no Keychain do Mac e é renovado sozinho. No PS5, deixe ligado: Configurações → Sistema → Economia de energia → Recursos disponíveis no modo de repouso → Manter conectado à internet.")
                .font(.system(size: 12.5)).foregroundStyle(look.soft)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).foregroundStyle(Color.lookWarning).font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancelar") { dismiss() }
                    .buttonStyle(LookButtonStyle(height: 40))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(busy ? "Entrando…" : "Entrar") { login() }
                    .buttonStyle(LookButtonStyle(primary: true, height: 40))
                    .keyboardShortcut(.defaultAction)
                    .disabled((useNpsso ? npsso.isEmpty : redirect.isEmpty) || busy)
            }
        }
        .padding(24)
        .frame(width: 560)
        .lookSheet(look)
    }

    private func steps(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(look.soft)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func login() {
        busy = true
        error = nil
        Task {
            do {
                let tokens = useNpsso ? try await PSNAccount.login(npsso: npsso)
                                      : try await PSNAccount.login(fromRedirect: redirect)
                psn.store(tokens)
                if store.accountIDBase64.isEmpty { store.accountIDBase64 = tokens.accountIDBase64 }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// A rounded block of a sheet, with an optional heading.
private struct SheetPart<Content: View>: View {
    @Environment(\.look) private var look
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 10) { content }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(look.midColor.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private extension View {
    /// A text field of a sheet, on a quiet rounded background.
    func sheetField() -> some View {
        textFieldStyle(.plain).font(.system(size: 14))
            .padding(.horizontal, 12).frame(height: 34)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    /// A sheet in LANPlay's look.
    func lookSheet(_ look: LookPalette) -> some View {
        foregroundStyle(.white).tint(look.luzColor).background(look.baseColor).preferredColorScheme(.dark)
    }
}
