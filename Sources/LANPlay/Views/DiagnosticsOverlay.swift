import SwiftUI

struct DiagnosticsOverlay: View {
    let stats: StreamStats
    /// What to show (Configurações → Painel); OverlayField.defaults when nothing was chosen.
    var fields: Set<String> = OverlayField.defaults
    @ObservedObject private var monitor = MacMonitor.shared
    private var mac: MacMonitor.Sample { monitor.sample }

    private var thermalLabel: String {
        switch mac.thermal {
        case .nominal: "normal"
        case .fair: "morno"
        case .serious: "quente"
        case .critical: "crítico"
        @unknown default: "?"
        }
    }

    @ViewBuilder private func field(_ key: String, _ label: String, _ value: String, _ tint: Color = .white) -> some View {
        if fields.contains(key) { metric(label, value, tint) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 18, lineSpacing: 6) {
                field("rede", "Rede", stats.network)
                field("perfil", "Perfil", stats.profile)
                field("imagem", "Imagem", stats.dynamicRange, stats.dynamicRange == "SDR" ? .white : .green)
                field("render", "Render", stats.renderPath, stats.renderPath.hasPrefix("MetalFX") ? .green : .white)
                field("fps", "FPS stream", "\(stats.fps)", color(stats.fps >= 55 ? .good : stats.fps >= 40 ? .warn : .bad))
                field("fpsJogo", "FPS jogo (est.)", "~\(stats.gameFps)")
                field("ritmo", "Ritmo", "\(stats.pacing.mode)\(stats.pacing.mode == "suave" ? " · \(stats.pacing.buffered) na fila" : "")")
                field("irregular", "Irregular", String(format: "%.0f %%", stats.pacing.irregularPct),
                       color(stats.pacing.irregularPct < 5 ? .good : stats.pacing.irregularPct < 15 ? .warn : .bad))
                field("bitrate", "Bitrate", String(format: "%.1f Mbps", stats.bitrateMbps))
                field("rtt", "RTT", String(format: "%.1f ms", stats.rttMs), color(stats.rttMs < 15 ? .good : stats.rttMs < 30 ? .warn : .bad))
                if let l = stats.pacing.latency {
                    // Arrival → screen on this Mac: decode, render, waiting for the display.
                    field("latencia", "Chegada→tela", String(format: "%.1f ms · p95 %.0f", l.avgMs, l.p95Ms),
                           color(l.avgMs < 20 ? .good : l.avgMs < 35 ? .warn : .bad))
                    field("decod", "Decodificação", String(format: "%.1f ms", l.decodeMs))
                }
                field("perda", "Perda", String(format: "%.2f %%", stats.packetLossPct), color(stats.packetLossPct < 0.5 ? .good : stats.packetLossPct < 2 ? .warn : .bad))
                field("perdidos", "Quadros perdidos", "\(stats.framesLost)/s · \(stats.totalFramesLost)", color(stats.framesLost == 0 ? .good : .bad))
                field("fec", "FEC", "\(stats.framesRecovered)/s")
                field("descartes", "Descartes Mac", "\(stats.kernelDrops)", color(stats.kernelDrops == 0 ? .good : .bad))
                field("fila", "Fila vídeo", "\(stats.decodeQueue) · \(stats.decoderResets) resets"
                       + (stats.pacing.skipped > 0 ? " · \(stats.pacing.skipped) pulados" : ""))
                field("audio", "Áudio", String(format: "%.0f ms", stats.audioBufferMs) + (stats.spatialAudio ? " · espacial" : ""))
                if let rssi = stats.wifiRSSI {
                    let snr = stats.wifiNoise.map { " · SNR \(rssi - $0)" } ?? ""
                    field("wifi", "Wi-Fi", "\(rssi) dBm\(snr) · ch \(stats.wifiChannel ?? "?")",
                           color(rssi > -60 ? .good : rssi > -70 ? .warn : .bad))
                }
                field("vibracao", "Vibração", stats.haptics, stats.haptics.hasPrefix("USB (") ? .green : .white)
                field("entrada", "Entrada", stats.inputMode)
                if let battery = stats.battery {
                    field("bateriaControle", "Bateria", battery, color(stats.batteryLow ? .bad : .good))
                }
                field("ajuste", "Ajuste", stats.scaling.shortLabel)
                if let interp = stats.interpolation {
                    field("interp", "Interpolação", interp, interp.hasPrefix("ligada") ? .green : .white)
                }
                field("mic", "Mic", stats.microphone ? "ligado" : "desligado", stats.microphone ? .green : .white)
                field("awdl", "AWDL", stats.awdlUp ? "ligado" : "desligado", color(stats.awdlUp ? .warn : .good))
                if fields.contains("bateriaMac"), let pct = mac.batteryPercent {
                    let left = mac.minutesLeft.map { String(format: " · %dh%02d", $0 / 60, $0 % 60) } ?? ""
                    metric(mac.charging ? "Mac carregando" : "Bateria do Mac", "\(pct)%\(left)",
                           color(mac.charging || pct > 30 ? .good : pct > 15 ? .warn : .bad))
                }
                if let cpu = mac.cpuPercent { field("cpu", "CPU", String(format: "%.0f %%", cpu), color(cpu < 70 ? .good : cpu < 90 ? .warn : .bad)) }
                if let used = mac.memoryUsedGB { field("memoria", "Memória", String(format: "%.1f/%.0f GB", used, mac.memoryTotalGB)) }
                field("termico", "Térmico", thermalLabel, color(mac.thermal == .nominal ? .good : mac.thermal == .fair ? .warn : .bad))
                field("relogio", "Hora", Date().formatted(date: .omitted, time: .shortened))
            }
            ForEach(hints, id: \.self) { hint in
                Text(hint).font(.caption).foregroundStyle(.yellow)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(.white)
        .onAppear { MacMonitor.shared.begin() }
        .onDisappear { MacMonitor.shared.end() }
    }

    /// Label on top, value below: compact enough to sit side by side in one strip.
    private func metric(_ label: String, _ value: String, _ tint: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.6))
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(tint)
        }
        .fixedSize()
    }

    private var hints: [String] {
        var h: [String] = []
        if stats.awdlUp, stats.totalFramesLost > 0 {
            h.append("O AWDL (AirDrop/Handoff) faz o Wi-Fi trocar de canal. Ligue \"Desligar o AWDL durante o jogo\" nas configurações.")
        }
        if let rssi = stats.wifiRSSI, rssi < -67 { h.append("Sinal de Wi-Fi fraco: aproxime o Mac do roteador.") }
        if stats.wifiChannel?.contains("2,4") == true { h.append("O Mac está em 2,4 GHz. Use a rede de 5 GHz.") }
        if stats.packetLossPct > 2 { h.append("Perda alta na rede: tente baixar o bitrate nas configurações.") }
        return h
    }

    private enum Level { case good, warn, bad }
    private func color(_ l: Level) -> Color {
        switch l {
        case .good: .green
        case .warn: .yellow
        case .bad: .red
        }
    }

}

