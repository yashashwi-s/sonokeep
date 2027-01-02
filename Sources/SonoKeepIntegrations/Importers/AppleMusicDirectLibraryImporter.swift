#if os(macOS)
import Foundation
import iTunesLibrary
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Snapshot Models (Testable Value Representation of Apple Music / ITLibrary)

public enum AppleMusicMediaKind: String, Codable, Sendable, Hashable {
    case song
    case movie
    case podcast
    case audiobook
    case musicVideo
    case tvShow
    case voiceMemo
    case other
}

public enum AppleMusicLocationType: String, Codable, Sendable, Hashable {
    case unknown
    case file
    case url
    case remote
}

public enum AppleMusicPlaylistKind: String, Codable, Sendable, Hashable {
    case regular
    case smart
    case genius
    case folder
    case geniusMix
}

public struct AppleMusicRawTrack: Codable, Sendable, Hashable {
    public var persistentID: String
    public var title: String
    public var sortTitle: String?
    public var artist: String
    public var sortArtist: String?
    public var album: String
    public var sortAlbum: String?
    public var albumArtist: String
    public var sortAlbumArtist: String?
    public var composer: String
    public var sortComposer: String?
    public var genre: String
    public var kind: String?
    public var mediaKind: AppleMusicMediaKind
    public var locationType: AppleMusicLocationType
    public var location: URL?
    public var isCloud: Bool
    public var isDRMProtected: Bool
    public var isVideo: Bool
    public var isCompilation: Bool
    public var isGapless: Bool
    public var rating: Int
    public var isRatingComputed: Bool
    public var playCount: Int
    public var skipCount: Int
    public var lastPlayedDate: Date?
    public var addedDate: Date?
    public var modifiedDate: Date?
    public var totalTimeMs: Int
    public var sampleRate: Int
    public var bitrateKbps: Int
    public var fileSize: Int64
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var year: Int?
    public var bpm: Int?
    public var comments: String?
    public var grouping: String?
    public var work: String?
    public var movementName: String?
    public var movementNumber: Int?
    public var movementCount: Int?

    public init(
        persistentID: String,
        title: String,
        sortTitle: String? = nil,
        artist: String = "",
        sortArtist: String? = nil,
        album: String = "",
        sortAlbum: String? = nil,
        albumArtist: String = "",
        sortAlbumArtist: String? = nil,
        composer: String = "",
        sortComposer: String? = nil,
        genre: String = "",
        kind: String? = nil,
        mediaKind: AppleMusicMediaKind = .song,
        locationType: AppleMusicLocationType = .file,
        location: URL? = nil,
        isCloud: Bool = false,
        isDRMProtected: Bool = false,
        isVideo: Bool = false,
        isCompilation: Bool = false,
        isGapless: Bool = false,
        rating: Int = 0,
        isRatingComputed: Bool = false,
        playCount: Int = 0,
        skipCount: Int = 0,
        lastPlayedDate: Date? = nil,
        addedDate: Date? = nil,
        modifiedDate: Date? = nil,
        totalTimeMs: Int = 0,
        sampleRate: Int = 44_100,
        bitrateKbps: Int = 0,
        fileSize: Int64 = 0,
        trackNumber: Int? = nil,
        trackCount: Int? = nil,
        discNumber: Int? = nil,
        discCount: Int? = nil,
        year: Int? = nil,
        bpm: Int? = nil,
        comments: String? = nil,
        grouping: String? = nil,
        work: String? = nil,
        movementName: String? = nil,
        movementNumber: Int? = nil,
        movementCount: Int? = nil
    ) {
        self.persistentID = persistentID
        self.title = title
        self.sortTitle = sortTitle
        self.artist = artist
        self.sortArtist = sortArtist
        self.album = album
        self.sortAlbum = sortAlbum
        self.albumArtist = albumArtist
        self.sortAlbumArtist = sortAlbumArtist
        self.composer = composer
        self.sortComposer = sortComposer
        self.genre = genre
        self.kind = kind
        self.mediaKind = mediaKind
        self.locationType = locationType
        self.location = location
        self.isCloud = isCloud
        self.isDRMProtected = isDRMProtected
        self.isVideo = isVideo
        self.isCompilation = isCompilation
        self.isGapless = isGapless
        self.rating = rating
        self.isRatingComputed = isRatingComputed
        self.playCount = playCount
        self.skipCount = skipCount
        self.lastPlayedDate = lastPlayedDate
        self.addedDate = addedDate
        self.modifiedDate = modifiedDate
        self.totalTimeMs = totalTimeMs
        self.sampleRate = sampleRate
        self.bitrateKbps = bitrateKbps
        self.fileSize = fileSize
        self.trackNumber = trackNumber
        self.trackCount = trackCount
        self.discNumber = discNumber
        self.discCount = discCount
        self.year = year
        self.bpm = bpm
        self.comments = comments
        self.grouping = grouping
        self.work = work
        self.movementName = movementName
        self.movementNumber = movementNumber
        self.movementCount = movementCount
    }
}

