import Combine
import Foundation
import ImageIO
import SonoKeepCore
import SonoKeepMetadata
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

// MARK: - Library Grouping Models

public struct MobileArtistGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let albums: [GroupedAlbum]
    let songs: [SharedSong]
    public let artworkHash: String?
    /// Copies every song. To count them or to show rows, `songs` is enough.
    public var tracks: [Track] { songs.map(\.song) }

    public init(
        id: String,
        name: String,
        albums: [GroupedAlbum],
        tracks: [Track],
        artworkHash: String?
    ) {
        self.init(id: id, name: name, albums: albums, songs: tracks.map { SharedSong($0) }, artworkHash: artworkHash)
    }

    init(id: String, name: String, albums: [GroupedAlbum], songs: [SharedSong], artworkHash: String?) {
        self.id = id
        self.name = name
        self.albums = albums
        self.songs = songs
        self.artworkHash = artworkHash
    }
}

public struct MobileCategoryGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let albums: [GroupedAlbum]
    let songs: [SharedSong]
    public let artworkHash: String?
    /// Copies every song. To count them or to show rows, `songs` is enough.
    public var tracks: [Track] { songs.map(\.song) }

    public init(
        id: String,
        name: String,
        albums: [GroupedAlbum],
        tracks: [Track],
        artworkHash: String?
    ) {
        self.init(id: id, name: name, albums: albums, songs: tracks.map { SharedSong($0) }, artworkHash: artworkHash)
    }

    init(id: String, name: String, albums: [GroupedAlbum], songs: [SharedSong], artworkHash: String?) {
        self.id = id
        self.name = name
        self.albums = albums
        self.songs = songs
        self.artworkHash = artworkHash
    }
}

public struct MobileFolderNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let isLinkedSource: Bool
    public let subfolders: [MobileFolderNode]
    let songs: [SharedSong]
    public let totalTrackCount: Int
    /// Copies every song. To count them or to show rows, `songs` is enough.
    public var tracks: [Track] { songs.map(\.song) }

    public init(
        id: String,
        name: String,
        path: String,
        isLinkedSource: Bool = false,
        subfolders: [MobileFolderNode],
        tracks: [Track],
        totalTrackCount: Int
    ) {
        self.init(
            id: id, name: name, path: path, isLinkedSource: isLinkedSource, subfolders: subfolders,
            songs: tracks.map { SharedSong($0) }, totalTrackCount: totalTrackCount
        )
    }

    init(
        id: String, name: String, path: String, isLinkedSource: Bool, subfolders: [MobileFolderNode],
        songs: [SharedSong], totalTrackCount: Int
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isLinkedSource = isLinkedSource
        self.subfolders = subfolders
        self.songs = songs
        self.totalTrackCount = totalTrackCount
    }

    /// Flattens all tracks in this folder and all descendant folders in display order.
    public var allTracksRecursive: [Track] { allSongsRecursive.map(\.song) }

    var allSongsRecursive: [SharedSong] {
        var result = songs
        for child in subfolders {
            result.append(contentsOf: child.allSongsRecursive)
        }
        return result
    }
}

// MARK: - Single & Batch Tag Edit Draft

public enum MobileTagFieldUpdate<Value: Sendable & Hashable>: Sendable, Hashable {
    case unchanged
    case set(Value)
}

public struct MobileTagEditDraft: Sendable, Hashable {
    public var title: MobileTagFieldUpdate<String> = .unchanged
    public var artists: MobileTagFieldUpdate<[String]> = .unchanged
    public var album: MobileTagFieldUpdate<String> = .unchanged
    public var albumArtists: MobileTagFieldUpdate<[String]> = .unchanged
    public var composers: MobileTagFieldUpdate<[String]> = .unchanged
    public var genres: MobileTagFieldUpdate<[String]> = .unchanged
    public var year: MobileTagFieldUpdate<Int?> = .unchanged
    public var trackNumber: MobileTagFieldUpdate<Int?> = .unchanged
    public var trackTotal: MobileTagFieldUpdate<Int?> = .unchanged
    public var discNumber: MobileTagFieldUpdate<Int?> = .unchanged
    public var discTotal: MobileTagFieldUpdate<Int?> = .unchanged
    public var isCompilation: MobileTagFieldUpdate<Bool> = .unchanged
    public var work: MobileTagFieldUpdate<String?> = .unchanged
    public var movement: MobileTagFieldUpdate<String?> = .unchanged
    public var movementNumber: MobileTagFieldUpdate<Int?> = .unchanged
    public var movementTotal: MobileTagFieldUpdate<Int?> = .unchanged
    public var conductors: MobileTagFieldUpdate<[String]> = .unchanged
    public var orchestra: MobileTagFieldUpdate<String?> = .unchanged
    public var lyricsPlain: MobileTagFieldUpdate<String?> = .unchanged
    public var lyricsSyncedLRC: MobileTagFieldUpdate<String?> = .unchanged
    public var replacementArtworkData: Data? = nil
    public var removeArtwork: Bool = false

    public init() {}

    public var hasChanges: Bool {
        title != .unchanged
            || artists != .unchanged
            || album != .unchanged
            || albumArtists != .unchanged
            || composers != .unchanged
            || genres != .unchanged
            || year != .unchanged
            || trackNumber != .unchanged
            || trackTotal != .unchanged
            || discNumber != .unchanged
            || discTotal != .unchanged
            || isCompilation != .unchanged
            || work != .unchanged
            || movement != .unchanged
            || movementNumber != .unchanged
            || movementTotal != .unchanged
            || conductors != .unchanged
            || orchestra != .unchanged
            || lyricsPlain != .unchanged
            || lyricsSyncedLRC != .unchanged
            || replacementArtworkData != nil
            || removeArtwork
    }

    /// True when at least one edited field can change album grouping, album ID, or `AlbumReleaseType`.
    var affectsAlbumGroupingOrReleaseType: Bool {
        album != .unchanged
            || albumArtists != .unchanged
            || artists != .unchanged
            || isCompilation != .unchanged
            || discNumber != .unchanged
            || discTotal != .unchanged
            || trackTotal != .unchanged
            || work != .unchanged
            || movement != .unchanged
    }
}

// MARK: - Empty State Actions

public enum MobileEmptyStateAction: String, CaseIterable, Identifiable, Sendable, Hashable {
    case fromMac
    case fromFiles
    case trySampleMusic

    public var id: String { rawValue }
}

// MARK: - Formatting Helpers

public enum MobileLibraryFormatting {
    public static func trackDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(clamped: seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        let secStr = secs < 10 ? "0\(secs)" : "\(secs)"
        if hours > 0 {
            let minStr = minutes < 10 ? "0\(minutes)" : "\(minutes)"
            return "\(hours):\(minStr):\(secStr)"
        }
        return "\(minutes):\(secStr)"
    }

    public static func totalDurationSummary(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return String(localized: "0 min") }
        let totalMinutes = max(1, Int(clamped: (seconds / 60.0).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return String(localized: "\(hours) hr \(minutes) min")
        }
        if hours > 0 {
            return String(localized: "\(hours) hr")
        }
        return String(localized: "\(minutes) min")
    }

    public static func songCountLabel(_ count: Int) -> String {
        count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs")
    }

    public static func playlistCountSummary(localCount: Int, totalCount: Int) -> String {
        if totalCount > localCount {
            return String(localized: "\(localCount) of \(totalCount) songs on device")
        }
        return songCountLabel(localCount)
    }

    public static func albumCountLabel(_ count: Int) -> String {
        count == 1 ? String(localized: "1 album") : String(localized: "\(count) albums")
    }

    public static func formatSummary(for album: GroupedAlbum) -> String {
        var parts: [String] = []
        if let first = album.tracks.first {
            let codecs = Set(album.tracks.map { $0.format.displayName })
            if codecs.count == 1 {
                parts.append(first.format.displayName)
            } else {
                parts.append(String(localized: "Mixed Formats"))
            }
            if album.isHiRes {
                let maxDepth = album.tracks.map(\.bitDepth).max() ?? first.bitDepth
                let maxRate = album.tracks.map(\.sampleRate).max() ?? first.sampleRate
                let khz = maxRate % 1000 == 0
                    ? "\(maxRate / 1000) kHz"
                    : shownNumber("%.1f kHz", Double(maxRate) / 1000.0)
                parts.append(String(localized: "\(maxDepth)-bit / \(khz) Hi-Res"))
            } else if album.isLossless {
                let maxDepth = album.tracks.map(\.bitDepth).max() ?? first.bitDepth
                let maxRate = album.tracks.map(\.sampleRate).max() ?? first.sampleRate
                let khz = maxRate % 1000 == 0
                    ? "\(maxRate / 1000) kHz"
                    : shownNumber("%.1f kHz", Double(maxRate) / 1000.0)
                parts.append(String(localized: "\(maxDepth)-bit / \(khz) Lossless"))
            } else if first.bitrateKbps > 0 {
                parts.append("\(first.bitrateKbps) kbps")
            }
        }
        parts.append(songCountLabel(album.trackCount))
        parts.append(totalDurationSummary(album.totalDurationSeconds))
        return parts.joined(separator: " · ")
    }

    public static func stars(fromRating rating: Int) -> Int {
        max(0, min(5, Int((Double(max(0, min(100, rating))) / 20.0).rounded())))
    }

    public static func rawRating(fromStars stars: Int) -> Int {
        max(0, min(5, stars)) * 20
    }

    public static func parseMultiValueTag(_ raw: String) -> [String] {
        raw.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

enum MobileSearchFilter: String, CaseIterable, Sendable {
    case all = "All"
    case lossless = "Lossless"
    case hiRes = "Hi-Res"
    case loved = "Loved"
    case hasLyrics = "Has Lyrics"

    func accepts(_ track: Track) -> Bool {
        switch self {
        case .all: true
        case .lossless: track.isLossless || track.format.isLossless
        case .hiRes: track.computedIsHiRes
        case .loved: track.isLoved
        case .hasLyrics: track.hasLyrics
        }
    }
}

// MARK: - Home Section Customization & M3U Import Models

public enum MobileHomeSectionDisplayStyle: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case shelf
    case compactList
    case largeCover

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shelf: return String(localized: "Shelf")
        case .compactList: return String(localized: "Compact List")
        case .largeCover: return String(localized: "Large Cover")
        }
    }

    public var systemImage: String {
        switch self {
        case .shelf: return "rectangle.grid.1x2"
        case .compactList: return "list.bullet"
        case .largeCover: return "square.grid.2x2"
        }
    }
}

public enum MobileHomeTimeOfDayRule: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case always
    case morning
    case afternoon
    case eveningNight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .always: return String(localized: "Always")
        case .morning: return String(localized: "Morning")
        case .afternoon: return String(localized: "Afternoon")
        case .eveningNight: return String(localized: "Evening / Night")
        }
    }

    public var systemImage: String {
        switch self {
        case .always: return "clock"
        case .morning: return "sunrise"
        case .afternoon: return "sun.max"
        case .eveningNight: return "moon.stars"
        }
    }

    public func matches(date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        switch self {
        case .always: return true
        case .morning: return (5..<12).contains(hour)
        case .afternoon: return (12..<18).contains(hour)
        case .eveningNight: return hour >= 18 || hour < 5
        }
    }
}

public struct MobileHomeSectionPresentation: Codable, Sendable, Hashable {
    public var displayStyle: MobileHomeSectionDisplayStyle
    public var timeOfDayRule: MobileHomeTimeOfDayRule

    public init(
        displayStyle: MobileHomeSectionDisplayStyle = .shelf,
        timeOfDayRule: MobileHomeTimeOfDayRule = .always
    ) {
        self.displayStyle = displayStyle
        self.timeOfDayRule = timeOfDayRule
    }
}

public enum MobilePinnedHomeSource: Codable, Sendable, Hashable {
    case manualPlaylist(UUID)
    case folder(path: String, title: String)

    public var stableID: String {
        switch self {
        case .manualPlaylist(let id): return "pinned-playlist-\(id.uuidString)"
        case .folder(let path, _): return "pinned-folder-\(path)"
        }
    }
}

public struct MobilePinnedHomeSection: Codable, Identifiable, Sendable, Hashable {
    public var id: String { source.stableID }
    public var source: MobilePinnedHomeSource
    public var title: String
    public var isVisible: Bool
    public var displayStyle: MobileHomeSectionDisplayStyle
    public var timeOfDayRule: MobileHomeTimeOfDayRule

    public init(
        source: MobilePinnedHomeSource,
        title: String,
        isVisible: Bool = true,
        displayStyle: MobileHomeSectionDisplayStyle = .shelf,
        timeOfDayRule: MobileHomeTimeOfDayRule = .always
    ) {
        self.source = source
        self.title = title
        self.isVisible = isVisible
        self.displayStyle = displayStyle
        self.timeOfDayRule = timeOfDayRule
    }
}

public struct MobileHomeCustomizationStore: Codable, Sendable, Hashable {
    public var presentationsBySectionID: [String: MobileHomeSectionPresentation]
    public var pinnedSections: [MobilePinnedHomeSection]

    public init(
        presentationsBySectionID: [String: MobileHomeSectionPresentation] = [:],
        pinnedSections: [MobilePinnedHomeSection] = []
    ) {
        self.presentationsBySectionID = presentationsBySectionID
        self.pinnedSections = pinnedSections
    }

    public func presentation(for sectionID: String) -> MobileHomeSectionPresentation {
        presentationsBySectionID[sectionID] ?? MobileHomeSectionPresentation()
    }

    /// Pinned folders are remembered by their path, so the pins have to follow a folder that was renamed or moved.
    mutating func follow(from oldRoot: String, to newRoot: String) {
        for index in pinnedSections.indices {
            guard case .folder(let path, let title) = pinnedSections[index].source,
                  path == oldRoot || path.hasPrefix(oldRoot + "/") else { continue }
            pinnedSections[index].source = .folder(path: newRoot + path.dropFirst(oldRoot.count), title: title)
        }
    }
}

public struct MobileM3UImportResult: Sendable, Equatable {
    public let playlistName: String
    public let matchedTrackIDs: [UUID]
    public let unmatchedCount: Int

    public init(playlistName: String, matchedTrackIDs: [UUID], unmatchedCount: Int) {
        self.playlistName = playlistName
        self.matchedTrackIDs = matchedTrackIDs
        self.unmatchedCount = unmatchedCount
    }
}

private struct BoundedTopK<Key> {
    let limit: Int
    private(set) var heap: [Key] = []

    init(limit: Int, estimatedCount: Int = 0) {
        self.limit = max(0, limit)
        if self.limit > 0 {
            self.heap.reserveCapacity(min(self.limit, max(1, estimatedCount)))
        }
    }

    @inline(__always)
    mutating func push(_ candidate: Key, precedes: (Key, Key) -> Bool) {
        guard limit > 0 else { return }
        if heap.count < limit {
            heap.append(candidate)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) >> 1
                if precedes(heap[parent], heap[child]) {
                    heap.swapAt(parent, child)
                    child = parent
                } else { break }
            }
        } else if precedes(candidate, heap[0]) {
            heap[0] = candidate
            var parent = 0
            let n = heap.count
            while true {
                let left = (parent << 1) + 1
                if left >= n { break }
                var worst = parent
                if precedes(heap[worst], heap[left]) { worst = left }
                let right = left + 1
                if right < n && precedes(heap[worst], heap[right]) { worst = right }
                if worst == parent { break }
                heap.swapAt(parent, worst)
                parent = worst
            }
        }
    }

    mutating func sorted(by precedes: (Key, Key) -> Bool) -> [Key] {
        heap.sort(by: precedes)
        return heap
    }
}

// MARK: - MobileLibraryStore

@MainActor
public final class MobileLibraryStore: ObservableObject {
    private static let homeConfigDefaultsKey = "audio.sonokeep.mobile.homeSectionConfig.v1"
    private static let homeCustomizationDefaultsKey = "audio.sonokeep.mobile.homeCustomization.v1"
    private static let cosmeticsDefaultsKey = "audio.sonokeep.mobile.cosmeticPreferences.v1"
    private static let recentSearchesDefaultsKey = "audio.sonokeep.mobile.recentSearches.v1"
    private static let widgetAccentDefaultsKey = "audio.sonokeep.mobile.activeAccentRawValue.v1"
    private static let groupArtistsByTrackArtistKey = "audio.sonokeep.mobile.groupArtistsByTrackArtist.v1"
    private static let splitMultiValueArtistsKey = "audio.sonokeep.mobile.splitMultiValueArtists.v1"

    public let database: LibraryDatabase
    public let artworkCache: MobileArtworkCache
    public let albumNotesStore: LocalAlbumNotesStore
    private let musicDirectoryURL: URL
    private let userDefaults: UserDefaults
    private let originDeviceID: String
    private let isInMemoryStore: Bool

    /// Not `@Published`, because that copies all songs when one of them changes: at 50,000 songs more than 50 MB for
    /// each heart. Whoever writes to `allTracks` calls `objectWillChange.send()` first.
    public var tracks: [Track] { allTracks }
    private var allTracks: [Track] = []
    private var lovedSongsInOrder: [Track]?
    /// Count of full-library scans performed by `allLovedTracks` (for work-counting regression tests).
    internal private(set) var allLovedTracksScanCountForTesting: Int = 0
    /// Count of album-grid slots inspected by the latest `applySurgicalTrackPatches` call.
    internal private(set) var lastAlbumGridPatchStepsForTesting: Int = 0
    /// Count of group/album elements updated by the latest `applySurgicalTrackPatches` call.
    internal private(set) var lastSurgicalGroupPatchStepsForTesting: Int = 0

    /// Every loved song in the order of the library. The page of loved songs asks for it whenever it is drawn, so the
    /// library is only gone through again after a reload or a love change.
    var allLovedTracks: [Track] {
        if let lovedSongsInOrder { return lovedSongsInOrder }
        allLovedTracksScanCountForTesting &+= 1
        let loved = allTracks.filter(\.isLoved)
        lovedSongsInOrder = loved
        return loved
    }
    @Published public private(set) var groupedAlbums: [GroupedAlbum] = []
    @Published public private(set) var artists: [MobileArtistGroup] = []
    @Published public private(set) var genres: [MobileCategoryGroup] = []
    @Published public private(set) var composers: [MobileCategoryGroup] = []
    @Published public private(set) var folders: [MobileFolderNode] = []
    @Published public private(set) var sources: [LibrarySource] = []
    @Published public private(set) var manualPlaylists: [ManualPlaylist] = []
    @Published public private(set) var smartPlaylists: [SmartPlaylist] = []
    @Published public private(set) var savedQueues: [SavedQueue] = []
    @Published public var homeConfig: HomeSectionConfig {
        didSet {
            persistHomeConfig(homeConfig)
        }
    }
    @Published public var homeCustomization: MobileHomeCustomizationStore {
        didSet {
            persistHomeCustomization(homeCustomization)
        }
    }
    @Published public var groupArtistsByTrackArtist: Bool {
        didSet {
            userDefaults.set(groupArtistsByTrackArtist, forKey: Self.groupArtistsByTrackArtistKey)
            rebuildArtistGroupsInPlace()
        }
    }
    @Published public var splitMultiValueArtists: Bool {
        didSet {
            userDefaults.set(splitMultiValueArtists, forKey: Self.splitMultiValueArtistsKey)
            rebuildArtistGroupsInPlace()
        }
    }
    @Published public private(set) var playHistoryStats: ListeningStatsSummary = ListeningStatsSummary()
    @Published public private(set) var thisTimeLastYearTracks: [Track] = []
    @Published public var cosmetics: CosmeticPreferences {
        didSet {
            persistCosmetics(cosmetics)
        }
    }
    @Published public private(set) var recentSearches: [String] = []
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var hasCompletedInitialLoad: Bool = false
    @Published public private(set) var hasHiResTracks: Bool = false
    @Published public private(set) var lastErrorMessage: String?
    @Published public private(set) var searchIndexVersion: Int = 0
    @Published public private(set) var artistsVersion: Int = 0
    @Published public private(set) var trackStatsVersion: Int = 0
    @Published public private(set) var playlistMutationVersion: Int = 0
    @Published private(set) var lovedVersion = 0
    @Published private(set) var smartMembershipVersion = 0
    @Published public private(set) var nowPlayingTrackID: UUID?
    @Published public private(set) var isPlaybackPlaying: Bool = false

    public var isEmpty: Bool {
        tracks.isEmpty
    }

    let musicLibraryID = UUID()
    var musicScanInProgress = false
    @Published private(set) var flightReceipt: FlightReceipt?
    public var hasSampleMusicImported: Bool {
        guard let receipt = flightReceipt, receipt.entries.count == 7 else { return false }
        return receipt.entries.allSatisfy { entry in
            guard let track = tracksByID[entry.trackID] else { return false }
            return track.contentSHA256 == entry.contentDigest && !track.isOffline && !track.isCorrupt
        }
    }

    // Playback integration closures (wired via attachPlaybackController or directly by SonoKeepMobileApp)
    public var onPlayTracks: (([Track], Int) async -> Void)?
    public var onEnqueueNext: (([Track]) -> Void)?
    public var onEnqueueLast: (([Track]) -> Void)?
    public var onSwitchSavedQueue: ((UUID) async -> Void)?
    /// Home has no place for a problem of the player, so the window shows it.
    var onSavedQueueProblem: @MainActor (String) -> Void = { MobileIntentRouter.shared.queueResumeError = $0 }
    public var onDeleteSavedQueue: ((UUID) async -> Void)?
    public var onTrackUpdated: ((Track) -> Void)?
    /// For several songs at once, so the player looks through its queue once instead of once per song.
    var onTracksUpdated: (([Track]) -> Void)?
    public var onTracksDeleted: ((Set<UUID>) -> Void)?
    /// For songs that left the library without being removed in it: a sync, an unlinked folder, a deleted file.
    var onTracksGone: ((Set<UUID>) -> Void)?
    /// Runs while the songs are still in the library.
    var beforeTracksDeleted: ((Set<UUID>) async -> Void)?

    /// Tag edits that can still be undone. Watched only by the views that offer it.
    let tagUndo = MobileTagUndoHistory()

    private var playbackStateCancellables: Set<AnyCancellable> = []

    private var tracksByID = SongTable() {
        // Without the old value here, one song still changes in place.
        didSet {
            songsVersion &+= 1
        }
    }
    /// What the rows of the playlists show. They ask at every play and pause, and a playlist can hold the whole library.
    private var playlistSummaries: [UUID: (trackIDs: [UUID], count: Int, coverID: UUID?)] = [:]
    /// Counts the changes of the songs, for pages that keep what they worked out about them.
    private(set) var songsVersion = 0
    private var trackIndexByID: [UUID: Int] = [:]
    private var albumsByID: [String: GroupedAlbum] = [:]
    private var albumIndexByID: [String: Int] = [:]
    private var albumTitleRanks: [String: Int] = [:]
    private var albumIDByTrackID: [UUID: String] = [:]
    private var artistsByID: [String: MobileArtistGroup] = [:]
    private var artistsByFuzzyName: [String: MobileArtistGroup] = [:]
    private var artistIndexByID: [String: Int] = [:]
    private var artistKeysByTrackID: [UUID: [String]] = [:]
    private var genresByID: [String: MobileCategoryGroup] = [:]
    private var genresByFuzzyName: [String: MobileCategoryGroup] = [:]
    private var genreIndexByID: [String: Int] = [:]
    private var genreKeysByTrackID: [UUID: [String]] = [:]
    private var composersByID: [String: MobileCategoryGroup] = [:]
    private var composersByFuzzyName: [String: MobileCategoryGroup] = [:]
    private var composerIndexByID: [String: Int] = [:]
    private var composerKeysByTrackID: [UUID: [String]] = [:]
    private var foldersByPath: [String: MobileFolderNode] = [:]
    private var folderPathsByTrackID: [UUID: [String]] = [:]
    private var sourceNamesByID: [UUID: String] = [:]
    private var smartPlaylistTracksByID: [UUID: [SharedSong]] = [:] {
        didSet {
            shownSmartPlaylist = nil
            shownSmartPlaylistShared = nil
        }
    }
    /// The songs of the smart playlist asked for last. Its page asks again each time it is drawn.
    private var shownSmartPlaylist: (id: UUID, songs: [Track], seconds: Double)?
    private var shownSmartPlaylistShared: (id: UUID, songs: [SharedSong], seconds: Double)?
    struct CachedSongListResult {
        let query: SongListQuery
        let tracks: [Track]
        let indexByID: [UUID: Int]
        let anchors: [AlphabetIndexAnchor]
    }

    struct CachedAlbumGridResult {
        let query: AlbumGridQuery
        let albums: [GroupedAlbum]
        let anchors: [AlphabetIndexAnchor]
        let indexByID: [String: Int]?

        init(
            query: AlbumGridQuery,
            albums: [GroupedAlbum],
            anchors: [AlphabetIndexAnchor],
            indexByID: [String: Int]? = nil
        ) {
            self.query = query
            self.albums = albums
            self.anchors = anchors
            self.indexByID = indexByID
        }
    }

    private var surgicalPatchLog: [(before: Int, after: Int, ids: [UUID])] = []

    /// Returns the track IDs changed purely by surgical patches since `version`, or `nil` if a reload occurred
    /// or the bounded history rolled over and callers must perform a full rebuild.
    func patchedTrackIDs(since version: Int) -> Set<UUID>? {
        if version == songsVersion { return [] }
        guard let first = surgicalPatchLog.first, version >= first.before else { return nil }
        var expected = version
        var ids = Set<UUID>()
        var started = false
        for entry in surgicalPatchLog {
            if entry.after <= version { continue }
            if !started {
                guard entry.before <= version else { return nil }
                started = true
            } else if entry.before != expected {
                return nil
            }
            ids.formUnion(entry.ids)
            expected = entry.after
        }
        return started && expected == songsVersion ? ids : nil
    }

    var cachedSongListResult: CachedSongListResult?
    let songNameOrder = SongNameOrder()
    var cachedAlbumGridResult: CachedAlbumGridResult?

    private struct HomeShelfCacheKey: Equatable {
        let searchIndexVersion: Int
        let lovedVersion: Int
        let trackStatsVersion: Int
        let smartMembershipVersion: Int
        let totalPlays: Int
        let mutationRevision: Int
        let hourBucket: Int
    }

    private static let persistenceQueue = DispatchQueue(label: "audio.sonokeep.mobile.library.persistence", qos: .utility)

    private var reloadTask: Task<ReloadSnapshot, Error>?
    private var rebuildArtistsTask: Task<Void, Never>?
    private var rebuildArtistsGeneration: UInt64 = 0
    /// Counts changes to songs in memory, so work done from an older copy is noticed.
    private var songChangeCount: UInt64 = 0
    /// Counts deleted saved queues, so a reload that read them before notices.
    private var savedQueueDeletions: UInt64 = 0
    private var statsRefreshTask: Task<Void, Never>?
    private var statsRefreshGeneration: UInt64 = 0
    private var backgroundPatchRecomputeTask: Task<Void, Never>?
    private var backgroundPatchRecomputeGeneration: UInt64 = 0
    /// The task above still has caches or smart playlists to work out. A later change that cancels it has to do it instead.
    private var smartPlaylistsAwaitRefresh = false
    private var lovedCacheAwaitsRefresh = false
    private var playCachesAwaitRefresh = false
    private var favoriteArtistsAwaitRefresh = false
    /// Smart playlists whose songs still have to be looked up. The next change stops the work under way, and then takes them over.
    private var smartIDsAwaitingRefresh: Set<UUID> = []
    private var backgroundSmartRefreshTask: Task<Void, Never>?
    private var backgroundSmartRefreshGeneration: UInt64 = 0

    private var homeShelfMutationRevision: Int = 0
    private var homeShelfCacheKey: HomeShelfCacheKey?
    private var cachedHomeAlbumShelves: [HomeSectionItem: [GroupedAlbum]] = [:]
    private var cachedHomeTrackShelves: [HomeSectionItem: [Track]] = [:]
    private var cachedHomeArtistShelves: [HomeSectionItem: [MobileArtistGroup]] = [:]
    private var cachedHomeSavedQueueShelves: [HomeSectionItem: [SavedQueue]] = [:]
    private var cachedFavoriteArtistsByLimit: [Int: [MobileArtistGroup]] = [:]
    private var cachedHomePlaylistPreviews: [UUID: (songs: [Track], count: Int)] = [:]

