import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import os
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepSync

@MainActor
extension AppState {
    // MARK: - Tag Writing, Snapshots & Undo

    /// True when the user is still in default read-only mode and has not yet answered the one-time
    /// first-edit policy prompt.
    public var shouldPromptForFirstTagEdit: Bool {
        let effectivePrefs = primaryState?.preferences ?? preferences
        return effectivePrefs.tagWritePolicy == .neverModifyFiles
            && !effectivePrefs.hasAnsweredFirstTagEditPrompt
    }

    /// Entry point for UI-initiated tag edits (Inspector, Tag Workbench). On the user's first edit in
    /// read-only mode, stages `pendingFirstTagEditPrompt` once so the user chooses between keeping edits
    /// inside SonoKeep or enabling Safe Tag Writing with `.sktagbak` rollback backups.
    @discardableResult
    public func requestTagEditCommit(
        updatedTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit] = [:],
        fileMoves: [FileMoveRecord] = [],
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) async -> TagEditCommitOutcome {
        guard !updatedTracks.isEmpty else {
            onComplete?(false)
            return .committed(false)
        }
        let rootState = primaryState ?? self
        guard !rootState.isSwitchingLibrary else {
            onComplete?(false)
            return .committed(false)
        }
        if shouldPromptForFirstTagEdit {
            // L6: Do not clobber an already-pending first-edit prompt or orphan its completion handler.
            if pendingFirstTagEditPrompt != nil {
                onComplete?(false)
                return .committed(false)
            }
            pendingFirstTagEditCompletion = onComplete
            pendingFirstTagEditPrompt = PendingFirstTagEditPrompt(
                updatedTracks: updatedTracks,
                operationName: operationName,
                artworkEdits: artworkEdits,
                fileMoves: fileMoves,
                libraryGeneration: rootState.activeLibraryGeneration
            )
            return .awaitingPolicyChoice
        }
        let ok = await commitTagEdits(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworkEdits: artworkEdits,
            fileMoves: fileMoves
        )
        onComplete?(ok)
        return .committed(ok)
    }

    /// Resolves the staged first-edit tag policy prompt, persists the user's choice so it is not asked
    /// again, and commits the staged edit unless cancelled or invalidated by a library switch.
    @discardableResult
    public func resolveFirstTagEditPrompt(choice: FirstTagEditPolicyChoice) async -> Bool {
        guard let pending = pendingFirstTagEditPrompt else { return false }
        let completion = pendingFirstTagEditCompletion
        pendingFirstTagEditPrompt = nil
        pendingFirstTagEditCompletion = nil

        let rootState = primaryState ?? self
        guard pending.libraryGeneration == rootState.activeLibraryGeneration,
              !rootState.isSwitchingLibrary else {
            completion?(false)
            return false
        }

        switch choice {
        case .cancel:
            completion?(false)
            return false
        case .keepInSonoKeepOnly:
            if let primary = primaryState {
                primary.preferences.tagWritePolicy = .neverModifyFiles
                primary.preferences.hasAnsweredFirstTagEditPrompt = true
                primary.savePreferences()
            }
            preferences.tagWritePolicy = .neverModifyFiles
            preferences.hasAnsweredFirstTagEditPrompt = true
            savePreferences()
        case .turnOnSafeTagWriting:
            if let primary = primaryState {
                primary.preferences.tagWritePolicy = .canWriteTags
                primary.preferences.hasAnsweredFirstTagEditPrompt = true
                primary.savePreferences()
            }
            preferences.tagWritePolicy = .canWriteTags
            preferences.hasAnsweredFirstTagEditPrompt = true
            savePreferences()
        }

        let ok = await commitTagEdits(
            updatedTracks: pending.updatedTracks,
            operationName: pending.operationName,
            artworkEdits: pending.artworkEdits,
            fileMoves: pending.fileMoves
        )
        completion?(ok)
        return ok
    }

    public func commitTagEdits(
        updatedTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit] = [:],
        fileMoves: [FileMoveRecord] = []
    ) async -> Bool {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            let result = await primary.commitTagEditsInternal(
                updatedTracks: updatedTracks,
                operationName: operationName,
                artworkEdits: artworkEdits,
                fileMoves: fileMoves,
                suppressToast: true,
                undoManager: initiatingUndo
            )
            if result.success {
                showToast(operationName, detail: result.detail)
            } else if let err = result.errorMessage {
                showToast(String(localized: "Tag Write Failed"), detail: err, isError: true)
            }
            return result.success
        }
        let result = await commitTagEditsInternal(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworkEdits: artworkEdits,
            fileMoves: fileMoves,
            suppressToast: false,
            undoManager: initiatingUndo
        )
        return result.success
    }

    /// Persists synced LRC lyrics into the active library database without modifying any files on disk
    /// (used when saving from Lyrics Sync Studio in Read-Only Library Mode, or keeping library state
    /// synchronized after writing a sidecar file).
    /// Preserves existing plain lyrics (including any sidecar `.txt` or embedded plain lyrics when
    /// `plainText` is omitted), updates FTS/in-memory state, and records an undoable transaction.
    @discardableResult
    public func saveSyncedLyricsToLibrary(
        _ renderedLRC: String,
        plainText: String? = nil,
        for track: Track
    ) async -> Bool {
        let cleanSynced = renderedLRC.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSynced.isEmpty else { return false }
        let targetState = primaryState ?? self
        guard let row = await targetState.rowToEdit(track) else {
            showSongIsGone(track)
            return false
        }
        var updated = row
        updated.lyricsSyncedLRC = cleanSynced
        let existingPlain = row.lyricsPlain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingPlain.isEmpty {
            let providedPlain = plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !providedPlain.isEmpty {
                updated.lyricsPlain = providedPlain
            } else {
                let audioURL = URL(fileURLWithPath: row.filePath)
                let diskPlain = await Task.detached(priority: .userInitiated) {
                    Self.existingPlainLyricsOnDisk(for: audioURL)
                }.value
                if let diskPlain, !diskPlain.isEmpty {
                    updated.lyricsPlain = diskPlain
                } else {
                    updated.lyricsPlain = LyricsManager.stripTimestamps(from: cleanSynced)
                }
            }
        }
        updated.hasLyricsFlag = true
        return await saveLyricsInLibrary(of: updated, operationName: String(localized: "Saved Synced Lyrics"))
    }

    /// Saves the lyrics of `row` in the library only. Says why when that failed.
    private func saveLyricsInLibrary(of row: Track, operationName: String) async -> Bool {
        let result = await (primaryState ?? self).commitTagEditsInternal(
            updatedTracks: [row],
            operationName: operationName,
            artworkEdits: [:],
            fileMoves: [],
            forceLibraryOnly: true,
            suppressToast: true,
            undoManager: self.undoManager
        )
        if !result.success {
            showToast(String(localized: "Save Failed"), detail: result.errorMessage, isError: true)
        }
        return result.success
    }

    /// Writes a lyrics sidecar file (`.lrc` when synced lyrics are present, otherwise `.txt`) beside `track`
    /// under the active `tagWritePolicy` AND persists the updated lyrics into the library database so
    /// `loadLyrics(for:)` immediately reflects the newly saved sidecar instead of stale database values.
    /// With `replacingPlainText` both texts come from the lyrics editor: what was corrected there is newer than the plain
    /// lyrics stored before. `isInLibrary` is false when the file was written but the library could not be saved; the
    /// reason was shown then.
    @discardableResult
    public func saveSidecarAndLibraryLyrics(
        _ lyrics: LyricsData,
        for track: Track,
        replacingPlainText: Bool = false
    ) async throws -> (file: URL, isInLibrary: Bool) {
        let targetState = primaryState ?? self
        let policy = targetState.preferences.tagWritePolicy
        let audioURL = URL(fileURLWithPath: track.filePath)
        let writtenURL = try await Task.detached(priority: .userInitiated) {
            try LyricsManager.writeSidecarLyrics(lyrics, for: audioURL, policy: policy)
        }.value

        let cleanSynced = lyrics.syncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanPlain = lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanSynced.isEmpty, !replacingPlainText {
            let isSaved = await saveSyncedLyricsToLibrary(
                cleanSynced,
                plainText: cleanPlain.isEmpty ? nil : cleanPlain,
                for: track
            )
            return (writtenURL, isSaved)
        }
        guard var updated = await targetState.rowToEdit(track) else {
            showSongIsGone(track)
            return (writtenURL, false)
        }
        // Timed lyrics that were erased in the editor, or replaced by text without times, are gone too.
        if !cleanSynced.isEmpty || replacingPlainText { updated.lyricsSyncedLRC = cleanSynced.isEmpty ? nil : cleanSynced }
        updated.lyricsPlain = cleanPlain.isEmpty ? LyricsManager.stripTimestamps(from: cleanSynced) : cleanPlain
        updated.hasLyricsFlag = true
        let isSaved = await saveLyricsInLibrary(of: updated, operationName: String(localized: "Lyrics Sidecar Saved"))
        return (writtenURL, isSaved)
    }

    /// Reads any existing `.txt` sidecar or embedded plain lyrics on disk without deriving from an old `.lrc`.
    private nonisolated static func existingPlainLyricsOnDisk(for audioURL: URL) -> String? {
        let txtURL = audioURL.deletingPathExtension().appendingPathExtension("txt")
        if FileManager.default.fileExists(atPath: txtURL.path),
           let content = try? TextEncodingDetector.text(of: txtURL) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let embedded = try? MetadataIO.readTrack(at: audioURL).track.lyricsPlain {
            let trimmed = embedded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Applies a confirmed cover candidate to the scoped tracks.
    /// In read-only mode (`tagWritePolicy == .neverModifyFiles`), saves strictly inside SQLite (`artwork_cache` + `tracks.artwork_hash`),
    /// NEVER modifies audio files on disk, invalidates `ArtworkImageCache`, and records an undoable transaction with toast Undo + UndoManager support.
    @discardableResult
    public func applyCoverCandidate(
        _ candidate: CoverMatchCandidate,
        scope: CoverTargetScope,
        embedIntoFiles: Bool? = nil,
        operationName: String? = nil
    ) async -> TagEditTransaction? {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            let result = await primary.applyCoverCandidateInternal(
                candidate,
                scope: scope,
                embedIntoFiles: embedIntoFiles,
                operationName: operationName,
                suppressToast: true,
                undoManager: initiatingUndo
            )
            if let tx = result.transaction {
                showToast(
                    result.toastTitle,
                    detail: result.toastDetail,
                    actionTitle: String(localized: "Undo"),
                    durationSeconds: 6.0
                ) { [weak self] in
                    self?.undoToastTransaction(tx, undoManager: initiatingUndo)
                }
            } else if let err = result.errorMessage {
                showToast(String(localized: "Cover Update Failed"), detail: err, isError: true)
            }
            return result.transaction
        }
        let result = await applyCoverCandidateInternal(
            candidate,
            scope: scope,
            embedIntoFiles: embedIntoFiles,
            operationName: operationName,
            suppressToast: false,
            undoManager: initiatingUndo
        )
        return result.transaction
    }

    func applyCoverCandidateInternal(
        _ candidate: CoverMatchCandidate,
        scope: CoverTargetScope,
        embedIntoFiles: Bool?,
        operationName: String?,
        suppressToast: Bool,
        undoManager: UndoManager?
    ) async -> (transaction: TagEditTransaction?, toastTitle: String, toastDetail: String, errorMessage: String?) {
        // `allTracks` is empty in a large library, so look the targets up in the database there.
        let candidates: [Track]
        switch scope {
        case .tracks(let ids):
            candidates = await resolveFullTracks(ids: ids)
        case .album(let album, _):
            candidates = allTracks.isEmpty
                ? ((try? await database.fetchTracks(matchingAlbum: album)) ?? [])
                : allTracks
        }
        let targetIDs = CoverTargetResolver.resolveTrackIDs(for: scope, in: candidates)
        guard !targetIDs.isEmpty else {
            let err = String(localized: "No matching tracks found for this cover.")
            if !suppressToast {
                showToast(String(localized: "Cover Update Failed"), detail: err, isError: true)
            }
            return (nil, "", "", err)
        }
        guard let info = ArtworkManager.inspectImage(candidate.imageData) else {
            let err = String(localized: "Selected cover is not a valid image.")
            if !suppressToast {
                showToast(String(localized: "Cover Update Failed"), detail: err, isError: true)
            }
            return (nil, "", "", err)
        }

        // Security invariant: never touch audio files on disk while in read-only mode.
        let shouldEmbedOnDisk = (preferences.tagWritePolicy == .canWriteTags) && (embedIntoFiles ?? true)

        do {
            try await database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: candidate.imageData
            )
        } catch {
            let err = String(localized: "Failed to save cover in SonoKeep cache: \(error.plainText)")
            if !suppressToast {
                showToast(String(localized: "Cover Update Failed"), detail: err, isError: true)
            }
            return (nil, "", "", err)
        }

        let embeddedArt = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: info.mimeType,
            width: info.width,
            height: info.height,
            data: candidate.imageData
        )
        var updatedTracks: [Track] = []
        var artworkEdits: [UUID: EmbeddedArtworkEdit] = [:]
        updatedTracks.reserveCapacity(targetIDs.count)

        let resolvedTargets = await resolveFullTracks(ids: targetIDs)
        let targetsByID = Dictionary(
            resolvedTargets.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for tid in targetIDs {
            guard var track = targetsByID[tid] else { continue }
            track.artworkHash = info.sha256
            track.artworkWidth = info.width
            track.artworkHeight = info.height
            track.hasFrontCover = true
            if !shouldEmbedOnDisk {
                track.userEditedFields.insert(TrackMetadataField.artwork.rawValue)
            }
            updatedTracks.append(track)
            artworkEdits[tid] = .replace(embeddedArt)
        }

        guard !updatedTracks.isEmpty else {
            return (nil, "", "", String(localized: "No target tracks available."))
        }

        let resolvedOpName = operationName ?? String(localized: "Set Cover Art (\(updatedTracks.count))")
        let commit = await commitTagEditsInternal(
            updatedTracks: updatedTracks,
            operationName: resolvedOpName,
            artworkEdits: artworkEdits,
            fileMoves: [],
            forceLibraryOnly: !shouldEmbedOnDisk,
            suppressToast: true,
            undoManager: undoManager
        )
        guard commit.success, let tx = commit.transaction else {
            if !suppressToast, let err = commit.errorMessage {
                showToast(String(localized: "Cover Update Failed"), detail: err, isError: true)
            }
            return (nil, "", "", commit.errorMessage)
        }

        let toastTitle = shouldEmbedOnDisk ? String(localized: "Cover Embedded") : String(localized: "Cover Updated")
        let toastDetail = shouldEmbedOnDisk
            ? String(localized: "Updated \(countText(updatedTracks.count, "track"))")
            : CoverArtWorkflowNotice.readOnlySaved

        if !suppressToast {
            showToast(
                toastTitle,
                detail: toastDetail,
                actionTitle: String(localized: "Undo"),
                durationSeconds: 6.0
            ) { [weak self] in
                self?.undoToastTransaction(tx, undoManager: undoManager)
            }
        }
        return (tx, toastTitle, toastDetail, nil)
    }

    /// Edits of more songs than this are worked out away from the main thread.
    nonisolated static let longEdit = 500

    /// Runs `work` here at once, or for very many songs away from the main thread.
    static func workedOut<Result: Sendable>(awayFromMain: Bool, _ work: @escaping @Sendable () -> Result) async -> Result {
        awayFromMain ? await Task.detached(priority: .userInitiated, operation: work).value : work()
    }

    /// Copies in memory of the songs in `ids` that `found` does not have.
    func rowsInMemory(of ids: [UUID], besides found: [Track]) -> [Track] {
        guard found.count < ids.count else { return [] }
        let known = Set(found.indices.map { found[$0].id })
        return ids.filter { !known.contains($0) }.compactMap { tracksByID[$0] ?? queueTracksByID[$0] ?? resolvedTrackCache[$0] }
    }

    func commitTagEditsInternal(
        updatedTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit],
        fileMoves: [FileMoveRecord],
        forceLibraryOnly: Bool = false,
        suppressToast: Bool,
        undoManager: UndoManager?
    ) async -> (success: Bool, detail: String, errorMessage: String?, transaction: TagEditTransaction?, finalTracks: [Track]) {
        guard !updatedTracks.isEmpty else { return (false, "", nil, nil, []) }
        guard beginWriteOperation() else {
            return (false, "", String(localized: "Cannot write tags while switching libraries."), nil, [])
        }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        let filesToWrite = !forceLibraryOnly && preferences.tagWritePolicy == .canWriteTags
            ? updatedTracks.filter { $0.cueSheetPath == nil && $0.cueTrackNumber == nil }.count : 0
        // Changes that only the library keeps are saved in one step, so there is nothing to count or to stop.
        let work = runningWork.begin(operationName, total: filesToWrite > 0 ? filesToWrite : nil, canStop: filesToWrite > 0)
        defer { runningWork.end(work) }

        let txID = UUID()
        var snapshots: [TagSnapshot] = []
        let policy: TagWritePolicy = forceLibraryOnly ? .neverModifyFiles : preferences.tagWritePolicy

        // H1: Resolve previous tracks via `resolveFullTracks(ids:includeBlobs:)` before creating snapshots or writing tags
        // so virtualized (>10,000 tracks) libraries where `tracksByID` is empty still capture complete undo
        // snapshots and preserve DB-only metadata (playCount, rating, isLoved, dateAdded, DR14, waveformPeaks).
        let updatedIDs = updatedTracks.indices.map { updatedTracks[$0].id }
        let isLong = updatedIDs.count > Self.longEdit
        /// The state of the library file that a long edit was worked out for.
        var writesSeen: Int?
        let resolvedPreviousTracks: [Track]
        if isLong, let read = try? await database.fetchTracksAndWriteCount(ids: updatedIDs, includeBlobs: true), !read.tracks.isEmpty {
            writesSeen = read.writes
            cacheResolvedTracks(read.tracks)
            resolvedPreviousTracks = read.tracks + rowsInMemory(of: updatedIDs, besides: read.tracks)
        } else {
            resolvedPreviousTracks = await resolveFullTracks(ids: updatedIDs, includeBlobs: true)
        }
        let previousTracksByID: [UUID: Track] = await Self.workedOut(awayFromMain: isLong) {
            Dictionary(resolvedPreviousTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        // The writer replaces every picture in a file, so read each file's own pictures first and change
        // only the edited one. Nothing is written if a file cannot be read.
        var updatedTracks = updatedTracks
        var resolvedPictures: [UUID: [EmbeddedArtwork]] = [:]
        if policy == .canWriteTags, !artworkEdits.isEmpty {
            let targets = updatedTracks.filter {
                artworkEdits[$0.id] != nil && $0.cueSheetPath == nil && $0.cueTrackNumber == nil
            }
            do {
                let resolved = try await Task.detached(priority: .userInitiated) {
                    try EmbeddedArtworkEdit.resolve(artworkEdits, for: targets)
                }.value
                resolvedPictures = resolved.pictures
                updatedTracks = updatedTracks.map { resolved.tracks[$0.id] ?? $0 }
            } catch {
                if !suppressToast {
                    showToast(String(localized: "Tag Write Failed"), detail: error.plainText, isError: true)
                }
                return (false, "", error.plainText, nil, [])
            }
            guard self.activeLibraryGeneration == startLibraryGen else {
                return (false, "", String(localized: "Library changed while tag write was in progress."), nil, [])
            }
        }

        let editedTracks = updatedTracks
        // CUE sub-tracks share one backing audio file on disk; always keep their edits library-only.
        let (diskEligibleTracks, cueLibraryOnlyTracks, affectedArtworkHashes) = await Self.workedOut(awayFromMain: isLong) {
            (
                editedTracks.filter { $0.cueSheetPath == nil && $0.cueTrackNumber == nil },
                editedTracks.filter { $0.cueSheetPath != nil || $0.cueTrackNumber != nil },
                TagEditRows.artworkHashes(changedFrom: previousTracksByID, to: editedTracks)
            )
        }
        let artworkDidChange = affectedArtworkHashes != nil
        var modifiedDisk = (policy == .canWriteTags && !diskEligibleTracks.isEmpty) || !fileMoves.isEmpty
        // Tags each written file held before this commit.
        var fileTagsBeforeWrite: [UUID: Track] = [:]
        var fileStampsAfterWrite: [UUID: (fileSize: Int64, dateModified: Date)] = [:]
        // Songs in files that cannot hold tags, such as RF64. Like CUE songs they are edited in the library only.
        var untaggableIDs: Set<UUID> = []

        if policy == .canWriteTags && !diskEligibleTracks.isEmpty {
            let writer = safeTagWriter
            let picturesToWrite = resolvedPictures
            let id3Version = Self.resolvedID3Version(from: preferences.id3WriteVersion)
            for track in diskEligibleTracks {
                folderWatcher.suppressPath(track.filePath, duration: 5.0)
            }
            for move in fileMoves {
                folderWatcher.suppressPath(move.sourcePath, duration: 5.0)
                folderWatcher.suppressPath(move.destinationPath, duration: 5.0)
            }

            // Pre-batch undo persistence: persist the transaction record BEFORE the batch write loop starts
            // so a crash mid-batch leaves a recoverable undo record in both SQLite and the snapshot manifest.
            let preBatchSnapshots: [TagSnapshot] = diskEligibleTracks.compactMap { updated in
                guard let prev = previousTracksByID[updated.id] else { return nil }
                return TagSnapshot(
                    transactionID: txID,
                    trackID: updated.id,
                    filePath: updated.filePath,
                    operationName: operationName,
                    previousTrack: prev
                )
            }
            let preBatchTransaction = TagEditTransaction(
                id: txID,
                operationName: operationName,
                snapshots: preBatchSnapshots,
                fileMoves: fileMoves,
                isRestored: false,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: modifiedDisk
            )
            try? await database.saveTagTransaction(preBatchTransaction)

            do {
                let untaggable = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])
                let (tx, stamps) = try await Task.detached(priority: .userInitiated) {
                    let upToDate = AppState.unchangedSinceLastScan(diskEligibleTracks.compactMap { previousTracksByID[$0.id] })
                    let tx = try writer.writeTracks(
                        diskEligibleTracks,
                        baseTracksByID: previousTracksByID,
                        artworksByTrackID: picturesToWrite,
                        policy: policy,
                        operationName: operationName,
                        transactionID: txID,
                        id3Version: id3Version,
                        onUnsupported: { id in untaggable.withLock { _ = $0.insert(id) } },
                        onProgress: { try work.startItem($0) }
                    )
                    work.set(done: diskEligibleTracks.count)
                    return (tx, AppState.fileStamps(of: diskEligibleTracks.filter { upToDate.contains($0.id) }))
                }.value
                // H6: Never commit stale write results into a newly switched library!
                guard self.activeLibraryGeneration == startLibraryGen else {
                    return (false, "", String(localized: "Library changed while tag write was in progress."), nil, [])
                }
                untaggableIDs = untaggable.withLock { $0 }
                if tx.snapshots.isEmpty, fileMoves.isEmpty { modifiedDisk = false }
                fileStampsAfterWrite = stamps
                fileTagsBeforeWrite = Dictionary(
                    tx.snapshots.map { ($0.trackID, $0.previousTrack) },
                    uniquingKeysWith: { first, _ in first }
                )
                snapshots = tx.snapshots.map { snap in
                    guard let existing = previousTracksByID[snap.trackID] else { return snap }
                    var enrichedSnap = snap
                    var prev = snap.previousTrack
                    prev.preserveUnrelatedLibraryOverrides(
                        from: existing,
                        clearedOnDiskFields: [],
                        preserveContentSHA256: true
                    )
                    // The library may show a folder or library-only cover instead of the one in the file.
                    Self.copyArtworkFields(from: existing, to: &prev)
                    enrichedSnap.previousTrack = prev
                    return enrichedSnap
                }
            } catch {
                guard self.activeLibraryGeneration == startLibraryGen else {
                    return (false, "", error.plainText, nil, [])
                }
                if let diskTx = writer.loadPersistedTransaction(id: txID) {
                    if diskTx.isRestored {
                        try? await database.markTagTransactionRestored(id: txID)
                    } else if !diskTx.snapshots.isEmpty {
                        try? await database.saveTagTransaction(diskTx)
                    }
                    if work.stopRequested, error is CancellationError, diskTx.isRestored {
                        showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
                        return (false, "", nil, nil, [])
                    }
                }
                if !suppressToast {
                    showToast(String(localized: "Tag Write Failed"), detail: error.plainText, isError: true)
                }
                return (false, "", error.plainText, nil, [])
            }
            for updated in cueLibraryOnlyTracks {
                if let prev = previousTracksByID[updated.id] {
                    snapshots.append(TagSnapshot(
                        transactionID: txID,
                        trackID: updated.id,
                        filePath: updated.filePath,
                        operationName: String(localized: "\(operationName) (CUE Library Only)"),
                        previousTrack: prev
                    ))
                }
            }
            for updated in diskEligibleTracks where untaggableIDs.contains(updated.id) {
                if let prev = previousTracksByID[updated.id] {
                    snapshots.append(TagSnapshot(
                        transactionID: txID,
                        trackID: updated.id,
                        filePath: updated.filePath,
                        operationName: "\(operationName) (\(String(localized: "Library Only")))",
                        previousTrack: prev
                    ))
                }
            }
        } else {
            // Library-only metadata update with snapshot (non-destructive mode or CUE sub-tracks)
            snapshots = await Self.workedOut(awayFromMain: isLong) {
                TagEditRows.librarySnapshots(of: editedTracks, previous: previousTracksByID, transactionID: txID, operationName: operationName)
            }
        }

        let edit = TagEditRows(
            updatedTracks: updatedTracks, previousTracksByID: previousTracksByID, snapshots: snapshots, artworkEdits: artworkEdits,
            fileTagsBeforeWrite: fileTagsBeforeWrite, fileStampsAfterWrite: fileStampsAfterWrite
        )
        // Writing many files takes a while. What was rated, loved or played meanwhile stays, unless this edit is about it.
        if modifiedDisk { await onBeforeSavingTagsForTesting?() }
        do {
            var attempt = 0
            var finished: TagEditRows.Result
            var transaction: TagEditTransaction
            while true {
                var rowsNow: [Track]?
                if modifiedDisk || attempt > 0 {
                    if isLong {
                        let read = try? await database.fetchTracksAndWriteCount(ids: updatedIDs, includeBlobs: false)
                        rowsNow = read?.tracks
                        writesSeen = read?.writes
                    } else {
                        rowsNow = try? await database.fetchTracks(ids: updatedIDs, includeBlobs: false)
                    }
                }
                // A long edit is worked out away from the main thread, so the app can be used meanwhile. It is saved only if
                // nothing else was. Otherwise it starts again from the rows as they are now. The last try holds the main thread.
                let writes = isLong && attempt < 3 ? writesSeen : nil
                let rows = rowsNow
                finished = await Self.workedOut(awayFromMain: writes != nil) { edit.result(rowsNow: rows) }
                if writes != nil { await onLongEditWorkedOutForTesting?() }
                // H6: Final library-generation check before touching the active database
                guard self.activeLibraryGeneration == startLibraryGen else {
                    return (false, "", String(localized: "Library changed before tag write could be recorded."), nil, [])
                }
                transaction = TagEditTransaction(
                    id: txID,
                    operationName: operationName,
                    snapshots: finished.snapshots,
                    fileMoves: fileMoves,
                    writePolicyAtCommit: policy,
                    modifiedFilesOnDisk: modifiedDisk
                )
                if try await database.saveTagEdit(
                    finished.tracks, as: transaction, updatedTracksByID: finished.tracksByID, ifWriteCountIs: writes
                ) { break }
                attempt += 1
            }
            let finalTracks = finished.tracks
            if modifiedDisk {
                try? safeTagWriter.persistTransactionManifest(transaction)
            }
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(finalTracks)
            }
            if artworkDidChange {
                artworkCache.invalidate(hashes: affectedArtworkHashes ?? [])
                for updated in finalTracks {
                    guard let edit = artworkEdits[updated.id], edit.kind == .frontCover else { continue }
                    let pictures = resolvedPictures[updated.id] ?? edit.picture.map { [$0] } ?? []
                    if let hash = updated.artworkHash, !hash.isEmpty,
                       let front = pictures.first(where: { $0.kind == .frontCover }) ?? pictures.first {
                        artworkCache.store(hash: hash, data: front.data)
                    }
                }
                artworkCacheRevision &+= 1
            }
            await moveAlbumNotes(before: Array(previousTracksByID.values), after: finalTracks)
            self.tagTransactions = (try? await database.fetchTagTransactions(limit: 100)) ?? tagTransactions
            if finalTracks.count <= 500 {
                let stats = try? await database.fetchLibraryStats()
                applyUpsertedTracks(finalTracks, refreshedStats: stats)
            } else {
                await reloadTracksFromDatabase()
            }
            if artworkDidChange,
               let currentID = currentTrack?.id,
               finalTracks.contains(where: { $0.id == currentID }) {
                updateExternalNowPlaying()
            }
            if let undoManager {
                registerTagCommitUndo(
                    transaction: transaction,
                    redoTracks: finalTracks,
                    operationName: operationName,
                    artworkEdits: artworkEdits,
                    forceLibraryOnly: forceLibraryOnly,
                    on: undoManager
                )
            }
            var detail: String
            if !cueLibraryOnlyTracks.isEmpty && diskEligibleTracks.isEmpty {
                detail = String(localized: "Updated \(countText(finalTracks.count, "CUE track")) in library only")
            } else {
                detail = String(localized: "Updated \(countText(finalTracks.count, "track")) (undo snapshot saved)")
            }
            if !untaggableIDs.isEmpty {
                detail += "\n" + String(localized: "Files that can’t hold tags: \(untaggableIDs.count.formatted()). Their edits stay in the library.")
            }
            if !suppressToast {
                showToast(operationName, detail: detail)
            }
            return (true, detail, nil, transaction, finalTracks)
        } catch {
            // The files have their new tags, only the library does not. Undo puts the files back. Who moved them does that alone.
            let written = snapshots.filter { fileTagsBeforeWrite[$0.trackID] != nil }
            if !written.isEmpty, activeLibraryGeneration == startLibraryGen {
                let unsaved = TagEditTransaction(
                    id: txID, operationName: operationName, snapshots: written, writePolicyAtCommit: policy, modifiedFilesOnDisk: true
                )
                if undoManager == nil {
                    // A Redo has no step of its own here, and the next one must find the files as they were.
                    let writer = safeTagWriter
                    let back = try? await Task.detached(priority: .userInitiated) {
                        try writer.restoreTransactionCollectingErrors(unsaved, policy: policy)
                    }.value
                    if back?.errors.isEmpty == true { try? await database.markTagTransactionRestored(id: txID) }
                } else if fileMoves.isEmpty, let undoManager {
                    registerTagCommitUndo(
                        transaction: unsaved,
                        redoTracks: updatedTracks.filter { fileTagsBeforeWrite[$0.id] != nil },
                        operationName: operationName,
                        artworkEdits: artworkEdits,
                        on: undoManager
                    )
                }
            }
            if !suppressToast {
                showToast(String(localized: "Save Failed"), detail: error.plainText, isError: true)
            }
            return (false, "", error.plainText, nil, [])
        }
    }

    /// M8: Routes toast Undo actions through the active `UndoManager` when the transaction is at the top of
    /// its undo stack so Edit ▸ Undo / Redo and the toast Undo button stay 100% synchronized.
    /// When something else was done since, such as a heart, that stays, and only this step is taken out.
    public func undoToastTransaction(
        _ transaction: TagEditTransaction,
        undoManager preferredUndoManager: UndoManager? = nil,
        afterRestore: (@MainActor () -> Void)? = nil
    ) {
        if let primary = primaryState {
            primary.undoToastTransaction(
                transaction,
                undoManager: preferredUndoManager ?? self.undoManager,
                afterRestore: afterRestore
            )
            return
        }
        if let latest = tagTransactions.first(where: { $0.id == transaction.id }), latest.isRestored {
            return
        }
        let activeUndo = preferredUndoManager ?? self.undoManager
        if let activeUndo,
           activeUndo.canUndo,
           undoTransactionStackByManager[ObjectIdentifier(activeUndo)]?.last == transaction.id,
           activeUndo.undoActionName == transaction.operationName
        {
            if let afterRestore {
                pendingAfterRestoreCallbacks[transaction.id] = afterRestore
            }
            activeUndo.undo()
            return
        }
        Task { @MainActor in
            let ok = await self.restoreTagTransaction(transaction)
            if ok {
                if let mark = self.undoMarkByTransaction.removeValue(forKey: transaction.id)?.value {
                    for manager in self.registeredUndoManagers.allObjects {
                        manager.removeAllActions(withTarget: mark)
                        self.undoTransactionStackByManager[ObjectIdentifier(manager)]?.removeAll { $0 == transaction.id }
                    }
                }
                afterRestore?()
            }
        }
    }

    @MainActor
    private final class TagUndoBinding {
        var transaction: TagEditTransaction
        var redoTracks: [Track]
        var inFlightRedo: Task<Bool, Never>?
        var reofferRedoOnUndo = false

        init(transaction: TagEditTransaction, redoTracks: [Track]) {
            self.transaction = transaction
            self.redoTracks = redoTracks
        }
    }

    @MainActor
    private final class RedoReofferState {
        var didReoffer = false
    }

    /// Replays sidecar moves before audio moves so `FileOrganizer.executeMoves` never double-moves an explicit lyrics sidecar.
    nonisolated static func orderedMovesForRedo(_ moves: [FileMoveRecord]) -> [FileMoveRecord] {
        let audioExts = AudioFormat.directDistributionSupportedExtensions
        let nonAudio = moves.filter { !audioExts.contains(URL(fileURLWithPath: $0.sourcePath).pathExtension.lowercased()) }
        let audio = moves.filter { audioExts.contains(URL(fileURLWithPath: $0.sourcePath).pathExtension.lowercased()) }
        return nonAudio + audio
    }

    @discardableResult
    func registerTagCommitUndo(
        transaction: TagEditTransaction,
        redoTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) -> UndoMark {
        registerTagCommitUndo(
            binding: TagUndoBinding(transaction: transaction, redoTracks: redoTracks),
            operationName: operationName,
            artworkEdits: artworkEdits,
            forceLibraryOnly: forceLibraryOnly,
            on: undoManager
        )
    }

    @discardableResult
    private func registerTagCommitUndo(
        binding: TagUndoBinding,
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) -> UndoMark {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        let managerKey = ObjectIdentifier(undoManager)
        undoTransactionStackByManager[managerKey, default: []].append(binding.transaction.id)

        // Each step has its own target, so that taking one out leaves all others. The closure keeps it alive.
        let mark = UndoMark()
        undoMarkByTransaction[binding.transaction.id] = WeakUndoMark(value: mark)
        undoManager.registerUndo(withTarget: mark) { [mark, weak self, weak undoManager] _ in
            guard let target = self, let undoManager else { return }
            _ = mark
            let tx = binding.transaction
            let redoTracks = binding.redoTracks
            target.undoMarkByTransaction.removeValue(forKey: tx.id)
            guard target.activeLibraryGeneration == expectedLibraryGen else {
                target.pendingAfterRestoreCallbacks.removeValue(forKey: tx.id)
                return
            }
            if var stack = target.undoTransactionStackByManager[managerKey], stack.last == tx.id {
                stack.removeLast()
                target.undoTransactionStackByManager[managerKey] = stack
            }

            // When an async Redo failed, popping this placeholder undo re-offers Redo on the redo stack.
            if binding.reofferRedoOnUndo {
                target.pendingAfterRestoreCallbacks.removeValue(forKey: tx.id)
                target.registerTagCommitRedo(
                    transaction: tx,
                    redoTracks: redoTracks,
                    operationName: operationName,
                    artworkEdits: artworkEdits,
                    forceLibraryOnly: forceLibraryOnly,
                    on: undoManager
                )
                return
            }

            // An undo that could not be done, because the drive is away or files may not change, is offered again.
            let offerAgain: @MainActor () -> Void = {
                guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                target.registerTagCommitUndo(
                    transaction: binding.transaction, redoTracks: binding.redoTracks, operationName: operationName,
                    artworkEdits: artworkEdits, forceLibraryOnly: forceLibraryOnly, on: undoManager
                )
            }
            // M8: Check read-only disk refusal BEFORE registering Redo so a refused undo
            // never puts a bogus Redo item on the Edit menu.
            let requiresDiskRestore = tx.modifiedFilesOnDisk || !tx.fileMoves.isEmpty
            if requiresDiskRestore && target.preferences.tagWritePolicy == .neverModifyFiles {
                target.pendingAfterRestoreCallbacks.removeValue(forKey: tx.id)
                target.showToast(
                    String(localized: "Library Only Mode"),
                    detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."),
                    isError: true
                )
                // Not in this moment: the undo manager would take it for the Redo.
                Task { @MainActor in offerAgain() }
                return
            }

            let redo = target.registerTagCommitRedo(
                binding: binding,
                operationName: operationName,
                artworkEdits: artworkEdits,
                forceLibraryOnly: forceLibraryOnly,
                on: undoManager
            )
            let pendingRedo = binding.inFlightRedo
            Task { @MainActor in
                if let pendingRedo {
                    let redoSucceeded = await pendingRedo.value
                    guard redoSucceeded else {
                        target.pendingAfterRestoreCallbacks.removeValue(forKey: tx.id)
                        undoManager.removeAllActions(withTarget: redo)
                        return
                    }
                }
                let currentTx = binding.transaction
                let ok = await target.restoreTagTransaction(currentTx)
                let afterRestore = target.pendingAfterRestoreCallbacks.removeValue(forKey: currentTx.id)
                if ok || target.isOver(currentTx) {
                    afterRestore?()
                } else {
                    undoManager.removeAllActions(withTarget: redo)
                    offerAgain()
                }
            }
        }
        undoManager.setActionName(operationName)
        return mark
    }

    @discardableResult
    func registerTagCommitRedo(
        transaction: TagEditTransaction,
        redoTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) -> UndoMark {
        registerTagCommitRedo(
            binding: TagUndoBinding(transaction: transaction, redoTracks: redoTracks),
            operationName: operationName,
            artworkEdits: artworkEdits,
            forceLibraryOnly: forceLibraryOnly,
            on: undoManager
        )
    }

    @discardableResult
    private func registerTagCommitRedo(
        binding: TagUndoBinding,
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) -> UndoMark {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        let managerKey = ObjectIdentifier(undoManager)
        let mark = UndoMark()
        undoManager.registerUndo(withTarget: mark) { [mark, weak self, weak undoManager] _ in
            guard let target = self, let undoManager else { return }
            _ = mark
            guard target.activeLibraryGeneration == expectedLibraryGen else { return }
            let transaction = binding.transaction
            let redoTracks = binding.redoTracks
            let requiresDiskWrite = (!forceLibraryOnly && transaction.modifiedFilesOnDisk) || !transaction.fileMoves.isEmpty
            if requiresDiskWrite && target.preferences.tagWritePolicy == .neverModifyFiles {
                target.showToast(
                    String(localized: "Library Only Mode"),
                    detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."),
                    isError: true
                )
                // Re-offer Redo without clearing other redo items: register a one-shot sentinel while isRedoing == true,
                // then pop it on the next MainActor turn so isUndoing == true places Redo back onto the redo stack.
                let reoffer = UndoMark()
                let reofferState = RedoReofferState()
                let reofferToken = UUID()
                target.undoTransactionStackByManager[managerKey, default: []].append(reofferToken)
                undoManager.registerUndo(withTarget: reoffer) { [reoffer, weak self, weak undoManager] _ in
                    _ = reoffer
                    guard !reofferState.didReoffer,
                          let target = self, let undoManager,
                          target.activeLibraryGeneration == expectedLibraryGen else { return }
                    reofferState.didReoffer = true
                    if let place = target.undoTransactionStackByManager[managerKey]?.lastIndex(of: reofferToken) {
                        target.undoTransactionStackByManager[managerKey]?.remove(at: place)
                    }
                    target.registerTagCommitRedo(
                        transaction: transaction,
                        redoTracks: redoTracks,
                        operationName: operationName,
                        artworkEdits: artworkEdits,
                        forceLibraryOnly: forceLibraryOnly,
                        on: undoManager
                    )
                }
                undoManager.setActionName(operationName)
                Task { @MainActor [weak self, weak reoffer] in
                    guard let target = self,
                          let reoffer,
                          !reofferState.didReoffer,
                          target.activeLibraryGeneration == expectedLibraryGen else { return }
                    if undoManager.canUndo,
                       undoManager.undoActionName == operationName,
                       target.undoTransactionStackByManager[managerKey]?.last == reofferToken {
                        undoManager.undo()
                    } else {
                        undoManager.removeAllActions(withTarget: reoffer)
                        if let place = target.undoTransactionStackByManager[managerKey]?.lastIndex(of: reofferToken) {
                            target.undoTransactionStackByManager[managerKey]?.remove(at: place)
                        }
                    }
                }
                return
            }

            let nextBinding = TagUndoBinding(transaction: transaction, redoTracks: redoTracks)
            let undo = target.registerTagCommitUndo(
                binding: nextBinding,
                operationName: operationName,
                artworkEdits: artworkEdits,
                forceLibraryOnly: forceLibraryOnly,
                on: undoManager
            )
            let redoTask = Task { @MainActor [weak self, weak undo] () -> Bool in
                guard let target = self else {
                    nextBinding.inFlightRedo = nil
                    return false
                }
                let reofferAfterFailure: @MainActor () -> Void = {
                    nextBinding.inFlightRedo = nil
                    guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                    if undo != nil,
                       undoManager.canUndo,
                       undoManager.undoActionName == operationName,
                       target.undoTransactionStackByManager[managerKey]?.last == transaction.id {
                        nextBinding.reofferRedoOnUndo = true
                        undoManager.undo()
                    } else {
                        if let undo {
                            undoManager.removeAllActions(withTarget: undo)
                            if target.undoMarkByTransaction[transaction.id]?.value === undo {
                                target.undoMarkByTransaction.removeValue(forKey: transaction.id)
                            }
                        }
                        if let place = target.undoTransactionStackByManager[managerKey]?.lastIndex(of: transaction.id) {
                            target.undoTransactionStackByManager[managerKey]?.remove(at: place)
                        }
                    }
                }

                guard target.activeLibraryGeneration == expectedLibraryGen else {
                    nextBinding.inFlightRedo = nil
                    return false
                }
                guard target.beginWriteOperation() else {
                    reofferAfterFailure()
                    return false
                }
                defer { target.endWriteOperation() }

                let movesToReplay = transaction.fileMoves
                let policy = target.preferences.tagWritePolicy
                var completedMoves: [FileMoveRecord] = []

                if !movesToReplay.isEmpty {
                    guard policy == .canWriteTags else {
                        target.showToast(
                            String(localized: "Library Only Mode"),
                            detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."),
                            isError: true
                        )
                        reofferAfterFailure()
                        return false
                    }
                    let suppressSeconds = max(5.0, Double(movesToReplay.count) * 0.5)
                    for move in movesToReplay {
                        target.folderWatcher.suppressPath(move.sourcePath, duration: suppressSeconds)
                        target.folderWatcher.suppressPath(move.destinationPath, duration: suppressSeconds)
                    }
                    let orderedMoves = Self.orderedMovesForRedo(movesToReplay)
                    let work = target.runningWork.begin(String(localized: "Moving files…"), total: orderedMoves.count)
                    defer { target.runningWork.end(work) }
                    do {
                        completedMoves = try await Task.detached(priority: .userInitiated) {
                            try FileOrganizer.executeMoves(
                                orderedMoves,
                                createDirectories: true,
                                removeEmptySourceDirs: false,
                                policy: policy,
                                preserveAlbumSidecars: false,
                                onProgress: { try work.count($0, of: $1) }
                            )
                        }.value
                    } catch is CancellationError {
                        target.showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
                        reofferAfterFailure()
                        return false
                    } catch {
                        if target.activeLibraryGeneration == expectedLibraryGen {
                            target.showToast(String(localized: "Tag Write Failed"), detail: error.plainText, isError: true)
                        }
                        reofferAfterFailure()
                        return false
                    }
                    guard target.activeLibraryGeneration == expectedLibraryGen else {
                        let toUndo = completedMoves
                        _ = try? await Task.detached(priority: .userInitiated) {
                            try FileOrganizer.undoMoves(toUndo, policy: policy)
                        }.value
                        nextBinding.inFlightRedo = nil
                        return false
                    }
                }

                // Repeat the edit on the rows as they are now, so plays and ratings since then are kept.
                let current = Dictionary(
                    await target.resolveFullTracks(ids: redoTracks.map(\.id), includeBlobs: true).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let previous = Dictionary(
                    transaction.snapshots.map { ($0.trackID, $0.previousTrack) },
                    uniquingKeysWith: { first, _ in first }
                )
                let destinations = Self.destinationsBySource(completedMoves)
                let tracksToCommit = redoTracks.map { redo -> Track in
                    guard let now = current[redo.id], let before = previous[redo.id] else { return redo }
                    var updated = AppState.applyingTagChange(from: before, to: redo, onto: now)
                    if !completedMoves.isEmpty {
                        updated = Self.movedTrack(updated, to: destinations)
                        if updated.filePath == now.filePath, redo.filePath != before.filePath {
                            updated.filePath = redo.filePath
                        }
                        if redo.sourceID != before.sourceID {
                            updated.sourceID = redo.sourceID
                        }
                        if updated.cueSheetPath == now.cueSheetPath, redo.cueSheetPath != before.cueSheetPath {
                            updated.cueSheetPath = redo.cueSheetPath
                        }
                    }
                    return updated
                }
                let result = await target.commitTagEditsInternal(
                    updatedTracks: tracksToCommit,
                    operationName: operationName,
                    artworkEdits: artworkEdits,
                    fileMoves: completedMoves,
                    forceLibraryOnly: forceLibraryOnly,
                    suppressToast: false,
                    undoManager: nil
                )
                if result.success, let newTransaction = result.transaction {
                    nextBinding.transaction = newTransaction
                    nextBinding.redoTracks = result.finalTracks
                    nextBinding.inFlightRedo = nil
                    if let undo {
                        if target.undoMarkByTransaction[transaction.id]?.value === undo {
                            target.undoMarkByTransaction.removeValue(forKey: transaction.id)
                        }
                        target.undoMarkByTransaction[newTransaction.id] = WeakUndoMark(value: undo)
                    }
                    if let place = target.undoTransactionStackByManager[managerKey]?.lastIndex(of: transaction.id) {
                        target.undoTransactionStackByManager[managerKey]?[place] = newTransaction.id
                    }
                    return true
                } else {
                    if !completedMoves.isEmpty {
                        let toUndo = completedMoves
                        _ = try? await Task.detached(priority: .userInitiated) {
                            try FileOrganizer.undoMoves(toUndo, policy: policy)
                        }.value
                    }
                    reofferAfterFailure()
                    return false
                }
            }
            nextBinding.inFlightRedo = redoTask
        }
        undoManager.setActionName(operationName)
        return mark
    }

    /// Edits that were worked out some time ago, for a preview, put onto the songs as the library holds them now. Only what the
    /// preview changed is taken over, so a rating or another edit made since stays. Songs that were removed are left out.
    func ontoRowsNow(_ edited: [Track], madeFrom base: [Track]) async -> [Track] {
        guard let rows = try? await database.fetchTracks(ids: edited.map(\.id), includeBlobs: true) else { return edited }
        return await Task.detached(priority: .userInitiated) {
            let now = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let old = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return edited.compactMap { edit in
                guard let current = now[edit.id] else { return nil }
                guard let before = old[edit.id] else { return edit }
                return Self.applyingTagChange(from: before, to: edit, onto: current)
            }
        }.value
    }

    /// Saves the songs of `edit`, whose files have smaller covers now, together with what Undo needs. When the library cannot
    /// take them, the files go back to what they were. Returns the rows as they are saved.
    func saveResizedCovers(_ resized: [Track], as edit: TagEditTransaction) async throws -> [Track] {
        let database = self.database, writer = safeTagWriter
        let resizedByID = Dictionary(resized.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        do {
            // The rows as they are now: many files take a while, and a song can be rated or played meanwhile. A cover that
            // only the library has stays.
            let ids = Array(Set(edit.snapshots.map(\.trackID)))
            let rows = try await database.fetchTracks(ids: ids, includeBlobs: true).map { row -> Track in
                var row = row
                if let resized = resizedByID[row.id], !row.userEditedFields.contains(TrackMetadataField.artwork.rawValue) {
                    Self.copyArtworkFields(from: resized, to: &row)
                }
                row.contentSHA256 = nil
                return row
            }
            if !rows.isEmpty { try await database.saveTagEdit(rows, as: edit, updatedTracksByID: [:]) }
            return rows
        } catch {
            _ = try? await Task.detached(priority: .userInitiated) {
                try writer.restoreTransactionCollectingErrors(edit, policy: .canWriteTags)
            }.value
            throw error
        }
    }

    /// The time to store with a tag edit, whether it is in the file or only in the library. An edit that came from a phone
    /// brings its own. Without a time, an older edit still waiting on the phone would replace this one at the next sync.
    nonisolated static func timeOfTagEdit(_ edited: Date?, previous: Date?) -> Date {
        if let edited, edited > previous ?? .distantPast { return edited }
        return SyncMergeEngine.nextMonotonicTimestamp(after: previous)
    }

    /// The target of a single undo step.
    final class UndoMark: NSObject, Sendable {}

    nonisolated static func copyArtworkFields(from source: Track, to target: inout Track) {
        target.artworkHash = source.artworkHash
        target.artworkWidth = source.artworkWidth
        target.artworkHeight = source.artworkHeight
        target.hasFrontCover = source.hasFrontCover
        target.hasBackCover = source.hasBackCover
        target.hasBooklet = source.hasBooklet
    }

    /// Returns `current` with only the fields that differ between `old` and `new` set to their value in `new`.
    /// The path, play counts and ratings changed since, and edits to other fields stay as they are.
    nonisolated static func applyingTagChange(from old: Track, to new: Track, onto current: Track) -> Track {
        func omitsLyrics(_ track: Track) -> Bool {
            track.hasLyricsFlag == true && track.lyricsPlain == nil && track.lyricsSyncedLRC == nil
        }
        let changed = Track.diffEditableFields(from: old, to: new)
        var result = SafeTagWriter.overlayDiff(base: old, updated: new, onto: current)
        result.filePath = current.filePath
        result.sourceID = current.sourceID
        if omitsLyrics(old) || omitsLyrics(new) || !changed.contains(TrackMetadataField.lyrics.rawValue) {
            result.lyricsPlain = current.lyricsPlain
            result.lyricsSyncedLRC = current.lyricsSyncedLRC
            result.hasLyricsFlag = current.hasLyricsFlag
        } else {
            result.hasLyricsFlag = result.lyricsPlain != nil || result.lyricsSyncedLRC != nil
        }
        if changed.contains(TrackMetadataField.artwork.rawValue) { copyArtworkFields(from: new, to: &result) }
        if changed.contains(TrackMetadataField.albumType.rawValue) { result.albumType = new.albumType }
        if current.rating != old.rating { result.rating = current.rating }
        if current.playCount != old.playCount { result.playCount = current.playCount }
        if current.skipCount != old.skipCount { result.skipCount = current.skipCount }
        if current.isLoved != old.isLoved { result.isLoved = current.isLoved }
        return result
    }

    /// The row an edit of a file left behind when nobody wrote it down, as after a crash. `previous` then only holds what
    /// the file said, so whatever only the library knows (plays, ratings, hearts, edits that are not in the file) is no
    /// part of the edit, and undo leaves it alone.
    nonisolated static func rowOfUnknownEdit(from previous: Track, now current: Track) -> Track {
        var fileOnly = previous
        fileOnly.userEditedFields = current.userEditedFields
        var row = current
        row.copyUserEdits(from: fileOnly)
        row.rating = previous.rating
        row.playCount = previous.playCount
        row.skipCount = previous.skipCount
        row.isLoved = previous.isLoved
        row.replayGainTrackDb = previous.replayGainTrackDb
        row.replayGainTrackPeak = previous.replayGainTrackPeak
        row.replayGainAlbumDb = previous.replayGainAlbumDb
        row.replayGainAlbumPeak = previous.replayGainAlbumPeak
        // Then the library shows the picture of the folder.
        if previous.artworkHash?.isEmpty ?? true { copyArtworkFields(from: previous, to: &row) }
        return row
    }

    /// Takes back only what the edit from `previous` to `updated` changed in the library row `current`.
    nonisolated static func revertingTagEdit(from previous: Track, to updated: Track, in current: Track) -> Track {
        var target = applyingTagChange(from: updated, to: previous, onto: current)
        // M3: Earlier library-only edits & the legacy guard stay protected, also after undoing a pre-v5 snapshot.
        let reverted = Track.diffEditableFields(from: previous, to: updated)
        target.userEditedFields = current.userEditedFields
            .subtracting(reverted)
            .union(previous.userEditedFields.intersection(reverted))
        if current.userEditedFields.contains(TrackMetadataField.customTags.rawValue),
           target.customFields != previous.customFields {
            target.userEditedFields.insert(TrackMetadataField.customTags.rawValue)
        }
        target.hasLegacyMetadataGuard = previous.hasLegacyMetadataGuard || current.hasLegacyMetadataGuard
        return target
    }

    /// Whether everything of this edit that can still be undone was undone. Then it is not offered again: a song that was
    /// deleted or replaced since would keep all older steps from being undone.
    func isOver(_ transaction: TagEditTransaction) -> Bool {
        tagTransactions.first { $0.id == transaction.id }?.isRestored == true
    }

    @discardableResult
    public func restoreTagTransaction(_ transaction: TagEditTransaction) async -> Bool {
        if let primary = primaryState {
            return await primary.restoreTagTransaction(transaction)
        }
        guard beginWriteOperation() else {
            showToast(String(localized: "Library Switch In Progress"), detail: String(localized: "Retry Undo after library switch finishes."), isError: true)
            return false
        }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        do {
            let previousByID = Dictionary(transaction.snapshots.map { ($0.trackID, $0.previousTrack) }, uniquingKeysWith: { first, _ in first })
            let resolvedCurrentTracks = await resolveFullTracks(ids: transaction.snapshots.map(\.trackID), includeBlobs: true)
            guard self.activeLibraryGeneration == startLibraryGen else { return false }
            let currentTracksByID = Dictionary(
                resolvedCurrentTracks.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let snapshotUpdatedByID = (try? await database.fetchSnapshotUpdatedTracks(transactionID: transaction.id)) ?? [:]
            guard self.activeLibraryGeneration == startLibraryGen else { return false }
            let requiresDiskRestore = transaction.modifiedFilesOnDisk || !transaction.fileMoves.isEmpty
            // Half an undo helps nobody. Files that only move can all return, but tags that are written cannot be stopped.
            let onlyMoves = !transaction.fileMoves.isEmpty && transaction.snapshots.allSatisfy { $0.rawTagBackupPath == nil }
            let work = runningWork.begin(String(localized: "Undoing “\(transaction.operationName)”…"), canStop: onlyMoves)
            defer { runningWork.end(work) }
            var restored: [Track]
            var restoreErrors: [String] = []
            var isDone = true
            // A song that was removed from the library since has no row. Its file is restored, but it does not come back.
            func restoredInLibrary(_ snap: TagSnapshot) -> Track? {
                guard let current = currentTracksByID[snap.trackID] else { return nil }
                let updated = snapshotUpdatedByID[snap.trackID] ?? current
                var target = Self.revertingTagEdit(from: snap.previousTrack, to: updated, in: current)
                // "Relink Moved Files" changes only where the song is.
                if updated.filePath != snap.previousTrack.filePath, current.filePath == updated.filePath {
                    target.takeLocation(of: snap.previousTrack)
                    target.sourceID = Self.knownSource(of: target, among: sources)
                    target.isOffline = !FileManager.default.fileExists(atPath: target.filePath)
                }
                return target
            }

            if !requiresDiskRestore {
                // Transaction never touched audio files on disk -> safe DB-only restore under any policy.
                restored = await withWhatHappenedMeanwhile(transaction.snapshots.compactMap { restoredInLibrary($0) }, since: currentTracksByID)
            } else if preferences.tagWritePolicy == .neverModifyFiles {
                showToast(
                    String(localized: "Library Only Mode"),
                    detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."),
                    isError: true
                )
                return false
            } else {
                for snap in transaction.snapshots {
                    folderWatcher.suppressPath(snap.filePath, duration: 5.0)
                }
                let suppressSeconds = max(5.0, Double(transaction.fileMoves.count) * 0.5)
                for move in transaction.fileMoves {
                    folderWatcher.suppressPath(move.sourcePath, duration: suppressSeconds)
                    folderWatcher.suppressPath(move.destinationPath, duration: suppressSeconds)
                }
                let writer = safeTagWriter
                let policy = preferences.tagWritePolicy
                let currentPathsByID = currentTracksByID.mapValues(\.filePath)
                // CUE songs, and files that cannot hold tags, were edited in the library only. Their files stay as they are.
                let isLibraryOnly: @Sendable (TagSnapshot) -> Bool = {
                    transaction.fileMoves.isEmpty && $0.rawTagBackupPath == nil && $0.operationName != transaction.operationName
                }
                let restoreResult = try await Task.detached(priority: .userInitiated) {
                    var located = transaction
                    located.snapshots.removeAll(where: isLibraryOnly)
                    if located.fileMoves.isEmpty {
                        // The file may have been renamed or moved since the edit.
                        for index in located.snapshots.indices {
                            let snapshot = located.snapshots[index]
                            // Another song may have the old name by now, so the place in the library counts.
                            if let currentPath = currentPathsByID[snapshot.trackID],
                               FileManager.default.fileExists(atPath: currentPath) || !FileManager.default.fileExists(atPath: snapshot.filePath) {
                                located.snapshots[index].filePath = currentPath
                            }
                        }
                    }
                    return try writer.restoreTransactionCollectingErrors(located, policy: policy, editedTracks: snapshotUpdatedByID) {
                        try work.count($0, of: $1)
                    }
                }.value
                guard self.activeLibraryGeneration == startLibraryGen else { return false }
                restoreErrors = restoreResult.errors
                isDone = restoreErrors.isEmpty || restoreResult.isFinal
                let movedOnlyIDs: Set<UUID> = transaction.fileMoves.isEmpty
                    ? []
                    : Set(transaction.snapshots.filter { $0.rawTagBackupPath == nil }.map(\.trackID))
                // H4: Preserve ALL DB-only metadata AND unrelated library-only overrides, while invalidating whole-file sync hash
                restored = restoreResult.restoredTracks.compactMap { diskTrack -> Track? in
                    guard let previous = previousByID[diskTrack.id] else { return diskTrack }
                    var merged = diskTrack
                    guard let current = currentTracksByID[diskTrack.id] else { return nil }
                    if movedOnlyIDs.contains(diskTrack.id) {
                        merged = current
                        merged.filePath = diskTrack.filePath
                        merged.sourceID = previous.sourceID
                        merged.sourceID = Self.knownSource(of: merged, among: sources)
                        merged.cueSheetPath = previous.cueSheetPath
                        return merged
                    }
                    let row = Self.revertingTagEdit(
                        from: previous,
                        to: snapshotUpdatedByID[diskTrack.id] ?? Self.rowOfUnknownEdit(from: previous, now: current),
                        in: current
                    )
                    merged.preserveUnrelatedLibraryOverrides(
                        from: row,
                        clearedOnDiskFields: [],
                        preserveContentSHA256: false
                    )
                    // A cover that was chosen after this edit stays in the file, so it stays here too. So does the one of this
                    // edit when the earlier one is no longer kept.
                    let staysCover = snapshotUpdatedByID[diskTrack.id].map {
                        $0.artworkHash != current.artworkHash
                            || $0.artworkHash != previous.artworkHash && $0.artworkHash == diskTrack.artworkHash
                    } ?? false
                    Self.copyArtworkFields(from: staysCover ? current : row, to: &merged)
                    merged.relativePath = row.relativePath
                    // An edit of tags is not about the folder. That can be another one since.
                    if transaction.fileMoves.isEmpty { merged.sourceID = current.sourceID }
                    merged.sourceID = Self.knownSource(of: merged, among: sources)
                    merged.replayGainTrackDb = merged.replayGainTrackDb ?? row.replayGainTrackDb
                    merged.replayGainTrackPeak = merged.replayGainTrackPeak ?? row.replayGainTrackPeak
                    merged.replayGainAlbumDb = merged.replayGainAlbumDb ?? row.replayGainAlbumDb
                    merged.replayGainAlbumPeak = merged.replayGainAlbumPeak ?? row.replayGainAlbumPeak
                    return merged
                }
                restored += transaction.snapshots.filter(isLibraryOnly).compactMap { restoredInLibrary($0) }
                await onBeforeSavingTagsForTesting?()
                restored = await withWhatHappenedMeanwhile(restored, since: currentTracksByID)
            }

            guard self.activeLibraryGeneration == startLibraryGen else { return false }

            var artworkDidChange = false
            var affectedArtworkHashes: Set<String> = []
            for track in restored {
                let current = currentTracksByID[track.id]
                if current?.artworkHash != track.artworkHash || current?.hasFrontCover != track.hasFrontCover {
                    artworkDidChange = true
                    if let curHash = current?.artworkHash, !curHash.isEmpty {
                        affectedArtworkHashes.insert(curHash)
                    }
                    if let oldHash = track.artworkHash, !oldHash.isEmpty {
                        affectedArtworkHashes.insert(oldHash)
                    }
                }
            }

            try await database.upsertTracks(restored)
            if isDone {
                try await database.markTagTransactionRestored(id: transaction.id)
                safeTagWriter.markTransactionRestored(transaction.id)
            }
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(restored)
            }
            if artworkDidChange {
                artworkCache.invalidate(hashes: affectedArtworkHashes)
                artworkCacheRevision &+= 1
            }
            await moveAlbumNotes(before: Array(currentTracksByID.values), after: restored)
            self.tagTransactions = (try? await database.fetchTagTransactions(limit: 100)) ?? tagTransactions
            if restored.count <= 500 {
                let stats = try? await database.fetchLibraryStats()
                applyUpsertedTracks(restored, refreshedStats: stats)
            } else {
                await reloadTracksFromDatabase()
            }
            if artworkDidChange,
               let currentID = currentTrack?.id,
               restored.contains(where: { $0.id == currentID }) {
                updateExternalNowPlaying()
            }
            guard restoreErrors.isEmpty else {
                showToast(
                    String(localized: "Restore Failed"),
                    detail: String(localized: "Restored \(restored.count) of \(transaction.snapshots.count) tracks. \(restoreErrors.joined(separator: "; "))"),
                    isError: true
                )
                return false
            }
            showToast(String(localized: "Snapshot Restored"), detail: String(localized: "Reverted \"\(transaction.operationName)\" (\(restored.count) tracks)"))
            return true
        } catch is CancellationError {
            showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
            return false
        } catch {
            showToast(String(localized: "Restore Failed"), detail: error.plainText, isError: true)
            return false
        }
    }

    /// Reading or restoring many files takes a while. `rows` were made from the rows in `old`; this gives them the ratings,
    /// hearts and plays that came since, and leaves out songs that were removed from the library since.
    func withWhatHappenedMeanwhile(_ rows: [Track], since old: [UUID: Track]) async -> [Track] {
        guard let read = try? await database.fetchTracks(ids: rows.map(\.id)) else { return rows }
        let readByID = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.compactMap { row in
            guard let before = old[row.id] else { return row }
            guard let now = readByID[row.id] else { return nil }
            var kept = row
            kept.takeOverWhatHappened(since: before, now: now)
            return kept
        }
    }

    /// Explicitly re-reads metadata and artwork from disk for `trackIDs`, clearing library-only
    /// `userEditedFields` overrides and `hasLegacyMetadataGuard` while preserving DB-only stats.
    @discardableResult
    public func resyncTracksFromDisk(_ trackIDs: [UUID]) async -> Bool {
        await (primaryState ?? self).resyncTracksFromDisk(trackIDs, registersUndo: true) ?? 0 > 0
    }

    /// The same for the menu, which says what became of it: a file can be damaged or away.
    func reloadTagsFromFiles(_ trackIDs: [UUID]) async {
        guard let count = await (primaryState ?? self).resyncTracksFromDisk(trackIDs, registersUndo: true) else { return }
        let unread = Set(trackIDs).count - count
        let notRead = unread > 0 ? String(localized: "Could not be read: \(countText(unread, "track")).") : nil
        guard count > 0 else {
            showToast(String(localized: "Reload Tags from File"), detail: notRead, isError: true)
            return
        }
        let read = count == 1 ? String(localized: "Synced 1 track from disk") : String(localized: "Synced \(count) tracks from disk")
        showToast(String(localized: "Reloaded Tags from File"), detail: [read, notRead].compactMap { $0 }.joined(separator: "\n"))
    }

    /// How many songs were read again, or nil when it did not begin or the reason was shown.
    private func resyncTracksFromDisk(_ trackIDs: [UUID], registersUndo: Bool) async -> Int? {
        guard !trackIDs.isEmpty, beginWriteOperation() else { return nil }
        defer { endWriteOperation() }
        let startLibraryGen = self.activeLibraryGeneration
        let existingTracks = await resolveFullTracks(ids: trackIDs, includeBlobs: true)
        guard !existingTracks.isEmpty else { return nil }

        let db = self.database
        var refreshed: [Track] = await Task.detached(priority: .userInitiated) {
            var out: [Track] = []
            let fm = FileManager.default
            var expandedCueCache: [String: (tracks: [Track], latestMod: Date)] = [:]

            for existing in existingTracks {
                // H1: For CUE sub-tracks, re-expand the `.cue` sheet and match the exact `cueTrackNumber`
                // instead of reading the whole backing audio file (which would clobber CUE offsets & titles).
                if let cuePath = existing.cueSheetPath, !cuePath.isEmpty {
                    let cueURL = URL(fileURLWithPath: cuePath).standardizedFileURL
                    let cacheKey = CanonicalPath.key(cueURL.path)
                    let cached: (tracks: [Track], latestMod: Date)?
                    if let hit = expandedCueCache[cacheKey] {
                        cached = hit
                    } else if fm.fileExists(atPath: cueURL.path),
                              let sheet = try? CueSheetEngine.parse(url: cueURL) {
                        let cueDir = cueURL.deletingLastPathComponent()
                        let referencedNames = CueSheetEngine.referencedAudioFiles(in: sheet)
                        let resolvedAudioURLs: [URL] = referencedNames.compactMap { name in
                            let normalized = name.replacingOccurrences(of: "\\", with: "/")
                            let direct = cueDir.appendingPathComponent(normalized).standardizedFileURL
                            if fm.fileExists(atPath: direct.path) { return direct }
                            let fallback = cueDir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
                            return fm.fileExists(atPath: fallback.path) ? fallback : nil
                        }
                        if !resolvedAudioURLs.isEmpty {
                            var latestDiskMod = Self.fileAttributes(at: cueURL)?.dateModified ?? .distantPast
                            for audioURL in resolvedAudioURLs {
                                if let attrs = Self.fileAttributes(at: audioURL), attrs.dateModified > latestDiskMod {
                                    latestDiskMod = attrs.dateModified
                                }
                            }
                            let expandTarget = resolvedAudioURLs.count > 1 ? cueDir : resolvedAudioURLs[0]
                            if let expanded = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget, sourceID: existing.sourceID) {
                                let entry = (expanded, latestDiskMod)
                                expandedCueCache[cacheKey] = entry
                                cached = entry
                            } else {
                                cached = nil
                            }
                        } else {
                            cached = nil
                        }
                    } else {
                        cached = nil
                    }

                    guard let cueResult = cached,
                          let matched = cueResult.tracks.first(where: { candidate in
                              candidate.cueTrackNumber == existing.cueTrackNumber &&
                              CanonicalPath.key(candidate.filePath) == CanonicalPath.key(existing.filePath)
                          }) ?? cueResult.tracks.first(where: { $0.cueTrackNumber == existing.cueTrackNumber }) else {
                        continue
                    }

                    var diskTrack = matched
                    if cueResult.latestMod > .distantPast {
                        diskTrack.dateModified = cueResult.latestMod
                    }
                    var cleared = existing
                    cleared.userEditedFields = []
                    cleared.hasLegacyMetadataGuard = false
                    Self.preserveDBMetadata(from: cleared, into: &diskTrack, readOnlyMode: false)
                    out.append(diskTrack)
                    continue
                }

                let url = URL(fileURLWithPath: existing.filePath)
                guard fm.fileExists(atPath: url.path),
                      let (rawDiskTrack, artworks) = try? MetadataIO.readTrack(at: url, sourceID: existing.sourceID) else {
                    continue
                }
                var diskTrack = rawDiskTrack
                var cleared = existing
                cleared.userEditedFields = []
                cleared.hasLegacyMetadataGuard = false
                Self.preserveDBMetadata(from: cleared, into: &diskTrack, readOnlyMode: false)
                if let front = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
                   let info = ArtworkManager.inspectImage(front.data) {
                    diskTrack.artworkHash = info.sha256
                    diskTrack.artworkWidth = info.width
                    diskTrack.artworkHeight = info.height
                    diskTrack.hasFrontCover = true
                    try? await db.saveArtwork(
                        hash: info.sha256,
                        mimeType: info.mimeType,
                        width: info.width,
                        height: info.height,
                        data: front.data
                    )
                }
                out.append(diskTrack)
            }
            return out
        }.value

        await onBeforeSavingTagsForTesting?()
        refreshed = await withWhatHappenedMeanwhile(
            refreshed, since: Dictionary(existingTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        )
        guard self.activeLibraryGeneration == startLibraryGen else { return nil }
        guard !refreshed.isEmpty else { return 0 }
        var affectedHashes: Set<String> = []
        for old in existingTracks {
            if let h = old.artworkHash, !h.isEmpty { affectedHashes.insert(h) }
        }
        for updated in refreshed {
            if let h = updated.artworkHash, !h.isEmpty { affectedHashes.insert(h) }
        }
        do {
            try await database.upsertTracks(refreshed)
            let stats = try? await database.fetchLibraryStats()
            applyUpsertedTracks(refreshed, refreshedStats: stats)
            if !affectedHashes.isEmpty {
                artworkCache.invalidate(hashes: affectedHashes)
            }
            artworkCacheRevision &+= 1
        } catch {
            showToast(String(localized: "Save Failed"), detail: error.plainText, isError: true)
            return nil
        }
        if registersUndo { registerReloadUndo(from: existingTracks, to: refreshed) }
        return Set(refreshed.map(\.id)).count
    }

    /// A reload throws away what was typed only for the library, so it has a way back. Redo reads the files again.
    private func registerReloadUndo(from old: [Track], to new: [Track]) {
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changes = old.compactMap { before -> (before: Track, after: Track)? in
            guard let after = newByID[before.id],
                  !before.userEditedFields.isEmpty || !Track.diffEditableFields(from: before, to: after).isEmpty else { return nil }
            return (before: before, after: after)
        }
        guard !changes.isEmpty else { return }
        let ids = changes.map { $0.before.id }
        registerLibraryUndo(String(localized: "Reload Tags from File")) { state in
            await state.takeBackReload(changes)
        } redo: { state in
            _ = await state.resyncTracksFromDisk(ids, registersUndo: false)
        }
    }

    private func takeBackReload(_ changes: [(before: Track, after: Track)]) async {
        guard beginWriteOperation() else { return }
        defer { endWriteOperation() }
        do {
            let rows = try await database.fetchTracks(ids: changes.map { $0.before.id }, includeBlobs: true)
            let now = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let restored = changes.compactMap { change -> Track? in
                guard let current = now[change.before.id] else { return nil }
                var row = Self.revertingTagEdit(from: change.before, to: change.after, in: current)
                // Protected again from the next scan, also where the file says the same.
                row.userEditedFields.formUnion(change.before.userEditedFields)
                return row
            }
            guard !restored.isEmpty else { return }
            try await database.upsertTracks(restored)
            applyUpsertedTracks(restored, refreshedStats: try? await database.fetchLibraryStats())
            artworkCache.invalidate(hashes: Set((restored + rows).compactMap(\.artworkHash).filter { !$0.isEmpty }))
            artworkCacheRevision &+= 1
        } catch {
            showToast(String(localized: "Undo Failed"), detail: error.plainText, isError: true)
        }
    }

}

extension Track {
    /// An edit made from `old` takes over the rating, heart and plays of `now`, except those it changes itself.
    mutating func keepWhatHappenedMeanwhile(since old: Track, now: Track) {
        if rating == old.rating {
            rating = now.rating
            ratingUpdatedAt = now.ratingUpdatedAt
        }
        if isLoved == old.isLoved {
            isLoved = now.isLoved
            lovedUpdatedAt = now.lovedUpdatedAt
        }
        if playCount == old.playCount { playCount = now.playCount }
        if skipCount == old.skipCount { skipCount = now.skipCount }
        if lastPlayed == old.lastPlayed { lastPlayed = now.lastPlayed }
        // The place in a long recording is no tag, no edit is about it.
        resumePositionSeconds = now.resumePositionSeconds
    }

    /// The same for an undo, which is older than anything that happened while it ran: all of that wins.
    mutating func takeOverWhatHappened(since old: Track, now: Track) {
        if now.rating != old.rating {
            rating = now.rating
            ratingUpdatedAt = now.ratingUpdatedAt
        }
        if now.isLoved != old.isLoved {
            isLoved = now.isLoved
            lovedUpdatedAt = now.lovedUpdatedAt
        }
        if now.playCount != old.playCount { playCount = now.playCount }
        if now.skipCount != old.skipCount { skipCount = now.skipCount }
        if now.lastPlayed != old.lastPlayed { lastPlayed = now.lastPlayed }
        resumePositionSeconds = now.resumePositionSeconds
    }
}
