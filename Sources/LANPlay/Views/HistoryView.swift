import Charts
import SwiftUI

/// Sessões: time per game, and every session with how the network behaved. The shell draws the background.
struct SessionsPage: View {
    @ObservedObject var history: SessionHistory
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look
    @ObservedObject private var art = GameArt.shared
    private let cover: ((String) -> CGImage?)?

    /// The session shown at the right; nil is the overview.
    @State private var selected: SessionRecord.ID?
    @State private var section = 0
    @State private var clearing = false

    /// `cover` replaces the cover search (tests stay off the network).
    init(history: SessionHistory? = nil, selected: SessionRecord.ID? = nil,
         cover: ((String) -> CGImage?)? = nil) {
        self.history = history ?? .shared
        self.cover = cover
        _selected = State(initialValue: selected)
    }

    private var record: SessionRecord? { history.records.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            if history.records.isEmpty {
                empty
            } else {
                HStack(alignment: .top, spacing: 14) {
                    list.frame(width: 280)
                    content
                }
                .padding(.horizontal, 42).padding(.top, 8)
            }
            PadHints(hints: [("↑ ↓", "Escolher"), ("← →", "Rolar"), ("○", "Voltar"), ("L1 R1", "Trocar de aba")])
        }
        .onAppear { nav.onButton[.sessions] = { press($0) } }
        .onDisappear { nav.onButton[.sessions] = nil }
        .onChange(of: selected) { _, _ in section = 0 }
        .onChange(of: clearing) { _, new in nav.covered = new }
        .alert("Apagar o histórico?", isPresented: $clearing) {
            Button("Apagar", role: .destructive) { history.clear(); selected = nil }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Todas as sessões guardadas neste Mac serão apagadas. Não dá para desfazer.")
        }
    }

    private func press(_ button: PSButton) {
        let ids: [SessionRecord.ID?] = [nil] + history.records.map(\.id)
        let i = ids.firstIndex(of: selected) ?? 0
        switch button {
        case .up where i > 0: selected = ids[i - 1]
        case .down where i < ids.count - 1: selected = ids[i + 1]
        case .left: section = max(0, section - 1)
        case .right: section = min(anchors.count - 1, section + 1)
        case .circle: nav.tab = .play
        default: break
        }
    }

    /// Where ← → stop on the right side, top to bottom.
    private var anchors: [String] {
        guard record == nil else { return ["top", "latency", "loss", "bitrate"] }
        let totals = SessionRecord.totals(history.records)
        return ["top", "games"] + stride(from: 3, to: totals.count, by: 3).map { totals[$0].name }
    }

    private func art(for titleID: String?) -> CGImage? {
        guard let titleID else { return nil }
        if let cover { return cover(titleID) }
        return art.cover(for: titleID)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.xyaxis.line").font(.system(size: 44)).foregroundStyle(look.luzColor)
                .accessibilityHidden(true)
            Text("Nenhuma sessão ainda").font(.system(size: 24, weight: .bold))
            Text("Cada sessão de mais de 10 segundos aparece aqui quando termina, com o tempo por jogo e como a rede se comportou.")
                .font(.system(size: 14)).foregroundStyle(look.soft)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Ir para Jogar") { nav.tab = .play }
                .buttonStyle(LookButtonStyle(primary: true, focused: nav.usingPad, height: 44))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        line(nil, "Resumo", "Tempo por jogo e rede").id("overview")
                        ForEach(history.records) { r in
                            line(r.id, r.game ?? r.console,
                                 "\(SessionText.when(r.start)), \(HistorySheet.duration(r.seconds))")
                                .id(r.id.uuidString)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selected) { _, new in
                    if nav.usingPad { proxy.scrollTo(new?.uuidString ?? "overview") }
                }
            }
            Button("Apagar histórico…", role: .destructive) { clearing = true }
                .buttonStyle(LookButtonStyle(height: 34))
                .padding(.bottom, 8)
        }
    }

    private func line(_ id: SessionRecord.ID?, _ title: String, _ detail: String) -> some View {
        let on = selected == id
        return Button {
            selected = id
            nav.usingPad = false
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(on ? .white : look.soft).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? look.midColor : look.midColor.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padRing(on && nav.usingPad, radius: 12)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Right side

    private var content: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let record {
                            detail(record, wide: geo.size.width > 900)
                        } else {
                            overview(wide: geo.size.width > 900)
                        }
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(6)
                    .padding(.bottom, 10)
                }
                .onChange(of: section) { _, new in
                    if anchors.indices.contains(new) { proxy.scrollTo(anchors[new], anchor: .top) }
                }
            }
            .id(selected) // each one starts at its top
        }
    }

    @ViewBuilder private func overview(wide: Bool) -> some View {
        // Latency and loss per session, oldest to newest.
        let recent = Array(history.records.prefix(40).reversed()).enumerated().map { TrendPoint(index: $0.offset, record: $0.element) }
        let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
        layout {
            card("Latência média por sessão", "Em milissegundos, da mais antiga à mais recente") {
                Chart(recent) { p in
                    LineMark(x: .value("Sessão", p.index), y: .value("Latência (ms)", p.record.avgRttMs))
                    PointMark(x: .value("Sessão", p.index), y: .value("Latência (ms)", p.record.avgRttMs))
                }
                .foregroundStyle(look.luzColor)
                .chartXAxis(.hidden)
                .lookAxis(look, top: max(20, (recent.map(\.record.avgRttMs).max() ?? 0) * 1.15))
                .frame(height: 110)
            }
            card("Perda média por sessão", "Em % dos pacotes, da mais antiga à mais recente") {
                Chart(recent) { p in
                    BarMark(x: .value("Sessão", p.index), y: .value("Perda (%)", p.record.avgLossPct), width: .fixed(5))
                }
                .foregroundStyle(Color.lookWarning)
                .chartXScale(domain: -1...max(1, recent.count))
                .chartXAxis(.hidden)
                .lookAxis(look, top: max(1, (recent.map(\.record.avgLossPct).max() ?? 0) * 1.15))
                .frame(height: 110)
            }
        }
        .id("top")
        let totals = SessionRecord.totals(history.records)
        if !totals.isEmpty {
            Text("Tempo por jogo").font(.system(size: 16, weight: .bold)).accessibilityAddTraits(.isHeader).id("games")
            let most = Double(max(1, totals.map(\.seconds).max() ?? 1))
            VStack(spacing: 8) {
                ForEach(totals) { total in gameRow(total, share: Double(total.seconds) / most) }
            }
        }
    }

    private func gameRow(_ total: SessionRecord.GameTotal, share: Double) -> some View {
        HStack(spacing: 14) {
            CoverTile(image: art(for: total.titleID), name: total.name, size: 62, radius: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(total.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(HistorySheet.duration(total.seconds)).font(.system(size: 15, weight: .bold)).monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(look.luzColor).frame(width: max(6, geo.size.width * share))
                    }
                }
                .frame(height: 6)
                Text("\(total.sessions) \(total.sessions == 1 ? "sessão" : "sessões"), última \(SessionText.when(total.last).lowercased())")
                    .font(.system(size: 12)).foregroundStyle(look.soft).lineLimit(1)
            }
        }
        .padding(10)
        .background(look.midColor.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func detail(_ r: SessionRecord, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(r.game ?? "Sessão em \(r.console)").font(.system(size: 22, weight: .bold)).lineLimit(2)
                Text("\(SessionText.when(r.start)), no \(r.console), \(SessionText.network(r.network))")
                    .font(.system(size: 13)).foregroundStyle(look.soft)
                Text(r.profile.replacingOccurrences(of: " · ", with: ", "))
                    .font(.system(size: 13)).foregroundStyle(look.soft)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                stat("Duração", HistorySheet.duration(r.seconds))
                stat("Latência da rede", Self.number("%.1f ms", r.avgRttMs), Self.number("pico de %.0f ms", r.maxRttMs))
                if let local = r.avgLocalMs {
                    stat("Chegada→tela", Self.number("%.1f ms", local), "decodificar e desenhar")
                }
                stat("Perda", Self.number("%.2f %%", r.avgLossPct))
                stat("Taxa de bits", Self.number("%.1f Mbps", r.avgBitrateMbps))
                stat("Quadros por segundo", Self.number("%.0f", r.avgFps))
                stat("Quadros perdidos", "\(r.framesLost)")
            }
        }
        .id("top")
        if r.points.count > 1 {
            Text("Minuto a minuto").font(.system(size: 16, weight: .bold)).accessibilityAddTraits(.isHeader)
            let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                minutes(r, "Latência", "ms", \.rttMs, floor: 20, look.luzColor).id("latency")
                minutes(r, "Perda", "% dos pacotes", \.lossPct, floor: 1, .lookWarning).id("loss")
                minutes(r, "Taxa de bits", "Mbps", \.bitrateMbps, floor: 5, .white).id("bitrate")
            }
        }
    }

    private func minutes(_ r: SessionRecord, _ title: String, _ unit: String,
                         _ value: KeyPath<SessionRecord.Point, Double>, floor: Double, _ color: Color) -> some View {
        card(title, "Em \(unit), por minuto de sessão") {
            Chart(r.points, id: \.minute) { p in
                LineMark(x: .value("Minuto", p.minute), y: .value(title, p[keyPath: value]))
                    .foregroundStyle(color)
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel().foregroundStyle(look.soft)
                }
            }
            .lookAxis(look, top: max(floor, (r.points.map { $0[keyPath: value] }.max() ?? 0) * 1.15))
            .frame(height: 100)
        }
    }

    /// With the decimal comma.
    private static func number(_ format: String, _ value: Double) -> String {
        String(format: format, locale: Locale(identifier: "pt_BR"), value)
    }

    private func stat(_ title: String, _ value: String, _ note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(look.soft).lineLimit(1)
            Text(value).font(.system(size: 18, weight: .bold)).monospacedDigit().lineLimit(1)
            Text(note ?? " ").font(.system(size: 11)).foregroundStyle(look.soft).lineLimit(1)
                .accessibilityHidden(note == nil)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.midColor.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func card<C: View>(_ title: String, _ note: String, @ViewBuilder _ chart: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(note).font(.system(size: 11.5)).foregroundStyle(look.soft)
            }
            chart()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.midColor.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct TrendPoint: Identifiable {
    let index: Int
    let record: SessionRecord
    var id: UUID { record.id }
}

private extension View {
    /// A y axis from zero to `top`, in the look's colours.
    func lookAxis(_ look: LookPalette, top: Double) -> some View {
        chartYScale(domain: 0...top)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    AxisValueLabel().foregroundStyle(look.soft)
                }
            }
    }
}

