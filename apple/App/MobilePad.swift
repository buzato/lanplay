#if os(iOS)
import CoreMotion
import Network
import SwiftUI

/// The iPhone as an extra input for a game streaming on a Mac (see CompanionPad): finds the Mac
/// on the network, pairs with its 4-digit code once, then sends touch, buttons and gyro.
@MainActor
final class PadClient: ObservableObject {
    enum Phase: Equatable { case searching, connecting, needCode, connected, failed(String) }

    @Published private(set) var macs: [String] = []
    @Published private(set) var phase: Phase = .searching
    @Published var motionOn = false { didSet { updateMotion() } }
    private(set) var macName: String?

    var touch: (x: UInt16, y: UInt16)?
    var buttons: UInt32 = 0
    private var browser: NWBrowser?
    private var results: [String: NWEndpoint] = [:]
    private var connection: NWConnection?
    private var timer: Timer?
    private let motion = CMMotionManager()
    private let queue = DispatchQueue(label: "lanplay.pad")

    func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: CompanionPad.service, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [String: NWEndpoint] = [:]
            for r in results { if case .service(let name, _, _, _) = r.endpoint { found[name] = r.endpoint } }
            DispatchQueue.main.async {
                self?.results = found
                self?.macs = found.keys.sorted()
            }
        }
        b.start(queue: queue)
        browser = b
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    static func savedCode(for mac: String) -> UInt32 { UInt32(UserDefaults.standard.integer(forKey: "padCode." + mac)) }

    func connect(to mac: String, code: UInt32? = nil) {
        guard let endpoint = results[mac] else { return }
        disconnect()
        if let code { UserDefaults.standard.set(Int(code), forKey: "padCode." + mac) }
        macName = mac
        phase = .connecting
        let c = NWConnection(to: endpoint, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.connection === c else { return }
                switch state {
                case .ready: c.send(content: CompanionPad.Frame.hello(code: Self.savedCode(for: mac)).data, completion: .contentProcessed { _ in })
                case .failed(let e): self.phase = .failed("Sem conexão com o Mac (\(e.localizedDescription)).")
                case .cancelled where self.phase == .connected: self.phase = .failed("O Mac encerrou a conexão (a sessão acabou?).")
                default: break
                }
            }
        }
        c.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: CompanionPad.frameSize, maximumLength: CompanionPad.frameSize) { [weak self] data, _, done, error in
            DispatchQueue.main.async {
                guard let self, self.connection === c else { return }
                if let data, let frame = CompanionPad.Frame(data) {
                    switch frame.kind {
                    case .ok: self.phase = .connected; self.startSending()
                    case .needCode: self.phase = .needCode
                    default: break
                    }
                }
                if done || error != nil {
                    if self.phase == .connected { self.phase = .failed("O Mac encerrou a conexão (a sessão acabou?).") }
                    self.stopSending()
                } else {
                    self.receive(c)
                }
            }
        }
    }

    func disconnect() {
        if let c = connection {
            c.send(content: CompanionPad.Frame(kind: .bye).data, completion: .contentProcessed { _ in c.cancel() })
        }
        connection = nil
        stopSending()
        phase = .searching
    }

    private func startSending() {
        UIApplication.shared.isIdleTimerDisabled = true
        updateMotion()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendState() }
        }
    }

    private func stopSending() {
        timer?.invalidate()
        timer = nil
        motion.stopDeviceMotionUpdates()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func updateMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        if motionOn, phase == .connected {
            motion.deviceMotionUpdateInterval = 1.0 / 60
            motion.startDeviceMotionUpdates()
        } else {
            motion.stopDeviceMotionUpdates()
        }
    }

    private func sendState() {
        guard let c = connection, phase == .connected else { return }
        var state = CompanionPad.State(buttons: buttons, touch: touch)
        if motionOn, let m = motion.deviceMotion {
            let homeRight = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation == .landscapeRight
            let r = m.rotationRate, g = m.gravity, u = m.userAcceleration
            let mapped = CompanionPad.controllerMotion(rotation: SIMD3(r.x, r.y, r.z), gravity: SIMD3(g.x, g.y, g.z),
                                                       user: SIMD3(u.x, u.y, u.z), homeRight: homeRight)
            state.gyro = mapped.gyro
            state.accel = mapped.accel
        }
        c.send(content: CompanionPad.Frame(state: state).data, completion: .contentProcessed { _ in })
    }
}

