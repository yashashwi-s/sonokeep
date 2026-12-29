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
    static let widgetSkinDefaultsKey = "audio.sonokeep.mobile.widgetSkinRawValue.v1"
    static let lastFreeWidgetSkinDefaultsKey = "audio.sonokeep.mobile.lastFreeWidgetSkinRawValue.v1"
    static let hideLockScreenTrackTitleDefaultsKey = "audio.sonokeep.mobile.hideLockScreenTrackTitle.v1"

    var trackID: UUID?
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var isLoved: Bool
    var formatSummary: String
    var artworkFilePath: String?
    var accentRawValue: String
    var widgetSkinRawValue: String
    var elapsedSeconds: Double
    var durationSeconds: Double
    var playbackRate: Double
    var activeSavedQueueID: UUID?
    var activeSavedQueueName: String?
    var hideTrackTitleOnLockScreen: Bool
    var updatedAt: Date

    init(
        trackID: UUID? = nil,
        title: String = "Not Playing",
        artist: String = "SonoKeep",
        album: String = "",
        isPlaying: Bool = false,
        isLoved: Bool = false,
        formatSummary: String = "",
        artworkFilePath: String? = nil,
        accentRawValue: String = SKAccentColor.system.rawValue,
        widgetSkinRawValue: String = StudioWidgetSkinStyle.standard.rawValue,
        elapsedSeconds: Double = 0,
        durationSeconds: Double = 0,
        playbackRate: Double = 1.0,
        activeSavedQueueID: UUID? = nil,
        activeSavedQueueName: String? = nil,
        hideTrackTitleOnLockScreen: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.isLoved = isLoved
        self.formatSummary = formatSummary
        self.artworkFilePath = artworkFilePath
        self.accentRawValue = accentRawValue
        self.widgetSkinRawValue = widgetSkinRawValue
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.playbackRate = max(0.25, playbackRate)
        self.activeSavedQueueID = activeSavedQueueID
        self.activeSavedQueueName = activeSavedQueueName
        self.hideTrackTitleOnLockScreen = hideTrackTitleOnLockScreen
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case trackID, title, artist, album, isPlaying, isLoved, formatSummary
        case artworkFilePath, accentRawValue, widgetSkinRawValue, elapsedSeconds, durationSeconds
        case playbackRate, activeSavedQueueID, activeSavedQueueName, hideTrackTitleOnLockScreen, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackID = try c.decodeIfPresent(UUID.self, forKey: .trackID)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Not Playing"
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? "SonoKeep"
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.isPlaying = try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
        self.isLoved = try c.decodeIfPresent(Bool.self, forKey: .isLoved) ?? false
        self.formatSummary = try c.decodeIfPresent(String.self, forKey: .formatSummary) ?? ""
        self.artworkFilePath = try c.decodeIfPresent(String.self, forKey: .artworkFilePath)
        self.accentRawValue = try c.decodeIfPresent(String.self, forKey: .accentRawValue) ?? SKAccentColor.system.rawValue
        self.widgetSkinRawValue = try c.decodeIfPresent(String.self, forKey: .widgetSkinRawValue) ?? StudioWidgetSkinStyle.standard.rawValue
        self.elapsedSeconds = try c.decodeIfPresent(Double.self, forKey: .elapsedSeconds) ?? 0
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        self.playbackRate = try c.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1.0
        self.activeSavedQueueID = try c.decodeIfPresent(UUID.self, forKey: .activeSavedQueueID)
        self.activeSavedQueueName = try c.decodeIfPresent(String.self, forKey: .activeSavedQueueName)
        self.hideTrackTitleOnLockScreen = try c.decodeIfPresent(Bool.self, forKey: .hideTrackTitleOnLockScreen) ?? false
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    private static let widgetAccentDefaultsKey = "audio.sonokeep.mobile.activeAccentRawValue.v1"
    private static let cosmeticsDefaultsKey = "audio.sonokeep.mobile.cosmeticPreferences.v1"
    private static let entitlementDefaultsKey = "audio.sonokeep.mobile.supporterEntitlement.v1"

    /// The app writes the title in its own language when nothing is playing.
    var hasActiveTrack: Bool {
        trackID != nil || (!title.isEmpty && title != "Not Playing" && title != String(localized: "Not Playing"))
    }

    var accentColor: Color {
        Self.resolveAccentColor(rawValue: Self.activeAccentRawValue(fallback: accentRawValue))
    }

    private static func entitlement(in defaults: UserDefaults?) -> SupporterEntitlement {
        guard let data = defaults?.data(forKey: entitlementDefaultsKey),
              let value = try? JSONDecoder().decode(SupporterEntitlement.self, from: data) else { return .free }
        return value
    }

    // Defaults change independently of playback. Check entitlement even for an explicit
    // style or a cached snapshot so a revoked purchase cannot retain a paid skin.
    var activeWidgetSkin: StudioWidgetSkinStyle {
        let defaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        let raw = defaults?.string(forKey: Self.widgetSkinDefaultsKey) ?? widgetSkinRawValue
        let skin = StudioWidgetSkinStyle(rawValue: raw) ?? .standard
        if skin.isStudioPass && !Self.entitlement(in: defaults).isSupporter {
            if let fallbackRaw = defaults?.string(forKey: Self.lastFreeWidgetSkinDefaultsKey),
               let fallback = StudioWidgetSkinStyle(rawValue: fallbackRaw),
               !fallback.isStudioPass {
                return fallback
            }
            return .standard
        }
        return skin
    }

    private static func activeAccentRawValue(fallback: String) -> String {
        if let defaults = UserDefaults(suiteName: MobileAppGroup.identifier) {
            if let explicit = defaults.string(forKey: widgetAccentDefaultsKey), !explicit.isEmpty {
                return explicit
            }
            if let cosmeticsData = defaults.data(forKey: cosmeticsDefaultsKey),
               let cosmetics = try? JSONDecoder().decode(CosmeticPreferences.self, from: cosmeticsData) {
                let entitlement = Self.entitlement(in: defaults)
                if let supporterAccent = cosmetics.activeSupporterAccent(entitlement: entitlement) {
                    return "supporter:\(supporterAccent.rawValue)"
                }
                return cosmetics.freeAccent.rawValue
            }
        }
        return fallback
    }

    private static func adaptiveColor(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0 / 255.0, green: rgb.1 / 255.0, blue: rgb.2 / 255.0, alpha: 1.0)
        })
    }

    static func resolveAccentColor(rawValue: String) -> Color {
        let supporterKey: String?
        if rawValue.hasPrefix("supporter:") {
            supporterKey = String(rawValue.dropFirst("supporter:".count))
        } else {
            supporterKey = rawValue
        }

        if let supporterKey, let supporterAccent = SupporterAccentColor(rawValue: supporterKey) {
            switch supporterAccent {
            case .amber:
                return adaptiveColor(light: (154, 91, 0), dark: (240, 178, 74))
            case .cobalt:
                return adaptiveColor(light: (31, 79, 163), dark: (118, 165, 248))
            case .rosewood:
                return adaptiveColor(light: (142, 46, 66), dark: (229, 128, 150))
            case .sage:
                return adaptiveColor(light: (60, 102, 80), dark: (136, 186, 159))
            case .copper:
                return adaptiveColor(light: (153, 73, 34), dark: (228, 145, 102))
            case .plum:
                return adaptiveColor(light: (105, 54, 120), dark: (195, 142, 211))
            }
        }

        switch SKAccentColor(rawValue: rawValue) ?? .system {
        case .system:
            // The blue the app itself uses for this choice. The system's blue is too pale for text on a light widget.
            return adaptiveColor(light: (46, 100, 190), dark: (128, 182, 255))
        case .vermilion:
            return adaptiveColor(light: (182, 58, 10), dark: (245, 124, 68))
        case .slateBlue:
            return adaptiveColor(light: (38, 87, 146), dark: (114, 174, 244))
        case .forest:
            return adaptiveColor(light: (27, 98, 66), dark: (90, 197, 149))
        case .graphite:
            return adaptiveColor(light: (68, 71, 76), dark: (192, 195, 202))
        }
    }

    /// Display-only Lock Screen Privacy Mode projection.
    /// `load()` NEVER mutates the stored fields so optimistic saves cannot clobber the underlying disk snapshot.
    var isPrivacyRedacted: Bool {
        hideTrackTitleOnLockScreen
            || (UserDefaults(suiteName: MobileAppGroup.identifier)?.bool(forKey: Self.hideLockScreenTrackTitleDefaultsKey) == true)
    }

    var displayTitle: String {
        if isPrivacyRedacted && hasActiveTrack {
            return "SonoKeep"
        }
        return hasActiveTrack ? title : String(localized: "Not Playing")
    }

    var displayArtist: String {
        if isPrivacyRedacted && hasActiveTrack {
            return isPlaying ? String(localized: "Private Listening") : String(localized: "Paused")
        }
        return artist
    }

    var displayAlbum: String {
        isPrivacyRedacted ? "" : album
    }

    var displayFormatSummary: String {
        isPrivacyRedacted ? "" : formatSummary
    }

    var displayArtworkFilePath: String? {
        isPrivacyRedacted ? nil : artworkFilePath
    }

    var displayActiveSavedQueueName: String? {
        isPrivacyRedacted ? nil : activeSavedQueueName
    }

    /// While music plays, this file is written again at every song and at least every ten minutes. Half an hour after the song must
    /// have ended the app is gone, for example because the iPhone restarted, and nothing plays any more.
    /// The whole length counts, because jumping back in a song does not write the file at once. A radio station has no length.
    func isOverdue(at now: Date) -> Bool {
        guard durationSeconds > 0 else { return false }
        let longestRest = durationSeconds / min(1, playbackRate)
        return now.timeIntervalSince(updatedAt) > longestRest + 1_800
    }

    static func load() -> WidgetNowPlayingSnapshot {
        let url = MobileAppGroup.widgetSnapshotURL
        var rawData: Data?
        var coordError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
            rawData = try? Data(contentsOf: coordinatedURL)
        }
        if rawData == nil, coordError != nil {
            rawData = try? Data(contentsOf: url)
        }
        var snapshot: WidgetNowPlayingSnapshot
        if let rawData,
           let decoded = try? JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: rawData) {
            snapshot = decoded
        } else {
            snapshot = WidgetNowPlayingSnapshot()
        }
        if snapshot.isPlaying, snapshot.isOverdue(at: Date()) { snapshot.isPlaying = false }
        snapshot.accentRawValue = activeAccentRawValue(fallback: snapshot.accentRawValue)
        snapshot.widgetSkinRawValue = snapshot.activeWidgetSkin.rawValue
        return snapshot
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let url = MobileAppGroup.widgetSnapshotURL
        var coordError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { coordinatedURL in
            try? data.write(to: coordinatedURL, options: .atomic)
        }
        if coordError != nil {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Coordinated read-modify-write for optimistic widget toggles so underlying metadata is never clobbered.
    static func updateOptimistic(_ mutate: (inout WidgetNowPlayingSnapshot) -> Void) {
        withoutActuallyEscaping(mutate) { escapingMutate in
            let url = MobileAppGroup.widgetSnapshotURL
            var coordError: NSError?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            let performUpdate: (URL) -> Void = { targetURL in
                guard let rawData = try? Data(contentsOf: targetURL),
                      var snapshot = try? JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: rawData),
                      snapshot.hasActiveTrack else {
                    return
                }
                escapingMutate(&snapshot)
                snapshot.updatedAt = Date()
                if let encoded = try? JSONEncoder().encode(snapshot) {
                    try? encoded.write(to: targetURL, options: .atomic)
                }
            }
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { coordinatedURL in
                performUpdate(coordinatedURL)
            }
            if coordError != nil {
                performUpdate(url)
            }
        }
    }
}

