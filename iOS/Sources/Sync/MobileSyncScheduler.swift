import Foundation
import SonoKeepCore
import SonoKeepSync

// MARK: - Priority Ordering Models

/// Priority tier assigned to each missing track so songs the user is most likely to play arrive first.
public enum MobileSyncPriorityTier: Int, Comparable, Sendable, Hashable {
    case selectedOrQueued = 0
    case lovedAndMostPlayed = 1
    case recentlyAdded = 2
    case albumOrder = 3

    public static func < (lhs: MobileSyncPriorityTier, rhs: MobileSyncPriorityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Planned transfer item produced by `MobileSyncScheduler.buildPlan(...)`.
public struct MobileSyncPlannedTrack: Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public let track: Track
    public let contentSHA256: String
    public let tier: MobileSyncPriorityTier
    public let requiresAudioDownload: Bool
    public let reusedLocalFilePath: String?

    public init(
        track: Track,
        contentSHA256: String,
        tier: MobileSyncPriorityTier,
        requiresAudioDownload: Bool,
        reusedLocalFilePath: String? = nil
    ) {
        self.track = track
        self.contentSHA256 = contentSHA256
        self.tier = tier
        self.requiresAudioDownload = requiresAudioDownload
        self.reusedLocalFilePath = reusedLocalFilePath
    }
}

/// Complete prioritized transfer plan including deduplicated audio items and deduplicated album artwork hashes.
public struct MobileSyncTransferPlan: Sendable, Hashable {
    public let tracks: [MobileSyncPlannedTrack]
    public let uniqueArtworkHashes: [String]
    public let skippedUnsupportedTracks: [Track]
    public let missingHashTracks: [Track]

    public var audioDownloadsCount: Int {
        tracks.filter(\.requiresAudioDownload).count
    }

    public init(
        tracks: [MobileSyncPlannedTrack],
        uniqueArtworkHashes: [String],
        skippedUnsupportedTracks: [Track] = [],
        missingHashTracks: [Track] = []
    ) {
        self.tracks = tracks
        self.uniqueArtworkHashes = uniqueArtworkHashes
        self.skippedUnsupportedTracks = skippedUnsupportedTracks
        self.missingHashTracks = missingHashTracks
    }
}

/// Progress snapshot emitted continuously during prioritized sync transfers.
public struct MobileSyncTransferProgress: Sendable, Equatable {
    public let completedTracks: Int
    public let totalTracks: Int
    public let bytesTransferred: Int64
    public let bytesPerSecond: Double
    public let currentTrackTitle: String?
    public let activeContentSHA256: String?
    public let activePartByteOffset: Int64

    public init(
        completedTracks: Int,
        totalTracks: Int,
        bytesTransferred: Int64,
        bytesPerSecond: Double,
        currentTrackTitle: String?,
        activeContentSHA256: String? = nil,
        activePartByteOffset: Int64 = 0
    ) {
        self.completedTracks = completedTracks
        self.totalTracks = totalTracks
        self.bytesTransferred = bytesTransferred
        self.bytesPerSecond = bytesPerSecond
        self.currentTrackTitle = currentTrackTitle
        self.activeContentSHA256 = activeContentSHA256
        self.activePartByteOffset = activePartByteOffset
    }
}

/// Outcome returned by `MobileSyncScheduler.execute(...)`.
public struct MobileSyncExecutionResult: Sendable, Equatable {
    public let committedTrackIDs: [UUID]
    public let downloadedAudioCount: Int
    public let deduplicatedAudioCount: Int
    public let downloadedArtworkCount: Int
    public let bytesTransferred: Int64
    public let remainingTrackCount: Int
    public let skippedUnsupportedCount: Int
    /// Songs the Mac could not send, for example because the file was moved or cannot be read.
    public let failedTracks: [Track]
    /// Songs left out because they would not fit in the space the user allows for synced music.
    public let tracksOverSpaceLimit: [Track]

    public init(
        committedTrackIDs: [UUID],
        downloadedAudioCount: Int,
        deduplicatedAudioCount: Int,
        downloadedArtworkCount: Int,
        bytesTransferred: Int64,
        remainingTrackCount: Int,
        skippedUnsupportedCount: Int,
        failedTracks: [Track] = [],
        tracksOverSpaceLimit: [Track] = []
    ) {
        self.tracksOverSpaceLimit = tracksOverSpaceLimit
        self.committedTrackIDs = committedTrackIDs
        self.downloadedAudioCount = downloadedAudioCount
        self.deduplicatedAudioCount = deduplicatedAudioCount
        self.downloadedArtworkCount = downloadedArtworkCount
        self.bytesTransferred = bytesTransferred
        self.remainingTrackCount = remainingTrackCount
        self.skippedUnsupportedCount = skippedUnsupportedCount
        self.failedTracks = failedTracks
    }
}

/// Persistent resume checkpoint, written every few seconds during a transfer and whenever it stops early.
public struct MobileSyncCheckpoint: Codable, Sendable, Equatable {
    public let peerID: String
    public let completedTracks: Int
    public let totalTracks: Int
    public let remainingTrackIDs: [UUID]
    public let activeContentSHA256: String?
    public let activePartByteOffset: Int64
    public let savedAt: Date

