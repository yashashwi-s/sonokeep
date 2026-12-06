import Foundation
import SonoKeepCore

public enum TagBackupMode: String, Codable, CaseIterable, Sendable, Hashable {
    case tagRegionOnly
    case fullFile
    case none
}

public struct RestoreTransactionResult: Sendable {
    public var restoredTracks: [Track]
    public var errors: [String]

    public init(restoredTracks: [Track] = [], errors: [String] = []) {
        self.restoredTracks = restoredTracks
        self.errors = errors
    }
}

internal struct TagRegionBackupPayload: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case flacHeader
        case mp3LeadingTrailing
        case mp4Udta
        case wavTagChunks
        case aiffTagChunks
        case dsfTrailingID3
        case apeTrailing
        case oggHeaderPages
    }

    var version: Int
    var kind: Kind
    var leadingBytes: Data
    var trailingBytes: Data
    var hadUdta: Bool
    var nextAudioSequence: UInt32

    init(
        version: Int = 1,
        kind: Kind,
        leadingBytes: Data = Data(),
        trailingBytes: Data = Data(),
        hadUdta: Bool = false,
        nextAudioSequence: UInt32 = 0
    ) {
        self.version = version
        self.kind = kind
        self.leadingBytes = leadingBytes
        self.trailingBytes = trailingBytes
        self.hadUdta = hadUdta
        self.nextAudioSequence = nextAudioSequence
    }
}

public final class SafeTagWriter: Sendable {
    private static let tagRegionMagic = Data("SKTB".utf8)

    public let snapshotDirectory: URL
    public let backupMode: TagBackupMode
    public var backupRawFiles: Bool { backupMode == .fullFile }

    public init(
        snapshotDirectory: URL? = nil,
        backupMode: TagBackupMode = .tagRegionOnly
    ) {
        if let snapshotDirectory {
            self.snapshotDirectory = snapshotDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.snapshotDirectory = appSupport
                .appendingPathComponent("SonoKeep", isDirectory: true)
                .appendingPathComponent("TagSnapshots", isDirectory: true)
        }
        self.backupMode = backupMode
    }

    /// Legacy compatibility initializer mapping `backupRawFiles: false` to compact `.tagRegionOnly` snapshots.
    public convenience init(
        snapshotDirectory: URL? = nil,
        backupRawFiles: Bool
    ) {
        self.init(
            snapshotDirectory: snapshotDirectory,
            backupMode: backupRawFiles ? .fullFile : .tagRegionOnly
        )
    }

    /// Writes updated tags (and optionally updated artworks) atomically to disk, capturing a rollback `TagSnapshot`.
    /// When `artworks` is `nil`, existing embedded artwork in the file is preserved untouched.
    @discardableResult
    public func writeTrack(
        _ track: Track,
        artworks: [EmbeddedArtwork]? = nil,
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID = UUID(),
        id3Version: ID3Version? = nil
    ) throws -> TagSnapshot {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Refused to write tags for '\(track.displayTitle)' (\(operationName))")
        }