enum WidgetCommandKind: String, Codable, Sendable {
    case togglePlayPause
    case play
    case pause
    case nextTrack
    case previousTrack
    case loveCurrentTrack
    case resumeSavedQueue
    case bookmarkCurrentTrack
    case toggleEQBypass
    case playConfiguredTarget
    case openApp
}

struct PendingWidgetCommand: Codable, Sendable {
    var id: UUID
    var targetSavedQueueID: UUID?
    var targetKind: String?
    var targetIdentifier: String?
    var kind: WidgetCommandKind
    var createdAt: Date

    init(
        id: UUID = UUID(),
        kind: WidgetCommandKind,
        targetSavedQueueID: UUID? = nil,
        targetKind: String? = nil,
        targetIdentifier: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.targetSavedQueueID = targetSavedQueueID
        self.targetKind = targetKind
        self.targetIdentifier = targetIdentifier
        self.createdAt = createdAt
    }
}

enum WidgetCommandDispatcher {
    static let eqBypassDefaultsKey = "audio.sonokeep.mobile.eqBypassed.v1"

    static func send(
        _ kind: WidgetCommandKind,
        targetSavedQueueID: UUID? = nil,
        targetKind: String? = nil,
        targetIdentifier: String? = nil,
        optimisticIsPlaying: Bool? = nil,
        optimisticIsLoved: Bool? = nil,
        optimisticEQBypassed: Bool? = nil
    ) {
        let command = PendingWidgetCommand(
            kind: kind,
            targetSavedQueueID: targetSavedQueueID,
            targetKind: targetKind,
            targetIdentifier: targetIdentifier
        )
        enqueueCoordinatedCommand(command)

        if let optimisticEQBypassed {
            UserDefaults(suiteName: MobileAppGroup.identifier)?.set(
                optimisticEQBypassed,
                forKey: eqBypassDefaultsKey
            )
        }

        if optimisticIsPlaying != nil || optimisticIsLoved != nil {
            WidgetNowPlayingSnapshot.updateOptimistic { snapshot in
                if let optimisticIsPlaying { snapshot.isPlaying = optimisticIsPlaying }
                if let optimisticIsLoved { snapshot.isLoved = optimisticIsLoved }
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

    private static func enqueueCoordinatedCommand(_ command: PendingWidgetCommand) {
        let url = MobileAppGroup.pendingWidgetCommandURL
        let appendToQueue: (URL) -> Void = { targetURL in
            var queue: [PendingWidgetCommand] = []
            if let existingData = try? Data(contentsOf: targetURL) {
                if let decodedBatch = try? JSONDecoder().decode([PendingWidgetCommand].self, from: existingData) {
                    queue = decodedBatch
                } else if let decodedSingle = try? JSONDecoder().decode(PendingWidgetCommand.self, from: existingData) {
                    queue = [decodedSingle]
                }
            }
            let now = Date()
            queue.removeAll { now.timeIntervalSince($0.createdAt) >= 600 }
            queue.append(command)
            if queue.count > 16 {
                queue.removeFirst(queue.count - 16)
            }
            if let encoded = try? JSONEncoder().encode(queue) {
                try? encoded.write(to: targetURL, options: .atomic)
            }
        }

        var coordError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { coordinatedURL in
            appendToQueue(coordinatedURL)
        }
        if coordError != nil {
            appendToQueue(url)
        }
    }
}

// MARK: - Downscaled Artwork Loader (Memory-Safe for Widget Extensions)

enum WidgetArtworkLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func loadThumbnail(from path: String?, maxPixelSize: Int) -> UIImage? {
        guard let path, !path.isEmpty else { return nil }
        let clampedSize = max(64, maxPixelSize)
        let cacheKey = "\(path)@\(clampedSize)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = UIImage(cgImage: cgImage)
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: cacheKey, cost: max(1, cost))
        return image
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
                title: "Morning Light",
                artist: "Clara Vane",
                album: "Quiet Harbor",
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
        case .systemExtraLarge:
            pixelSize = 480
        default:
            pixelSize = 240
        }
        let artwork = pixelSize > 0
            ? WidgetArtworkLoader.loadThumbnail(from: snapshot.displayArtworkFilePath, maxPixelSize: pixelSize)
            : nil
        return NowPlayingWidgetEntry(date: Date(), snapshot: snapshot, artwork: artwork)
    }
}

