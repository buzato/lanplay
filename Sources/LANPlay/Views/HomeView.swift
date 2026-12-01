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

struct SettingsForm: View {
    @Binding var settings: StreamSettings
    @State private var mapping = false

    private var lightColor: Binding<Color> {
        Binding(
            get: {
                let c = settings.lightColor + [0, 0, 0]
                return Color(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
            },
            set: { color in
                let ns = NSColor(color).usingColorSpace(.sRGB) ?? .systemBlue
                settings.lightColor = [Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent)]
            })
    }

    var body: some View {
        Form {
            Picker("Resolução", selection: $settings.resolution) {
                ForEach(StreamSettings.Resolution.allCases) { Text($0.label).tag($0) }
            }
            Picker("Quadros por segundo", selection: $settings.fps) {
                Text("60").tag(60)
                Text("30").tag(30)
            }
            LabeledContent("Bitrate") {
                HStack {
                    Slider(value: Binding(get: { Double(settings.bitrateKbps) },
                                          set: { settings.bitrateKbps = Int($0 / 1000) * 1000 }),
                           in: 5_000...50_000)
                    Text("\(settings.bitrateKbps / 1000) Mbps").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
            }
            Toggle("HEVC (H.265): mais qualidade pelo mesmo bitrate", isOn: $settings.hevc)
            Toggle("HDR (precisa de HEVC e do HDR ligado no PS5)", isOn: $settings.hdr)
                .disabled(!settings.hevc)
            Picker("Renderizador", selection: $settings.renderer) {
                ForEach(VideoRendererMode.allCases) { Text($0.label).tag($0) }
            }
            Picker("Ritmo de quadros", selection: $settings.pacing) {
                ForEach(FramePacing.allCases) { Text($0.label).tag($0) }
            }
            .disabled(settings.renderer == .system)
            Toggle("Sincronia vertical (desligada: até 1 quadro a menos de latência, a imagem pode rasgar)", isOn: $settings.vsync)
                .help("Vale no ritmo imediato sem interpolação. Compare pelo menu rápido (PS + L1) olhando Chegada→tela no painel.")
            Toggle("Interpolação de quadros (experimental: quadros repetidos viram intermediários, +16 ms, só SDR)",
                   isOn: $settings.interpolation)
                .disabled(settings.renderer == .system || settings.fps != 60)
                .help("Cria uma imagem intermediária no lugar de cada quadro repetido, seja num jogo a 30 fps ou nas quedas de um jogo a 60. PS + R1 liga, compara e desliga durante o jogo. Precisa do macOS 26 e do HDR desligado.")
            if settings.interpolation, settings.hdr, settings.hevc {
                Label("A interpolação não funciona com HDR (o interpolador do macOS só aceita 8 bits). Desligue o HDR acima para usá-la.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Toggle("Áudio espacial (fones; rastreamento de cabeça com AirPods)", isOn: $settings.spatialAudio)
            Picker("Buffer de áudio", selection: $settings.audioBufferMs) {
                Text("20 ms: menor atraso").tag(20)
                Text("30 ms: equilibrado").tag(30)
                Text("60 ms: menos cortes").tag(60)
                Text("100 ms: rede instável").tag(100)
            }
            Toggle("Vibração fina do DualSense (controle no cabo USB)", isOn: $settings.usbHaptics)
            Picker("Ajuste da imagem (⌘I durante o jogo)", selection: $settings.scaling) {
                ForEach(VideoScaling.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Desligar o AWDL durante o jogo (AirDrop e Handoff; pede a senha de administrador)",
                   isOn: $settings.disableAWDL)
                .help("O AWDL faz o Wi-Fi trocar de canal várias vezes por segundo, o que causa perda de pacotes. Volta a ligar quando a sessão termina.")
            LabeledContent("Nitidez") {
                HStack {
                    Slider(value: $settings.sharpness, in: 0...1)
                    Text(settings.sharpness == 0 ? "desligada" : "\(Int(settings.sharpness * 100)) %")
                        .monospacedDigit().frame(width: 72, alignment: .trailing)
                }
            }
            .disabled(settings.renderer == .system)
            LabeledContent("Brilho do HDR") {
                HStack {
                    Slider(value: $settings.hdrBrightness, in: 0.5...2)
                    Text("\(Int(settings.hdrBrightness * 100)) %").monospacedDigit().frame(width: 72, alignment: .trailing)
                }
            }
            .disabled(!settings.hdr || settings.renderer == .system)
            Toggle("Em telas sem HDR, pedir SDR ao PS5 (ele converte melhor)", isOn: $settings.sdrOnNonHDRScreens)
                .disabled(!settings.hdr)
            Picker("Jogar em", selection: $settings.playScreen) {
                Text("Janela atual").tag(String?.none)
                ForEach(NSScreen.screens.map(\.localizedName), id: \.self) { name in
                    Text("\(name), em tela cheia").tag(String?.some(name))
                }
            }
            Toggle("Guardar os últimos segundos para clipes (PS + ✕ salva)", isOn: $settings.clipBuffer)
                .help("Para o clipe começar num quadro-chave, o app pede um ao PS5 a cada 10 s; a qualidade pode oscilar de leve nesse momento.")
            if settings.clipBuffer {
                Picker("Duração do clipe", selection: $settings.clipSeconds) {
                    Text("30 s (até 450 MB de memória)").tag(30)
                    Text("1 min (até 480 MB)").tag(60)
                    Text("2 min (até 960 MB)").tag(120)
                }
                Toggle("Pôr os clipes também nas Fotos", isOn: $settings.clipsToPhotos)
            }
            Toggle("Trackpad como touchpad do controle", isOn: $settings.trackpadTouchpad)
            LabeledContent("Sensibilidade do mouse (⌘K liga teclado e mouse)") {
                HStack {
                    Slider(value: $settings.mouseSensitivity, in: 0.25...3)
                    Text(String(format: "%.2g×", settings.mouseSensitivity)).monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            }
            LabeledContent("Botões") {
                HStack {
                    Text(settings.mapping.isDefault ? "Padrão" : "\(settings.mapping.remap.count) trocados")
                        .foregroundStyle(.secondary)
                    Button("Mapear…") { mapping = true }
                }
            }
            .sheet(isPresented: $mapping) { MappingSheet(mapping: $settings.mapping) }
            HStack {
                Picker("Luz do controle", selection: $settings.lightMode) {
                    ForEach(LightMode.allCases) { Text($0.label).tag($0) }
                }
                ColorPicker("", selection: lightColor, supportsOpacity: false)
                    .labelsHidden()
                    .disabled(settings.lightMode == .off)
                    .help(settings.lightMode == .console ? "Cor usada fora do jogo" : "Cor da luz")
            }
            Toggle("Mostrar painel de diagnóstico (⌘D durante o jogo)", isOn: $settings.showOverlay)
        }
        .formStyle(.grouped)
        .frame(minHeight: 960)
    }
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

    var body: some View {
        Form {
            Section("1. Conta PSN") {
                TextField("ID da conta (base64)", text: $store.accountIDBase64)
                HStack {
                    Button("Entrar na PSN…") { signingIn = true }
                    Text("Preenche o ID sozinho (e já liga o jogo pela internet).").font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("Outra forma: colar o endereço do login", isExpanded: $otherWay) {
                    HStack {
                        Button("Abrir login no navegador") { NSWorkspace.shared.open(PSNAccount.loginURL) }
                        TextField("Endereço da página depois do login", text: $redirect)
                        Button("Obter ID") { fetchAccountID() }.disabled(redirect.isEmpty || fetching)
                    }
                }
                if let accountError { Text(accountError).font(.caption).foregroundStyle(.red) }
            }
            Section("2. Console") {
                Picker("Console", selection: $ps5) {
                    Text("PS5").tag(true)
                    Text("PS4").tag(false)
                }
                .pickerStyle(.segmented)
                TextField("IP do console", text: $host, prompt: Text("192.168.1.200"))
                TextField("Código de 8 dígitos", text: $pin)
                Text(ps5 ? "No PS5: Configurações → Sistema → Reprodução Remota → Vincular dispositivo."
                          : "No PS4: Configurações → Configurações da Conexão de Reprodução Remota → Adicionar dispositivo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let e = pairing.error {
                Text(e).foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .sheet(isPresented: $signingIn) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
        .onAppear {
            if host.isEmpty { host = initialHost }
            ps5 = initialPS5
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(pairing.busy ? "Pareando…" : "Parear") { pair() }
                    .disabled(pairing.busy || host.isEmpty || pin.count != 8 || store.accountIDBase64.isEmpty)
            }
        }
        .padding(.vertical, 8)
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
    @Environment(\.dismiss) private var dismiss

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
            Text(title).font(.title2.bold()).padding([.horizontal, .top], 20)
            Text(subtitle)
                .foregroundStyle(.secondary).padding(.horizontal, 20)
            ScrollView { SettingsForm(settings: $settings) }
            HStack {
                Button("Cancelar") { dismiss() }
                Spacer()
                Button("Salvar") { onSave(settings); dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 640, height: 820)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Entrar na PSN").font(.title2.bold())
            Picker("", selection: $useNpsso) {
                Text("Página de login").tag(false)
                Text("Token npsso").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if useNpsso {
                Text("1. Entre em playstation.com com a conta do console.\n2. Abra o endereço abaixo no mesmo navegador: ele mostra {\"npsso\":\"…\"}.\n3. Cole o valor (ou a linha inteira) aqui. Ele vale por cerca de 2 meses; o acesso guardado se renova sozinho.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Abrir página do npsso") {
                        NSWorkspace.shared.open(URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!)
                    }
                    SecureField("npsso", text: $npsso)
                }
            } else {
                Text("1. Clique em Abrir login e entre com a conta do console.\n2. No fim, o navegador abre uma página em branco: copie o endereço inteiro dela.\n3. Cole abaixo e clique em Entrar.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Abrir login") { NSWorkspace.shared.open(PSNAccount.loginURL) }
                    TextField("Endereço da página em branco", text: $redirect)
                }
            }
            Text("O acesso fica guardado no Keychain do Mac e é renovado sozinho. No PS5, deixe ligado: Configurações → Sistema → Economia de energia → Recursos disponíveis no modo de repouso → Manter conectado à internet.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Button("Cancelar") { dismiss() }
                Spacer()
                Button(busy ? "Entrando…" : "Entrar") { login() }
                    .keyboardShortcut(.defaultAction)
                    .disabled((useNpsso ? npsso.isEmpty : redirect.isEmpty) || busy)
            }
        }
        .padding(20)
        .frame(width: 560)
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