    public init(
        peerID: String,
        completedTracks: Int,
        totalTracks: Int,
        remainingTrackIDs: [UUID],
        activeContentSHA256: String? = nil,
        activePartByteOffset: Int64 = 0,
        savedAt: Date = Date()
    ) {
        self.peerID = peerID
        self.completedTracks = completedTracks
        self.totalTracks = totalTracks
        self.remainingTrackIDs = remainingTrackIDs
        self.activeContentSHA256 = activeContentSHA256
        self.activePartByteOffset = activePartByteOffset
        self.savedAt = savedAt
    }
}

extension Notification.Name {
    /// The cover with the "hash" in the user info came from the Mac. Songs can have been shown without it until now.
    static let sonoKeepMobileCoverDidArrive = Notification.Name("audio.sonokeep.mobile.coverDidArrive")
}

// MARK: - Priority Play-As-It-Arrives Scheduler

/// Orders missing audio files so the tracks the user is most likely to play arrive first,
/// deduplicates audio by `contentSHA256` and album artwork by `artworkSHA256`, enforces device
/// storage and user `spaceLimitBytes`, verifies SHA-256 on `.skpart` files, and commits each
/// track atomically so playback can begin immediately while the remaining library transfers.
public final class MobileSyncScheduler: Sendable {
    public static let defaultRecentlyAddedWindowDays: TimeInterval = 30 * 24 * 60 * 60
    public static let defaultTransportMode: SyncTransportMode = .tcpPool(lanes: 4)

    public let database: LibraryDatabase
    public let musicDirectoryURL: URL
    public let stagingDirectoryURL: URL
    public let artworkCacheDirectoryURL: URL
    public let transportMode: SyncTransportMode
    public let chunkSize: Int
    public let safetyReserveBytes: Int64
    public let availableBytesProvider: (@Sendable () -> Int64?)?
    public let notificationCenter: NotificationCenter

    public init(
        database: LibraryDatabase,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        stagingDirectoryURL: URL = MobileAppGroup.containerURL.appendingPathComponent("SyncStaging", isDirectory: true),
        artworkCacheDirectoryURL: URL = MobileAppGroup.artworkCacheDirectoryURL,
        transportMode: SyncTransportMode = MobileSyncScheduler.defaultTransportMode,
        chunkSize: Int = SyncWireConstants.defaultChunkSize,
        safetyReserveBytes: Int64 = ResumableFileWriter.defaultSafetyReserveBytes,
        availableBytesProvider: (@Sendable () -> Int64?)? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.database = database
        self.musicDirectoryURL = musicDirectoryURL
        self.stagingDirectoryURL = stagingDirectoryURL
        self.artworkCacheDirectoryURL = artworkCacheDirectoryURL
        self.transportMode = transportMode
        self.chunkSize = max(16 * 1024, min(chunkSize, 4 * 1024 * 1024))
        self.safetyReserveBytes = max(0, safetyReserveBytes)
        self.availableBytesProvider = availableBytesProvider
        self.notificationCenter = notificationCenter
    }

    // MARK: - Pure Priority Ordering

    /// Orders candidate tracks strictly by play-as-it-arrives priority:
    /// 1. Currently selected or queued tracks (in exact queue order)
    /// 2. Loved and Most Played tracks (loved first, then highest play count)
    /// 3. Recently Added tracks (newest albums first, preserving disc/track order inside each album)
    /// 4. Remaining scope ordered by canonical album, disc, and track number
    public static func prioritizeTracks(
        _ tracks: [Track],
        prioritizedTrackIDs: [UUID] = [],
        explicitRecentlyAddedIDs: Set<UUID> = [],
        recentlyAddedWindowSeconds: TimeInterval = defaultRecentlyAddedWindowDays,
        referenceDate: Date = Date()
    ) -> [(track: Track, tier: MobileSyncPriorityTier)] {
        guard !tracks.isEmpty else { return [] }

        var queueIndexByID: [UUID: Int] = [:]
        queueIndexByID.reserveCapacity(prioritizedTrackIDs.count)
        for (idx, id) in prioritizedTrackIDs.enumerated() where queueIndexByID[id] == nil {
            queueIndexByID[id] = idx
        }

        // Precompute canonical album sort keys and newest dateAdded per album so albums stay grouped.
        var albumNewestDateByKey: [String: Date] = [:]
        var albumKeyByTrackID: [UUID: String] = [:]
        var albumArtistByTrackID: [UUID: String] = [:]
        var albumTitleByTrackID: [UUID: String] = [:]
        var albumYearByKey: [String: Int] = [:]

        for track in tracks {
            let key = AlbumGrouper.canonicalAlbumKey(for: track)
            albumKeyByTrackID[track.id] = key
            albumArtistByTrackID[track.id] = AlbumGrouper.resolvedAlbumArtist(for: track)
            albumTitleByTrackID[track.id] = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
            if let existingDate = albumNewestDateByKey[key] {
                if track.dateAdded > existingDate {
                    albumNewestDateByKey[key] = track.dateAdded
                }
            } else {
                albumNewestDateByKey[key] = track.dateAdded
            }
            if let year = track.year, year > 0 {
                if let existingYear = albumYearByKey[key] {
                    albumYearByKey[key] = min(existingYear, year)
                } else {
                    albumYearByKey[key] = year
                }
            }
        }

        let cutoff = referenceDate.addingTimeInterval(-max(0, recentlyAddedWindowSeconds))

        let classified: [(track: Track, tier: MobileSyncPriorityTier)] = tracks.map { track in
            if queueIndexByID[track.id] != nil {
                return (track, .selectedOrQueued)
            }
            if track.isLoved || track.playCount > 0 {
                return (track, .lovedAndMostPlayed)
            }
            if explicitRecentlyAddedIDs.contains(track.id) || track.dateAdded >= cutoff {
                return (track, .recentlyAdded)
            }
            return (track, .albumOrder)
        }

        return classified.sorted { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }

            switch lhs.tier {
            case .selectedOrQueued:
                let i1 = queueIndexByID[lhs.track.id] ?? Int.max
                let i2 = queueIndexByID[rhs.track.id] ?? Int.max
                if i1 != i2 { return i1 < i2 }
                return lhs.track.id.uuidString < rhs.track.id.uuidString

            case .lovedAndMostPlayed:
                if lhs.track.isLoved != rhs.track.isLoved {
                    return lhs.track.isLoved
                }
                if lhs.track.playCount != rhs.track.playCount {
                    return lhs.track.playCount > rhs.track.playCount
                }
                if lhs.track.rating != rhs.track.rating {
                    return lhs.track.rating > rhs.track.rating
                }
                return compareAlbumTrackOrder(
                    lhs.track,
                    rhs.track,
                    albumKeyByTrackID: albumKeyByTrackID,
                    albumArtistByTrackID: albumArtistByTrackID,
                    albumTitleByTrackID: albumTitleByTrackID,
                    albumYearByKey: albumYearByKey
                )

            case .recentlyAdded:
                let k1 = albumKeyByTrackID[lhs.track.id] ?? ""
                let k2 = albumKeyByTrackID[rhs.track.id] ?? ""
                let d1 = albumNewestDateByKey[k1] ?? lhs.track.dateAdded
                let d2 = albumNewestDateByKey[k2] ?? rhs.track.dateAdded
                if k1 != k2 && d1 != d2 {
                    return d1 > d2
                }
                return compareAlbumTrackOrder(
                    lhs.track,
                    rhs.track,
                    albumKeyByTrackID: albumKeyByTrackID,
                    albumArtistByTrackID: albumArtistByTrackID,
                    albumTitleByTrackID: albumTitleByTrackID,
                    albumYearByKey: albumYearByKey
                )

            case .albumOrder:
                return compareAlbumTrackOrder(
                    lhs.track,
                    rhs.track,
                    albumKeyByTrackID: albumKeyByTrackID,
                    albumArtistByTrackID: albumArtistByTrackID,
                    albumTitleByTrackID: albumTitleByTrackID,
                    albumYearByKey: albumYearByKey
                )
            }
        }
    }