// MARK: - Widget Views

private enum WidgetDeepLinks {
    private static func makeDeepLink(host: String) -> URL {
        var components = URLComponents()
        components.scheme = "sonokeep"
        components.host = host
        return components.url ?? URL(fileURLWithPath: "/")
    }

    static let nowPlaying = makeDeepLink(host: "now-playing")
    static let library = makeDeepLink(host: "library")
    static let search = makeDeepLink(host: "search")
    static let loved = makeDeepLink(host: "loved")
    static let recentlyAdded = makeDeepLink(host: "recently-added")
}

private struct ArtworkThumbnailView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let artwork: UIImage?
    let cornerRadius: CGFloat
    let accentColor: Color

    let skin: StudioWidgetSkinStyle

    var body: some View {
        GeometryReader { proxy in
            let edge = min(proxy.size.width, proxy.size.height)
            let vinyl = skin == .vinylSleeve && renderingMode == .fullColor
            let side = vinyl ? edge * 0.82 : edge
            ZStack(alignment: .leading) {
                if vinyl {
                    Circle()
                        .fill(AngularGradient(colors: [.black, Color(white: 0.33), .black, Color(white: 0.23), .black],
                                              center: .center))
                        .overlay {
                            ForEach(0..<4, id: \.self) { ring in
                                Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                                    .padding(CGFloat(ring) * side * 0.04)
                            }
                        }
                        .frame(width: side, height: side)
                        .offset(x: edge - side)
                }
                cover
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: vinyl || skin == .editorialCard ? 3 : cornerRadius,
                                                style: .continuous))
            }
            .frame(width: edge, height: edge, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private var cover: some View {
        Group {
            if let artwork {
                if #available(iOS 18.0, *) {
                    Image(uiImage: artwork)
                        .resizable()
                        .widgetAccentedRenderingMode(renderingMode == .fullColor ? .fullColor : .desaturated)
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
                }
            }
        }
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    @Environment(\.colorScheme) private var scheme
    let entry: NowPlayingWidgetEntry
    private let skin: StudioWidgetSkinStyle

    init(entry: NowPlayingWidgetEntry) {
        self.entry = entry
        skin = entry.snapshot.activeWidgetSkin
    }

    // Respect host rendering in StandBy, tinted mode and on the Lock Screen.
    private var oled: Bool { skin == .highContrastOLED && showsContainerBackground && renderingMode == .fullColor }
    private var ink: Color { oled ? .white : .primary }
    private var detail: Color {
        if oled { return Color(white: 0.84) }
        guard renderingMode == .fullColor else { return .secondary }
        // The system's secondary grey is too pale for small text on a light widget.
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.secondaryLabel.resolvedColor(with: traits)
                : UIColor(red: 100 / 255, green: 100 / 255, blue: 105 / 255, alpha: 1)
        })
    }
    private var accent: Color {
        guard renderingMode == .fullColor else { return .primary }
        return oled ? Color(red: 0.51, green: 0.82, blue: 1) : entry.snapshot.accentColor
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            accessoryCircularView
        case .accessoryRectangular:
            accessoryRectangularView
        case .accessoryInline:
            accessoryInlineView
        default:
            homeScreen
                .foregroundStyle(ink)
                .environment(\.colorScheme, oled ? .dark : scheme)
                .containerBackground(for: .widget) {
                    if !showsContainerBackground {
                        Color.clear
                    } else if oled {
                        Color.black
                    } else if skin == .editorialCard && renderingMode == .fullColor {
                        Rectangle().fill(.background)
                            .overlay(Color(red: 0.79, green: 0.56, blue: 0.29).opacity(0.075))
                            .overlay {
                                ContainerRelativeShape().inset(by: 5)
                                    .stroke(Color(red: 0.69, green: 0.49, blue: 0.27).opacity(0.70), lineWidth: 1)
                            }
                    } else if family == .systemSmall && entry.snapshot.hasActiveTrack {
                        Rectangle().fill(.background)
                    } else {
                        Rectangle().fill(.fill.tertiary)
                    }
                }
        }
    }

    @ViewBuilder private var homeScreen: some View {
        switch family {
        case .systemSmall:
            if entry.snapshot.hasActiveTrack {
                smallView
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label("SonoKeep", systemImage: "waveform").font(.headline).widgetAccentable()
                    Spacer(minLength: 0)
                    if entry.snapshot.activeSavedQueueID != nil {
                        resumeQueueButton
                    } else {
                        Label("Open Library", systemImage: "music.note.list")
                            .font(.subheadline.bold()).foregroundStyle(accent)
                            .frame(minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .widgetURL(WidgetDeepLinks.library)
            }
        case .systemMedium:
            mediumView
        case .systemLarge:
            largeView
        case .systemExtraLarge:
            extraLargeView
        default:
            smallView
        }
    }

    // MARK: - Home Screen & StandBy Small

    @ViewBuilder
    private var smallView: some View {
        let isStandBy = !showsContainerBackground
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                ArtworkThumbnailView(
                    artwork: entry.artwork,
                    cornerRadius: isStandBy ? 12 : 10,
                    accentColor: accent, skin: skin
                )
                .frame(width: isStandBy ? 58 : 52, height: isStandBy ? 58 : 52)

                Spacer(minLength: 6)

                Button(intent: TogglePlaybackWidgetIntent()) {
                    Image(systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isStandBy ? 16 : 15, weight: .semibold))
                        .frame(width: isStandBy ? 44 : 38, height: isStandBy ? 44 : 38)
                        .foregroundStyle(isStandBy ? .primary : accent)
                        .background(
                            Circle()
                                .fill(ink.opacity(isStandBy ? 0.18 : 0.08))
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.snapshot.isPlaying ? "Pause" : "Play")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.snapshot.displayTitle)
                    .font(isStandBy ? .headline.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                    .lineLimit(2)
                    .layoutPriority(1)

                Text(entry.snapshot.displayArtist)
                    .font(isStandBy ? .subheadline : .caption)
                    .foregroundStyle(detail)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(WidgetDeepLinks.nowPlaying)
    }

    // MARK: - Home Screen Medium

    private var mediumView: some View {
        HStack(spacing: 12) {
            ArtworkThumbnailView(
                artwork: entry.artwork,
                cornerRadius: 12,
                accentColor: accent, skin: skin
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 104, maxHeight: 104)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.snapshot.displayTitle)
                    .font(.headline)
                    .foregroundStyle(ink)
                    .lineLimit(1)

                Text(subtitleLine)
                    .font(.subheadline)
                    .foregroundStyle(detail)
                    .lineLimit(1)

                Spacer(minLength: 8)

                transportBar
            }
            .frame(maxWidth: .infinity, maxHeight: 104, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(WidgetDeepLinks.nowPlaying)
    }

    // MARK: - Home Screen Large

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Link(destination: WidgetDeepLinks.nowPlaying) {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        artwork: entry.artwork,
                        cornerRadius: 12,
                        accentColor: accent, skin: skin
                    )
                    .frame(width: 76, height: 76)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.snapshot.isPlaying ? "Now Playing" : "SonoKeep")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(accent)

                        Text(entry.snapshot.displayTitle)
                            .font(.headline)
                            .foregroundStyle(ink)
                            .lineLimit(2)

                        Text(subtitleLine)
                            .font(.subheadline)
                            .foregroundStyle(detail)
                            .lineLimit(1)

                        if !entry.snapshot.displayFormatSummary.isEmpty {
                            Text(entry.snapshot.displayFormatSummary)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(detail)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            transportBar

            Divider()

            // On a small iPhone, or with large text, the last row would be cut off.
            ViewThatFits(in: .vertical) {
                quickAccess(rows: 3)
                quickAccess(rows: 2)
                quickAccess(rows: 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func quickAccess(rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Quick Access")
                .font(.caption.weight(.semibold))
                .foregroundStyle(detail)

            quickLinkRow(title: "Library", systemImage: "music.note.list", destination: WidgetDeepLinks.library)
            if rows > 1 {
                quickLinkRow(title: "Loved", systemImage: "heart.fill", destination: WidgetDeepLinks.loved)
            }
            if rows > 2 {
                quickLinkRow(title: "Recently Added", systemImage: "clock", destination: WidgetDeepLinks.recentlyAdded)
            }
        }
    }

    private var extraLargeView: some View {
        HStack(spacing: 20) {
            VStack(spacing: 12) {
                Link(destination: WidgetDeepLinks.nowPlaying) {
                    VStack(spacing: 4) {
                        ArtworkThumbnailView(artwork: entry.artwork, cornerRadius: 16, accentColor: accent, skin: skin)
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxHeight: 156)
                        Text(entry.snapshot.displayTitle).font(.title3.bold())
                        Text(subtitleLine).font(.subheadline).foregroundStyle(detail)
                        if !entry.snapshot.displayFormatSummary.isEmpty {
                            Text(entry.snapshot.displayFormatSummary).font(.caption.monospacedDigit())
                                .foregroundStyle(accent)
                        }
                    }
                    .lineLimit(1)
                }
                .buttonStyle(.plain)
                transportBar
            }
            .frame(maxWidth: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Quick Access").font(.headline)
                quickLinkRow(title: "Library", systemImage: "music.note.list", destination: WidgetDeepLinks.library)
                quickLinkRow(title: "Loved", systemImage: "heart.fill", destination: WidgetDeepLinks.loved)
                quickLinkRow(title: "Recently Added", systemImage: "clock", destination: WidgetDeepLinks.recentlyAdded)
                quickLinkRow(title: "Search", systemImage: "magnifyingglass", destination: WidgetDeepLinks.search)
                Spacer(minLength: 0)
                // Before the first song there is nothing to resume, and the button would do nothing.
                if entry.snapshot.hasActiveTrack || entry.snapshot.activeSavedQueueID != nil {
                    resumeQueueButton
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var resumeQueueButton: some View {
        Button(intent: ResumeSavedQueueWidgetIntent(targetSavedQueueID: entry.snapshot.activeSavedQueueID)) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Resume Queue", systemImage: "play.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(accent)
                if entry.snapshot.activeSavedQueueID != nil,
                   let name = entry.snapshot.displayActiveSavedQueueName {
                    Text(name).font(.caption).lineLimit(1)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Lock Screen Accessories

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            if entry.snapshot.hasActiveTrack {
                Button(intent: TogglePlaybackWidgetIntent()) {
                    circularGauge
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.snapshot.isPlaying ? "Pause SonoKeep" : "Play SonoKeep")
            } else {
                circularGauge
                    .accessibilityLabel("Open SonoKeep")
            }
        }
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.clear, for: .widget)
    }

    private var circularGauge: some View {
        Gauge(value: entry.snapshot.isPlaying ? 1.0 : 0.0, in: 0.0...1.0) {
            Text("SonoKeep")
        } currentValueLabel: {
            Image(systemName: circularSymbolName)
                .font(.system(size: 18, weight: .semibold))
                .widgetAccentable()
                .accessibilityHidden(true)
        }
        .gaugeStyle(.accessoryCircularCapacity)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.snapshot.isPlaying ? "waveform" : "music.note")
                    .font(.caption2.weight(.semibold))
                    .widgetAccentable()
                    .accessibilityHidden(true)
                Text(entry.snapshot.isPlaying ? "Playing" : "SonoKeep")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text(entry.snapshot.displayTitle)
                .font(.headline)
                .lineLimit(1)

            Text(entry.snapshot.displayArtist)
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
            if entry.snapshot.hasActiveTrack && !entry.snapshot.isPrivacyRedacted && entry.snapshot.isPlaying {
                Label("Now Playing: \(entry.snapshot.displayTitle)", systemImage: "play.fill")
            } else if entry.snapshot.hasActiveTrack && !entry.snapshot.isPrivacyRedacted {
                Label {
                    Text(verbatim: entry.snapshot.displayTitle)
                } icon: {
                    Image(systemName: "pause.fill")
                }
            } else {
                Label("SonoKeep", systemImage: "music.note")
            }
        }
        .widgetURL(WidgetDeepLinks.nowPlaying)
        .containerBackground(.clear, for: .widget)
    }

    // MARK: - Shared Controls

    private var subtitleLine: String {
        let album = entry.snapshot.displayAlbum
        let title = entry.snapshot.displayTitle
        let artist = entry.snapshot.displayArtist
        if !album.isEmpty && album != title {
            return "\(artist) · \(album)"
        }
        return artist
    }

    private var circularSymbolName: String {
        if !entry.snapshot.hasActiveTrack {
            return "music.note"
        }
        return entry.snapshot.isPlaying ? "pause.fill" : "play.fill"
    }

    private var transportBar: some View {
        HStack(spacing: family == .systemMedium ? 4 : 10) {
            Button(intent: PreviousTrackWidgetIntent()) {
                Image(systemName: "backward.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ink.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous Song")

            Button(intent: TogglePlaybackWidgetIntent()) {
                Image(systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ink.opacity(0.10)))
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.snapshot.isPlaying ? "Pause" : "Play")

            Button(intent: NextTrackWidgetIntent()) {
                Image(systemName: "forward.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ink.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next Song")

            Button(intent: LoveCurrentTrackWidgetIntent()) {
                Image(systemName: entry.snapshot.isLoved ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(entry.snapshot.isLoved ? accent : ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.snapshot.isLoved ? "Remove from Loved" : "Love Song")
        }
        // Without a song a tap opens the app.
        .disabled(!entry.snapshot.hasActiveTrack)
        .opacity(entry.snapshot.hasActiveTrack ? 1 : 0.45)
    }

    private func quickLinkRow(title: LocalizedStringKey, systemImage: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ink)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ink.opacity(0.06))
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
        .description("Shows the current song and playback controls for SonoKeep.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .systemExtraLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
        .containerBackgroundRemovable(true)
    }
}
