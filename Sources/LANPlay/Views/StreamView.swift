import AppKit
import SwiftUI

/// Hosts the video layer directly (no SwiftUI redraws in the video path) and feeds keyboard,
/// mouse and trackpad events to the desktop input.
struct VideoLayerView: NSViewRepresentable {
    let pipeline: VideoPipeline
    let input: DesktopInput
    /// Picture in Picture's layer: it must sit in the window, under the video.
    var pipLayer: CALayer?
    /// Mouse moved (outside keyboard+mouse mode) or Esc pressed: show the on-screen controls.
    var onActivity: () -> Void = {}

    /// A container: the Picture in Picture source view underneath, the video and input view on top.
    /// PiP gets a view of its own because AVKit sizes and moves its layer itself; inside the
    /// video view, whose layout stretches every sublayer to the window, the PiP window showed an
    /// unscaled corner of the picture.
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = .black
        if let pipLayer {
            let pip = PiPSourceView(pipLayer: pipLayer)
            pip.frame = container.bounds
            pip.autoresizingMask = [.width, .height]
            container.addSubview(pip)
        }
        let view = LayerHostView()
        view.input = input
        view.onActivity = onActivity
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = .black
        view.allowedTouchTypes = [.indirect] // trackpad fingers as touches
        view.wantsRestingTouches = false
        pipeline.layer.frame = view.bounds
        pipeline.layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(pipeline.layer)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Take the keys back when a text field over the video (the PS5 keyboard bar) goes away.
        if let window = nsView.window, window.firstResponder === window,
           let host = nsView.subviews.last(where: { $0 is LayerHostView }) {
            DispatchQueue.main.async { window.makeFirstResponder(host) }
        }
    }

    /// Holds the PiP layer while it is in the app's window, sized 16:9 like the stream. Once
    /// AVKit takes the layer to the PiP window, its geometry is AVKit's: this view leaves it alone.
    final class PiPSourceView: NSView {
        private let pipLayer: CALayer

        init(pipLayer: CALayer) {
            self.pipLayer = pipLayer
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(pipLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // never takes the mouse

        override func layout() {
            super.layout()
            guard pipLayer.superlayer === layer, bounds.width > 0, bounds.height > 0,
                  pipLayer.value(forKey: PictureInPicture.panelSizedKey) as? Bool != true else { return }
            let r = MetalRenderer.place(source: (16, 9), target: (Int(bounds.width), Int(bounds.height)), scaling: .fit)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pipLayer.frame = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
            CATransaction.commit()
        }
    }

    final class LayerHostView: NSView {
        weak var input: DesktopInput?
        var onActivity: () -> Void = {}
        private let gesture = DeliberateMouseMove()

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
            window?.makeFirstResponder(self)
        }

        override func layout() {
            super.layout()
            let scale = window?.backingScaleFactor ?? 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayers?.forEach { sub in
                sub.frame = bounds
                sub.contentsScale = scale
                // Metal draws at the screen's real pixel size, so upscaling targets every pixel.
                if let metal = sub as? CAMetalLayer {
                    metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                }
            }
            CATransaction.commit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        // MARK: Keyboard and mouse

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
            if event.keyCode == 53, input?.keyboardMouseActive != true { return onActivity() } // Esc
            if event.isARepeat, input?.keyboardMouseActive == true { return }
            if input?.key(event.keyCode, down: true) != true { super.keyDown(with: event) }
        }

        override func keyUp(with event: NSEvent) {
            if input?.key(event.keyCode, down: false) != true { super.keyUp(with: event) }
        }

        override func flagsChanged(with event: NSEvent) {
            input?.shiftChanged(event.modifierFlags.contains(.shift))
            super.flagsChanged(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            if input?.keyboardMouseActive == true {
                input?.mouseMoved(dx: event.deltaX, dy: event.deltaY)
            } else if input?.trackpadTouching != true,
                      gesture.add(dx: event.deltaX, dy: event.deltaY, at: event.timestamp) {
                onActivity()
            }
        }
        override func mouseDragged(with event: NSEvent) { input?.mouseMoved(dx: event.deltaX, dy: event.deltaY) }
        override func rightMouseDragged(with event: NSEvent) { input?.mouseMoved(dx: event.deltaX, dy: event.deltaY) }
        override func mouseDown(with event: NSEvent) { input?.mouseButton(left: true, down: true) }
        override func mouseUp(with event: NSEvent) { input?.mouseButton(left: true, down: false) }
        override func rightMouseDown(with event: NSEvent) { input?.mouseButton(left: false, down: true) }
        override func rightMouseUp(with event: NSEvent) { input?.mouseButton(left: false, down: false) }

        // MARK: Trackpad as touchpad

        override func touchesBegan(with event: NSEvent) { updateTouch(event) }
        override func touchesMoved(with event: NSEvent) { updateTouch(event) }
        override func touchesEnded(with event: NSEvent) { updateTouch(event) }
        override func touchesCancelled(with event: NSEvent) { input?.trackpadTouch(nil) }

        private func updateTouch(_ event: NSEvent) {
            let finger = event.touches(matching: .touching, in: self).first
            input?.trackpadTouch(finger?.normalizedPosition)
        }
    }
}

struct StreamView: View {
    @ObservedObject var session: StreamSession
    @Binding var showOverlay: Bool
    var overlayFields: Set<String> = OverlayField.defaults
    var overlayAtBottom = false
    var askingToLeave = false
    /// The in-game menu while open: highlighted line and the lines.
    var quickMenu: (selection: Int, items: [QuickMenuItem])?
    var onQuickMenu: (Int) -> Void = { _ in }
    var onCloseQuickMenu: () -> Void = {}
    /// Asks before leaving a running game.
    var onLeave: () -> Void = {}
    /// Answer to the leave question: false = just leave, true = leave and rest, nil = keep playing.
    var onAnswer: (Bool?) -> Void = { _ in }
    /// Leaves straight away (connecting, reconnecting, ended).
    var onClose: () -> Void
    @State private var pin = ""
    @State private var controlsVisible = false
    @State private var hoveringControls = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            VideoLayerView(pipeline: session.video, input: session.desktop, pipLayer: session.pip?.layer,
                           onActivity: revealControls)
                .ignoresSafeArea()

            switch session.phase {
            case .connecting:
                statusCard {
                    ProgressView().controlSize(.large)
                    Text(session.viaInternet ? "Conectando a \(session.console.nickname) pela internet…"
                                             : "Conectando a \(session.console.nickname)…").font(.title3)
                    Text(session.log.last ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Button("Cancelar", action: onClose).keyboardShortcut(.cancelAction)
                }
            case .reconnecting(let attempt, let reason):
                statusCard {
                    ProgressView().controlSize(.large)
                    Text("Reconectando (\(attempt) de \(StreamSession.maxReconnects))…").font(.title3)
                    Text(reason).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Desistir", action: onClose)
                }
            case .ended(let reason):
                statusCard {
                    Image(systemName: reason == nil ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.largeTitle)
                    Text(reason == nil ? "Sessão encerrada" : "A conexão caiu").font(.title3)
                    if let reason { Text(reason).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    Button("Voltar", action: onClose).keyboardShortcut(.defaultAction)
                }
            case .streaming where session.kind != .full:
                statusCard {
                    Image(systemName: session.kind == .voiceOnly ? "waveform" : "gamecontroller").font(.largeTitle)
                    Text(session.kind == .voiceOnly ? "No chat de voz de \(session.console.nickname)"
                                                    : "Conectado como controle a \(session.console.nickname)")
                        .font(.title3)
                    Text(session.kind == .voiceOnly
                         ? "Sem vídeo: só o áudio do console e o seu microfone."
                         : "Sem vídeo nem áudio. O controle, o teclado (⌘K) e o trackpad comandam o console.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if session.kind == .voiceOnly {
                        Button(session.microphoneOn ? "Desligar o microfone" : "Ligar o microfone") { session.toggleMicrophone() }
                    }
                    Button("Sair", action: onClose).keyboardShortcut(.cancelAction)
                }
            case .streaming:
                VStack(alignment: .leading, spacing: 8) {
                    if showOverlay && overlayAtBottom { Spacer(minLength: 0) }
                    if showOverlay {
                        DiagnosticsOverlay(stats: session.stats, fields: overlayFields)
                    }
                    if let notice = session.notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.callout)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 30) // clear the hidden title bar's traffic lights
                .padding(.bottom, overlayAtBottom ? 12 : 0)
                .frame(maxHeight: overlayAtBottom ? .infinity : nil, alignment: overlayAtBottom ? .bottom : .top)
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if session.comparingInterpolation, session.phase == .streaming {
                ZStack {
                    Rectangle().fill(.white.opacity(0.6)).frame(width: 2)
                    HStack {
                        compareLabel("Com interpolação")
                        Spacer()
                        compareLabel("Sem interpolação")
                    }
                    .padding(.horizontal, 16)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 90)
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: controlsVisible) { _, visible in
            // The pointer goes away with the bar, and comes back with the next mouse movement.
            if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        .overlay(alignment: .bottom) {
            if controlsVisible, session.phase == .streaming {
                HStack(spacing: 14) {
                    Button(action: onLeave) {
                        Label("Voltar ao menu", systemImage: "chevron.backward")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Text("⌘Esc · PS + ○ no controle")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 28)
                .onHover { inside in
                    hoveringControls = inside
                    if !inside { revealControls() } // restart the hide timer when the pointer leaves
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .overlay {
            if askingToLeave {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 14) {
                        Text("Sair do jogo?").font(.title2.bold())
                        Text("O jogo continua aberto no \(session.console.ps5 ? "PS5" : "PS4") se você só sair.")
                            .font(.callout).foregroundStyle(.secondary)
                        VStack(spacing: 8) {
                            leaveButton("Sair", glyph: "✕") { onAnswer(false) }
                                .keyboardShortcut(.defaultAction)
                            leaveButton("Sair e pôr o \(session.console.ps5 ? "PS5" : "PS4") em repouso", glyph: "△") { onAnswer(true) }
                            leaveButton("Continuar jogando", glyph: "○") { onAnswer(nil) }
                                .keyboardShortcut(.cancelAction)
                        }
                        Text("Pelo controle: ✕ sai · △ sai e põe em repouso · ○ continua")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(28)
                    .frame(width: 420)
                    .background(StreamPanel.fill, in: RoundedRectangle(cornerRadius: 18))
                    .environment(\.colorScheme, .dark)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: askingToLeave)
        .overlay(alignment: .top) {
            if session.consoleKeyboard != nil, session.phase == .streaming {
                ConsoleKeyboardBar(session: session)
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: session.consoleKeyboard == nil)
        .overlay {
            if let quickMenu {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                        .onTapGesture(perform: onCloseQuickMenu)
                    QuickMenuView(title: "Menu rápido", items: quickMenu.items, selection: quickMenu.selection,
                                  onSelect: onQuickMenu)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: quickMenu?.selection)
        .sheet(isPresented: Binding(get: { session.pinRequest != nil }, set: { if !$0 { session.pinRequest = nil } })) {
            VStack(spacing: 12) {
                Text(session.pinRequest == true ? "PIN incorreto, tente de novo" : "O console pediu o PIN de login")
                    .font(.headline)
                SecureField("PIN", text: $pin).frame(width: 160)
                Button("Enviar") { session.submitPin(pin); pin = "" }.keyboardShortcut(.defaultAction)
            }
            .padding(24)
        }
    }

    private func compareLabel(_ text: String) -> some View {
        Text(text).font(.callout.bold())
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
            .foregroundStyle(.white)
    }

    private func leaveButton(_ title: String, glyph: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(glyph).font(.headline.monospaced()).frame(width: 22)
                Text(title)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .controlSize(.large)
    }

    /// Shows the bottom bar and hides it again after 2.5 s without activity (not while hovered).
    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, !hoveringControls else { return }
            controlsVisible = false
        }
    }

    private func statusCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 12, content: content)
            .padding(28)
            .frame(maxWidth: 420)
            .background(StreamPanel.fill, in: RoundedRectangle(cornerRadius: 16))
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Tells a deliberate mouse movement from a bump: the pointer has to travel more than
/// 60 points within half a second before the on-screen controls appear.
final class DeliberateMouseMove {
    static let distance: CGFloat = 60
    static let window: TimeInterval = 0.5
    private var samples: [(time: TimeInterval, length: CGFloat)] = []

    /// Returns true when the movement so far counts as deliberate (and starts counting afresh).
    func add(dx: CGFloat, dy: CGFloat, at time: TimeInterval) -> Bool {
        samples.append((time, (dx * dx + dy * dy).squareRoot()))
        samples.removeAll { time - $0.time > Self.window }
        guard samples.reduce(0, { $0 + $1.length }) > Self.distance else { return false }
        samples.removeAll()
        return true
    }
}

/// Shown while the PS5 has its on-screen keyboard open: type on the Mac instead.
/// Return sends, Esc cancels; the console's own keyboard keeps working too.
struct ConsoleKeyboardBar: View {
    @ObservedObject var session: StreamSession
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard")
            TextField("Digite aqui para o PS5", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .frame(width: 420)
                .onSubmit { session.setKeyboardText(text); session.finishKeyboard(accept: true) }
                .onExitCommand { session.finishKeyboard(accept: false) }
            Text("↩ envia · esc cancela").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(StreamPanel.fill, in: Capsule())
        .environment(\.colorScheme, .dark)
        .onAppear {
            text = session.consoleKeyboard ?? ""
            focused = true
        }
        .onChange(of: text) { _, new in session.setKeyboardText(new) }
        // Text typed with the controller on the console's own keyboard shows up here too.
        .onChange(of: session.consoleKeyboard) { _, new in if let new, new != text { text = new } }
    }
}
