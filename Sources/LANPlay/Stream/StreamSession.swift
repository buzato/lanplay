#if os(macOS)
import AppKit
import CoreWLAN
#endif
import Foundation
import CChiaki

/// Receives the C callbacks. Lives on libchiaki's threads, so it only touches
/// thread-safe objects and hops to the main queue for UI state.
private final class CallbackSink: @unchecked Sendable {
    let video: VideoPipeline
    let audio: AudioOutput
    let haptics = HapticsOutput()
    /// Haptics signal turned into rumble levels, for when it cannot reach the actuators (Bluetooth).
    var onSignalRumble: ((Float, Float) -> Void)?
    var onEvent: ((Int32, Int32, Int32, String?) -> Void)?
    var onLog: ((Int32, String) -> Void)?
    var onTriggers: ((TriggerEffect, TriggerEffect) -> Void)?
    /// Also gets the audio, when clips are on (set before the session starts).
    var clips: ClipRecorder?
    var audioChannels = 2
    var audioRate = 48_000.0

    private let lock = NSLock()
    private var framesLost = 0
    private var framesRecovered = 0

    init(video: VideoPipeline, audio: AudioOutput) {
        self.video = video
        self.audio = audio
    }

    func noteFrame(lost: Int32, recovered: Bool) {
        guard lost > 0 || recovered else { return }
        lock.lock()
        framesLost += Int(lost)
        if recovered { framesRecovered += 1 }
        lock.unlock()
    }

    func takeLoss() -> (lost: Int, recovered: Int) {
        lock.lock(); defer { lock.unlock() }
        let r = (framesLost, framesRecovered)
        framesLost = 0
        framesRecovered = 0
        return r
    }
}

private func sink(_ ctx: UnsafeMutableRawPointer?) -> CallbackSink {
    Unmanaged<CallbackSink>.fromOpaque(ctx!).takeUnretainedValue()
}

private let callbacks = LPCallbacks(
    on_video: { ctx, buf, size, lost, recovered in
        let s = sink(ctx)
        s.noteFrame(lost: lost, recovered: recovered)
        guard let buf, size > 0 else { return }
        s.video.submit(Data(bytes: buf, count: size)) // copy and return: never block the socket thread
    },
    on_audio_format: { ctx, channels, rate in
        let s = sink(ctx)
        s.audioChannels = Int(channels)
        s.audioRate = Double(rate)
        s.audio.configure(channels: Int(channels), rate: Double(rate))
    },
    on_audio: { ctx, pcm, frames in
        guard let pcm else { return }
        let s = sink(ctx)
        s.audio.push(pcm, frames: frames)
        s.clips?.pushAudio(pcm, frames: frames, channels: s.audioChannels, rate: s.audioRate)
    },
    on_event: { ctx, type, a, b, text in
        let s = sink(ctx)
        let str = text.map { String(cString: $0) }
        s.onEvent?(type, a, b, str)
    },
    on_log: { ctx, level, msg in
        guard let msg else { return }
        sink(ctx).onLog?(level, String(cString: msg))
    },
    on_trigger_effects: { ctx, modeLeft, left, modeRight, right in
        guard let left, let right else { return }
        let l = TriggerEffect.decode(mode: modeLeft, data: Array(UnsafeBufferPointer(start: left, count: 10)))
        let r = TriggerEffect.decode(mode: modeRight, data: Array(UnsafeBufferPointer(start: right, count: 10)))
        sink(ctx).onTriggers?(l, r)
    },
    on_haptics: { ctx, pcm, frames in
        guard let pcm else { return }
        let s = sink(ctx)
        if case .active = s.haptics.status {
            s.haptics.push(pcm, frames: frames)
        } else {
            let levels = HapticsOutput.rumbleLevels(pcm, frames: frames)
            s.onSignalRumble?(levels.left, levels.right)
        }
    }
)

