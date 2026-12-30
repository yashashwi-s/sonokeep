import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

/// Shared App Group storage paths and cross-extension state snapshots for SonoKeep iOS/iPadOS,
/// Widgets, Control Center controls, Share Extension, CarPlay, and App Intents.
public enum MobileAppGroup {
    public static let identifier = "group.audio.sonokeep.shared"

    public static var containerURL: URL {
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return groupURL
        }
        let docs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fallback = docs.appendingPathComponent("SonoKeepMobile", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    public static var databaseURL: URL {
        containerURL.appendingPathComponent("sonokeep-mobile.sqlite")
    }

    public static var musicDirectoryURL: URL {
        let dir = containerURL.appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var artworkCacheDirectoryURL: URL {
        let dir = containerURL.appendingPathComponent("ArtworkCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = keepsArtworkCacheOutOfBackups
        return dir
    }

    /// The covers are made again from the songs and the library, so they need no room in somebody's iCloud backup.
    private static let keepsArtworkCacheOutOfBackups: Bool = {
        var dir = containerURL.appendingPathComponent("ArtworkCache", isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        return (try? dir.setResourceValues(values)) != nil
    }()

    public static var shareInboxDirectoryURL: URL {
        let dir = containerURL.appendingPathComponent("ShareInbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var widgetSnapshotURL: URL {
        containerURL.appendingPathComponent("widget-now-playing.json")
    }

    public static var pendingWidgetCommandURL: URL {
        containerURL.appendingPathComponent("widget-command.json")
    }
}

/// Resolves and self-heals app-managed track file paths across iOS sandbox and App Group
/// container UUID relocations (such as reinstalls, app updates, or device restores).
public enum MobileTrackPathResolver {
    private static let managedMusicMarkers: [String] = [
        "/Library/Application Support/SonoKeepMobile/Music/",
        "/SonoKeepMobile/Music/",
        "/Music/"
    ]

    /// Resolves a track's playable URL on disk.
    /// Returns `(url, didRelocate)` where `didRelocate` is true if the file was found at a
    /// relocated path different from `track.filePath`.
    public static func resolveFileURL(
        for track: Track,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        linkedFolders: LinkedFoldersStore = .shared
    ) -> (url: URL, didRelocate: Bool)? {
        let fm = FileManager.default
        if !track.filePath.isEmpty && fm.fileExists(atPath: track.filePath) {
            return (URL(fileURLWithPath: track.filePath), false)
        }
        // The drive of a linked folder can be unplugged. A file of the same name in the Music folder is another song.
        if let folder = track.sourceID, linkedFolders.record(id: folder) != nil { return nil }

        if let relative = sanitizedRelativePath(track.relativePath) {
            let candidate = musicDirectoryURL.appendingPathComponent(relative)
            if fm.fileExists(atPath: candidate.path) {
                return (candidate, candidate.path != track.filePath)
            }
        }

        if let suffix = extractManagedSuffix(from: track.filePath) {
            let candidate = musicDirectoryURL.appendingPathComponent(suffix)
            if fm.fileExists(atPath: candidate.path) {
                return (candidate, candidate.path != track.filePath)
            }
        }

        return nil
    }

    /// Detects and repairs stale sandbox container prefixes stored in `sources` and `tracks`.
    /// Uses an O(sources) fast path with zero per-file filesystem syscalls when paths are already current.
    @discardableResult
    public static func repairRelocatedContainerPaths(
        in database: LibraryDatabase,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        linkedFolders: LinkedFoldersStore = .shared
    ) async -> Int {
        let folders = await repairRelocatedFolders(
            in: database, musicDirectoryURL: musicDirectoryURL, linkedFolders: linkedFolders
        )
        guard let library = try? await database.fetchAllTracks() else { return folders }
        let songs = await repairRelocatedSongs(
            library, in: database, musicDirectoryURL: musicDirectoryURL, linkedFolders: linkedFolders
        )
        return folders + songs
    }

    /// The first part: folders that lie in the place of an older container, with the songs in them.
    static func repairRelocatedFolders(
        in database: LibraryDatabase,
        musicDirectoryURL: URL,
        linkedFolders: LinkedFoldersStore = .shared
    ) async -> Int {
        let fm = FileManager.default
        let currentMusicRoot = trimmedDirectoryPath(musicDirectoryURL.path)
        var repairedCount = 0

        if let sources = try? await database.fetchSources() {
            for var source in sources where linkedFolders.record(id: source.id) == nil {
                let oldRoot = trimmedDirectoryPath(source.rootPath)
                guard !oldRoot.isEmpty, oldRoot != currentMusicRoot else { continue }
                let looksLikeRelocatedManagedRoot = oldRoot.hasSuffix("/Library/Application Support/SonoKeepMobile/Music")
                    || oldRoot.hasSuffix("/SonoKeepMobile/Music")
                    || (!fm.fileExists(atPath: oldRoot) && oldRoot.hasSuffix("/Music"))
                guard looksLikeRelocatedManagedRoot else { continue }

                if let moved = try? await database.updateTrackPathsForDirectoryRename(
                    sourceID: source.id,
                    oldPrefix: oldRoot,
                    newPrefix: currentMusicRoot
                ) {
                    repairedCount += moved
                }
                NotificationCenter.default.post(name: .sonoKeepMobileFolderDidMove, object: nil,
                                                userInfo: ["from": oldRoot, "to": currentMusicRoot])
                source.rootPath = currentMusicRoot
                try? await database.upsertSource(source)
            }
        }

        return repairedCount
    }

    /// The second part: songs that still have an older path after the first. `allTracks` is the library as it was read
    /// after that, so the start of the app does not read 50,000 songs twice.
    static func repairRelocatedSongs(
        _ allTracks: [Track],
        in database: LibraryDatabase,
        musicDirectoryURL: URL,
        linkedFolders: LinkedFoldersStore = .shared
    ) async -> Int {
        let fm = FileManager.default
        let currentMusicPrefix = trimmedDirectoryPath(musicDirectoryURL.path) + "/"
        // Linked-folder tracks are never relocated into the managed Music directory (`resolveFileURL` returns nil for them);
        // skipping them here avoids 50k+ stat/SMB probes on launch.
        let linkedIDs = Set(linkedFolders.allRecords().map(\.id))
        var newPlaces: [UUID: (old: String, path: String)] = [:]
        for track in allTracks {
            if let sourceID = track.sourceID, linkedIDs.contains(sourceID) { continue }
            guard !track.filePath.isEmpty, !track.filePath.hasPrefix(currentMusicPrefix) else { continue }
            let looksLikeOldContainerPath = track.filePath.contains("/Containers/Data/Application/")
                || track.filePath.contains("/Containers/Shared/AppGroup/")
                || track.filePath.contains("/SonoKeepMobile/Music/")
            guard looksLikeOldContainerPath || track.relativePath != nil else { continue }
            guard !fm.fileExists(atPath: track.filePath) else { continue }

            if let resolved = resolveFileURL(
                for: track, musicDirectoryURL: musicDirectoryURL, linkedFolders: linkedFolders
            ),
               resolved.didRelocate {
                newPlaces[track.id] = (track.filePath, resolved.url.path)
            }
        }

        guard !newPlaces.isEmpty else { return 0 }
        // Looking for every file takes a while. A heart or a play made meanwhile stays.
        let places = newPlaces
        let changed = try? await database.changeMobileTracks(Array(places.keys)) { track in
            guard let place = places[track.id], place.old == track.filePath else { return false }
            track.filePath = place.path
            if (track.relativePath ?? "").isEmpty, place.path.hasPrefix(currentMusicPrefix) {
                track.relativePath = String(place.path.dropFirst(currentMusicPrefix.count))
            }
            return true
        }
        return changed?.count ?? 0
    }

    private static func sanitizedRelativePath(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty, !trimmed.contains("..") else { return nil }
        return trimmed
    }

    private static func extractManagedSuffix(from filePath: String) -> String? {
        for marker in managedMusicMarkers {
            if let range = filePath.range(of: marker) {
                let suffix = String(filePath[range.upperBound...])
                if !suffix.isEmpty, !suffix.contains("..") {
                    return suffix
                }
            }
        }
        return nil
    }

    private static func trimmedDirectoryPath(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

/// Lightweight cross-process snapshot read by WidgetKit, StandBy, Lock Screen, and Control Center.
public struct WidgetNowPlayingSnapshot: Codable, Sendable, Equatable {
    public static let hideLockScreenTrackTitleDefaultsKey = "audio.sonokeep.mobile.hideLockScreenTrackTitle.v1"
    public static let widgetAccentDefaultsKey = "audio.sonokeep.mobile.activeAccentRawValue.v1"
    public static let widgetSkinDefaultsKey = "audio.sonokeep.mobile.widgetSkinRawValue.v1"
    public static let lastFreeWidgetSkinDefaultsKey = "audio.sonokeep.mobile.lastFreeWidgetSkinRawValue.v1"

    public var trackID: UUID?
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    public var isLoved: Bool
    public var formatSummary: String
    public var artworkFilePath: String?
    public var accentRawValue: String
    public var widgetSkinRawValue: String
    public var elapsedSeconds: Double
    public var durationSeconds: Double
    public var playbackRate: Double
    public var activeSavedQueueName: String?
    public var hideTrackTitleOnLockScreen: Bool
    public var updatedAt: Date

    public init(
        trackID: UUID? = nil,
        title: String = String(localized: "Not Playing"),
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
        self.activeSavedQueueName = activeSavedQueueName
        self.hideTrackTitleOnLockScreen = hideTrackTitleOnLockScreen
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case trackID, title, artist, album, isPlaying, isLoved, formatSummary
        case artworkFilePath, accentRawValue, widgetSkinRawValue, elapsedSeconds, durationSeconds
        case playbackRate, activeSavedQueueName, hideTrackTitleOnLockScreen, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackID = try c.decodeIfPresent(UUID.self, forKey: .trackID)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? String(localized: "Not Playing")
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
        self.activeSavedQueueName = try c.decodeIfPresent(String.self, forKey: .activeSavedQueueName)
        self.hideTrackTitleOnLockScreen = try c.decodeIfPresent(Bool.self, forKey: .hideTrackTitleOnLockScreen) ?? false
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public static func load() -> WidgetNowPlayingSnapshot {
        guard let data = try? Data(contentsOf: MobileAppGroup.widgetSnapshotURL),
              let decoded = try? JSONDecoder().decode(WidgetNowPlayingSnapshot.self, from: data) else {
            return WidgetNowPlayingSnapshot()
        }
        return decoded
    }

    public func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: MobileAppGroup.widgetSnapshotURL, options: .atomic)
    }
}

/// Compact root tabs reuse the library categories' titles and symbols.
public enum MobileRootTab: String, CaseIterable, Identifiable, Sendable, Hashable, Codable {
    case home, library, albums, artists, songs, playlists, folders, search

    public var id: String { rawValue }
    var category: MobileLibraryCategory? { MobileLibraryCategory(rawValue: rawValue) }
    var isRequired: Bool { self == .library || self == .search }

    public var title: String {
        switch self {
        case .home: String(localized: "Home")
        case .library: String(localized: "Library")
        case .search: String(localized: "Search")
        default: category?.title ?? rawValue.capitalized
        }
    }

    public var systemImage: String {
        switch self {
        case .home: "house"
        case .library: "music.note.list"
        case .search: "magnifyingglass"
        default: category?.systemImage ?? "music.note"
        }
    }
}

/// A single AppStorage value keeps the order and membership atomic across windows.
struct MobileTabConfiguration: Codable, RawRepresentable, Equatable, Sendable {
    static let defaultsKey = "audio.sonokeep.mobile.tabs.v1"
    static let defaultTabs: [MobileRootTab] = [.home, .library, .search]
    static let allowedCount = 3...5
    private(set) var tabs: [MobileRootTab]

    init(tabs: [MobileRootTab] = MobileTabConfiguration.defaultTabs) {
        var unique: [MobileRootTab] = []
        var optionalSlots = Self.allowedCount.upperBound - 2
        for tab in tabs where !unique.contains(tab) {
            if !tab.isRequired {
                guard optionalSlots > 0 else { continue }
                optionalSlots -= 1
            }
            unique.append(tab)
        }
        for tab in Self.defaultTabs where tab.isRequired && !unique.contains(tab) {
            unique.append(tab)
        }
        if unique.count < Self.allowedCount.lowerBound { unique.insert(.home, at: 0) }
        self.tabs = unique
    }

    mutating func resetToDefaults() { tabs = Self.defaultTabs }

    var rawValue: String { tabs.map(\.rawValue).joined(separator: ",") }

    init(rawValue: String) {
        self.init(tabs: rawValue.split(separator: ",").compactMap { MobileRootTab(rawValue: String($0)) })
    }

    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum MobileSongSwipeAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case playNext, addToQueue, toggleLove, addToPlaylist, editTags, none

    static let leadingKey = "audio.sonokeep.mobile.songSwipe.leading.v1"
    static let trailingKey = "audio.sonokeep.mobile.songSwipe.trailing.v1"
    static let defaultLeading = Self.playNext
    static let defaultTrailing = Self.addToQueue
    var id: Self { self }

    var title: String {
        switch self {
        case .playNext: String(localized: "Play Next")
        case .addToQueue: String(localized: "Add to Queue")
        case .toggleLove: String(localized: "Toggle Love")
        case .addToPlaylist: String(localized: "Add to Playlist")
        case .editTags: String(localized: "Edit Tags")
        case .none: String(localized: "None")
        }
    }

    var symbol: String {
        switch self {
        case .playNext: "text.insert"
        case .addToQueue: "text.append"
        case .toggleLove: "heart"
        case .addToPlaylist: "text.badge.plus"
        case .editTags: "tag"
        case .none: "minus.circle"
        }
    }
}

enum MobileInspectorPanel: String, CaseIterable, Identifiable, Sendable {
    case queue, lyrics, practice, signal, credits
    var id: Self { self }

    var title: String {
        switch self {
        case .queue: String(localized: "Up Next")
        case .lyrics: String(localized: "Synced Lyrics")
        case .practice: String(localized: "Practice")
        case .signal: String(localized: "Signal Path")
        case .credits: String(localized: "Credits")
        }
    }

    var icon: String {
        switch self {
        case .queue: "list.bullet"
        case .lyrics: "quote.bubble"
        case .practice: "repeat"
        case .signal: "waveform.path"
        case .credits: "person.2"
        }
    }
}

struct MobileInspectorPreferences {
    private static let panelKey = "audio.sonokeep.mobile.inspector.panel.v1"
    private static let widthKey = "audio.sonokeep.mobile.inspector.width.v1"
    var defaults: UserDefaults = .standard

    static func clampedWidth(_ value: CGFloat) -> CGFloat {
        value.isFinite ? min(460, max(280, value)) : 340
    }

    var panel: MobileInspectorPanel {
        get { defaults.string(forKey: Self.panelKey).flatMap(MobileInspectorPanel.init(rawValue:)) ?? .queue }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.panelKey) }
    }

    var width: CGFloat? {
        get {
            guard let number = defaults.object(forKey: Self.widthKey) as? NSNumber else { return nil }
            return Self.clampedWidth(CGFloat(number.doubleValue))
        }
        nonmutating set {
            if let newValue { defaults.set(Double(Self.clampedWidth(newValue)), forKey: Self.widthKey) }
            else { defaults.removeObject(forKey: Self.widthKey) }
        }
    }
}

public enum MobileLibraryCategory: String, CaseIterable, Identifiable, Sendable, Hashable {
    case albums
    case artists
    case songs
    case playlists
    case genres
    case composers
    case folders

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .albums: return String(localized: "Albums")
        case .artists: return String(localized: "Artists")
        case .songs: return String(localized: "Songs")
        case .playlists: return String(localized: "Playlists")
        case .genres: return String(localized: "Genres")
        case .composers: return String(localized: "Composers")
        case .folders: return String(localized: "Folders")
        }
    }

    public var systemImage: String {
        switch self {
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .songs: return "music.note"
        case .playlists: return "list.bullet"
        case .genres: return "guitars"
        case .composers: return "music.quarternote.3"
        case .folders: return "folder"
        }
    }
}

/// Status summary surfaced across empty state, Home, Settings, and sync sheets.
public enum MobileSyncPhase: Equatable, Sendable {
    case idle
    case searching
    case pairing
    case syncing(completed: Int, total: Int, bytesPerSecond: Double, currentTrackTitle: String?)
    case pausedBackground(remaining: Int)
    case storageFull(neededBytes: Int64, availableBytes: Int64)
    case error(String)

    /// The status line without the song and speed, for the page that shows them on their own line.
    public var headline: String {
        if case .syncing(let completed, let total, _, _) = self, total > 0 {
            return String(localized: "Syncing \(completed) of \(total)\("")")
        }
        return statusLine
    }

    public var statusLine: String {
        switch self {
        case .idle:
            return String(localized: "Ready to sync")
        case .searching:
            return String(localized: "Looking for your Mac")
        case .pairing:
            return String(localized: "Pairing with your Mac")
        case .syncing(_, 0, _, _):
            return String(localized: "Checking for changes")
        case .syncing(let completed, let total, let bps, let title):
            let speed = bps > 0 ? " · " + transferSpeedText(bps) : ""
            if let title, !title.isEmpty {
                return String(localized: "Syncing \(completed) of \(total) · \(title)\(speed)")
            }
            return String(localized: "Syncing \(completed) of \(total)\(speed)")
        case .pausedBackground(let remaining):
            return remaining > 0
                ? String(localized: "Paused, open SonoKeep to finish (\(remaining) left)")
                : String(localized: "Paused, open SonoKeep to finish")
        case .storageFull(let needed, _) where needed >= 1_000_000_000:
            return String(localized: "Not enough space. Free \(fileSizeText(needed)) to continue")
        case .storageFull(let needed, _):
            let mb = max(1, Int((Double(needed) / 1_000_000.0).rounded(.up)))
            return String(localized: "Not enough space. Free \(mb) MB to continue")
        case .error(let msg):
            return msg
        }
    }
}

/// Shared format & output route telemetry displayed in Now Playing and Signal Path.
public struct MobilePlaybackTelemetry: Equatable, Sendable {
    public var codecName: String
    public var bitDepth: Int
    public var sampleRateHz: Int
    /// The rate the decoder delivers: the file's own, for DSD the rate of the PCM made from it. 0 while unknown.
    public var decodedSampleRateHz: Double
    /// The file holds floating-point samples.
    public var isFloatingPoint: Bool
    public var channels: Int
    public var outputRouteName: String
    public var outputRouteKind: AudioOutputRouteKind
    public var outputSampleRateHz: Double
    public var audioSessionSampleRateHz: Double
    public var replayGainDB: Double?
    public var isLosslessSource: Bool
    public var isDSDSource: Bool
    public var dsdRateLabel: String?
    public var activeDSPStages: [String]
    public var isUSBDACSampleRateMatching: Bool

    public init(
        codecName: String = "",
        bitDepth: Int = 0,
        sampleRateHz: Int = 0,
        decodedSampleRateHz: Double = 0,
        isFloatingPoint: Bool = false,
        channels: Int = 2,
        outputRouteName: String = "Device Speaker",
        outputRouteKind: AudioOutputRouteKind = .speaker,
        outputSampleRateHz: Double = 48_000.0,
        audioSessionSampleRateHz: Double = 48_000.0,
        replayGainDB: Double? = nil,
        isLosslessSource: Bool = true,
        isDSDSource: Bool = false,
        dsdRateLabel: String? = nil,
        activeDSPStages: [String] = [],
        isUSBDACSampleRateMatching: Bool = true
    ) {
        self.codecName = codecName
        self.bitDepth = bitDepth
        self.sampleRateHz = sampleRateHz
        self.decodedSampleRateHz = decodedSampleRateHz
        self.isFloatingPoint = isFloatingPoint
        self.channels = max(1, channels)
        self.outputRouteName = outputRouteName
        self.outputRouteKind = outputRouteKind
        self.outputSampleRateHz = outputSampleRateHz
        self.audioSessionSampleRateHz = audioSessionSampleRateHz
        self.replayGainDB = replayGainDB
        self.isLosslessSource = isLosslessSource
        self.isDSDSource = isDSDSource
        self.dsdRateLabel = dsdRateLabel
        self.activeDSPStages = activeDSPStages
        self.isUSBDACSampleRateMatching = isUSBDACSampleRateMatching
    }

    public var formattedBadge: String {
        var parts: [String] = []
        if isDSDSource, let label = dsdRateLabel, !label.isEmpty {
            parts.append(label)
        } else if !codecName.isEmpty {
            parts.append(codecName)
        }
        if isDSDSource {
            parts.append("1-bit → \(Self.formatRate(outputSampleRateHz))")
        } else if bitDepth > 0 && sampleRateHz > 0 {
            parts.append("\(bitDepth)-bit / \(Self.formatRate(Double(sampleRateHz)))")
        } else if sampleRateHz > 0 {
            parts.append(Self.formatRate(Double(sampleRateHz)))
        }
        if !outputRouteName.isEmpty {
            parts.append(outputRouteName)
        }
        return parts.joined(separator: " · ")
    }

    /// Every sample rate on the way, from the decoder through the app's own output to iOS. One entry: nothing is converted.
    private var rateSteps: [Double] {
        let decoded = decodedSampleRateHz > 0 ? decodedSampleRateHz : isDSDSource ? 0 : Double(sampleRateHz)
        return [decoded, outputSampleRateHz, audioSessionSampleRateHz].filter { $0 > 0 }.reduce(into: []) { steps, rate in
            if let last = steps.last, abs(last - rate) < 1 { return }
            steps.append(rate)
        }
    }

    /// The app works in 32-bit float, which holds whole numbers up to 24 bits and 32-bit float itself.
    private var fitsFloat32: Bool { bitDepth <= (isFloatingPoint ? 32 : 24) }

    /// Surround is always mixed down to two channels, also when a list of stages comes from elsewhere.
    private var isProcessed: Bool { !activeDSPStages.isEmpty || channels > 2 || !fitsFloat32 }

    /// What can be said about the whole way, the worst news first.
    public var signalPathVerdict: MobileSignalPathVerdict {
        if outputRouteKind.isLossyWirelessTransport {
            return .lossyWireless
        }
        if !isLosslessSource && !isDSDSource {
            return .lossySource
        }
        if isDSDSource {
            return .dsdToPCM
        }
        if rateSteps.count > 1 {
            return .resampled
        }
        if isProcessed {
            return .losslessProcessed
        }
        if outputRouteKind.hidesTransportQuality {
            return .unconfirmed
        }
        return .losslessDirect
    }

    /// 6-stage honest audio chain for the Signal Path & USB-C DAC sheet.
    public var signalPathStages: [MobileSignalPathStage] {
        let sourceRate = Double(sampleRateHz)
        let effectiveOut = outputSampleRateHz > 0 ? outputSampleRateHz : 48_000.0
        let sessionRate = audioSessionSampleRateHz > 0 ? audioSessionSampleRateHz : effectiveOut

        let sourceDetail: String = {
            if isDSDSource {
                return "\(dsdRateLabel ?? "DSD") · 1-bit · \(Self.formatRate(sourceRate > 0 ? sourceRate : 2_822_400))"
            }
            var parts: [String] = []
            if !codecName.isEmpty { parts.append(codecName) }
            if bitDepth > 0 { parts.append("\(bitDepth)-bit") }
            if sampleRateHz > 0 { parts.append(Self.formatRate(sourceRate)) }
            parts.append(channels == 1 ? String(localized: "channels.mono", defaultValue: "Mono") : "\(channels) ch")
            return parts.joined(separator: " · ")
        }()

        let decoderDetail: String = isDSDSource
            ? String(localized: "DSD → 32-bit Float PCM (\(Self.formatRate(rateSteps.first ?? effectiveOut)))")
            : isLosslessSource && !fitsFloat32
                ? String(localized: "Rounded to 32-bit Float PCM at \(Self.formatRate(sourceRate > 0 ? sourceRate : effectiveOut)) (24-bit precision)")
                : String(localized: "Decoded to \(Self.formatRate(sourceRate > 0 ? sourceRate : effectiveOut)) / 32-bit Float PCM")

        let surround = String(localized: "Surround to Stereo")
        let stages = (channels > 2 && !activeDSPStages.contains(surround) ? [surround] : []) + activeDSPStages
        let dspDetail: String = stages.isEmpty
            ? String(localized: "Bypassed (Bit-Transparent)")
            : stages.joined(separator: " · ")

        let resampled = rateSteps.count > 1
        let sampleRateDetail: String = resampled
            ? rateSteps.map(Self.formatRate).joined(separator: " → ")
            : String(localized: "Matched at \(Self.formatRate(sessionRate))")

        let sessionDetail: String = "AVAudioSession · \(Self.formatRate(sessionRate))"
        let sessionSubtitle: String? = outputRouteKind == .usbDAC
            ? (isUSBDACSampleRateMatching ? String(localized: "USB DAC sample-rate matching on") : String(localized: "USB DAC sample-rate matching off"))
            : nil

        let outputSubtitle: String? = {
            switch outputRouteKind {
            case .airPods, .bluetooth:
                return String(localized: "Wireless Bluetooth transport (AAC/SBC compression by iOS)")
            case .usbDAC:
                return String(localized: "External USB-C / Lightning DAC")
            case .airPlay:
                return String(localized: "Quality over AirPlay unknown")
            case .wiredHeadphones:
                return String(localized: "Direct wired headphone / line output")
            case .carPlay:
                return String(localized: "Quality on the way to the car unknown")
            case .speaker:
                return String(localized: "Built-in device speaker")
            }
        }()

        return [
            MobileSignalPathStage(
                id: "source",
                title: String(localized: "Source File"),
                detail: sourceDetail.isEmpty ? String(localized: "Ready") : sourceDetail,
                subtitle: isLosslessSource || isDSDSource ? String(localized: "Lossless file") : String(localized: "Lossy compressed"),
                symbolName: "doc.text.magnifyingglass",
                tier: (isLosslessSource || isDSDSource) ? .lossless : .lossy
            ),
            MobileSignalPathStage(
                id: "decoder",
                title: String(localized: "Decoder"),
                detail: decoderDetail,
                subtitle: isDSDSource ? String(localized: "DSD-to-PCM FIR Decimator") : String(localized: "Built-in decoder"),
                symbolName: "cpu",
                tier: isDSDSource ? .converted : !isLosslessSource ? .lossy : fitsFloat32 ? .lossless : .converted
            ),
            MobileSignalPathStage(
                id: "dsp",
                title: String(localized: "DSP Engine"),
                detail: dspDetail,
                subtitle: stages.isEmpty ? String(localized: "All processors flat/off") : String(localized: "This changes the sound"),
                symbolName: "slider.horizontal.3",
                tier: stages.isEmpty ? .lossless : .enhanced
            ),
            MobileSignalPathStage(
                id: "resampler",
                title: String(localized: "Sample Rate"),
                detail: sampleRateDetail,
                subtitle: resampled ? String(localized: "Sample Rate Conversion") : String(localized: "1:1 native rate preserved"),
                symbolName: "waveform.path",
                tier: resampled ? .converted : .lossless
            ),
            MobileSignalPathStage(
                id: "session",
                title: String(localized: "iOS Audio Output"),
                detail: sessionDetail,
                subtitle: sessionSubtitle,
                symbolName: "waveform.circle",
                tier: abs(sessionRate - effectiveOut) >= 1 ? .converted : .lossless
            ),
            MobileSignalPathStage(
                id: "device",
                title: String(localized: "Output Device"),
                detail: outputRouteName.isEmpty ? outputRouteKind.displayName : outputRouteName,
                subtitle: outputSubtitle,
                symbolName: outputRouteKind.systemImage,
                tier: outputRouteKind.isLossyWirelessTransport ? .lossy : outputRouteKind.hidesTransportQuality ? .unknown : .lossless
            )
        ]
    }

    public static func formatRate(_ hz: Double) -> String {
        guard hz > 0 else { return "–" }
        if hz >= 1_000_000.0 {
            return shownNumber("%.2f MHz", hz / 1_000_000.0)
        }
        let khz = hz / 1_000.0
        if abs(khz.rounded() - khz) < 0.05 {
            return String(format: "%.0f kHz", khz)
        }
        return shownNumber("%.1f kHz", khz)
    }
}

/// Cross-module notifications for lightweight coordination without tight coupling.
public extension Notification.Name {
    static let sonoKeepMobileLibraryDidChange = Notification.Name("audio.sonokeep.mobile.libraryDidChange")
    /// A folder has a new path ("from" and "to" in the user info).
    static let sonoKeepMobileFolderDidMove = Notification.Name("audio.sonokeep.mobile.folderDidMove")
    /// Surgical O(1) track metadata delta (play count, last played, loved, rating) so listeners patch
    /// in-memory state without triggering a full 50k-track SQLite reload.
    static let sonoKeepMobileTrackMetadataDidChange = Notification.Name("audio.sonokeep.mobile.trackMetadataDidChange")
    static let sonoKeepMobilePlaybackCommand = Notification.Name("audio.sonokeep.mobile.playbackCommand")
    /// Read-only playback state change broadcast for CarPlay, widgets, and UI observers (never re-executes commands).
    static let sonoKeepMobilePlaybackStateDidChange = Notification.Name("audio.sonokeep.mobile.playbackStateDidChange")
    static let sonoKeepMobileSyncStateDidChange = Notification.Name("audio.sonokeep.mobile.syncStateDidChange")
    static let sonoKeepMobileOpenImportSheet = Notification.Name("audio.sonokeep.mobile.openImportSheet")
}

/// Typed userInfo keys for `.sonoKeepMobileTrackMetadataDidChange` surgical deltas.
public enum MobileTrackDeltaUserInfoKey {
    public static let trackID = "trackID"
    public static let isLoved = "isLoved"
    public static let rating = "rating"
    public static let playCount = "playCount"
    public static let lastPlayed = "lastPlayed"
    public static let replayGainTrackDb = "replayGainTrackDb"
    public static let replayGainTrackPeak = "replayGainTrackPeak"
}

/// Shared service protocols implemented by the area owners and wired in `SonoKeepMobileApp`.
@MainActor
public protocol MobilePlaybackControlling: AnyObject, ObservableObject {
    var currentTrack: Track? { get }
    var isPlaying: Bool { get }
    var currentTime: Double { get }
    var duration: Double { get }
    var queue: [Track] { get }
    var currentQueueIndex: Int { get }
    var savedQueues: [SavedQueue] { get }
    var activeSavedQueueID: UUID? { get }
    var telemetry: MobilePlaybackTelemetry { get }
    var perRouteEQ: PerRouteEQStore { get set }
    var crossfadeEnabled: Bool { get set }
    var crossfadeDurationSeconds: Double { get set }
    var loudnessLevellingEnabled: Bool { get set }
    var sleepTimerRemainingSeconds: Double? { get }
    var sleepTimerEndOfSong: Bool { get }
    var lastPlaybackError: String? { get }

    func play(tracks: [Track], startingAt index: Int) async
    func togglePlayPause()
    func nextTrack() async
    func previousTrack() async
    func seek(to seconds: Double)
    func enqueueNext(_ tracks: [Track])
    func enqueueLast(_ tracks: [Track])
    func moveQueueItem(from source: IndexSet, to destination: Int)
    func removeQueueItem(at offsets: IndexSet)
    func saveCurrentQueue(named name: String) async
    func switchToSavedQueue(_ id: UUID) async
    func deleteSavedQueue(_ id: UUID) async
    func setSleepTimer(minutes: Int?)
    func setSleepTimerEndOfSong()
}

@MainActor
public protocol MobileImportControlling: AnyObject, ObservableObject {
    var isImporting: Bool { get }
    var importProgressText: String? { get }
    var lastImportSummary: String? { get }
    var lastRefusalMessage: String? { get }
    var wifiTransferURL: String? { get }
    var isWiFiTransferRunning: Bool { get }

    func importFileURLs(_ urls: [URL], linkFolderIfPossible: Bool) async
    func rescanLinkedFolders() async
    func importSampleMusic() async
    func importFromAppleMusicLibrary() async -> (imported: Int, skippedDRMOrCloud: Int, message: String)
    func startWiFiTransferServer() async
    func stopWiFiTransferServer()
    func ingestShareExtensionInbox() async
}

@MainActor
public protocol MobileSyncControlling: AnyObject, ObservableObject {
    var phase: MobileSyncPhase { get }
    var discoveredMacs: [SyncDiscoveredMac] { get }
    var pairedPeers: [SyncPeerRecord] { get }
    var scope: SyncScopeConfiguration { get set }
    var lastSyncDate: Date? { get }

    func startDiscovery()
    func stopDiscovery()
    func pair(with mac: SyncDiscoveredMac, sixDigitCode: String) async throws
    func syncNow() async
    func cancelSync()
    func unpair(peerID: UUID) async
    func updateScope(_ newScope: SyncScopeConfiguration) async
}