/// Lays children out left to right and wraps to a new line when the width runs out,
/// so the strip stays on one line in a wide window and folds neatly in a narrow one.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(i)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// Background of everything drawn over the game. Solid, never a blur material: blurring what is
/// behind made macOS recompose the video layer every frame, which held up to 22 frames in the
/// video queue (p95 latency 126 ms) while the quick menu was open.
enum StreamPanel {
    static let fill = Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.97)
}

/// The fields the status bar can show, grouped for the settings.
enum OverlayField {
    static let all: [(key: String, name: String, group: String)] = [
        ("fps", "FPS do stream", "Jogo"), ("fpsJogo", "FPS do jogo (estimado)", "Jogo"), ("latencia", "Latência (chegada→tela)", "Jogo"),
        ("decod", "Decodificação", "Jogo"), ("rtt", "Rede (RTT)", "Jogo"), ("bitrate", "Taxa de bits", "Jogo"),
        ("perda", "Perda de pacotes", "Jogo"), ("perdidos", "Quadros perdidos", "Jogo"), ("fec", "Recuperados (FEC)", "Jogo"),
        ("ritmo", "Ritmo", "Jogo"), ("irregular", "Irregularidade", "Jogo"), ("fila", "Fila de vídeo", "Jogo"),
        ("perfil", "Perfil", "Jogo"), ("imagem", "SDR / HDR", "Jogo"), ("render", "Renderizador", "Jogo"), ("ajuste", "Ajuste da imagem", "Jogo"),
        ("interp", "Interpolação", "Jogo"), ("audio", "Áudio", "Jogo"), ("mic", "Microfone", "Jogo"),
        ("rede", "Conexão (local / internet)", "Rede"), ("wifi", "Wi-Fi (sinal, canal)", "Rede"), ("descartes", "Descartes do Mac", "Rede"),
        ("awdl", "AWDL", "Rede"),
        ("bateriaControle", "Bateria do controle", "Controle"), ("vibracao", "Vibração", "Controle"), ("entrada", "Entrada", "Controle"),
        ("bateriaMac", "Bateria do Mac (e tempo)", "Mac"), ("cpu", "Uso da CPU", "Mac"), ("memoria", "Memória", "Mac"),
        ("termico", "Estado térmico", "Mac"), ("relogio", "Hora", "Mac"),
    ]
    static let defaults: Set<String> = ["fps", "latencia", "rtt", "bitrate", "perda", "perdidos", "rede", "wifi",
                                        "bateriaControle", "bateriaMac", "relogio"]
}
