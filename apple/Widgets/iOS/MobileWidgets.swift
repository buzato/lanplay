import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LANPlayMobileWidgets: WidgetBundle {
    var body: some Widget {
        LANPlayWidget()
        SessionLiveActivity()
    }
}

/// While a game streams: the game, how long, and the connection, with a button back to it.
struct SessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionActivityAttributes.self) { context in
            HStack(spacing: 12) {
                cover.frame(width: 52, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.state.game ?? context.attributes.console).font(.headline).lineLimit(1)
                    Text("\(context.attributes.console) · \(context.state.viaInternet ? "pela internet" : "rede local")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(timerInterval: context.attributes.started...Date.distantFuture, countsDown: false)
                        .font(.caption.monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(context.state.latencyMs) ms").font(.headline.monospacedDigit())
                    Text(String(format: "%.0f Mbps", context.state.mbps)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .activityBackgroundTint(Color(red: 0.06, green: 0.07, blue: 0.09))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "lanplay://abrir"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    cover.frame(width: 40, height: 50).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.game ?? context.attributes.console).font(.headline).lineLimit(1)
                        Text(timerInterval: context.attributes.started...Date.distantFuture, countsDown: false)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.latencyMs) ms").font(.caption.monospacedDigit())
                }
            } compactLeading: {
                Image(systemName: "gamecontroller.fill").foregroundStyle(Color(red: 0, green: 0.44, blue: 0.82))
            } compactTrailing: {
                Text("\(context.state.latencyMs) ms").font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: "gamecontroller.fill")
            }
            .widgetURL(URL(string: "lanplay://abrir"))
        }
    }

    /// The game's cover, which the app keeps in the shared App Group.
    @ViewBuilder private var cover: some View {
        if let url = WidgetSnapshot.coverURL, let data = try? Data(contentsOf: url),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: 200] as CFDictionary) {
            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(red: 0, green: 0.44, blue: 0.82)
                Image(systemName: "gamecontroller.fill").foregroundStyle(.white)
            }
        }
    }
}