    private static func compareAlbumTrackOrder(
        _ lhs: Track,
        _ rhs: Track,
        albumKeyByTrackID: [UUID: String],
        albumArtistByTrackID: [UUID: String],
        albumTitleByTrackID: [UUID: String],
        albumYearByKey: [String: Int]
    ) -> Bool {
        let k1 = albumKeyByTrackID[lhs.id] ?? AlbumGrouper.canonicalAlbumKey(for: lhs)
        let k2 = albumKeyByTrackID[rhs.id] ?? AlbumGrouper.canonicalAlbumKey(for: rhs)
        if k1 != k2 {
            let a1 = albumArtistByTrackID[lhs.id] ?? AlbumGrouper.resolvedAlbumArtist(for: lhs)
            let a2 = albumArtistByTrackID[rhs.id] ?? AlbumGrouper.resolvedAlbumArtist(for: rhs)
            let artistCmp = a1.localizedStandardCompare(a2)
            if artistCmp != .orderedSame { return artistCmp == .orderedAscending }

            let y1 = albumYearByKey[k1] ?? lhs.year ?? Int.max
            let y2 = albumYearByKey[k2] ?? rhs.year ?? Int.max
            if y1 != y2 { return y1 < y2 }

            let t1 = albumTitleByTrackID[lhs.id] ?? lhs.album
            let t2 = albumTitleByTrackID[rhs.id] ?? rhs.album
            let albumCmp = t1.localizedStandardCompare(t2)
            if albumCmp != .orderedSame { return albumCmp == .orderedAscending }

            return k1 < k2
        }

        let disc1 = lhs.discNumber ?? AlbumGrouper.stripDiscSuffix(from: lhs.album).inferredDisc ?? 1
        let disc2 = rhs.discNumber ?? AlbumGrouper.stripDiscSuffix(from: rhs.album).inferredDisc ?? 1
        if disc1 != disc2 { return disc1 < disc2 }

        let num1 = lhs.trackNumber ?? Int.max
        let num2 = rhs.trackNumber ?? Int.max
        if num1 != num2 { return num1 < num2 }

        let titleCmp = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
        if titleCmp != .orderedSame { return titleCmp == .orderedAscending }

        return lhs.id.uuidString < rhs.id.uuidString
    }

    // MARK: - Plan Construction (With SHA-256 Audio & Artwork Deduplication)

