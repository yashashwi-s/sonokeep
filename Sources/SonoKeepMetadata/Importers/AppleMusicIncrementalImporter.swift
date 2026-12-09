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

    public init(
        mergedTracks: [Track] = [],
        addedTracks: [Track] = [],
        updatedTracks: [Track] = [],
        mergedManualPlaylists: [ManualPlaylist] = [],
        mergedSmartPlaylists: [SmartPlaylist] = [],
        mergedFolders: [PlaylistFolder] = [],
        diff: IncrementalImportDiff = IncrementalImportDiff(),
        artworkOverwritesPerformed: Int = 0,
        artworkProtectionsEnforced: Int = 0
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

    private static func evaluateIncrementalMerge(
        importedLibrary: ITunesImportResult,
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist],
        existingSmartPlaylists: [SmartPlaylist],
        existingFolders: [PlaylistFolder],
        incomingArtworksByPath: [String: EmbeddedArtwork],
        options: AppleMusicIncrementalOptions
    ) -> IncrementalImportApplyResult {
        var mergedTracks = existingTracks
        var existingIndexByPath: [String: Int] = [:]
        for (idx, t) in mergedTracks.enumerated() {
            existingIndexByPath[CanonicalPath.key(t.filePath)] = idx
        }

        var normalizedIncomingArtworks: [String: EmbeddedArtwork] = [:]
        for (path, art) in incomingArtworksByPath {
            normalizedIncomingArtworks[CanonicalPath.key(path)] = art
        }

        var diff = IncrementalImportDiff(warnings: importedLibrary.warnings, computedAt: Date())
        var importedTrackIDToLibraryID: [UUID: UUID] = [:]
        var addedTracks: [Track] = []
        var updatedTracks: [Track] = []
        var artworkOverwritesPerformed = 0
        var artworkProtectionsEnforced = 0

        for incoming in importedLibrary.tracks {
            let key = CanonicalPath.key(incoming.filePath)
            let incomingArtworkPayload = normalizedIncomingArtworks[key]

            guard let existingIdx = existingIndexByPath[key] else {
                // Brand new track -> add directly (apply incoming artwork metadata if provided)
                var newTrack = incoming
                if let art = incomingArtworkPayload {
                    ImageInspectHelper.applyArtworkSummary(artworks: [art], to: &newTrack)
                }
                existingIndexByPath[key] = mergedTracks.count
                mergedTracks.append(newTrack)
                addedTracks.append(newTrack)
                diff.newTracks.append(newTrack)
                importedTrackIDToLibraryID[incoming.id] = newTrack.id
                continue
            }

            // Matched existing library track
            var existing = mergedTracks[existingIdx]
            let original = existing
            importedTrackIDToLibraryID[incoming.id] = existing.id

            // Determine whether existing track was locally edited since last import
            let isLocallyModified: Bool
            if let lastImport = options.lastImportTimestamp {
                isLocallyModified = existing.dateModified > lastImport
            } else {
                isLocallyModified = false
            }

            // Detect metadata conflicts on locally edited tracks
            var conflictingFields: [String] = []
            if isLocallyModified {
                if !incoming.title.isEmpty && existing.title != incoming.title { conflictingFields.append("title") }
                if !incoming.album.isEmpty && existing.album != incoming.album { conflictingFields.append("album") }
                if !incoming.artists.isEmpty && existing.artists != incoming.artists { conflictingFields.append("artists") }
                if !incoming.genres.isEmpty && existing.genres != incoming.genres { conflictingFields.append("genres") }
                if incoming.year != nil && existing.year != incoming.year { conflictingFields.append("year") }
                if incoming.rating != existing.rating { conflictingFields.append("rating") }
            }

            // Evaluate artwork consent rule (UNCONDITIONAL across all conflict policies!)
            let existingHasArt = hasExistingArtwork(existing)
            let incomingHasArt = hasExistingArtwork(incoming) || (incomingArtworkPayload != nil)
            let incomingArtHash: String? = incomingArtworkPayload.map { ImageInspectHelper.sha256Hex($0.data) } ?? incoming.artworkHash
            let incomingArtDiffers: Bool = incomingHasArt && (incomingArtHash == nil || incomingArtHash != existing.artworkHash)
            var artworkOverwritten = false

            if existingHasArt && incomingArtDiffers {
                if options.overwriteArtworkConsent {
                    if let art = incomingArtworkPayload {
                        ImageInspectHelper.applyArtworkSummary(artworks: [art], to: &existing)
                    } else {
                        existing.artworkHash = incoming.artworkHash
                        existing.artworkWidth = incoming.artworkWidth
                        existing.artworkHeight = incoming.artworkHeight
                        existing.hasFrontCover = incoming.hasFrontCover
                        existing.hasBackCover = incoming.hasBackCover
                        existing.hasBooklet = incoming.hasBooklet
                    }
                    artworkOverwritten = true
                    artworkOverwritesPerformed += 1
                } else {
                    // STRICT ARTWORK CONSENT: protect existing manual/embedded artwork!
                    diff.protectedArtworkTrackIDs.append(existing.id)
                    artworkProtectionsEnforced += 1
                    diff.skippedLocalConflicts.append(IncrementalLocalConflict(
                        trackID: existing.id,
                        filePath: existing.filePath,
                        title: existing.displayTitle,
                        conflictingFields: ["artwork"],
                        reason: "Existing manual/embedded artwork protected (overwriteArtworkConsent is false)"
                    ))
                }
            } else if !existingHasArt && incomingHasArt {
                // Safe to populate artwork on a track that currently has NO artwork
                if let art = incomingArtworkPayload {
                    ImageInspectHelper.applyArtworkSummary(artworks: [art], to: &existing)
                } else {
                    existing.artworkHash = incoming.artworkHash
                    existing.artworkWidth = incoming.artworkWidth
                    existing.artworkHeight = incoming.artworkHeight
                    existing.hasFrontCover = incoming.hasFrontCover
                    existing.hasBackCover = incoming.hasBackCover
                    existing.hasBooklet = incoming.hasBooklet
                }
            }

            // Handle local metadata conflicts
            if !conflictingFields.isEmpty && options.conflictPolicy == .preserveLocal {
                diff.skippedLocalConflicts.append(IncrementalLocalConflict(
                    trackID: existing.id,
                    filePath: existing.filePath,
                    title: existing.displayTitle,
                    conflictingFields: conflictingFields,
                    reason: "Track was locally modified in SonoKeep after last import; preserved local values"
                ))
                if existing != original {
                    mergedTracks[existingIdx] = existing
                    updatedTracks.append(existing)
                }
                continue
            }

            if !conflictingFields.isEmpty && options.conflictPolicy == .mergeStatsOnly {
                let tagOnlyConflicts = conflictingFields.filter { $0 != "rating" }
                if !tagOnlyConflicts.isEmpty {
                    diff.skippedLocalConflicts.append(IncrementalLocalConflict(
                        trackID: existing.id,
                        filePath: existing.filePath,
                        title: existing.displayTitle,
                        conflictingFields: tagOnlyConflicts,
                        reason: "Preserved local tag edits while merging playback statistics"
                    ))
                }
            }

            // Compute rating / playCount / skipCount / lastPlayed / isLoved delta
            let targetRating: Int
            if !conflictingFields.isEmpty && options.conflictPolicy == .mergeStatsOnly {
                targetRating = existing.rating > 0 ? existing.rating : incoming.rating
            } else {
                targetRating = incoming.rating
            }

            let targetPlayCount: Int
            switch options.playCountMergeMode {
            case .takeMaximum:
                targetPlayCount = max(existing.playCount, incoming.playCount)
            case .preferIncoming:
                targetPlayCount = incoming.playCount
            case .preserveLocal:
                targetPlayCount = existing.playCount
            }

            let targetSkipCount: Int
            switch options.playCountMergeMode {
            case .takeMaximum:
                targetSkipCount = max(existing.skipCount, incoming.skipCount)
            case .preferIncoming:
                targetSkipCount = incoming.skipCount
            case .preserveLocal:
                targetSkipCount = existing.skipCount
            }

            let targetLastPlayed: Date?
            switch (existing.lastPlayed, incoming.lastPlayed) {
            case let (a?, b?):
                targetLastPlayed = options.playCountMergeMode == .preferIncoming ? b : max(a, b)
            case (nil, let b?):
                targetLastPlayed = b
            case (let a?, nil):
                targetLastPlayed = a
            case (nil, nil):
                targetLastPlayed = nil
            }

            let targetLoved = existing.isLoved || incoming.isLoved
            let targetDateAdded: Date
            switch options.playCountMergeMode {
            case .takeMaximum:
                // Preserve the earliest historical library acquisition date across imports.
                targetDateAdded = min(existing.dateAdded, incoming.dateAdded)
            case .preferIncoming:
                targetDateAdded = incoming.dateAdded
            case .preserveLocal:
                targetDateAdded = existing.dateAdded
            }

            // Apply incoming metadata tags if policy == .preferIncoming
            if options.conflictPolicy == .preferIncoming {
                if !incoming.title.isEmpty { existing.title = incoming.title }
                if !incoming.album.isEmpty { existing.album = incoming.album }
                if !incoming.artists.isEmpty { existing.artists = incoming.artists }
                if !incoming.genres.isEmpty { existing.genres = incoming.genres }
                if let y = incoming.year { existing.year = y }
                if let g = incoming.grouping { existing.grouping = g }
                if let c = incoming.comment { existing.comment = c }
            }

            let dateAddedChanged = abs(existing.dateAdded.timeIntervalSince(targetDateAdded)) > 1.0
            let statsChanged = (existing.rating != targetRating)
                || (existing.playCount != targetPlayCount)
                || (existing.skipCount != targetSkipCount)
                || (existing.lastPlayed != targetLastPlayed)
                || (existing.isLoved != targetLoved)
                || dateAddedChanged

            if statsChanged || artworkOverwritten {
                let change = IncrementalTrackRatingPlayChange(
                    trackID: existing.id,
                    filePath: existing.filePath,
                    title: existing.displayTitle,
                    oldRating: existing.rating,
                    newRating: targetRating,
                    oldPlayCount: existing.playCount,
                    newPlayCount: targetPlayCount,
                    oldSkipCount: existing.skipCount,
                    newSkipCount: targetSkipCount,
                    oldLastPlayed: existing.lastPlayed,
                    newLastPlayed: targetLastPlayed,
                    oldIsLoved: existing.isLoved,
                    newIsLoved: targetLoved,
                    artworkOverwritten: artworkOverwritten
                )
                diff.changedRatingsAndPlayCounts.append(change)

                existing.rating = targetRating
                existing.playCount = targetPlayCount
                existing.skipCount = targetSkipCount
                existing.lastPlayed = targetLastPlayed
                existing.isLoved = targetLoved
                existing.dateAdded = targetDateAdded
            }

            if existing != original {
                mergedTracks[existingIdx] = existing
                updatedTracks.append(existing)
            }
        }

        // Merge Folders
        var mergedFolders = existingFolders
        var folderIDMap: [UUID: UUID] = [:]
        var existingFolderByName: [String: PlaylistFolder] = [:]
        for f in existingFolders {
            existingFolderByName[f.name.lowercased()] = f
        }
        for incomingFolder in importedLibrary.folders {
            let key = incomingFolder.name.lowercased()
            if let existingFolder = existingFolderByName[key] {
                folderIDMap[incomingFolder.id] = existingFolder.id
            } else {
                var resolved = incomingFolder
                if let parent = incomingFolder.parentFolderID {
                    resolved.parentFolderID = folderIDMap[parent] ?? parent
                }
                folderIDMap[incomingFolder.id] = resolved.id
                existingFolderByName[key] = resolved
                mergedFolders.append(resolved)
                diff.newFolders.append(resolved)
            }
        }

        // Merge Manual Playlists
        var mergedManualPlaylists = existingManualPlaylists
        var existingManualIndexByName: [String: Int] = [:]
        for (idx, pl) in mergedManualPlaylists.enumerated() {
            existingManualIndexByName[pl.name.lowercased()] = idx
        }

        for incomingPl in importedLibrary.manualPlaylists {
            let resolvedTrackIDs = incomingPl.trackIDs.compactMap { importedTrackIDToLibraryID[$0] }
            let resolvedFolderID = incomingPl.folderID.map { folderIDMap[$0] ?? $0 }
            let nameKey = incomingPl.name.lowercased()

            if let existingIdx = existingManualIndexByName[nameKey] {
                let existing = mergedManualPlaylists[existingIdx]
                if existing.trackIDs != resolvedTrackIDs || existing.folderID != resolvedFolderID || existing.description != incomingPl.description {
                    let oldSet = Set(existing.trackIDs)
                    let newSet = Set(resolvedTrackIDs)
                    let added = resolvedTrackIDs.filter { !oldSet.contains($0) }
                    let removed = existing.trackIDs.filter { !newSet.contains($0) }

                    var updated = existing
                    updated.trackIDs = resolvedTrackIDs
                    updated.folderID = resolvedFolderID ?? existing.folderID
                    if !incomingPl.description.isEmpty {
                        updated.description = incomingPl.description
                    }
                    updated.dateModified = diff.computedAt

                    mergedManualPlaylists[existingIdx] = updated
                    diff.updatedPlaylists.append(IncrementalPlaylistChange(
                        playlistName: updated.name,
                        existingPlaylistID: existing.id,
                        isNew: false,
                        addedTrackIDs: added,
                        removedTrackIDs: removed,
                        resultingPlaylist: updated
                    ))
                }
            } else {
                let newPl = ManualPlaylist(
                    id: incomingPl.id,
                    name: incomingPl.name,
                    folderID: resolvedFolderID,
                    trackIDs: resolvedTrackIDs,
                    dateCreated: diff.computedAt,
                    dateModified: diff.computedAt,
                    description: incomingPl.description
                )
                existingManualIndexByName[nameKey] = mergedManualPlaylists.count
                mergedManualPlaylists.append(newPl)
                diff.newPlaylists.append(newPl)
            }
        }

        // Merge Smart Playlists
        var mergedSmartPlaylists = existingSmartPlaylists
        var existingSmartIndexByName: [String: Int] = [:]
        for (idx, sp) in mergedSmartPlaylists.enumerated() {
            existingSmartIndexByName[sp.name.lowercased()] = idx
        }

        for incomingSmart in importedLibrary.smartPlaylists {
            let resolvedFolderID = incomingSmart.folderID.map { folderIDMap[$0] ?? $0 }
            let nameKey = incomingSmart.name.lowercased()

            if let existingIdx = existingSmartIndexByName[nameKey] {
                let existing = mergedSmartPlaylists[existingIdx]
                let changed = existing.rootGroup != incomingSmart.rootGroup
                    || existing.sortBy != incomingSmart.sortBy
                    || existing.sortAscending != incomingSmart.sortAscending
                    || existing.limit != incomingSmart.limit
                if changed {
                    var updated = existing
                    updated.rootGroup = incomingSmart.rootGroup
                    updated.sortBy = incomingSmart.sortBy
                    updated.sortAscending = incomingSmart.sortAscending
                    updated.limit = incomingSmart.limit
                    updated.folderID = resolvedFolderID ?? existing.folderID
                    updated.dateModified = diff.computedAt
                    mergedSmartPlaylists[existingIdx] = updated
                    diff.updatedSmartPlaylists.append(IncrementalSmartPlaylistChange(
                        playlistName: updated.name,
                        existingPlaylistID: existing.id,
                        isNew: false,
                        resultingPlaylist: updated
                    ))
                }
            } else {
                var newSmart = incomingSmart
                newSmart.folderID = resolvedFolderID
                existingSmartIndexByName[nameKey] = mergedSmartPlaylists.count
                mergedSmartPlaylists.append(newSmart)
                diff.newSmartPlaylists.append(newSmart)
            }
        }

        return IncrementalImportApplyResult(
            mergedTracks: mergedTracks,
            addedTracks: addedTracks,
            updatedTracks: updatedTracks,
            mergedManualPlaylists: mergedManualPlaylists,
            mergedSmartPlaylists: mergedSmartPlaylists,
            mergedFolders: mergedFolders,
            diff: diff,
            artworkOverwritesPerformed: artworkOverwritesPerformed,
            artworkProtectionsEnforced: artworkProtectionsEnforced
        )
    }
}
