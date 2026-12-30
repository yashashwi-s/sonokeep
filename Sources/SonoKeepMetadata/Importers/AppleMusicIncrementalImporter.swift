import Foundation
import CryptoKit
import SonoKeepCore

// MARK: - Incremental Import Configuration & Diff Models

public enum IncrementalConflictPolicy: String, Codable, CaseIterable, Sendable, Hashable {
    /// Keep locally modified SonoKeep metadata and report conflicting tracks in `skippedLocalConflicts`.
    case preserveLocal
    /// Keep local text tags on conflict, while merging playback statistics (play count / last played).
    case mergeStatsOnly
    /// Prefer incoming Music.app / iTunes metadata (note: existing artwork STILL requires `overwriteArtworkConsent == true`).
    case preferIncoming
}

public enum PlayCountMergeMode: String, Codable, CaseIterable, Sendable, Hashable {
    case takeMaximum
    case preferIncoming
    case preserveLocal
}

public struct AppleMusicIncrementalOptions: Codable, Sendable, Hashable {
    /// STRICT ARTWORK CONSENT RULE:
    /// Existing manual or embedded album artwork is NEVER overwritten unless this is explicitly `true`.
    /// Defaults to `false`.
    public var overwriteArtworkConsent: Bool
    public var conflictPolicy: IncrementalConflictPolicy
    public var playCountMergeMode: PlayCountMergeMode
    public var pathRemappings: [PathRemappingRule]
    /// Timestamp of the previous import; existing tracks modified after this timestamp are treated as locally edited.
    public var lastImportTimestamp: Date?
    public var sourceID: UUID?

    public init(
        overwriteArtworkConsent: Bool = false,
        conflictPolicy: IncrementalConflictPolicy = .preserveLocal,
        playCountMergeMode: PlayCountMergeMode = .takeMaximum,
        pathRemappings: [PathRemappingRule] = [],
        lastImportTimestamp: Date? = nil,
        sourceID: UUID? = nil
    ) {
        self.overwriteArtworkConsent = overwriteArtworkConsent
        self.conflictPolicy = conflictPolicy
        self.playCountMergeMode = playCountMergeMode
        self.pathRemappings = pathRemappings
        self.lastImportTimestamp = lastImportTimestamp
        self.sourceID = sourceID
    }
}

public struct IncrementalTrackRatingPlayChange: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public var trackID: UUID
    public var filePath: String
    public var title: String
    public var oldRating: Int
    public var newRating: Int
    public var oldPlayCount: Int
    public var newPlayCount: Int
    public var oldSkipCount: Int
    public var newSkipCount: Int
    public var oldLastPlayed: Date?
    public var newLastPlayed: Date?
    public var oldIsLoved: Bool
    public var newIsLoved: Bool
    public var artworkOverwritten: Bool

    public init(
        trackID: UUID,
        filePath: String,
        title: String,
        oldRating: Int,
        newRating: Int,
        oldPlayCount: Int,
        newPlayCount: Int,
        oldSkipCount: Int,
        newSkipCount: Int,
        oldLastPlayed: Date?,
        newLastPlayed: Date?,
        oldIsLoved: Bool,
        newIsLoved: Bool,
        artworkOverwritten: Bool = false
    ) {
        self.trackID = trackID
        self.filePath = filePath
        self.title = title
        self.oldRating = oldRating
        self.newRating = newRating
        self.oldPlayCount = oldPlayCount
        self.newPlayCount = newPlayCount
        self.oldSkipCount = oldSkipCount
        self.newSkipCount = newSkipCount
        self.oldLastPlayed = oldLastPlayed
        self.newLastPlayed = newLastPlayed
        self.oldIsLoved = oldIsLoved
        self.newIsLoved = newIsLoved
        self.artworkOverwritten = artworkOverwritten
    }
}

public struct IncrementalPlaylistChange: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { resultingPlaylist.id }
    public var playlistName: String
    public var existingPlaylistID: UUID?
    public var isNew: Bool
    public var addedTrackIDs: [UUID]
    public var removedTrackIDs: [UUID]
    public var resultingPlaylist: ManualPlaylist

    public init(
        playlistName: String,
        existingPlaylistID: UUID?,
        isNew: Bool,
        addedTrackIDs: [UUID],
        removedTrackIDs: [UUID],
        resultingPlaylist: ManualPlaylist
    ) {
        self.playlistName = playlistName
        self.existingPlaylistID = existingPlaylistID
        self.isNew = isNew
        self.addedTrackIDs = addedTrackIDs
        self.removedTrackIDs = removedTrackIDs
        self.resultingPlaylist = resultingPlaylist
    }
}

public struct IncrementalSmartPlaylistChange: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { resultingPlaylist.id }
    public var playlistName: String
    public var existingPlaylistID: UUID?
    public var isNew: Bool
    public var resultingPlaylist: SmartPlaylist

    public init(
        playlistName: String,
        existingPlaylistID: UUID?,
        isNew: Bool,
        resultingPlaylist: SmartPlaylist
    ) {
        self.playlistName = playlistName
        self.existingPlaylistID = existingPlaylistID
        self.isNew = isNew
        self.resultingPlaylist = resultingPlaylist
    }
}

public struct IncrementalLocalConflict: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(trackID.uuidString)-\(conflictingFields.joined(separator: ","))" }
    public var trackID: UUID
    public var filePath: String
    public var title: String
    public var conflictingFields: [String]
    public var reason: String

    public init(
        trackID: UUID,
        filePath: String,
        title: String,
        conflictingFields: [String],
        reason: String
    ) {
        self.trackID = trackID
        self.filePath = filePath
        self.title = title
        self.conflictingFields = conflictingFields
        self.reason = reason
    }
}