    /// Builds a deduplicated, prioritized transfer plan for incoming tracks against the local database.
    /// - Filters out unsupported mobile formats (WMA `.wma`).
    /// - Deduplicates audio by `contentSHA256` against existing local tracks and within the batch.
    /// - Deduplicates album artwork hashes so each unique cover is downloaded at most once per album.
    /// - `updatedTracks` are here already and only their tags changed. Their covers may still be missing.
    public func buildPlan(
        incomingTracks: [Track],
        updatedTracks: [Track] = [],
        preferAAC256: Bool,
        prioritizedTrackIDs: [UUID] = [],
        explicitRecentlyAddedIDs: Set<UUID> = [],
        referenceDate: Date = Date()
    ) async throws -> MobileSyncTransferPlan {
        var supported: [Track] = []
        var unsupported: [Track] = []
        supported.reserveCapacity(incomingTracks.count)

        for track in incomingTracks {
            if SupportedMobileFormats.isSupported(format: track.format) {
                supported.append(track)
            } else {
                unsupported.append(track)
            }
        }

        let ordered = Self.prioritizeTracks(
            supported,
            prioritizedTrackIDs: prioritizedTrackIDs,
            explicitRecentlyAddedIDs: explicitRecentlyAddedIDs,
            referenceDate: referenceDate
        )

        let fm = FileManager.default
        var planned: [MobileSyncPlannedTrack] = []
        planned.reserveCapacity(ordered.count)
        var seenScheduledSHAs: [String: URL] = [:]

        var uniqueArtworkHashes: [String] = []
        var seenArtworkHashes = Set<String>()
        var missingHashTracks: [Track] = []

        for track in ordered.map(\.track) + updatedTracks {
            if let artHash = track.artworkHash, !artHash.isEmpty, seenArtworkHashes.insert(artHash).inserted {
                if try await !database.hasArtwork(hash: artHash) {
                    uniqueArtworkHashes.append(artHash)
                }
            }
        }

        for (track, tier) in ordered {
            let rawSHA = (track.contentSHA256?.isEmpty == false ? track.contentSHA256 : track.fileHash) ?? ""
            guard !rawSHA.isEmpty else {
                missingHashTracks.append(track)
                continue
            }

            // 1. Check if a local file with matching contentSHA256 already exists on disk.
            if let existing = try await database.fetchTrack(contentSHA256: rawSHA),
               !existing.filePath.isEmpty,
               fm.fileExists(atPath: existing.filePath),
               Self.localFileMatchesTranscodePreference(
                    filePath: existing.filePath,
                    sourceTrack: track,
                    preferAAC256: preferAAC256
               ) {
                planned.append(MobileSyncPlannedTrack(
                    track: track,
                    contentSHA256: rawSHA,
                    tier: tier,
                    requiresAudioDownload: false,
                    reusedLocalFilePath: existing.filePath
                ))
                continue
            }

            // 2. Check if the canonical destination URL for this contentSHA256 is already on disk.
            let destURL = destinationURL(for: track, contentSHA256: rawSHA, preferAAC256: preferAAC256)
            if fm.fileExists(atPath: destURL.path) {
                planned.append(MobileSyncPlannedTrack(
                    track: track,
                    contentSHA256: rawSHA,
                    tier: tier,
                    requiresAudioDownload: false,
                    reusedLocalFilePath: destURL.path
                ))
                continue
            }

            // 3. Deduplicate identical contentSHA256 within the same transfer batch.
            if let plannedDest = seenScheduledSHAs[rawSHA] {
                planned.append(MobileSyncPlannedTrack(
                    track: track,
                    contentSHA256: rawSHA,
                    tier: tier,
                    requiresAudioDownload: false,
                    reusedLocalFilePath: plannedDest.path
                ))
                continue
            }

            seenScheduledSHAs[rawSHA] = destURL
            planned.append(MobileSyncPlannedTrack(
                track: track,
                contentSHA256: rawSHA,
                tier: tier,
                requiresAudioDownload: true,
                reusedLocalFilePath: nil
            ))
        }

        return MobileSyncTransferPlan(
            tracks: planned,
            uniqueArtworkHashes: uniqueArtworkHashes,
            skippedUnsupportedTracks: unsupported,
            missingHashTracks: missingHashTracks
        )
    }

    // MARK: - Plan Execution (Play-As-It-Arrives + Resume + Storage Protection)