        // CUE sub-tracks share a single backing audio file on disk; never overwrite the shared file's tags.
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            throw SonoKeepError.readOnlyPolicyViolation("CUE sub-tracks share one audio file on disk; edits for '\(track.displayTitle)' must remain library-only.")
        }

        let url = URL(fileURLWithPath: track.filePath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        // Read pre-edit state and existing artworks
        let (previousTrack, existingArtworks) = try MetadataIO.readTrack(at: url, sourceID: track.sourceID)
        var preservedPrevious = previousTrack
        preservedPrevious.id = track.id
        let track = Self.reconcilingReleaseDateWithEditedYear(track, previous: previousTrack)

        let snapshotID = UUID()
        var backupPath: String? = nil

        switch backupMode {
        case .fullFile:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
            let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
            try fm.copyItem(at: url, to: backupURL)
            backupPath = backupURL.path
        case .tagRegionOnly:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let mappedData = try Data(contentsOf: url, options: .mappedIfSafe)
            if let tagPayload = try Self.extractTagRegionBackup(from: mappedData, fileExtension: url.pathExtension) {
                let encoded = try Self.encodeTagRegionBackup(tagPayload)
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).sktagbak")
                try encoded.write(to: backupURL, options: [.atomic])
                backupPath = backupURL.path
            } else {
                // Rare container layout (e.g., Ogg sharing header+audio page): fall back to exact copy
                let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
                try fm.copyItem(at: url, to: backupURL)
                backupPath = backupURL.path
            }
        case .none:
            break
        }

        let finalArtworks = artworks ?? existingArtworks
        if url.pathExtension.lowercased() == "flac" {
            // Fast zero-copy-audio in-place FLAC header update when padding fits (avoids rewriting multi-100MB audio payloads)
            _ = try FLACVorbisCodec.writeFLACInPlaceIfPossible(
                at: url,
                track: track,
                artworks: finalArtworks
            )
        } else {
            let originalData = try Data(contentsOf: url)
            let updatedData = try MetadataIO.serializeUpdatedFile(
                originalData: originalData,
                fileExtension: url.pathExtension,
                track: track,
                artworks: finalArtworks,
                id3Version: id3Version
            )

            // Atomic write via temporary file in the same directory + replaceItemAt
            try Self.atomicReplace(at: url, with: updatedData)
        }

        if backupPath != nil {
            _ = pruneSnapshots()
        }

        return TagSnapshot(
            id: snapshotID,
            transactionID: transactionID,
            trackID: track.id,
            filePath: track.filePath,
            createdAt: Date(),
            operationName: operationName,
            previousTrack: preservedPrevious,
            rawTagBackupPath: backupPath
        )
    }

    /// Overlays ONLY the fields that changed between `base` and `updated` onto a fresh disk read,
    /// preventing clobbering of external tag edits made outside SonoKeep.
    @discardableResult
    public func writeDiff(
        base: Track,
        updated: Track,
        artworks: [EmbeddedArtwork]? = nil,
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID = UUID(),
        id3Version: ID3Version? = nil
    ) throws -> TagSnapshot {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Refused to write tag diff for '\(updated.displayTitle)' (\(operationName))")
        }

        let url = URL(fileURLWithPath: updated.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        let (diskTrack, _) = try MetadataIO.readTrack(at: url, sourceID: updated.sourceID)
        let merged = Self.overlayDiff(base: base, updated: updated, onto: diskTrack)
        return try writeTrack(
            merged,
            artworks: artworks,
            policy: policy,
            operationName: operationName,
            transactionID: transactionID,
            id3Version: id3Version
        )
    }

    /// Writes a batch of tracks under a single rollbackable `TagEditTransaction`.
    public func writeTracks(
        _ tracks: [Track],
        artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:],
        policy: TagWritePolicy,
        operationName: String,
        id3Version: ID3Version? = nil
    ) throws -> TagEditTransaction {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Refused batch tag write '\(operationName)' for \(tracks.count) tracks")
        }

        let transactionID = UUID()
        var snapshots: [TagSnapshot] = []
        snapshots.reserveCapacity(tracks.count)

        do {
            for track in tracks {
                let snap = try writeTrack(
                    track,
                    artworks: artworksByTrackID[track.id],
                    policy: policy,
                    operationName: operationName,
                    transactionID: transactionID,
                    id3Version: id3Version
                )
                snapshots.append(snap)
            }
        } catch {
            // Best-effort rollback of already written snapshots in this batch
            let partialTx = TagEditTransaction(
                id: transactionID,
                operationName: operationName,
                snapshots: snapshots
            )
            _ = try? restoreTransaction(partialTx, policy: policy)
            throw error
        }

        return TagEditTransaction(
            id: transactionID,
            operationName: operationName,
            createdAt: Date(),
            snapshots: snapshots,
            fileMoves: [],
            isRestored: false
        )
    }

    /// One-click undo/restore of an entire `TagEditTransaction`, reversing file moves and restoring tags/tag-region backups.
    /// Continues through per-track failures so remaining tracks still restore cleanly, then throws if any errors occurred.
    @discardableResult
    public func restoreTransaction(
        _ transaction: TagEditTransaction,
        policy: TagWritePolicy
    ) throws -> [Track] {
        let result = try restoreTransactionCollectingErrors(transaction, policy: policy)
        if !result.errors.isEmpty {
            throw SonoKeepError.tagWriteFailure(
                "Transaction '\(transaction.operationName)' restored \(result.restoredTracks.count) track(s) with \(result.errors.count) error(s): \(result.errors.joined(separator: "; "))"
            )
        }
        return result.restoredTracks
    }

    /// Restores all possible moves and snapshots in a transaction, collecting per-track errors without aborting remaining items.
    public func restoreTransactionCollectingErrors(
        _ transaction: TagEditTransaction,
        policy: TagWritePolicy
    ) throws -> RestoreTransactionResult {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Cannot restore transaction '\(transaction.operationName)' while in read-only mode")
        }

        let fm = FileManager.default
        var collectedErrors: [String] = []

        // 1. Reverse any file moves in reverse chronological order without ever deleting an unrelated file
        var remappedPaths: [String: String] = [:]
        for move in transaction.fileMoves.reversed() {
            let currentURL = URL(fileURLWithPath: move.destinationPath)
            let originalURL = URL(fileURLWithPath: move.sourcePath)
            do {
                if fm.fileExists(atPath: currentURL.path) && currentURL.path != originalURL.path {
                    try fm.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if Self.isSameFilesystemItem(currentURL, originalURL) {
                        let intermediate = currentURL.deletingLastPathComponent()
                            .appendingPathComponent(".\(currentURL.lastPathComponent).sk-undo-\(UUID().uuidString)")
                        try fm.moveItem(at: currentURL, to: intermediate)
                        try fm.moveItem(at: intermediate, to: originalURL)
                        remappedPaths[currentURL.path] = originalURL.path
                    } else if fm.fileExists(atPath: originalURL.path) {
                        // Another file now occupies originalURL; restore to a non-colliding "(restored)" path.
                        let safeRestoreURL = Self.nonCollidingRestoredURL(for: originalURL, fileManager: fm)
                        try fm.moveItem(at: currentURL, to: safeRestoreURL)
                        remappedPaths[originalURL.path] = safeRestoreURL.path
                        remappedPaths[currentURL.path] = safeRestoreURL.path
                    } else {
                        try fm.moveItem(at: currentURL, to: originalURL)
                        remappedPaths[currentURL.path] = originalURL.path
                    }
                }
            } catch {
                collectedErrors.append("Move undo failed for \(currentURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // 2. Restore each snapshot (preferring .sktagbak tag-region splice or full backup, else rewriting previousTrack tags)
        var restoredTracks: [Track] = []
        for snapshot in transaction.snapshots.reversed() {
            let resolvedPath = remappedPaths[snapshot.filePath] ?? snapshot.filePath
            let targetURL = URL(fileURLWithPath: resolvedPath)
            do {
                guard fm.fileExists(atPath: targetURL.path) else {
                    throw SonoKeepError.fileNotFound(targetURL.path)
                }

                if let backupPath = snapshot.rawTagBackupPath, fm.fileExists(atPath: backupPath) {
                    let backupBytes = try Data(contentsOf: URL(fileURLWithPath: backupPath))
                    if let payload = Self.decodeTagRegionBackupIfValid(backupBytes) {
                        try Self.restoreTagRegionBackup(payload, into: targetURL)
                    } else {
                        try Self.atomicReplace(at: targetURL, with: backupBytes)
                    }
                } else {
                    let (_, existingArtworks) = try MetadataIO.readTrack(at: targetURL)
                    let currentData = try Data(contentsOf: targetURL)
                    let revertedData = try MetadataIO.serializeUpdatedFile(
                        originalData: currentData,
                        fileExtension: targetURL.pathExtension,
                        track: snapshot.previousTrack,
                        artworks: existingArtworks
                    )
                    try Self.atomicReplace(at: targetURL, with: revertedData)
                }

                if var reread = try? MetadataIO.readTrack(at: targetURL, sourceID: snapshot.previousTrack.sourceID).track {
                    reread.id = snapshot.trackID
                    restoredTracks.append(reread)
                } else {
                    var fallback = snapshot.previousTrack
                    fallback.filePath = targetURL.path
                    restoredTracks.append(fallback)
                }
            } catch {
                collectedErrors.append("\(targetURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        return RestoreTransactionResult(
            restoredTracks: restoredTracks.reversed(),
            errors: collectedErrors
        )
    }

    /// Prunes oldest transaction snapshot directories so at most `keepingRecentTransactions`
    /// directories and at most `maxTotalBytes` remain on disk.
    @discardableResult
    public func pruneSnapshots(
        keepingRecentTransactions: Int = 50,
        maxTotalBytes: Int64 = 512 * 1024 * 1024
    ) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: snapshotDirectory.path),
              let entries = try? fm.contentsOfDirectory(
                at: snapshotDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return 0
        }

        struct SnapshotDirInfo {
            let url: URL
            let date: Date
            let bytes: Int64
        }

        var dirs: [SnapshotDirInfo] = []
        for entry in entries {
            let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey])
            guard vals?.isDirectory == true else { continue }
            let size = Self.directorySize(at: entry, fileManager: fm)
            let date = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            dirs.append(SnapshotDirInfo(url: entry, date: date, bytes: size))
        }

        // Newest first
        dirs.sort { $0.date > $1.date }

        let maxCount = max(0, keepingRecentTransactions)
        let maxBytes = max(0, maxTotalBytes)
        var totalBytes = dirs.reduce(Int64(0)) { $0 + $1.bytes }
        var removedCount = 0

        while !dirs.isEmpty && (dirs.count > maxCount || totalBytes > maxBytes) {
            let oldest = dirs.removeLast()
            try? fm.removeItem(at: oldest.url)
            totalBytes -= oldest.bytes
            removedCount += 1
        }

        return removedCount
    }

    // MARK: - Tag-Region Backup Extraction & Splicing

    internal static func extractTagRegionBackup(from data: Data, fileExtension: String) throws -> TagRegionBackupPayload? {
        let format = MetadataIO.detectFormat(data: data, fileExtension: fileExtension)
        switch format {
        case .flac:
            let audioStart = try FLACVorbisCodec.locateAudioStartOffset(in: data)
            return TagRegionBackupPayload(
                kind: .flacHeader,
                leadingBytes: Data(data[0..<audioStart])
            )
        case .mp3:
            let (leadEnd, trailStart) = ID3TagCodec.locateMP3TagRegions(in: data)
            return TagRegionBackupPayload(
                kind: .mp3LeadingTrailing,
                leadingBytes: leadEnd > 0 ? Data(data[0..<leadEnd]) : Data(),
                trailingBytes: trailStart < data.count ? Data(data[trailStart..<data.count]) : Data()
            )
        case .aac, .alac:
            let (hadUdta, udtaBytes) = try MP4TagCodec.extractUdtaAtom(from: data)
            return TagRegionBackupPayload(
                kind: .mp4Udta,
                leadingBytes: udtaBytes,
                hadUdta: hadUdta
            )
        case .wav:
            let chunks = RIFFAndDSDCodec.extractWAVTagChunks(from: data)
            return TagRegionBackupPayload(
                kind: .wavTagChunks,
                trailingBytes: chunks
            )
        case .aiff:
            let chunks = RIFFAndDSDCodec.extractAIFFTagChunks(from: data)
            return TagRegionBackupPayload(
                kind: .aiffTagChunks,
                trailingBytes: chunks
            )
        case .dsf:
            let id3 = try RIFFAndDSDCodec.extractDSFTrailingID3(from: data)
            return TagRegionBackupPayload(
                kind: .dsfTrailingID3,
                trailingBytes: id3
            )
        case .wavpack, .ape:
            let trailStart = APEv2Codec.locateTrailingTagStart(in: data)
            return TagRegionBackupPayload(
                kind: .apeTrailing,
                trailingBytes: trailStart < data.count ? Data(data[trailStart..<data.count]) : Data()
            )
        case .ogg, .opus:
            guard let headerBackup = try OggOpusCodec.extractHeaderPagesBackup(from: data) else {
                return nil
            }
            return TagRegionBackupPayload(
                kind: .oggHeaderPages,
                leadingBytes: headerBackup.headerBytes,
                nextAudioSequence: headerBackup.nextAudioSequence
            )
        case .dff, .wma, .unknown:
            return nil
        }
    }

    private static func encodeTagRegionBackup(_ payload: TagRegionBackupPayload) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body = try encoder.encode(payload)
        var out = Data(capacity: tagRegionMagic.count + body.count)
        out.append(tagRegionMagic)
        out.append(body)
        return out
    }

    private static func decodeTagRegionBackupIfValid(_ data: Data) -> TagRegionBackupPayload? {
        guard data.count > tagRegionMagic.count,
              data[data.startIndex..<(data.startIndex + tagRegionMagic.count)] == tagRegionMagic else {
            return nil
        }
        let body = Data(data.dropFirst(tagRegionMagic.count))
        return try? PropertyListDecoder().decode(TagRegionBackupPayload.self, from: body)
    }

    private static func restoreTagRegionBackup(_ payload: TagRegionBackupPayload, into targetURL: URL) throws {
        let currentData = try Data(contentsOf: targetURL, options: .mappedIfSafe)
        switch payload.kind {
        case .flacHeader:
            let currentAudioStart = try FLACVorbisCodec.locateAudioStartOffset(in: currentData)
            if payload.leadingBytes.count == currentAudioStart {
                // Fast APFS CoW in-place prefix splice without copying audio payload
                let fm = FileManager.default
                let tmpURL = targetURL.deletingLastPathComponent()
                    .appendingPathComponent(".\(targetURL.lastPathComponent).sk-restore-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: tmpURL) }
                try fm.copyItem(at: targetURL, to: tmpURL)
                let handle = try FileHandle(forUpdating: tmpURL)
                do {
                    try handle.seek(toOffset: 0)
                    try handle.write(contentsOf: payload.leadingBytes)
                    try handle.synchronize()
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }
                _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL, backupItemName: nil, options: [])
            } else {
                var restored = Data(capacity: payload.leadingBytes.count + max(0, currentData.count - currentAudioStart))
                restored.append(payload.leadingBytes)
                if currentAudioStart < currentData.count {
                    restored.append(currentData[currentAudioStart..<currentData.count])
                }
                try atomicReplace(at: targetURL, with: restored)
            }
        case .mp3LeadingTrailing:
            let (curLeadEnd, curTrailStart) = ID3TagCodec.locateMP3TagRegions(in: currentData)
            let audioSlice = curLeadEnd < curTrailStart ? currentData[curLeadEnd..<curTrailStart] : Data()
            var restored = Data(capacity: payload.leadingBytes.count + audioSlice.count + payload.trailingBytes.count)
            restored.append(payload.leadingBytes)
            restored.append(audioSlice)
            restored.append(payload.trailingBytes)
            try atomicReplace(at: targetURL, with: restored)
        case .mp4Udta:
            let restored = try MP4TagCodec.spliceUdtaAtom(
                into: currentData,
                hadUdta: payload.hadUdta,
                udtaBytes: payload.leadingBytes
            )
            try atomicReplace(at: targetURL, with: restored)
        case .wavTagChunks:
            let restored = try RIFFAndDSDCodec.spliceWAVTagChunks(
                into: currentData,
                tagChunks: payload.trailingBytes
            )
            try atomicReplace(at: targetURL, with: restored)
        case .aiffTagChunks:
            let restored = try RIFFAndDSDCodec.spliceAIFFTagChunks(
                into: currentData,
                tagChunks: payload.trailingBytes
            )
            try atomicReplace(at: targetURL, with: restored)
        case .dsfTrailingID3:
            let restored = try RIFFAndDSDCodec.spliceDSFTrailingID3(
                into: currentData,
                trailingID3: payload.trailingBytes
            )
            try atomicReplace(at: targetURL, with: restored)
        case .apeTrailing:
            let curTrailStart = APEv2Codec.locateTrailingTagStart(in: currentData)
            var restored = Data(capacity: curTrailStart + payload.trailingBytes.count)
            restored.append(currentData[0..<curTrailStart])
            restored.append(payload.trailingBytes)
            try atomicReplace(at: targetURL, with: restored)
        case .oggHeaderPages:
            let restored = try OggOpusCodec.spliceHeaderPagesBackup(
                into: currentData,
                headerBytes: payload.leadingBytes,
                nextAudioSequence: payload.nextAudioSequence
            )
            try atomicReplace(at: targetURL, with: restored)
        }
    }

    // MARK: - Diff Overlay Helper

    internal static func overlayDiff(base: Track, updated: Track, onto diskTrack: Track) -> Track {
        var merged = diskTrack
        merged.id = updated.id
        merged.filePath = updated.filePath
        merged.sourceID = updated.sourceID ?? diskTrack.sourceID

        if updated.title != base.title { merged.title = updated.title }
        if updated.artists != base.artists { merged.artists = updated.artists }
        if updated.album != base.album { merged.album = updated.album }
        if updated.albumArtists != base.albumArtists { merged.albumArtists = updated.albumArtists }
        if updated.genres != base.genres { merged.genres = updated.genres }
        if updated.trackNumber != base.trackNumber { merged.trackNumber = updated.trackNumber }
        if updated.trackTotal != base.trackTotal { merged.trackTotal = updated.trackTotal }
        if updated.discNumber != base.discNumber { merged.discNumber = updated.discNumber }
        if updated.discTotal != base.discTotal { merged.discTotal = updated.discTotal }
        if updated.year != base.year { merged.year = updated.year }
        if updated.originalYear != base.originalYear { merged.originalYear = updated.originalYear }
        if updated.releaseDate != base.releaseDate { merged.releaseDate = updated.releaseDate }
        if updated.comment != base.comment { merged.comment = updated.comment }
        if updated.grouping != base.grouping { merged.grouping = updated.grouping }
        if updated.copyright != base.copyright { merged.copyright = updated.copyright }
        if updated.isrc != base.isrc { merged.isrc = updated.isrc }
        if updated.barcode != base.barcode { merged.barcode = updated.barcode }
        if updated.catalogNumber != base.catalogNumber { merged.catalogNumber = updated.catalogNumber }
        if updated.recordLabel != base.recordLabel { merged.recordLabel = updated.recordLabel }
        if updated.bpm != base.bpm { merged.bpm = updated.bpm }
        if updated.musicalKey != base.musicalKey { merged.musicalKey = updated.musicalKey }
        if updated.isCompilation != base.isCompilation { merged.isCompilation = updated.isCompilation }
        if updated.isGapless != base.isGapless { merged.isGapless = updated.isGapless }

        if updated.sortTitle != base.sortTitle { merged.sortTitle = updated.sortTitle }
        if updated.sortArtist != base.sortArtist { merged.sortArtist = updated.sortArtist }
        if updated.sortAlbum != base.sortAlbum { merged.sortAlbum = updated.sortAlbum }
        if updated.sortAlbumArtist != base.sortAlbumArtist { merged.sortAlbumArtist = updated.sortAlbumArtist }
        if updated.sortComposer != base.sortComposer { merged.sortComposer = updated.sortComposer }

        if updated.composers != base.composers { merged.composers = updated.composers }
        if updated.work != base.work { merged.work = updated.work }
        if updated.movement != base.movement { merged.movement = updated.movement }
        if updated.movementNumber != base.movementNumber { merged.movementNumber = updated.movementNumber }
        if updated.movementTotal != base.movementTotal { merged.movementTotal = updated.movementTotal }
        if updated.conductors != base.conductors { merged.conductors = updated.conductors }
        if updated.performers != base.performers { merged.performers = updated.performers }
        if updated.orchestra != base.orchestra { merged.orchestra = updated.orchestra }

        if updated.moods != base.moods { merged.moods = updated.moods }
        if updated.styles != base.styles { merged.styles = updated.styles }

        let allCustomKeys = Set(base.customFields.keys).union(updated.customFields.keys)
        for key in allCustomKeys {
            if updated.customFields[key] != base.customFields[key] {
                if let newVals = updated.customFields[key], !newVals.isEmpty {
                    merged.customFields[key] = newVals
                } else {
                    merged.customFields.removeValue(forKey: key)
                }
            }
        }

        if updated.lyricsPlain != base.lyricsPlain { merged.lyricsPlain = updated.lyricsPlain }
        if updated.lyricsSyncedLRC != base.lyricsSyncedLRC { merged.lyricsSyncedLRC = updated.lyricsSyncedLRC }

        if updated.replayGainTrackDb != base.replayGainTrackDb { merged.replayGainTrackDb = updated.replayGainTrackDb }
        if updated.replayGainTrackPeak != base.replayGainTrackPeak { merged.replayGainTrackPeak = updated.replayGainTrackPeak }
        if updated.replayGainAlbumDb != base.replayGainAlbumDb { merged.replayGainAlbumDb = updated.replayGainAlbumDb }
        if updated.replayGainAlbumPeak != base.replayGainAlbumPeak { merged.replayGainAlbumPeak = updated.replayGainAlbumPeak }

        if updated.musicBrainzTrackID != base.musicBrainzTrackID { merged.musicBrainzTrackID = updated.musicBrainzTrackID }
        if updated.musicBrainzRecordingID != base.musicBrainzRecordingID { merged.musicBrainzRecordingID = updated.musicBrainzRecordingID }
        if updated.musicBrainzReleaseID != base.musicBrainzReleaseID { merged.musicBrainzReleaseID = updated.musicBrainzReleaseID }
        if updated.musicBrainzArtistID != base.musicBrainzArtistID { merged.musicBrainzArtistID = updated.musicBrainzArtistID }
        if updated.discogsReleaseID != base.discogsReleaseID { merged.discogsReleaseID = updated.discogsReleaseID }

        if updated.rating != base.rating { merged.rating = updated.rating }
        if updated.playCount != base.playCount { merged.playCount = updated.playCount }
        if updated.skipCount != base.skipCount { merged.skipCount = updated.skipCount }
        if updated.isLoved != base.isLoved { merged.isLoved = updated.isLoved }

        return merged
    }

    // MARK: - Filesystem Helpers

    private static func directorySize(at url: URL, fileManager fm: FileManager) -> Int64 {
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true,
               let sz = vals.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    private static func isSameFilesystemItem(_ lhs: URL, _ rhs: URL) -> Bool {
        if let lhsID = (try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           let rhsID = (try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier {
            return lhsID.isEqual(rhsID)
        }
        return false
    }

    private static func nonCollidingRestoredURL(for originalURL: URL, fileManager fm: FileManager) -> URL {
        let dir = originalURL.deletingLastPathComponent()
        let ext = originalURL.pathExtension
        let stem = originalURL.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent(
            ext.isEmpty ? "\(stem) (restored)" : "\(stem) (restored).\(ext)"
        )
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(
                ext.isEmpty ? "\(stem) (restored \(counter))" : "\(stem) (restored \(counter)).\(ext)"
            )
            counter += 1
        }
        return candidate
    }

    /// Readers fill `releaseDate` from DATE/TDRC/©day and every serializer writes `releaseDate` in preference
    /// to `year`. When only Year was edited, carry the new year into the stored date so the edit reaches disk
    /// (keeping any month/day suffix); when Year was cleared, drop the stale date.
    internal static func reconcilingReleaseDateWithEditedYear(_ track: Track, previous: Track) -> Track {
        guard track.year != previous.year,
              track.releaseDate == previous.releaseDate,
              let date = track.releaseDate, !date.isEmpty else {
            return track
        }
        var reconciled = track
        if let year = track.year {
            let prefix = date.prefix(4)
            let hasYearPrefix = prefix.count == 4 && prefix.allSatisfy { $0.isASCII && $0.isNumber }
            reconciled.releaseDate = hasYearPrefix ? "\(year)" + date.dropFirst(4) : "\(year)"
        } else {
            reconciled.releaseDate = nil
        }
        return reconciled
    }

    /// Writes raw data atomically to an existing file path via a sibling temp file + `replaceItemAt`.
    public static func atomicReplace(at targetURL: URL, with data: Data) throws {
        let fm = FileManager.default
        let dir = targetURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(targetURL.lastPathComponent).sk-tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: [.atomic])
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw SonoKeepError.tagWriteFailure("Atomic write failed for \(targetURL.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