public struct AppleMusicRawPlaylist: Codable, Sendable, Hashable {
    public var persistentID: String
    public var parentPersistentID: String?
    public var name: String
    public var kind: AppleMusicPlaylistKind
    public var isPrimary: Bool
    public var isVisible: Bool
    public var isSystemDistinguished: Bool
    public var isLovedSongsPlaylist: Bool
    public var itemPersistentIDs: [String]

    public init(
        persistentID: String,
        parentPersistentID: String? = nil,
        name: String,
        kind: AppleMusicPlaylistKind = .regular,
        isPrimary: Bool = false,
        isVisible: Bool = true,
        isSystemDistinguished: Bool = false,
        isLovedSongsPlaylist: Bool = false,
        itemPersistentIDs: [String] = []
    ) {
        self.persistentID = persistentID
        self.parentPersistentID = parentPersistentID
        self.name = name
        self.kind = kind
        self.isPrimary = isPrimary
        self.isVisible = isVisible
        self.isSystemDistinguished = isSystemDistinguished
        self.isLovedSongsPlaylist = isLovedSongsPlaylist
        self.itemPersistentIDs = itemPersistentIDs
    }
}

public struct AppleMusicLibrarySnapshot: Codable, Sendable, Hashable {
    public var applicationVersion: String
    public var mediaFolderLocation: URL?
    public var items: [AppleMusicRawTrack]
    public var playlists: [AppleMusicRawPlaylist]

    public init(
        applicationVersion: String = "",
        mediaFolderLocation: URL? = nil,
        items: [AppleMusicRawTrack] = [],
        playlists: [AppleMusicRawPlaylist] = []
    ) {
        self.applicationVersion = applicationVersion
        self.mediaFolderLocation = mediaFolderLocation
        self.items = items
        self.playlists = playlists
    }
}

// MARK: - Classification & Breakdown

public enum AppleMusicTrackClassification: Sendable, Hashable {
    case playableLocal(filePath: String)
    case skippedCloudOnly
    case skippedDRMProtected
    case skippedNonMusic
}

public struct AppleMusicDirectImportBreakdown: Codable, Sendable, Hashable {
    public var playableLocalCount: Int
    public var cloudOnlySkippedCount: Int
    public var drmProtectedSkippedCount: Int
    public var nonMusicSkippedCount: Int

    public init(
        playableLocalCount: Int = 0,
        cloudOnlySkippedCount: Int = 0,
        drmProtectedSkippedCount: Int = 0,
        nonMusicSkippedCount: Int = 0
    ) {
        self.playableLocalCount = playableLocalCount
        self.cloudOnlySkippedCount = cloudOnlySkippedCount
        self.drmProtectedSkippedCount = drmProtectedSkippedCount
        self.nonMusicSkippedCount = nonMusicSkippedCount
    }

    public var skippedSubscriptionOrProtectedCount: Int {
        cloudOnlySkippedCount + drmProtectedSkippedCount
    }