/// "Controle do Mac": pick the Mac, type its code the first time, then play.
struct MobilePadView: View {
    @StateObject private var client = PadClient()
    @State private var code = ""
    @State private var touchStart: Date?
    @State private var moved = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if client.phase == .connected {
                pad
            } else {
                setup
            }
        }
        .onAppear { client.startBrowsing() }
        .onDisappear { client.disconnect(); client.stopBrowsing() }
    }

    private var setup: some View {
        Form {
            Section {
                if client.macs.isEmpty {
                    HStack { ProgressView(); Text("Procurando um Mac com uma sessão aberta…").foregroundStyle(.secondary) }
                }
                ForEach(client.macs, id: \.self) { mac in
                    Button { client.connect(to: mac) } label: { Label(mac, systemImage: "desktopcomputer") }
                }
            } header: {
                Text("Mac jogando agora")
            } footer: {
                Text("Comece o jogo no LANPlay do Mac. Depois esta tela vira o touchpad do controle, com alguns botões e, se quiser, o giroscópio do iPhone para mirar.")
            }
            if client.phase == .connecting { Section { HStack { ProgressView(); Text("Conectando…") } } }
            if client.phase == .needCode, let mac = client.macName {
                Section {
                    TextField("Código de 4 dígitos que aparece no Mac", text: $code).keyboardType(.numberPad)
                    Button("Conectar") { client.connect(to: mac, code: UInt32(code)) }.disabled(code.count != 4)
                } header: {
                    Text("Código do Mac")
                } footer: {
                    Text("Aparece no Mac por alguns segundos, no painel do ícone de controle na barra de menus e em Configurações → Atalhos e Discord.")
                }
            }
            if case .failed(let message) = client.phase { Section { Text(message).foregroundStyle(.red) } }
        }
        .navigationTitle("Controle do Mac")
    }

    private var pad: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 24)
                    .fill(Color(red: 0.1, green: 0.11, blue: 0.14))
                    .overlay(Text("Touchpad").font(.title3).foregroundStyle(.white.opacity(0.25)))
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if touchStart == nil { touchStart = Date(); moved = false }
                            if hypot(v.translation.width, v.translation.height) > 12 { moved = true }
                            let x = max(0, min(1, v.location.x / geo.size.width)), y = max(0, min(1, v.location.y / geo.size.height))
                            client.touch = (UInt16(x * 1919), UInt16(y * 941))
                        }
                        .onEnded { _ in
                            client.touch = nil
                            // A quick tap without moving clicks the touchpad.
                            if let start = touchStart, !moved, Date().timeIntervalSince(start) < 0.25 { press(.touchpad) }
                            touchStart = nil
                        })
                HStack(spacing: 12) {
                    padButton("Create", .create)
                    padButton("PS", .ps)
                    padButton("Options", .options)
                    Spacer()
                    Toggle(isOn: $client.motionOn) { Label("Giroscópio", systemImage: "gyroscope") }
                        .toggleStyle(.button)
                    Button("Sair") { client.disconnect() }.buttonStyle(.bordered)
                }
                .padding(14)
            }
            .padding(10)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }

    private func padButton(_ title: String, _ button: PSButton) -> some View {
        Text(title).font(.footnote.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.white.opacity(0.12), in: Capsule())
            .onLongPressGesture(minimumDuration: 0, perform: {}, onPressingChanged: { down in
                if down { client.buttons |= button.bit } else { client.buttons &= ~button.bit }
            })
    }

    private func press(_ button: PSButton) {
        client.buttons |= button.bit
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            client.buttons &= ~button.bit
        }
    }
}
#endif