    private var cachedRecentlyAddedAlbums: [GroupedAlbum] = []
    private var cachedRecentlyAddedTracks: [Track] = []
    private var cachedRecentlyPlayedTracks: [Track] = []
    private var cachedMostPlayedTracks: [Track] = []
    private var cachedLovedTracks: [Track] = []
    private var cachedContinueListeningTracks: [Track] = []
    private var cachedFavoriteArtists: [MobileArtistGroup] = []
    private var fuzzyIndex: FuzzyLibrarySearchIndex = FuzzyLibrarySearchIndex(tracks: [], playlists: [])
    private let smartEvaluator = SmartPlaylistEvaluator()
    /// Smart playlists in random order are drawn once per start of the app. They are worked out anew after each heart,
    /// rating and play, and without this the page showed other songs each time.
    nonisolated static let randomOrderSeed = UInt64.random(in: UInt64.min...UInt64.max)
    private let randomOrderSeed = MobileLibraryStore.randomOrderSeed
    private var notificationCancellable: AnyCancellable?
    private var trackDeltaCancellable: AnyCancellable?
    private var folderMoveCancellable: AnyCancellable?
    private var memoryWarningCancellable: AnyCancellable?
    private var newDayCancellable: AnyCancellable?
    private var playRequests = 0
    private var activeReloadGeneration: UInt64 = 0
    private var libraryChangeReloadTask: Task<Void, Never>?
    private var hasUnseenLibraryChange = false
    /// Songs with a new heart, rating, play, resume position, or volume since the last reload. Lists on screen keep the copy they were made with.
    private var trackIDsNewerThanLists: Set<UUID> = []
    /// Songs rated, loved, played, resumed, or ReplayGain-analyzed while a reload was reading the library.
    private var trackIDsPatchedDuringReload: Set<UUID> = []
    /// Songs that were loved, rated or played before the library had them, for example in Now Playing right after the start.
    private var trackIDsUnknownDuringReload: Set<UUID> = []
    /// Songs whose resume position was explicitly patched (set or cleared) while a reload was reading the library.
    private var resumePositionPatchedDuringReload: Set<UUID> = []
    /// Songs whose ReplayGain track gain was explicitly patched while a reload was reading the library.
    private var replayGainDbPatchedDuringReload: Set<UUID> = []
    /// Songs whose ReplayGain track peak was explicitly patched while a reload was reading the library.
    private var replayGainPeakPatchedDuringReload: Set<UUID> = []
    /// Test hook invoked on `@MainActor` after `reload()` finishes reading SQLite and before it commits the snapshot.
    internal var onReloadBeforeCommitForTesting: (@MainActor () -> Void)?
    /// Test hook awaited after `reload()` read SQLite and before it asks what changed meanwhile.
    internal var onReloadReadForTesting: (@MainActor () async -> Void)?
    private var hasCheckedRelocatedContainerPaths = false

    public init(
        database: LibraryDatabase,
        inMemory: Bool = false,
        artworkCache: MobileArtworkCache = .shared,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        userDefaults: UserDefaults? = nil,
        originDeviceID: String = "ios-local"
    ) {
        self.database = database
        self.isInMemoryStore = inMemory || database.databaseURL == nil
        if self.isInMemoryStore {
            let tempNotesURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("sonokeep-album-notes-\(UUID().uuidString).json")
            self.albumNotesStore = LocalAlbumNotesStore(storageURL: tempNotesURL)
        } else {
            let sharedNotesURL = MobileAppGroup.containerURL
                .appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
            LocalAlbumNotesStore.migrateLegacyFileIfNeeded(
                from: LocalAlbumNotesStore.defaultStorageURL,
                to: sharedNotesURL
            )
            self.albumNotesStore = LocalAlbumNotesStore(storageURL: sharedNotesURL)
        }

        self.artworkCache = artworkCache
        self.musicDirectoryURL = musicDirectoryURL
        self.userDefaults = userDefaults ?? UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard
        self.originDeviceID = originDeviceID
        self.homeConfig = Self.loadHomeConfig(from: self.userDefaults)
        self.homeCustomization = Self.loadHomeCustomization(from: self.userDefaults)
        self.groupArtistsByTrackArtist = self.userDefaults.bool(forKey: Self.groupArtistsByTrackArtistKey)
        if self.userDefaults.object(forKey: Self.splitMultiValueArtistsKey) != nil {
            self.splitMultiValueArtists = self.userDefaults.bool(forKey: Self.splitMultiValueArtistsKey)
        } else {
            self.splitMultiValueArtists = true
        }
        self.cosmetics = Self.loadCosmetics(from: self.userDefaults)
        self.recentSearches = self.userDefaults.stringArray(forKey: Self.recentSearchesDefaultsKey) ?? []

        artworkCache.configure(database: self.database)

        notificationCancellable = NotificationCenter.default
            .publisher(for: .sonoKeepMobileLibraryDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self, (notification.object as? MobileLibraryStore) !== self else { return }
                self.reloadAfterLibraryChange()
            }

        trackDeltaCancellable = NotificationCenter.default
            .publisher(for: .sonoKeepMobileTrackMetadataDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self, (notification.object as? MobileLibraryStore) !== self else { return }
                self.applyTrackMetadataDeltaNotification(notification)
            }

        folderMoveCancellable = NotificationCenter.default
            .publisher(for: .sonoKeepMobileFolderDidMove)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self, let from = notification.userInfo?["from"] as? String,
                      let to = notification.userInfo?["to"] as? String else { return }
                var customization = self.homeCustomization
                customization.follow(from: from, to: to)
                if customization != self.homeCustomization { self.homeCustomization = customization }
            }