    /// Executes a prioritized transfer plan against an authenticated `SyncClientSession`.
    /// - Downloads each unique missing album artwork once before audio tracks start so artwork appears immediately.
    /// - Downloads each audio track via `SyncParallelTCPPool` into `.skpart` with byte-exact resume and full SHA-256 verification.
    /// - Commits every track atomically to `musicDirectoryURL` + `LibraryDatabase` and posts `.sonoKeepMobileLibraryDidChange`
    ///   immediately so track #1 is playable while tracks #2...N keep transferring.
    public func execute(
        plan: MobileSyncTransferPlan,
        session: SyncClientSession,
        peerID: String,
        scope: SyncScopeConfiguration,
        wasDeletedHere: (@Sendable (UUID) async -> Bool)? = nil,
        playerTakesFile: (@Sendable (Track) async -> Bool)? = nil,
        onProgress: (@Sendable (MobileSyncTransferProgress) async -> Void)? = nil,
        onTrackCommitted: (@Sendable (Track, Int, Int) async -> Void)? = nil,
        onCheckpoint: (@Sendable (MobileSyncCheckpoint) async -> Void)? = nil
    ) async throws -> MobileSyncExecutionResult {
        try FileManager.default.createDirectory(at: musicDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artworkCacheDirectoryURL, withIntermediateDirectories: true)

        // 1. Pull deduplicated album artwork once per unique artworkSHA256.
        var downloadedArtworkCount = 0
        for artSHA in plan.uniqueArtworkHashes {
            try Task.checkCancellation()
            if try await database.fetchArtwork(hash: artSHA) != nil {
                continue
            }
            do {
                let artResp = try await session.fetchArtwork(sha256: artSHA)
                try await database.saveArtwork(
                    hash: artResp.meta.artworkSHA256,
                    mimeType: artResp.meta.mimeType,
                    width: artResp.meta.width,
                    height: artResp.meta.height,
                    data: artResp.imageData
                )
                downloadedArtworkCount += 1
                notificationCenter.post(name: .sonoKeepMobileCoverDidArrive, object: nil, userInfo: ["hash": artSHA])
            } catch where Self.concernsOneFileOnly(error) && !Task.isCancelled {
                // A missing or unreadable cover must not keep the music from arriving.
                continue
            }
        }

        // 2. Transfer and commit tracks in strict priority order.
        let totalTracks = plan.tracks.count
        var committedIDs: [UUID] = []
        committedIDs.reserveCapacity(totalTracks)
        var downloadedAudioCount = 0
        var deduplicatedAudioCount = 0
        var totalBytesTransferred: Int64 = 0
        let transferStartTime = CFAbsoluteTimeGetCurrent()
        let laneCount = transportMode.clampedLaneCount

        // O(1) incremental byte tracking across Music/ + SyncStaging/ when a space limit is configured,
        // avoiding an O(N^2) full directory walk on every track.
        let hasSpaceLimit = (scope.spaceLimitBytes ?? 0) > 0
        var trackedUsedBytes: Int64 = hasSpaceLimit
            ? (Self.directorySizeBytes(at: musicDirectoryURL) + Self.directorySizeBytes(at: stagingDirectoryURL))
            : 0

        // The checkpoint lists every song that is left, so writing it after each song would write gigabytes for a big
        // library. A few seconds of progress is enough, and stopping early always saves the exact position.
        var lastCheckpointTime = -Double.infinity
        func saveCheckpoint(completed: Int, activeSHA: String? = nil, offset: Int64 = 0, stopping: Bool = false) async {
            guard let onCheckpoint else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard stopping || now - lastCheckpointTime >= Self.checkpointIntervalSeconds else { return }
            lastCheckpointTime = now
            await onCheckpoint(MobileSyncCheckpoint(
                peerID: peerID,
                completedTracks: completed,
                totalTracks: totalTracks,
                remainingTrackIDs: plan.tracks.dropFirst(completed).map(\.id),
                activeContentSHA256: activeSHA,
                activePartByteOffset: offset
            ))
        }

        /// Clean up the file a sync brought earlier, once its song has moved to another one and no other row uses it. Nothing
        /// else would ever delete it. A file that has not come from a sync has another name.
        func removeSupersededFile(of previous: Track?, replacedBy song: Track) async {
            guard let previous, previous.filePath != song.filePath else { return }
            // The player and its queue learn the new file first. While it still uses the old one, that stays.
            if await playerTakesFile?(song) == false { return }
            guard let hash = previous.contentSHA256, !hash.isEmpty else { return }
            let priorPath = previous.filePath, priorFile = URL(fileURLWithPath: priorPath)
            let isSmallerCopy = priorPath.hasSuffix("-aac256.m4a")
            guard isSmallerCopy || (priorFile.deletingPathExtension().lastPathComponent == Self.sanitizeHashToken(hash)
                    && priorFile.deletingLastPathComponent().standardizedFileURL.path == musicDirectoryURL.standardizedFileURL.path)
            else { return }
            do {
                guard try await database.fetchTrack(filePath: priorPath) == nil else { return }
                // Two Macs can have different files for one song, and each brings its own again.
                if !isSmallerCopy, try await database.fetchSyncPeers().count > 1 { return }
            } catch { return }
            // The lists learn the new place when the library is read again, which waits until the app is in front.
            if !isSmallerCopy, await MainActor.run(body: { MobileBackgroundWork.isInBackground() }) { return }
            let oldSize = (try? FileManager.default.attributesOfItem(atPath: priorPath)[.size] as? NSNumber)?.int64Value ?? 0
            if (try? FileManager.default.removeItem(atPath: priorPath)) != nil, hasSpaceLimit {
                trackedUsedBytes = max(0, trackedUsedBytes - oldSize)
            }
        }

        var failedTracks: [Track] = []
        var tracksOverSpaceLimit: [Track] = []
        var failuresInARow = 0
        var failedHashes = Set<String>()

        for (index, item) in plan.tracks.enumerated() {
            if Task.isCancelled {
                await saveCheckpoint(completed: index, stopping: true)
                throw CancellationError()
            }

            let completedBefore = index
            let existingLocalTrack = try? await database.fetchTrack(id: item.track.id)
            // The list was made when the sync began. A song deleted since then must not come back with its new file.
            if existingLocalTrack == nil, await wasDeletedHere?(item.track.id) == true { continue }

            // Case A: Audio bytes already exist locally (tag-only update or duplicate contentSHA256).
            if !item.requiresAudioDownload, let existingPath = item.reusedLocalFilePath,
               FileManager.default.fileExists(atPath: existingPath) {
                let wasHere = existingLocalTrack != nil
                let saved = try await database.saveSyncedSong(item.track.id, wasHere: wasHere, from: peerID) { current in
                    makeCommittedLocalTrack(
                        from: item.track,
                        existingLocalTrack: current,
                        contentSHA256: item.contentSHA256,
                        localFileURL: URL(fileURLWithPath: existingPath),
                        isTranscodedAAC256: existingPath.hasSuffix("-aac256.m4a")
                    )
                }
                guard let committedTrack = saved else { continue }
                // Songs with the same audio share the copy, so it goes with the last one.
                await removeSupersededFile(of: existingLocalTrack, replacedBy: committedTrack)
                committedIDs.append(committedTrack.id)
                deduplicatedAudioCount += 1

                let completedNow = index + 1
                await notifyLibraryDidChange(trackID: committedTrack.id)
                await onTrackCommitted?(committedTrack, completedNow, totalTracks)

                let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - transferStartTime)
                await onProgress?(MobileSyncTransferProgress(
                    completedTracks: completedNow,
                    totalTracks: totalTracks,
                    bytesTransferred: totalBytesTransferred,
                    bytesPerSecond: Double(totalBytesTransferred) / elapsed,
                    currentTrackTitle: committedTrack.displayTitle,
                    activeContentSHA256: nil,
                    activePartByteOffset: 0
                ))
                await saveCheckpoint(completed: completedNow)
                continue
            }

            // The songs of a CUE sheet share one file. When the Mac could not send it, asking again for each of them
            // would count as that many failures in a row and end the sync, every time, before the rest arrives.
            if failedHashes.contains(item.contentSHA256) {
                failedTracks.append(item.track)
                continue
            }

            // Case B: Download audio file into `.skpart`, verify SHA-256, and commit atomically.
            let preferAAC = scope.saveSpaceTranscodeAAC256 && item.track.format.isEligibleForAAC256SyncTranscode
            let destURL = destinationURL(
                for: item.track,
                contentSHA256: item.contentSHA256,
                preferAAC256: preferAAC
            )
            let initialPartOffset = partialFileByteOffset(
                forContentSHA256: item.contentSHA256,
                preferAAC256: preferAAC
            )
            let priorDestSize: Int64 = hasSpaceLimit
                ? ((try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
                : 0

            // Emit initial progress for this track before chunk transfer begins.
            do {
                let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - transferStartTime)
                await onProgress?(MobileSyncTransferProgress(
                    completedTracks: completedBefore,
                    totalTracks: totalTracks,
                    bytesTransferred: totalBytesTransferred,
                    bytesPerSecond: Double(totalBytesTransferred) / elapsed,
                    currentTrackTitle: item.track.displayTitle,
                    activeContentSHA256: item.contentSHA256,
                    activePartByteOffset: initialPartOffset
                ))
            }

            let storageGuard = computeEffectiveStorageGuard(
                spaceLimitBytes: scope.spaceLimitBytes,
                trackedUsedBytes: trackedUsedBytes
            )
            // The user's own limit is no reason to stop: smaller songs may still fit, and the rest of the sync matters too.
            let songBytes = MobileSyncManager.estimateScopedTransferBytes(for: item.track, saveSpaceAAC256: preferAAC)
            if let budget = storageGuard.remainingUserBudget, songBytes > budget + initialPartOffset {
                tracksOverSpaceLimit.append(item.track)
                continue
            }
            let progressState = TransferByteAccumulator(
                baseTransferred: totalBytesTransferred,
                initialOffset: initialPartOffset
            )
            let trackTitle = item.track.displayTitle
            let itemSHA = item.contentSHA256
            let progressBridge = onProgress

            do {
                let committedURL = try await session.downloadFile(
                    contentSHA256: item.contentSHA256,
                    preferAAC256: preferAAC,
                    stagingDirectory: stagingDirectoryURL,
                    destinationURL: destURL,
                    dataLaneCount: laneCount,
                    chunkSize: chunkSize,
                    safetyReserveBytes: storageGuard.safetyReserveBytes,
                    availableBytesProvider: storageGuard.availableBytesProvider,
                    progress: { writtenOffset, _ in
                        let totalNow = progressState.recordOffset(writtenOffset)
                        let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - transferStartTime)
                        let bps = Double(totalNow) / elapsed
                        if let progressBridge {
                            let snap = MobileSyncTransferProgress(
                                completedTracks: completedBefore,
                                totalTracks: totalTracks,
                                bytesTransferred: totalNow,
                                bytesPerSecond: bps,
                                currentTrackTitle: trackTitle,
                                activeContentSHA256: itemSHA,
                                activePartByteOffset: writtenOffset
                            )
                            Task { await progressBridge(snap) }
                        }
                    }
                )

                totalBytesTransferred = progressState.currentTotalTransferred()
                if hasSpaceLimit {
                    let committedSize = (try? FileManager.default.attributesOfItem(atPath: committedURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                    trackedUsedBytes = max(0, trackedUsedBytes + committedSize - priorDestSize - initialPartOffset)
                }

                // The download can take minutes, so use the row as it is now.
                let rowNow = try? await database.fetchTrack(id: item.track.id)
                var saved: Track?
                var wasDeleted = false
                if rowNow == nil { wasDeleted = await wasDeletedHere?(item.track.id) ?? false }
                if !wasDeleted {
                    // Commit immediately to SQLite and post library change notification so playback works right away.
                    let wasHere = rowNow != nil
                    saved = try await database.saveSyncedSong(item.track.id, wasHere: wasHere, from: peerID) { current in
                        makeCommittedLocalTrack(
                            from: item.track,
                            existingLocalTrack: current ?? existingLocalTrack,
                            contentSHA256: item.contentSHA256,
                            localFileURL: committedURL,
                            isTranscodedAAC256: preferAAC
                        )
                    }
                }
                guard let committedTrack = saved else {
                    if (try? await database.fetchTrack(filePath: committedURL.path)) == nil {
                        let size = (try? FileManager.default.attributesOfItem(atPath: committedURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                        // Counted above, but it takes no space any more.
                        if (try? FileManager.default.removeItem(at: committedURL)) != nil, hasSpaceLimit {
                            trackedUsedBytes = max(0, trackedUsedBytes - size)
                        }
                    }
                    continue
                }

                await removeSupersededFile(of: existingLocalTrack, replacedBy: committedTrack)

                committedIDs.append(committedTrack.id)
                downloadedAudioCount += 1
                failuresInARow = 0

                let completedNow = index + 1
                await notifyLibraryDidChange(trackID: committedTrack.id)
                await onTrackCommitted?(committedTrack, completedNow, totalTracks)

                let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - transferStartTime)
                await onProgress?(MobileSyncTransferProgress(
                    completedTracks: completedNow,
                    totalTracks: totalTracks,
                    bytesTransferred: totalBytesTransferred,
                    bytesPerSecond: Double(totalBytesTransferred) / elapsed,
                    currentTrackTitle: committedTrack.displayTitle,
                    activeContentSHA256: nil,
                    activePartByteOffset: 0
                ))
                await saveCheckpoint(completed: completedNow)
            } catch {
                // Save exact `.skpart` byte offset checkpoint before propagating cancellation or storageFull.
                let latestOffset = partialFileByteOffset(
                    forContentSHA256: item.contentSHA256,
                    preferAAC256: preferAAC
                )
                if hasSpaceLimit {
                    trackedUsedBytes = max(0, trackedUsedBytes + latestOffset - initialPartOffset)
                }

                if storageGuard.remainingUserBudget != nil, case SyncTransferError.storageFull = error {
                    tracksOverSpaceLimit.append(item.track)
                    continue
                }

                // One song the Mac cannot send must not keep every other song from arriving. Many in a row mean that
                // something bigger is wrong, such as a disconnected music drive, so stop and say so.
                if Self.concernsOneFileOnly(error), !Task.isCancelled, failuresInARow + 1 < Self.maxFailuresInARow {
                    failuresInARow += 1
                    failedHashes.insert(item.contentSHA256)
                    failedTracks.append(item.track)
                    continue
                }

                await saveCheckpoint(
                    completed: completedBefore, activeSHA: item.contentSHA256, offset: latestOffset, stopping: true
                )
                if case SyncTransferError.storageFull(let required, let available, let shortfall) = error {
                    // Room for this one song would only bring the same message again with the next one.
                    let rest = plan.tracks.dropFirst(index + 1).lazy.filter(\.requiresAudioDownload).reduce(Int64(0)) {
                        $0 + MobileSyncManager.estimateScopedTransferBytes(
                            for: $1.track, saveSpaceAAC256: scope.saveSpaceTranscodeAAC256
                        )
                    }
                    guard rest > 0 else { throw error }
                    try? await session.sendStorageFull(SyncStorageFullMessage(
                        requiredBytes: required + rest, availableBytes: available, pausedContentSHA256: item.contentSHA256
                    ))
                    throw SyncTransferError.storageFull(
                        requiredBytes: required + rest, availableBytes: available, shortfallBytes: shortfall + rest
                    )
                }
                throw error
            }
        }

        return MobileSyncExecutionResult(
            committedTrackIDs: committedIDs,
            downloadedAudioCount: downloadedAudioCount,
            deduplicatedAudioCount: deduplicatedAudioCount,
            downloadedArtworkCount: downloadedArtworkCount,
            bytesTransferred: totalBytesTransferred,
            remainingTrackCount: max(0, totalTracks - committedIDs.count),
            skippedUnsupportedCount: plan.skippedUnsupportedTracks.count,
            failedTracks: failedTracks,
            tracksOverSpaceLimit: tracksOverSpaceLimit
        )
    }

    private static let checkpointIntervalSeconds = 5.0
    static let maxFailuresInARow = 20

    /// True when the connection is fine and only the requested file is the problem.
    static func concernsOneFileOnly(_ error: any Error) -> Bool {
        guard let error = error as? SyncTransferError else { return false }
        switch error {
        case .fileNotFound, .invalidOffset, .chunkChecksumMismatch, .finalChecksumMismatch, .maxRetriesExceeded:
            return true
        case .remoteError(let message):
            switch message.code {
            case .fileNotFound, .artworkNotFound, .checksumMismatch, .unsupportedFormat, .internalError:
                return true
            case .protocolViolation, .unauthorized, .pairingExpired, .pairingInvalidCode, .pairingLockedOut,
                 .pairingAlreadyUsed, .storageFull, .stopped:
                return false
            }
        case .storageFull, .connectionClosed, .connectionFailed, .unexpectedResponse:
            return false
        }
    }

    // MARK: - Paths, Partial Offsets & Storage Checks

    public func destinationURL(for track: Track, contentSHA256: String, preferAAC256: Bool) -> URL {
        let sanitized = Self.sanitizeHashToken(contentSHA256)
        if preferAAC256 && track.format.isEligibleForAAC256SyncTranscode {
            return musicDirectoryURL.appendingPathComponent("\(sanitized)-aac256.m4a")
        }
        let ext = track.format.defaultFileExtension
        return musicDirectoryURL.appendingPathComponent("\(sanitized).\(ext)")
    }

    public func partFileURL(forContentSHA256 sha: String, preferAAC256: Bool = false) -> URL {
        let sanitized = Self.sanitizeHashToken(sha)
        let suffix = preferAAC256 ? "-aac256.skpart" : ".skpart"
        return stagingDirectoryURL.appendingPathComponent("\(sanitized)\(suffix)")
    }

    public func partialFileByteOffset(forContentSHA256 sha: String, preferAAC256: Bool = false) -> Int64 {
        let url = partFileURL(forContentSHA256: sha, preferAAC256: preferAAC256)
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return max(0, size.int64Value)
    }

    public func currentVolumeAvailableBytes() -> Int64? {
        if let provider = availableBytesProvider {
            return provider()
        }
        return Self.systemVolumeAvailableBytes(at: musicDirectoryURL)
    }

    internal static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    public static func systemVolumeAvailableBytes(at directoryURL: URL) -> Int64? {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let values = try? directoryURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        return resolveAvailableVolumeBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity.map(Int64.init)
        )
    }

    public static func directorySizeBytes(at directoryURL: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true,
                  let size = vals.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    // MARK: - Private Helpers

    private struct StorageGuardConfig {
        let safetyReserveBytes: Int64
        let availableBytesProvider: @Sendable () -> Int64?
        /// What is left of the user's space limit, when that is tighter than the free space on the device.
        var remainingUserBudget: Int64? = nil
    }

    private func computeEffectiveStorageGuard(
        spaceLimitBytes: Int64?,
        trackedUsedBytes: Int64
    ) -> StorageGuardConfig {
        let volumeProvider: @Sendable () -> Int64? = { [availableBytesProvider, musicDirectoryURL] in
            if let provider = availableBytesProvider {
                return provider()
            }
            return Self.systemVolumeAvailableBytes(at: musicDirectoryURL)
        }

        guard let limit = spaceLimitBytes, limit > 0 else {
            return StorageGuardConfig(
                safetyReserveBytes: safetyReserveBytes,
                availableBytesProvider: volumeProvider
            )
        }

        let remainingBudget = max(0, limit - trackedUsedBytes)
        let volumeAvailable = volumeProvider()
        let volumeUsable = volumeAvailable.map { $0 - safetyReserveBytes } ?? Int64.max

        if remainingBudget <= volumeUsable {
            // User's configured space limit is tighter than physical device free space.
            return StorageGuardConfig(
                safetyReserveBytes: 0,
                availableBytesProvider: { remainingBudget },
                remainingUserBudget: remainingBudget
            )
        }

        return StorageGuardConfig(
            safetyReserveBytes: safetyReserveBytes,
            availableBytesProvider: volumeProvider
        )
    }

    private func makeCommittedLocalTrack(
        from remoteTrack: Track,
        existingLocalTrack: Track?,
        contentSHA256: String,
        localFileURL: URL,
        isTranscodedAAC256: Bool
    ) -> Track {
        var local = remoteTrack
        // The database refuses a song in a music folder it does not know, and the Mac's are not known here.
        local.sourceID = existingLocalTrack?.sourceID
        local.filePath = localFileURL.path
        local.isOffline = false
        local.contentSHA256 = contentSHA256
        if let attrs = try? FileManager.default.attributesOfItem(atPath: localFileURL.path),
           let size = attrs[.size] as? NSNumber {
            local.fileSize = size.int64Value
        }
        if isTranscodedAAC256 && remoteTrack.format.isEligibleForAAC256SyncTranscode {
            local.format = .aac
            local.codecName = "AAC"
            local.isLossless = false
            local.isHiRes = false
            local.bitrateKbps = 256
        }
        if let existing = existingLocalTrack {
            Self.keepNewerPhoneEdits(from: existing, in: &local)
            let plays = SyncMergeEngine.playCounts(ofArrived: remoteTrack, onto: existing)
            local.playCount = plays.count
            local.playCountSyncedBaseline = plays.baseline
        } else {
            local.playCountSyncedBaseline = local.playCount
            // The marks are of edits on the Mac. With them, the first edit here would send the Mac's own old values back as new ones.
            local.hasLegacyMetadataGuard = SyncMergeEngine.isClearedByHand(remoteTrack)
            local.userEditedFields = []
        }
        return local
    }

    /// A rating, a love or a tag edit made on the phone after the transfer was planned must survive it.
    static func keepNewerPhoneEdits(from existing: Track, in incoming: inout Track) {
        func isNewer(_ mine: Date?, than theirs: Date?) -> Bool {
            guard let mine else { return false }
            // The time of the same edit comes back from the Mac without its last digits. It is not a newer one then.
            return mine.timeIntervalSince(theirs ?? .distantPast) > 0.000_5
        }
        if isNewer(existing.ratingUpdatedAt, than: incoming.ratingUpdatedAt) {
            incoming.rating = existing.rating
            incoming.ratingUpdatedAt = existing.ratingUpdatedAt
        }
        if isNewer(existing.lovedUpdatedAt, than: incoming.lovedUpdatedAt) {
            incoming.isLoved = existing.isLoved
            incoming.lovedUpdatedAt = existing.lovedUpdatedAt
        }
        if !existing.userEditedFields.isEmpty, isNewer(existing.tagsUpdatedAt, than: incoming.tagsUpdatedAt) {
            incoming.copyUserEdits(from: existing)
            incoming.userEditedFields.formUnion(existing.userEditedFields)
            if let existingAt = existing.tagsUpdatedAt {
                incoming.tagsUpdatedAt = max(existingAt, incoming.tagsUpdatedAt ?? existingAt)
            }
        }
        if let played = existing.lastPlayed {
            incoming.lastPlayed = max(played, incoming.lastPlayed ?? .distantPast)
        }
        incoming.skipCount = max(existing.skipCount, incoming.skipCount)
        incoming.resumePositionSeconds = existing.resumePositionSeconds
        incoming.isSkippedInAutomation = existing.isSkippedInAutomation
    }

    public static func localFileMatchesTranscodePreference(
        filePath: String,
        sourceTrack: Track,
        preferAAC256: Bool
    ) -> Bool {
        let isLocalTranscoded = filePath.hasSuffix("-aac256.m4a")
        if preferAAC256 {
            return !isLocalTranscoded || sourceTrack.format.isEligibleForAAC256SyncTranscode
        }
        if sourceTrack.format.isLossless && isLocalTranscoded {
            return false
        }
        return true
    }

    private func notifyLibraryDidChange(trackID: UUID) async {
        let nc = notificationCenter
        await MainActor.run {
            nc.post(
                name: .sonoKeepMobileLibraryDidChange,
                object: nil,
                userInfo: ["trackID": trackID]
            )
        }
    }

    private static func sanitizeHashToken(_ raw: String) -> String {
        let filtered = raw.filter { $0.isHexDigit || $0 == "-" || $0 == "_" }
        return filtered.isEmpty ? UUID().uuidString : filtered
    }
}

/// Reading a song, merging it and saving it in one step on the database. In between, a heart, a rating or a play could
/// arrive and be overwritten, and a song deleted at that moment would come back without its file.
extension LibraryDatabase {
    /// - Parameters:
    ///   - songs: The songs with the changes of the Mac. One that was deleted on this device since then is left out.
    ///   - playsWhenRead: The plays each song had when the changes were merged into it.
    func savePulledSongs(_ songs: [UUID: Track], playsWhenRead: [UUID: Int], from peerID: String) throws {
        let merged = try fetchTracks(ids: Array(songs.keys)).compactMap { current -> Track? in
            guard var incoming = songs[current.id] else { return nil }
            MobileSyncScheduler.keepNewerPhoneEdits(from: current, in: &incoming)
            if let before = playsWhenRead[current.id] { incoming.playCount += max(0, current.playCount - before) }
            return incoming
        }
        try upsertTracks(merged, originDeviceID: peerID)
    }

    /// Returns nil, and saves nothing, when the song was in the library a moment ago (`wasHere`) and is gone now.
    func saveSyncedSong(
        _ id: UUID, wasHere: Bool, from peerID: String, _ merge: @Sendable (Track?) -> Track
    ) throws -> Track? {
        let current = try fetchTrack(id: id)
        if current == nil, wasHere { return nil }
        let song = merge(current)
        try upsertTrack(song, originDeviceID: peerID)
        return song
    }
}

private final class TransferByteAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let baseTransferred: Int64
    private let initialOffset: Int64
    private var maxOffset: Int64

    init(baseTransferred: Int64, initialOffset: Int64) {
        self.baseTransferred = baseTransferred
        self.initialOffset = initialOffset
        self.maxOffset = initialOffset
    }

    func recordOffset(_ offset: Int64) -> Int64 {
        lock.withLock {
            if offset > maxOffset {
                maxOffset = offset
            }
            return baseTransferred + max(0, maxOffset - initialOffset)
        }
    }

    func currentTotalTransferred() -> Int64 {
        lock.withLock {
            baseTransferred + max(0, maxOffset - initialOffset)
        }
    }
}