    public var plainSummary: String {
        let local = countText(playableLocalCount, "local song")
        let skipped = skippedSubscriptionOrProtectedCount
        if skipped > 0 {
            let protected = countText(skipped, "subscription or copy-protected song")
            return String(localized: "\(local) ready, \(protected) skipped — they can't be played here.")
        }
        if playableLocalCount > 0 {
            return String(localized: "\(local) ready to import.")
        }
        return String(localized: "No local songs found in Apple Music.")
    }
}

public struct AppleMusicDirectImportResult: Codable, Sendable, Hashable {
    public var importResult: ITunesImportResult
    public var breakdown: AppleMusicDirectImportBreakdown
    public var commonParentFolderURL: URL?
    public var usedXMLFallback: Bool
    public var applicationVersion: String?

    public init(
        importResult: ITunesImportResult,
        breakdown: AppleMusicDirectImportBreakdown,
        commonParentFolderURL: URL?,
        usedXMLFallback: Bool = false,
        applicationVersion: String? = nil
    ) {
        self.importResult = importResult
        self.breakdown = breakdown
        self.commonParentFolderURL = commonParentFolderURL
        self.usedXMLFallback = usedXMLFallback
        self.applicationVersion = applicationVersion
    }

    /// Checks whether the current process (e.g. App Sandbox without folder bookmark) lacks direct read
    /// access to the imported local audio files and should prompt with `NSOpenPanel` on `commonParentFolderURL`.
    public func needsSandboxFolderAccess(fileManager: FileManager = .default) -> Bool {
        let paths = importResult.tracks.map(\.filePath)
        guard !paths.isEmpty else { return false }
        var sample = Array(paths.prefix(25))
        if let last = paths.last, paths.count > 25 {
            sample.append(last)
        }
        return sample.contains { path in
            !fileManager.isReadableFile(atPath: path)
        }
    }
}

// MARK: - Provider Abstraction & System ITLibrary Implementation

public protocol AppleMusicLibraryProvider: Sendable {
    func loadSnapshot() throws -> AppleMusicLibrarySnapshot
}

/// Reads the signed-in user's macOS Music.app / iTunes library directly via Apple's `iTunesLibrary` framework.
/// Empirically verified to work inside a signed, sandboxed macOS app without needing `Library.xml` or
/// `com.apple.security.assets.music.read-only` (metadata/playlists come over XPC; audio file access in sandbox
/// is granted via `NSOpenPanel` on the common parent folder).
public struct SystemITunesLibraryProvider: AppleMusicLibraryProvider {
    public init() {}

