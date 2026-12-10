import AppIntents
import Foundation
import ImageIO
import SonoKeepCore
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Shared App Group Wire Models (Compatible with MobileSharedContainer & MobileIntentRouter)

enum MobileAppGroup {
    static let identifier = "group.audio.sonokeep.shared"
    static let darwinWidgetCommandNotification = "audio.sonokeep.mobile.widgetCommandPosted"

    static var containerURL: URL {
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return groupURL
        }
        let docs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fallback = docs.appendingPathComponent("SonoKeepMobile", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static var widgetSnapshotURL: URL {
        containerURL.appendingPathComponent("widget-now-playing.json")
    }

    static var pendingWidgetCommandURL: URL {
        containerURL.appendingPathComponent("widget-command.json")
    }
}

struct WidgetNowPlayingSnapshot: Codable, Sendable, Equatable {
    var trackID: UUID?
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var formatSummary: String
    var artworkFilePath: String?
    var accentRawValue: String
    var updatedAt: Date

    init(
        trackID: UUID? = nil,
        title: String = "Not Playing",
        artist: String = "SonoKeep",
        album: String = "",
        isPlaying: Bool = false,
        formatSummary: String = "",
        artworkFilePath: String? = nil,
        accentRawValue: String = SKAccentColor.system.rawValue,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.formatSummary = formatSummary
        self.artworkFilePath = artworkFilePath
        self.accentRawValue = accentRawValue
        self.updatedAt = updatedAt
    }

    var hasActiveTrack: Bool {
        trackID != nil || (!title.isEmpty && title != "Not Playing")
    }

    var accentColor: Color {
        switch SKAccentColor(rawValue: accentRawValue) ?? .system {
        case .system:
            return .accentColor
        case .vermilion:
            return Color(red: 0.85, green: 0.34, blue: 0.14)
        case .slateBlue:
            return Color(red: 0.25, green: 0.44, blue: 0.66)
        case .forest:
            return Color(red: 0.20, green: 0.48, blue: 0.35)
        case .graphite:
            return Color(red: 0.42, green: 0.42, blue: 0.41)
        }
    }

    static func load() -> WidgetNowPlayingSnapshot {
        guard let data = try? Data(contentsOf: MobileAppGroup.widgetSnapshotURL),
              let decoded = try? JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: data) else {
            return WidgetNowPlayingSnapshot()
        }
        return decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: MobileAppGroup.widgetSnapshotURL, options: .atomic)
    }
}

enum WidgetCommandKind: String, Codable, Sendable {
    case togglePlayPause
    case play
    case pause
    case nextTrack
    case previousTrack
    case openApp
}

struct PendingWidgetCommand: Codable, Sendable {
    var id: UUID
    var kind: WidgetCommandKind
    var createdAt: Date

    init(id: UUID = UUID(), kind: WidgetCommandKind, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
    }
}

enum WidgetCommandDispatcher {
    static func send(_ kind: WidgetCommandKind, optimisticIsPlaying: Bool? = nil) {
        let command = PendingWidgetCommand(kind: kind)
        if let data = try? JSONEncoder().encode(command) {
            try? data.write(to: MobileAppGroup.pendingWidgetCommandURL, options: .atomic)
        }

        if let optimisticIsPlaying {
            var snapshot = WidgetNowPlayingSnapshot.load()
            if snapshot.hasActiveTrack {
                snapshot.isPlaying = optimisticIsPlaying
                snapshot.updatedAt = Date()
                snapshot.save()
            }
        }

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(MobileAppGroup.darwinWidgetCommandNotification as CFString),
            nil,
            nil,
            true
        )

        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
    }
}

// MARK: - Downscaled Artwork Loader (Memory-Safe for Widget Extensions)

enum WidgetArtworkLoader {
    static func loadThumbnail(from path: String?, maxPixelSize: Int) -> UIImage? {
        guard let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Interactive Widget App Intents

struct TogglePlaybackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause SonoKeep"
    static var description = IntentDescription("Toggles playback in SonoKeep.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    static var isDiscoverable: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        let current = WidgetNowPlayingSnapshot.load()
        WidgetCommandDispatcher.send(
            .togglePlayPause,
            optimisticIsPlaying: current.hasActiveTrack ? !current.isPlaying : nil
        )
        return .result()
    }
}

struct NextTrackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Track in SonoKeep"
    static var description = IntentDescription("Skips to the next track in SonoKeep.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    static var isDiscoverable: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        WidgetCommandDispatcher.send(.nextTrack)
        return .result()
    }
}