struct StreamStats: Equatable {
    var fps = 0
    var bitrateMbps = 0.0
    var rttMs = 0.0
    var packetLossPct = 0.0
    var framesLost = 0           // per second
    var framesRecovered = 0      // per second
    var totalFramesLost = 0
    var kernelDrops = 0          // UDP datagrams the kernel dropped since the stream started (system-wide)
    var decoderResets = 0
    var decodeQueue = 0
    var audioBufferMs = 0.0
    var awdlUp = false
    var wifiRSSI: Int?
    var wifiNoise: Int?
    var wifiChannel: String?
    var profile = ""
    var dynamicRange = "—"
    var renderPath = "—"
    var spatialAudio = false
    var haptics = "—"
    var inputMode = "controle"
    var microphone = false
    var network = "local"
    var gameFps = 0              // frames that changed the picture (estimate of the game's own rate)
    var battery: String?         // controller charge, when it reports one
    var batteryLow = false
    var scaling = VideoScaling.fit
    var interpolation: String?   // nil when off
    var pacing = PacingStats()
}

@MainActor
final class StreamSession: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case streaming
        case reconnecting(attempt: Int, reason: String)
        case ended(String?)
    }

    /// How many times a dropped session is retried before giving up.
    nonisolated static let maxReconnects = 3

    @Published private(set) var phase: Phase = .connecting {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    /// The app model follows the session from here (Discord, lanplay://repouso).
    var onPhaseChange: ((Phase) -> Void)?
    @Published private(set) var stats = StreamStats()
    @Published var pinRequest: Bool?    // non-nil while the console asks for the login PIN
    @Published private(set) var log: [String] = []
    /// Something the user should know but that does not stop the session (e.g. resolution fallback).
    @Published private(set) var notice: String?
    @Published private(set) var hapticsStatus: HapticsOutput.Status = .off

    let console: Console
    let video: VideoPipeline
    let gamepad: Gamepad
    let desktop = DesktopInput()
    @Published private(set) var keyboardMouse = false
    @Published private(set) var microphoneOn = false
    /// One snapshot per second, for exporting after the session.
    private(set) var history: [(time: Date, stats: StreamStats)] = []
    private let microphone = MicrophoneInput()

    private var settings: StreamSettings
    private let audio: AudioOutput
    private let sink: CallbackSink
    /// The last 30 s, when clips are on.
    let clips: ClipRecorder?
    /// Picture in Picture, when the Mac supports it.
    let pip: PictureInPicture? = PictureInPicture.isSupported ? PictureInPicture() : nil
    @Published private(set) var pipActive = false
    @Published private(set) var savingClip = false
    private var handle: OpaquePointer?
    private var timer: Timer?
    private var dropsAtStart: UInt64 = 0
    private var reconnects = 0
    private var streamedThisAttempt = false
    private var userStopped = false
    private var secondsWithoutFrames = 0
    private var pendingRestart: Task<Void, Never>?
    private var warnedBattery = false

    /// True while the screen is split: interpolated on the left, plain on the right.
    @Published private(set) var comparingInterpolation = false

    /// Text of the console's on-screen keyboard while it is open (search, chat, names); nil when closed.
    @Published private(set) var consoleKeyboard: String?

    /// Typing on the Mac replaces the keyboard's text on the console.
    func setKeyboardText(_ text: String) {
        guard consoleKeyboard != nil, text != consoleKeyboard, let handle else { return }
        consoleKeyboard = text
        lp_session_keyboard_set_text(handle, text)
    }

    /// Return (send) or Esc (cancel); the console closes its keyboard either way.
    func finishKeyboard(accept: Bool) {
        guard let handle else { return }
        if accept { lp_session_keyboard_accept(handle) } else { lp_session_keyboard_reject(handle) }
        consoleKeyboard = nil
    }

    /// Current interpolation mode, or nil when it cannot run in this session.
    var interpolationMode: FrameInterpolation.Mode? { video.output.interpolationMode }

    /// Interpolation off → on → split-screen comparison → off, live.
    func cycleInterpolation() {
        guard let mode = video.output.cycleInterpolation() else {
            show(notice: video.output.takeInterpolationStatus().map { "Interpolação \($0)" }
                 ?? "Interpolação indisponível: precisa de 60 fps, macOS 26 e um renderizador Metal.")
            return
        }
        comparingInterpolation = mode == .compare
        let text = switch mode {
        case .off: "Interpolação desligada"
        case .on: "Interpolação ligada (age em todo quadro repetido; precisa do HDR desligado)"
        case .compare: "Comparando: esquerda com interpolação, direita sem"
        }
        show(notice: text)
    }

    /// Vertical sync on or off, to compare latency live (Chegada→tela in the panel).
    func toggleVsync() {
        video.output.vsync.toggle()
        let smooth = interpolationMode.map { $0 != .off } ?? false || settings.pacing == .smooth
        show(notice: video.output.vsync ? "Sincronia vertical ligada (fica salvo)"
             : "Sincronia vertical desligada: menor latência, a imagem pode rasgar (fica salvo)"
               + (smooth ? " (sem efeito com interpolação ou ritmo suave)" : ""))
    }

    /// Picture in Picture on or off.
    func togglePictureInPicture() {
        guard let pip else { return show(notice: "Picture in Picture não está disponível neste Mac.") }
        pip.toggle()
    }

    /// Writes the last 30 s to ~/Movies/LANPlay.
    func saveClip() {
        guard let clips else {
            return show(notice: "Ligue \"Guardar os últimos segundos para clipes\" nas configurações (vale na próxima conexão).")
        }
        guard !savingClip else { return }
        savingClip = true
        show(notice: "Salvando clipe…")
        let url = ClipRecorder.defaultURL(console: console.nickname)
        let toPhotos = settings.clipsToPhotos
        Task.detached {
            let result = Result { try clips.save(to: url) }
            let photos = (try? result.get()) != nil && toPhotos ? await ClipRecorder.addToPhotos(url) : nil
            await MainActor.run {
                self.savingClip = false
                switch result {
                case .success(let seconds):
                    let place = switch photos {
                    case true?: "nas Fotos e em \(ClipRecorder.folderName)"
                    case false?: "em \(ClipRecorder.folderName) (as Fotos não deixaram)"
                    case nil: "em \(ClipRecorder.folderName)"
                    }
                    self.show(notice: "Clipe de \(Int(seconds.rounded())) s salvo \(place)")
                    SessionLog.shared.write("Clipe salvo: \(url.path)")
                case .failure(let error):
                    SessionLog.shared.write("Clipe falhou: \(error.localizedDescription)")
                    self.show(notice: error.localizedDescription)
                }
            }
        }
    }

    /// Sharpness steps for the quick menu: off, 25, 50, 75, 100 %.
    func cycleSharpness() {
        let steps: [Float] = [0, 0.25, 0.5, 0.75, 1]
        let next = steps.first { $0 > video.output.sharpness + 0.01 } ?? 0
        video.output.sharpness = next
        show(notice: next == 0 ? "Nitidez desligada" : "Nitidez \(Int(next * 100)) %")
    }

    /// HDR brightness steps for the quick menu.
    func cycleHDRBrightness() {
        let steps: [Float] = [0.75, 1, 1.25, 1.5, 2]
        let next = steps.first { $0 > video.output.hdrBrightness + 0.01 } ?? steps[0]
        video.output.hdrBrightness = next
        show(notice: "Brilho do HDR \(Int(next * 100)) %")
    }

    /// Changes how the picture fills the window, live.
    func setScaling(_ scaling: VideoScaling) {
        video.scaling = scaling
        stats.scaling = scaling
        show(notice: "Ajuste da imagem: \(scaling.label)")
    }

    /// Internet play: how to get a fresh PSN access token, and the console's PSN device id.
    struct Internet {
        var token: @MainActor () async throws -> String
        var duid: Data
    }
    let internet: Internet?
    var viaInternet: Bool { internet != nil }

    /// Full game, or a session without video: the Mac as an extra controller, or voice chat only.
    enum Kind: Equatable {
        case full, controllerOnly, voiceOnly
        /// What libchiaki is told to drop: 2 = video, 3 = video and audio.
        var disableAV: Int32 { switch self { case .full: 0; case .controllerOnly: 3; case .voiceOnly: 2 } }
    }
    let kind: Kind

    /// The game running when the session started (from the LAN search), and whether its profile is in use.
    let game: String?
    let gameProfileApplied: Bool

    /// The settings as they are now, live changes included (picture fit, interpolation), for saving.
    var currentSettings: StreamSettings {
        var s = settings
        s.scaling = video.scaling
        s.sharpness = video.output.sharpness
        s.hdrBrightness = video.output.hdrBrightness
        s.vsync = video.output.vsync
        if let mode = interpolationMode { s.interpolation = mode != .off }
        return s
    }

    init(console: Console, settings: StreamSettings, gamepad: Gamepad, internet: Internet? = nil,
         game: String? = nil, gameProfileApplied: Bool = false, kind: Kind = .full) {
        self.kind = kind
        self.game = game
        self.gameProfileApplied = gameProfileApplied
        self.internet = internet
        self.console = console
        self.gamepad = gamepad
        self.settings = settings
        // The PS4 only streams H.264, whatever was asked for.
        let hevc = settings.hevc && console.ps5
        video = VideoPipeline(hevc: hevc, hdr: hevc && settings.hdr, mode: settings.renderer,
                              pacing: settings.pacing, fps: settings.fps, interpolate: settings.interpolation)
        video.scaling = settings.scaling
        video.output.sharpness = settings.sharpness
        if !settings.vsync { video.output.vsync = false } // the layer starts synced
        video.output.hdrBrightness = settings.hdrBrightness
        audio = AudioOutput(spatial: settings.spatialAudio, bufferMs: settings.audioBufferMs)
        sink = CallbackSink(video: video, audio: audio)
        clips = settings.clipBuffer ? ClipRecorder(seconds: Double(settings.clipSeconds)) : nil
        if let clips {
            let video = self.video
            video.setTap("clips") { sample, format, key in clips.pushVideo(sample, format: format, keyframe: key) }
            sink.clips = clips
            clips.requestKeyframe = { [weak self] in
                DispatchQueue.main.async { if let h = self?.handle { lp_session_request_idr(h) } }
            }
        }
        if let pip {
            let tap = pip.sampleTap
            video.setTap("pip") { sample, _, keyframe in tap(sample, keyframe) }
            pip.onChange = { [weak self] active in self?.pipActive = active }
            pip.requestKeyframe = { [weak self] in if let h = self?.handle { lp_session_request_idr(h) } }
            pip.onNotice = { [weak self] text in self?.show(notice: text) }
        }
        start()
    }

    private func start() {
        streamedThisAttempt = false
        secondsWithoutFrames = 0
        sink.onEvent = { [weak self] type, a, b, text in
            DispatchQueue.main.async { self?.handle(event: type, a: a, b: b, text: text) }
        }
        sink.onLog = { [weak self] _, msg in
            SessionLog.shared.write(msg)
            DispatchQueue.main.async {
                guard let self else { return }
                self.log.append(msg)
                if self.log.count > 200 { self.log.removeFirst(self.log.count - 200) }
            }
        }
        video.requestKeyframe = { [weak self] in
            DispatchQueue.main.async { if let h = self?.handle { lp_session_request_idr(h) } }
        }
        sink.onTriggers = { [weak self] left, right in
            DispatchQueue.main.async { self?.gamepad.setTriggerEffects(left: left, right: right) }
        }
        sink.onSignalRumble = { [weak self] l, r in
            DispatchQueue.main.async { self?.gamepad.signalRumble(left: l, right: r) }
        }
        if settings.usbHaptics {
            hapticsStatus = sink.haptics.start()
            SessionLog.shared.write("Vibração fina: \(hapticsStatus)")
        } else {
            hapticsStatus = .off
        }
        gamepad.motionEnabled = true
        desktop.mouseSensitivity = settings.mouseSensitivity
        desktop.trackpadAsTouchpad = settings.trackpadTouchpad
        desktop.send = { [weak self] state in
            guard let self, let h = self.handle else { return }
            var s = state
            lp_session_set_controller(h, &s)
        }
        gamepad.onChange = { [weak self] state in self?.desktop.gamepadChanged(state) }

        var cfg = LPConnectConfig()
        cfg.ps5 = console.ps5
        cfg.resolution = Int32(settings.resolution.rawValue)
        cfg.fps = Int32(settings.fps)
        cfg.bitrate_kbps = Int32(settings.bitrateKbps)
        let codec = !settings.hevc ? LP_CODEC_H264 : (settings.hdr && console.ps5 ? LP_CODEC_H265_HDR : LP_CODEC_H265)
        cfg.codec = Int32(codec.rawValue)
        cfg.packet_loss_max = 0.05
        cfg.disable_av = kind.disableAV
        _ = withUnsafeMutableBytes(of: &cfg.regist_key) { console.registKey.prefix(16).copyBytes(to: $0) }
        _ = withUnsafeMutableBytes(of: &cfg.morning) { console.rpKey.prefix(16).copyBytes(to: $0) }
        _ = withUnsafeMutableBytes(of: &cfg.psn_account_id) { console.accountID.prefix(8).copyBytes(to: $0) }

        if reconnects == 0 { dropsAtStart = lp_udp_fullsock_drops() }
        if let internet { _ = withUnsafeMutableBytes(of: &cfg.psn_duid) { internet.duid.prefix(32).copyBytes(to: $0) } }
        SessionLog.shared.write("Conectando a \(internet != nil ? "\(console.nickname) pela internet (PSN)" : console.host): "
                                + "\(settings.resolution.label), \(settings.fps) fps, \(settings.bitrateKbps / 1000) Mbps, "
                                + "\(settings.hevc ? (settings.hdr ? "HEVC HDR" : "HEVC") : "H.264")")
        let ctx = Unmanaged.passRetained(sink).toOpaque()
        let host = console.host
        let internet = self.internet
        let config = cfg
        Task { [weak self] in
            func release() { Unmanaged<CallbackSink>.fromOpaque(ctx).release() }
            var token: String?
            if let internet {
                do { token = try await internet.token() } catch {
                    release()
                    self?.failed(error.localizedDescription)
                    return
                }
            }
            // Opening a PSN path takes seconds, so the native start never runs on the main thread.
            let (h, message) = await Task.detached { () -> (OpaquePointer?, String) in
                var cfg = config
                var err = [CChar](repeating: 0, count: 256)
                let h = host.withCString { hostPtr -> OpaquePointer? in
                    cfg.host = hostPtr
                    guard let token else { return lp_session_start(&cfg, callbacks, ctx, &err, err.count) }
                    return token.withCString { t in
                        cfg.psn_token = t
                        return lp_session_start(&cfg, callbacks, ctx, &err, err.count)
                    }
                }
                return (h, String(cString: err))
            }.value
            guard let self, !self.userStopped else {
                if let h { DispatchQueue.global().async { lp_session_free(h); release() } } else { release() }
                return
            }
            guard let h else {
                release()
                self.failed(message)
                return
            }
            self.handle = h
            self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshStats() }
            }
        }
    }

    private func handle(event type: Int32, a: Int32, b: Int32, text: String?) {
        switch UInt32(type) {
        case LP_EVENT_CONNECTED.rawValue:
            phase = .streaming
            if kind != .full {
                streamedThisAttempt = true // no frames to prove it, but it is up: retry if it drops
                if kind == .voiceOnly, !microphoneOn { toggleMicrophone() }
            }
        case LP_EVENT_QUIT.rawValue:
            if b != 0 {
                // 4 = CHIAKI_QUIT_REASON_SESSION_REQUEST_RP_IN_USE: the console still holds a session.
                failed(text ?? "Conexão encerrada", consoleBusy: a == 4)
            } else {
                phase = .ended(nil)
                teardown()
            }
        case LP_EVENT_RUMBLE.rawValue:
            gamepad.rumble(left: Int(a), right: Int(b))
        case LP_EVENT_LOGIN_PIN.rawValue:
            pinRequest = a != 0
        case LP_EVENT_KEYBOARD_OPEN.rawValue:
            consoleKeyboard = consoleKeyboard ?? ""
        case LP_EVENT_KEYBOARD_TEXT.rawValue:
            consoleKeyboard = text ?? ""
        case LP_EVENT_KEYBOARD_CLOSED.rawValue:
            consoleKeyboard = nil
        case LP_EVENT_LED_COLOR.rawValue:
            gamepad.consoleLightChanged(red: UInt8((a >> 16) & 0xFF), green: UInt8((a >> 8) & 0xFF), blue: UInt8(a & 0xFF))
        default:
            break
        }
    }

    enum Recovery: Equatable {
        case retry(attempt: Int, delay: Duration)
        case giveUp
    }

    /// What to do when a session attempt dies.
    /// - The console says it is still busy with a session: retry after 2, 4, 8 s.
    /// - A session that had been streaming (or is already being retried): retry after 1, 2, 4 s.
    /// - Anything else (wrong keys, console off, never connected): give up and show the error.
    nonisolated static func recovery(streamed: Bool, reconnects: Int, consoleBusy: Bool = false) -> Recovery {
        // The PS5 takes a few seconds to release a session that just ended (ours or another app's).
        if consoleBusy, reconnects < maxReconnects {
            return .retry(attempt: reconnects + 1, delay: .seconds(2 << reconnects)) // 2, 4, 8 s
        }
        if streamed || reconnects > 0, reconnects < maxReconnects {
            return .retry(attempt: reconnects + 1, delay: .seconds(1 << reconnects))
        }
        return .giveUp
    }

    private func failed(_ reason: String, consoleBusy: Bool = false) {
        guard !userStopped else { return }
        SessionLog.shared.write("Falha: \(reason)\(consoleBusy ? " (console em uso)" : "")")
        switch Self.recovery(streamed: streamedThisAttempt, reconnects: reconnects, consoleBusy: consoleBusy) {
        case .retry(let attempt, let delay):
            reconnects = attempt
            restart(after: delay, attempt: attempt, reason: reason)
        case .giveUp:
            phase = .ended(reason)
            teardown()
        }
    }

    private func restart(after delay: Duration, attempt: Int?, reason: String) {
        if let attempt { phase = .reconnecting(attempt: attempt, reason: reason) }
        teardown { [weak self] in
            self?.pendingRestart = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !self.userStopped else { return }
                self.start()
            }
        }
    }

    /// The per-second history as CSV (one row per second, comma separated, dot decimals).
    func diagnosticsCSV() -> String {
        Self.csv(history)
    }

    nonisolated static func csv(_ rows: [(time: Date, stats: StreamStats)]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = ["hora,fps_stream,fps_jogo,bitrate_mbps,rtt_ms,perda_pct,quadros_perdidos,recuperados_fec,"
                     + "descartes_mac,irregular_pct,fila_video,resets,audio_ms,wifi_rssi,wifi_canal,awdl,imagem,render,perfil,"
                     + "chegada_tela_ms,chegada_tela_p95_ms,decodificacao_ms"]
        for (time, s) in rows {
            let fields: [String] = [
                iso.string(from: time), "\(s.fps)", "\(s.gameFps)", String(format: "%.2f", s.bitrateMbps),
                String(format: "%.2f", s.rttMs), String(format: "%.3f", s.packetLossPct), "\(s.framesLost)",
                "\(s.framesRecovered)", "\(s.kernelDrops)", String(format: "%.1f", s.pacing.irregularPct),
                "\(s.decodeQueue)", "\(s.decoderResets)", String(format: "%.0f", s.audioBufferMs),
                s.wifiRSSI.map(String.init) ?? "", s.wifiChannel ?? "", s.awdlUp ? "1" : "0",
                s.dynamicRange, s.renderPath, s.profile,
                s.pacing.latency.map { String(format: "%.1f", $0.avgMs) } ?? "",
                s.pacing.latency.map { String(format: "%.1f", $0.p95Ms) } ?? "",
                s.pacing.latency.map { String(format: "%.2f", $0.decodeMs) } ?? "",
            ]
            lines.append(fields.map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Saves the current frame to ~/Pictures/LANPlay (PNG, or HEIC when the game is in HDR).
    func captureScreenshot() {
        let output = video.output
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let message: String
            if let shot = output.snapshot(), let url = Screenshot.save(shot.image, hdr: shot.hdr, game: self?.console.nickname) {
                message = "Captura salva em Imagens/LANPlay/\(url.lastPathComponent)"
                SessionLog.shared.write("Captura: \(url.path)")
            } else {
                message = "A captura precisa do renderizador Metal."
            }
            DispatchQueue.main.async { self?.show(notice: message) }
        }
    }

    /// Shows a short message over the stream for a few seconds.
    func show(notice text: String) {
        notice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.notice == text { self?.notice = nil }
        }
    }

    /// Voice chat: sends the Mac's microphone to the console. Asks for permission the first time.
    func toggleMicrophone() {
        if microphoneOn {
            microphoneOn = false
            microphone.stop()
            if let h = handle { lp_session_set_microphone(h, false) }
            show(notice: "Microfone desligado")
            return
        }
        Task {
            guard await MicrophoneInput.requestAccess() else {
                show(notice: MicrophoneInput.Failure.denied.localizedDescription)
                return
            }
            guard let h = handle else { return }
            microphone.onPCM = { pcm, frames in lp_session_push_microphone(h, pcm, frames) }
            do {
                try microphone.start()
                lp_session_set_microphone(h, true)
                microphoneOn = true
                show(notice: "Microfone ligado")
            } catch {
                show(notice: error.localizedDescription)
            }
        }
    }

    /// Keyboard + mouse as controller. The mouse is captured (hidden, locked) while on.
    func setKeyboardMouse(_ on: Bool) {
        guard on != keyboardMouse else { return }
        keyboardMouse = on
        desktop.setKeyboardMouse(on)
        #if os(macOS)
        CGAssociateMouseAndMouseCursorPosition(on ? 0 : 1)
        if on { NSCursor.hide() } else { NSCursor.unhide() }
        #endif
    }

    /// Puts the console in rest mode; it closes the session itself once it goes to sleep.
    func sendConsoleToRest() {
        guard let h = handle else { return }
        SessionLog.shared.write("Pedindo repouso ao console")
        lp_session_goto_bed(h)
    }

    func submitPin(_ pin: String) {
        guard let h = handle else { return }
        pin.withCString { lp_session_set_pin(h, $0) }
        pinRequest = nil
    }

    func stop() {
        pip?.stop()
        userStopped = true
        pendingRestart?.cancel()
        if case .ended = phase {} else { phase = .ended(nil) }
        teardown()
    }

    /// Frees the native session off the main thread; `then` runs on the main thread once it is gone,
    /// so a new session never overlaps the old one (the console allows one at a time).
    private func teardown(then: (@MainActor () -> Void)? = nil) {
        timer?.invalidate()
        timer = nil
        gamepad.onChange = nil
        setKeyboardMouse(false)
        desktop.reset()
        // The native session is about to go: stop feeding it first.
        microphone.stop()
        microphone.onPCM = nil
        microphoneOn = false
        gamepad.motionEnabled = false
        gamepad.resetTriggers()
        gamepad.restoreLight()
        gamepad.stopRumble()
        sink.haptics.stop()
        guard let h = handle else {
            then?()
            return
        }
        handle = nil
        let sink = self.sink
        let audio = self.audio
        // Joining the session threads blocks, so do it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            lp_session_free(h)
            audio.stop()
            Unmanaged.passUnretained(sink).release()
            if let then { DispatchQueue.main.async { MainActor.assumeIsolated { then() } } }
        }
    }

    /// Every 5 s in the session log: arrival → screen over those seconds, with what affects it
    /// (pacing, renderer, full screen), so settings can be compared after playing.
    private func logLatency() {
        let last = history.suffix(5).map(\.stats)
        let lat = last.compactMap(\.pacing.latency)
        guard !lat.isEmpty, let s = last.last else { return }
        let avg = lat.map(\.avgMs).reduce(0, +) / Double(lat.count)
        let p95 = lat.map(\.p95Ms).max() ?? 0
        let skipped = last.map(\.pacing.skipped).reduce(0, +)
        var screen = "janela"
        #if os(macOS)
        if NSApp.windows.contains(where: { $0.styleMask.contains(.fullScreen) }) { screen = "tela cheia" }
        #endif
        SessionLog.shared.write(String(format: "Latência local: %.1f ms (p95 %.0f) · fila %d · %d pulados · %@ · %@ · %@ · vsync %@ · %d fps",
                                       avg, p95, s.decodeQueue, skipped, s.pacing.mode, s.renderPath, screen,
                                       video.output.vsync ? "sim" : "não", s.fps))
    }

    private func refreshStats() {
        guard let h = handle else { return }
        var raw = LPStats()
        lp_session_stats(h, &raw)
        let v = video.takeStats()
        let loss = sink.takeLoss()

        var s = stats
        s.fps = v.frames
        s.decoderResets = v.resets
        s.decodeQueue = v.queued
        s.dynamicRange = v.dynamicRange
        s.renderPath = v.path
        s.gameFps = v.changed
        s.pacing = v.pacing
        s.bitrateMbps = raw.bitrate_mbps
        s.rttMs = raw.rtt_ms
        let total = Double(raw.packets_received + raw.packets_lost)
        s.packetLossPct = total > 0 ? Double(raw.packets_lost) / total * 100 : 0
        s.framesLost = loss.lost
        s.framesRecovered = loss.recovered
        s.totalFramesLost += loss.lost
        let drops = lp_udp_fullsock_drops()
        s.kernelDrops = drops >= dropsAtStart ? Int(drops - dropsAtStart) : 0
        s.audioBufferMs = audio.bufferedMs
        s.spatialAudio = audio.isSpatialActive
        s.microphone = microphoneOn
        s.network = viaInternet ? "internet (PSN)" : "local"
        s.inputMode = keyboardMouse ? "teclado e mouse" : (gamepad.name == nil ? "trackpad" : "controle")
        s.haptics = switch hapticsStatus {
        case .active: "USB (fina)"
        case .needsFourChannels: "USB sem 4 canais"
        case .needsUSB: "Bluetooth (comum)"
        case .off: "comum"
        }
        s.awdlUp = lp_awdl_up()
        s.scaling = video.scaling
        s.interpolation = video.output.takeInterpolationStatus()
        let battery = gamepad.battery
        s.battery = battery?.label
        s.batteryLow = battery?.low ?? false
        if s.batteryLow, !warnedBattery {
            warnedBattery = true
            show(notice: "Bateria do controle em \(battery!.percent) %: ligue o cabo USB (também ativa a vibração fina).")
        }
        if battery?.charging == true { warnedBattery = false }
        #if os(macOS)
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() {
            s.wifiRSSI = wifi.rssiValue()
            s.wifiNoise = wifi.noiseMeasurement()
            if let ch = wifi.wlanChannel() {
                let band = switch ch.channelBand {
                case .band2GHz: "2,4 GHz"
                case .band5GHz: "5 GHz"
                case .band6GHz: "6 GHz"
                default: ""
                }
                s.wifiChannel = "\(ch.channelNumber) (\(band))"
            }
        } else {
            s.wifiRSSI = nil
            s.wifiNoise = nil
            s.wifiChannel = nil
        }
        #endif // iOS and tvOS do not tell apps the Wi-Fi signal
        s.profile = "\(raw.width)×\(raw.height) @ \(raw.fps) · \(raw.bitrate_kbps / 1000) Mbps"
        stats = s
        history.append((Date(), s))
        if history.count > 4 * 3600 { history.removeFirst(history.count - 4 * 3600) } // 4 h cap
        if history.count % 5 == 0 { logLatency() }

        // A live session always sends frames (repeats included), so none for 6 s means it froze.
        // (Not without video, where no frames is the point.)
        if phase == .streaming, kind == .full {
            if v.frames > 0 {
                streamedThisAttempt = true
                secondsWithoutFrames = 0
                reconnects = 0 // frames are flowing again: a later drop gets a fresh set of retries
            } else {
                secondsWithoutFrames += 1
                if secondsWithoutFrames >= 6 { failed("A imagem parou de chegar") }
            }
        }
    }
}