public struct IncrementalImportDiff: Codable, Sendable, Hashable {
    public var newTracks: [Track]
    public var newPlaylists: [ManualPlaylist]
    public var updatedPlaylists: [IncrementalPlaylistChange]
    public var newSmartPlaylists: [SmartPlaylist]
    public var updatedSmartPlaylists: [IncrementalSmartPlaylistChange]
    public var newFolders: [PlaylistFolder]
    public var changedRatingsAndPlayCounts: [IncrementalTrackRatingPlayChange]
    public var skippedLocalConflicts: [IncrementalLocalConflict]
    /// Existing tracks whose manual/embedded artwork was explicitly shielded because `overwriteArtworkConsent == false`.
    public var protectedArtworkTrackIDs: [UUID]
    public var warnings: [String]
    public var computedAt: Date

    public init(
        newTracks: [Track] = [],
        newPlaylists: [ManualPlaylist] = [],
        updatedPlaylists: [IncrementalPlaylistChange] = [],
        newSmartPlaylists: [SmartPlaylist] = [],
        updatedSmartPlaylists: [IncrementalSmartPlaylistChange] = [],
        newFolders: [PlaylistFolder] = [],
        changedRatingsAndPlayCounts: [IncrementalTrackRatingPlayChange] = [],
        skippedLocalConflicts: [IncrementalLocalConflict] = [],
        protectedArtworkTrackIDs: [UUID] = [],
        warnings: [String] = [],
        computedAt: Date = Date()
    ) {
        self.newTracks = newTracks
        self.newPlaylists = newPlaylists
        self.updatedPlaylists = updatedPlaylists
        self.newSmartPlaylists = newSmartPlaylists
        self.updatedSmartPlaylists = updatedSmartPlaylists
        self.newFolders = newFolders
        self.changedRatingsAndPlayCounts = changedRatingsAndPlayCounts
        self.skippedLocalConflicts = skippedLocalConflicts
        self.protectedArtworkTrackIDs = protectedArtworkTrackIDs
        self.warnings = warnings
        self.computedAt = computedAt
    }

    public var hasChanges: Bool {
        !newTracks.isEmpty
            || !newPlaylists.isEmpty
            || !updatedPlaylists.isEmpty
            || !newSmartPlaylists.isEmpty
            || !updatedSmartPlaylists.isEmpty
            || !newFolders.isEmpty
            || !changedRatingsAndPlayCounts.isEmpty
    }

    public var totalChangesCount: Int {
        newTracks.count
            + newPlaylists.count
            + updatedPlaylists.count
            + newSmartPlaylists.count
            + updatedSmartPlaylists.count
            + newFolders.count
            + changedRatingsAndPlayCounts.count
    }
}

public struct IncrementalImportApplyResult: Codable, Sendable, Hashable {
    public var mergedTracks: [Track]
    public var addedTracks: [Track]
    public var updatedTracks: [Track]
    public var mergedManualPlaylists: [ManualPlaylist]
    public var mergedSmartPlaylists: [SmartPlaylist]
    public var mergedFolders: [PlaylistFolder]
    public var diff: IncrementalImportDiff
    public var artworkOverwritesPerformed: Int
    public var artworkProtectionsEnforced: Int
    /// The songs of this library that the other player has too, also under another path.
    public var matchedTrackIDs: Set<UUID>

    public init(
        mergedTracks: [Track] = [],
        addedTracks: [Track] = [],
        updatedTracks: [Track] = [],
        mergedManualPlaylists: [ManualPlaylist] = [],
        mergedSmartPlaylists: [SmartPlaylist] = [],
        mergedFolders: [PlaylistFolder] = [],
        diff: IncrementalImportDiff = IncrementalImportDiff(),
        artworkOverwritesPerformed: Int = 0,
        artworkProtectionsEnforced: Int = 0,
        matchedTrackIDs: Set<UUID> = []
    ) {
        self.mergedTracks = mergedTracks
        self.addedTracks = addedTracks
        self.updatedTracks = updatedTracks
        self.mergedManualPlaylists = mergedManualPlaylists
        self.mergedSmartPlaylists = mergedSmartPlaylists
        self.mergedFolders = mergedFolders
        self.diff = diff
        self.artworkOverwritesPerformed = artworkOverwritesPerformed
        self.artworkProtectionsEnforced = artworkProtectionsEnforced
        self.matchedTrackIDs = matchedTrackIDs
    }
}

// MARK: - Persisted Bookmark & Timestamp Store for 1-Click "Re-import Changes"

public struct AppleMusicImportBookmarkState: Codable, Sendable, Hashable {
    public var xmlPath: String
    public var bookmarkData: Data?
    public var lastImportedAt: Date
    public var lastImportTrackCount: Int
    public var lastImportXMLSHA256: String?

    public init(
        xmlPath: String,
        bookmarkData: Data? = nil,
        lastImportedAt: Date = Date(),
        lastImportTrackCount: Int = 0,
        lastImportXMLSHA256: String? = nil
    ) {
        self.xmlPath = xmlPath
        self.bookmarkData = bookmarkData
        self.lastImportedAt = lastImportedAt
        self.lastImportTrackCount = lastImportTrackCount
        self.lastImportXMLSHA256 = lastImportXMLSHA256
    }
}

public final class AppleMusicImportBookmarkStore: @unchecked Sendable {
    public static let shared = AppleMusicImportBookmarkStore()