struct PreviousTrackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Track in SonoKeep"
    static var description = IntentDescription("Returns to the previous track in SonoKeep.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    static var isDiscoverable: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        WidgetCommandDispatcher.send(.previousTrack)
        return .result()
    }
}

// MARK: - Timeline Entry & Provider

struct NowPlayingWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetNowPlayingSnapshot
    let artwork: UIImage?
}

struct NowPlayingWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingWidgetEntry {
        NowPlayingWidgetEntry(
            date: Date(),
            snapshot: WidgetNowPlayingSnapshot(
                title: "Kind of Blue",
                artist: "Miles Davis",
                album: "Kind of Blue",
                isPlaying: true,
                formatSummary: "FLAC · 24-bit / 96 kHz"
            ),
            artwork: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        completion(loadEntry(for: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingWidgetEntry>) -> Void) {
        let entry = loadEntry(for: context.family)
        let refreshDate = Calendar.current.date(byAdding: .minute, value: 30, to: entry.date)
            ?? entry.date.addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(refreshDate)))
    }

    private func loadEntry(for family: WidgetFamily) -> NowPlayingWidgetEntry {
        let snapshot = WidgetNowPlayingSnapshot.load()
        let pixelSize: Int
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            pixelSize = 0
        case .systemSmall:
            pixelSize = 240
        case .systemMedium:
            pixelSize = 260
        case .systemLarge:
            pixelSize = 320
        default:
            pixelSize = 240
        }
        let artwork = pixelSize > 0
            ? WidgetArtworkLoader.loadThumbnail(from: snapshot.artworkFilePath, maxPixelSize: pixelSize)
            : nil
        return NowPlayingWidgetEntry(date: Date(), snapshot: snapshot, artwork: artwork)
    }
}

// MARK: - Widget Views

private enum WidgetDeepLinks {
    static let nowPlaying = URL(string: "sonokeep://now-playing")!
    static let library = URL(string: "sonokeep://library")!
    static let loved = URL(string: "sonokeep://loved")!
    static let recentlyAdded = URL(string: "sonokeep://recently-added")!
}

private struct ArtworkThumbnailView: View {
    let artwork: UIImage?
    let cornerRadius: CGFloat
    let accentColor: Color

