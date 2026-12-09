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
        return dir
    }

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

/// Lightweight cross-process snapshot read by WidgetKit, StandBy, Lock Screen, and Control Center.
public struct WidgetNowPlayingSnapshot: Codable, Sendable, Equatable {
    public var trackID: UUID?
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    public var formatSummary: String
    public var artworkFilePath: String?
    public var accentRawValue: String
    public var updatedAt: Date

    public init(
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

/// Canonical tab selection for iPhone and sidebar destination for iPad.
public enum MobileRootTab: String, CaseIterable, Identifiable, Sendable, Hashable {
    case home
    case library
    case search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .library: return "Library"
        case .search: return "Search"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .library: return "music.note.list"
        case .search: return "magnifyingglass"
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
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .songs: return "Songs"
        case .playlists: return "Playlists"
        case .genres: return "Genres"
        case .composers: return "Composers"
        case .folders: return "Folders"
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

    public var statusLine: String {
        switch self {
        case .idle:
            return "Ready to sync"
        case .searching:
            return "Looking for your Mac"
        case .pairing:
            return "Pairing with your Mac"
        case .syncing(let completed, let total, let bps, let title):
            let mbps = bps > 0 ? String(format: " · %.1f MB/s", bps / 1_048_576.0) : ""
            if let title, !title.isEmpty {
                return "Syncing \(completed) of \(total) · \(title)\(mbps)"
            }
            return "Syncing \(completed) of \(total)\(mbps)"
        case .pausedBackground(let remaining):
            return remaining > 0
                ? "Paused, open SonoKeep to finish (\(remaining) left)"
                : "Paused, open SonoKeep to finish"
        case .storageFull(let needed, _):
            let mb = max(1, Int((Double(needed) / 1_048_576.0).rounded(.up)))
            return "Not enough space. Free \(mb) MB to continue"
        case .error(let msg):
            return msg
        }
    }
}

/// Shared format & output route telemetry displayed in Now Playing.
public struct MobilePlaybackTelemetry: Equatable, Sendable {
    public var codecName: String
    public var bitDepth: Int
    public var sampleRateHz: Int
    public var outputRouteName: String
    public var outputRouteKind: AudioOutputRouteKind
    public var replayGainDB: Double?

    public init(
        codecName: String = "",
        bitDepth: Int = 0,
        sampleRateHz: Int = 0,
        outputRouteName: String = "iPhone Speaker",
        outputRouteKind: AudioOutputRouteKind = .speaker,
        replayGainDB: Double? = nil
    ) {
        self.codecName = codecName
        self.bitDepth = bitDepth
        self.sampleRateHz = sampleRateHz
        self.outputRouteName = outputRouteName
        self.outputRouteKind = outputRouteKind
        self.replayGainDB = replayGainDB
    }

    public var formattedBadge: String {
        var parts: [String] = []
        if !codecName.isEmpty { parts.append(codecName) }
        if bitDepth > 0 && sampleRateHz > 0 {
            let khz = Double(sampleRateHz) / 1000.0
            let khzText = khz.truncatingRemainder(dividingBy: 1) == 0
                ? String(format: "%.0f kHz", khz)
                : String(format: "%.1f kHz", khz)
            parts.append("\(bitDepth)-bit / \(khzText)")
        } else if sampleRateHz > 0 {
            parts.append(String(format: "%.1f kHz", Double(sampleRateHz) / 1000.0))
        }
        if !outputRouteName.isEmpty {
            parts.append(outputRouteName)
        }
        return parts.joined(separator: " · ")
    }
}

/// Cross-module notifications for lightweight coordination without tight coupling.
public extension Notification.Name {
    static let sonoKeepMobileLibraryDidChange = Notification.Name("audio.sonokeep.mobile.libraryDidChange")
    static let sonoKeepMobilePlaybackCommand = Notification.Name("audio.sonokeep.mobile.playbackCommand")
    static let sonoKeepMobileSyncStateDidChange = Notification.Name("audio.sonokeep.mobile.syncStateDidChange")
    static let sonoKeepMobileOpenImportSheet = Notification.Name("audio.sonokeep.mobile.openImportSheet")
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