    private let defaults: UserDefaults
    private let stateKey: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "sonokeep.importer.appleMusic.lastImport"
    ) {
        self.defaults = defaults
        self.stateKey = "\(keyPrefix).state"
    }

    @discardableResult
    public func saveLastImportedXML(
        url: URL,
        importedAt: Date = Date(),
        trackCount: Int = 0,
        xmlSHA256: String? = nil
    ) throws -> AppleMusicImportBookmarkState {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw SonoKeepError.fileNotFound(standardized.path)
        }

        let bookmarkData: Data?
        #if os(macOS)
        if let scoped = try? standardized.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            bookmarkData = scoped
        } else if let scopedRW = try? standardized.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            bookmarkData = scopedRW
        } else {
            bookmarkData = try? standardized.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        #else
        bookmarkData = try? standardized.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif

        let hash: String?
        if let xmlSHA256 {
            hash = xmlSHA256
        } else if let fileData = try? Data(contentsOf: standardized) {
            hash = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        } else {
            hash = nil
        }

        let state = AppleMusicImportBookmarkState(
            xmlPath: standardized.path,
            bookmarkData: bookmarkData,
            lastImportedAt: importedAt,
            lastImportTrackCount: trackCount,
            lastImportXMLSHA256: hash
        )

        let encoded = try JSONEncoder().encode(state)
        defaults.set(encoded, forKey: stateKey)
        return state
    }

    public func loadState() -> AppleMusicImportBookmarkState? {
        guard let data = defaults.data(forKey: stateKey) else { return nil }
        return try? JSONDecoder().decode(AppleMusicImportBookmarkState.self, from: data)
    }

    public func resolveLastImportedXMLURL() -> (url: URL, state: AppleMusicImportBookmarkState, isStale: Bool, isSecurityScoped: Bool)? {
        guard let state = loadState() else { return nil }

        if let bm = state.bookmarkData, !bm.isEmpty {
            var isStale = false
            #if os(macOS)
            if let url = try? URL(
                resolvingBookmarkData: bm,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), FileManager.default.fileExists(atPath: url.path) {
                return (url.standardizedFileURL, state, isStale, true)
            }
            isStale = false
            #endif
            if let url = try? URL(
                resolvingBookmarkData: bm,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), FileManager.default.fileExists(atPath: url.path) {
                return (url.standardizedFileURL, state, isStale, false)
            }
        }

        if !state.xmlPath.isEmpty, FileManager.default.fileExists(atPath: state.xmlPath) {
            return (URL(fileURLWithPath: state.xmlPath).standardizedFileURL, state, true, false)
        }
        return nil
    }

    public func clear() {
        defaults.removeObject(forKey: stateKey)
    }
}

// MARK: - Apple Music / Music.app Incremental "Re-import Changes" Importer

public enum AppleMusicIncrementalImporter {

    /// Returns true if a track already has manual or embedded album artwork present.
    public static func hasExistingArtwork(_ track: Track) -> Bool {
        if track.hasFrontCover || track.hasBackCover || track.hasBooklet {
            return true
        }
        if let hash = track.artworkHash, !hash.isEmpty {
            return true
        }
        if track.artworkWidth > 0 || track.artworkHeight > 0 {
            return true
        }
        return false
    }

    /// Computes a full dry-run `IncrementalImportDiff` between a freshly exported Apple Music / iTunes XML file
    /// and the existing SonoKeep library without mutating any tracks or playlists.
    public static func computeDiff(
        xmlURL: URL,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) throws -> IncrementalImportDiff {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        return try computeDiff(
            xmlData: data,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: options
        )
    }

    public static func computeDiff(
        xmlData: Data,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) throws -> IncrementalImportDiff {
        let imported = try ITunesLibraryImporter.importLibrary(
            data: xmlData,
            sourceID: options.sourceID,
            pathRemappings: options.pathRemappings.map { ($0.from, $0.to) }
        )
        return computeDiff(
            importedLibrary: imported,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: options
        )
    }

    /// Computes an `IncrementalImportDiff` directly against a parsed `ITunesImportResult`.
    public static func computeDiff(
        importedLibrary: ITunesImportResult,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) -> IncrementalImportDiff {
        let evaluation = evaluateIncrementalMerge(
            importedLibrary: importedLibrary,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: options
        )
        return evaluation.diff
    }

    /// Computes and applies incremental changes from a freshly exported Music.app / iTunes XML file,
    /// enforcing the strict artwork consent rule (`overwriteArtworkConsent` defaults to `false`).
    /// Optionally persists the XML bookmark & timestamp into `bookmarkStore` for 1-click refreshes.
    public static func reimportChanges(
        from xmlURL: URL,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions(),
        bookmarkStore: AppleMusicImportBookmarkStore? = nil
    ) throws -> IncrementalImportApplyResult {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        let effectiveOptions: AppleMusicIncrementalOptions
        if options.lastImportTimestamp == nil, let saved = bookmarkStore?.loadState() {
            var copy = options
            copy.lastImportTimestamp = saved.lastImportedAt
            effectiveOptions = copy
        } else {
            effectiveOptions = options
        }

        let imported = try ITunesLibraryImporter.importLibrary(
            data: data,
            sourceID: effectiveOptions.sourceID,
            pathRemappings: effectiveOptions.pathRemappings.map { ($0.from, $0.to) }
        )

        let result = evaluateIncrementalMerge(
            importedLibrary: imported,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: effectiveOptions
        )

        if let bookmarkStore {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            _ = try bookmarkStore.saveLastImportedXML(
                url: xmlURL,
                importedAt: result.diff.computedAt,
                trackCount: imported.tracks.count,
                xmlSHA256: hash
            )
        }

        return result
    }

