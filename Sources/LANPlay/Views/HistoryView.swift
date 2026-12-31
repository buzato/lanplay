import Charts
import SwiftUI

/// Sessões: time per game, and every session with how the network behaved. The shell draws the background.
struct SessionsPage: View {
    @ObservedObject var history = SessionHistory.shared
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look

    var body: some View { Text("Sessões") }
}

/// "Histórico": every session with how the network behaved, to see whether it got worse.
struct HistorySheet: View {
    @ObservedObject var history = SessionHistory.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SessionRecord.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Histórico de sessões").font(.title2.bold())
                Spacer()
                if !history.records.isEmpty {
                    Button("Apagar histórico", role: .destructive) { history.clear() }
                }
                Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if history.records.isEmpty {
                Text("Nenhuma sessão ainda. Cada sessão de mais de 10 segundos aparece aqui quando termina.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if !totals.isEmpty { byGame }
                trend
                HSplitView {
                    List(history.records, selection: $selected) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.game ?? r.console).font(.headline).lineLimit(1)
                            Text("\(r.start.formatted(date: .abbreviated, time: .shortened)) · \(Self.duration(r.seconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(r.id)
                    }
                    .frame(minWidth: 240)
                    detail.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(20)
        .frame(width: 900, height: 640)
        .onAppear { selected = selected ?? history.records.first?.id }
    }

    private var totals: [SessionRecord.GameTotal] { SessionRecord.totals(history.records) }

    /// Time per game, most played first, with the covers.
    private var byGame: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(totals.prefix(12)) { t in GameTotalCard(total: t) }
            }
        }
        .frame(height: 96)
    }

    /// Average latency and loss per session, oldest to newest.
    private var trend: some View {
        let recent = Array(history.records.prefix(40).reversed())
        return Chart {
            ForEach(Array(recent.enumerated()), id: \.element.id) { i, r in
                LineMark(x: .value("Sessão", i), y: .value("Latência (ms)", r.avgRttMs))
                    .foregroundStyle(by: .value("Série", "Latência média (ms)"))
                PointMark(x: .value("Sessão", i), y: .value("Latência (ms)", r.avgRttMs))
                    .foregroundStyle(by: .value("Série", "Latência média (ms)"))
                BarMark(x: .value("Sessão", i), y: .value("Perda (%)", r.avgLossPct * 10))
                    .foregroundStyle(by: .value("Série", "Perda média (% × 10)"))
                    .opacity(0.5)
            }
        }
        .chartXAxis(.hidden)
        .frame(height: 130)
    }

    @ViewBuilder private var detail: some View {
        if let r = history.records.first(where: { $0.id == selected }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(r.game ?? "Sessão em \(r.console)").font(.title3.bold())
                    Text("\(r.console) · \(r.network) · \(r.profile)").foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                        GridRow { Text("Duração").foregroundStyle(.secondary); Text(Self.duration(r.seconds)) }
                        GridRow { Text("Latência da rede").foregroundStyle(.secondary)
                                  Text(String(format: "%.1f ms em média, pico de %.0f ms", r.avgRttMs, r.maxRttMs)) }
                        if let local = r.avgLocalMs {
                            GridRow { Text("Chegada→tela").foregroundStyle(.secondary)
                                      Text(String(format: "%.1f ms em média (decodificar e desenhar no Mac)", local)) }
                        }
                        GridRow { Text("Perda").foregroundStyle(.secondary); Text(String(format: "%.2f %%", r.avgLossPct)) }
                        GridRow { Text("Bitrate").foregroundStyle(.secondary); Text(String(format: "%.1f Mbps", r.avgBitrateMbps)) }
                        GridRow { Text("FPS do stream").foregroundStyle(.secondary); Text(String(format: "%.0f", r.avgFps)) }
                        GridRow { Text("Quadros perdidos").foregroundStyle(.secondary); Text("\(r.framesLost)") }
                    }
                    if r.points.count > 1 {
                        Text("Minuto a minuto").font(.headline)
                        Chart(r.points, id: \.minute) { p in
                            LineMark(x: .value("Minuto", p.minute), y: .value("ms", p.rttMs))
                                .foregroundStyle(by: .value("Série", "Latência (ms)"))
                            LineMark(x: .value("Minuto", p.minute), y: .value("Mbps", p.bitrateMbps))
                                .foregroundStyle(by: .value("Série", "Bitrate (Mbps)"))
                            LineMark(x: .value("Minuto", p.minute), y: .value("%", p.lossPct * 10))
                                .foregroundStyle(by: .value("Série", "Perda (% × 10)"))
                        }
                        .frame(height: 220)
                    }
                }
                .padding(.leading, 12)
            }
        } else {
            Text("Escolha uma sessão.").foregroundStyle(.secondary)
        }
    }

    static func duration(_ seconds: Int) -> String {
        seconds >= 3600 ? "\(seconds / 3600) h \(seconds % 3600 / 60) min"
            : seconds >= 60 ? "\(seconds / 60) min" : "\(seconds) s"
    }
}

/// One game in the history: cover, name, total time and how many sessions.
struct GameTotalCard: View {
    let total: SessionRecord.GameTotal
    @ObservedObject private var art = GameArt.shared

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let id = total.titleID, let cover = art.cover(for: id) {
                    Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color(red: 0, green: 0.44, blue: 0.82)
                        Image(systemName: "gamecontroller.fill").foregroundStyle(.white)
                    }
                }
            }
            .frame(width: 64, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(total.name).font(.headline).lineLimit(2)
                Text(HistorySheet.duration(total.seconds)).font(.callout.monospacedDigit())
                Text("\(total.sessions) \(total.sessions == 1 ? "sessão" : "sessões") · \(total.last.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 150, alignment: .leading)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
