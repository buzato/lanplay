import SwiftUI
import WidgetKit

/// Home Screen / desktop widget: the console's state, the game open with its cover, and
/// "Jogar" / "Acordar" (links back into the app).
struct LANPlayWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let cover: CGImage?
}

struct LANPlayWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> LANPlayWidgetEntry {
        LANPlayWidgetEntry(date: Date(), snapshot: WidgetSnapshot(console: "PS5", state: "on", game: "Jogo", titleID: nil, since: nil, updated: Date()), cover: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (LANPlayWidgetEntry) -> Void) { completion(entry()) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LANPlayWidgetEntry>) -> Void) {
        // The app asks for a redraw whenever something changes; this is only a safety net.
        completion(Timeline(entries: [entry()], policy: .after(Date().addingTimeInterval(15 * 60))))
    }

    private func entry() -> LANPlayWidgetEntry {
        var cover: CGImage?
        if let url = WidgetSnapshot.coverURL, let data = try? Data(contentsOf: url),
           let source = CGImageSourceCreateWithData(data as CFData, nil) {
            cover = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary)
        }
        return LANPlayWidgetEntry(date: Date(), snapshot: WidgetSnapshot.load(), cover: cover)
    }
}

struct LANPlayWidgetView: View {
    let entry: LANPlayWidgetEntry
    @Environment(\.widgetFamily) private var family

    private var stateText: String {
        guard let s = entry.snapshot else { return "Abra o LANPlay" }
        if s.game != nil { return "Jogando agora" }
        return switch s.state { case "on": "Ligado"; case "standby": "Em repouso"; default: "Fora desta rede" }
    }
    private var stateColor: Color {
        guard let s = entry.snapshot else { return .gray }
        return s.state == "on" ? .green : s.state == "standby" ? .orange : .gray
    }

    var body: some View {
        HStack(spacing: 12) {
            if family != .systemSmall {
                coverView.frame(width: 96, height: 120).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(stateColor).frame(width: 7, height: 7)
                    Text(stateText).font(.caption.weight(.semibold)).foregroundStyle(stateColor)
                }
                Text(entry.snapshot?.game ?? entry.snapshot?.console ?? "LANPlay")
                    .font(.headline).lineLimit(2).foregroundStyle(.white)
                if let since = entry.snapshot?.since, entry.snapshot?.game != nil {
                    Text("desde \(since.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Link(destination: URL(string: "lanplay://conectar")!) {
                        Label(entry.snapshot?.state == "standby" ? "Acordar e jogar" : "Jogar", systemImage: "play.fill")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color(red: 0, green: 0.44, blue: 0.82), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    if family != .systemSmall, entry.snapshot?.state == "standby" {
                        Link(destination: URL(string: "lanplay://acordar")!) {
                            Text("Só acordar").font(.caption.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.white.opacity(0.15), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .containerBackground(for: .widget) {
            ZStack {
                Color(red: 0.06, green: 0.07, blue: 0.09)
                if let cover = entry.cover {
                    Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill).blur(radius: 30).opacity(0.6)
                }
                LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.35)], startPoint: .leading, endPoint: .trailing)
            }
        }
        .widgetURL(URL(string: "lanplay://conectar"))
    }

    @ViewBuilder private var coverView: some View {
        if let cover = entry.cover {
            Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(red: 0, green: 0.44, blue: 0.82)
                Image(systemName: entry.snapshot?.state == "standby" ? "moon" : "gamecontroller").font(.title).foregroundStyle(.white)
            }
        }
    }
}

struct LANPlayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LANPlayWidget", provider: LANPlayWidgetProvider()) { entry in
            LANPlayWidgetView(entry: entry)
        }
        .configurationDisplayName("PlayStation")
        .description("O estado do console e o jogo aberto, com um botão para jogar.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