    /// 1-click "Re-import Changes": resolves the previously persisted XML bookmark & timestamp
    /// and incrementally re-imports changes from that XML file.
    public static func reimportChangesFromSavedBookmark(
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions(),
        bookmarkStore: AppleMusicImportBookmarkStore = .shared
    ) throws -> IncrementalImportApplyResult {
        guard let resolved = bookmarkStore.resolveLastImportedXMLURL() else {
            throw SonoKeepError.fileNotFound("No previously imported Apple Music XML bookmark found")
        }

        let accessed = resolved.isSecurityScoped ? resolved.url.startAccessingSecurityScopedResource() : false
        defer {
            if accessed {
                resolved.url.stopAccessingSecurityScopedResource()
            }
        }

        var effectiveOptions = options
        if effectiveOptions.lastImportTimestamp == nil {
            effectiveOptions.lastImportTimestamp = resolved.state.lastImportedAt
        }

        return try reimportChanges(
            from: resolved.url,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: effectiveOptions,
            bookmarkStore: bookmarkStore
        )
    }

    /// Applies an incremental merge directly from a parsed `ITunesImportResult` (useful for tests and previews).
    public static func applyIncrementalImport(
        importedLibrary: ITunesImportResult,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        incomingArtworksByPath: [String: EmbeddedArtwork] = [:],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) -> IncrementalImportApplyResult {
        evaluateIncrementalMerge(
            importedLibrary: importedLibrary,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            incomingArtworksByPath: incomingArtworksByPath,
            options: options
        )
    }

    // MARK: - Core Diff & Merge Engine