    public func loadSnapshot() throws -> AppleMusicLibrarySnapshot {
        let library = try ITLibrary(apiVersion: "1.0")
        defer { library.unloadData() }

        let rawItems: [AppleMusicRawTrack] = library.allMediaItems.map { item in
            let work = item.value(forProperty: ITLibMediaItemPropertyWork) as? String
            let movementName = item.value(forProperty: ITLibMediaItemPropertyMovementName) as? String
            let movementNumber = (item.value(forProperty: ITLibMediaItemPropertyMovementNumber) as? NSNumber)?.intValue
            let movementCount = (item.value(forProperty: ITLibMediaItemPropertyMovementCount) as? NSNumber)?.intValue

            return AppleMusicRawTrack(
                persistentID: item.persistentID.stringValue,
                title: item.title,
                sortTitle: item.sortTitle,
                artist: item.artist?.name ?? "",
                sortArtist: item.artist?.sortName,
                album: item.album.title ?? "",
                sortAlbum: item.album.sortTitle,
                albumArtist: item.album.albumArtist ?? "",
                sortAlbumArtist: item.album.sortAlbumArtist,
                composer: item.composer,
                sortComposer: item.sortComposer,
                genre: item.genre,
                kind: item.kind,
                mediaKind: Self.mapMediaKind(item.mediaKind),
                locationType: Self.mapLocationType(item.locationType),
                location: item.location,
                isCloud: item.isCloud,
                isDRMProtected: item.isDRMProtected,
                isVideo: item.isVideo,
                isCompilation: item.album.isCompilation,
                isGapless: item.album.isGapless,
                rating: item.rating,
                isRatingComputed: item.isRatingComputed,
                playCount: item.playCount,
                skipCount: item.skipCount,
                lastPlayedDate: item.lastPlayedDate,
                addedDate: item.addedDate,
                modifiedDate: item.modifiedDate,
                totalTimeMs: item.totalTime,
                sampleRate: item.sampleRate,
                bitrateKbps: item.bitrate,
                fileSize: Int64(min(item.fileSize, UInt64(Int64.max))),
                trackNumber: item.trackNumber > 0 ? item.trackNumber : nil,
                trackCount: item.album.trackCount > 0 ? item.album.trackCount : nil,
                discNumber: item.album.discNumber > 0 ? item.album.discNumber : nil,
                discCount: item.album.discCount > 0 ? item.album.discCount : nil,
                year: item.year > 0 ? item.year : nil,
                bpm: item.beatsPerMinute > 0 ? item.beatsPerMinute : nil,
                comments: item.comments,
                grouping: item.grouping,
                work: (work?.isEmpty == false) ? work : nil,
                movementName: (movementName?.isEmpty == false) ? movementName : nil,
                movementNumber: (movementNumber ?? 0) > 0 ? movementNumber : nil,
                movementCount: (movementCount ?? 0) > 0 ? movementCount : nil
            )
        }

        let rawPlaylists: [AppleMusicRawPlaylist] = library.allPlaylists.map { pl in
            let dist = pl.distinguishedKind
            let isLoved = (dist == .kindLovedSongs)
            let isSystemBucket: Bool
            switch dist {
            case .kindNone,
                 .kind90sMusic,
                 .kindMyTopRated,
                 .kindTop25MostPlayed,
                 .kindRecentlyPlayed,
                 .kindRecentlyAdded,
                 .kindClassicalMusic,
                 .kindPurchases:
                isSystemBucket = false
            default:
                isSystemBucket = true
            }

            return AppleMusicRawPlaylist(
                persistentID: pl.persistentID.stringValue,
                parentPersistentID: pl.parentID?.stringValue,
                name: pl.name,
                kind: Self.mapPlaylistKind(pl.kind),
                isPrimary: pl.isPrimary,
                isVisible: pl.isVisible,
                isSystemDistinguished: isSystemBucket,
                isLovedSongsPlaylist: isLoved,
                itemPersistentIDs: pl.items.map { $0.persistentID.stringValue }
            )
        }

        return AppleMusicLibrarySnapshot(
            applicationVersion: library.applicationVersion,
            mediaFolderLocation: library.mediaFolderLocation ?? library.musicFolderLocation,
            items: rawItems,
            playlists: rawPlaylists
        )
    }

    private static func mapMediaKind(_ kind: ITLibMediaItemMediaKind) -> AppleMusicMediaKind {
        switch kind {
        case .kindSong: return .song
        case .kindMovie, .kindHomeVideo: return .movie
        case .kindPodcast: return .podcast
        case .kindAudiobook: return .audiobook
        case .kindMusicVideo: return .musicVideo
        case .kindTVShow: return .tvShow
        case .kindVoiceMemo: return .voiceMemo
        default: return .other
        }
    }

    private static func mapLocationType(_ type: ITLibMediaItemLocationType) -> AppleMusicLocationType {
        switch type {
        case .file: return .file
        case .URL: return .url
        case .remote: return .remote
        default: return .unknown
        }
    }

    private static func mapPlaylistKind(_ kind: ITLibPlaylistKind) -> AppleMusicPlaylistKind {
        switch kind {
        case .regular: return .regular
        case .smart: return .smart
        case .genius: return .genius
        case .folder: return .folder
        case .geniusMix: return .geniusMix
        @unknown default: return .regular
        }
    }
}

// MARK: - Direct Importer + Library.xml Fallback