    var body: some View {
        Group {
            if let artwork {
                if #available(iOS 18.0, *) {
                    Image(uiImage: artwork)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .scaledToFill()
                } else {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                }
            } else {
                ZStack {
                    Color.secondary.opacity(0.16)
                    Image(systemName: "music.note")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(accentColor)
                        .widgetAccentable()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    let entry: NowPlayingWidgetEntry

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        case .systemMedium:
            mediumView
        case .systemLarge:
            largeView
        case .accessoryCircular:
            accessoryCircularView
        case .accessoryRectangular:
            accessoryRectangularView
        case .accessoryInline:
            accessoryInlineView
        default:
            smallView
        }
    }

    // MARK: - Home Screen & StandBy Small

    @ViewBuilder
    private var smallView: some View {
        let isStandBy = !showsContainerBackground
        VStack(alignment: .leading, spacing: isStandBy ? 8 : 6) {
            HStack(alignment: .top) {
                ArtworkThumbnailView(
                    artwork: entry.artwork,
                    cornerRadius: isStandBy ? 12 : 10,
                    accentColor: entry.snapshot.accentColor
                )
                .frame(width: isStandBy ? 58 : 52, height: isStandBy ? 58 : 52)

                Spacer(minLength: 6)

                Button(intent: TogglePlaybackWidgetIntent()) {
                    Image(systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isStandBy ? 16 : 14, weight: .semibold))
                        .frame(width: isStandBy ? 36 : 32, height: isStandBy ? 36 : 32)
                        .foregroundStyle(isStandBy ? .primary : entry.snapshot.accentColor)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(isStandBy ? 0.18 : 0.08))
                        )
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.snapshot.isPlaying ? "Pause" : "Play")
            }

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.snapshot.title)
                    .font(isStandBy ? .headline.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .widgetAccentable(renderingMode == .vibrant)

                Text(entry.snapshot.artist)
                    .font(isStandBy ? .subheadline : .caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(for: .widget) {
            if isStandBy {
                Color.black
            } else {
                Rectangle().fill(.background)
            }
        }
    }

    // MARK: - Home Screen Medium

    private var mediumView: some View {
        HStack(spacing: 14) {
            ArtworkThumbnailView(
                artwork: entry.artwork,
                cornerRadius: 12,
                accentColor: entry.snapshot.accentColor
            )
            .frame(width: 112, height: 112)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.snapshot.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(subtitleLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if !entry.snapshot.formatSummary.isEmpty {
                    Text(entry.snapshot.formatSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .widgetAccentable()
                }

                Spacer(minLength: 4)

                transportBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    // MARK: - Home Screen Large

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Link(destination: WidgetDeepLinks.nowPlaying) {
                HStack(spacing: 14) {
                    ArtworkThumbnailView(
                        artwork: entry.artwork,
                        cornerRadius: 14,
                        accentColor: entry.snapshot.accentColor
                    )
                    .frame(width: 96, height: 96)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.snapshot.isPlaying ? "Now Playing" : "SonoKeep")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(entry.snapshot.accentColor)
                            .widgetAccentable()

                        Text(entry.snapshot.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(subtitleLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if !entry.snapshot.formatSummary.isEmpty {
                            Text(entry.snapshot.formatSummary)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            transportBar

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick Access")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                quickLinkRow(
                    title: "Library",
                    systemImage: "music.note.list",
                    destination: WidgetDeepLinks.library
                )
                quickLinkRow(
                    title: "Loved",
                    systemImage: "heart.fill",
                    destination: WidgetDeepLinks.loved
                )
                quickLinkRow(
                    title: "Recently Added",
                    systemImage: "clock",
                    destination: WidgetDeepLinks.recentlyAdded
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    // MARK: - Lock Screen Accessories

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            Button(intent: TogglePlaybackWidgetIntent()) {
                Gauge(value: entry.snapshot.isPlaying ? 1.0 : 0.0, in: 0.0...1.0) {
                    Text("SonoKeep")
                } currentValueLabel: {
                    Image(systemName: circularSymbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .widgetAccentable()
                }
                .gaugeStyle(.accessoryCircularCapacity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.snapshot.isPlaying ? "Pause SonoKeep" : "Play SonoKeep")
        }
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.clear, for: .widget)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.snapshot.isPlaying ? "waveform" : "music.note")
                    .font(.caption2.weight(.semibold))
                    .widgetAccentable()
                Text(entry.snapshot.isPlaying ? "Playing" : "SonoKeep")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(entry.snapshot.title)
                .font(.headline)
                .lineLimit(1)

            Text(entry.snapshot.artist)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.clear, for: .widget)
    }

    private var accessoryInlineView: some View {
        Group {
            if entry.snapshot.hasActiveTrack {
                Label("Now Playing: \(entry.snapshot.title)", systemImage: entry.snapshot.isPlaying ? "play.fill" : "music.note")
            } else {
                Label("SonoKeep", systemImage: "music.note")
            }
        }
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.clear, for: .widget)
    }

    // MARK: - Shared Controls

    private var subtitleLine: String {
        if !entry.snapshot.album.isEmpty && entry.snapshot.album != entry.snapshot.title {
            return "\(entry.snapshot.artist) · \(entry.snapshot.album)"
        }
        return entry.snapshot.artist
    }

    private var circularSymbolName: String {
        if !entry.snapshot.hasActiveTrack {
            return "music.note"
        }
        return entry.snapshot.isPlaying ? "pause.fill" : "play.fill"
    }

    private var transportBar: some View {
        HStack(spacing: 12) {
            Button(intent: PreviousTrackWidgetIntent()) {
                Image(systemName: "backward.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous Track")

            Button(intent: TogglePlaybackWidgetIntent()) {
                Image(systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(entry.snapshot.accentColor)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.10)))
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.snapshot.isPlaying ? "Pause" : "Play")

            Button(intent: NextTrackWidgetIntent()) {
                Image(systemName: "forward.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next Track")
        }
    }

    private func quickLinkRow(title: String, systemImage: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(entry.snapshot.accentColor)
                    .frame(width: 22)
                    .widgetAccentable()
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Widget Configuration

struct SonoKeepNowPlayingWidget: Widget {
    let kind: String = "audio.sonokeep.widget.nowplaying"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowPlayingWidgetProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("Shows the current track and playback controls for SonoKeep.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
        .containerBackgroundRemovable(true)
    }
}