    /// Works out everything an import changes, for every player SonoKeep can import from. An import only ever adds: it
    /// never removes a rating, a play, a song from a playlist or a rule the user made in SonoKeep, unless they asked for
    /// the other player's values (`preferIncoming`).
    private static func evaluateIncrementalMerge(
        importedLibrary: ITunesImportResult,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist],
        existingSmartPlaylists: [SmartPlaylist],
        existingFolders: [PlaylistFolder],
        incomingArtworksByPath: [String: EmbeddedArtwork],
        options: AppleMusicIncrementalOptions
    ) -> IncrementalImportApplyResult {
        var diff = IncrementalImportDiff(warnings: importedLibrary.warnings, computedAt: Date())
        var mergedTracks = existingTracks
        var indexByPath: [String: Int] = [:]
        indexByPath.reserveCapacity(existingTracks.count + importedLibrary.tracks.count)
        var firstCueRowByPath: [String: Int] = [:]
        for (index, track) in mergedTracks.enumerated() {
            let key = songKey(track)
            if indexByPath[key] == nil { indexByPath[key] = index }
            if track.cueTrackNumber != nil {
                let path = CanonicalPath.key(track.filePath)
                if firstCueRowByPath[path] == nil { firstCueRowByPath[path] = index }
            }
        }

        var artworkByPath: [String: EmbeddedArtwork] = [:]
        for (path, art) in incomingArtworksByPath {
            artworkByPath[CanonicalPath.key(path)] = art
        }

        var libraryIDByImportedID: [UUID: UUID] = [:]
        libraryIDByImportedID.reserveCapacity(importedLibrary.tracks.count)
        var updatedIndices: [Int] = []
        var artworkOverwritesPerformed = 0
        var artworkProtectionsEnforced = 0
        var elsewhereCount = 0
        var matchedTrackIDs = Set<UUID>()
        lazy var movedSongs = MovedSongs(existingTracks)

        for incoming in importedLibrary.tracks {
            let key = songKey(incoming)
            let artwork = artworkByPath[CanonicalPath.key(incoming.filePath)]

            // One file that SonoKeep shows as the songs of its CUE sheet. Its counts belong to none of them.
            if indexByPath[key] == nil, let row = firstCueRowByPath[key] {
                libraryIDByImportedID[incoming.id] = mergedTracks[row].id
                matchedTrackIDs.insert(mergedTracks[row].id)
                continue
            }
            guard let index = indexByPath[key] ?? movedSongs.index(of: incoming) else {
                // Of a PC, without the folder that stands for it here. Such a song could never be played.
                guard ImporterPathRemapper.isMacPath(incoming.filePath) else {
                    elsewhereCount += 1
                    continue
                }
                var newTrack = incoming
                if let artwork {
                    ImageInspectHelper.applyArtworkSummary(artworks: [artwork], to: &newTrack)
                }
                indexByPath[key] = mergedTracks.count
                mergedTracks.append(newTrack)
                libraryIDByImportedID[incoming.id] = newTrack.id
                continue
            }

            let original = mergedTracks[index]
            var merged = original
            libraryIDByImportedID[incoming.id] = original.id
            if index < existingTracks.count { matchedTrackIDs.insert(original.id) }

            switch mergeArtwork(from: incoming, artwork: artwork, into: &merged, consent: options.overwriteArtworkConsent) {
            case .replaced:
                artworkOverwritesPerformed += 1
            case .kept:
                diff.protectedArtworkTrackIDs.append(original.id)
                artworkProtectionsEnforced += 1
                diff.skippedLocalConflicts.append(IncrementalLocalConflict(
                    trackID: original.id,
                    filePath: original.filePath,
                    title: original.displayTitle,
                    conflictingFields: ["artwork"],
                    reason: "Existing manual/embedded artwork protected (overwriteArtworkConsent is false)"
                ))
            case .unchanged:
                break
            }
            let artworkOverwritten = merged.artworkHash != original.artworkHash && hasExistingArtwork(original)

            mergeStatistics(from: incoming, into: &merged, options: options, now: diff.computedAt)
            mergeTags(from: incoming, into: &merged, replace: options.conflictPolicy == .preferIncoming)

            let conflicts = keptFields(of: merged, original: original, incoming: incoming, options: options)
            if !conflicts.isEmpty {
                diff.skippedLocalConflicts.append(IncrementalLocalConflict(
                    trackID: original.id,
                    filePath: original.filePath,
                    title: original.displayTitle,
                    conflictingFields: conflicts,
                    reason: "Track was locally modified in SonoKeep after last import; preserved local values"
                ))
            }

            guard merged != original else { continue }
            mergedTracks[index] = merged
            // A song listed twice in the export is still one new song.
            guard index < existingTracks.count else { continue }
            updatedIndices.append(index)

            let statisticsChanged = merged.rating != original.rating
                || merged.playCount != original.playCount
                || merged.skipCount != original.skipCount
                || merged.lastPlayed != original.lastPlayed
                || merged.isLoved != original.isLoved
                || merged.dateAdded != original.dateAdded
            if statisticsChanged || artworkOverwritten {
                diff.changedRatingsAndPlayCounts.append(IncrementalTrackRatingPlayChange(
                    trackID: original.id,
                    filePath: original.filePath,
                    title: original.displayTitle,
                    oldRating: original.rating,
                    newRating: merged.rating,
                    oldPlayCount: original.playCount,
                    newPlayCount: merged.playCount,
                    oldSkipCount: original.skipCount,
                    newSkipCount: merged.skipCount,
                    oldLastPlayed: original.lastPlayed,
                    newLastPlayed: merged.lastPlayed,
                    oldIsLoved: original.isLoved,
                    newIsLoved: merged.isLoved,
                    artworkOverwritten: artworkOverwritten
                ))
            }
        }

        if elsewhereCount > 0 {
            diff.warnings.append(String(localized: "Songs that are not stored on this Mac were left out (\(elsewhereCount))."))
        }

        let addedTracks = Array(mergedTracks[existingTracks.count...])
        diff.newTracks = addedTracks
        var seenIndices = Set<Int>()
        let updatedTracks = updatedIndices.filter { seenIndices.insert($0).inserted }.map { mergedTracks[$0] }

        // Playlist folders, parents before children.
        var mergedFolders = existingFolders
        var folderIDByImportedID: [UUID: UUID] = [:]
        var newFolders: [PlaylistFolder] = []
        var folderByPlace: [String: UUID] = [:]
        for folder in existingFolders {
            let place = placeKey(folder.name, in: folder.parentFolderID)
            if folderByPlace[place] == nil { folderByPlace[place] = folder.id }
        }
        var pending = importedLibrary.folders
        let importedFolderIDs = Set(pending.map(\.id))
        while !pending.isEmpty {
            let ready = pending.filter { folder in
                guard let parent = folder.parentFolderID, importedFolderIDs.contains(parent) else { return true }
                return folderIDByImportedID[parent] != nil
            }
            // Folders that contain each other can only come from a damaged file. They move to the top level.
            for folder in ready.isEmpty ? pending : ready {
                let parent = folder.parentFolderID.flatMap { folderIDByImportedID[$0] }
                let place = placeKey(folder.name, in: parent)
                if let known = folderByPlace[place] {
                    folderIDByImportedID[folder.id] = known
                } else {
                    var added = folder
                    added.parentFolderID = parent
                    folderIDByImportedID[folder.id] = added.id
                    folderByPlace[place] = added.id
                    newFolders.append(added)
                }
            }
            pending.removeAll { folderIDByImportedID[$0.id] != nil }
        }

        // Playlists
        var mergedManualPlaylists = existingManualPlaylists
        var manualFinder = PlaylistFinder(existingManualPlaylists.map { ($0.name, $0.folderID) })
        let knownTrackIDs = Set(mergedTracks.map(\.id))
        var emptiedCount = 0
        for incoming in importedLibrary.manualPlaylists {
            let songs = incoming.trackIDs.compactMap { id in
                libraryIDByImportedID[id] ?? (knownTrackIDs.contains(id) ? id : nil)
            }
            let folderID = incoming.folderID.flatMap { folderIDByImportedID[$0] }
            let match = manualFinder.take(name: incoming.name, folderID: folderID) { index in
                // Moved to another folder in SonoKeep since the last import: still mostly the same songs.
                let here = Set(existingManualPlaylists[index].trackIDs)
                return !songs.isEmpty && songs.filter(here.contains).count * 2 >= max(songs.count, here.count)
            }
            guard let match else {
                if songs.isEmpty && !incoming.trackIDs.isEmpty {
                    emptiedCount += 1
                    continue
                }
                let added = ManualPlaylist(
                    id: incoming.id,
                    name: incoming.name,
                    folderID: folderID,
                    trackIDs: songs,
                    dateCreated: diff.computedAt,
                    dateModified: diff.computedAt,
                    description: incoming.description
                )
                mergedManualPlaylists.append(added)
                diff.newPlaylists.append(added)
                continue
            }

            let existing = existingManualPlaylists[match]
            var updated = existing
            let incomingSet = Set(songs)
            let existingSet = Set(existing.trackIDs)
            let isUnchangedHere = options.lastImportTimestamp != nil
                && !changedSinceLastImport(existing.dateModified, options: options)
            // Without the songs that were left out above, the other list would take the user's songs out and give none.
            let isWhole = songs.count == incoming.trackIDs.count
            if (options.conflictPolicy == .preferIncoming && isWhole) || (isUnchangedHere && existingSet.isSubset(of: incomingSet)) {
                updated.trackIDs = songs
            } else {
                // The user's songs stay, in the user's order, and the new ones follow.
                updated.trackIDs = existing.trackIDs + songs.filter { !existingSet.contains($0) }
            }
            if !incoming.description.isEmpty, existing.description.isEmpty || options.conflictPolicy == .preferIncoming {
                updated.description = incoming.description
            }
            guard updated != existing else { continue }
            updated.dateModified = diff.computedAt
            mergedManualPlaylists[match] = updated
            let updatedSet = Set(updated.trackIDs)
            let takenOut = existing.trackIDs.filter { !updatedSet.contains($0) }
            if !takenOut.isEmpty { // First, because the preview shows only a few.
                diff.warnings.insert(String(localized: "The playlist “\(existing.name)” becomes the one from the other player. Songs taken out of it: \(takenOut.count)."), at: 0)
            }
            diff.updatedPlaylists.append(IncrementalPlaylistChange(
                playlistName: updated.name,
                existingPlaylistID: existing.id,
                isNew: false,
                addedTrackIDs: updated.trackIDs.filter { !existingSet.contains($0) },
                removedTrackIDs: takenOut,
                resultingPlaylist: updated
            ))
        }

        if emptiedCount > 0 {
            diff.warnings.append(String(localized: "Playlists without any songs stored on this Mac were left out (\(emptiedCount))."))
        }

        // Smart playlists
        var mergedSmartPlaylists = existingSmartPlaylists
        var smartFinder = PlaylistFinder(existingSmartPlaylists.map { ($0.name, $0.folderID) })
        for incoming in importedLibrary.smartPlaylists {
            let folderID = incoming.folderID.flatMap { folderIDByImportedID[$0] }
            guard let match = smartFinder.take(name: incoming.name, folderID: folderID, movedIf: {
                existingSmartPlaylists[$0].rootGroup.hasSameRules(as: incoming.rootGroup)
            }) else {
                var added = incoming
                added.folderID = folderID
                mergedSmartPlaylists.append(added)
                diff.newSmartPlaylists.append(added)
                continue
            }
            let existing = existingSmartPlaylists[match]
            let sameRules = existing.rootGroup.hasSameRules(as: incoming.rootGroup)
            if sameRules && existing.limit == incoming.limit { continue }
            // SonoKeep 1.0 read the limit from the wrong place and cut every imported smart playlist to 25 songs.
            let cutByOldVersion = sameRules && existing.limit == SmartPlaylistLimit(amount: 25, unit: .tracks)
            guard options.conflictPolicy == .preferIncoming || cutByOldVersion else {
                diff.warnings.append(String(localized: "You already have a smart playlist “\(incoming.name)” with other rules. Yours was kept."))
                continue
            }
            if !cutByOldVersion {
                diff.warnings.insert(String(localized: "Your smart playlist “\(existing.name)” gets the rules from the other player."), at: 0)
            }
            var updated = existing
            updated.rootGroup = incoming.rootGroup
            updated.sortBy = incoming.sortBy
            updated.sortAscending = incoming.sortAscending
            updated.limit = incoming.limit
            updated.dateModified = diff.computedAt
            mergedSmartPlaylists[match] = updated
            diff.updatedSmartPlaylists.append(IncrementalSmartPlaylistChange(
                playlistName: updated.name,
                existingPlaylistID: existing.id,
                isNew: false,
                resultingPlaylist: updated
            ))
        }

        // Only folders that hold something new, together with the folders around them.
        let newFolderByID = Dictionary(newFolders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var neededFolderIDs = Set<UUID>()
        for folderID in diff.newPlaylists.map(\.folderID) + diff.newSmartPlaylists.map(\.folderID) {
            var next = folderID
            while let id = next, let folder = newFolderByID[id], neededFolderIDs.insert(id).inserted {
                next = folder.parentFolderID
            }
        }
        diff.newFolders = newFolders.filter { neededFolderIDs.contains($0.id) }
        mergedFolders.append(contentsOf: diff.newFolders)

        return IncrementalImportApplyResult(
            mergedTracks: mergedTracks,
            addedTracks: addedTracks,
            updatedTracks: updatedTracks,
            mergedManualPlaylists: mergedManualPlaylists,
            mergedSmartPlaylists: mergedSmartPlaylists,
            mergedFolders: mergedFolders,
            diff: diff,
            artworkOverwritesPerformed: artworkOverwritesPerformed,
            artworkProtectionsEnforced: artworkProtectionsEnforced,
            matchedTrackIDs: matchedTrackIDs
        )
    }

    // MARK: - Merging One Song

    private static func songKey(_ track: Track) -> String {
        let path = CanonicalPath.key(track.filePath)
        return track.cueTrackNumber.map { "\(path)#\($0)" } ?? path
    }

    /// Finds the songs of a library that lies somewhere else here than in the other player: copied from a PC, from a Mac with
    /// another user name, or to another drive. Without this, all of them would be in the library twice, or left out, and the
    /// ratings and playlists would never reach the ones that play.
    private struct MovedSongs {
        private let library: [Track]
        private var byPlace: [String: [Int]] = [:]

        init(_ library: [Track]) {
            self.library = library
            for (index, track) in library.enumerated() where track.cueTrackNumber == nil && track.durationSeconds > 0 {
                if let place = Self.folders(of: track.filePath) { byPlace[place.suffix(2).joined(separator: "/"), default: []].append(index) }
            }
        }

        private static func folders(of path: String) -> [Substring]? {
            let parts = path.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/")
            return parts.count < 2 ? nil : parts
        }

        /// The same file name in a folder of the same name, as long, and either the same size or the same title and artist.
        func index(of song: Track) -> Int? {
            guard !byPlace.isEmpty, song.cueTrackNumber == nil, song.durationSeconds > 0, let wanted = Self.folders(of: song.filePath),
                  let sameName = byPlace[wanted.suffix(2).joined(separator: "/")] else { return nil }
            let artist = song.artistDisplay.lowercased(), title = song.title.lowercased()
            let found = sameName.filter { index in
                let mine = library[index]
                guard abs(mine.durationSeconds - song.durationSeconds) < 2 else { return false }
                return (song.fileSize > 0 && mine.fileSize == song.fileSize)
                    || (!title.isEmpty && !artist.isEmpty && mine.title.lowercased() == title && mine.artistDisplay.lowercased() == artist)
            }
            guard !found.isEmpty, Self.isGone(song.filePath) else { return nil }
            guard found.count > 1 else { return found[0] }
            let shared = found.map { index in
                zip(wanted.reversed(), (Self.folders(of: library[index].filePath) ?? []).reversed()).prefix { $0 == $1 }.count
            }
            // Several copies, and the folders do not say which: then it is none of them.
            guard let best = shared.max(), shared.filter({ $0 == best }).count == 1 else { return nil }
            return shared.firstIndex(of: best).map { found[$0] }
        }

        /// A file that may only not be read is not gone.
        private static func isGone(_ path: String) -> Bool {
            guard ImporterPathRemapper.isMacPath(path) else { return true }
            var info = stat()
            return lstat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
        }
    }

    private enum ArtworkOutcome { case unchanged, replaced, kept }

    private static func mergeArtwork(
        from incoming: Track,
        artwork: EmbeddedArtwork?,
        into existing: inout Track,
        consent: Bool
    ) -> ArtworkOutcome {
        guard artwork != nil || hasExistingArtwork(incoming) else { return .unchanged }
        let incomingHash = artwork.map { ImageInspectHelper.sha256Hex($0.data) } ?? incoming.artworkHash
        let hadArtwork = hasExistingArtwork(existing)
        if hadArtwork {
            if let incomingHash, incomingHash == existing.artworkHash { return .unchanged }
            guard consent else { return .kept }
        }
        if let artwork {
            ImageInspectHelper.applyArtworkSummary(artworks: [artwork], to: &existing)
        } else {
            existing.artworkHash = incoming.artworkHash
            existing.artworkWidth = incoming.artworkWidth
            existing.artworkHeight = incoming.artworkHeight
            existing.hasFrontCover = incoming.hasFrontCover
            existing.hasBackCover = incoming.hasBackCover
            existing.hasBooklet = incoming.hasBooklet
        }
        return hadArtwork ? .replaced : .unchanged
    }

    private static func mergeStatistics(
        from incoming: Track,
        into track: inout Track,
        options: AppleMusicIncrementalOptions,
        now: Date
    ) {
        let rating = mergedRating(track, incoming, options: options)
        if rating != track.rating {
            track.rating = rating
            // Without a time the phone's sync takes the Mac's rating. With an old one it could put the old rating back.
            if track.ratingUpdatedAt != nil { track.ratingUpdatedAt = now }
        }
        // A song without a heart that has a time for it lost it in SonoKeep, however long ago.
        let isUnlovedHere = options.conflictPolicy == .preferIncoming
            ? changedSinceLastImport(track.lovedUpdatedAt, options: options) : track.lovedUpdatedAt != nil
        if incoming.isLoved && !track.isLoved && !isUnlovedHere {
            track.isLoved = true
            if track.lovedUpdatedAt != nil { track.lovedUpdatedAt = now }
        }

        switch options.playCountMergeMode {
        case .takeMaximum:
            track.playCount = max(track.playCount, incoming.playCount)
            track.skipCount = max(track.skipCount, incoming.skipCount)
        case .preferIncoming:
            // Some exports have no counts at all. Zero never replaces a real one.
            if incoming.playCount > 0 { track.playCount = incoming.playCount }
            if incoming.skipCount > 0 { track.skipCount = incoming.skipCount }
        case .preserveLocal:
            break
        }
        if options.playCountMergeMode != .preserveLocal, let played = incoming.lastPlayed {
            track.lastPlayed = options.playCountMergeMode == .preferIncoming ? played : max(track.lastPlayed ?? played, played)
        }
        // A song was added when the first of the two players got it. Broken files say 1904 or 1970.
        if incoming.dateAdded.timeIntervalSince1970 > 86_400, incoming.dateAdded < track.dateAdded.addingTimeInterval(-1) {
            track.dateAdded = incoming.dateAdded
        }
    }

    private static func mergedRating(_ existing: Track, _ incoming: Track, options: AppleMusicIncrementalOptions) -> Int {
        // "Not rated" in the other player never removes a rating.
        guard incoming.rating > 0 else { return existing.rating }
        if options.conflictPolicy == .preferIncoming { return incoming.rating }
        if changedSinceLastImport(existing.ratingUpdatedAt, options: options) { return existing.rating }
        // Without stars but with a time for them, they were taken away in SonoKeep.
        guard existing.rating > 0 else { return existing.ratingUpdatedAt == nil ? incoming.rating : 0 }
        guard let lastImport = options.lastImportTimestamp else {
            // First import: a rating given in SonoKeep stays, one that was only read from the file doesn't.
            return existing.ratingUpdatedAt == nil ? incoming.rating : existing.rating
        }
        // Given in SonoKeep before the last import, which kept it. Only a rating that came with that import may follow the next.
        if let given = existing.ratingUpdatedAt, given < lastImport.addingTimeInterval(-1) { return existing.rating }
        return isFileChangedSinceLastImport(existing, options: options) ? existing.rating : incoming.rating
    }

    private static func changedSinceLastImport(_ date: Date?, options: AppleMusicIncrementalOptions) -> Bool {
        guard let date, let lastImport = options.lastImportTimestamp else { return false }
        return date > lastImport.addingTimeInterval(1)
    }

    private static func isFileChangedSinceLastImport(_ track: Track, options: AppleMusicIncrementalOptions) -> Bool {
        options.lastImportTimestamp.map { track.dateModified > $0 } ?? false
    }

    /// Fills in what a song is missing, or replaces everything the other player knows if the user asked for that.
    private static func mergeTags(from incoming: Track, into track: inout Track, replace: Bool) {
        func take(_ path: WritableKeyPath<Track, String>) {
            if !incoming[keyPath: path].isEmpty, replace || track[keyPath: path].isEmpty { track[keyPath: path] = incoming[keyPath: path] }
        }
        func take(_ path: WritableKeyPath<Track, [String]>) {
            if !incoming[keyPath: path].isEmpty, replace || track[keyPath: path].isEmpty { track[keyPath: path] = incoming[keyPath: path] }
        }
        func take(_ path: WritableKeyPath<Track, String?>) {
            guard let new = incoming[keyPath: path], !new.isEmpty else { return }
            if replace || (track[keyPath: path] ?? "").isEmpty { track[keyPath: path] = new }
        }
        func take(_ path: WritableKeyPath<Track, Int?>) {
            guard let new = incoming[keyPath: path] else { return }
            if replace || track[keyPath: path] == nil { track[keyPath: path] = new }
        }
        for path in [\Track.title, \Track.album] { take(path) }
        for path in [\Track.artists, \Track.albumArtists, \Track.genres, \Track.composers, \Track.conductors, \Track.performers, \Track.moods, \Track.styles] { take(path) }
        for path in [\Track.comment, \Track.grouping, \Track.work, \Track.movement, \Track.orchestra, \Track.recordLabel, \Track.musicalKey, \Track.isrc, \Track.barcode, \Track.catalogNumber] { take(path) }
        for path in [\Track.year, \Track.trackNumber, \Track.trackTotal, \Track.discNumber, \Track.discTotal, \Track.bpm, \Track.originalYear] { take(path) }
        for (key, value) in incoming.customFields where replace || track.customFields[key] == nil { track.customFields[key] = value }
    }

    /// Fields where the user's own edit won over a different value from the other player.
    private static func keptFields(
        of merged: Track,
        original: Track,
        incoming: Track,
        options: AppleMusicIncrementalOptions
    ) -> [String] {
        var fields: [String] = []
        if isFileChangedSinceLastImport(original, options: options) {
            if !incoming.title.isEmpty && merged.title != incoming.title { fields.append("title") }
            if !incoming.album.isEmpty && merged.album != incoming.album { fields.append("album") }
            if !incoming.artists.isEmpty && merged.artists != incoming.artists { fields.append("artists") }
            if !incoming.genres.isEmpty && merged.genres != incoming.genres { fields.append("genres") }
            if incoming.year != nil && merged.year != incoming.year { fields.append("year") }
        }
        if incoming.rating > 0 && merged.rating != incoming.rating { fields.append("rating") }
        return fields
    }

    // MARK: - Finding Playlists Again

    private static func placeKey(_ name: String, in folderID: UUID?) -> String {
        "\(folderID?.uuidString ?? "")|\(name.precomposedStringWithCanonicalMapping.lowercased())"
    }

    /// Finds the playlist an imported one belongs to. Each playlist is given out once, because other players allow
    /// several with the same name.
    private struct PlaylistFinder {
        private var byPlace: [String: [Int]] = [:]
        private var byName: [String: [Int]] = [:]
        private var taken = Set<Int>()

        init(_ playlists: [(name: String, folderID: UUID?)]) {
            for (index, playlist) in playlists.enumerated() {
                byPlace[placeKey(playlist.name, in: playlist.folderID), default: []].append(index)
                byName[placeKey(playlist.name, in: nil), default: []].append(index)
            }
        }

        mutating func take(name: String, folderID: UUID?, movedIf isSame: (Int) -> Bool) -> Int? {
            let samePlace = byPlace[placeKey(name, in: folderID)] ?? []
            let found = samePlace.first { !taken.contains($0) }
                ?? (byName[placeKey(name, in: nil)] ?? []).first { !taken.contains($0) && isSame($0) }
            if let found { taken.insert(found) }
            return found
        }
    }
}

extension SmartRuleGroup {
    /// Rules carry their own identifiers, so two readings of the same playlist are never simply equal.
    func hasSameRules(as other: SmartRuleGroup) -> Bool {
        guard matchMode == other.matchMode, children.count == other.children.count else { return false }
        return zip(children, other.children).allSatisfy { mine, theirs in
            switch (mine, theirs) {
            case let (.predicate(a), .predicate(b)):
                return a.field == b.field && a.fieldKey == b.fieldKey && a.op == b.op
                    && a.value == b.value && a.secondaryValue == b.secondaryValue
            case let (.group(a), .group(b)):
                return a.hasSameRules(as: b)
            default:
                return false
            }
        }
    }
}