/// Everyday wording for the history.
enum SessionText {
    /// "Hoje, 14:03", "Ontem, 22:10", "12 de set., 22:10".
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let locale = Locale(identifier: "pt_BR")
        let format = DateFormatter()
        format.locale = locale
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "HH:mm"
        let time = format.string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Hoje, \(time)" }
        if days == 1 { return "Ontem, \(time)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        format.dateFormat = sameYear ? "d 'de' MMM" : "d 'de' MMM 'de' yyyy"
        return "\(format.string(from: date)), \(time)"
    }

    static func network(_ raw: String) -> String {
        raw == "local" ? "pela rede local" : raw.hasPrefix("internet") ? "pela internet" : raw
    }
}

/// The history as a sheet, still opened by the home screen. Goes away when the branches are joined:
/// Sessões (SessionsPage) is a tab.
struct HistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @StateObject private var nav = HomeNav()

    var body: some View {
        VStack(spacing: 0) {
            SessionsPage().environmentObject(nav)
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }.buttonStyle(LookButtonStyle(height: 40)).keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 900, height: 660)
        .lookSheet(look)
        // "Ir para Jogar" on the empty page: here that is closing the sheet.
        .onAppear { nav.tab = .sessions }
        .onChange(of: nav.tab) { _, tab in if tab == .play { dismiss() } }
    }

    static func duration(_ seconds: Int) -> String {
        seconds >= 3600 ? "\(seconds / 3600) h \(seconds % 3600 / 60) min"
            : seconds >= 60 ? "\(seconds / 60) min" : "\(seconds) s"
    }
}
