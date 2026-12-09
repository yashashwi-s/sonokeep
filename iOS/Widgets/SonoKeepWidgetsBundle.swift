import SwiftUI
import WidgetKit
import SonoKeepCore

struct NowPlayingWidgetEntry: TimelineEntry {
    let date: Date
    let title: String
    let artist: String
}

struct NowPlayingWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingWidgetEntry {
        NowPlayingWidgetEntry(date: Date(), title: "SonoKeep", artist: "Ready to Play")
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingWidgetEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingWidgetEntry>) -> Void) {
        let entry = placeholder(in: context)
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct NowPlayingWidgetView: View {
    let entry: NowPlayingWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
                .font(.headline)
                .lineLimit(1)
            Text(entry.artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct SonoKeepNowPlayingWidget: Widget {
    let kind: String = "audio.sonokeep.widget.nowplaying"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowPlayingWidgetProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("Shows the current track playing in SonoKeep.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct SonoKeepWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SonoKeepNowPlayingWidget()
    }
}
