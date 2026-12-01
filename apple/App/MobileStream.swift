import AVKit
import CoreMedia
import SwiftUI
import UIKit

/// Hosts the video layer (no SwiftUI redraws in the video path). On iPhone and iPad the screen
/// is the DualSense touchpad: one finger moves on it, a quick tap clicks it.
struct MobileVideoView: UIViewRepresentable {
    let session: StreamSession

    /// The PiP layer gets a view of its own under the video: AVKit sizes it itself, and the
    /// video view stretches every sublayer to the screen.
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        if let pip = session.pip?.layer {
            let source = PiPSourceView(pipLayer: pip)
            source.frame = container.bounds
            source.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            source.isUserInteractionEnabled = false
            container.addSubview(source)
        }
        let v = VideoHost()
        v.backgroundColor = .black
        v.input = session.desktop
        #if os(tvOS)
        let settings = session.currentSettings
        v.displayMode = (hdr: settings.hdr && settings.hevc, fps: settings.fps)
        #endif
        #if os(iOS)
        v.isMultipleTouchEnabled = false
        #endif
        v.layer.addSublayer(session.video.layer)
        v.frame = container.bounds
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(v)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    final class PiPSourceView: UIView {
        private let pipLayer: CALayer

        init(pipLayer: CALayer) {
            self.pipLayer = pipLayer
            super.init(frame: .zero)
            layer.addSublayer(pipLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard pipLayer.superlayer === layer, bounds.width > 0, bounds.height > 0 else { return }
            let r = MetalRenderer.place(source: (16, 9), target: (Int(bounds.width), Int(bounds.height)), scaling: .fit)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pipLayer.frame = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
            CATransaction.commit()
        }
    }

    final class VideoHost: UIView {
        weak var input: DesktopInput?
        private var touchStart: (time: TimeInterval, point: CGPoint)?

        #if os(tvOS)
        /// Apple TV: asks the TV to switch to HDR10 and to the stream's frame rate while the video
        /// shows (when "Match Content" is on in the Apple TV's settings), and back afterwards.
        var displayMode: (hdr: Bool, fps: Int)?
        private weak var criteriaWindow: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window, let mode = displayMode {
                window.avDisplayManager.preferredDisplayCriteria = Self.criteria(hdr: mode.hdr, fps: mode.fps)
                criteriaWindow = window
            } else {
                criteriaWindow?.avDisplayManager.preferredDisplayCriteria = nil
                criteriaWindow = nil
            }
        }

        /// A description of the stream as the TV should expect it: HEVC, BT.2020 PQ for HDR.
        static func criteria(hdr: Bool, fps: Int) -> AVDisplayCriteria? {
            var ext: [CFString: Any] = [:]
            if hdr {
                ext[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
                ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
                ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
            } else {
                ext[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
                ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
                ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
            }
            var desc: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: hdr ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                           width: 1920, height: 1080, extensions: ext as CFDictionary, formatDescriptionOut: &desc)
            return desc.map { AVDisplayCriteria(refreshRate: Float(fps), formatDescription: $0) }
        }
        #endif

        override func layoutSubviews() {
            super.layoutSubviews()
            let scale = window?.screen.scale ?? 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers?.forEach { sub in
                sub.frame = bounds
                sub.contentsScale = scale
                if let metal = sub as? CAMetalLayer {
                    metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                }
            }
            CATransaction.commit()
        }

        private func normalized(_ touch: UITouch) -> CGPoint {
            let p = touch.location(in: self)
            // DesktopInput takes the trackpad's convention: origin bottom-left.
            return CGPoint(x: p.x / max(bounds.width, 1), y: 1 - p.y / max(bounds.height, 1))
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            touchStart = (t.timestamp, t.location(in: self))
            input?.trackpadTouch(normalized(t))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = touches.first else { return }
            input?.trackpadTouch(normalized(t))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            input?.trackpadTouch(nil)
            guard let t = touches.first, let start = touchStart else { return }
            let moved = hypot(t.location(in: self).x - start.point.x, t.location(in: self).y - start.point.y)
            if t.timestamp - start.time < 0.2, moved < 12 {
                input?.mouseButton(left: true, down: true) // quick tap = touchpad click
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.input?.mouseButton(left: true, down: false)
                }
            }
            touchStart = nil
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            input?.trackpadTouch(nil)
            touchStart = nil
        }
    }
}

struct MobileStreamView: View {
    @ObservedObject var session: StreamSession
    @EnvironmentObject var model: MobileModel
    @EnvironmentObject var store: Store

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            MobileVideoView(session: session).ignoresSafeArea()

            switch session.phase {
            case .connecting:
                card {
                    ProgressView()
                    Text("Conectando a \(session.console.nickname)…").font(.title3)
                    Text(session.log.last ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Button("Cancelar") { model.endSession() }
                }
            case .reconnecting(let attempt, let reason):
                card {
                    ProgressView()
                    Text("Reconectando (\(attempt) de \(StreamSession.maxReconnects))…").font(.title3)
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                    Button("Desistir") { model.endSession() }
                }
            case .ended(let reason):
                card {
                    Text(reason == nil ? "Sessão encerrada" : "A conexão caiu").font(.title3)
                    if let reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
                    Button("Voltar") { model.endSession() }
                }
            case .streaming where session.kind != .full:
                card {
                    Image(systemName: session.kind == .voiceOnly ? "waveform" : "gamecontroller").font(.largeTitle)
                    Text(session.kind == .voiceOnly ? "No chat de voz" : "Conectado como controle").font(.title3)
                    Button("Sair") { model.endSession() }
                }
            case .streaming:
                VStack(alignment: .leading, spacing: 8) {
                    if store.settings.showOverlay { DiagnosticsOverlay(stats: session.stats) }
                    if let notice = session.notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.callout)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                }
                .padding(12)
                .allowsHitTesting(false)
            }
        }
        #if os(iOS)
        .overlay(alignment: .topTrailing) {
            if session.phase == .streaming {
                Menu {
                    Button("Menu rápido") { model.toggleQuickMenu() }
                    Button("Sair do jogo…") { model.requestLeave() }
                } label: {
                    Image(systemName: "ellipsis.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.35))
                        .padding(14)
                }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
        .overlay {
            if model.askingToLeave {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Text("Sair do jogo?").font(.title2.bold())
                        Button("✕  Sair") { model.leave(rest: false) }
                        Button("△  Sair e pôr em repouso") { model.leave(rest: true) }
                        Button("○  Continuar jogando") { model.cancelLeave() }
                    }
                    .padding(24)
                    .background(StreamPanel.fill, in: RoundedRectangle(cornerRadius: 18))
                    .environment(\.colorScheme, .dark)
                }
            }
        }
        .overlay {
            if let selection = model.quickMenuSelection {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { model.closeQuickMenu() }
                    QuickMenuView(title: "Menu rápido", items: model.quickMenuItems(), selection: selection) {
                        model.runQuickMenuItem($0)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 12, content: content)
            .padding(24)
            .frame(maxWidth: 420)
            .background(StreamPanel.fill, in: RoundedRectangle(cornerRadius: 16))
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
