import CryptoKit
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
    /// Trying again cannot help: what is missing was deleted or replaced, and no drive is away.
    public var isFinal: Bool

    public init(restoredTracks: [Track] = [], errors: [String] = [], isFinal: Bool = false) {
        self.restoredTracks = restoredTracks
        self.errors = errors
        self.isFinal = isFinal
    }
}

internal struct TagRegionBackupPayload: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case flacHeader
        case mp3LeadingTrailing
        case mp4Udta
        case mp4ContainerAroundMdat
        case wavTagChunks
        case wavAroundData
        case aiffTagChunks
        case aiffAroundSSND
        case dsfTrailingID3
        case apeTrailing
        case oggHeaderPages
        /// A copy of the whole file. Its bytes stand in the backup itself, the rest of this in a note beside it.
        case wholeFile
    }

    var version: Int
    var kind: Kind
    var leadingBytes: Data
    var trailingBytes: Data
    var hadUdta: Bool
    var nextAudioSequence: UInt32
    /// Tells the sound these tags belong to. Nil in backups of earlier versions.
    var sound: Data?
    /// Tells the tags as this edit left them. Nil in backups of earlier versions and of edits of raw frames.
    var after: Data?
    /// The song as this edit left it, a `Track` as JSON, and what tells its pictures.
    var edited: Data?
    var picturesAfter: Data?
    /// Whether single raw frames were edited. Not all of them have a place in a `Track`.
    var isRawEdit: Bool?

    init(
        version: Int = 1,
        kind: Kind,
        leadingBytes: Data = Data(),
        trailingBytes: Data = Data(),
        hadUdta: Bool = false,
        nextAudioSequence: UInt32 = 0,
        sound: Data? = nil
    ) {
        self.version = version
        self.kind = kind
        self.leadingBytes = leadingBytes
        self.trailingBytes = trailingBytes
        self.hadUdta = hadUdta
        self.nextAudioSequence = nextAudioSequence
        self.sound = sound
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
            let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
            // A test that names no folder must not add to the user's undo backups: pruning would drop real ones.
            let isTestRun = NSClassFromString("XCTestCase") != nil
            let appSupport = isTestRun ? temporary : FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? temporary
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

    /// Pre-flight validation confirming rollback snapshot extraction & disk writability before enabling Write Changes (C3).
    public func validateRollbackReadiness(
        for track: Track,
        policy: TagWritePolicy
    ) -> (isReady: Bool, reason: String?) {
        guard policy == .canWriteTags else {
            return (false, String(localized: "Read-Only Library Mode is active. Enable Safe Tag Writing in Settings."))
        }
        guard !track.isOffline else {
            return (false, String(localized: "Track is marked offline and cannot be written on disk."))
        }
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            return (false, String(localized: "CUE sub-tracks share one audio file on disk and cannot be raw-edited."))
        }
        let url = URL(fileURLWithPath: track.filePath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return (false, String(localized: "Audio file not found on disk at \(url.lastPathComponent)."))
        }
        guard fm.isReadableFile(atPath: url.path) && fm.isWritableFile(atPath: url.path) else {
            return (false, String(localized: "SonoKeep does not have read/write permission for \(url.lastPathComponent)."))
        }
        do {
            let parts = try SongFileBytes.load(url)
            if let payload = try Self.extractTagRegionBackup(from: parts, fileExtension: url.pathExtension) {
                let encoded = try Self.encodeTagRegionBackup(payload)
                guard Self.decodeTagRegionBackupIfValid(encoded) != nil else {
                    return (false, String(localized: "Could not validate rollback snapshot encoding for \(url.lastPathComponent)."))
                }
            }
            return (true, nil)
        } catch {
            return (false, String(localized: "Rollback snapshot precheck failed: \(error.localizedDescription)"))
        }
    }

    /// Captures and validates a rollback `TagSnapshot` without mutating the target file yet.
    /// Used by verified raw-frame editors (C3) so every raw write shares the same rollback guarantee and Undo history.
    public func captureValidatedRollbackSnapshot(
        for track: Track,
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID = UUID()
    ) throws -> TagSnapshot {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to prepare rollback snapshot for '\(track.displayTitle)' (\(operationName))"))
        }
        guard !track.isOffline else {
            throw SonoKeepError.fileNotFound(String(localized: "Track '\(track.displayTitle)' is offline: \(track.filePath)"))
        }
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "CUE sub-tracks share one audio file on disk; edits for '\(track.displayTitle)' must remain library-only."))
        }

        let url = URL(fileURLWithPath: track.filePath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        let (previousTrack, _) = try MetadataIO.readTrack(at: url, sourceID: track.sourceID)
        var preservedPrevious = previousTrack
        preservedPrevious.preserveUnrelatedLibraryOverrides(
            from: track,
            clearedOnDiskFields: [],
            preserveContentSHA256: true
        )

        let snapshotID = UUID()
        var backupPath: String? = nil

        switch backupMode {
        case .fullFile:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
            let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
            try fm.copyItem(at: Self.realFile(url), to: backupURL)
            backupPath = backupURL.path
        case .tagRegionOnly:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let mappedData = try SongFileBytes.whole(url)
            if let tagPayload = try Self.extractTagRegionBackup(from: mappedData, fileExtension: url.pathExtension) {
                let encoded = try Self.encodeTagRegionBackup(tagPayload)
                guard Self.decodeTagRegionBackupIfValid(encoded) != nil else {
                    throw SonoKeepError.tagWriteFailure(String(localized: "Rollback snapshot verification failed for '\(url.lastPathComponent)'; left file untouched."))
                }
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).sktagbak")
                try encoded.write(to: backupURL, options: [.atomic])
                backupPath = backupURL.path
            } else {
                let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
                try fm.copyItem(at: Self.realFile(url), to: backupURL)
                backupPath = backupURL.path
            }
        case .none:
            // Raw-tag writes always require an actual rollback backup on disk even if caller configured `.none`.
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let mappedData = try SongFileBytes.whole(url)
            if let tagPayload = try Self.extractTagRegionBackup(from: mappedData, fileExtension: url.pathExtension) {
                let encoded = try Self.encodeTagRegionBackup(tagPayload)
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).sktagbak")
                try encoded.write(to: backupURL, options: [.atomic])
                backupPath = backupURL.path
            } else {
                let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
                try fm.copyItem(at: Self.realFile(url), to: backupURL)
                backupPath = backupURL.path
            }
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

    /// Writes updated tags (and optionally updated artworks) atomically to disk, capturing a rollback `TagSnapshot`.
    /// When `artworks` is `nil`, existing embedded artwork in the file is preserved untouched. Lyrics that were
    /// left out when the row was loaded (`hasLyricsFlag` without text) are kept as they are in the file.
    @discardableResult
    public func writeTrack(
        _ track: Track,
        artworks: [EmbeddedArtwork]? = nil,
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID = UUID(),
        id3Version: ID3Version? = nil
    ) throws -> TagSnapshot {
        try writeTrackInternal(
            track,
            artworks: artworks,
            policy: policy,
            operationName: operationName,
            transactionID: transactionID,
            id3Version: id3Version,
            beforeAudioFileMutation: nil
        )
    }

    /// Copies the rating, play count, skip count and loved state of `track` into its file and leaves every other
    /// tag alone. These values follow the library, which has its own undo, so no backup is kept here: one per
    /// play would push the backups of real tag edits out of the snapshot store.
    public func writePlayStats(
        of track: Track,
        policy: TagWritePolicy,
        id3Version: ID3Version? = nil
    ) throws {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to write play statistics for '\(track.displayTitle)'"))
        }
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "CUE sub-tracks share one audio file on disk; edits for '\(track.displayTitle)' must remain library-only."))
        }
        let fileTags = try MetadataIO.readTrack(at: URL(fileURLWithPath: track.filePath), sourceID: track.sourceID).track
        var updated = fileTags
        updated.rating = track.rating
        updated.playCount = track.playCount
        updated.skipCount = track.skipCount
        updated.isLoved = track.isLoved
        guard updated != fileTags else { return }
        _ = try writeTrackInternal(
            updated,
            base: fileTags,
            artworks: nil,
            policy: policy,
            operationName: String(localized: "Update Play Statistics"),
            transactionID: UUID(),
            id3Version: id3Version,
            keepsBackup: false,
            beforeAudioFileMutation: nil
        )
    }

    /// With `base`, only the fields that differ between `base` and `track` reach the file.
    private func writeTrackInternal(
        _ track: Track,
        base: Track? = nil,
        artworks: [EmbeddedArtwork]?,
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID,
        id3Version: ID3Version?,
        keepsBackup: Bool = true,
        deferPrune: Bool = false,
        beforeAudioFileMutation: ((TagSnapshot) throws -> Void)?
    ) throws -> TagSnapshot {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused to write tags for '\(track.displayTitle)' (\(operationName))"))
        }

        // CUE sub-tracks share a single backing audio file on disk; never overwrite the shared file's tags.
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "CUE sub-tracks share one audio file on disk; edits for '\(track.displayTitle)' must remain library-only."))
        }

        let url = URL(fileURLWithPath: track.filePath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        // Another app can save or replace the file while the new one is prepared. That must not be undone.
        let stamp = FileStamp(of: url)

        // Read pre-edit state and existing artworks
        let (previousTrack, existingArtworks) = try MetadataIO.readTrack(at: url, sourceID: track.sourceID)
        var preservedPrevious = previousTrack
        preservedPrevious.id = track.id
        var edited = base.map { Self.overlayDiff(base: $0, updated: track, onto: previousTrack) } ?? track
        Self.keepOmittedLyrics(in: &edited, from: previousTrack)
        let track = Self.reconcilingReleaseDateWithEditedYear(edited, previous: previousTrack)

        let finalArtworks = artworks ?? existingArtworks
        // FLAC headers are usually updated in place, without rewriting the music.
        let isFLAC = MetadataIO.detectFormat(at: url) == .flac
        let originalData = try isFLAC ? SongFileBytes.load(url) : SongFileBytes.whole(url)
        let updatedData = isFLAC ? nil : try MetadataIO.serializeUpdatedFile(
            originalData: originalData,
            fileExtension: url.pathExtension,
            track: track,
            artworks: finalArtworks,
            id3Version: id3Version
        )

        let snapshotID = UUID()
        var backupPath: String? = nil

        let mode: TagBackupMode = keepsBackup ? backupMode : .none
        switch mode {
        case .fullFile:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
            let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
            try fm.copyItem(at: Self.realFile(url), to: backupURL)
            if let updatedData { try? Self.writeNote(on: updatedData, of: url, besideCopy: backupURL) }
            backupPath = backupURL.path
        case .tagRegionOnly:
            let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
            try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
            if var tagPayload = try Self.extractTagRegionBackup(from: originalData, fileExtension: url.pathExtension),
               updatedData.map({ Self.canRestore(originalData, from: tagPayload, after: $0) }) ?? true {
                // Without this note the backup still works, only not when the tags change again before the undo.
                try? Self.noteEdit(
                    updatedData ?? FLACVorbisCodec.headerAfterEdit(of: originalData, track: track, artworks: finalArtworks),
                    of: url, in: &tagPayload
                )
                let encoded = try Self.encodeTagRegionBackup(tagPayload)
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).sktagbak")
                try encoded.write(to: backupURL, options: [.atomic])
                backupPath = backupURL.path
            } else {
                // Rare container layout (e.g., Ogg sharing header+audio page or multi-mdat MP4): fall back to exact copy
                let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
                let backupURL = txDir.appendingPathComponent("\(snapshotID.uuidString).\(ext)")
                try fm.copyItem(at: Self.realFile(url), to: backupURL)
                if let updatedData { try? Self.writeNote(on: updatedData, of: url, besideCopy: backupURL) }
                backupPath = backupURL.path
            }
        case .none:
            break
        }

        let snapshot = TagSnapshot(
            id: snapshotID,
            transactionID: transactionID,
            trackID: track.id,
            filePath: track.filePath,
            createdAt: Date(),
            operationName: operationName,
            previousTrack: preservedPrevious,
            rawTagBackupPath: backupPath
        )

        // Write-ahead persistence hook: record snapshot durably before modifying the audio file on disk.
        try beforeAudioFileMutation?(snapshot)

        if let updatedData {
            // Atomic write via temporary file in the same directory + replaceItemAt
            try Self.atomicReplace(at: url, with: updatedData, ifStill: stamp)
        } else {
            // Fast zero-copy-audio in-place FLAC header update when padding fits (avoids rewriting multi-100MB audio payloads)
            _ = try FLACVorbisCodec.writeFLACInPlaceIfPossible(
                at: url,
                track: track,
                artworks: finalArtworks,
                ifStill: stamp
            )
        }

        if backupPath != nil && !deferPrune {
            _ = pruneSnapshots(excludingTransactionID: transactionID)
        }

        return snapshot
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
        try writeTrackInternal(
            updated,
            base: base,
            artworks: artworks,
            policy: policy,
            operationName: operationName,
            transactionID: transactionID,
            id3Version: id3Version,
            beforeAudioFileMutation: nil
        )
    }

    /// Writes a batch of tracks under a single rollbackable `TagEditTransaction`.
    /// Persists the transaction manifest to disk BEFORE the batch write loop starts and durably updates
    /// per-file backup entries before each audio file is mutated so a crash mid-batch leaves a recoverable undo record.
    /// `baseTracksByID` holds the values each edit started from. For those tracks only the changed fields are written,
    /// so tags edited in another app and library-only edits are left alone.
    /// With `onUnsupported`, a file whose format cannot hold tags is left as it is, reported there and is not in the
    /// returned transaction. Without it, such a file ends the batch like any other error.
    public func writeTracks(
        _ tracks: [Track],
        baseTracksByID: [UUID: Track] = [:],
        artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:],
        policy: TagWritePolicy,
        operationName: String,
        transactionID: UUID = UUID(),
        id3Version: ID3Version? = nil,
        onTransactionPersisted: (@Sendable (TagEditTransaction) -> Void)? = nil,
        onUnsupported: (@Sendable (UUID) -> Void)? = nil,
        onProgress: (@Sendable (Int) throws -> Void)? = nil
    ) throws -> TagEditTransaction {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused batch tag write '\(operationName)' for \(tracks.count) tracks"))
        }

        var transaction = TagEditTransaction(
            id: transactionID,
            operationName: operationName,
            createdAt: Date(),
            snapshots: [],
            fileMoves: [],
            isRestored: false,
            writePolicyAtCommit: policy,
            modifiedFilesOnDisk: true
        )
        transaction.snapshots.reserveCapacity(tracks.count)
        let fm = FileManager.default

        // Pre-batch durable persistence BEFORE the write loop begins
        try persistTransactionManifest(transaction)
        onTransactionPersisted?(transaction)

        do {
            for (index, track) in tracks.enumerated() {
                // Thrown here to stop, it puts the files written so far back, like any other error.
                try onProgress?(index)
                let writtenBefore = transaction.snapshots.count
                do {
                    _ = try writeTrackInternal(
                        track,
                        base: baseTracksByID[track.id],
                        artworks: artworksByTrackID[track.id],
                        policy: policy,
                        operationName: operationName,
                        transactionID: transactionID,
                        id3Version: id3Version,
                        deferPrune: true,
                        beforeAudioFileMutation: { preparedSnapshot in
                            transaction.snapshots.append(preparedSnapshot)
                            // #8: Append O(1) JSONL record per file instead of rewriting the entire transaction.json quadratically.
                            try self.appendSnapshotToWAL(preparedSnapshot, transactionID: transactionID)
                            onTransactionPersisted?(transaction)
                        }
                    )
                } catch SonoKeepError.unsupportedFormat(let reason) {
                    // Thrown while the new file is put together, so the file itself is untouched.
                    guard let onUnsupported else { throw SonoKeepError.unsupportedFormat(reason) }
                    for snapshot in transaction.snapshots[writtenBefore...] {
                        if let backup = snapshot.rawTagBackupPath {
                            try? fm.removeItem(atPath: backup)
                            try? fm.removeItem(at: Self.noteURL(besideCopy: URL(fileURLWithPath: backup)))
                        }
                    }
                    transaction.snapshots.removeSubrange(writtenBefore...)
                    onUnsupported(track.id)
                }
            }
        } catch {
            // The backup of a file that another app has changed since belongs to the old file. Nothing was written there.
            if error is FileChangedMeanwhile { transaction.snapshots.removeLast() }
            // Best-effort rollback of already written snapshots in this batch
            if let restoreResult = try? restoreTransactionCollectingErrors(transaction, policy: policy),
               restoreResult.errors.isEmpty {
                transaction.isRestored = true
            }
            try? persistTransactionManifest(transaction)
            onTransactionPersisted?(transaction)
            throw error
        }

        // Compact WAL into final transaction.json (every snapshot was already durably logged via WAL).
        try? persistTransactionManifest(transaction)
        // P2-1: Prune snapshots once per batch instead of walking the snapshot folder after every file.
        _ = pruneSnapshots(excludingTransactionID: transactionID)
        return transaction
    }

    // MARK: - Durable Transaction Manifest Persistence

    /// File URL for a transaction's durable crash-recovery manifest on disk (`<snapshotDirectory>/<txID>/transaction.json`).
    public func transactionManifestURL(for transactionID: UUID) -> URL {
        snapshotDirectory
            .appendingPathComponent(transactionID.uuidString, isDirectory: true)
            .appendingPathComponent("transaction.json")
    }

    /// File URL for a transaction's append-only per-file write-ahead journal (`snapshots.wal.jsonl`).
    public func transactionWALURL(for transactionID: UUID) -> URL {
        snapshotDirectory
            .appendingPathComponent(transactionID.uuidString, isDirectory: true)
            .appendingPathComponent("snapshots.wal.jsonl")
    }

    /// Appends one snapshot JSON line to `<txDir>/snapshots.wal.jsonl` in O(1) time.
    private func appendSnapshotToWAL(_ snapshot: TagSnapshot, transactionID: UUID) throws {
        let fm = FileManager.default
        let txDir = snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true)
        try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
        let walURL = txDir.appendingPathComponent("snapshots.wal.jsonl")
        var line = try JSONEncoder().encode(snapshot)
        line.append(0x0A) // newline
        if fm.fileExists(atPath: walURL.path) {
            let handle = try FileHandle(forWritingTo: walURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.synchronize()
        } else {
            try line.write(to: walURL, options: [.atomic])
        }
    }

    /// Atomically persists a `TagEditTransaction` manifest into its snapshot directory and cleans up any superseded WAL.
    public func persistTransactionManifest(_ transaction: TagEditTransaction) throws {
        let fm = FileManager.default
        let txDir = snapshotDirectory.appendingPathComponent(transaction.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: txDir, withIntermediateDirectories: true)
        let manifestURL = txDir.appendingPathComponent("transaction.json")
        let encoded = try JSONEncoder().encode(transaction)
        try Self.atomicReplace(at: manifestURL, with: encoded)
        let walURL = txDir.appendingPathComponent("snapshots.wal.jsonl")
        if fm.fileExists(atPath: walURL.path) {
            try? fm.removeItem(at: walURL)
        }
    }

    private func mergeWALSnapshots(into tx: TagEditTransaction, txDir: URL, decoder: JSONDecoder) -> TagEditTransaction {
        let walURL = txDir.appendingPathComponent("snapshots.wal.jsonl")
        guard let walData = try? Data(contentsOf: walURL) else { return tx }
        var merged = tx
        var existingIDs = Set(tx.snapshots.map(\.id))
        // A damaged line costs only itself, not what was noted about the other files.
        for line in walData.split(separator: UInt8(ascii: "\n")) {
            guard let snap = try? decoder.decodeStored(TagSnapshot.self, from: Data(line)) else { continue }
            if existingIDs.insert(snap.id).inserted {
                merged.snapshots.append(snap)
            }
        }
        return merged
    }

    /// Loads a persisted `TagEditTransaction` manifest from disk by ID if present, merging any uncompacted WAL snapshots.
    public func loadPersistedTransaction(id: UUID) -> TagEditTransaction? {
        let txDir = snapshotDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let url = txDir.appendingPathComponent("transaction.json")
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: url),
              let tx = try? decoder.decodeStored(TagEditTransaction.self, from: data) else {
            return nil
        }
        return mergeWALSnapshots(into: tx, txDir: txDir, decoder: decoder)
    }

    /// Loads all persisted `TagEditTransaction` manifests from `snapshotDirectory`, newest first.
    public func loadPersistedTransactions() -> [TagEditTransaction] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: snapshotDirectory.path),
              let entries = try? fm.contentsOfDirectory(
                at: snapshotDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        let decoder = JSONDecoder()
        var loaded: [TagEditTransaction] = []
        for entry in entries {
            let manifestURL = entry.appendingPathComponent("transaction.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let tx = try? decoder.decodeStored(TagEditTransaction.self, from: data) else {
                continue
            }
            loaded.append(mergeWALSnapshots(into: tx, txDir: entry, decoder: decoder))
        }
        return loaded.sorted { $0.createdAt > $1.createdAt }
    }

    /// Marks a persisted transaction manifest on disk as restored so relaunches do not re-surface it as pending.
    /// Call it when the library has been saved too: then nobody needs to know any more which files are back.
    public func markTransactionRestored(_ transactionID: UUID) {
        let noteURL = undoneMovesURL(transactionID)
        if (try? FileManager.default.removeItem(at: noteURL)) != nil { FileOrganizer.pruneEmptyDirectory(noteURL.deletingLastPathComponent()) }
        markManifestRestored(transactionID)
    }

    private func undoneMovesURL(_ transactionID: UUID) -> URL {
        snapshotDirectory.appendingPathComponent(transactionID.uuidString, isDirectory: true).appendingPathComponent("undone-moves.jsonl")
    }

    /// What `noteUndoneMove` has written: the way back of each file, by the ID of its move.
    private func undoneMoves(_ transactionID: UUID) -> [UUID: FileMoveRecord] {
        guard let notes = try? Data(contentsOf: undoneMovesURL(transactionID)) else { return [:] }
        let moves = notes.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decodeStored(FileMoveRecord.self, from: Data($0)) }
        return Dictionary(moves.map { ($0.trackID, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// Written before the next file moves. When an undo is tried again, another song can have the place this one came from.
    private func noteUndoneMove(_ move: FileMoveRecord, to place: String, of transactionID: UUID) {
        addUndoneMove(FileMoveRecord(trackID: move.trackID, sourcePath: move.destinationPath, destinationPath: place), of: transactionID)
    }

    /// The undo was stopped and the file is where the edit had put it. The last note of a move counts, and this one fits no file.
    private func forgetUndoneMove(_ trackID: UUID, of transactionID: UUID) {
        addUndoneMove(FileMoveRecord(trackID: trackID, sourcePath: "", destinationPath: ""), of: transactionID)
    }

    private func addUndoneMove(_ way: FileMoveRecord, of transactionID: UUID) {
        guard var line = try? JSONEncoder().encode(way) else { return }
        line.append(0x0A)
        let url = undoneMovesURL(transactionID)
        guard let file = try? FileHandle(forWritingTo: url) else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? line.write(to: url)
            return
        }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: line)
    }

    private func markManifestRestored(_ transactionID: UUID) {
        guard var existing = loadPersistedTransaction(id: transactionID) else { return }
        if !existing.isRestored {
            existing.isRestored = true
            try? persistTransactionManifest(existing)
        }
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
                String(localized: "Transaction '\(transaction.operationName)' restored \(result.restoredTracks.count) track(s) with \(result.errors.count) error(s): \(result.errors.joined(separator: "; "))")
            )
        }
        return result.restoredTracks
    }

    /// Restores all possible moves and snapshots in a transaction, collecting per-track errors without aborting remaining items.
    /// `editedTracks` are the library rows as the edit left them. They tell what it changed when its backup is no longer kept.
    ///
    /// `onProgress` hears how many files are done and how many there are: first those that move back, then those that get
    /// their tags back. When it throws while files move, they return to where they were and the same error is thrown. Once
    /// tags are written the restore goes on to its end.
    public func restoreTransactionCollectingErrors(
        _ transaction: TagEditTransaction,
        policy: TagWritePolicy,
        editedTracks: [UUID: Track] = [:],
        onProgress: (@Sendable (_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> RestoreTransactionResult {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Cannot restore transaction '\(transaction.operationName)' while in read-only mode"))
        }

        let fm = FileManager.default
        var collectedErrors: [String] = []
        var mayWorkLater = false

        // 1. Reverse any file moves in reverse chronological order without ever deleting an unrelated file
        var remappedPaths: [String: String] = [:]
        /// Old names of songs that did not come back, and where they still are. A file that has such a name now is another one.
        var notBack: [String: URL] = [:]
        /// Where the songs are now, by their old names. Another song can have had that name as its new one.
        var placeByOldName: [String: String] = [:]
        let undone = transaction.fileMoves.isEmpty ? [:] : undoneMoves(transaction.id)
        /// What moved here, in case somebody stops it.
        var movedBack: [FileMoveRecord] = []
        var newDirs: [URL] = []
        let moveCount = transaction.fileMoves.count
        // The tags of a song that was only moved are right already.
        let fileCount = moveCount + transaction.snapshots.count { moveCount == 0 || $0.rawTagBackupPath != nil }
        for (index, move) in transaction.fileMoves.reversed().enumerated() {
            do {
                try onProgress?(index, fileCount)
            } catch {
                let result = FileOrganizer.puttingBack(movedBack, newDirs: newDirs, after: error)
                let allReturned = !(result is FileOrganizerRollbackError)
                for moved in movedBack where allReturned || !fm.fileExists(atPath: moved.destinationPath) {
                    forgetUndoneMove(moved.trackID, of: transaction.id)
                }
                throw result
            }
            let currentURL = URL(fileURLWithPath: move.destinationPath)
            let originalURL = URL(fileURLWithPath: move.sourcePath)
            if let way = undone[move.trackID], way.sourcePath == move.destinationPath {
                // Back since an earlier attempt. What has its other name now is another song.
                remappedPaths[currentURL.path] = way.destinationPath
                placeByOldName[move.sourcePath] = way.destinationPath
                continue
            }
            placeByOldName[move.sourcePath] = originalURL.path
            do {
                if fm.fileExists(atPath: currentURL.path) && currentURL.path != originalURL.path {
                    newDirs += FileOrganizer.missingDirectories(upTo: originalURL.deletingLastPathComponent(), fileManager: fm)
                    try fm.createDirectory(at: originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if Self.isSameFilesystemItem(currentURL, originalURL) {
                        // #2: NEVER use .sktmp or a sweeper-matched name for the only live copy of a song during case-only rename.
                        let intermediate = Self.renameStepURL(for: currentURL, marker: "sk-case-swap")
                        try fm.moveItem(at: currentURL, to: intermediate)
                        do {
                            try fm.moveItem(at: intermediate, to: originalURL)
                        } catch {
                            try? fm.moveItem(at: intermediate, to: currentURL)
                            throw error
                        }
                        remappedPaths[currentURL.path] = originalURL.path
                    } else if fm.fileExists(atPath: originalURL.path) {
                        // Another file now occupies originalURL; restore to a non-colliding "(restored)" path.
                        let safeRestoreURL = Self.nonCollidingRestoredURL(for: originalURL, fileManager: fm)
                        try FileOrganizer.moveItemSafely(from: currentURL, to: safeRestoreURL, fileManager: fm)
                        remappedPaths[originalURL.path] = safeRestoreURL.path
                        placeByOldName[move.sourcePath] = safeRestoreURL.path
                        remappedPaths[currentURL.path] = safeRestoreURL.path
                    } else {
                        // Back to another drive it is a copy, which must not stay there half done.
                        try FileOrganizer.moveItemSafely(from: currentURL, to: originalURL, fileManager: fm)
                        remappedPaths[currentURL.path] = originalURL.path
                    }
                    let place = remappedPaths[currentURL.path] ?? originalURL.path
                    noteUndoneMove(move, to: place, of: transaction.id)
                    movedBack.append(FileMoveRecord(trackID: move.trackID, sourcePath: currentURL.path, destinationPath: place))
                } else if Self.isOnMissingDrive(currentURL) {
                    mayWorkLater = true
                    notBack[move.sourcePath] = currentURL
                } else if fm.fileExists(atPath: originalURL.path) {
                    // Already moved back by an earlier attempt.
                    remappedPaths[currentURL.path] = originalURL.path
                    noteUndoneMove(move, to: originalURL.path, of: transaction.id)
                }
            } catch {
                mayWorkLater = true
                notBack[move.sourcePath] = currentURL
                collectedErrors.append(String(localized: "Move undo failed for \(currentURL.lastPathComponent): \(error.localizedDescription)"))
            }
        }

        // 2. Restore each snapshot (preferring .sktagbak tag-region splice or full backup, else rewriting previousTrack tags)
        var restoredTracks: [Track] = []
        var filesDone = moveCount
        for snapshot in transaction.snapshots.reversed() {
            try? onProgress?(filesDone, fileCount)
            if moveCount == 0 || snapshot.rawTagBackupPath != nil { filesDone += 1 }
            // A song that was only moved is noted with its old name, one whose tags were written as well with its new one. That has a backup.
            let oldNamePlace = snapshot.rawTagBackupPath == nil && snapshot.filePath == snapshot.previousTrack.filePath ? placeByOldName[snapshot.filePath] : nil
            let resolvedPath = oldNamePlace ?? remappedPaths[snapshot.filePath] ?? snapshot.filePath
            let targetURL = URL(fileURLWithPath: resolvedPath)
            do {
                guard fm.fileExists(atPath: targetURL.path), notBack[snapshot.filePath] == nil else {
                    let missingURL = notBack[snapshot.filePath] ?? targetURL
                    if Self.isOnMissingDrive(missingURL) { mayWorkLater = true }
                    // A song that is still where it was is not missing. Why it could not go back is already said above.
                    if notBack[snapshot.filePath] != nil, fm.fileExists(atPath: missingURL.path) { continue }
                    collectedErrors.append("\(targetURL.lastPathComponent): \(SonoKeepError.fileNotFound(missingURL.path).localizedDescription)")
                    continue
                }

                if let backupPath = snapshot.rawTagBackupPath, fm.fileExists(atPath: backupPath) {
                    let backupURL = URL(fileURLWithPath: backupPath)
                    let backupBytes = try Data(contentsOf: backupURL)
                    let hasSKTBMagic = backupBytes.count >= 4
                        && backupBytes[0] == 0x53 && backupBytes[1] == 0x4B
                        && backupBytes[2] == 0x54 && backupBytes[3] == 0x42 // "SKTB"
                    let isTagRegionBackupFile = backupURL.pathExtension.lowercased() == "sktagbak" || hasSKTBMagic
                    if isTagRegionBackupFile {
                        // #3: Never overwrite the user's audio file with raw bytes from an unreadable or newer-version .sktagbak!
                        guard let payload = Self.decodeTagRegionBackupIfValid(backupBytes) else {
                            throw SonoKeepError.tagWriteFailure(
                                String(localized: "Rollback snapshot '\(backupURL.lastPathComponent)' is damaged or from a newer version; left '\(targetURL.lastPathComponent)' untouched.")
                            )
                        }
                        try Self.restoreTagRegionBackup(payload, into: targetURL)
                    } else {
                        // Full-file legacy backup: verify audio format matches target before replacing.
                        let backupFormat = MetadataIO.detectFormat(data: backupBytes, fileExtension: targetURL.pathExtension)
                        let targetHead = (try? FileHandle(forReadingFrom: targetURL).read(upToCount: 64)) ?? Data()
                        let targetFormat = MetadataIO.detectFormat(data: Data(targetHead), fileExtension: targetURL.pathExtension)
                        guard backupFormat == targetFormat && backupFormat != .unknown else {
                            throw SonoKeepError.tagWriteFailure(
                                String(localized: "Backup file '\(backupURL.lastPathComponent)' format (\(backupFormat.displayName)) does not match '\(targetURL.lastPathComponent)' (\(targetFormat.displayName)); left audio untouched.")
                            )
                        }
                        try Self.restoreTagRegionBackup(Self.wholeFileBackup(backupBytes, at: backupURL), into: targetURL)
                    }
                } else if snapshot.rawTagBackupPath == nil && !transaction.fileMoves.isEmpty {
                    // The file was only moved, so its tags are already right.
                } else {
                    let stamp = FileStamp(of: targetURL)
                    let (currentTrack, existingArtworks) = try MetadataIO.readTrack(at: targetURL)
                    var previousTrack = snapshot.previousTrack
                    if snapshot.rawTagBackupPath != nil, let edited = editedTracks[snapshot.trackID] {
                        // Backups of long ago are deleted. Tags that were changed after this edit stay.
                        previousTrack = Self.overlayDiff(base: edited, updated: currentTrack, onto: previousTrack)
                        previousTrack = Self.overlayDiff(base: currentTrack, updated: previousTrack, onto: currentTrack)
                        if edited.artworkHash != snapshot.previousTrack.artworkHash, edited.artworkHash == currentTrack.artworkHash {
                            collectedErrors.append(String(localized: "The earlier cover of “\(targetURL.lastPathComponent)” is no longer kept. Only the tags were put back."))
                        }
                    }
                    Self.keepOmittedLyrics(in: &previousTrack, from: currentTrack)
                    let currentData = try SongFileBytes.whole(targetURL)
                    let revertedData = try MetadataIO.serializeUpdatedFile(
                        originalData: currentData,
                        fileExtension: targetURL.pathExtension,
                        track: previousTrack,
                        artworks: existingArtworks
                    )
                    try Self.atomicReplace(at: targetURL, with: revertedData, ifStill: stamp)
                }

                if var reread = try? MetadataIO.readTrack(at: targetURL, sourceID: snapshot.previousTrack.sourceID).track {
                    reread.id = snapshot.trackID
                    restoredTracks.append(reread)
                } else {
                    var fallback = snapshot.previousTrack
                    fallback.filePath = targetURL.path
                    restoredTracks.append(fallback)
                }
            } catch let error as HoldsAnotherRecording {
                collectedErrors.append("\(targetURL.lastPathComponent): \(error.localizedDescription)")
            } catch {
                mayWorkLater = true
                collectedErrors.append("\(targetURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        try? onProgress?(fileCount, fileCount)

        if collectedErrors.isEmpty {
            markManifestRestored(transaction.id)
        }

        return RestoreTransactionResult(
            restoredTracks: restoredTracks.reversed(),
            errors: collectedErrors,
            isFinal: !mayWorkLater
        )
    }

    /// Whether the file is on a drive or server that is not connected.
    public static func isOnMissingDrive(_ url: URL) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }

    /// Prunes oldest transaction snapshot directories so at most `keepingRecentTransactions`
    /// directories and at most `maxTotalBytes` remain on disk.
    @discardableResult
    public func pruneSnapshots(
        keepingRecentTransactions: Int = 50,
        maxTotalBytes: Int64 = 512 * 1024 * 1024,
        excludingTransactionID: UUID? = nil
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
        let excludedName = excludingTransactionID?.uuidString
        for entry in entries {
            let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey])
            guard vals?.isDirectory == true else { continue }
            if let excludedName, entry.lastPathComponent == excludedName { continue }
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
        var payload = try tagRegions(of: data, fileExtension: fileExtension)
        if let kind = payload?.kind { payload?.sound = try soundMark(kind, in: data) }
        return payload
    }

    /// What tells the sound of a file from any other, for the formats whose header describes the sound. The header of one
    /// recording in front of another makes a song that cannot be played.
    private static func soundMark(_ kind: TagRegionBackupPayload.Kind, in data: Data) throws -> Data? {
        let sound: Data
        switch kind {
        case .flacHeader:
            // Only the header is loaded. It holds a checksum of the music.
            let start = try FLACVorbisCodec.locateAudioStartOffset(in: data)
            return FLACVorbisCodec.streamInfo(in: data) + BinaryEncode.uint64LE(UInt64(data.count - start))
        case .oggHeaderPages:
            sound = try OggOpusCodec.soundPages(in: data)
        case .mp4ContainerAroundMdat:
            guard let parts = MP4TagCodec.extractContainerAroundMdat(from: data) else { return nil }
            sound = data[parts.leading.count..<(data.count - parts.trailing.count)]
            // Without a length of its own, up to the end of the file, the box may get one.
            guard sound.prefix(4) != Data(count: 4) else { return nil }
        case .wavAroundData:
            guard let parts = RIFFAndDSDCodec.extractWAVContainerAroundData(from: data) else { return nil }
            sound = data[parts.leading.count..<(data.count - parts.trailing.count)]
        case .aiffAroundSSND:
            guard let parts = RIFFAndDSDCodec.extractAIFFContainerAroundSSND(from: data) else { return nil }
            sound = data[parts.leading.count..<(data.count - parts.trailing.count)]
        case .dsfTrailingID3:
            let parts = try RIFFAndDSDCodec.extractDSFAroundSound(from: data)
            sound = data[parts.header.count..<(data.count - parts.trailing.count)]
        case .mp3LeadingTrailing, .apeTrailing, .mp4Udta, .wavTagChunks, .aiffTagChunks, .wholeFile:
            return nil
        }
        // The beginning, the end and the length are enough, also for a file of a gigabyte.
        var hash = SHA256()
        hash.update(data: sound.prefix(64 * 1024))
        hash.update(data: sound.suffix(64 * 1024))
        return Data(hash.finalize()) + BinaryEncode.uint64LE(UInt64(sound.count))
    }

    /// Whether a copy of a whole file and the file now have the same sound. True also where that cannot be told.
    private static func hasSameSound(_ copy: Data, _ now: Data, fileExtension: String) -> Bool {
        switch MetadataIO.detectFormat(data: copy, fileExtension: fileExtension) {
        case .aac, .alac:
            return MP4TagCodec.soundBoxes(in: copy) == MP4TagCodec.soundBoxes(in: now)
        case .wavpack, .ape:
            // Where the tags begin is not always clear in such a file, but where the sound begins is.
            let length = min(APEv2Codec.locateTrailingTagStart(in: copy), APEv2Codec.locateTrailingTagStart(in: now), 64 * 1024)
            return copy.prefix(length) == now.prefix(length)
        default:
            return true
        }
    }

    private static func digest(_ parts: [Data]) -> Data {
        var hash = SHA256()
        for part in parts {
            hash.update(data: BinaryEncode.uint64LE(UInt64(part.count)))
            hash.update(data: part)
        }
        return Data(hash.finalize())
    }

    /// Tells whether the tags are still the ones an edit left. The padding of a FLAC does not count.
    private static func tagMark(of data: Data, fileExtension: String, in kind: TagRegionBackupPayload.Kind) throws -> Data? {
        // Such a file cannot be put together again from its parts, so nothing in it may be different.
        if kind == .wholeFile { return digest([data]) }
        guard let regions = try tagRegions(of: data, fileExtension: fileExtension) else { return nil }
        if regions.kind == .flacHeader { return try digest(FLACVorbisCodec.blocksWithoutPadding(in: data)) }
        return digest([regions.leadingBytes, regions.trailingBytes])
    }

    private static func pictureMark(_ pictures: [EmbeddedArtwork]) -> Data {
        digest(pictures.flatMap { [Data($0.kind.rawValue.utf8), $0.data] })
    }

    /// Writes into the backup what the edit makes of the file, so that undo can later leave alone what came after it.
    /// Of a FLAC `edited` only holds the header.
    private static func noteEdit(_ edited: Data, of url: URL, in payload: inout TagRegionBackupPayload) throws {
        var (track, pictures) = try MetadataIO.readTrack(data: edited, at: url)
        track.waveformPeaks = []
        payload.edited = try JSONEncoder().encode(track)
        payload.picturesAfter = pictureMark(pictures)
        payload.after = try tagMark(of: edited, fileExtension: url.pathExtension, in: payload.kind)
    }

    private static func noteURL(besideCopy copy: URL) -> URL {
        copy.deletingPathExtension().appendingPathExtension("sktagnote")
    }

    private static func writeNote(on edited: Data, of url: URL, besideCopy copy: URL, isRawEdit: Bool = false) throws {
        var note = TagRegionBackupPayload(kind: .wholeFile)
        note.isRawEdit = isRawEdit
        try noteEdit(edited, of: url, in: &note)
        try encodeTagRegionBackup(note).write(to: noteURL(besideCopy: copy), options: [.atomic])
    }

    private static func wholeFileBackup(_ bytes: Data, at copy: URL) -> TagRegionBackupPayload {
        var backup = (try? Data(contentsOf: noteURL(besideCopy: copy))).flatMap(decodeTagRegionBackupIfValid)
            ?? TagRegionBackupPayload(kind: .wholeFile)
        backup.leadingBytes = bytes
        return backup
    }

    /// Notes in the backup of `snapshot` what an edit of raw frames makes of the file, before the file is written.
    func noteRawEdit(_ edited: Data, of url: URL, in snapshot: TagSnapshot) throws {
        guard let backup = snapshot.rawTagBackupPath.map({ URL(fileURLWithPath: $0) }) else { return }
        guard backup.pathExtension == "sktagbak" else {
            return try Self.writeNote(on: edited, of: url, besideCopy: backup, isRawEdit: true)
        }
        guard var payload = Self.decodeTagRegionBackupIfValid(try Data(contentsOf: backup)) else { return }
        payload.isRawEdit = true
        try Self.noteEdit(edited, of: url, in: &payload)
        try Self.encodeTagRegionBackup(payload).write(to: backup, options: [.atomic])
    }

    /// The tags were changed again after this edit, here or in another app. Then only what this edit changed goes back, and
    /// only where it is still what the edit wrote. Returns false when the tags are as the edit left them.
    private static func takeBackOnlyThisEdit(
        _ payload: TagRegionBackupPayload, from currentData: Data, at url: URL, ifStill stamp: FileStamp?
    ) throws -> Bool {
        guard let after = payload.after, try tagMark(of: currentData, fileExtension: url.pathExtension, in: payload.kind) != after,
              let edited = try payload.edited.map({ try JSONDecoder().decodeStored(Track.self, from: $0) }) else { return false }
        let fileBefore = try payload.kind == .flacHeader ? payload.leadingBytes : restoredFile(payload, from: currentData)
        let (before, picturesBefore) = try MetadataIO.readTrack(data: fileBefore, at: url)
        let (now, picturesNow) = try MetadataIO.readTrack(data: currentData, at: url)
        let kept = overlayDiff(base: edited, updated: now, onto: before)
        let pictures = pictureMark(picturesNow) == payload.picturesAfter ? picturesBefore : picturesNow
        if payload.isRawEdit == true, payload.kind != .wholeFile {
            // The old frames as they were, and on top of them what came later.
            let whole = try payload.kind == .flacHeader ? SongFileBytes.whole(url) : currentData
            try atomicReplace(at: url, with: MetadataIO.serializeUpdatedFile(
                originalData: restoredFile(payload, from: whole), fileExtension: url.pathExtension, track: kept, artworks: pictures
            ), ifStill: stamp)
            return true
        }
        let target = overlayDiff(base: now, updated: kept, onto: now)
        guard target != now || pictures != picturesNow else { return true }
        if payload.kind == .flacHeader {
            _ = try FLACVorbisCodec.writeFLACInPlaceIfPossible(at: url, track: target, artworks: pictures, ifStill: stamp)
        } else {
            try atomicReplace(at: url, with: MetadataIO.serializeUpdatedFile(
                originalData: currentData, fileExtension: url.pathExtension, track: target, artworks: pictures
            ), ifStill: stamp)
        }
        return true
    }

    private static func requireSameSound(_ payload: TagRegionBackupPayload, in currentData: Data, name: String) throws {
        let isSame: Bool
        if let sound = payload.sound {
            isSame = try soundMark(payload.kind, in: currentData) == sound
        } else if payload.kind == .wholeFile {
            isSame = hasSameSound(payload.leadingBytes, currentData, fileExtension: (name as NSString).pathExtension)
        } else if payload.kind == .flacHeader {
            isSame = FLACVorbisCodec.streamInfo(in: payload.leadingBytes) == FLACVorbisCodec.streamInfo(in: currentData)
        } else {
            isSame = true
        }
        guard !isSame else { return }
        throw HoldsAnotherRecording(name: name)
    }

    private struct HoldsAnotherRecording: LocalizedError {
        let name: String
        var errorDescription: String? {
            String(localized: "“\(name)” holds another recording since this edit. The file was left as it is.")
        }
    }

    private static func tagRegions(of data: Data, fileExtension: String) throws -> TagRegionBackupPayload? {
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
            guard let parts = MP4TagCodec.extractContainerAroundMdat(from: data) else {
                return nil
            }
            return TagRegionBackupPayload(
                kind: .mp4ContainerAroundMdat,
                leadingBytes: parts.leading,
                trailingBytes: parts.trailing
            )
        case .wav:
            guard let parts = RIFFAndDSDCodec.extractWAVContainerAroundData(from: data) else {
                return nil
            }
            return TagRegionBackupPayload(
                kind: .wavAroundData,
                leadingBytes: parts.leading,
                trailingBytes: parts.trailing
            )
        case .aiff:
            guard let parts = RIFFAndDSDCodec.extractAIFFContainerAroundSSND(from: data) else {
                return nil
            }
            return TagRegionBackupPayload(
                kind: .aiffAroundSSND,
                leadingBytes: parts.leading,
                trailingBytes: parts.trailing
            )
        case .dsf:
            let parts = try RIFFAndDSDCodec.extractDSFAroundSound(from: data)
            return TagRegionBackupPayload(
                kind: .dsfTrailingID3,
                leadingBytes: parts.header,
                trailingBytes: parts.trailing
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
        let targetURL = realFile(targetURL)
        let stamp = FileStamp(of: targetURL)
        // Of a FLAC only the header is looked at, the music is copied in pieces.
        let currentData = try payload.kind == .flacHeader ? SongFileBytes.load(targetURL) : SongFileBytes.whole(targetURL)
        try requireSameSound(payload, in: currentData, name: targetURL.lastPathComponent)
        if try takeBackOnlyThisEdit(payload, from: currentData, at: targetURL, ifStill: stamp) { return }
        switch payload.kind {
        case .flacHeader:
            let currentAudioStart = try FLACVorbisCodec.locateAudioStartOffset(in: currentData)
            if payload.leadingBytes.count == currentAudioStart {
                // Fast APFS CoW in-place prefix splice without copying audio payload
                let fm = FileManager.default
                let tmpURL = temporarySiblingURL(for: targetURL, marker: "sk-restore")
                defer { try? fm.removeItem(at: tmpURL) }
                try fm.copyItem(at: targetURL, to: tmpURL)
                Self.unlock(tmpURL)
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
                try stamp?.check(targetURL)
                _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL, backupItemName: nil, options: [])
            } else {
                let tmpURL = temporarySiblingURL(for: targetURL, marker: "sk-restore")
                defer { try? FileManager.default.removeItem(at: tmpURL) }
                try SongFileBytes.write(payload.leadingBytes, andRestOf: targetURL, from: currentAudioStart, to: tmpURL)
                DriveFlush.keepOrder(tmpURL)
                try stamp?.check(targetURL)
                _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tmpURL, backupItemName: nil, options: [])
            }
        default:
            try atomicReplace(at: targetURL, with: restoredFile(payload, from: currentData), ifStill: stamp)
        }
    }

    /// The whole file as it was, from its bytes now and what was kept of it.
    private static func restoredFile(_ payload: TagRegionBackupPayload, from currentData: Data) throws -> Data {
        switch payload.kind {
        case .wholeFile:
            return payload.leadingBytes
        case .flacHeader:
            var restored = payload.leadingBytes
            restored.append(currentData[(try FLACVorbisCodec.locateAudioStartOffset(in: currentData))...])
            return restored
        case .mp3LeadingTrailing:
            let (curLeadEnd, curTrailStart) = ID3TagCodec.locateMP3TagRegions(in: currentData)
            let audioSlice = curLeadEnd < curTrailStart ? currentData[curLeadEnd..<curTrailStart] : Data()
            var restored = Data(capacity: payload.leadingBytes.count + audioSlice.count + payload.trailingBytes.count)
            restored.append(payload.leadingBytes)
            restored.append(audioSlice)
            restored.append(payload.trailingBytes)
            return restored
        case .mp4Udta:
            return try MP4TagCodec.spliceUdtaAtom(
                into: currentData,
                hadUdta: payload.hadUdta,
                udtaBytes: payload.leadingBytes
            )
        case .mp4ContainerAroundMdat:
            return try MP4TagCodec.spliceContainerAroundMdat(
                into: currentData,
                leading: payload.leadingBytes,
                trailing: payload.trailingBytes
            )
        case .wavTagChunks:
            return try RIFFAndDSDCodec.spliceWAVTagChunks(
                into: currentData,
                tagChunks: payload.trailingBytes
            )
        case .wavAroundData:
            return try RIFFAndDSDCodec.spliceWAVContainerAroundData(
                into: currentData,
                leading: payload.leadingBytes,
                trailing: payload.trailingBytes
            )
        case .aiffTagChunks:
            return try RIFFAndDSDCodec.spliceAIFFTagChunks(
                into: currentData,
                tagChunks: payload.trailingBytes
            )
        case .aiffAroundSSND:
            return try RIFFAndDSDCodec.spliceAIFFContainerAroundSSND(
                into: currentData,
                leading: payload.leadingBytes,
                trailing: payload.trailingBytes
            )
        case .dsfTrailingID3:
            return try RIFFAndDSDCodec.spliceDSFAroundSound(
                into: currentData,
                header: payload.leadingBytes,
                trailing: payload.trailingBytes
            )
        case .apeTrailing:
            let curTrailStart = APEv2Codec.locateTrailingTagStart(in: currentData)
            var restored = Data(capacity: curTrailStart + payload.trailingBytes.count)
            restored.append(currentData[0..<curTrailStart])
            restored.append(payload.trailingBytes)
            return restored
        case .oggHeaderPages:
            return try OggOpusCodec.spliceHeaderPagesBackup(
                into: currentData,
                headerBytes: payload.leadingBytes,
                nextAudioSequence: payload.nextAudioSequence
            )
        }
    }

    /// Whether undo would bring back exactly the file there is now. It may not when the headers of a file contradict each
    /// other; then a copy of the whole file is kept. Very large files are not checked, they would need too much memory.
    private static func canRestore(_ original: Data, from payload: TagRegionBackupPayload, after updated: Data) -> Bool {
        guard (try? soundMark(payload.kind, in: updated)) == payload.sound else { return false }
        guard original.count < 256 * 1_048_576 else { return true }
        return (try? restoredFile(payload, from: updated)) == original
    }

    // MARK: - Diff Overlay Helper

    /// Lyrics text is left out of list rows, which only carry `hasLyricsFlag`. Missing text there does not mean "no lyrics".
    private static func omitsLyrics(_ track: Track) -> Bool {
        track.hasLyricsFlag == true && track.lyricsPlain == nil && track.lyricsSyncedLRC == nil
    }

    private static func keepOmittedLyrics(in track: inout Track, from diskTrack: Track) {
        guard omitsLyrics(track) else { return }
        track.lyricsPlain = diskTrack.lyricsPlain
        track.lyricsSyncedLRC = diskTrack.lyricsSyncedLRC
    }

    /// Returns `diskTrack` with only the fields that differ between `base` and `updated` changed.
    public static func overlayDiff(base: Track, updated: Track, onto diskTrack: Track) -> Track {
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

        if Track.diffEditableFields(from: base, to: updated).contains(TrackMetadataField.lyrics.rawValue) {
            let replacesAll = omitsLyrics(base)
            if replacesAll || updated.lyricsPlain != base.lyricsPlain { merged.lyricsPlain = updated.lyricsPlain }
            if replacesAll || updated.lyricsSyncedLRC != base.lyricsSyncedLRC { merged.lyricsSyncedLRC = updated.lyricsSyncedLRC }
        }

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
    public static func reconcilingReleaseDateWithEditedYear(_ track: Track, previous: Track) -> Track {
        guard track.year != previous.year, track.releaseDate == previous.releaseDate else { return track }
        var reconciled = track
        reconciled.moveReleaseDateToYear()
        return reconciled
    }

    /// Returns true if `fileName` is an atomic-write temporary file created by SonoKeep
    /// (`*.sktmp` or `.filename.sk-tmp-<UUID>` / `.sk-restore-<UUID>` / `.tmp-<UUID>`).
    /// NEVER matches real user audio files, `.sktagbak` snapshots, or case-swap rename intermediates
    /// (`.sk-undo-`, `.sk-case-swap-`, `.mb-case-`, `.mb-undo-`).
    public static func isAtomicTempFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty else { return false }
        // #2: Case-only rename intermediates hold the ONLY live copy of a song — never treat as disposable temp files!
        if fileName.contains(".sk-undo-")
            || fileName.contains(".sk-case-swap-")
            || fileName.contains(".mb-case-")
            || fileName.contains(".mb-undo-") {
            return false
        }
        if fileName.hasSuffix(".sktmp") {
            return true
        }
        guard fileName.hasPrefix(".") else { return false }
        let markers = [".sk-tmp-", ".sk-restore-", ".tmp-"]
        for marker in markers {
            if let range = fileName.range(of: marker, options: .backwards) {
                let tail = String(fileName[range.upperBound...])
                if UUID(uuidString: tail) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// If `fileName` is an orphaned case-swap intermediate left behind by a crash between the two
    /// case-only renames (`.<origName>.sk-case-swap-<UUID>`, `.sk-undo-<UUID>`, `.mb-case-<UUID>`, `.mb-undo-<UUID>`),
    /// returns `<origName>` so startup recovery can restore the file instead of deleting it.
    public static func recoveredOriginalNameForCaseSwapIntermediate(_ fileName: String) -> String? {
        guard fileName.hasPrefix(".") else { return nil }
        let markers = [".sk-case-swap-", ".sk-undo-", ".mb-case-", ".mb-undo-"]
        let strippedDot = String(fileName.dropFirst())
        let cleaned = strippedDot.hasSuffix(".sktmp") ? String(strippedDot.dropLast(".sktmp".count)) : strippedDot
        for marker in markers {
            if let range = cleaned.range(of: marker, options: .backwards) {
                let tail = String(cleaned[range.upperBound...])
                if UUID(uuidString: tail) != nil {
                    let original = String(cleaned[..<range.lowerBound])
                    return original.isEmpty ? nil : original
                }
            }
        }
        return nil
    }

    /// Safely sweeps leftover SonoKeep atomic-write temp files (`.sktmp`, `.sk-tmp-<UUID>`, `.sk-restore-<UUID>`)
    /// inside the given directories without ever touching user audio files, symlinks, or directories.
    /// Any orphaned case-swap intermediates are RECOVERED back to their visible filename instead of deleted (#2).
    @discardableResult
    public static func sweepLeftoverTempFiles(
        in directories: [URL],
        minimumAgeSeconds: TimeInterval = 0
    ) -> Int {
        let fm = FileManager.default
        let skippedDirectoryNames: Set<String> = [
            ".git", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems"
        ]
        var seenDirs: Set<String> = []
        var removedCount = 0
        let cutoffDate = minimumAgeSeconds > 0 ? Date().addingTimeInterval(-minimumAgeSeconds) : nil

        for dir in directories {
            let stdDir = dir.standardizedFileURL
            guard seenDirs.insert(stdDir.path).inserted else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: stdDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let enumerator = fm.enumerator(
                at: stdDir,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .isDirectoryKey,
                    .contentModificationDateKey
                ],
                options: []
            ) else { continue }

            for case let itemURL as URL in enumerator {
                let name = itemURL.lastPathComponent
                let vals = try? itemURL.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .isDirectoryKey,
                    .contentModificationDateKey
                ])
                if vals?.isDirectory == true {
                    if skippedDirectoryNames.contains(name) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }

                // #2: Recover orphaned case-swap files instead of deleting them!
                if let recoveredName = recoveredOriginalNameForCaseSwapIntermediate(name) {
                    let recoveredURL = itemURL.deletingLastPathComponent().appendingPathComponent(recoveredName)
                    if !fm.fileExists(atPath: recoveredURL.path) {
                        try? fm.moveItem(at: itemURL, to: recoveredURL)
                    }
                    continue
                }

                guard isAtomicTempFileName(name) else { continue }
                if let cutoffDate, let mtime = vals?.contentModificationDate, mtime > cutoffDate {
                    continue
                }
                if (try? fm.removeItem(at: itemURL)) != nil {
                    removedCount += 1
                }
            }
        }
        return removedCount
    }

    /// Convenience sweeper targeting managed library directories plus this writer's `snapshotDirectory`.
    @discardableResult
    public func sweepLeftoverTempFiles(
        managedDirectories: [URL],
        minimumAgeSeconds: TimeInterval = 0
    ) -> Int {
        Self.sweepLeftoverTempFiles(
            in: managedDirectories + [snapshotDirectory],
            minimumAgeSeconds: minimumAgeSeconds
        )
    }

    /// Hidden temporary file next to `targetURL`. Long names are shortened to stay within the 255-byte limit.
    internal static func temporarySiblingURL(for targetURL: URL, marker: String = "sk-tmp") -> URL {
        let name = String(decoding: targetURL.lastPathComponent.utf8.prefix(180), as: UTF8.self)
        return targetURL.deletingLastPathComponent()
            .appendingPathComponent(".\(name).\(marker)-\(UUID().uuidString).sktmp")
    }

    /// The song itself where the library has a link to it. A copy of a link is only another link, no backup, and a new file
    /// in place of the link would leave the song as it was.
    static func realFile(_ url: URL) -> URL {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK, let real = realpath(url.path, nil) else { return url }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real))
    }

    /// The name a file has for a moment while only the capitals of its name change. Long names are shortened, but keep their
    /// ending: after a crash in that moment the file gets this name back, without the dot and the marker.
    static func renameStepURL(for url: URL, marker: String) -> URL {
        let tail = ".\(marker)-\(UUID().uuidString)"
        var name = url.lastPathComponent
        if name.utf8.count + tail.utf8.count + 1 > 255 {
            let ending = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
            var stem = url.deletingPathExtension().lastPathComponent
            while !stem.isEmpty, (stem + ending).utf8.count + tail.utf8.count + 1 > 255 { stem.removeLast() }
            name = stem + ending
        }
        return url.deletingLastPathComponent().appendingPathComponent(".\(name)\(tail)")
    }

    /// The copy of a song that is locked in the Finder is locked too, and could not even be deleted again. The song itself
    /// keeps its lock, so it is not replaced.
    static func unlock(_ copy: URL) {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: copy.path)
    }

    /// Writes raw data atomically to an existing file path via a sibling temp file + `replaceItemAt`.
    public static func atomicReplace(at targetURL: URL, with data: Data) throws {
        try atomicReplace(at: targetURL, with: data, ifStill: nil)
    }

    /// Size and time of a file, to notice that another app has written to it.
    struct FileStamp: Equatable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        /// Nil when there is no file.
        init?(of url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            size = Int64(info.st_size)
            #if canImport(Darwin)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            #else
            seconds = info.st_mtim.tv_sec
            nanoseconds = info.st_mtim.tv_nsec
            #endif
        }

        func check(_ url: URL) throws {
            guard FileStamp(of: url) != self else { return }
            throw FileChangedMeanwhile(name: url.lastPathComponent, isGone: !FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// The file was replaced, written to or taken away while its new tags were prepared. It is left as it is now.
    struct FileChangedMeanwhile: LocalizedError {
        let name: String
        var isGone = false

        var errorDescription: String? {
            let reason = isGone ? CocoaError(.fileNoSuchFile) : CocoaError(.fileWriteUnknown)
            return String(localized: "Atomic write failed for \(name): \(reason.localizedDescription)")
        }
    }

    static func atomicReplace(at targetURL: URL, with data: Data, ifStill stamp: FileStamp?) throws {
        let fm = FileManager.default
        let targetURL = realFile(targetURL)
        let tempURL = temporarySiblingURL(for: targetURL)
        do {
            try data.write(to: tempURL, options: [.atomic])
            DriveFlush.keepOrder(tempURL)
            try stamp?.check(targetURL)
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
        } catch let changed as FileChangedMeanwhile {
            try? fm.removeItem(at: tempURL)
            throw changed
        } catch {
            try? fm.removeItem(at: tempURL)
            throw SonoKeepError.tagWriteFailure(String(localized: "Atomic write failed for \(targetURL.lastPathComponent): \(error.localizedDescription)"))
        }
    }
}