public enum AppleMusicDirectLibraryImporter {

    private static let protectedExtensions: Set<String> = ["m4p", "movpkg"]

    /// Classifies a single Apple Music media item into playable local file, cloud-only, DRM/protected, or non-music.
    public static func classify(
        _ item: AppleMusicRawTrack,
        pathRemappings: [(from: String, to: String)] = []
    ) -> AppleMusicTrackClassification {
        if item.isVideo || item.mediaKind != .song {
            return .skippedNonMusic
        }

        let kindLower = (item.kind ?? "").lowercased()
        let pathExt = item.location?.pathExtension.lowercased() ?? ""
        if item.isDRMProtected
            || protectedExtensions.contains(pathExt)
            || kindLower.contains("protected")
            || kindLower.contains("apple music")
        {
            return .skippedDRMProtected
        }

        // H3: Classify as playable local whenever the item has a valid local file URL and is not DRM-protected,
        // even if it is also synced with iCloud Music Library (`isCloud == true`). Only classify as cloud-only
        // when there is no valid local file URL.
        if item.locationType == .file,
           let location = item.location,
           location.isFileURL
        {
            let normalized = normalizePath(location.path, remappings: pathRemappings)
            if !normalized.isEmpty {
                return .playableLocal(filePath: normalized)
            }
        }

        return .skippedCloudOnly
    }