        // The sorted lists are whole copies of the library, kept so that Songs opens at once. A page on screen has its own.
        memoryWarningCancellable = NotificationCenter.default
            .publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.cachedSongListResult = nil
                self.cachedAlbumGridResult = nil
                self.shownSmartPlaylist = nil
                self.shownSmartPlaylistShared = nil
            }

        // "This Time Last Year" and rules such as "added in the last 7 days" are worked out while the library is read,
        // and the app can stay open for weeks. iOS tells a sleeping app about the new day when it is opened again.
        newDayCancellable = NotificationCenter.default
            .publisher(for: UIApplication.significantTimeChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { [weak self] in
                    await MobileBackgroundWork.waitUntilForeground()
                    guard let self, self.hasCompletedInitialLoad else { return }
                    self.reloadAfterLibraryChange()
                }
            }
    }

    public convenience init(
        inMemory: Bool = false,
        artworkCache: MobileArtworkCache = .shared,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        userDefaults: UserDefaults? = nil,
        originDeviceID: String = "ios-local"
    ) throws {
        let resolvedDatabase: LibraryDatabase
        let resolvedInMemory: Bool
        if inMemory {
            resolvedDatabase = try LibraryDatabase.inMemory()
            resolvedInMemory = true
        } else if let diskDB = try? LibraryDatabase(url: MobileAppGroup.databaseURL) {
            resolvedDatabase = diskDB
            resolvedInMemory = false
        } else {
            resolvedDatabase = try LibraryDatabase.inMemory()
            resolvedInMemory = true
        }
        self.init(
            database: resolvedDatabase,
            inMemory: resolvedInMemory,
            artworkCache: artworkCache,
            musicDirectoryURL: musicDirectoryURL,
            userDefaults: userDefaults,
            originDeviceID: originDeviceID
        )
    }

    /// Convenience helper for binding a concrete `MobilePlaybackControlling` service to store playback actions.
    public func attachPlaybackController<P: MobilePlaybackControlling>(_ controller: P) {
        onPlayTracks = { [weak controller] tracks, startIndex in
            guard let controller, !tracks.isEmpty else { return }
            let clamped = max(0, min(tracks.count - 1, startIndex))
            await controller.play(tracks: tracks, startingAt: clamped)
        }
        onEnqueueNext = { [weak controller] tracks in
            guard let controller, !tracks.isEmpty else { return }
            controller.enqueueNext(tracks)
        }
        onEnqueueLast = { [weak controller] tracks in
            guard let controller, !tracks.isEmpty else { return }
            controller.enqueueLast(tracks)
        }
        onSwitchSavedQueue = { [weak self, weak controller] queueID in
            guard let controller else { return }
            guard let player = controller as? MobilePlaybackController else {
                await controller.switchToSavedQueue(queueID)
                return
            }
            // Home shows a play button and "Resume Queue". Paused, also right after the start of the app, the queue was
            // only loaded and nothing was heard.
            await player.resumeSavedQueue(queueID)
            if let problem = player.queueError {
                player.clearQueueError()
                self?.onSavedQueueProblem(problem)
            }
        }
        onDeleteSavedQueue = { [weak controller] queueID in
            guard let controller else { return }
            await controller.deleteSavedQueue(queueID)
        }

        playbackStateCancellables.removeAll()
        if let concrete = controller as? MobilePlaybackController {
            nowPlayingTrackID = concrete.currentTrack?.id
            isPlaybackPlaying = concrete.isPlaying
            concrete.$currentTrack
                .map { $0?.id }
                .removeDuplicates()
                .sink { [weak self] id in
                    self?.nowPlayingTrackID = id
                }
                .store(in: &playbackStateCancellables)
            concrete.$isPlaying
                .removeDuplicates()
                .sink { [weak self] playing in
                    self?.isPlaybackPlaying = playing
                }
                .store(in: &playbackStateCancellables)
            // A queue can be deleted in the player too. Home must not go on offering it.
            var knownQueues = Set(concrete.savedQueues.map(\.id))
            concrete.$savedQueues
                .sink { [weak self] queues in
                    let ids = Set(queues.map(\.id))
                    let gone = knownQueues.subtracting(ids)
                    knownQueues = ids
                    if !gone.isEmpty { self?.forgetSavedQueues(gone) }
                }
                .store(in: &playbackStateCancellables)
            concrete.songsInLibrary = { [weak self] ids in
                guard let self, self.hasCompletedInitialLoad, !self.isEmpty else { return nil }
                return ids.compactMap { self.tracksByID[$0] }
            }
            onTrackUpdated = { [weak concrete] updated in
                concrete?.syncUpdatedTrack(updated)
            }
            onTracksUpdated = { [weak concrete] updated in
                concrete?.syncUpdatedTracks(updated)
            }
            onTracksDeleted = { [weak concrete] deletedIDs in
                concrete?.removeTracks(withIDs: deletedIDs)
            }
            onTracksGone = { [weak concrete] goneIDs in
                concrete?.removeTracks(withIDs: goneIDs)
            }
        }
    }

    public func clearError() {
        lastErrorMessage = nil
    }

    // MARK: - Reload & Derived Library Projections

    private struct ArtistGroupIndex: Sendable {
        let groups: [MobileArtistGroup]
        let byID: [String: MobileArtistGroup]
        let byFuzzyName: [String: MobileArtistGroup]
        let indexByID: [String: Int]
        let keysByTrackID: [UUID: [String]]
    }

    private struct CategoryGroupIndex: Sendable {
        let groups: [MobileCategoryGroup]
        let byID: [String: MobileCategoryGroup]
        let byFuzzyName: [String: MobileCategoryGroup]
        let indexByID: [String: Int]
        let keysByTrackID: [UUID: [String]]
    }

    private struct ReloadSnapshot: Sendable {
        let tracks: [Track]
        let tracksByID: SongTable
        let trackIndexByID: [UUID: Int]
        let hasHiResTracks: Bool
        let groupedAlbums: [GroupedAlbum]
        let albumsByID: [String: GroupedAlbum]
        let albumIndexByID: [String: Int]
        let albumTitleRanks: [String: Int]
        let albumIDByTrackID: [UUID: String]
        let artistIndex: ArtistGroupIndex
        let genreIndex: CategoryGroupIndex
        let composerIndex: CategoryGroupIndex
        let folders: [MobileFolderNode]
        let foldersByPath: [String: MobileFolderNode]
        let folderPathsByTrackID: [UUID: [String]]
        let sources: [LibrarySource]
        let sourceNamesByID: [UUID: String]
        let manualPlaylists: [ManualPlaylist]
        let smartPlaylists: [SmartPlaylist]
        let smartPlaylistTracksByID: [UUID: [SharedSong]]
        let savedQueues: [SavedQueue]
        let playHistoryStats: ListeningStatsSummary
        let thisTimeLastYearTracks: [Track]
        let recentlyAddedAlbums: [GroupedAlbum]
        let recentlyAddedTracks: [Track]
        let recentlyPlayedTracks: [Track]
        let mostPlayedTracks: [Track]
        let lovedTracks: [Track]
        let continueListeningTracks: [Track]
        let favoriteArtists: [MobileArtistGroup]
        let fuzzyIndex: FuzzyLibrarySearchIndex
    }

    /// The library that a reload replaced. Letting go of 50,000 songs and all their groups takes longer than a frame,
    /// so it happens on another thread.
    private final class ReplacedLibrary: @unchecked Sendable {
        private var parts: [Any]

        init(_ parts: [Any]) { self.parts = parts }

        func letGo() {
            DispatchQueue.global(qos: .utility).async { self.parts.removeAll() }
        }
    }

    /// Refreshes once for a burst of library changes. During a Wi-Fi transfer every song reports a change; restarting
    /// the refresh each time kept the phone busy and could leave new songs unseen until the transfer ended.
    private func reloadAfterLibraryChange() {
        hasUnseenLibraryChange = true
        guard libraryChangeReloadTask == nil else { return }
        libraryChangeReloadTask = Task { [weak self] in
            while let self, self.hasUnseenLibraryChange {
                self.hasUnseenLibraryChange = false
                await self.reload()
                guard self.hasUnseenLibraryChange else { break }
                try? await Task.sleep(for: .milliseconds(750))
            }
            self?.libraryChangeReloadTask = nil
        }
    }

    public func reload() async {
        reloadTask?.cancel()
        trackIDsPatchedDuringReload.removeAll()
        trackIDsUnknownDuringReload.removeAll()
        resumePositionPatchedDuringReload.removeAll()
        replayGainDbPatchedDuringReload.removeAll()
        replayGainPeakPatchedDuringReload.removeAll()
        rebuildArtistsTask?.cancel()
        rebuildArtistsGeneration &+= 1
        statsRefreshTask?.cancel()
        statsRefreshGeneration &+= 1
        activeReloadGeneration &+= 1
        let generation = activeReloadGeneration
        isLoading = true
        lastErrorMessage = nil

        let db = self.database
        let musicRootURL = self.musicDirectoryURL
        let musicRootPath = musicRootURL.path
        let shouldRepairContainerPaths = !self.hasCheckedRelocatedContainerPaths
        let byTrackArtist = self.groupArtistsByTrackArtist
        let splitMultiValue = self.splitMultiValueArtists
        let artistsGeneration = rebuildArtistsGeneration
        let statsGeneration = statsRefreshGeneration
        let playlistVersion = playlistMutationVersion
        let queueDeletions = savedQueueDeletions
        let seed = randomOrderSeed
        self.hasCheckedRelocatedContainerPaths = true

        let worker = Task.detached(priority: .userInitiated) { () throws -> ReloadSnapshot in
            try Task.checkCancellation()
            if shouldRepairContainerPaths {
                _ = await MobileTrackPathResolver.repairRelocatedFolders(in: db, musicDirectoryURL: musicRootURL)
            }
            try Task.checkCancellation()
            let inOrder = TrackSortSpec(field: "albumArtist", ascending: true)
            var readTracks = try await db.fetchAllTracks(sort: inOrder)
            if shouldRepairContainerPaths {
                let moved = await MobileTrackPathResolver.repairRelocatedSongs(
                    readTracks, in: db, musicDirectoryURL: musicRootURL
                )
                if moved > 0 {
                    readTracks.removeAll()
                    readTracks = try await db.fetchAllTracks(sort: inOrder)
                }
            }
            let allTracks = readTracks
            try Task.checkCancellation()
            let sources = try await db.fetchSources()
            let manual = try await db.fetchManualPlaylists()
            let smart = try await db.fetchSmartPlaylists()
            let queues = try await db.fetchSavedQueues()
            let stats = try await db.fetchListeningStats(topLimit: 25)
            try Task.checkCancellation()

            let now = Date()
            let calendar = Calendar.gregorianHere
            var lastYearHistoryIDs: [UUID] = []
            if let oneYearAgo = calendar.date(byAdding: .year, value: -1, to: now),
               let windowStart = calendar.date(byAdding: .day, value: -14, to: oneYearAgo),
               let windowEnd = calendar.date(byAdding: .day, value: 14, to: oneYearAgo) {
                let entries = (try? await db.fetchPlayHistory(from: windowStart, to: windowEnd, limit: 200)) ?? []
                var seen = Set<UUID>()
                for entry in entries where seen.insert(entry.trackID).inserted {
                    lastYearHistoryIDs.append(entry.trackID)
                }
            }
            try Task.checkCancellation()

            let byID = SongTable(allTracks)
            var indexByID: [UUID: Int] = [:]
            indexByID.reserveCapacity(allTracks.count)
            var hasHiRes = false
            var continueListening: [Track] = []
            for (idx, t) in allTracks.enumerated() {
                indexByID[t.id] = idx
                if !hasHiRes && Self.isEffectiveHiRes(t) {
                    hasHiRes = true
                }
                if Self.isUnfinishedTrack(t) {
                    continueListening.append(t)
                }
            }
            if continueListening.count > 1 {
                continueListening.sort { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
            }

            let grouped = AlbumGrouper.group(tracks: allTracks)
            try Task.checkCancellation()
            var albumMap: [String: GroupedAlbum] = [:]
            albumMap.reserveCapacity(grouped.count)
            var albumIdxMap: [String: Int] = [:]
            albumIdxMap.reserveCapacity(grouped.count)
            var albumIDs: [UUID: String] = [:]
            albumIDs.reserveCapacity(allTracks.count)
            for (idx, album) in grouped.enumerated() {
                albumMap[album.id] = album
                albumIdxMap[album.id] = idx
                for track in album.tracks { albumIDs[track.id] = album.id }
            }

            // Build metadata-only fuzzy search index (lyrics are queried on demand via SQLite FTS5
            // tracks_lyrics_fts so 50k–100k tracks never pin full lyric blobs in RAM).
            var fuzzyTrackRecords: [FuzzyTrackRecord] = []
            fuzzyTrackRecords.reserveCapacity(allTracks.count)
            for track in allTracks {
                fuzzyTrackRecords.append(FuzzyTrackRecord(
                    id: track.id,
                    title: track.displayTitle,
                    artist: track.artistDisplay,
                    album: track.album,
                    albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track),
                    composers: track.composers,
                    artworkHash: track.artworkHash,
                    lyricsText: nil
                ))
            }
            let fuzzyPlaylistRecords: [FuzzyPlaylistRecord] =
                manual.map { FuzzyPlaylistRecord(id: $0.id, name: $0.name, isSmart: false) } +
                smart.map { FuzzyPlaylistRecord(id: $0.id, name: $0.name, isSmart: true) }
            try Task.checkCancellation()
            let index = FuzzyLibrarySearchIndex(
                tracks: fuzzyTrackRecords,
                playlists: fuzzyPlaylistRecords,
                groupedAlbums: grouped
            )
            try Task.checkCancellation()

            let albumTitleRanks = Self.buildAlbumTitleRanks(for: grouped)
            let artistGroups = Self.buildArtistGroups(
                albums: grouped,
                tracks: allTracks,
                albumsByID: albumMap,
                albumIDs: albumIDs,
                shared: byID,
                groupByTrackArtist: byTrackArtist,
                splitMultiValue: splitMultiValue,
                albumTitleRanks: albumTitleRanks
            )
            let artistIndex = Self.indexArtistGroups(artistGroups)
            try Task.checkCancellation()

            let genreGroups = Self.buildCategoryGroups(
                tracks: allTracks,
                albumsByID: albumMap,
                albumIDs: albumIDs,
                shared: byID,
                albumTitleRanks: albumTitleRanks
            ) { $0.genres }
            let genreIndex = Self.indexCategoryGroups(genreGroups)
            let composerGroups = Self.buildCategoryGroups(
                tracks: allTracks,
                albumsByID: albumMap,
                albumIDs: albumIDs,
                shared: byID,
                albumTitleRanks: albumTitleRanks
            ) { $0.composers }
            let composerIndex = Self.indexCategoryGroups(composerGroups)
            try Task.checkCancellation()

            let folderTree = Self.buildFolderTree(tracks: allTracks, sources: sources, musicRootPath: musicRootPath, shared: byID)
            let folderIndex = Self.indexFolderTree(folderTree)
            try Task.checkCancellation()

            var sourceNames: [UUID: String] = [:]
            for s in sources { sourceNames[s.id] = s.name }

            let evaluator = SmartPlaylistEvaluator()
            var smartMatches: [UUID: [SharedSong]] = [:]
            smartMatches.reserveCapacity(smart.count)
            for playlist in smart {
                try Task.checkCancellation()
                smartMatches[playlist.id] = evaluator.evaluate(
                    playlist,
                    tracks: allTracks,
                    sourceNames: sourceNames,
                    randomSeed: seed,
                    manualPlaylists: manual,
                    smartPlaylists: smart
                ).map { byID.shared($0) }
            }
            try Task.checkCancellation()

            var lastYearTracks = lastYearHistoryIDs.compactMap { byID[$0] }
            if lastYearTracks.isEmpty, let oneYearAgo = calendar.date(byAdding: .year, value: -1, to: now) {
                let targetYear = calendar.component(.year, from: oneYearAgo)
                let targetMonth = calendar.component(.month, from: oneYearAgo)
                lastYearTracks = allTracks.filter { track in
                    let addedYear = calendar.component(.year, from: track.dateAdded)
                    let addedMonth = calendar.component(.month, from: track.dateAdded)
                    if addedYear == targetYear && addedMonth == targetMonth {
                        return true
                    }
                    if let lp = track.lastPlayed {
                        let lpYear = calendar.component(.year, from: lp)
                        let lpMonth = calendar.component(.month, from: lp)
                        if lpYear == targetYear && lpMonth == targetMonth {
                            return true
                        }
                    }
                    return false
                }
            }

            let recentAlbums = Self.computeRecentlyAddedAlbums(from: grouped, limit: 64)
            let recentTracks = Self.computeRecentlyAddedTracks(from: allTracks, limit: 64)
            let recentPlayed = Self.computeRecentlyPlayedTracks(from: allTracks, limit: 128)
            let mostPlayed = Self.computeMostPlayedTracks(from: allTracks, limit: 64)
            let loved = Self.computeLovedTracks(from: allTracks, limit: 128)
            let favoriteArtists = Self.computeFavoriteArtists(from: artistIndex.groups, limit: 64)

            return ReloadSnapshot(
                tracks: allTracks,
                tracksByID: byID,
                trackIndexByID: indexByID,
                hasHiResTracks: hasHiRes,
                groupedAlbums: grouped,
                albumsByID: albumMap,
                albumIndexByID: albumIdxMap,
                albumTitleRanks: albumTitleRanks,
                albumIDByTrackID: albumIDs,
                artistIndex: artistIndex,
                genreIndex: genreIndex,
                composerIndex: composerIndex,
                folders: folderTree,
                foldersByPath: folderIndex.byPath,
                folderPathsByTrackID: folderIndex.pathsByTrackID,
                sources: sources,
                sourceNamesByID: sourceNames,
                manualPlaylists: manual,
                smartPlaylists: smart,
                smartPlaylistTracksByID: smartMatches,
                savedQueues: queues,
                playHistoryStats: stats,
                thisTimeLastYearTracks: Array(lastYearTracks.prefix(30)),
                recentlyAddedAlbums: recentAlbums,
                recentlyAddedTracks: recentTracks,
                recentlyPlayedTracks: recentPlayed,
                mostPlayedTracks: mostPlayed,
                lovedTracks: loved,
                continueListeningTracks: continueListening,
                favoriteArtists: favoriteArtists,
                fuzzyIndex: index
            )
        }
        reloadTask = worker

        do {
            // Only a newer reload stops this one. A page that is closed while it waits must not: the reload before has
            // been stopped for this one, and what it had to show would stay unseen.
            let snapshot = try await worker.value

            let receipt = try await db.fetchFlightReceipt(packID: MobileImportManager.flightPackID)
            let intact = await Task.detached(priority: .utility) {
                receipt?.entries.allSatisfy { entry in
                    guard let row = snapshot.tracksByID[entry.trackID] else { return false }
                    return row.canListenLocally
                } ?? false
            }.value
            await onReloadReadForTesting?()
            // A playlist made, changed or deleted while the library was read is not in the snapshot, and a saved queue
            // deleted meanwhile still is.
            var manualPlaylists = snapshot.manualPlaylists
            var smartPlaylists = snapshot.smartPlaylists
            var savedQueues = snapshot.savedQueues
            var readVersion = playlistVersion
            var readQueueDeletions = queueDeletions
            var newerSongs: [UUID: Track] = [:]
            while generation == activeReloadGeneration,
                  readVersion != playlistMutationVersion || readQueueDeletions != savedQueueDeletions
                    || !trackIDsUnknownDuringReload.isEmpty {
                readVersion = playlistMutationVersion
                readQueueDeletions = savedQueueDeletions
                let unknown = Array(trackIDsUnknownDuringReload)
                trackIDsUnknownDuringReload = []
                for song in try await db.fetchTracks(ids: unknown) { newerSongs[song.id] = song }
                savedQueues = try await db.fetchSavedQueues()
                manualPlaylists = try await db.fetchManualPlaylists()
                smartPlaylists = try await db.fetchSmartPlaylists()
            }
            guard generation == activeReloadGeneration else { return }
            self.reloadTask = nil
            self.backgroundPatchRecomputeTask?.cancel()
            self.backgroundPatchRecomputeGeneration &+= 1
            self.smartPlaylistsAwaitRefresh = false
            self.smartIDsAwaitingRefresh = []
            self.lovedCacheAwaitsRefresh = false
            self.playCachesAwaitRefresh = false
            self.favoriteArtistsAwaitRefresh = false
            self.backgroundSmartRefreshTask?.cancel()
            self.backgroundSmartRefreshGeneration &+= 1
            self.flightReceipt = intact ? receipt : nil
            self.onReloadBeforeCommitForTesting?()
            let changedDuringReload = self.trackIDsPatchedDuringReload.compactMap { self.tracksByID[$0] }
            let resumePatchedDuringReload = self.resumePositionPatchedDuringReload
            let replayGainDbPatchedDuringReload = self.replayGainDbPatchedDuringReload
            let replayGainPeakPatchedDuringReload = self.replayGainPeakPatchedDuringReload
            self.trackIDsPatchedDuringReload.removeAll()
            self.resumePositionPatchedDuringReload.removeAll()
            self.replayGainDbPatchedDuringReload.removeAll()
            self.replayGainPeakPatchedDuringReload.removeAll()
            let replaced = ReplacedLibrary([
                self.allTracks, self.tracksByID, self.trackIndexByID, self.groupedAlbums, self.albumsByID,
                self.albumIndexByID, self.albumTitleRanks, self.albumIDByTrackID,
                self.artists, self.artistsByID, self.artistsByFuzzyName, self.artistKeysByTrackID,
                self.genres, self.genresByID, self.genresByFuzzyName, self.genreKeysByTrackID,
                self.composers, self.composersByID, self.composersByFuzzyName, self.composerKeysByTrackID,
                self.folders, self.foldersByPath, self.folderPathsByTrackID, self.smartPlaylistTracksByID, self.fuzzyIndex
            ] as [Any])
            defer { replaced.letGo() }
            self.tellPlayerAboutMovedSongs(before: self.tracksByID, now: snapshot.tracks)
            self.objectWillChange.send()
            self.allTracks = snapshot.tracks
            self.lovedSongsInOrder = nil
            self.tracksByID = snapshot.tracksByID
            self.surgicalPatchLog.removeAll(keepingCapacity: true)
            self.playlistSummaries.removeAll(keepingCapacity: true)
            self.trackIndexByID = snapshot.trackIndexByID
            self.hasHiResTracks = snapshot.hasHiResTracks
            self.groupedAlbums = snapshot.groupedAlbums
            self.albumsByID = snapshot.albumsByID
            self.albumIndexByID = snapshot.albumIndexByID
            self.albumTitleRanks = snapshot.albumTitleRanks
            self.albumIDByTrackID = snapshot.albumIDByTrackID
            self.artists = snapshot.artistIndex.groups
            self.artistsByID = snapshot.artistIndex.byID
            self.artistsByFuzzyName = snapshot.artistIndex.byFuzzyName
            self.artistIndexByID = snapshot.artistIndex.indexByID
            self.artistKeysByTrackID = snapshot.artistIndex.keysByTrackID
            self.genres = snapshot.genreIndex.groups
            self.genresByID = snapshot.genreIndex.byID
            self.genresByFuzzyName = snapshot.genreIndex.byFuzzyName
            self.genreIndexByID = snapshot.genreIndex.indexByID
            self.genreKeysByTrackID = snapshot.genreIndex.keysByTrackID
            self.composers = snapshot.composerIndex.groups
            self.composersByID = snapshot.composerIndex.byID
            self.composersByFuzzyName = snapshot.composerIndex.byFuzzyName
            self.composerIndexByID = snapshot.composerIndex.indexByID
            self.composerKeysByTrackID = snapshot.composerIndex.keysByTrackID
            self.folders = snapshot.folders
            self.foldersByPath = snapshot.foldersByPath
            self.folderPathsByTrackID = snapshot.folderPathsByTrackID
            self.sources = snapshot.sources
            self.sourceNamesByID = snapshot.sourceNamesByID
            self.letHomeFollowNewNames(manual: manualPlaylists, smart: smartPlaylists)
            self.manualPlaylists = manualPlaylists
            self.smartPlaylists = smartPlaylists
            // A smart playlist with new rules is not the one the snapshot has the songs of.
            let changedSmart = smartPlaylists.filter { !snapshot.smartPlaylists.contains($0) }.map(\.id)
            var smartSongs = snapshot.smartPlaylistTracksByID
            for id in changedSmart { smartSongs[id] = self.smartPlaylistTracksByID[id] }
            self.smartPlaylistTracksByID = smartSongs
            self.smartIDsAwaitingRefresh = Set(changedSmart)
            self.savedQueues = savedQueues
            // A play that was counted meanwhile brought newer numbers.
            if self.statsRefreshGeneration == statsGeneration { self.playHistoryStats = snapshot.playHistoryStats }
            self.thisTimeLastYearTracks = snapshot.thisTimeLastYearTracks
            self.cachedRecentlyAddedAlbums = snapshot.recentlyAddedAlbums
            self.cachedRecentlyAddedTracks = snapshot.recentlyAddedTracks
            self.cachedRecentlyPlayedTracks = snapshot.recentlyPlayedTracks
            self.cachedMostPlayedTracks = snapshot.mostPlayedTracks
            self.cachedLovedTracks = snapshot.lovedTracks
            self.cachedContinueListeningTracks = snapshot.continueListeningTracks
            self.cachedFavoriteArtists = snapshot.favoriteArtists
            self.fuzzyIndex = snapshot.fuzzyIndex
            self.searchIndexVersion &+= 1
            self.artistsVersion &+= 1
            self.playlistMutationVersion &+= 1
            self.homeShelfMutationRevision &+= 1
            self.invalidateHomeShelfCache()
            self.cachedSongListResult = nil
            self.cachedAlbumGridResult = nil
            self.hasCompletedInitialLoad = true
            self.isLoading = false
            self.trackIDsNewerThanLists.removeAll()
            self.reapplyListeningChanges(
                changedDuringReload,
                resumePatchedIDs: resumePatchedDuringReload,
                replayGainDbPatchedIDs: replayGainDbPatchedDuringReload,
                replayGainPeakPatchedIDs: replayGainPeakPatchedDuringReload
            )
            self.applySurgicalTrackPatches(trackIDs: Array(newerSongs.keys)) { song in
                if let newer = newerSongs[song.id] { song = newer }
            }
            // The song in Now Playing was loved in its menu before the library was there, and still shows an empty heart.
            self.tellPlayer(newerSongs.keys.compactMap { self.tracksByID[$0] })
            if readVersion != playlistVersion { self.refreshSmartPlaylistsAfterPlaylistMutation() }
            // Another way of grouping artists was chosen while the library was read.
            if self.rebuildArtistsGeneration != artistsGeneration { self.rebuildArtistGroupsInPlace() }
            self.publishControlPlaylistsToSharedGroup()
            self.learnSongNames(in: snapshot.tracks)
        } catch is CancellationError {
            guard generation == activeReloadGeneration else { return }
            self.reloadTask = nil
            self.isLoading = false
        } catch {
            guard generation == activeReloadGeneration else { return }
            self.reloadTask = nil
            self.lastErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't load your library. Try again.")
            )
            self.hasCompletedInitialLoad = true
            self.isLoading = false
        }
    }

    /// Comparing the names of a large library takes a moment. Doing it now lets Songs open at once later.
    private func learnSongNames(in library: [Track]) {
        guard library.count > 2_000 else { return }
        let order = songNameOrder
        Task.detached(priority: .userInitiated) {
            SongListQuery.learnNames(of: library, in: order)
        }
    }

    // MARK: - Lookup & Home Data Helpers

    public func track(by id: UUID) -> Track? {
        tracksByID[id]
    }

    func sharedSong(by id: UUID) -> SharedSong? {
        tracksByID.shared(id)
    }

    public func album(by id: String) -> GroupedAlbum? {
        albumsByID[id]
    }

    public func album(containing trackID: UUID) -> GroupedAlbum? {
        albumIDByTrackID[trackID].flatMap { albumsByID[$0] }
    }

    public func artist(byNormalizedKey key: String) -> MobileArtistGroup? {
        artistsByID[key] ?? artistsByFuzzyName[key]
    }

    /// The artist under whom the library lists this song. That is the album artist, unless Artists is grouped by song.
    func listedArtist(of trackID: UUID) -> MobileArtistGroup? {
        artistKeysByTrackID[trackID]?.lazy.compactMap { self.artistsByID[$0] }.first
    }

    /// Resolves a raw display artist name (including multi-value credits like `"A; B"` or `"A feat. B"`)
    /// to an existing `MobileArtistGroup.id` in `store.artists`, preventing dead-end "Artist Not Found" links.
    public func resolvedArtistKey(for rawName: String) -> String? {
        let directKey = AlbumGrouper.normalizeGroupingToken(rawName)
        if let direct = artist(byNormalizedKey: directKey) {
            return direct.id
        }
        let fuzzyKey = FuzzySearchMatcher.normalize(rawName)
        if let fuzzy = artist(byNormalizedKey: fuzzyKey) {
            return fuzzy.id
        }
        for token in Self.splitArtistTokens(rawName) {
            let tokenKey = AlbumGrouper.normalizeGroupingToken(token)
            if let matched = artist(byNormalizedKey: tokenKey) {
                return matched.id
            }
            let fuzzyToken = FuzzySearchMatcher.normalize(token)
            if let matched = artist(byNormalizedKey: fuzzyToken) {
                return matched.id
            }
        }
        return nil
    }

    public func composer(byNormalizedKey key: String) -> MobileCategoryGroup? {
        composersByID[key] ?? composersByFuzzyName[key]
    }

    public func genre(byNormalizedKey key: String) -> MobileCategoryGroup? {
        genresByID[key] ?? genresByFuzzyName[key]
    }

    public func folder(byPath path: String) -> MobileFolderNode? {
        foldersByPath[path]
    }

    public func manualPlaylistSummary(for playlist: ManualPlaylist) -> (localCount: Int, coverTrack: Track?) {
        if let known = playlistSummaries[playlist.id] {
            let sameCount = known.trackIDs.count == playlist.trackIDs.count
            let sameBuffer = sameCount && known.trackIDs.withUnsafeBufferPointer { a in
                playlist.trackIDs.withUnsafeBufferPointer { b in
                    a.baseAddress == b.baseAddress
                }
            }
            if sameBuffer || (sameCount && known.trackIDs == playlist.trackIDs) {
                return (known.count, known.coverID.flatMap { tracksByID[$0] })
            }
        }
        var count = 0
        var coverID: UUID?
        for id in playlist.trackIDs {
            if tracksByID.contains(id) {
                count += 1
                if coverID == nil { coverID = id }
            }
        }
        playlistSummaries[playlist.id] = (playlist.trackIDs, count, coverID)
        return (count, coverID.flatMap { tracksByID[$0] })
    }

    public func manualPlaylist(by id: UUID) -> ManualPlaylist? {
        manualPlaylists.first { $0.id == id }
    }

    public func smartPlaylist(by id: UUID) -> SmartPlaylist? {
        smartPlaylists.first { $0.id == id }
    }

    public func recentlyAddedAlbums(limit: Int = 16) -> [GroupedAlbum] {
        let clamped = max(1, limit)
        if clamped <= cachedRecentlyAddedAlbums.count || cachedRecentlyAddedAlbums.count == groupedAlbums.count {
            return Array(cachedRecentlyAddedAlbums.prefix(clamped))
        }
        return Self.computeRecentlyAddedAlbums(from: groupedAlbums, limit: clamped)
    }

    public func recentlyAddedTracks(limit: Int = 24) -> [Track] {
        let clamped = max(1, limit)
        if clamped <= cachedRecentlyAddedTracks.count || cachedRecentlyAddedTracks.count == tracks.count {
            return Array(cachedRecentlyAddedTracks.prefix(clamped))
        }
        return Self.computeRecentlyAddedTracks(from: tracks, limit: clamped)
    }

    public func mostPlayedTracks(limit: Int = 20) -> [Track] {
        let clamped = max(1, limit)
        if clamped <= cachedMostPlayedTracks.count || cachedMostPlayedTracks.count < 64 {
            return Array(cachedMostPlayedTracks.prefix(clamped))
        }
        return Self.computeMostPlayedTracks(from: tracks, limit: clamped)
    }

    public func lovedTracks(limit: Int = 50) -> [Track] {
        let clamped = max(1, limit)
        if clamped <= cachedLovedTracks.count || cachedLovedTracks.count < 128 {
            return Array(cachedLovedTracks.prefix(clamped))
        }
        return Self.computeLovedTracks(from: tracks, limit: clamped)
    }

    // MARK: - Wave M3 Marvis-Grade Home Section Resolvers, Credits Graph & Listening Journal

    public func applyHomePreset(_ preset: HomeLayoutPreset) {
        updateHomeConfig(HomeSectionConfig.preset(preset))
    }

    private nonisolated static func isUnfinishedTrack(_ track: Track) -> Bool {
        guard let position = track.resumePositionSeconds, position > 15 else { return false }
        return track.effectiveDurationSeconds - position >= 15 && !track.isOffline
    }

    private func currentHomeShelfCacheKey(now: Date = Date()) -> HomeShelfCacheKey {
        HomeShelfCacheKey(
            searchIndexVersion: searchIndexVersion,
            lovedVersion: lovedVersion,
            trackStatsVersion: trackStatsVersion,
            smartMembershipVersion: smartMembershipVersion,
            totalPlays: playHistoryStats.totalPlays,
            mutationRevision: homeShelfMutationRevision,
            hourBucket: Int(now.timeIntervalSinceReferenceDate / 3600.0)
        )
    }

    private func ensureHomeShelfCacheCurrent(now: Date = Date()) {
        let key = currentHomeShelfCacheKey(now: now)
        if homeShelfCacheKey != key {
            homeShelfCacheKey = key
            cachedHomeAlbumShelves.removeAll(keepingCapacity: true)
            cachedHomeTrackShelves.removeAll(keepingCapacity: true)
            cachedHomeArtistShelves.removeAll(keepingCapacity: true)
            cachedHomeSavedQueueShelves.removeAll(keepingCapacity: true)
            cachedFavoriteArtistsByLimit.removeAll(keepingCapacity: true)
            cachedHomePlaylistPreviews.removeAll(keepingCapacity: true)
        }
    }

    private func invalidateHomeShelfCache() {
        homeShelfCacheKey = nil
        cachedHomeAlbumShelves.removeAll(keepingCapacity: true)
        cachedHomeTrackShelves.removeAll(keepingCapacity: true)
        cachedHomeArtistShelves.removeAll(keepingCapacity: true)
        cachedHomeSavedQueueShelves.removeAll(keepingCapacity: true)
        cachedFavoriteArtistsByLimit.removeAll(keepingCapacity: true)
        cachedHomePlaylistPreviews.removeAll(keepingCapacity: true)
    }

    private func invalidateContinueListeningHomeShelves() {
        for key in cachedHomeAlbumShelves.keys where key.kind == .continueListening {
            cachedHomeAlbumShelves.removeValue(forKey: key)
        }
        for key in cachedHomeTrackShelves.keys where key.kind == .continueListening {
            cachedHomeTrackShelves.removeValue(forKey: key)
        }
    }

    /// Resolves album-based shelves (Recently Added, Albums, Unplayed Albums, Rediscover, Hi-Res, Available Offline, Continue Listening)
    /// honoring per-section sort, limit, exclude-recent, lossless, hi-res, and loved filter rules.
    public func albums(forSection item: HomeSectionItem) -> [GroupedAlbum] {
        let now = Date()
        ensureHomeShelfCacheCurrent(now: now)
        if let cached = cachedHomeAlbumShelves[item] {
            return cached
        }

        let rule = item.rule
        let hasPostFilter = rule.losslessOnly || rule.hiResOnly || rule.lovedOnly || rule.excludePlayedWithinDays != nil
        let result: [GroupedAlbum]

        switch item.kind {
        case .recentlyAdded:
            let candidates: [GroupedAlbum]
            if (!hasPostFilter && rule.limit <= cachedRecentlyAddedAlbums.count)
                || cachedRecentlyAddedAlbums.count == groupedAlbums.count {
                candidates = cachedRecentlyAddedAlbums
            } else if hasPostFilter && rule.limit * 3 <= cachedRecentlyAddedAlbums.count {
                let quickFiltered = applyAlbumFilterRule(cachedRecentlyAddedAlbums, rule: rule, now: now)
                if quickFiltered.count >= rule.limit {
                    let sorted = applyAlbumSortRule(quickFiltered, sort: rule.sort)
                    let quickResult = Array(sorted.prefix(rule.limit))
                    cachedHomeAlbumShelves[item] = quickResult
                    return quickResult
                }
                candidates = Self.computeRecentlyAddedAlbums(from: groupedAlbums, limit: max(rule.limit * 3, 64))
            } else {
                candidates = Self.computeRecentlyAddedAlbums(from: groupedAlbums, limit: max(rule.limit * 3, 64))
            }
            let effectiveRule = (rule.sort == .default || rule.sort == .recentlyAdded)
                ? HomeSectionFilterRule(
                    limit: rule.limit,
                    sort: .default,
                    excludePlayedWithinDays: rule.excludePlayedWithinDays,
                    losslessOnly: rule.losslessOnly,
                    hiResOnly: rule.hiResOnly,
                    lovedOnly: rule.lovedOnly,
                    hideIfEmpty: rule.hideIfEmpty
                )
                : rule
            result = selectHomeAlbums(from: candidates, rule: effectiveRule, now: now, scope: .any)
        case .albums:
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .any)
        case .unplayedAlbums:
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .unplayed)
        case .rediscover:
            let cutoff = now.addingTimeInterval(-Double(rule.excludePlayedWithinDays ?? 45) * 86_400)
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .rediscover(cutoff: cutoff))
        case .hiResAudio:
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .hiRes)
        case .availableOffline:
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .availableOffline)
        case .continueListening:
            var seenAlbumIDs = Set<String>()
            var unfinished: [(date: Date, order: Int, album: GroupedAlbum)] = []
            for track in cachedContinueListeningTracks {
                guard let albumID = albumIDByTrackID[track.id],
                      seenAlbumIDs.insert(albumID).inserted,
                      let album = albumsByID[albumID] else { continue }
                var latest = Date.distantPast
                for t in album.tracks {
                    if let lp = t.lastPlayed, lp > latest { latest = lp }
                }
                unfinished.append((latest, albumIndexByID[albumID] ?? Int.max, album))
            }
            unfinished.sort { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.order < rhs.order
            }
            result = selectHomeAlbums(from: unfinished.map(\.album), rule: rule, now: now, scope: .any)
        default:
            result = selectHomeAlbums(from: groupedAlbums, rule: rule, now: now, scope: .any)
        }

        cachedHomeAlbumShelves[item] = result
        return result
    }

    /// Resolves track-based shelves (Recently Played, Most Played, Loved, Hi-Res, Rediscover, Available Offline, Genre, Smart Playlist)
    /// honoring per-section rules.
    public func tracks(forSection item: HomeSectionItem) -> [Track] {
        let now = Date()
        ensureHomeShelfCacheCurrent(now: now)
        if let cached = cachedHomeTrackShelves[item] {
            return cached
        }

        let rule = item.rule
        let result: [Track]

        switch item.kind {
        case .recentlyAdded:
            let candidates = recentlyAddedTracks(limit: max(rule.limit * 3, 64))
            result = selectHomeTracks(from: candidates, rule: rule, now: now, scope: .any)
        case .recentlyPlayed:
            let candidates: [Track]
            if rule.limit * 3 <= cachedRecentlyPlayedTracks.count || cachedRecentlyPlayedTracks.count < 128 {
                candidates = cachedRecentlyPlayedTracks
            } else {
                candidates = Self.computeRecentlyPlayedTracks(from: tracks, limit: max(rule.limit * 3, 128))
            }
            result = selectHomeTracks(from: candidates, rule: rule, now: now, scope: .any)
        case .mostPlayed:
            let candidates = mostPlayedTracks(limit: max(rule.limit * 3, 64))
            result = selectHomeTracks(from: candidates, rule: rule, now: now, scope: .any)
        case .loved:
            let candidates = lovedTracks(limit: max(rule.limit * 3, 128))
            result = selectHomeTracks(from: candidates, rule: rule, now: now, scope: .any)
        case .rediscover:
            let cutoff = now.addingTimeInterval(-Double(rule.excludePlayedWithinDays ?? 45) * 86_400)
            result = selectHomeTracks(from: allTracks, rule: rule, now: now, scope: .rediscover(cutoff: cutoff))
        case .hiResAudio:
            result = selectHomeTracks(from: allTracks, rule: rule, now: now, scope: .hiResAudio)
        case .availableOffline:
            result = selectHomeTracks(from: allTracks, rule: rule, now: now, scope: .availableOffline)
        case .continueListening:
            result = selectHomeTracks(from: cachedContinueListeningTracks, rule: rule, now: now, scope: .any)
        case .thisTimeLastYear:
            result = selectHomeTracks(from: thisTimeLastYearTracks, rule: rule, now: now, scope: .any)
        case .smartPlaylist(let id):
            if let sp = smartPlaylist(by: id) {
                result = selectHomeTracks(from: tracks(for: sp), rule: rule, now: now, scope: .any)
            } else {
                result = []
            }
        case .genre(let genreName):
            result = selectHomeTracks(from: tracks(inGenre: genreName), rule: rule, now: now, scope: .any)
        default:
            result = []
        }

        cachedHomeTrackShelves[item] = result
        return result
    }

    public func favoriteArtists(limit: Int = 12) -> [MobileArtistGroup] {
        let clamped = max(1, limit)
        ensureHomeShelfCacheCurrent()
        if let cached = cachedFavoriteArtistsByLimit[clamped] {
            return cached
        }
        let result: [MobileArtistGroup]
        if clamped <= cachedFavoriteArtists.count || cachedFavoriteArtists.count == artists.count {
            result = Array(cachedFavoriteArtists.prefix(clamped))
        } else {
            result = Self.computeFavoriteArtists(from: artists, limit: clamped)
        }
        cachedFavoriteArtistsByLimit[clamped] = result
        return result
    }

    public func favoriteArtists(forSection item: HomeSectionItem) -> [MobileArtistGroup] {
        let now = Date()
        ensureHomeShelfCacheCurrent(now: now)
        if let cached = cachedHomeArtistShelves[item] {
            return cached
        }
        let rule = item.rule
        let needsAll = rule.sort != .default || rule.excludePlayedWithinDays != nil
            || rule.hiResOnly || rule.losslessOnly || rule.lovedOnly
        let ranked = needsAll ? favoriteArtists(limit: max(1, artists.count)) : favoriteArtists(limit: rule.limit)
        let resolved = resolveHomeGroups(ranked, rule: rule, now: now, title: { $0.name }) { artist, visit in
            for snapshot in artist.songs {
                if visit(tracksByID.shared(snapshot.id) ?? snapshot) { break }
            }
        }
        cachedHomeArtistShelves[item] = resolved
        return resolved
    }

    public func savedQueues(forSection item: HomeSectionItem) -> [SavedQueue] {
        let now = Date()
        ensureHomeShelfCacheCurrent(now: now)
        if let cached = cachedHomeSavedQueueShelves[item] {
            return cached
        }
        let resolved = resolveHomeGroups(savedQueues, rule: item.rule, now: now, title: { $0.name }) { queue, visit in
            for id in queue.trackIDs {
                if let shared = tracksByID.shared(id) {
                    if visit(shared) { break }
                }
            }
        }
        cachedHomeSavedQueueShelves[item] = resolved
        return resolved
    }

    /// The first songs of a pinned playlist and how many are on this device. Home asks each time another song starts,
    /// and collecting all songs of a very long playlist for that takes longer than a frame.
    func homePreview(of playlist: ManualPlaylist, limit: Int = 16) -> (songs: [Track], count: Int) {
        ensureHomeShelfCacheCurrent()
        if let cached = cachedHomePlaylistPreviews[playlist.id] { return cached }
        var songs: [Track] = []
        var count = 0
        for id in playlist.trackIDs {
            guard let shared = tracksByID.shared(id) else { continue }
            count += 1
            if songs.count < limit { songs.append(shared.song) }
        }
        cachedHomePlaylistPreviews[playlist.id] = (songs, count)
        return (songs, count)
    }

    private func resolveHomeGroups<Item>(
        _ items: [Item],
        rule: HomeSectionFilterRule,
        now: Date,
        title: (Item) -> String,
        forEachSong: (Item, (SharedSong) -> Bool) -> Void
    ) -> [Item] {
        let cutoff = rule.excludePlayedWithinDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        let filtering = cutoff != nil || rule.losslessOnly || rule.hiResOnly || rule.lovedOnly
        if !filtering && rule.sort == .default { return Array(items.prefix(rule.limit)) }
        let needsAggregate = rule.sort != .default && rule.sort != .titleAscending
        var groups: [(item: Item, score: Double)] = []
        groups.reserveCapacity(items.count)
        for item in items {
            var matchedFilter = !filtering
            var latestAdded = Date.distantPast
            var latestPlayed = Date.distantPast
            var maxYear = 0
            var totalPlays = 0
            forEachSong(item) { shared in
                if !matchedFilter {
                    let hiRes = shared.song.isHiRes || shared.song.sampleRate > 48_000 || shared.song.bitDepth > 16
                        || shared.song.format == .dsf || shared.song.format == .dff
                    if (!rule.losslessOnly || shared.song.isLossless) && (!rule.hiResOnly || hiRes)
                        && (!rule.lovedOnly || shared.song.isLoved)
                        && (cutoff.map { (shared.song.lastPlayed ?? .distantPast) < $0 } ?? true) {
                        matchedFilter = true
                    }
                }
                if !needsAggregate {
                    return matchedFilter
                }
                switch rule.sort {
                case .default, .titleAscending:
                    break
                case .recentlyAdded:
                    if shared.song.dateAdded > latestAdded { latestAdded = shared.song.dateAdded }
                case .recentlyPlayed:
                    if let lp = shared.song.lastPlayed, lp > latestPlayed { latestPlayed = lp }
                case .yearDescending:
                    if let y = shared.song.year, y > maxYear { maxYear = y }
                case .mostPlayed, .leastPlayed:
                    totalPlays += shared.song.playCount
                }
                return false
            }
            guard matchedFilter else { continue }
            let score: Double
            switch rule.sort {
            case .default, .titleAscending:
                score = 0
            case .recentlyAdded:
                score = latestAdded.timeIntervalSince1970
            case .recentlyPlayed:
                score = latestPlayed.timeIntervalSince1970
            case .yearDescending:
                score = Double(maxYear)
            case .mostPlayed, .leastPlayed:
                score = Double(totalPlays) * (rule.sort == .leastPlayed ? -1 : 1)
            }
            groups.append((item, score))
        }
        if rule.sort == .titleAscending {
            groups.sort { title($0.item).localizedStandardCompare(title($1.item)) == .orderedAscending }
        } else if rule.sort != .default {
            groups.sort { $0.score > $1.score }
        }
        return Array(groups.prefix(rule.limit).map(\.item))
    }

    public func fetchAllBookmarks() async -> [TrackBookmark] {
        (try? await database.fetchAllBookmarks()) ?? []
    }

    public func fetchRecentPlayHistory(limit: Int = 300) async -> [PlayHistoryEntry] {
        (try? await database.fetchPlayHistory(from: nil, to: nil, limit: limit)) ?? []
    }

    public func fetchAllPlayHistory() async -> [PlayHistoryEntry] {
        (try? await database.fetchAllPlayHistory()) ?? []
    }

    public func creditsReport(for track: Track, maxPerSection: Int = 12) -> CreditsConnectionReport {
        CreditsGraphEngine.explore(for: track, in: tracks, maxPerSection: maxPerSection)
    }

    public func albumOfTheDay() -> AlbumOfTheDaySpotlight? {
        SonicJourneyEngine.albumOfTheDay(in: tracks)
    }

    public func deepCuts(limit: Int = 20) -> [Track] {
        SonicJourneyEngine.deepCuts(in: tracks, limit: limit)
    }

    public func sonicJourney(from start: Track, to end: Track, maxIntermediateHops: Int = 6) -> [SonicJourneyStep] {
        SonicJourneyEngine.buildSonicJourney(from: start, to: end, in: tracks, maxIntermediateHops: maxIntermediateHops)
    }

    private enum HomeTrackSectionScope {
        case any
        case availableOffline
        case hiResAudio
        case rediscover(cutoff: Date)

        @inline(__always)
        func accepts(_ p: UnsafePointer<Track>) -> Bool {
            switch self {
            case .any: return true
            case .availableOffline: return !p.pointee.isOffline
            case .hiResAudio: return MobileLibraryStore.isHomeHiResPointer(p)
            case .rediscover(let cutoff):
                return p.pointee.playCount > 0 && (p.pointee.lastPlayed == nil || p.pointee.lastPlayed! < cutoff)
            }
        }
    }

    private enum HomeAlbumSectionScope {
        case any
        case unplayed
        case rediscover(cutoff: Date)
        case hiRes
        case availableOffline

        @inline(__always)
        func accepts(_ album: GroupedAlbum) -> Bool {
            switch self {
            case .any: return true
            case .unplayed:
                return album.tracks.allSatisfy { $0.playCount == 0 }
            case .rediscover(let cutoff):
                var totalPlays = 0
                var latestPlay: Date?
                for track in album.tracks {
                    totalPlays += track.playCount
                    if let lp = track.lastPlayed, latestPlay == nil || lp > latestPlay! {
                        latestPlay = lp
                    }
                }
                return totalPlays > 0 && (latestPlay == nil || latestPlay! < cutoff)
            case .hiRes:
                return album.tracks.contains {
                    $0.isHiRes || $0.format == .dsf || $0.format == .dff || $0.sampleRate > 48_000 || $0.bitDepth > 16
                }
            case .availableOffline:
                return album.tracks.contains { !$0.isOffline }
            }
        }
    }

    @inline(__always)
    private nonisolated static func isHomeHiResPointer(_ p: UnsafePointer<Track>) -> Bool {
        p.pointee.isHiRes || p.pointee.format == .dsf || p.pointee.format == .dff
            || p.pointee.sampleRate > 48_000 || p.pointee.bitDepth > 16
    }

    @inline(__always)
    private nonisolated static func matchesTrackFilterPointer(
        _ p: UnsafePointer<Track>, rule: HomeSectionFilterRule, cutoff: Date?
    ) -> Bool {
        if rule.losslessOnly && !p.pointee.isLossless { return false }
        if rule.hiResOnly && !isHomeHiResPointer(p) { return false }
        if rule.lovedOnly && !p.pointee.isLoved { return false }
        if let cutoff, let last = p.pointee.lastPlayed, last >= cutoff { return false }
        return true
    }

    @inline(__always)
    private func matchesAlbumFilter(_ album: GroupedAlbum, rule: HomeSectionFilterRule, cutoff: Date?) -> Bool {
        if rule.losslessOnly && !album.tracks.contains(where: \.isLossless) { return false }
        if rule.hiResOnly && !album.tracks.contains(where: { $0.isHiRes || $0.format == .dsf || $0.format == .dff || $0.sampleRate > 48_000 || $0.bitDepth > 16 }) { return false }
        if rule.lovedOnly && !album.tracks.contains(where: \.isLoved) { return false }
        if let cutoff {
            for track in album.tracks {
                if let lp = track.lastPlayed, lp >= cutoff { return false }
            }
        }
        return true
    }

    private func selectHomeTracks(
        from source: [Track],
        rule: HomeSectionFilterRule,
        now: Date,
        scope: HomeTrackSectionScope
    ) -> [Track] {
        let limit = max(0, rule.limit)
        guard limit > 0, !source.isEmpty else { return [] }
        let cutoff = rule.excludePlayedWithinDays.map { now.addingTimeInterval(-Double($0) * 86_400) }

        if rule.sort == .default {
            var result: [Track] = []
            result.reserveCapacity(min(limit, source.count))
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    result.append(p.pointee)
                    if result.count >= limit { break }
                }
            }
            return result
        }

        switch rule.sort {
        case .default:
            return []
        case .recentlyAdded:
            var top = BoundedTopK<(date: Date, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((date: Date, index: Int), (date: Date, index: Int)) -> Bool = { lhs, rhs in
                lhs.date != rhs.date ? lhs.date > rhs.date : lhs.index < rhs.index
            }
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    top.push((p.pointee.dateAdded, i), precedes: cmp)
                }
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .recentlyPlayed:
            var top = BoundedTopK<(date: Date, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((date: Date, index: Int), (date: Date, index: Int)) -> Bool = { lhs, rhs in
                lhs.date != rhs.date ? lhs.date > rhs.date : lhs.index < rhs.index
            }
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    top.push((p.pointee.lastPlayed ?? .distantPast, i), precedes: cmp)
                }
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .mostPlayed, .leastPlayed:
            let desc = rule.sort == .mostPlayed
            var top = BoundedTopK<(plays: Int, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((plays: Int, index: Int), (plays: Int, index: Int)) -> Bool = { lhs, rhs in
                if lhs.plays != rhs.plays { return desc ? (lhs.plays > rhs.plays) : (lhs.plays < rhs.plays) }
                return lhs.index < rhs.index
            }
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    top.push((p.pointee.playCount, i), precedes: cmp)
                }
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .yearDescending:
            var top = BoundedTopK<(year: Int, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((year: Int, index: Int), (year: Int, index: Int)) -> Bool = { lhs, rhs in
                lhs.year != rhs.year ? lhs.year > rhs.year : lhs.index < rhs.index
            }
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    top.push((p.pointee.year ?? 0, i), precedes: cmp)
                }
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .titleAscending:
            var top = BoundedTopK<Int>(limit: limit, estimatedCount: source.count)
            let cmp: (Int, Int) -> Bool = { lhs, rhs in
                let c = source[lhs].displayTitle.localizedStandardCompare(source[rhs].displayTitle)
                return c != .orderedSame ? c == .orderedAscending : lhs < rhs
            }
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let p = base.advanced(by: i)
                    guard scope.accepts(p), Self.matchesTrackFilterPointer(p, rule: rule, cutoff: cutoff) else { continue }
                    top.push(i, precedes: cmp)
                }
            }
            return top.sorted(by: cmp).map { source[$0] }
        }
    }

    private func selectHomeAlbums(
        from source: [GroupedAlbum],
        rule: HomeSectionFilterRule,
        now: Date,
        scope: HomeAlbumSectionScope
    ) -> [GroupedAlbum] {
        let limit = max(0, rule.limit)
        guard limit > 0, !source.isEmpty else { return [] }
        let cutoff = rule.excludePlayedWithinDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        let hasFilter = rule.losslessOnly || rule.hiResOnly || rule.lovedOnly || cutoff != nil

        if rule.sort == .default {
            var result: [GroupedAlbum] = []
            result.reserveCapacity(min(limit, source.count))
            for album in source {
                guard scope.accepts(album), (!hasFilter || matchesAlbumFilter(album, rule: rule, cutoff: cutoff)) else { continue }
                result.append(album)
                if result.count >= limit { break }
            }
            return result
        }

        switch rule.sort {
        case .default:
            return []
        case .titleAscending:
            let ranks = albumTitleRanks
            var top = BoundedTopK<(rank: Int, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((rank: Int, index: Int), (rank: Int, index: Int)) -> Bool = { lhs, rhs in
                if lhs.rank != Int.min && rhs.rank != Int.min && lhs.rank != rhs.rank {
                    return lhs.rank < rhs.rank
                }
                let c = source[lhs.index].title.localizedStandardCompare(source[rhs.index].title)
                return c != .orderedSame ? c == .orderedAscending : lhs.index < rhs.index
            }
            for i in source.indices {
                let a = source[i]
                guard scope.accepts(a), (!hasFilter || matchesAlbumFilter(a, rule: rule, cutoff: cutoff)) else { continue }
                top.push((ranks[a.id] ?? Int.min, i), precedes: cmp)
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .yearDescending:
            var top = BoundedTopK<(year: Int, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((year: Int, index: Int), (year: Int, index: Int)) -> Bool = { lhs, rhs in
                lhs.year != rhs.year ? lhs.year > rhs.year : lhs.index < rhs.index
            }
            for i in source.indices {
                let a = source[i]
                guard scope.accepts(a), (!hasFilter || matchesAlbumFilter(a, rule: rule, cutoff: cutoff)) else { continue }
                top.push((a.year ?? 0, i), precedes: cmp)
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .recentlyAdded:
            var top = BoundedTopK<(date: Date, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((date: Date, index: Int), (date: Date, index: Int)) -> Bool = { lhs, rhs in
                lhs.date != rhs.date ? lhs.date > rhs.date : lhs.index < rhs.index
            }
            for i in source.indices {
                let a = source[i]
                guard scope.accepts(a), (!hasFilter || matchesAlbumFilter(a, rule: rule, cutoff: cutoff)) else { continue }
                var latest = Date.distantPast
                for t in a.tracks where t.dateAdded > latest { latest = t.dateAdded }
                top.push((latest, i), precedes: cmp)
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .recentlyPlayed:
            var top = BoundedTopK<(date: Date, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((date: Date, index: Int), (date: Date, index: Int)) -> Bool = { lhs, rhs in
                lhs.date != rhs.date ? lhs.date > rhs.date : lhs.index < rhs.index
            }
            for i in source.indices {
                let a = source[i]
                guard scope.accepts(a), (!hasFilter || matchesAlbumFilter(a, rule: rule, cutoff: cutoff)) else { continue }
                var latest = Date.distantPast
                for t in a.tracks { if let lp = t.lastPlayed, lp > latest { latest = lp } }
                top.push((latest, i), precedes: cmp)
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        case .mostPlayed, .leastPlayed:
            let desc = rule.sort == .mostPlayed
            var top = BoundedTopK<(plays: Int, index: Int)>(limit: limit, estimatedCount: source.count)
            let cmp: ((plays: Int, index: Int), (plays: Int, index: Int)) -> Bool = { lhs, rhs in
                if lhs.plays != rhs.plays { return desc ? (lhs.plays > rhs.plays) : (lhs.plays < rhs.plays) }
                return lhs.index < rhs.index
            }
            for i in source.indices {
                let a = source[i]
                guard scope.accepts(a), (!hasFilter || matchesAlbumFilter(a, rule: rule, cutoff: cutoff)) else { continue }
                var plays = 0
                for t in a.tracks { plays += t.playCount }
                top.push((plays, i), precedes: cmp)
            }
            return top.sorted(by: cmp).map { source[$0.index] }
        }
    }

    nonisolated static func computeFavoriteArtists(from artists: [MobileArtistGroup], limit: Int) -> [MobileArtistGroup] {
        let cap = max(1, limit)
        guard !artists.isEmpty else { return [] }
        struct ArtistKey { let score: Int; let songCount: Int; let index: Int }
        let cmp: (ArtistKey, ArtistKey) -> Bool = { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.songCount != rhs.songCount { return lhs.songCount > rhs.songCount }
            let c = artists[lhs.index].name.localizedStandardCompare(artists[rhs.index].name)
            return c != .orderedSame ? c == .orderedAscending : lhs.index < rhs.index
        }
        if cap >= artists.count {
            var keys: [ArtistKey] = []
            keys.reserveCapacity(artists.count)
            for i in artists.indices {
                var score = 0
                for s in artists[i].songs { score += s.song.playCount + (s.song.isLoved ? 5 : 0) }
                keys.append(ArtistKey(score: score, songCount: artists[i].songs.count, index: i))
            }
            keys.sort(by: cmp)
            return keys.map { artists[$0.index] }
        }
        var top = BoundedTopK<ArtistKey>(limit: cap, estimatedCount: artists.count)
        for i in artists.indices {
            var score = 0
            for s in artists[i].songs { score += s.song.playCount + (s.song.isLoved ? 5 : 0) }
            top.push(ArtistKey(score: score, songCount: artists[i].songs.count, index: i), precedes: cmp)
        }
        return top.sorted(by: cmp).map { artists[$0.index] }
    }

    private func applyAlbumFilterRule(_ input: [GroupedAlbum], rule: HomeSectionFilterRule, now: Date) -> [GroupedAlbum] {
        let cutoff: Date? = rule.excludePlayedWithinDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        return input.filter { matchesAlbumFilter($0, rule: rule, cutoff: cutoff) }
    }

    private func applyAlbumSortRule(_ input: [GroupedAlbum], sort: HomeSectionSortMode) -> [GroupedAlbum] {
        switch sort {
        case .default:
            return input
        case .recentlyAdded:
            var keyed: [(date: Date, album: GroupedAlbum)] = []
            keyed.reserveCapacity(input.count)
            for album in input {
                var latest = Date.distantPast
                for track in album.tracks where track.dateAdded > latest { latest = track.dateAdded }
                keyed.append((latest, album))
            }
            keyed.sort { $0.date > $1.date }
            return keyed.map(\.album)
        case .recentlyPlayed:
            var keyed: [(date: Date, album: GroupedAlbum)] = []
            keyed.reserveCapacity(input.count)
            for album in input {
                var latest = Date.distantPast
                for track in album.tracks {
                    if let lp = track.lastPlayed, lp > latest { latest = lp }
                }
                keyed.append((latest, album))
            }
            keyed.sort { $0.date > $1.date }
            return keyed.map(\.album)
        case .mostPlayed:
            var keyed: [(plays: Int, album: GroupedAlbum)] = []
            keyed.reserveCapacity(input.count)
            for album in input {
                var plays = 0
                for track in album.tracks { plays += track.playCount }
                keyed.append((plays, album))
            }
            keyed.sort { $0.plays > $1.plays }
            return keyed.map(\.album)
        case .leastPlayed:
            var keyed: [(plays: Int, album: GroupedAlbum)] = []
            keyed.reserveCapacity(input.count)
            for album in input {
                var plays = 0
                for track in album.tracks { plays += track.playCount }
                keyed.append((plays, album))
            }
            keyed.sort { $0.plays < $1.plays }
            return keyed.map(\.album)
        case .titleAscending:
            let ranks = albumTitleRanks
            return input.sorted { lhs, rhs in
                if let r1 = ranks[lhs.id], let r2 = ranks[rhs.id], r1 != r2 {
                    return r1 < r2
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .yearDescending:
            return input.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        }
    }

    private nonisolated static func computeRecentlyAddedAlbums(from groupedAlbums: [GroupedAlbum], limit: Int) -> [GroupedAlbum] {
        var keyed: [(date: Date, album: GroupedAlbum)] = []
        keyed.reserveCapacity(groupedAlbums.count)
        for album in groupedAlbums {
            var latest = Date.distantPast
            for track in album.tracks where track.dateAdded > latest {
                latest = track.dateAdded
            }
            keyed.append((latest, album))
        }
        keyed.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.album.title.localizedStandardCompare(rhs.album.title) == .orderedAscending
        }
        return keyed.prefix(max(1, limit)).map(\.album)
    }

    /// The first songs by plays, then by date, newest first, then by title. Songs without a key are left out.
    /// Keeps a bounded heap of at most `limit` small keys so a 50,000-song library needs O(N log K) instead of O(N log N).
    private nonisolated static func firstSongs(
        of tracks: [Track], limit: Int, key: (Track) -> (plays: Int, date: Date)?
    ) -> [Track] {
        let cap = max(1, limit)
        struct SongKey {
            let plays: Int
            let date: Date
            let index: Int
        }
        @inline(__always)
        func precedes(_ lhs: SongKey, _ rhs: SongKey) -> Bool {
            if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            let titles = tracks[lhs.index].displayTitle.localizedStandardCompare(tracks[rhs.index].displayTitle)
            if titles != .orderedSame { return titles == .orderedAscending }
            return lhs.index < rhs.index
        }

        if cap >= tracks.count {
            var keys: [SongKey] = []
            keys.reserveCapacity(tracks.count)
            for (index, track) in tracks.enumerated() {
                if let found = key(track) {
                    keys.append(SongKey(plays: found.plays, date: found.date, index: index))
                }
            }
            keys.sort(by: precedes)
            return keys.map { tracks[$0.index] }
        }

        // Max-heap by "worse" order so `heap[0]` is always the worst of the top `cap` songs seen so far.
        var heap: [SongKey] = []
        heap.reserveCapacity(cap)

        @inline(__always)
        func siftUp(_ start: Int) {
            var child = start
            while child > 0 {
                let parent = (child - 1) >> 1
                // Parent must be worse than child (i.e. precedes(child, parent)).
                if precedes(heap[parent], heap[child]) {
                    heap.swapAt(parent, child)
                    child = parent
                } else {
                    break
                }
            }
        }

        @inline(__always)
        func siftDown(_ start: Int) {
            var parent = start
            let count = heap.count
            while true {
                let left = (parent << 1) + 1
                if left >= count { break }
                var worst = parent
                if precedes(heap[worst], heap[left]) { worst = left }
                let right = left + 1
                if right < count && precedes(heap[worst], heap[right]) { worst = right }
                if worst == parent { break }
                heap.swapAt(parent, worst)
                parent = worst
            }
        }

        for (index, track) in tracks.enumerated() {
            guard let found = key(track) else { continue }
            let candidate = SongKey(plays: found.plays, date: found.date, index: index)
            if heap.count < cap {
                heap.append(candidate)
                siftUp(heap.count - 1)
            } else {
                let root = heap[0]
                // Fast reject on plays & date without touching `displayTitle` / ICU collation.
                if candidate.plays < root.plays { continue }
                if candidate.plays == root.plays && candidate.date < root.date { continue }
                if precedes(candidate, root) {
                    heap[0] = candidate
                    siftDown(0)
                }
            }
        }

        heap.sort(by: precedes)
        return heap.map { tracks[$0.index] }
    }

    nonisolated static func computeRecentlyAddedTracks(from tracks: [Track], limit: Int) -> [Track] {
        firstSongs(of: tracks, limit: limit) { track in (plays: 0, date: track.dateAdded) }
    }

    nonisolated static func isEffectiveHiRes(_ track: Track) -> Bool {
        let lossless = track.isLossless || track.format.isLossless
        return track.computedIsHiRes || (lossless && (track.sampleRate > 48_000 || track.bitDepth > 16))
    }

    nonisolated static func computeRecentlyPlayedTracks(from tracks: [Track], limit: Int) -> [Track] {
        firstSongs(of: tracks, limit: limit) { track in
            track.lastPlayed.map { (plays: 0, date: $0) }
        }
    }

    nonisolated static func computeMostPlayedTracks(from tracks: [Track], limit: Int) -> [Track] {
        firstSongs(of: tracks, limit: limit) { track in
            track.playCount > 0 ? (plays: track.playCount, date: track.lastPlayed ?? .distantPast) : nil
        }
    }

    nonisolated static func computeLovedTracks(from tracks: [Track], limit: Int) -> [Track] {
        firstSongs(of: tracks, limit: limit) { track in
            track.isLoved ? (plays: 0, date: track.lovedUpdatedAt ?? track.dateAdded) : nil
        }
    }

    public func tracks(for smartPlaylist: SmartPlaylist) -> [Track] {
        songsAndSeconds(in: smartPlaylist).songs
    }

    /// The shared songs and total duration of a smart playlist without materializing a 50k `[Track]` copy on `@MainActor`.
    func sharedSongsAndSeconds(in smartPlaylist: SmartPlaylist) -> (songs: [SharedSong], seconds: Double) {
        if let cached = smartPlaylistTracksByID[smartPlaylist.id],
           smartPlaylists.first(where: { $0.id == smartPlaylist.id }) == smartPlaylist {
            if let shown = shownSmartPlaylistShared, shown.id == smartPlaylist.id {
                return (shown.songs, shown.seconds)
            }
            let total = cached.reduce(0.0) { $0 + $1.song.effectiveDurationSeconds }
            shownSmartPlaylistShared = (smartPlaylist.id, cached, total)
            return (cached, total)
        }
        let evaluated = smartEvaluator.evaluate(
            smartPlaylist,
            tracks: tracks,
            sourceNames: sourceNamesByID,
            randomSeed: randomOrderSeed,
            manualPlaylists: manualPlaylists,
            smartPlaylists: smartPlaylists
        )
        let shared = evaluated.map { tracksByID.shared($0) }
        let total = shared.reduce(0.0) { $0 + $1.song.effectiveDurationSeconds }
        return (shared, total)
    }

    /// The songs, and how long all of them play. A smart playlist can hold most of the library.
    func songsAndSeconds(in smartPlaylist: SmartPlaylist) -> (songs: [Track], seconds: Double) {
        func seconds(_ songs: [Track]) -> Double { songs.reduce(0.0) { $0 + $1.effectiveDurationSeconds } }
        if let cached = smartPlaylistTracksByID[smartPlaylist.id],
           smartPlaylists.first(where: { $0.id == smartPlaylist.id }) == smartPlaylist {
            if let shown = shownSmartPlaylist, shown.id == smartPlaylist.id { return (shown.songs, shown.seconds) }
            let songs = cached.map(\.song)
            let total = seconds(songs)
            shownSmartPlaylist = (smartPlaylist.id, songs, total)
            return (songs, total)
        }
        let songs = smartEvaluator.evaluate(
            smartPlaylist,
            tracks: tracks,
            sourceNames: sourceNamesByID,
            randomSeed: randomOrderSeed,
            manualPlaylists: manualPlaylists,
            smartPlaylists: smartPlaylists
        )
        return (songs, seconds(songs))
    }

    /// How many songs `tracks(for:)` would return, without collecting them. Rows only show the number.
    func songCount(in smartPlaylist: SmartPlaylist) -> Int {
        if let cached = smartPlaylistTracksByID[smartPlaylist.id],
           smartPlaylists.first(where: { $0.id == smartPlaylist.id }) == smartPlaylist {
            return cached.count
        }
        return tracks(for: smartPlaylist).count
    }

    func smartPlaylistPreviewCount(_ playlist: SmartPlaylist) async -> Int {
        let evaluator = smartEvaluator
        let library = tracks
        let seed = randomOrderSeed
        let names = sourceNamesByID
        let manual = manualPlaylists
        let smart = smartPlaylists
        return await Task.detached(priority: .utility) {
            evaluator.evaluate(
                playlist,
                tracks: library,
                sourceNames: names,
                randomSeed: seed,
                manualPlaylists: manual,
                smartPlaylists: smart
            ).count
        }.value
    }

    public func tracks(for manualPlaylist: ManualPlaylist) -> [Track] {
        manualPlaylist.trackIDs.compactMap { tracksByID[$0] }
    }

    public func tracks(inGenre genre: String) -> [Track] {
        let key = AlbumGrouper.normalizeGroupingToken(genre)
        return genresByID[key]?.tracks ?? []
    }

    public func albums(inGenre genre: String) -> [GroupedAlbum] {
        let key = AlbumGrouper.normalizeGroupingToken(genre)
        return genresByID[key]?.albums ?? []
    }

    public func categoryCount(for category: MobileLibraryCategory) -> Int {
        switch category {
        case .albums: return groupedAlbums.count
        case .artists: return artists.count
        case .songs: return tracks.count
        case .playlists: return manualPlaylists.count + smartPlaylists.count
        case .genres: return genres.count
        case .composers: return composers.count
        case .folders: return folders.count
        }
    }

    // MARK: - Off-Main-Thread Fuzzy & Power Search

    private nonisolated static let knownPowerQueryPrefixes: Set<String> = [
        "virtual", "custom", "is",
        "title", "artist", "album", "albumartist", "album_artist",
        "genre", "composer", "work", "movement", "conductor", "performer", "orchestra",
        "year", "originalyear", "original_year", "decade",
        "added", "dateadded", "date_added", "played", "lastplayed", "last_played",
        "format", "bitrate", "samplerate", "sample_rate", "bitdepth", "bit_depth",
        "rating", "plays", "playcount", "play_count",
        "skips", "skipped", "skipcount", "skip_count",
        "bpm", "duration", "dr", "dynamicrange", "dynamic_range",
        "integrity", "spectral", "spectral_verdict",
        "path", "filepath", "file_path", "source",
        "label", "recordlabel", "record_label",
        "comment", "grouping", "mood", "style",
        "hires", "hi_res", "is_hires", "lossless", "is_lossless",
        "offline", "is_offline", "corrupt", "is_corrupt",
        "loved", "is_loved", "compilation", "is_compilation",
        "cue", "iscue", "is_cue", "has"
    ]

    /// Detects structured SearchQueryParser syntax (`field:value`, `added:`, `played:`, `lossless:`, `cue:`,
    /// `year:`, `genre:`, `artist:`, `rating:`, `bpm:`, boolean `OR`/`NOT`, `-negation`, `/regex/`)
    /// so plain searches (including titles with colons like `"Re: Stacks"` or `"2001: A Space Odyssey"`)
    /// keep using the fast fuzzy index while power queries evaluate with `SearchQueryParser`.
    public nonisolated static func isStructuredPowerQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains(" OR ") || trimmed.contains(" AND ") || trimmed.hasPrefix("NOT ") || trimmed.contains(" NOT ") {
            return true
        }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        for token in tokens {
            let s = String(token)
            if s.hasPrefix("-") && s.count > 1 && !s.hasPrefix("--") {
                return true
            }
            if s.hasPrefix("/") && s.count > 2 && s.dropFirst().contains("/") {
                return true
            }
            if let colon = s.firstIndex(of: ":"), colon != s.startIndex {
                let valueStart = s.index(after: colon)
                guard valueStart < s.endIndex else { continue }
                let prefix = s[..<colon]
                let cleanedPrefix = (prefix.hasPrefix("-") ? prefix.dropFirst() : prefix).lowercased()
                if knownPowerQueryPrefixes.contains(cleanedPrefix) {
                    return true
                }
            }
        }
        return false
    }

    public func search(query: String, limitPerCategory: Int = 25) async -> FuzzyLibrarySearchResults {
        await search(query: query, limitPerCategory: limitPerCategory, filter: .all)
    }

    func search(query: String, limitPerCategory: Int = 25, filter: MobileSearchFilter) async -> FuzzyLibrarySearchResults {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let empty = FuzzyLibrarySearchResults(query: text)
        guard !text.isEmpty, !Task.isCancelled else { return empty }
        // Avoid overflowing the index's candidate and posting budgets for unbounded callers.
        let largestCategory = max(tracksByID.count, albumsByID.count, artists.count, composers.count,
                                  manualPlaylists.count + smartPlaylists.count)
        let limit = max(1, min(limitPerCategory, largestCategory))
        let isStructured = Self.isStructuredPowerQuery(text)
        // Avoid retaining `allTracks` across normal fuzzy searches so concurrent surgical patches never trigger a 65 MB CoW copy.
        let structuredTracks: [Track] = isStructured ? tracks : []
        let db = self.database
        let worker = Task.detached(priority: .userInitiated) {
            [fuzzyIndex, structuredTracks, tracksByID, albumsByID, albumIDByTrackID, sourceNamesByID,
             artists, artistKeysByTrackID, artistsByID, composers, manualPlaylists, smartPlaylists, smartPlaylistTracksByID] in
            guard !Task.isCancelled else { return empty }

            if isStructured {
                let start = CFAbsoluteTimeGetCurrent()
                let parsed = SearchQueryParser.parse(text)
                if parsed.root != nil {
                    let now = Date()
                    var matchedTracks: [Track] = []
                    matchedTracks.reserveCapacity(min(256, structuredTracks.count))
                    for track in structuredTracks {
                        guard !Task.isCancelled else { return empty }
                        if filter != .all && !filter.accepts(track) { continue }
                        let resolvedSourceName = track.sourceID.flatMap { sourceNamesByID[$0] }
                        if parsed.matches(track: track, sourceName: resolvedSourceName, referenceDate: now) {
                            matchedTracks.append(track)
                        }
                    }

                    let songHits: [FuzzyTrackMatch] = matchedTracks.prefix(limit).enumerated().map { idx, t in
                        FuzzyTrackMatch(
                            trackID: t.id,
                            title: t.displayTitle,
                            artist: t.artistDisplay,
                            album: t.album,
                            artworkHash: t.artworkHash,
                            score: max(1.0, 100.0 - Double(idx) * 0.1)
                        )
                    }

                    var seenAlbums = Set<String>()
                    var albumHits: [FuzzyAlbumMatch] = []
                    var artistCounts: [String: (name: String, count: Int)] = [:]
                    var composerCounts: [String: (name: String, count: Int)] = [:]

                    for track in matchedTracks {
                        if let albumID = albumIDByTrackID[track.id],
                           seenAlbums.insert(albumID).inserted,
                           let album = albumsByID[albumID],
                           albumHits.count < limit {
                            albumHits.append(FuzzyAlbumMatch(
                                albumKey: album.id,
                                album: album.title,
                                albumArtist: album.albumArtist,
                                artworkHash: album.artworkHash,
                                score: max(1.0, 95.0 - Double(albumHits.count) * 0.1)
                            ))
                        }
                        if let resolvedKeys = artistKeysByTrackID[track.id], !resolvedKeys.isEmpty {
                            for artistKey in resolvedKeys {
                                let name = artistsByID[artistKey]?.name ?? (track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay)
                                if var existing = artistCounts[artistKey] {
                                    existing.count += 1
                                    artistCounts[artistKey] = existing
                                } else {
                                    artistCounts[artistKey] = (name, 1)
                                }
                            }
                        } else {
                            let artistName = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
                            let artistKey = AlbumGrouper.normalizeGroupingToken(artistName)
                            if var existing = artistCounts[artistKey] {
                                existing.count += 1
                                artistCounts[artistKey] = existing
                            } else {
                                artistCounts[artistKey] = (artistName, 1)
                            }
                        }
                        for comp in track.composers {
                            let cleaned = AlbumGrouper.cleanDisplayString(comp)
                            guard !cleaned.isEmpty else { continue }
                            let compKey = AlbumGrouper.normalizeGroupingToken(cleaned)
                            if var existing = composerCounts[compKey] {
                                existing.count += 1
                                composerCounts[compKey] = existing
                            } else {
                                composerCounts[compKey] = (cleaned, 1)
                            }
                        }
                    }

                    let artistHits = artistCounts
                        .sorted { lhs, rhs in
                            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                            return lhs.value.name.localizedStandardCompare(rhs.value.name) == .orderedAscending
                        }
                        .prefix(limit)
                        .map { key, value in
                            FuzzyNameMatch(normalizedKey: key, name: value.name, trackCount: value.count, score: Double(value.count))
                        }

                    let composerHits = composerCounts
                        .sorted { lhs, rhs in
                            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                            return lhs.value.name.localizedStandardCompare(rhs.value.name) == .orderedAscending
                        }
                        .prefix(limit)
                        .map { key, value in
                            FuzzyNameMatch(normalizedKey: key, name: value.name, trackCount: value.count, score: Double(value.count))
                        }

                    return FuzzyLibrarySearchResults(
                        query: text,
                        songs: songHits,
                        albums: albumHits,
                        artists: artistHits,
                        composers: composerHits,
                        playlists: [],
                        lyricsMatches: [],
                        elapsedMilliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000
                    )
                }
            }

            let start = CFAbsoluteTimeGetCurrent()
            let normalized = FuzzySearchMatcher.normalize(text)
            let tokens = FuzzySearchMatcher.tokenize(normalized).map { Array($0.utf8) }
            func scoreName(_ name: String) -> Double? {
                guard !tokens.isEmpty else { return nil }
                let candidate = FuzzySearchMatcher.normalize(name)
                return FuzzySearchMatcher.scoreMatch(
                    normalizedQuery: normalized, queryTokenBytes: tokens,
                    candidateNormalized: candidate,
                    candidateTokens: FuzzySearchMatcher.tokenize(candidate).map { Array($0.utf8) }
                )
            }

            if filter == .all {
                let hits = fuzzyIndex.search(query: text, limitPerCategory: limit)
                guard !Task.isCancelled else { return empty }

                var liveArtists: [FuzzyNameMatch] = []
                if !tokens.isEmpty {
                    for group in artists {
                        guard !Task.isCancelled else { return empty }
                        if let rank = scoreName(group.name) {
                            liveArtists.append(FuzzyNameMatch(
                                normalizedKey: group.id,
                                name: group.name,
                                trackCount: group.songs.count,
                                score: rank
                            ))
                        }
                    }
                    liveArtists.sort { $0.score > $1.score }
                }

                var livePlaylists: [FuzzyPlaylistMatch] = []
                if !tokens.isEmpty {
                    for playlist in manualPlaylists {
                        guard !Task.isCancelled else { return empty }
                        if let rank = scoreName(playlist.name) {
                            livePlaylists.append(FuzzyPlaylistMatch(
                                playlistID: playlist.id, name: playlist.name, isSmart: false, score: rank
                            ))
                        }
                    }
                    for playlist in smartPlaylists {
                        guard !Task.isCancelled else { return empty }
                        if let rank = scoreName(playlist.name) {
                            livePlaylists.append(FuzzyPlaylistMatch(
                                playlistID: playlist.id, name: playlist.name, isSmart: true, score: rank
                            ))
                        }
                    }
                    livePlaylists.sort { $0.score > $1.score }
                }

                guard !Task.isCancelled else { return empty }
                let lyricHits = (try? await db.searchLyricsMatches(query: text, limit: limit)) ?? []
                guard !Task.isCancelled else { return empty }

                return FuzzyLibrarySearchResults(
                    query: hits.query,
                    songs: hits.songs,
                    albums: hits.albums,
                    artists: Array(liveArtists.prefix(limit)),
                    composers: hits.composers,
                    playlists: Array(livePlaylists.prefix(limit)),
                    lyricsMatches: lyricHits,
                    elapsedMilliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000
                )
            }

            // Group members may predate a surgical love change. Read the current snapshot by ID.
            @Sendable func accepts(_ id: UUID) -> Bool {
                !Task.isCancelled && tracksByID[id].map(filter.accepts) == true
            }
            func eligible(_ members: [Track]) -> Bool {
                members.contains { accepts($0.id) }
            }
            func eligibleSongs(_ members: [SharedSong]) -> Bool {
                members.contains { accepts($0.id) }
            }
            let hits = fuzzyIndex.search(
                query: text, limitPerCategory: limit,
                songFilter: accepts,
                albumFilter: { key in albumsByID[key].map { eligible($0.tracks) } == true }
            )
            guard !Task.isCancelled else { return empty }

            guard !tokens.isEmpty else { return empty }
            func names<Group>(_ groups: [Group], id: KeyPath<Group, String>, name: KeyPath<Group, String>,
                              songs: KeyPath<Group, [SharedSong]>) -> [FuzzyNameMatch] {
                var matches: [FuzzyNameMatch] = []
                for group in groups {
                    guard !Task.isCancelled else { return [] }
                    let members = group[keyPath: songs]
                    let title = group[keyPath: name]
                    guard let rank = scoreName(title), eligibleSongs(members) else { continue }
                    matches.append(FuzzyNameMatch(normalizedKey: group[keyPath: id], name: title,
                                                  trackCount: members.count, score: rank))
                }
                return Array(matches.sorted { $0.score > $1.score }.prefix(limit))
            }
            var playlists: [FuzzyPlaylistMatch] = []
            for playlist in manualPlaylists {
                guard !Task.isCancelled else { return empty }
                guard let rank = scoreName(playlist.name), playlist.trackIDs.contains(where: accepts) else { continue }
                playlists.append(FuzzyPlaylistMatch(playlistID: playlist.id, name: playlist.name,
                                                    isSmart: false, score: rank))
            }
            for playlist in smartPlaylists {
                guard !Task.isCancelled else { return empty }
                guard let rank = scoreName(playlist.name), smartPlaylistTracksByID[playlist.id].map({ eligibleSongs($0) }) == true else { continue }
                playlists.append(FuzzyPlaylistMatch(playlistID: playlist.id, name: playlist.name,
                                                    isSmart: true, score: rank))
            }
            let artistHits = names(artists, id: \.id, name: \.name, songs: \.songs)
            let composerHits = names(composers, id: \.id, name: \.name, songs: \.songs)
            guard !Task.isCancelled else { return empty }
            let lyricHits = (try? await db.searchLyricsMatches(query: text, limit: limit, trackFilter: accepts)) ?? []
            guard !Task.isCancelled else { return empty }
            return FuzzyLibrarySearchResults(
                query: text, songs: hits.songs, albums: hits.albums, artists: artistHits, composers: composerHits,
                playlists: Array(playlists.sorted { $0.score > $1.score }.prefix(limit)),
                lyricsMatches: lyricHits, elapsedMilliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000
            )
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    public func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        var updated = recentSearches.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > 12 {
            updated = Array(updated.prefix(12))
        }
        recentSearches = updated
        userDefaults.set(updated, forKey: Self.recentSearchesDefaultsKey)
    }

    public func removeRecentSearch(at offsets: IndexSet) {
        var updated = recentSearches
        updated.remove(atOffsets: offsets)
        recentSearches = updated
        userDefaults.set(updated, forKey: Self.recentSearchesDefaultsKey)
    }

    public func removeRecentSearch(_ query: String) {
        let updated = recentSearches.filter { $0 != query }
        recentSearches = updated
        userDefaults.set(updated, forKey: Self.recentSearchesDefaultsKey)
    }

    public func clearRecentSearches() {
        recentSearches = []
        userDefaults.removeObject(forKey: Self.recentSearchesDefaultsKey)
    }

    // MARK: - Playback Actions

    public func play(tracks: [Track], startingAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        let clamped = max(0, min(tracks.count - 1, index))
        guard let handler = onPlayTracks else { return }
        playRequests &+= 1
        let request = playRequests
        let changed = trackIDsNewerThanLists
        // Copying a whole library for one changed song takes several frames, so that happens beside the main thread.
        if tracks.count > 2_000, !changed.isEmpty {
            let table = tracksByID
            Task {
                let songs = await Task.detached(priority: .userInitiated) {
                    Self.replacing(changed, in: tracks, from: table)
                }.value
                // Another tap came meanwhile. It counts, not this one.
                guard request == self.playRequests else { return }
                await handler(songs, clamped)
            }
            return
        }
        let songs = upToDate(tracks)
        Task {
            await handler(songs, clamped)
        }
    }

    /// Shuffles large track lists off `@MainActor` so tapping Shuffle in a 50k-song list never stalls UI frames.
    public func playShuffled(tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard tracks.count > 2_000 else {
            play(tracks: tracks.shuffled(), startingAt: 0)
            return
        }
        guard let handler = onPlayTracks else { return }
        playRequests &+= 1
        let request = playRequests
        let changed = trackIDsNewerThanLists
        let table = changed.isEmpty ? nil : tracksByID
        Task {
            let shuffled = await Task.detached(priority: .userInitiated) { () -> [Track] in
                let mixed = tracks.shuffled()
                if let table, !changed.isEmpty {
                    return Self.replacing(changed, in: mixed, from: table)
                }
                return mixed
            }.value
            guard request == self.playRequests else { return }
            await handler(shuffled, 0)
        }
    }

    /// Materializes large `[SharedSong]` lists (and optionally shuffles) off `@MainActor`.
    func play(songs: [SharedSong], startingAt index: Int = 0, shuffled: Bool = false) {
        guard !songs.isEmpty else { return }
        guard songs.count > 2_000 else {
            let list = shuffled ? songs.map(\.song).shuffled() : songs.map(\.song)
            play(tracks: list, startingAt: shuffled ? 0 : index)
            return
        }
        let clamped = shuffled ? 0 : max(0, min(songs.count - 1, index))
        guard let handler = onPlayTracks else { return }
        playRequests &+= 1
        let request = playRequests
        let table = tracksByID
        Task {
            let materialized = await Task.detached(priority: .userInitiated) { () -> [Track] in
                let order = shuffled ? songs.indices.shuffled() : Array(songs.indices)
                var result: [Track] = []
                result.reserveCapacity(order.count)
                for idx in order {
                    let s = songs[idx]
                    result.append(table[s.id] ?? s.song)
                }
                return result
            }.value
            guard request == self.playRequests else { return }
            await handler(materialized, clamped)
        }
    }

    /// The player shows the heart, uses the volume and counts on from the plays of the copy it is given. Without this, a song loved in the list
    /// and then played had an empty heart in Now Playing, and the next tap there loved it again.
    private func upToDate(_ songs: [Track]) -> [Track] {
        trackIDsNewerThanLists.isEmpty ? songs : replacing(trackIDsNewerThanLists, in: songs)
    }

    public func playAlbum(_ album: GroupedAlbum, shuffled: Bool = false) {
        guard !album.tracks.isEmpty else { return }
        let list = shuffled ? album.tracks.shuffled() : album.tracks
        play(tracks: list, startingAt: 0)
    }

    public func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        onEnqueueNext?(upToDate(tracks))
    }

    public func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        onEnqueueLast?(upToDate(tracks))
    }

    public func activateSavedQueue(_ queue: SavedQueue) {
        if let onSwitchSavedQueue {
            Task {
                await onSwitchSavedQueue(queue.id)
            }
            return
        }
        let resolved = queue.trackIDs.compactMap { tracksByID[$0] }
        guard !resolved.isEmpty else { return }
        let idx = max(0, min(resolved.count - 1, queue.currentIndex))
        play(tracks: resolved, startingAt: idx)
    }

    public func deleteSavedQueue(id: UUID) async {
        do {
            if let onDeleteSavedQueue {
                await onDeleteSavedQueue(id)
            } else {
                try await database.deleteSavedQueue(id: id)
            }
            forgetSavedQueues([id])
        } catch {
            lastErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't delete this saved queue. Try again.")
            )
            MobileHaptics.error()
        }
    }

    private func forgetSavedQueues(_ ids: Set<UUID>) {
        savedQueueDeletions &+= 1
        savedQueues.removeAll { ids.contains($0.id) }
        homeShelfMutationRevision &+= 1
        invalidateHomeShelfCache()
    }

    // MARK: - Track Rating & Loved Mutations (Synced LWW + Change Log)

    public func toggleLoved(for track: Track) async {
        await setLoved(!track.isLoved, for: [track.id])
    }

    public func setLoved(_ isLoved: Bool, for trackIDs: [UUID]) async {
        guard !trackIDs.isEmpty else { return }
        do {
            if trackIDs.count == 1, let single = trackIDs.first {
                try await database.setLoved(trackID: single, isLoved: isLoved)
            } else {
                try await database.setTracksLoved(trackIDs: trackIDs, isLoved: isLoved)
            }
            let now = Date()
            applySurgicalTrackPatches(trackIDs: trackIDs) { track in
                track.isLoved = isLoved
                track.lovedUpdatedAt = now
            }
            tellPlayer(trackIDs.compactMap { tracksByID[$0] })
            if trackIDs.count == 1, let single = trackIDs.first {
                NotificationCenter.default.post(
                    name: .sonoKeepMobileTrackMetadataDidChange,
                    object: self,
                    userInfo: [
                        MobileTrackDeltaUserInfoKey.trackID: single,
                        MobileTrackDeltaUserInfoKey.isLoved: isLoved
                    ]
                )
            } else {
                postLibraryDidChangeNotification()
            }
        } catch {
            lastErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't update loved status. Try again.")
            )
            MobileHaptics.error()
        }
    }

    private func tellPlayer(_ updated: [Track]) {
        if updated.count > 1, let onTracksUpdated {
            onTracksUpdated(updated)
        } else {
            for track in updated { onTrackUpdated?(track) }
        }
    }

    /// The queue keeps the copy of each song it was given. After its folder or drive got another place, the player would not
    /// find it, and a heart, a play or a new title that a sync brought from the Mac was not in the queue until the next start.
    /// Songs that are no longer in the library leave the queue too: their files are deleted or can't be opened any more.
    private func tellPlayerAboutMovedSongs(before: SongTable, now songs: [Track]) {
        guard before.count > 0 else { return }
        Task { [weak self] in
            let (moved, gone) = await Task.detached(priority: .userInitiated) { () -> ([UUID], Set<UUID>) in
                var left = Set(before.ids)
                let moved = songs.compactMap { song -> UUID? in
                    left.remove(song.id)
                    guard let old = before.shared(song.id), Self.concernsPlayer(old.song, song) else { return nil }
                    return song.id
                }
                return (moved, left)
            }.value
            guard let self else { return }
            let stillGone = gone.filter { !self.tracksByID.contains($0) }
            if !stillGone.isEmpty { self.onTracksGone?(stillGone) }
            guard !moved.isEmpty else { return }
            self.tellPlayer(moved.compactMap { self.tracksByID[$0] })
        }
    }

    /// Whether the player and the queue show or use anything that is different now.
    nonisolated static func concernsPlayer(_ old: Track, _ new: Track) -> Bool {
        old.filePath != new.filePath || old.isLoved != new.isLoved || old.rating != new.rating
            || old.playCount != new.playCount || old.artworkHash != new.artworkHash
            || old.title != new.title || old.album != new.album
            || old.artists != new.artists || old.albumArtists != new.albumArtists
            || old.genres != new.genres || old.composers != new.composers || old.isCompilation != new.isCompilation
            || old.trackNumber != new.trackNumber || old.discNumber != new.discNumber || old.year != new.year
            || old.replayGainTrackDb != new.replayGainTrackDb || old.replayGainAlbumDb != new.replayGainAlbumDb
    }

    public func setStarRating(_ stars: Int, for trackIDs: [UUID]) async {
        let raw = MobileLibraryFormatting.rawRating(fromStars: stars)
        await setRawRating(raw, for: trackIDs)
    }

    public func setRawRating(_ rating0to100: Int, for trackIDs: [UUID]) async {
        guard !trackIDs.isEmpty else { return }
        let clamped = max(0, min(100, rating0to100))
        do {
            if trackIDs.count == 1, let single = trackIDs.first {
                try await database.setRating(trackID: single, rating: clamped)
            } else {
                try await database.setTracksRating(trackIDs: trackIDs, rating: clamped)
            }
            let now = Date()
            applySurgicalTrackPatches(trackIDs: trackIDs) { track in
                track.rating = clamped
                track.ratingUpdatedAt = now
            }
            tellPlayer(trackIDs.compactMap { tracksByID[$0] })
            if trackIDs.count == 1, let single = trackIDs.first {
                NotificationCenter.default.post(
                    name: .sonoKeepMobileTrackMetadataDidChange,
                    object: self,
                    userInfo: [
                        MobileTrackDeltaUserInfoKey.trackID: single,
                        MobileTrackDeltaUserInfoKey.rating: clamped
                    ]
                )
            } else {
                postLibraryDidChangeNotification()
            }
        } catch {
            lastErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't update the rating. Try again.")
            )
            MobileHaptics.error()
        }
    }

    /// Surgical O(1)–O(k) in-memory metadata patch avoiding full 50k-track SQLite reloads on
    /// play-count ticks, love toggles, and star ratings.
    func applyTrackMetadataDeltaNotification(_ notification: Notification) {
        guard let info = notification.userInfo,
              let trackID = info[MobileTrackDeltaUserInfoKey.trackID] as? UUID else {
            return
        }
        let isLoved = info[MobileTrackDeltaUserInfoKey.isLoved] as? Bool
        let rating = info[MobileTrackDeltaUserInfoKey.rating] as? Int
        let playCount = info[MobileTrackDeltaUserInfoKey.playCount] as? Int
        let lastPlayed = info[MobileTrackDeltaUserInfoKey.lastPlayed] as? Date
        let rgDb = info[MobileTrackDeltaUserInfoKey.replayGainTrackDb] as? Double
        let rgPeak = info[MobileTrackDeltaUserInfoKey.replayGainTrackPeak] as? Double
        let resume = info[MobileTrackDeltaUserInfoKey.resumePosition] as? Double

        let now = Date()
        if isLoading, tracksByID.contains(trackID) {
            if resume != nil { resumePositionPatchedDuringReload.insert(trackID) }
            if rgDb != nil { replayGainDbPatchedDuringReload.insert(trackID) }
            if rgPeak != nil { replayGainPeakPatchedDuringReload.insert(trackID) }
        }
        applySurgicalTrackPatches(trackIDs: [trackID], refreshSmartPlaylists: isLoved != nil || rating != nil || playCount != nil) { track in
            if let isLoved {
                track.isLoved = isLoved
                track.lovedUpdatedAt = now
            }
            if let rating {
                track.rating = rating
                track.ratingUpdatedAt = now
            }
            if let playCount {
                track.playCount = playCount
            }
            if let lastPlayed {
                track.lastPlayed = lastPlayed
            }
            if let resume { track.resumePositionSeconds = resume > 0 ? resume : nil }
            if let rgDb {
                track.replayGainTrackDb = rgDb
            }
            if let rgPeak {
                track.replayGainTrackPeak = rgPeak
            }
        }
        if playCount != nil {
            let db = self.database
            statsRefreshTask?.cancel()
            statsRefreshGeneration &+= 1
            let generation = statsRefreshGeneration
            statsRefreshTask = Task.detached(priority: .utility) { [weak self] in
                guard !Task.isCancelled, let stats = try? await db.fetchListeningStats(topLimit: 25), !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.statsRefreshGeneration == generation else { return }
                    self.playHistoryStats = stats
                }
            }
        }
    }

    /// A reload reads the library first and shows it a moment later. Keeps ratings, loves, plays, resume positions,
    /// and ReplayGain values patched in between, so live listening state does not jump back to an older snapshot.
    private func reapplyListeningChanges(
        _ changed: [Track],
        resumePatchedIDs: Set<UUID>,
        replayGainDbPatchedIDs: Set<UUID>,
        replayGainPeakPatchedIDs: Set<UUID>
    ) {
        guard !changed.isEmpty else { return }
        let newest = Dictionary(changed.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        applySurgicalTrackPatches(trackIDs: Array(newest.keys)) { track in
            guard let mine = newest[track.id] else { return }
            if (mine.ratingUpdatedAt ?? .distantPast) > (track.ratingUpdatedAt ?? .distantPast) {
                track.rating = mine.rating
                track.ratingUpdatedAt = mine.ratingUpdatedAt
            }
            if (mine.lovedUpdatedAt ?? .distantPast) > (track.lovedUpdatedAt ?? .distantPast) {
                track.isLoved = mine.isLoved
                track.lovedUpdatedAt = mine.lovedUpdatedAt
            }
            if (mine.lastPlayed ?? .distantPast) > (track.lastPlayed ?? .distantPast) {
                track.playCount = max(track.playCount, mine.playCount)
                track.lastPlayed = mine.lastPlayed
            }
            if resumePatchedIDs.contains(track.id) {
                track.resumePositionSeconds = mine.resumePositionSeconds
            }
            if replayGainDbPatchedIDs.contains(track.id) {
                track.replayGainTrackDb = mine.replayGainTrackDb
            }
            if replayGainPeakPatchedIDs.contains(track.id) {
                track.replayGainTrackPeak = mine.replayGainTrackPeak
            }
        }
    }

    /// Only looks up what changed. A genre can hold half the library.
    private func replacing(_ changed: Set<UUID>, in songs: [Track]) -> [Track] {
        Self.replacing(changed, in: songs, from: tracksByID)
    }

    private nonisolated static func replacing(_ changed: Set<UUID>, in songs: [Track], from table: SongTable) -> [Track] {
        var next = songs
        for index in songs.indices where changed.contains(songs[index].id) {
            if let live = table[songs[index].id] { next[index] = live }
        }
        return next
    }

    private func replacing(_ changed: Set<UUID>, in songs: [SharedSong]) -> [SharedSong] {
        var next = songs
        for index in songs.indices where changed.contains(songs[index].id) {
            if let live = tracksByID.shared(songs[index].id) { next[index] = live }
        }
        return next
    }

    private func replacing(_ changed: Set<String>, in albums: [GroupedAlbum]) -> [GroupedAlbum] {
        var next = albums
        for index in albums.indices where changed.contains(albums[index].id) {
            if let live = albumsByID[albums[index].id] { next[index] = live }
        }
        return next
    }

    public func applySurgicalTrackPatches(
        trackIDs: [UUID],
        refreshSmartPlaylists: Bool = true,
        mutate: (inout Track) -> Void
    ) {
        var touchedAlbumIDs = Set<String>()
        var touchedTrackIDSet = Set<UUID>()
        var touchedArtistIDs = Set<String>()
        var touchedGenreIDs = Set<String>()
        var touchedComposerIDs = Set<String>()
        var didMutate = false
        var loveChanged = false
        var playStatsChanged = false
        var statsChanged = false
        var resumeChanged = false
        var nonResumeChanged = false

        if isLoading { trackIDsUnknownDuringReload.formUnion(trackIDs.filter { !tracksByID.contains($0) }) }
        guard trackIDs.contains(where: { tracksByID.contains($0) }) else { return }
        let songsVersionBefore = songsVersion
        objectWillChange.send()
        for id in trackIDs {
            guard var updated = tracksByID[id] else { continue }
            let original = updated
            let wasLoved = updated.isLoved
            let oldLovedUpdatedAt = updated.lovedUpdatedAt
            let oldRating = updated.rating
            let oldPlayCount = updated.playCount
            let oldLastPlayed = updated.lastPlayed
            let oldResume = updated.resumePositionSeconds
            let oldGain = updated.replayGainTrackDb
            let oldPeak = updated.replayGainTrackPeak
            mutate(&updated)
            if !nonResumeChanged {
                var withoutResume = updated
                withoutResume.resumePositionSeconds = oldResume
                if withoutResume != original { nonResumeChanged = true }
            }
            if wasLoved != updated.isLoved || oldRating != updated.rating || oldPlayCount != updated.playCount
                || oldResume != updated.resumePositionSeconds
                || oldGain != updated.replayGainTrackDb || oldPeak != updated.replayGainTrackPeak {
                trackIDsNewerThanLists.insert(id)
            }
            if wasLoved != updated.isLoved || oldLovedUpdatedAt != updated.lovedUpdatedAt { loveChanged = true }
            if oldPlayCount != updated.playCount || oldLastPlayed != updated.lastPlayed {
                playStatsChanged = true
            }
            if oldRating != updated.rating || oldPlayCount != updated.playCount || oldLastPlayed != updated.lastPlayed {
                statsChanged = true
            }
            if oldResume != updated.resumePositionSeconds { resumeChanged = true }
            if isLoading {
                if oldResume != updated.resumePositionSeconds {
                    resumePositionPatchedDuringReload.insert(id)
                }
                if oldGain != updated.replayGainTrackDb {
                    replayGainDbPatchedDuringReload.insert(id)
                }
                if oldPeak != updated.replayGainTrackPeak {
                    replayGainPeakPatchedDuringReload.insert(id)
                }
            }
            tracksByID[id] = updated
            if let idx = trackIndexByID[id], allTracks.indices.contains(idx), allTracks[idx].id == id {
                allTracks[idx] = updated
            }
            touchedTrackIDSet.insert(id)
            if let albumID = albumIDByTrackID[id] {
                touchedAlbumIDs.insert(albumID)
            }
            if let aKeys = artistKeysByTrackID[id] {
                touchedArtistIDs.formUnion(aKeys)
            }
            if let gKeys = genreKeysByTrackID[id] {
                touchedGenreIDs.formUnion(gKeys)
            }
            if let cKeys = composerKeysByTrackID[id] {
                touchedComposerIDs.formUnion(cKeys)
            }
            didMutate = true
        }
        guard didMutate else { return }
        if songsVersion != songsVersionBefore {
            surgicalPatchLog.append((before: songsVersionBefore, after: songsVersion, ids: Array(touchedTrackIDSet)))
            if surgicalPatchLog.count > 256 {
                surgicalPatchLog.removeFirst(surgicalPatchLog.count - 256)
            }
        }
        songChangeCount &+= 1
        if isLoading { trackIDsPatchedDuringReload.formUnion(touchedTrackIDSet) }
        if loveChanged {
            lovedSongsInOrder = nil
        } else if nonResumeChanged, let existingLoved = lovedSongsInOrder {
            let touchedLoved = touchedTrackIDSet.filter { tracksByID[$0]?.isLoved == true }
            if !touchedLoved.isEmpty {
                lovedSongsInOrder = replacing(touchedLoved, in: existingLoved)
            }
        }
        let needsSmartRefresh = refreshSmartPlaylists && !smartPlaylists.isEmpty && nonResumeChanged
        if loveChanged || statsChanged || needsSmartRefresh {
            homeShelfMutationRevision &+= 1
            invalidateHomeShelfCache()
        } else if resumeChanged {
            // Only Continue Listening reads resumePositionSeconds; keep all other Home shelves cached.
            invalidateContinueListeningHomeShelves()
        }
        // The Songs list stays: its query changes when hearts, ratings or plays decide which songs it shows, its rows
        // ask for the live song, and `upToDate` gives the player the live song too.
        if loveChanged { lovedVersion &+= 1 }
        if statsChanged { trackStatsVersion &+= 1 }

        lastAlbumGridPatchStepsForTesting = 0
        lastSurgicalGroupPatchStepsForTesting = 0

        // Pure resume-position ticks (every ~10s during playback) only affect tracksByID/allTracks and
        // Continue Listening; skip copying groupedAlbums, artists, genres, composers, folders, and Home top-N caches.
        if nonResumeChanged {
            // Patch only the affected album(s) instead of re-grouping all 5,000 albums
            // Writing to a published list copies all of it and tells every page, so many songs at once change a list of their own.
            if !touchedAlbumIDs.isEmpty {
                var nextAlbums = groupedAlbums
                for albumID in touchedAlbumIDs {
                    guard let existing = albumsByID[albumID] else { continue }
                    let updatedAlbumTracks = replacing(touchedTrackIDSet, in: existing.tracks)
                    let rebuilt = GroupedAlbum(
                        id: existing.id,
                        title: existing.title,
                        albumArtist: existing.albumArtist,
                        releaseType: existing.releaseType,
                        year: existing.year,
                        discCount: existing.discCount,
                        trackCount: updatedAlbumTracks.count,
                        totalDurationSeconds: existing.totalDurationSeconds,
                        artworkHash: existing.artworkHash,
                        isCompilation: existing.isCompilation,
                        isLossless: existing.isLossless,
                        isHiRes: existing.isHiRes,
                        genres: existing.genres,
                        tracks: updatedAlbumTracks
                    )
                    albumsByID[albumID] = rebuilt
                    lastSurgicalGroupPatchStepsForTesting += 1
                    if let gIdx = albumIndexByID[albumID], nextAlbums.indices.contains(gIdx), nextAlbums[gIdx].id == albumID {
                        nextAlbums[gIdx] = rebuilt
                    } else if let gIdx = nextAlbums.firstIndex(where: { $0.id == albumID }) {
                        nextAlbums[gIdx] = rebuilt
                    }
                    if let rIdx = cachedRecentlyAddedAlbums.firstIndex(where: { $0.id == albumID }) {
                        cachedRecentlyAddedAlbums[rIdx] = rebuilt
                    }
                }
                groupedAlbums = nextAlbums
                // Keep the sorted Albums grid cache alive across surgical patches, updating touched albums in place
                // so context menus, drag-and-drop, and tag editing always read live Track values.
                if let cached = cachedAlbumGridResult {
                    let patchedAlbums: [GroupedAlbum]
                    if let indexByID = cached.indexByID {
                        var next = cached.albums
                        for albumID in touchedAlbumIDs {
                            lastAlbumGridPatchStepsForTesting += 1
                            if let idx = indexByID[albumID], next.indices.contains(idx), let live = albumsByID[albumID] {
                                next[idx] = live
                            }
                        }
                        patchedAlbums = next
                    } else {
                        lastAlbumGridPatchStepsForTesting += cached.albums.count
                        patchedAlbums = replacing(touchedAlbumIDs, in: cached.albums)
                    }
                    cachedAlbumGridResult = CachedAlbumGridResult(
                        query: cached.query,
                        albums: patchedAlbums,
                        anchors: cached.anchors,
                        indexByID: cached.indexByID
                    )
                }
            }

            // Surgically patch affected artists, genres, composers, and folders so no browser group holds stale Track snapshots.
            var nextArtists = touchedArtistIDs.isEmpty ? [] : artists
            for artistID in touchedArtistIDs {
                guard let idx = artistIndexByID[artistID], nextArtists.indices.contains(idx) else { continue }
                let existing = nextArtists[idx]
                lastSurgicalGroupPatchStepsForTesting += existing.songs.count
                let patchedSongs = replacing(touchedTrackIDSet, in: existing.songs)
                let patchedAlbums = replacing(touchedAlbumIDs, in: existing.albums)
                let rebuilt = MobileArtistGroup(
                    id: existing.id,
                    name: existing.name,
                    albums: patchedAlbums,
                    songs: patchedSongs,
                    artworkHash: existing.artworkHash
                )
                nextArtists[idx] = rebuilt
                artistsByID[artistID] = rebuilt
                artistsByFuzzyName[FuzzySearchMatcher.normalize(rebuilt.name)] = rebuilt
            }
            if !touchedArtistIDs.isEmpty { artists = nextArtists }

            var nextGenres = touchedGenreIDs.isEmpty ? [] : genres
            for genreID in touchedGenreIDs {
                guard let idx = genreIndexByID[genreID], nextGenres.indices.contains(idx) else { continue }
                let existing = nextGenres[idx]
                lastSurgicalGroupPatchStepsForTesting += existing.songs.count
                let patchedSongs = replacing(touchedTrackIDSet, in: existing.songs)
                let patchedAlbums = replacing(touchedAlbumIDs, in: existing.albums)
                let rebuilt = MobileCategoryGroup(
                    id: existing.id,
                    name: existing.name,
                    albums: patchedAlbums,
                    songs: patchedSongs,
                    artworkHash: existing.artworkHash
                )
                nextGenres[idx] = rebuilt
                genresByID[genreID] = rebuilt
                genresByFuzzyName[FuzzySearchMatcher.normalize(rebuilt.name)] = rebuilt
            }
            if !touchedGenreIDs.isEmpty { genres = nextGenres }

            var nextComposers = touchedComposerIDs.isEmpty ? [] : composers
            for composerID in touchedComposerIDs {
                guard let idx = composerIndexByID[composerID], nextComposers.indices.contains(idx) else { continue }
                let existing = nextComposers[idx]
                lastSurgicalGroupPatchStepsForTesting += existing.songs.count
                let patchedSongs = replacing(touchedTrackIDSet, in: existing.songs)
                let patchedAlbums = replacing(touchedAlbumIDs, in: existing.albums)
                let rebuilt = MobileCategoryGroup(
                    id: existing.id,
                    name: existing.name,
                    albums: patchedAlbums,
                    songs: patchedSongs,
                    artworkHash: existing.artworkHash
                )
                nextComposers[idx] = rebuilt
                composersByID[composerID] = rebuilt
                composersByFuzzyName[FuzzySearchMatcher.normalize(rebuilt.name)] = rebuilt
            }
            if !touchedComposerIDs.isEmpty { composers = nextComposers }

            if !folders.isEmpty && !touchedTrackIDSet.isEmpty {
                var targetFolderPaths = Set<String>()
                for id in touchedTrackIDSet {
                    if let paths = folderPathsByTrackID[id] {
                        targetFolderPaths.formUnion(paths)
                    }
                }
                if !targetFolderPaths.isEmpty {
                    let ancestorPaths = Self.ancestorFolderPaths(of: targetFolderPaths)
                    var changedNodes: [MobileFolderNode] = []
                    let patchedFolders = Self.patchFolderNodes(
                        folders,
                        touchedIDs: touchedTrackIDSet,
                        targetFolderPaths: targetFolderPaths,
                        ancestorPaths: ancestorPaths,
                        tracksByID: tracksByID,
                        changedNodes: &changedNodes
                    )
                    if patchedFolders.didChange {
                        folders = patchedFolders.nodes
                        for node in changedNodes {
                            foldersByPath[node.path] = node
                            if node.id != node.path {
                                foldersByPath[node.id] = node
                            }
                        }
                    }
                }
            }
        }

        if needsSmartRefresh {
            // Everything it works on is worked out again below, from newer songs.
            backgroundSmartRefreshTask?.cancel()
            backgroundSmartRefreshGeneration &+= 1
        }

        let syncRecompute = tracks.count <= 2_500
        if nonResumeChanged {
            // Keep the small (<= 128) Home top-N caches free of stale Track copies even when their sort order did not change
            // or while a large-library recompute is still pending on a background task.
            if !cachedRecentlyAddedTracks.isEmpty {
                cachedRecentlyAddedTracks = replacing(touchedTrackIDSet, in: cachedRecentlyAddedTracks)
            }
            if !(syncRecompute && playStatsChanged) {
                if !cachedRecentlyPlayedTracks.isEmpty {
                    cachedRecentlyPlayedTracks = replacing(touchedTrackIDSet, in: cachedRecentlyPlayedTracks)
                }
                if !cachedMostPlayedTracks.isEmpty {
                    cachedMostPlayedTracks = replacing(touchedTrackIDSet, in: cachedMostPlayedTracks)
                }
            }
            if !(syncRecompute && loveChanged) && !cachedLovedTracks.isEmpty {
                cachedLovedTracks = replacing(touchedTrackIDSet, in: cachedLovedTracks)
            }
            if !thisTimeLastYearTracks.isEmpty && thisTimeLastYearTracks.contains(where: { touchedTrackIDSet.contains($0.id) }) {
                thisTimeLastYearTracks = replacing(touchedTrackIDSet, in: thisTimeLastYearTracks)
            }
        }
        // Maintain cachedContinueListeningTracks incrementally in O(k) so Home never scans 50k tracks on @MainActor.
        var continueNeedsSort = false
        var existingContinueIDs = Set<UUID>()
        if !cachedContinueListeningTracks.isEmpty {
            var nextContinue: [Track] = []
            nextContinue.reserveCapacity(cachedContinueListeningTracks.count)
            for track in cachedContinueListeningTracks {
                if touchedTrackIDSet.contains(track.id), let live = tracksByID[track.id] {
                    if Self.isUnfinishedTrack(live) {
                        nextContinue.append(live)
                        existingContinueIDs.insert(live.id)
                        if playStatsChanged { continueNeedsSort = true }
                    }
                } else {
                    nextContinue.append(track)
                    existingContinueIDs.insert(track.id)
                }
            }
            cachedContinueListeningTracks = nextContinue
        }
        for id in touchedTrackIDSet where !existingContinueIDs.contains(id) {
            if let live = tracksByID[id], Self.isUnfinishedTrack(live) {
                cachedContinueListeningTracks.append(live)
                continueNeedsSort = true
            }
        }
        if continueNeedsSort && cachedContinueListeningTracks.count > 1 {
            let idxMap = trackIndexByID
            cachedContinueListeningTracks.sort { lhs, rhs in
                let d1 = lhs.lastPlayed ?? .distantPast
                let d2 = rhs.lastPlayed ?? .distantPast
                if d1 != d2 { return d1 > d2 }
                return (idxMap[lhs.id] ?? Int.max) < (idxMap[rhs.id] ?? Int.max)
            }
        }
        if !touchedArtistIDs.isEmpty && !cachedFavoriteArtists.isEmpty {
            for i in cachedFavoriteArtists.indices where touchedArtistIDs.contains(cachedFavoriteArtists[i].id) {
                if let live = artistsByID[cachedFavoriteArtists[i].id] {
                    cachedFavoriteArtists[i] = live
                }
            }
        }

        // Refresh lightweight Home top-N caches incrementally on background priority if large,
        // or immediately for small libraries.
        if syncRecompute {
            if playStatsChanged {
                cachedRecentlyPlayedTracks = Self.computeRecentlyPlayedTracks(from: tracks, limit: 128)
                cachedMostPlayedTracks = Self.computeMostPlayedTracks(from: tracks, limit: 64)
            }
            if loveChanged {
                cachedLovedTracks = Self.computeLovedTracks(from: tracks, limit: 128)
            }
            if playStatsChanged || loveChanged {
                cachedFavoriteArtists = Self.computeFavoriteArtists(from: artists, limit: 64)
            }
            if needsSmartRefresh {
                var nextSmart: [UUID: [SharedSong]] = [:]
                for playlist in smartPlaylists {
                    nextSmart[playlist.id] = smartEvaluator.evaluate(
                        playlist,
                        tracks: tracks,
                        sourceNames: sourceNamesByID,
                        randomSeed: randomOrderSeed,
                        manualPlaylists: manualPlaylists,
                        smartPlaylists: smartPlaylists
                    ).map { tracksByID.shared($0) }
                }
                smartPlaylistTracksByID = nextSmart
                smartIDsAwaitingRefresh = []
                smartMembershipVersion &+= 1
                publishControlPlaylistsToSharedGroup()
            }
        } else {
            // Skip spawning (and do NOT cancel any in-flight recompute from an earlier heart/play) when this
            // patch only touched fields that cannot affect play caches, loved cache, favorite artists, or smart playlists.
            guard loveChanged || playStatsChanged || needsSmartRefresh else { return }
            if loveChanged { lovedCacheAwaitsRefresh = true }
            if playStatsChanged { playCachesAwaitRefresh = true }
            if loveChanged || playStatsChanged { favoriteArtistsAwaitRefresh = true }
            if needsSmartRefresh { smartPlaylistsAwaitRefresh = true }

            let trackSnapshot = tracks
            let artistSnapshot = favoriteArtistsAwaitRefresh ? artists : []
            let shared = tracksByID
            let recomputePlay = playCachesAwaitRefresh
            let recomputeLoved = lovedCacheAwaitsRefresh
            let recomputeFavArtists = favoriteArtistsAwaitRefresh
            let smartList = smartPlaylistsAwaitRefresh ? smartPlaylists : []
            let manualList = manualPlaylists
            let names = sourceNamesByID
            let seed = randomOrderSeed
            backgroundPatchRecomputeTask?.cancel()
            backgroundPatchRecomputeGeneration &+= 1
            let generation = backgroundPatchRecomputeGeneration
            backgroundPatchRecomputeTask = Task.detached(priority: .utility) { [weak self] in
                guard !Task.isCancelled else { return }
                let rp = recomputePlay ? Self.computeRecentlyPlayedTracks(from: trackSnapshot, limit: 128) : nil
                let mp = recomputePlay ? Self.computeMostPlayedTracks(from: trackSnapshot, limit: 64) : nil
                let lv = recomputeLoved ? Self.computeLovedTracks(from: trackSnapshot, limit: 128) : nil
                let fa = recomputeFavArtists ? Self.computeFavoriteArtists(from: artistSnapshot, limit: 64) : nil
                var nextSmart: [UUID: [SharedSong]]?
                if !smartList.isEmpty {
                    let evaluator = SmartPlaylistEvaluator()
                    var map: [UUID: [SharedSong]] = [:]
                    for playlist in smartList {
                        if Task.isCancelled { return }
                        map[playlist.id] = evaluator.evaluate(
                            playlist,
                            tracks: trackSnapshot,
                            sourceNames: names,
                            randomSeed: seed,
                            manualPlaylists: manualList,
                            smartPlaylists: smartList
                        ).map { shared.shared($0) }
                    }
                    nextSmart = map
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.backgroundPatchRecomputeGeneration == generation else { return }
                    if let rp, let mp {
                        self.playCachesAwaitRefresh = false
                        self.cachedRecentlyPlayedTracks = rp.map { self.tracksByID[$0.id] ?? $0 }
                        self.cachedMostPlayedTracks = mp.map { self.tracksByID[$0.id] ?? $0 }
                    }
                    if let lv {
                        self.lovedCacheAwaitsRefresh = false
                        self.cachedLovedTracks = lv.map { self.tracksByID[$0.id] ?? $0 }
                    }
                    if let fa {
                        self.favoriteArtistsAwaitRefresh = false
                        self.cachedFavoriteArtists = fa.map { self.artistsByID[$0.id] ?? $0 }
                    }
                    // Not when a playlist changed meanwhile: that worked them out again with the new rules.
                    if let nextSmart, self.smartPlaylistsAwaitRefresh {
                        self.smartPlaylistsAwaitRefresh = false
                        self.smartPlaylistTracksByID = nextSmart
                        self.smartIDsAwaitingRefresh = []
                        self.smartMembershipVersion &+= 1
                        self.publishControlPlaylistsToSharedGroup()
                    }
                    self.homeShelfMutationRevision &+= 1
                    self.invalidateHomeShelfCache()
                    self.objectWillChange.send()
                }
            }
        }
    }

    // MARK: - Tag & Artwork Editing (Single & Batch, Syncs Back to Mac)

    private nonisolated static func inspectImageMetadata(_ data: Data) -> (width: Int, height: Int, mimeType: String) {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let typeID = CGImageSourceGetType(source) as String?
            let mimeType = typeID.flatMap { UTType($0)?.preferredMIMEType } ?? "image/jpeg"
            return (width, height, mimeType)
        }
        return (0, 0, "image/jpeg")
    }

    public func fetchFullLyrics(for trackID: UUID) async -> (plain: String?, syncedLRC: String?) {
        (try? await database.fetchLyrics(trackID: trackID)) ?? (nil, nil)
    }

    /// Changes the tags in the library, not in the music files. Stopping the task before the end changes nothing.
    public func applyTagEdits(_ draft: MobileTagEditDraft, to trackIDs: [UUID]) async throws {
        try await applyTagEdits(draft, to: trackIDs, progress: MobileTagProgress())
    }

    func applyTagEdits(_ draft: MobileTagEditDraft, to trackIDs: [UUID], progress: MobileTagProgress) async throws {
        var seen: Set<UUID> = []
        let ids = trackIDs.filter { seen.insert($0).inserted }
        guard !ids.isEmpty, draft.hasChanges else { return }
        try Task.checkCancellation()
        // Leaving the app right after Save must not stop it half-way.
        let time = MobileBackgroundTime("Tag edit")
        defer { time.end() }
        progress.start(ids.count)

        let existingTracks = try await database.fetchTracks(ids: ids)
        guard !existingTracks.isEmpty else { throw MobileTagEditError.songsGone }
        try Task.checkCancellation()

        let artworkCache = self.artworkCache
        let albumsSnapshot = self.groupedAlbums
        let albumsByIDSnapshot = self.albumsByID
        let albumsBefore = self.albumIDByTrackID
        let prepared = await Task.detached(priority: .userInitiated) { () -> PreparedTagEdit in
            var cover: ArtworkDimensions?
            if let data = draft.replacementArtworkData, !data.isEmpty {
                let stored = artworkCache.storeArtworkData(data)
                if let stored, stored.width > 0, stored.height > 0 {
                    cover = stored
                } else {
                    let inspected = Self.inspectImageMetadata(data)
                    cover = ArtworkDimensions(
                        width: inspected.width,
                        height: inspected.height,
                        mimeType: inspected.mimeType,
                        sha256: stored?.sha256 ?? MobileArtworkCache.sha256Hex(data)
                    )
                }
            }

            let grouping = Self.prepareTagEditGrouping(
                draft: draft,
                existingTracks: existingTracks,
                cover: cover,
                groupedAlbums: albumsSnapshot,
                albumsByID: albumsByIDSnapshot,
                albumsBefore: albumsBefore
            )
            return PreparedTagEdit(cover: cover, releaseTypes: grouping.releaseTypes, renamedAlbums: grouping.renamedAlbums)
        }.value
        try Task.checkCancellation()

        let commit = try await database.commitMobileTagEdit(
            draft,
            cover: prepared.cover,
            releaseTypes: prepared.releaseTypes,
            to: ids,
            originDeviceID: originDeviceID,
            onProgress: { done in
                try Task.checkCancellation()
                Task { @MainActor in progress.reach(done) }
            }
        )
        progress.reach(ids.count) // Songs that had these tags already were not written. Stop has nothing to stop now.
        guard let edit = commit.edit else { return }
        await takeNotesAlong(prepared.renamedAlbums)
        await showTagChanges(commit.tracks, changedCover: prepared.cover != nil || draft.removeArtwork)
        tagUndo.add(edit)
    }

    /// Gives every song of this edit its old tags back, except where they were changed again later.
    /// Returns the number of songs, 0 when the edit was undone already.
    @discardableResult
    func undoTagEdit(_ edit: MobileTagEditRecord) async throws -> Int {
        guard tagUndo.begin(edit) else { return 0 }
        let time = MobileBackgroundTime("Undo tag edit")
        defer {
            tagUndo.end()
            time.end()
        }
        let (songs, waiting) = tagUndo.split(edit)
        guard !songs.isEmpty else { throw MobileTagEditError.changedSince }
        let artwork = TrackMetadataField.artwork.rawValue
        let changedCover = songs.contains { $0.fields.contains(artwork) }
        var restored: [Track] = []
        var found = 0
        do {
            for start in stride(from: 0, to: songs.count, by: 200) {
                let end = min(start + 200, songs.count)
                let part = try await database.undoMobileTagEdit(
                    edit, songs: Array(songs[start..<end]), originDeviceID: originDeviceID
                )
                found += part.found
                restored += part.restored
                tagUndo.progress.reach(end)
            }
        } catch {
            // The edit stays in the history. A second try finishes the rest.
            if !restored.isEmpty { await showTagChanges(restored, changedCover: changedCover) }
            throw error
        }
        tagUndo.progress.reach(edit.songs.count)
        tagUndo.finish(edit, waiting: waiting)
        guard found > 0 else { throw MobileTagEditError.songsGone }
        guard !restored.isEmpty else { throw MobileTagEditError.changedSince }
        let albumsBefore = albumIDByTrackID
        await showTagChanges(restored, changedCover: changedCover)
        await takeNewerNotesBack(of: restored, albumsBefore: albumsBefore)
        return restored.count
    }

    private struct PreparedTagEdit: Sendable {
        let cover: ArtworkDimensions?
        let releaseTypes: [UUID: AlbumReleaseType]
        let renamedAlbums: Set<RenamedAlbum>
    }

    struct RenamedAlbum: Hashable, Sendable {
        let old: String
        let new: String
        let title: String
        let artist: String
    }

    /// Computes post-edit `releaseTypes` and `renamedAlbums` without cloning or re-grouping the entire library.
    /// When `draft` changes no grouping/release-type fields and all edited tracks are already indexed, skips
    /// `AlbumGrouper.group` entirely. Otherwise scopes `AlbumGrouper.group` to only albums sharing a normalized
    /// album-title key (the suffix after `"|"`) with any edited track's pre- or post-edit album, which is
    /// mathematically identical to full-library grouping (including compilation promotion and album merges).
    nonisolated static func prepareTagEditGrouping(
        draft: MobileTagEditDraft,
        existingTracks: [Track],
        cover: ArtworkDimensions?,
        groupedAlbums: [GroupedAlbum],
        albumsByID: [String: GroupedAlbum],
        albumsBefore: [UUID: String]
    ) -> (releaseTypes: [UUID: AlbumReleaseType], renamedAlbums: Set<RenamedAlbum>) {
        // Fast path: non-grouping edits (title, year, genre, lyrics, artwork, track number, etc.) cannot change
        // album membership, album ID, or releaseType.
        if !draft.affectsAlbumGroupingOrReleaseType {
            var releaseTypes: [UUID: AlbumReleaseType] = [:]
            releaseTypes.reserveCapacity(existingTracks.count)
            var allKnown = true
            for track in existingTracks {
                if let oldAlbumID = albumsBefore[track.id], let existingAlbum = albumsByID[oldAlbumID] {
                    releaseTypes[track.id] = existingAlbum.releaseType
                } else {
                    allKnown = false
                    break
                }
            }
            if allKnown {
                return (releaseTypes, [])
            }
        }

        func albumTitleKey(forAlbumTitle raw: String) -> String {
            let base = AlbumGrouper.stripDiscSuffix(from: raw).baseTitle
            return AlbumGrouper.normalizeGroupingToken(base.isEmpty ? "Unknown Album" : base)
        }

        func albumTitleKey(for album: GroupedAlbum) -> String {
            if let bar = album.id.firstIndex(of: "|") {
                let tail = album.id[album.id.index(after: bar)...]
                // When the artist name contains no "|", the suffix after the first "|" is exact.
                if !tail.contains("|") {
                    return String(tail)
                }
            }
            if let sample = album.tracks.first {
                return albumTitleKey(forAlbumTitle: sample.album)
            }
            return albumTitleKey(forAlbumTitle: album.title)
        }

        var patchedByID: [UUID: Track] = [:]
        patchedByID.reserveCapacity(existingTracks.count)
        var affectedTitleKeys = Set<String>()
        for original in existingTracks {
            let patched = draft.applied(to: original, cover: cover).track
            patchedByID[original.id] = patched
            affectedTitleKeys.insert(albumTitleKey(forAlbumTitle: original.album))
            affectedTitleKeys.insert(albumTitleKey(forAlbumTitle: patched.album))
            if let oldID = albumsBefore[original.id], let oldAlbum = albumsByID[oldID] {
                affectedTitleKeys.insert(albumTitleKey(for: oldAlbum))
            }
        }

        var scopedTracks: [Track] = []
        var seenTrackIDs = Set<UUID>()
        for album in groupedAlbums {
            guard affectedTitleKeys.contains(albumTitleKey(for: album)) else { continue }
            for track in album.tracks where seenTrackIDs.insert(track.id).inserted {
                scopedTracks.append(patchedByID[track.id] ?? track)
            }
        }
        for original in existingTracks where seenTrackIDs.insert(original.id).inserted {
            if let patched = patchedByID[original.id] {
                scopedTracks.append(patched)
            }
        }

        var releaseTypes: [UUID: AlbumReleaseType] = [:]
        releaseTypes.reserveCapacity(existingTracks.count)
        let albums = AlbumGrouper.group(tracks: scopedTracks)
        let albumIDs = Set(albums.map(\.id))
        var renamed = Set<RenamedAlbum>()
        for album in albums {
            for track in album.tracks where patchedByID[track.id] != nil {
                releaseTypes[track.id] = album.releaseType
                guard let old = albumsBefore[track.id], old != album.id, !albumIDs.contains(old) else { continue }
                renamed.insert(RenamedAlbum(old: old, new: album.id, title: album.title, artist: album.albumArtist))
            }
        }
        return (releaseTypes, renamed)
    }

    /// A note belongs to the name of its album and artist, so it would be gone from the page after either is corrected.
    /// The old one stays too: Undo gives the album its old name back.
    private func takeNotesAlong(_ renamed: Set<RenamedAlbum>) async {
        for album in renamed {
            guard let note = await albumNotesStore.note(forKey: album.old), !note.isEmpty,
                  await albumNotesStore.note(forKey: album.new) == nil else { continue }
            let copy = try? await albumNotesStore.save(
                albumKey: album.new, albumTitle: album.title, albumArtist: album.artist,
                note: note.note, acquiredNote: note.acquiredNote, updatedAt: await dateForNote(at: album.new)
            )
            guard copy != nil else { continue }
            try? await database.deleteSidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.albumNote, entityID: album.new
            )
        }
    }

    /// Later than a note deleted there, also by a Mac whose clock runs ahead. Otherwise the next sync deletes this one too.
    private func dateForNote(at key: String) async -> Date {
        (try? await database.editTime(afterDeletionOf: key, entityKind: SidecarMergeEngine.EntityKind.albumNote)) ?? Date()
    }

    /// A note that was written while the album had the other name would be gone from its page after Undo. Of two notes
    /// the one written last counts.
    private func takeNewerNotesBack(of restored: [Track], albumsBefore: [UUID: String]) async {
        var seen: Set<String> = []
        for track in restored {
            guard let old = albumsBefore[track.id], let album = album(containing: track.id), old != album.id,
                  albumsByID[old] == nil, seen.insert(old).inserted,
                  let written = await albumNotesStore.note(forKey: old), !written.isEmpty else { continue }
            if let existing = await albumNotesStore.note(forKey: album.id) {
                guard existing.updatedAt < written.updatedAt,
                      existing.note != written.note || existing.acquiredNote != written.acquiredNote else { continue }
            }
            let copy = try? await albumNotesStore.save(
                albumKey: album.id, albumTitle: album.title, albumArtist: album.albumArtist,
                note: written.note, acquiredNote: written.acquiredNote, updatedAt: await dateForNote(at: album.id)
            )
            guard copy != nil else { continue }
            try? await database.deleteSidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.albumNote, entityID: album.id
            )
        }
    }

    private func showTagChanges(_ changed: [Track], changedCover: Bool) async {
        // A task of its own: Stop may have come after the last song was written, and the lists must show it anyway.
        let refresh = Task {
            if changedCover {
                let cache = artworkCache
                await Task.detached(priority: .userInitiated) {
                    let paths = Set(changed.lazy.map(\.filePath).filter { !$0.isEmpty })
                    for path in paths { cache.invalidate(hash: MobileArtworkCache.pathCacheHash(for: path)) }
                }.value
            }
            await reload()
            // A newer reload can take the place of this one, and only after it the songs here have their new tags.
            while isLoading { try? await Task.sleep(for: .milliseconds(20)) }
            tellPlayer(changed.map { tracksByID[$0.id] ?? $0 })
            postLibraryDidChangeNotification()
        }
        await refresh.value
    }

    // MARK: - Manual & Smart Playlists CRUD

    /// Pinning a playlist to Home writes its name down as the title of the section. When the playlist gets a new name,
    /// here or on the Mac, the title goes along. A title somebody typed stays.
    private func letHomeFollowNewNames(manual: [ManualPlaylist], smart: [SmartPlaylist]) {
        var customization = homeCustomization
        for index in customization.pinnedSections.indices {
            guard case .manualPlaylist(let id) = customization.pinnedSections[index].source,
                  let old = manualPlaylists.first(where: { $0.id == id })?.name,
                  let new = manual.first(where: { $0.id == id })?.name,
                  old != new, customization.pinnedSections[index].title == old else { continue }
            customization.pinnedSections[index].title = new
        }
        if customization != homeCustomization { homeCustomization = customization }

        var config = homeConfig
        var isChanged = false
        for index in config.sections.indices {
            guard case .smartPlaylist(let id) = config.sections[index].kind,
                  let old = smartPlaylists.first(where: { $0.id == id })?.name,
                  let new = smart.first(where: { $0.id == id })?.name,
                  old != new, config.sections[index].customTitle == old else { continue }
            config.sections[index].customTitle = new
            isChanged = true
        }
        if isChanged { homeConfig = config }
    }

    private func upsertManualPlaylistInMemory(_ playlist: ManualPlaylist) {
        var next = manualPlaylists
        if let idx = next.firstIndex(where: { $0.id == playlist.id }) {
            next[idx] = playlist
        } else {
            next.append(playlist)
        }
        next.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        letHomeFollowNewNames(manual: next, smart: smartPlaylists)
        manualPlaylists = next
        refreshSmartPlaylistsAfterPlaylistMutation()
        publishControlPlaylistsToSharedGroup()
    }

    private func removeManualPlaylistInMemory(id: UUID) {
        manualPlaylists.removeAll { $0.id == id }
        playlistSummaries.removeValue(forKey: id)
        refreshSmartPlaylistsAfterPlaylistMutation()
        publishControlPlaylistsToSharedGroup()
    }

    private func upsertSmartPlaylistInMemory(_ playlist: SmartPlaylist) {
        var next = smartPlaylists
        if let idx = next.firstIndex(where: { $0.id == playlist.id }) {
            next[idx] = playlist
        } else {
            next.append(playlist)
        }
        next.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        letHomeFollowNewNames(manual: manualPlaylists, smart: next)
        smartPlaylists = next
        if allTracks.count > Self.smartPlaylistsWaitAbove, smartPlaylistTracksByID[playlist.id] == nil {
            // In a very large library looking for the songs at once would stop the page for seconds.
            smartPlaylistTracksByID[playlist.id] = []
        }
        refreshSmartPlaylistsAfterPlaylistMutation(changedSmartID: playlist.id)
        publishControlPlaylistsToSharedGroup()
    }

    private func removeSmartPlaylistInMemory(id: UUID) {
        smartPlaylists.removeAll { $0.id == id }
        smartPlaylistTracksByID.removeValue(forKey: id)
        refreshSmartPlaylistsAfterPlaylistMutation()
        publishControlPlaylistsToSharedGroup()
    }

    /// Up to this many songs a new smart playlist shows its songs at once instead of "No Matching Songs" for a moment.
    private static let smartPlaylistsWaitAbove = 10_000

    nonisolated static func smartPlaylistReferencesPlaylist(_ group: SmartRuleGroup) -> Bool {
        for child in group.children {
            switch child {
            case .predicate(let pred):
                if pred.field == .playlist { return true }
            case .group(let nested):
                if smartPlaylistReferencesPlaylist(nested) { return true }
            }
        }
        return false
    }

    private func refreshSmartPlaylistsAfterPlaylistMutation(changedSmartID: UUID? = nil) {
        playlistMutationVersion &+= 1
        homeShelfMutationRevision &+= 1
        invalidateHomeShelfCache()
        // A heart or a play whose lists were not worked out yet can concern every smart playlist.
        let allWait = smartPlaylistsAwaitRefresh
        smartPlaylistsAwaitRefresh = false
        guard !smartPlaylists.isEmpty else {
            smartIDsAwaitingRefresh = []
            smartPlaylistTracksByID = [:]
            smartMembershipVersion &+= 1
            return
        }
        let smart = smartPlaylists
        let affectedSmart = smart.filter { sp in
            allWait || sp.id == changedSmartID || smartIDsAwaitingRefresh.contains(sp.id)
                || smartPlaylistTracksByID[sp.id] == nil
                || Self.smartPlaylistReferencesPlaylist(sp.rootGroup)
        }
        guard !affectedSmart.isEmpty else { return }

        let trackSnapshot = tracks
        let shared = tracksByID
        let names = sourceNamesByID
        let manual = manualPlaylists
        let seed = randomOrderSeed
        if trackSnapshot.count <= 500 {
            var evaluated = smartPlaylistTracksByID
            for sp in affectedSmart {
                evaluated[sp.id] = smartEvaluator.evaluate(
                    sp,
                    tracks: trackSnapshot,
                    sourceNames: names,
                    randomSeed: randomOrderSeed,
                    manualPlaylists: manual,
                    smartPlaylists: smart
                ).map { shared.shared($0) }
            }
            smartPlaylistTracksByID = evaluated
            smartIDsAwaitingRefresh = []
            smartMembershipVersion &+= 1
        } else {
            smartIDsAwaitingRefresh = Set(affectedSmart.map(\.id))
            if trackSnapshot.count > Self.smartPlaylistsWaitAbove {
                for sp in affectedSmart where smartPlaylistTracksByID[sp.id] == nil {
                    smartPlaylistTracksByID[sp.id] = []
                }
            }
            backgroundSmartRefreshTask?.cancel()
            backgroundSmartRefreshGeneration &+= 1
            let generation = backgroundSmartRefreshGeneration
            // Someone looks at the playlist that was just saved. At the lowest priority a busy phone left it empty for long.
            let priority: TaskPriority = changedSmartID == nil ? .utility : .userInitiated
            backgroundSmartRefreshTask = Task.detached(priority: priority) { [weak self] in
                let evaluator = SmartPlaylistEvaluator()
                if let changedSmartID, let target = affectedSmart.first(where: { $0.id == changedSmartID }) {
                    guard !Task.isCancelled else { return }
                    let targetTracks = evaluator.evaluate(
                        target,
                        tracks: trackSnapshot,
                        sourceNames: names,
                        randomSeed: seed,
                        manualPlaylists: manual,
                        smartPlaylists: smart
                    ).map { shared.shared($0) }
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.backgroundSmartRefreshGeneration == generation else { return }
                        self.smartPlaylistTracksByID[changedSmartID] = targetTracks
                        self.smartIDsAwaitingRefresh.remove(changedSmartID)
                        self.smartMembershipVersion &+= 1
                    }
                }
                var evaluated: [UUID: [SharedSong]] = [:]
                evaluated.reserveCapacity(affectedSmart.count)
                for sp in affectedSmart {
                    if Task.isCancelled { return }
                    if let changedSmartID, sp.id == changedSmartID { continue }
                    evaluated[sp.id] = evaluator.evaluate(
                        sp,
                        tracks: trackSnapshot,
                        sourceNames: names,
                        randomSeed: seed,
                        manualPlaylists: manual,
                        smartPlaylists: smart
                    ).map { shared.shared($0) }
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.backgroundSmartRefreshGeneration == generation else { return }
                    for (id, matches) in evaluated {
                        self.smartPlaylistTracksByID[id] = matches
                    }
                    self.smartIDsAwaitingRefresh = []
                    self.smartMembershipVersion &+= 1
                    self.homeShelfMutationRevision &+= 1
                    self.invalidateHomeShelfCache()
                    self.publishControlPlaylistsToSharedGroup()
                }
            }
        }
    }

    @discardableResult
    public func createManualPlaylist(
        name: String,
        description: String = "",
        trackIDs: [UUID] = []
    ) async throws -> ManualPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? String(localized: "Untitled Playlist") : trimmed
        let now = Date()
        let playlist = ManualPlaylist(
            name: finalName,
            trackIDs: trackIDs,
            dateCreated: now,
            dateModified: now,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        try await database.upsertManualPlaylist(playlist)
        upsertManualPlaylistInMemory(playlist)
        postLibraryDidChangeNotification()
        return playlist
    }

    public func updateManualPlaylist(_ playlist: ManualPlaylist) async throws {
        var updated = playlist
        updated.dateModified = Date()
        try await database.upsertManualPlaylist(updated)
        upsertManualPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    func updateManualPlaylistDetails(_ draft: ManualPlaylist) async throws {
        let updated = try await database.editMobilePlaylist(id: draft.id) { current in
            current.name = draft.name
            current.description = draft.description
        }
        upsertManualPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    public func addTracks(_ trackIDs: [UUID], toManualPlaylist playlistID: UUID) async throws {
        try await addTracks(trackIDs, toManualPlaylist: playlistID, at: .bottom)
    }

    /// Inserts tracks into a manual playlist at the top, bottom, or a specific index (fixes M16).
    public func addTracks(
        _ trackIDs: [UUID],
        toManualPlaylist playlistID: UUID,
        at position: PlaylistInsertPosition,
        leavingOutExisting: Bool = false
    ) async throws {
        guard !trackIDs.isEmpty else { return }
        let updated = try await database.editMobilePlaylist(id: playlistID) { current in
            let present = leavingOutExisting ? Set(current.trackIDs) : []
            let added = trackIDs.filter { !present.contains($0) }
            switch position {
            case .top:
                current.trackIDs.insert(contentsOf: added, at: 0)
            case .bottom:
                current.trackIDs.append(contentsOf: added)
            case .atIndex(let index):
                let clamped = max(0, min(current.trackIDs.count, index))
                current.trackIDs.insert(contentsOf: added, at: clamped)
            }
        }
        upsertManualPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    /// How many of these songs the playlist holds already.
    func songsAlready(inManualPlaylist playlistID: UUID, of trackIDs: [UUID]) -> Int {
        guard let playlist = manualPlaylist(by: playlistID) else { return 0 }
        return Self.overlapCount(in: playlist.trackIDs, for: trackIDs)
    }

    /// Counts how many entries in `candidateIDs` (preserving duplicates) appear in `playlistIDs`.
    /// Builds a `Set` on the smaller array and exits early once all unique candidates are found,
    /// avoiding a 50,000-element `Set` allocation on `@MainActor` when adding one song or album.
    nonisolated static func overlapCount(
        in playlistIDs: [UUID],
        for candidateIDs: [UUID],
        onSetInsert: (() -> Void)? = nil,
        onScanStep: (() -> Void)? = nil
    ) -> Int {
        guard !playlistIDs.isEmpty, !candidateIDs.isEmpty else { return 0 }
        if candidateIDs.count < playlistIDs.count {
            var wanted = Set<UUID>()
            wanted.reserveCapacity(candidateIDs.count)
            for id in candidateIDs {
                onSetInsert?()
                wanted.insert(id)
            }
            var found = Set<UUID>()
            found.reserveCapacity(wanted.count)
            for id in playlistIDs {
                onScanStep?()
                if wanted.contains(id) {
                    found.insert(id)
                    if found.count == wanted.count { break }
                }
            }
            guard !found.isEmpty else { return 0 }
            var total = 0
            for id in candidateIDs where found.contains(id) { total += 1 }
            return total
        }
        var present = Set<UUID>()
        present.reserveCapacity(playlistIDs.count)
        for id in playlistIDs {
            onSetInsert?()
            present.insert(id)
        }
        var total = 0
        for id in candidateIDs {
            onScanStep?()
            if present.contains(id) { total += 1 }
        }
        return total
    }

    public func removeTracks(
        at offsets: IndexSet,
        fromManualPlaylist playlistID: UUID,
        expectedTrackIDs: [UUID]? = nil,
        visibleSlots: [Int]? = nil
    ) async throws {
        let expected = expectedTrackIDs ?? manualPlaylist(by: playlistID)?.trackIDs
        guard let expected else { throw MobilePlaylistError.missing }
        let rows = visibleSlots ?? expected.indices.filter { tracksByID.contains(expected[$0]) }
        guard rows.allSatisfy(expected.indices.contains),
              offsets.allSatisfy(rows.indices.contains) else {
            throw MobilePlaylistError.changed
        }
        let positions = IndexSet(offsets.map { rows[$0] })
        let expectedPairs = positions.map { ($0, expected[$0]) }
        let updated = try await database.editMobilePlaylist(id: playlistID, expected: expected) { current in
            for (slot, expectedID) in expectedPairs {
                guard current.trackIDs.indices.contains(slot), current.trackIDs[slot] == expectedID else {
                    return
                }
            }
            current.trackIDs.remove(atOffsets: positions)
        }
        upsertManualPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    public func moveTracks(
        from source: IndexSet,
        to destination: Int,
        inManualPlaylist playlistID: UUID,
        expectedTrackIDs: [UUID]? = nil,
        visibleSlots: [Int]? = nil
    ) async throws {
        let expected = expectedTrackIDs ?? manualPlaylist(by: playlistID)?.trackIDs
        guard let expected else { throw MobilePlaylistError.missing }
        let rows = visibleSlots ?? expected.indices.filter { tracksByID.contains(expected[$0]) }
        guard rows.allSatisfy(expected.indices.contains),
              source.allSatisfy(rows.indices.contains),
              (0...rows.count).contains(destination) else {
            throw MobilePlaylistError.changed
        }
        // Reorder visible occurrences only. Unsynced items retain their slots even
        // when an identical song appears more than once in the same playlist.
        let updated = try await database.editMobilePlaylist(id: playlistID, expected: expected) { current in
            var visible = rows.map { expected[$0] }
            visible.move(fromOffsets: source, toOffset: destination)
            for (index, row) in rows.enumerated() {
                guard current.trackIDs.indices.contains(row) else { return }
                current.trackIDs[row] = visible[index]
            }
        }
        upsertManualPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    public func deleteManualPlaylist(id: UUID) async throws {
        try await database.deleteManualPlaylist(id: id)
        var nextCustom = homeCustomization
        nextCustom.pinnedSections.removeAll { section in
            if case .manualPlaylist(let pid) = section.source { return pid == id }
            return false
        }
        homeCustomization = nextCustom
        removeManualPlaylistInMemory(id: id)
        postLibraryDidChangeNotification()
    }

    // MARK: - Local Playlist Import (100% Offline)

    public func importM3UPlaylist(from url: URL) async throws -> MobileM3UImportResult {
        let trackSnapshot = self.tracks
        let parsed = try await Task.detached(priority: .userInitiated) { () throws -> MobileM3UImportResult in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let imported = try PlaylistFileIO.importPlaylist(from: url)

            // The same matching as on the Mac: by path, then by file name and folders, then by title. Only a song whose file has
            // another name here is looked for by artist and title.
            func key(_ artist: String, _ title: String) -> String? {
                let title = AlbumGrouper.normalizeGroupingToken(title)
                return title.isEmpty ? nil : AlbumGrouper.normalizeGroupingToken(artist) + "|" + title
            }
            var byTitleArtist: [String: UUID] = [:]
            byTitleArtist.reserveCapacity(trackSnapshot.count)
            for track in trackSnapshot {
                if let name = key(track.artistDisplay, track.displayTitle) { byTitleArtist[name] = track.id }
            }
            let found = zip(imported.entries, PlaylistFileIO.matches(for: imported.entries, in: trackSnapshot)).map { entry, match in
                match ?? entry.title.flatMap { key(entry.artist ?? "", $0) }.flatMap { byTitleArtist[$0] }
            }
            let matchedIDs = found.compactMap { $0 }
            let unmatchedCount = found.count - matchedIDs.count

            let playlistName = imported.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "Imported Playlist")
                : imported.name
            return MobileM3UImportResult(
                playlistName: playlistName,
                matchedTrackIDs: matchedIDs,
                unmatchedCount: unmatchedCount
            )
        }.value

        if !parsed.matchedTrackIDs.isEmpty {
            _ = try await createManualPlaylist(name: parsed.playlistName, trackIDs: parsed.matchedTrackIDs)
        }
        return parsed
    }

    public func upsertSmartPlaylist(_ playlist: SmartPlaylist) async throws {
        var updated = playlist
        let trimmed = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmed.isEmpty ? String(localized: "Untitled Smart Playlist") : trimmed
        updated.dateModified = Date()
        try await database.upsertSmartPlaylist(updated)
        upsertSmartPlaylistInMemory(updated)
        postLibraryDidChangeNotification()
    }

    public func deleteSmartPlaylist(id: UUID) async throws {
        try await database.deleteSmartPlaylist(id: id)
        var nextConfig = homeConfig
        nextConfig.remove(kind: .smartPlaylist(id))
        homeConfig = nextConfig
        removeSmartPlaylistInMemory(id: id)
        postLibraryDidChangeNotification()
    }

    // MARK: - Explicit-Confirmation Track Deletion

    /// Removes tracks from the local library (and optionally removes managed local files inside `MobileAppGroup.musicDirectoryURL`).
    /// UI callers must always require explicit user confirmation before invoking this method.
    public func deleteTracks(ids: [UUID], removeManagedLocalFiles: Bool = false) async throws {
        guard !ids.isEmpty else { return }
        let removed = ids.compactMap { tracksByID[$0] }
        await beforeTracksDeleted?(Set(ids))
        let leftover = try await database.deleteMobileTracks(
            ids: ids, managedDirectory: removeManagedLocalFiles ? musicDirectoryURL : nil
        )
        RemovedLinkedSongs.add(removed)
        onTracksDeleted?(Set(ids))
        await reload()
        postLibraryDidChangeNotification()
        if leftover > 0 { throw MusicCleanupError(count: leftover) }
    }

    // MARK: - Home Config & Cosmetics Persistence

    public func updateHomeConfig(_ config: HomeSectionConfig) {
        homeConfig = config
    }

    public func resetHomeConfigToDefault() {
        homeConfig = .default
        homeCustomization = MobileHomeCustomizationStore()
    }

    public func updateHomeCustomization(_ customization: MobileHomeCustomizationStore) {
        homeCustomization = customization
    }

    public func presentation(forHomeSectionID id: String) -> MobileHomeSectionPresentation {
        homeCustomization.presentation(for: id)
    }

    public func folderNode(atPath path: String) -> MobileFolderNode? {
        folder(byPath: path)
    }

    /// The folders around `folder`, outermost first ("On This Device › Jazz"). Empty for a top-level folder.
    func location(of folder: MobileFolderNode) -> String {
        var names: [String] = []
        var path = (folder.path as NSString).deletingLastPathComponent
        while path.count > 1, let parent = foldersByPath[path] {
            names.insert(parent.name, at: 0)
            path = (path as NSString).deletingLastPathComponent
        }
        return names.joined(separator: " › ")
    }

    /// "12 songs · On This Device › Jazz"
    func folderSummary(_ folder: MobileFolderNode, songCount: Int) -> String {
        let place = location(of: folder)
        let count = MobileLibraryFormatting.songCountLabel(songCount)
        return place.isEmpty ? count : "\(count) · \(place)"
    }

    public func allFlattenedFolders() -> [MobileFolderNode] {
        var result: [MobileFolderNode] = []
        var seen = Set<String>()
        func collect(_ nodes: [MobileFolderNode]) {
            for node in nodes {
                if seen.insert(node.path).inserted { result.append(node) }
                collect(node.subfolders)
            }
        }
        collect(folders)
        return result
    }

    public func updateCosmetics(_ prefs: CosmeticPreferences) {
        cosmetics = prefs
        // Entitled supporter accents are resolved and synced by the app shell / StudioSceneModifier.
        // Only propagate free accents here, strictly within the configured App Group defaults.
        guard prefs.supporterAccent == nil else { return }
        let activeAccentRaw = prefs.freeAccent.rawValue
        userDefaults.set(activeAccentRaw, forKey: Self.widgetAccentDefaultsKey)
        guard !isInMemoryStore else { return }
        let updatedAt = Date()
        WidgetNowPlayingSnapshot.updatePreservingQueueIdentity { snapshot in
            if snapshot.accentRawValue != activeAccentRaw {
                snapshot.accentRawValue = activeAccentRaw
                snapshot.updatedAt = updatedAt
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func postLibraryDidChangeNotification() {
        // Delivery on RunLoop.main can be deferred until after post() has returned.
        NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: self)
    }

    private static func loadHomeConfig(from defaults: UserDefaults) -> HomeSectionConfig {
        guard let data = defaults.data(forKey: homeConfigDefaultsKey),
              let decoded = try? JSONDecoder().decode(HomeSectionConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    private func persistHomeConfig(_ config: HomeSectionConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        userDefaults.set(data, forKey: Self.homeConfigDefaultsKey)
    }

    private static func loadHomeCustomization(from defaults: UserDefaults) -> MobileHomeCustomizationStore {
        guard let data = defaults.data(forKey: homeCustomizationDefaultsKey),
              let decoded = try? JSONDecoder().decode(MobileHomeCustomizationStore.self, from: data) else {
            return MobileHomeCustomizationStore()
        }
        return decoded
    }

    private func persistHomeCustomization(_ customization: MobileHomeCustomizationStore) {
        guard let data = try? JSONEncoder().encode(customization) else { return }
        userDefaults.set(data, forKey: Self.homeCustomizationDefaultsKey)
    }

    private func rebuildArtistGroupsInPlace() {
        rebuildArtistsTask?.cancel()
        rebuildArtistsGeneration &+= 1
        let generation = rebuildArtistsGeneration
        let songChanges = songChangeCount
        let albumsSnapshot = groupedAlbums
        let tracksSnapshot = tracks
        let albumsMap = albumsByID
        let albumIDsMap = albumIDByTrackID
        let shared = tracksByID
        let byTrack = groupArtistsByTrackArtist
        let splitMulti = splitMultiValueArtists

        rebuildArtistsTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let built = Self.buildArtistGroups(
                albums: albumsSnapshot,
                tracks: tracksSnapshot,
                albumsByID: albumsMap,
                albumIDs: albumIDsMap,
                shared: shared,
                groupByTrackArtist: byTrack,
                splitMultiValue: splitMulti
            )
            let indexed = Self.indexArtistGroups(built)
            let favoriteArtists = Self.computeFavoriteArtists(from: indexed.groups, limit: 64)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.rebuildArtistsGeneration == generation else { return }
                guard self.songChangeCount == songChanges else {
                    // A heart or a rating came in between and would be lost.
                    self.rebuildArtistGroupsInPlace()
                    return
                }
                self.artists = indexed.groups
                self.artistsByID = indexed.byID
                self.artistsByFuzzyName = indexed.byFuzzyName
                self.artistIndexByID = indexed.indexByID
                self.artistKeysByTrackID = indexed.keysByTrackID
                self.cachedFavoriteArtists = favoriteArtists
                self.artistsVersion &+= 1
                self.homeShelfMutationRevision &+= 1
                self.invalidateHomeShelfCache()
            }
        }
    }

    private func publishControlPlaylistsToSharedGroup() {
        guard !isInMemoryStore else { return }
        var entries: [MobileControlTargetEntry] = []
        entries.reserveCapacity(manualPlaylists.count + smartPlaylists.count)
        for playlist in manualPlaylists {
            let count = manualPlaylistSummary(for: playlist).localCount
            entries.append(MobileControlTargetEntry(
                id: playlist.id.uuidString,
                kind: "manualPlaylist",
                title: playlist.name,
                subtitle: countText(count, "song")
            ))
        }
        for playlist in smartPlaylists {
            let count = smartPlaylistTracksByID[playlist.id]?.count ?? 0
            entries.append(MobileControlTargetEntry(
                id: playlist.id.uuidString,
                kind: "smartPlaylist",
                title: playlist.name,
                subtitle: String(localized: "Smart · \(countText(count, "song"))")
            ))
        }
        let url = MobileAppGroup.containerURL.appendingPathComponent("control-playlists.json", isDirectory: false)
        Self.persistenceQueue.async {
            if let data = try? JSONEncoder().encode(entries) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func loadCosmetics(from defaults: UserDefaults) -> CosmeticPreferences {
        guard let data = defaults.data(forKey: cosmeticsDefaultsKey),
              let decoded = try? JSONDecoder().decode(CosmeticPreferences.self, from: data) else {
            return CosmeticPreferences()
        }
        return decoded
    }

    private func persistCosmetics(_ prefs: CosmeticPreferences) {
        guard let data = try? JSONEncoder().encode(prefs) else { return }
        userDefaults.set(data, forKey: Self.cosmeticsDefaultsKey)
    }

    // MARK: - Pure Static Library Group Builders (Off-Main-Thread Safe)

    private final class MutableGroupBucket {
        let id: String
        let name: String
        var songs: [SharedSong] = []
        var albumIDs: Set<String> = []
        var lastAlbumID: String?

        init(id: String, name: String) {
            self.id = id
            self.name = name
        }

        @inline(__always)
        func append(song: SharedSong, albumID: String?) {
            // Tags can name a genre or a composer twice ("Rock; rock"). The song is still one song.
            if songs.last === song { return }
            songs.append(song)
            if let albumID, albumID != lastAlbumID {
                lastAlbumID = albumID
                albumIDs.insert(albumID)
            }
        }
    }

    private final class MutableArtistReleaseBucket {
        let id: String
        var releases: [GroupedAlbum]

        init(id: String, first: GroupedAlbum) {
            self.id = id
            self.releases = [first]
        }
    }

    /// Pure UTF-8 pre-check that skips Foundation delimiter scans when no artist separator can possibly appear.
    private nonisolated static func mightContainArtistDelimiter(_ s: String) -> Bool {
        let result: Bool? = s.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            let count = bytes.count
            var i = 0
            while i < count {
                let b = bytes[i]
                if b == 0x3B { return true } // ';'
                if b == 0x20, i + 2 < count {
                    let next = bytes[i + 1]
                    if next == 0x2F && bytes[i + 2] == 0x20 { // " / "
                        return true
                    }
                    if next == 0x66 || next == 0x46 { // 'f' or 'F'
                        let b2 = bytes[i + 2]
                        if b2 >= 0x80 { return true }
                        let c2 = b2 | 0x20
                        if c2 == 0x65 || c2 == 0x74 { return true } // " fe..." or " ft..."
                    } else if next >= 0x80 {
                        return true
                    }
                }
                i += 1
            }
            return false
        }
        return result ?? true
    }

    /// Splits multi-value artist strings on `;`, ` / `, ` feat. `, ` ft. `, and ` featuring `.
    public nonisolated static func splitArtistTokens(_ raw: String) -> [String] {
        let cleaned = AlbumGrouper.cleanDisplayString(raw)
        guard !cleaned.isEmpty else { return [] }
        guard mightContainArtistDelimiter(cleaned) else { return [cleaned] }
        // Normalize case-insensitive feature delimiters onto `;` without mangling display case.
        var working = cleaned
            .replacingOccurrences(of: " / ", with: ";")
        for delimiter in [" feat. ", " ft. ", " featuring "] {
            var searchRange = working.startIndex..<working.endIndex
            while let range = working.range(of: delimiter, options: [.caseInsensitive], range: searchRange) {
                working.replaceSubrange(range, with: ";")
                let nextIdx = working.index(range.lowerBound, offsetBy: 1, limitedBy: working.endIndex) ?? working.endIndex
                searchRange = nextIdx..<working.endIndex
            }
        }
        let parts = working.split(separator: ";").map {
            AlbumGrouper.cleanDisplayString(String($0))
        }.filter { !$0.isEmpty }
        return parts.isEmpty ? [cleaned] : parts
    }

    /// Albums come out of a set, so two with the same title changed their places each time the library was read.
    private nonisolated static func comesFirst(_ lhs: GroupedAlbum, _ rhs: GroupedAlbum) -> Bool {
        let titles = lhs.title.localizedStandardCompare(rhs.title)
        return titles == .orderedSame ? lhs.id < rhs.id : titles == .orderedAscending
    }

    nonisolated static func buildAlbumTitleRanks(for albums: [GroupedAlbum]) -> [String: Int] {
        guard !albums.isEmpty else { return [:] }
        let ranks = TextOrder.ranks(of: albums.map(\.title))
        var map: [String: Int] = Dictionary(minimumCapacity: albums.count)
        for i in albums.indices {
            map[albums[i].id] = ranks[i]
        }
        return map
    }

    private nonisolated static func resolveAlbumTitleRanks(
        existing: [String: Int]?,
        buckets: [MutableGroupBucket],
        albumsByID: [String: GroupedAlbum]
    ) -> [String: Int] {
        if let existing { return existing }
        var uniqueIDs: [String] = []
        var seen = Set<String>()
        for bucket in buckets where bucket.albumIDs.count > 1 {
            for id in bucket.albumIDs {
                if seen.insert(id).inserted, albumsByID[id] != nil {
                    uniqueIDs.append(id)
                }
            }
        }
        guard uniqueIDs.count > 1 else { return [:] }
        var titles: [String] = []
        titles.reserveCapacity(uniqueIDs.count)
        for id in uniqueIDs {
            titles.append(albumsByID[id]!.title)
        }
        let ranks = TextOrder.ranks(of: titles)
        var map: [String: Int] = Dictionary(minimumCapacity: uniqueIDs.count)
        for i in uniqueIDs.indices {
            map[uniqueIDs[i]] = ranks[i]
        }
        return map
    }

    nonisolated static func buildArtistGroups(
        albums: [GroupedAlbum],
        tracks: [Track] = [],
        albumsByID: [String: GroupedAlbum] = [:],
        albumIDs: [UUID: String] = [:],
        shared: SongTable = SongTable(),
        groupByTrackArtist: Bool = false,
        splitMultiValue: Bool = false,
        albumTitleRanks: [String: Int]? = nil
    ) -> [MobileArtistGroup] {
        if !groupByTrackArtist && !splitMultiValue {
            var buckets: [MutableArtistReleaseBucket] = []
            var bucketByKey: [String: MutableArtistReleaseBucket] = [:]
            bucketByKey.reserveCapacity(albums.count / 2 + 1)
            for album in albums {
                let key = AlbumGrouper.normalizeGroupingToken(album.albumArtist)
                if let existing = bucketByKey[key] {
                    existing.releases.append(album)
                } else {
                    let created = MutableArtistReleaseBucket(id: key, first: album)
                    bucketByKey[key] = created
                    buckets.append(created)
                }
            }

            var groups: [MobileArtistGroup] = []
            groups.reserveCapacity(buckets.count)
            for bucket in buckets {
                var artistAlbums = bucket.releases
                if artistAlbums.count > 1 {
                    if let titleRanks = albumTitleRanks {
                        artistAlbums.sort { lhs, rhs in
                            let y1 = lhs.year ?? Int.max
                            let y2 = rhs.year ?? Int.max
                            if y1 != y2 { return y1 < y2 }
                            if let r1 = titleRanks[lhs.id], let r2 = titleRanks[rhs.id] {
                                return r1 < r2
                            }
                            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                        }
                    } else {
                        artistAlbums.sort { lhs, rhs in
                            let y1 = lhs.year ?? Int.max
                            let y2 = rhs.year ?? Int.max
                            if y1 != y2 { return y1 < y2 }
                            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                        }
                    }
                }
                var totalSongs = 0
                for album in artistAlbums { totalSongs += album.tracks.count }
                var songs: [SharedSong] = []
                songs.reserveCapacity(totalSongs)
                for album in artistAlbums {
                    for track in album.tracks {
                        songs.append(shared.shared(track))
                    }
                }
                let art = artistAlbums.first(where: { !($0.artworkHash?.isEmpty ?? true) })?.artworkHash
                    ?? songs.first(where: { !($0.song.artworkHash?.isEmpty ?? true) })?.song.artworkHash
                groups.append(MobileArtistGroup(
                    id: bucket.id,
                    name: artistAlbums.first?.albumArtist ?? "Unknown Artist",
                    albums: artistAlbums,
                    songs: songs,
                    artworkHash: art
                ))
            }

            guard groups.count > 1 else { return groups }
            var order = Array(groups.indices)
            order.sort { groups[$0].name.localizedStandardCompare(groups[$1].name) == .orderedAscending }
            return order.map { groups[$0] }
        }

        var buckets: [MutableGroupBucket] = []
        var bucketByKey: [String: MutableGroupBucket] = [:]
        var singleRawCache: [String: [MutableGroupBucket]] = [:]

        @inline(__always)
        func bucketFor(name: String, key: String) -> MutableGroupBucket {
            if let existing = bucketByKey[key] {
                return existing
            }
            let created = MutableGroupBucket(id: key, name: name)
            bucketByKey[key] = created
            buckets.append(created)
            return created
        }

        let sourceTracks = tracks.isEmpty ? albums.flatMap(\.tracks) : tracks
        for track in sourceTracks {
            let rawValues: [String]
            if groupByTrackArtist {
                rawValues = track.artists.isEmpty ? [track.artistDisplay] : track.artists
            } else {
                rawValues = track.albumArtists.isEmpty ? [AlbumGrouper.resolvedAlbumArtist(for: track)] : track.albumArtists
            }
            let albumKey = albumIDs[track.id]
            let song = shared.shared(track)

            if rawValues.count == 1 {
                let raw = rawValues[0]
                if let cached = singleRawCache[raw] {
                    for entry in cached {
                        entry.append(song: song, albumID: albumKey)
                    }
                    continue
                }
                let tokens: [String]
                if splitMultiValue {
                    tokens = splitArtistTokens(raw)
                } else {
                    let cleaned = AlbumGrouper.cleanDisplayString(raw)
                    tokens = cleaned.isEmpty ? [] : [cleaned]
                }
                let effectiveTokens = tokens.isEmpty ? ["Unknown Artist"] : tokens
                var resolved: [MutableGroupBucket] = []
                if effectiveTokens.count == 1 {
                    let name = effectiveTokens[0]
                    let key = AlbumGrouper.normalizeGroupingToken(name)
                    resolved = [bucketFor(name: name, key: key)]
                } else if effectiveTokens.count == 2 {
                    let name0 = effectiveTokens[0]
                    let key0 = AlbumGrouper.normalizeGroupingToken(name0)
                    let b0 = bucketFor(name: name0, key: key0)
                    let name1 = effectiveTokens[1]
                    let key1 = AlbumGrouper.normalizeGroupingToken(name1)
                    if key1 != key0 {
                        resolved = [b0, bucketFor(name: name1, key: key1)]
                    } else {
                        resolved = [b0]
                    }
                } else {
                    resolved.reserveCapacity(effectiveTokens.count)
                    var seenForTrack = Set<String>()
                    for name in effectiveTokens {
                        let key = AlbumGrouper.normalizeGroupingToken(name)
                        guard seenForTrack.insert(key).inserted else { continue }
                        resolved.append(bucketFor(name: name, key: key))
                    }
                }
                singleRawCache[raw] = resolved
                for entry in resolved {
                    entry.append(song: song, albumID: albumKey)
                }
                continue
            }

            let tokens: [String]
            if splitMultiValue {
                tokens = rawValues.flatMap { splitArtistTokens($0) }
            } else {
                tokens = rawValues.map { AlbumGrouper.cleanDisplayString($0) }.filter { !$0.isEmpty }
            }
            let effectiveTokens = tokens.isEmpty ? ["Unknown Artist"] : tokens
            if effectiveTokens.count == 1 {
                let name = effectiveTokens[0]
                let key = AlbumGrouper.normalizeGroupingToken(name)
                bucketFor(name: name, key: key).append(song: song, albumID: albumKey)
            } else if effectiveTokens.count == 2 {
                let name0 = effectiveTokens[0]
                let key0 = AlbumGrouper.normalizeGroupingToken(name0)
                bucketFor(name: name0, key: key0).append(song: song, albumID: albumKey)
                let name1 = effectiveTokens[1]
                let key1 = AlbumGrouper.normalizeGroupingToken(name1)
                if key1 != key0 {
                    bucketFor(name: name1, key: key1).append(song: song, albumID: albumKey)
                }
            } else {
                var seenForTrack = Set<String>()
                for name in effectiveTokens {
                    let key = AlbumGrouper.normalizeGroupingToken(name)
                    guard seenForTrack.insert(key).inserted else { continue }
                    bucketFor(name: name, key: key).append(song: song, albumID: albumKey)
                }
            }
        }

        var groups: [MobileArtistGroup] = []
        groups.reserveCapacity(buckets.count)
        for value in buckets {
            var matchingAlbums: [GroupedAlbum] = []
            matchingAlbums.reserveCapacity(value.albumIDs.count)
            for id in value.albumIDs {
                if let album = albumsByID[id] { matchingAlbums.append(album) }
            }
            if matchingAlbums.count > 1 {
                if let titleRanks = albumTitleRanks {
                    var keys: [(year: Int, rank: Int, idx: Int)] = []
                    keys.reserveCapacity(matchingAlbums.count)
                    for i in matchingAlbums.indices {
                        let a = matchingAlbums[i]
                        keys.append((a.year ?? Int.max, titleRanks[a.id] ?? Int.min, i))
                    }
                    keys.sort { lhs, rhs in
                        if lhs.year != rhs.year { return lhs.year < rhs.year }
                        if lhs.rank != Int.min && rhs.rank != Int.min && lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                        return Self.comesFirst(matchingAlbums[lhs.idx], matchingAlbums[rhs.idx])
                    }
                    matchingAlbums = keys.map { matchingAlbums[$0.idx] }
                } else {
                    var order = Array(matchingAlbums.indices)
                    order.sort { lhs, rhs in
                        let a = matchingAlbums[lhs]
                        let b = matchingAlbums[rhs]
                        let y1 = a.year ?? Int.max
                        let y2 = b.year ?? Int.max
                        if y1 != y2 { return y1 < y2 }
                        return Self.comesFirst(a, b)
                    }
                    matchingAlbums = order.map { matchingAlbums[$0] }
                }
            }
            let art = matchingAlbums.first(where: { !($0.artworkHash?.isEmpty ?? true) })?.artworkHash
                ?? value.songs.first(where: { !($0.song.artworkHash?.isEmpty ?? true) })?.song.artworkHash
            groups.append(MobileArtistGroup(
                id: value.id,
                name: value.name,
                albums: matchingAlbums,
                songs: value.songs,
                artworkHash: art
            ))
        }

        guard groups.count > 1 else { return groups }
        var order = Array(groups.indices)
        order.sort { groups[$0].name.localizedStandardCompare(groups[$1].name) == .orderedAscending }
        return order.map { groups[$0] }
    }

    nonisolated static func buildCategoryGroups(
        tracks: [Track],
        albumsByID: [String: GroupedAlbum],
        albumIDs: [UUID: String],
        shared: SongTable = SongTable(),
        albumTitleRanks: [String: Int]? = nil,
        extractValues: (Track) -> [String]
    ) -> [MobileCategoryGroup] {
        var buckets: [MutableGroupBucket] = []
        var bucketByKey: [String: MutableGroupBucket] = [:]
        var rawCache: [String: MutableGroupBucket?] = [:]

        for track in tracks {
            let values = extractValues(track)
            guard !values.isEmpty else { continue }
            let albumKey = albumIDs[track.id]
            let song = shared.shared(track)
            for raw in values {
                if let cached = rawCache[raw] {
                    cached?.append(song: song, albumID: albumKey)
                    continue
                }
                let cleaned = AlbumGrouper.cleanDisplayString(raw)
                guard !cleaned.isEmpty else {
                    rawCache[raw] = .some(nil)
                    continue
                }
                let key = AlbumGrouper.normalizeGroupingToken(cleaned)
                let entry: MutableGroupBucket
                if let existing = bucketByKey[key] {
                    entry = existing
                } else {
                    let created = MutableGroupBucket(id: key, name: cleaned)
                    bucketByKey[key] = created
                    buckets.append(created)
                    entry = created
                }
                rawCache[raw] = .some(entry)
                entry.append(song: song, albumID: albumKey)
            }
        }

        let titleRanks = resolveAlbumTitleRanks(existing: albumTitleRanks, buckets: buckets, albumsByID: albumsByID)

        var groups: [MobileCategoryGroup] = []
        groups.reserveCapacity(buckets.count)
        for value in buckets {
            var matchingAlbums: [GroupedAlbum] = []
            matchingAlbums.reserveCapacity(value.albumIDs.count)
            for id in value.albumIDs {
                if let album = albumsByID[id] { matchingAlbums.append(album) }
            }
            if matchingAlbums.count > 1 {
                var rankedIndices: [(rank: Int, idx: Int)] = []
                rankedIndices.reserveCapacity(matchingAlbums.count)
                for i in matchingAlbums.indices {
                    rankedIndices.append((titleRanks[matchingAlbums[i].id] ?? Int.min, i))
                }
                rankedIndices.sort { lhs, rhs in
                    if lhs.rank != Int.min && rhs.rank != Int.min && lhs.rank != rhs.rank {
                        return lhs.rank < rhs.rank
                    }
                    return Self.comesFirst(matchingAlbums[lhs.idx], matchingAlbums[rhs.idx])
                }
                matchingAlbums = rankedIndices.map { matchingAlbums[$0.idx] }
            }
            let art = matchingAlbums.first(where: { !($0.artworkHash?.isEmpty ?? true) })?.artworkHash
                ?? value.songs.first(where: { !($0.song.artworkHash?.isEmpty ?? true) })?.song.artworkHash
            groups.append(MobileCategoryGroup(
                id: value.id,
                name: value.name,
                albums: matchingAlbums,
                songs: value.songs,
                artworkHash: art
            ))
        }

        guard groups.count > 1 else { return groups }
        var order = Array(groups.indices)
        order.sort { groups[$0].name.localizedStandardCompare(groups[$1].name) == .orderedAscending }
        return order.map { groups[$0] }
    }

    private final class MutableFolderBuilder {
        let name: String
        let path: String
        var isLinkedSource: Bool
        var children: [String: MutableFolderBuilder] = [:]
        var songs: [SharedSong] = []

        init(name: String, path: String, isLinkedSource: Bool = false) {
            self.name = name
            self.path = path
            self.isLinkedSource = isLinkedSource
        }

        func freeze() -> MobileFolderNode {
            let sortedChildren: [MobileFolderNode]
            if children.isEmpty {
                sortedChildren = []
            } else if children.count == 1 {
                sortedChildren = [children.values.first!.freeze()]
            } else {
                var childBuilders = Array(children.values)
                childBuilders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                sortedChildren = childBuilders.map { $0.freeze() }
            }

            let sortedSongs: [SharedSong]
            if songs.count <= 1 {
                sortedSongs = songs
            } else {
                var ordered = songs
                ordered.sort { lhs, rhs in
                    let d1 = lhs.song.discNumber ?? 1
                    let d2 = rhs.song.discNumber ?? 1
                    if d1 != d2 { return d1 < d2 }
                    let t1 = lhs.song.trackNumber ?? Int.max
                    let t2 = rhs.song.trackNumber ?? Int.max
                    return t1 < t2
                }
                var i = 0
                while i < ordered.count {
                    var j = i + 1
                    let d = ordered[i].song.discNumber ?? 1
                    let t = ordered[i].song.trackNumber ?? Int.max
                    while j < ordered.count,
                          (ordered[j].song.discNumber ?? 1) == d,
                          (ordered[j].song.trackNumber ?? Int.max) == t {
                        j += 1
                    }
                    let runCount = j - i
                    if runCount > 1 {
                        if runCount <= 8 {
                            var sub = Array(ordered[i..<j])
                            sub.sort { $0.song.displayTitle.localizedStandardCompare($1.song.displayTitle) == .orderedAscending }
                            for k in sub.indices { ordered[i + k] = sub[k] }
                        } else {
                            let run = ordered[i..<j]
                            let ranks = TextOrder.ranks(of: run.map(\.song.displayTitle))
                            var idx = Array(0..<runCount)
                            idx.sort { ranks[$0] < ranks[$1] }
                            let base = Array(run)
                            for k in idx.indices { ordered[i + k] = base[idx[k]] }
                        }
                    }
                    i = j
                }
                sortedSongs = ordered
            }

            let childCount = sortedChildren.reduce(0) { $0 + $1.totalTrackCount }
            return MobileFolderNode(
                id: path,
                name: name,
                path: path,
                isLinkedSource: isLinkedSource,
                subfolders: sortedChildren,
                songs: sortedSongs,
                totalTrackCount: sortedSongs.count + childCount
            )
        }
    }

    /// Zero-allocation check that `parentDirectoryPath(of: filePath) == dirPath` for clean absolute paths.
    @inline(__always)
    private nonisolated static func hasExactParentDirectory(filePath: String, dirPath: String) -> Bool {
        guard !dirPath.isEmpty else { return false }
        let matched: Bool? = filePath.utf8.withContiguousStorageIfAvailable { fp in
            dirPath.utf8.withContiguousStorageIfAvailable { dp in
                let dLen = dp.count
                let fLen = fp.count
                guard dLen > 1, fLen > dLen + 1, fp[dLen] == 0x2F else { return false }
                guard fp[dLen + 1] != 0x2E else { return false }
                for k in (dLen + 1)..<fLen {
                    if fp[k] == 0x2F { return false }
                }
                for k in 0..<dLen {
                    if fp[k] != dp[k] { return false }
                }
                return true
            } ?? false
        }
        return matched ?? false
    }

    /// Builds a clean hierarchical folder tree from linked `LibrarySource` entries and track file paths.
    public nonisolated static func buildFolderTree(
        tracks: [Track],
        sources: [LibrarySource],
        musicRootPath: String = MobileAppGroup.musicDirectoryURL.path
    ) -> [MobileFolderNode] {
        buildFolderTree(tracks: tracks, sources: sources, musicRootPath: musicRootPath, shared: SongTable())
    }

    private nonisolated static func buildFolderTree(
        tracks: [Track],
        sources: [LibrarySource],
        musicRootPath: String,
        shared: SongTable
    ) -> [MobileFolderNode] {
        let root = MutableFolderBuilder(name: "Root", path: "/")
        let normalizedMusicRoot = normalizeDirPath(musicRootPath)
        let normalizedMusicRootSlash = normalizedMusicRoot + "/"

        struct SourceMeta {
            let root: String
            let rootSlash: String
            let topNode: MutableFolderBuilder
        }

        var sourceMetaByID: [UUID: SourceMeta] = Dictionary(minimumCapacity: sources.count)
        var sourceRoots: [String] = []
        sourceRoots.reserveCapacity(sources.count)
        for source in sources {
            let cleanRoot = normalizeDirPath(source.rootPath)
            sourceRoots.append(cleanRoot)
            let topNode: MutableFolderBuilder
            if let existing = root.children[cleanRoot] {
                topNode = existing
            } else {
                let label = source.name.isEmpty ? URL(fileURLWithPath: cleanRoot).lastPathComponent : source.name
                let created = MutableFolderBuilder(
                    name: label.isEmpty ? String(localized: "Folder") : label,
                    path: cleanRoot,
                    isLinkedSource: true
                )
                root.children[cleanRoot] = created
                topNode = created
            }
            sourceMetaByID[source.id] = SourceMeta(root: cleanRoot, rootSlash: cleanRoot + "/", topNode: topNode)
        }
        // One linked folder can lie inside another. A song belongs to only one of them, but both pages show it.
        let overlappingRoots: [(root: String, rootSlash: String, node: MutableFolderBuilder)] = sourceRoots.compactMap { candidate in
            let candidateSlash = candidate + "/"
            guard sourceRoots.contains(where: { $0.hasPrefix(candidateSlash) || candidate.hasPrefix($0 + "/") }),
                  let node = root.children[candidate] else { return nil }
            return (candidate, candidateSlash, node)
        }
        let hasOverlappingRoots = !overlappingRoots.isEmpty

        var musicTopNode: MutableFolderBuilder? = root.children[normalizedMusicRoot]
        var musicDirCache: [String: MutableFolderBuilder] = [:]
        var fallbackDirCache: [String: MutableFolderBuilder] = [:]
        var sourceDirCache: [UUID: [String: MutableFolderBuilder]] = [:]

        var lastDirPath = ""
        var lastSourceID: UUID?
        var lastHasSource = false
        var lastLeaf: MutableFolderBuilder?

        for track in tracks {
            let song = shared.shared(track)

            if let leaf = lastLeaf {
                if let sourceID = track.sourceID, sourceMetaByID[sourceID] != nil {
                    if !hasOverlappingRoots && lastHasSource && lastSourceID == sourceID
                        && hasExactParentDirectory(filePath: track.filePath, dirPath: lastDirPath) {
                        leaf.songs.append(song)
                        continue
                    }
                } else if !lastHasSource && hasExactParentDirectory(filePath: track.filePath, dirPath: lastDirPath) {
                    leaf.songs.append(song)
                    continue
                }
            }

            let dirPath = parentDirectoryPath(of: track.filePath)

            if let sourceID = track.sourceID, let meta = sourceMetaByID[sourceID] {
                if !hasOverlappingRoots {
                    if let cached = sourceDirCache[sourceID]?[dirPath] {
                        cached.songs.append(song)
                        lastHasSource = true
                        lastSourceID = sourceID
                        lastDirPath = dirPath
                        lastLeaf = cached
                        continue
                    }
                    let rel = relativeFolderSubstring(from: dirPath, strippingPrefix: meta.root, prefixWithSlash: meta.rootSlash)
                    let leaf = insertAndReturnLeaf(song: song, under: meta.topNode, relativePath: rel)
                    sourceDirCache[sourceID, default: [:]][dirPath] = leaf
                    lastHasSource = true
                    lastSourceID = sourceID
                    lastDirPath = dirPath
                    lastLeaf = leaf
                    continue
                }
                let rel = relativeFolderSubstring(from: dirPath, strippingPrefix: meta.root, prefixWithSlash: meta.rootSlash)
                _ = insertAndReturnLeaf(song: song, under: meta.topNode, relativePath: rel)
                for other in overlappingRoots where other.root != meta.root && (dirPath == other.root || dirPath.hasPrefix(other.rootSlash)) {
                    let otherRel = relativeFolderSubstring(from: dirPath, strippingPrefix: other.root, prefixWithSlash: other.rootSlash)
                    _ = insertAndReturnLeaf(song: song, under: other.node, relativePath: otherRel)
                }
                continue
            }

            if dirPath == normalizedMusicRoot || dirPath.hasPrefix(normalizedMusicRootSlash) {
                if let cached = musicDirCache[dirPath] {
                    cached.songs.append(song)
                    lastHasSource = false
                    lastDirPath = dirPath
                    lastLeaf = cached
                    continue
                }
                let topNode: MutableFolderBuilder
                if let existing = musicTopNode {
                    topNode = existing
                } else {
                    let created = MutableFolderBuilder(
                        name: String(localized: "On This Device"),
                        path: normalizedMusicRoot,
                        isLinkedSource: false
                    )
                    root.children[normalizedMusicRoot] = created
                    musicTopNode = created
                    topNode = created
                }
                let rel = relativeFolderSubstring(from: dirPath, strippingPrefix: normalizedMusicRoot, prefixWithSlash: normalizedMusicRootSlash)
                let leaf = insertAndReturnLeaf(song: song, under: topNode, relativePath: rel)
                musicDirCache[dirPath] = leaf
                lastHasSource = false
                lastDirPath = dirPath
                lastLeaf = leaf
                continue
            }

            if let cached = fallbackDirCache[dirPath] {
                cached.songs.append(song)
                lastHasSource = false
                lastDirPath = dirPath
                lastLeaf = cached
                continue
            }

            let components = dirPath.split(separator: "/")
            let leaf: MutableFolderBuilder
            if components.isEmpty {
                let fallback = root.children["/Library"] ?? {
                    let created = MutableFolderBuilder(name: "Library", path: "/Library")
                    root.children["/Library"] = created
                    return created
                }()
                fallback.songs.append(song)
                leaf = fallback
            } else {
                let topName = String(components[0])
                let topPath = "/\(topName)"
                let topNode = root.children[topPath] ?? {
                    let created = MutableFolderBuilder(name: topName, path: topPath)
                    root.children[topPath] = created
                    return created
                }()
                var current = topNode
                for componentSlice in components.dropFirst() {
                    let component = String(componentSlice)
                    if let existing = current.children[component] {
                        current = existing
                    } else {
                        let childPath = current.path == "/" ? "/\(component)" : "\(current.path)/\(component)"
                        let created = MutableFolderBuilder(name: component, path: childPath)
                        current.children[component] = created
                        current = created
                    }
                }
                current.songs.append(song)
                leaf = current
            }
            fallbackDirCache[dirPath] = leaf
            lastHasSource = false
            lastDirPath = dirPath
            lastLeaf = leaf
        }

        return root.children.values
            .map { $0.freeze() }
            .filter { $0.totalTrackCount > 0 || $0.isLinkedSource }
            .sorted { lhs, rhs in
                if lhs.isLinkedSource != rhs.isLinkedSource {
                    return lhs.isLinkedSource && !rhs.isLinkedSource
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private nonisolated static func insertAndReturnLeaf(
        song: SharedSong,
        under node: MutableFolderBuilder,
        relativePath: Substring
    ) -> MutableFolderBuilder {
        var current = node
        if !relativePath.isEmpty {
            for componentSlice in relativePath.split(separator: "/") where !componentSlice.isEmpty {
                let component = String(componentSlice)
                if let existing = current.children[component] {
                    current = existing
                } else {
                    let childPath = current.path == "/" ? "/\(component)" : "\(current.path)/\(component)"
                    let created = MutableFolderBuilder(name: component, path: childPath)
                    current.children[component] = created
                    current = created
                }
            }
        }
        current.songs.append(song)
        return current
    }

    private nonisolated static func normalizeDirPath(_ raw: String) -> String {
        var path = raw
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Pure UTF-8 equivalent of `normalizeDirPath(URL(fileURLWithPath: filePath).deletingLastPathComponent().path)`
    /// avoiding 50,000 `NSURL` allocations when building the folder tree. Falls back to `URL` for relative paths,
    /// empty strings, double slashes, or dot segments so Foundation semantics are preserved exactly.
    nonisolated static func parentDirectoryPath(of filePath: String) -> String {
        let utf8 = filePath.utf8
        guard let first = utf8.first, first == 0x2F else { // '/'
            return normalizeDirPath(URL(fileURLWithPath: filePath).deletingLastPathComponent().path)
        }
        let afterRoot = utf8.index(after: utf8.startIndex)
        var end = utf8.endIndex
        while end > afterRoot {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x2F {
                end = prev
            } else {
                break
            }
        }
        // Root-only paths ("/", "///") behave differently on Darwin (`URL` yields "/..") vs Linux ("/"),
        // so delegate them to Foundation `URL` for exact platform parity.
        guard end > afterRoot else {
            return normalizeDirPath(URL(fileURLWithPath: filePath).deletingLastPathComponent().path)
        }
        var cursor = utf8.startIndex
        var lastSlash = utf8.startIndex
        var prevWasSlash = false
        while cursor < end {
            let b = utf8[cursor]
            if b == 0x2F {
                if prevWasSlash {
                    return normalizeDirPath(URL(fileURLWithPath: filePath).deletingLastPathComponent().path)
                }
                lastSlash = cursor
                prevWasSlash = true
            } else {
                if prevWasSlash && b == 0x2E { // "/." or "/.."
                    return normalizeDirPath(URL(fileURLWithPath: filePath).deletingLastPathComponent().path)
                }
                prevWasSlash = false
            }
            cursor = utf8.index(after: cursor)
        }
        if lastSlash == utf8.startIndex {
            return "/"
        }
        return String(filePath[..<lastSlash])
    }

    private nonisolated static func indexArtistGroups(_ groups: [MobileArtistGroup]) -> ArtistGroupIndex {
        var byID: [String: MobileArtistGroup] = Dictionary(minimumCapacity: groups.count)
        var byFuzzy: [String: MobileArtistGroup] = Dictionary(minimumCapacity: groups.count)
        var indexByID: [String: Int] = Dictionary(minimumCapacity: groups.count)
        var keysByTrackID: [UUID: [String]] = [:]
        for (idx, group) in groups.enumerated() {
            byID[group.id] = group
            let fuzzyKey = FuzzySearchMatcher.normalize(group.name)
            if byFuzzy[fuzzyKey] == nil {
                byFuzzy[fuzzyKey] = group
            }
            indexByID[group.id] = idx
            for song in group.songs {
                keysByTrackID[song.id, default: []].append(group.id)
            }
        }
        return ArtistGroupIndex(
            groups: groups,
            byID: byID,
            byFuzzyName: byFuzzy,
            indexByID: indexByID,
            keysByTrackID: keysByTrackID
        )
    }

    private nonisolated static func indexCategoryGroups(_ groups: [MobileCategoryGroup]) -> CategoryGroupIndex {
        var byID: [String: MobileCategoryGroup] = Dictionary(minimumCapacity: groups.count)
        var byFuzzy: [String: MobileCategoryGroup] = Dictionary(minimumCapacity: groups.count)
        var indexByID: [String: Int] = Dictionary(minimumCapacity: groups.count)
        var keysByTrackID: [UUID: [String]] = [:]
        for (idx, group) in groups.enumerated() {
            byID[group.id] = group
            let fuzzyKey = FuzzySearchMatcher.normalize(group.name)
            if byFuzzy[fuzzyKey] == nil {
                byFuzzy[fuzzyKey] = group
            }
            indexByID[group.id] = idx
            for song in group.songs {
                keysByTrackID[song.id, default: []].append(group.id)
            }
        }
        return CategoryGroupIndex(
            groups: groups,
            byID: byID,
            byFuzzyName: byFuzzy,
            indexByID: indexByID,
            keysByTrackID: keysByTrackID
        )
    }

    nonisolated static func indexFolderTree(
        _ nodes: [MobileFolderNode]
    ) -> (byPath: [String: MobileFolderNode], pathsByTrackID: [UUID: [String]]) {
        var byPath: [String: MobileFolderNode] = [:]
        var pathsByTrackID: [UUID: [String]] = [:]
        func walk(_ list: [MobileFolderNode]) {
            for node in list {
                byPath[node.path] = node
                if node.id != node.path {
                    byPath[node.id] = node
                }
                for song in node.songs {
                    if var existing = pathsByTrackID[song.id] {
                        if !existing.contains(node.path) {
                            existing.append(node.path)
                            pathsByTrackID[song.id] = existing
                        }
                    } else {
                        pathsByTrackID[song.id] = [node.path]
                    }
                }
                walk(node.subfolders)
            }
        }
        walk(nodes)
        return (byPath, pathsByTrackID)
    }

    private nonisolated static func ancestorFolderPaths(of paths: Set<String>) -> Set<String> {
        var ancestors = paths
        for path in paths {
            var current = path
            while let slash = current.lastIndex(of: "/") {
                if slash == current.startIndex {
                    ancestors.insert("/")
                    break
                }
                current = String(current[..<slash])
                if !ancestors.insert(current).inserted {
                    break
                }
            }
        }
        return ancestors
    }

    private nonisolated static func patchFolderNodes(
        _ nodes: [MobileFolderNode],
        touchedIDs: Set<UUID>,
        targetFolderPaths: Set<String>,
        ancestorPaths: Set<String>,
        tracksByID: SongTable,
        changedNodes: inout [MobileFolderNode]
    ) -> (nodes: [MobileFolderNode], didChange: Bool) {
        var anyChanged = false
        var updatedNodes = nodes
        for i in updatedNodes.indices {
            let node = updatedNodes[i]
            guard node.path.isEmpty || ancestorPaths.contains(node.path) else { continue }
            var localChanged = false
            var newSongs = node.songs
            if targetFolderPaths.contains(node.path) {
                for tIdx in node.songs.indices {
                    let tid = node.songs[tIdx].id
                    if touchedIDs.contains(tid), let live = tracksByID.shared(tid) {
                        newSongs[tIdx] = live
                        localChanged = true
                    }
                }
            }
            let childResult: (nodes: [MobileFolderNode], didChange: Bool)
            if node.subfolders.isEmpty {
                childResult = (node.subfolders, false)
            } else {
                childResult = patchFolderNodes(
                    node.subfolders,
                    touchedIDs: touchedIDs,
                    targetFolderPaths: targetFolderPaths,
                    ancestorPaths: ancestorPaths,
                    tracksByID: tracksByID,
                    changedNodes: &changedNodes
                )
            }
            if localChanged || childResult.didChange {
                let rebuilt = MobileFolderNode(
                    id: node.id,
                    name: node.name,
                    path: node.path,
                    isLinkedSource: node.isLinkedSource,
                    subfolders: childResult.nodes,
                    songs: newSongs,
                    totalTrackCount: node.totalTrackCount
                )
                updatedNodes[i] = rebuilt
                changedNodes.append(rebuilt)
                anyChanged = true
            }
        }
        return (updatedNodes, anyChanged)
    }

    private nonisolated static func relativeFolderSubstring(
        from dirPath: String,
        strippingPrefix prefix: String,
        prefixWithSlash: String
    ) -> Substring {
        guard dirPath != prefix else { return "" }
        if dirPath.hasPrefix(prefixWithSlash) {
            return dirPath.dropFirst(prefixWithSlash.count)
        }
        return dirPath[...]
    }
}


private enum MobilePlaylistError: LocalizedError {
    case missing, changed

    var errorDescription: String? {
        switch self {
        case .missing: return String(localized: "This playlist no longer exists. Choose another playlist.")
        case .changed: return String(localized: "The songs in this playlist changed. Reopen the playlist and try again.")
        }
    }
}

private extension LibraryDatabase {
    /// Serialize read and mutation on the database actor across iPad windows.
    @discardableResult
    func editMobilePlaylist(
        id: UUID, expected: [UUID]? = nil, edit: @Sendable (inout ManualPlaylist) -> Void
    ) throws -> ManualPlaylist {
        guard var current = try fetchManualPlaylist(id: id) else { throw MobilePlaylistError.missing }
        if let expected, current.trackIDs != expected { throw MobilePlaylistError.changed }
        edit(&current)
        current.dateModified = Date()
        try upsertManualPlaylist(current)
        return current
    }
}