    /// Reads the Apple Music library via `provider` (defaulting to live `ITLibrary(apiVersion: "1.0")`),
    /// classifies playable vs cloud-only vs DRM tracks, maps playlists & folders, and returns a pre-import result.
    public static func inspectDirect(
        provider: AppleMusicLibraryProvider = SystemITunesLibraryProvider(),
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> AppleMusicDirectImportResult {
        let snapshot = try provider.loadSnapshot()
        return convert(snapshot: snapshot, sourceID: sourceID, pathRemappings: pathRemappings)
    }

    /// Tries direct `ITLibrary` first; if unavailable or failing, cleanly falls back to `Library.xml` when provided.
    public static func importWithXMLFallback(
        provider: AppleMusicLibraryProvider = SystemITunesLibraryProvider(),
        fallbackXMLURL: URL?,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> AppleMusicDirectImportResult {
        do {
            return try inspectDirect(
                provider: provider,
                sourceID: sourceID,
                pathRemappings: pathRemappings
            )
        } catch {
            guard let fallbackXMLURL else {
                throw error
            }
            return try importFromXML(
                from: fallbackXMLURL,
                sourceID: sourceID,
                pathRemappings: pathRemappings
            )
        }
    }

    /// Imports from a Music.app / iTunes `Library.xml` file while applying the same local vs cloud-only vs DRM
    /// classification and pre-import breakdown as direct `ITLibrary` import. `onProgress` as in `ITunesLibraryImporter`.
    public static func importFromXML(
        from xmlURL: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> AppleMusicDirectImportResult {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        return try importFromXML(data: data, sourceID: sourceID, pathRemappings: pathRemappings, onProgress: onProgress)
    }

    public static func importFromXML(
        data: Data,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> AppleMusicDirectImportResult {
        var xmlResult = try ITunesLibraryImporter.importLibrary(
            data: data,
            sourceID: sourceID,
            pathRemappings: pathRemappings,
            onProgress: onProgress
        )

        var breakdown = AppleMusicDirectImportBreakdown()
        var excludedPaths = Set<String>()
        var musicFolderURL: URL?

        if let plistObj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let root = plistObj as? [String: Any]
        {
            if let folderStr = root["Music Folder"] as? String,
               let url = URL(string: folderStr),
               url.isFileURL
            {
                musicFolderURL = url
            }

            if let tracksDict = root["Tracks"] as? [String: [String: Any]] {
                for (_, dict) in tracksDict {
                    let isNonMusic = (dict["Has Video"] as? Bool) == true
                        || (dict["Movie"] as? Bool) == true
                        || (dict["TV Show"] as? Bool) == true
                        || (dict["Podcast"] as? Bool) == true
                        || (dict["Audiobook"] as? Bool) == true
                    if isNonMusic {
                        breakdown.nonMusicSkippedCount += 1
                        continue
                    }

                    let rawLocation = dict["Location"] as? String ?? ""
                    let parsedURL = URL(string: rawLocation)
                    let isFileLocation = !rawLocation.isEmpty
                        && ((parsedURL?.isFileURL == true) || rawLocation.lowercased().hasPrefix("file://"))
                    let trackType = (dict["Track Type"] as? String ?? "").lowercased()
                    let kindLower = (dict["Kind"] as? String ?? "").lowercased()
                    let isProtectedFlag = (dict["Protected"] as? Bool) == true
                    let isAppleMusicFlag = (dict["Apple Music"] as? Bool) == true
                    let ext = parsedURL?.pathExtension.lowercased() ?? ""

                    if isProtectedFlag
                        || protectedExtensions.contains(ext)
                        || kindLower.contains("protected")
                        || (isFileLocation && (isAppleMusicFlag || kindLower.contains("apple music")))
                    {
                        breakdown.drmProtectedSkippedCount += 1
                        if let path = parsedURL?.path {
                            excludedPaths.insert(normalizePath(path, remappings: pathRemappings).lowercased())
                        }
                        continue
                    }

                    if !isFileLocation || trackType == "remote" || trackType == "url" {
                        breakdown.cloudOnlySkippedCount += 1
                        continue
                    }

                    breakdown.playableLocalCount += 1
                }
            }
        }

        if !excludedPaths.isEmpty {
            let removedIDs = Set(
                xmlResult.tracks
                    .filter { excludedPaths.contains($0.filePath.lowercased()) }
                    .map(\.id)
            )
            xmlResult.tracks.removeAll { removedIDs.contains($0.id) }
            xmlResult.manualPlaylists = xmlResult.manualPlaylists.map { pl in
                var copy = pl
                copy.trackIDs.removeAll { removedIDs.contains($0) }
                return copy
            }
        }

        // Keep breakdown playableLocalCount aligned with actual imported playable tracks
        breakdown.playableLocalCount = xmlResult.tracks.count

        let commonParent = computeCommonParentFolder(
            for: xmlResult.tracks.map(\.filePath),
            fallback: musicFolderURL
        )

        return AppleMusicDirectImportResult(
            importResult: xmlResult,
            breakdown: breakdown,
            commonParentFolderURL: commonParent,
            usedXMLFallback: true,
            applicationVersion: nil
        )
    }

    // MARK: - Snapshot -> ITunesImportResult Conversion

    public static func convert(
        snapshot: AppleMusicLibrarySnapshot,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) -> AppleMusicDirectImportResult {
        var result = ITunesImportResult()
        var breakdown = AppleMusicDirectImportBreakdown()

        // Collect loved persistent IDs from the Favorite / Loved Songs playlist if present
        let lovedPersistentIDs: Set<String> = Set(
            snapshot.playlists
                .filter(\.isLovedSongsPlaylist)
                .flatMap(\.itemPersistentIDs)
        )

        var persistentIDToTrackUUID: [String: UUID] = [:]
        persistentIDToTrackUUID.reserveCapacity(snapshot.items.count)

        for item in snapshot.items {
            switch classify(item, pathRemappings: pathRemappings) {
            case .skippedNonMusic:
                breakdown.nonMusicSkippedCount += 1
            case .skippedDRMProtected:
                breakdown.drmProtectedSkippedCount += 1
            case .skippedCloudOnly:
                breakdown.cloudOnlySkippedCount += 1
            case .playableLocal(let filePath):
                breakdown.playableLocalCount += 1
                let track = buildTrack(
                    from: item,
                    filePath: filePath,
                    sourceID: sourceID,
                    isLoved: lovedPersistentIDs.contains(item.persistentID)
                )
                persistentIDToTrackUUID[item.persistentID] = track.id
                result.tracks.append(track)
            }
        }

        // Pre-pass: assign UUIDs to playlist folders
        var persistentIDToFolderUUID: [String: UUID] = [:]
        for pl in snapshot.playlists where pl.kind == .folder {
            persistentIDToFolderUUID[pl.persistentID] = UUID()
        }

        var folderOrder = 0
        var streamingOnlyCount = 0, smartCount = 0
        for pl in snapshot.playlists {
            let trimmedName = pl.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            if pl.isPrimary || pl.isSystemDistinguished || !pl.isVisible {
                continue
            }

            let parentFolderID = pl.parentPersistentID.flatMap { persistentIDToFolderUUID[$0] }

            if pl.kind == .folder {
                let folderUUID = persistentIDToFolderUUID[pl.persistentID] ?? UUID()
                result.folders.append(PlaylistFolder(
                    id: folderUUID,
                    name: trimmedName,
                    parentFolderID: parentFolderID,
                    sortOrder: folderOrder
                ))
                folderOrder += 1
                continue
            }

            let memberIDs = pl.itemPersistentIDs.compactMap { persistentIDToTrackUUID[$0] }
            // As with Library.xml: a list of nothing but streamed songs would be an empty one here.
            if memberIDs.isEmpty && !pl.itemPersistentIDs.isEmpty {
                streamingOnlyCount += 1
                continue
            }
            if pl.kind == .smart { smartCount += 1 }
            result.manualPlaylists.append(ManualPlaylist(
                name: trimmedName,
                folderID: parentFolderID,
                trackIDs: memberIDs
            ))
        }
        if smartCount > 0 {
            result.warnings.append(String(localized: "Smart playlists became lists of the songs they hold now (\(smartCount)). With Library.xml they keep their rules."))
        }
        if streamingOnlyCount > 0 {
            result.warnings.append(String(localized: "Playlists without any songs stored on this Mac were left out (\(streamingOnlyCount))."))
        }

        let commonParent = computeCommonParentFolder(
            for: result.tracks.map(\.filePath),
            fallback: snapshot.mediaFolderLocation
        )

        return AppleMusicDirectImportResult(
            importResult: result,
            breakdown: breakdown,
            commonParentFolderURL: commonParent,
            usedXMLFallback: false,
            applicationVersion: snapshot.applicationVersion.isEmpty ? nil : snapshot.applicationVersion
        )
    }

    // MARK: - Helpers

    private static func buildTrack(
        from item: AppleMusicRawTrack,
        filePath: String,
        sourceID: UUID?,
        isLoved: Bool
    ) -> Track {
        let ext = URL(fileURLWithPath: filePath).pathExtension.lowercased()
        let kindLower = (item.kind ?? "").lowercased()
        let format: AudioFormat
        if kindLower.contains("apple lossless") {
            format = .alac
        } else if kindLower.contains("mpeg") || ext == "mp3" {
            format = .mp3
        } else if kindLower.contains("aac") || ext == "m4a" || ext == "aac" {
            format = .aac
        } else {
            format = AudioFormat.from(fileExtension: ext)
        }

        let sampleRate = item.sampleRate > 0 ? item.sampleRate : 44_100
        let bitrate = max(0, item.bitrateKbps)
        let isLossless = format.isLossless || kindLower.contains("lossless") || kindLower.contains("wav") || kindLower.contains("aiff")
        let bitDepth = inferBitDepth(
            format: format,
            kindLower: kindLower,
            bitrateKbps: bitrate,
            sampleRate: sampleRate,
            isLossless: isLossless
        )

        let artists = item.artist.isEmpty ? [] : splitMultiValues(item.artist)
        let albumArtists = item.albumArtist.isEmpty ? [] : splitMultiValues(item.albumArtist)
        let genres = item.genre.isEmpty ? [] : splitMultiValues(item.genre)
        let composers = item.composer.isEmpty ? [] : splitMultiValues(item.composer)
        let rating = item.isRatingComputed ? 0 : max(0, min(100, item.rating))

        return Track(
            sourceID: sourceID,
            filePath: filePath,
            fileSize: max(0, item.fileSize),
            dateAdded: item.addedDate ?? Date(),
            dateModified: item.modifiedDate ?? Date(),
            format: format,
            codecName: format.displayName,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: 2,
            bitrateKbps: bitrate,
            durationSeconds: Double(max(0, item.totalTimeMs)) / 1000.0,
            isLossless: isLossless,
            isHiRes: isLossless && (sampleRate > 48_000 || bitDepth > 16),
            title: item.title,
            artists: artists,
            album: item.album,
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: item.trackNumber,
            trackTotal: item.trackCount,
            discNumber: item.discNumber,
            discTotal: item.discCount,
            year: item.year,
            comment: item.comments,
            grouping: item.grouping,
            bpm: item.bpm,
            isCompilation: item.isCompilation,
            isGapless: item.isGapless,
            sortTitle: item.sortTitle,
            sortArtist: item.sortArtist,
            sortAlbum: item.sortAlbum,
            sortAlbumArtist: item.sortAlbumArtist,
            sortComposer: item.sortComposer,
            composers: composers,
            work: item.work,
            movement: item.movementName,
            movementNumber: item.movementNumber,
            movementTotal: item.movementCount,
            rating: rating,
            playCount: max(0, item.playCount),
            skipCount: max(0, item.skipCount),
            lastPlayed: item.lastPlayedDate,
            isLoved: isLoved
        )
    }

    private static func inferBitDepth(
        format: AudioFormat,
        kindLower: String,
        bitrateKbps: Int,
        sampleRate: Int,
        isLossless: Bool
    ) -> Int {
        if kindLower.contains("32-bit") || kindLower.contains("32 bit") { return 32 }
        if kindLower.contains("24-bit") || kindLower.contains("24 bit") { return 24 }
        guard isLossless else { return 16 }

        if (format == .wav || format == .aiff), bitrateKbps > 0, sampleRate > 0 {
            let estimated = (Double(bitrateKbps) * 1000.0) / (Double(sampleRate) * 2)
            if estimated >= 28.0 { return 32 }
            if estimated >= 20.0 { return 24 }
            if estimated <= 10.0 { return 8 }
            return 16
        }

        if (format == .alac || format == .flac || kindLower.contains("lossless")), bitrateKbps > 1500 {
            return 24
        }
        return 16
    }

    private static func splitMultiValues(_ raw: String) -> [String] {
        if raw.contains("\0") {
            return raw.split(separator: "\0").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if raw.contains(";") {
            return raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    private static func normalizePath(_ rawPath: String, remappings: [(from: String, to: String)]) -> String {
        var path = rawPath.precomposedStringWithCanonicalMapping
        for mapping in remappings where !mapping.from.isEmpty {
            let normFrom = mapping.from.precomposedStringWithCanonicalMapping
            if path.hasPrefix(normFrom) {
                let normTo = mapping.to.precomposedStringWithCanonicalMapping
                path = normTo + String(path.dropFirst(normFrom.count))
                break
            }
        }
        return path
    }

    /// Computes the deepest common parent directory across a set of local audio file paths.
    public static func computeCommonParentFolder(for filePaths: [String], fallback: URL? = nil) -> URL? {
        guard !filePaths.isEmpty else { return fallback }
        var commonComponents = URL(fileURLWithPath: filePaths[0]).deletingLastPathComponent().pathComponents
        for path in filePaths.dropFirst() {
            let comps = URL(fileURLWithPath: path).deletingLastPathComponent().pathComponents
            var matchCount = 0
            let limit = min(commonComponents.count, comps.count)
            while matchCount < limit && commonComponents[matchCount] == comps[matchCount] {
                matchCount += 1
            }
            commonComponents = Array(commonComponents.prefix(matchCount))
            if commonComponents.count <= 1 {
                break
            }
        }
        guard commonComponents.count > 1 else {
            return fallback
        }
        return NSURL.fileURL(withPathComponents: commonComponents)
    }
}
#endif
