import AppKit
import SonoKeepCore

/// One "Remove from Library" and what its undo needs. Undo and redo run one after the other, however fast they are pressed.
@MainActor
final class LibraryRemoval {
    let ids: Set<UUID>
    let libraryGeneration: UInt64
    /// Set while the songs are out of the library.
    var record: RemovedTracksRecord?
    var queueBefore: PlayQueueSnapshot?
    var queueAfter: PlayQueueSnapshot?
    private var lastStep: Task<Void, Never>?

    init(ids: Set<UUID>, libraryGeneration: UInt64) {
        self.ids = ids
        self.libraryGeneration = libraryGeneration
    }

    func then(_ step: @escaping @MainActor () async -> Void) {
        let previous = lastStep
        lastStep = Task { @MainActor in
            await previous?.value
            await step()
        }
    }
}

extension AppState {
    /// The song as the library holds it now, or nil when it was removed.
    func rowToEdit(_ track: Track) async -> Track? {
        let known = tracksByID[track.id] ?? resolvedTrackCache[track.id]
        do {
            return try await database.fetchTrack(id: track.id) ?? known
        } catch {
            return known ?? track
        }
    }

    /// Said when an edit cannot be saved because its song was removed from the library meanwhile.
    func showSongIsGone(_ track: Track?) {
        guard let track else { return }
        showToast(
            String(localized: "Save Failed"),
            detail: String(localized: "Track '\(track.displayTitle)' no longer exists in the active library database."),
            isError: true
        )
    }

    /// Asks first, unless that is switched off in Settings.
    func askBeforeRemovingFromLibrary(count: Int, title: String?, in window: NSWindow?, then remove: @escaping @MainActor () -> Void) {
        guard preferences.confirmBeforeRemovingFromLibrary else { return remove() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if count == 1, let title {
            alert.messageText = String(localized: "Remove “\(title)” from Library?")
        } else {
            alert.messageText = String(localized: "Remove \(count) tracks from Library?")
        }
        alert.informativeText = String(localized: "This removes the selection from your library and playlists. Your audio files will stay on disk.")
        let confirm = alert.addButton(withTitle: String(localized: "Remove from Library"))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Do not ask again")
        let answered: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            if alert.suppressionButton?.state == .on {
                preferences.confirmBeforeRemovingFromLibrary = false
                savePreferences()
            }
            remove()
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: answered) } else { answered(alert.runModal()) }
    }

    /// Takes songs out of the library, the playlists and Up Next. The files stay on disk.
    /// - Parameter undoable: `false` where the caller has an undo of its own or is one.
    public func removeTracksFromLibrary(_ ids: Set<UUID>, undoable: Bool = true) async {
        guard !ids.isEmpty else { return }
        let root = primaryState ?? self
        let removal = LibraryRemoval(ids: ids, libraryGeneration: root.activeLibraryGeneration)
        guard await root.carryOut(removal, in: self) else { return }
        guard undoable, removal.record != nil else {
            if let record = removal.record { try? await root.database.discardRemovedTracks(record) }
            showRemovalToast(removal, on: nil, offersUndo: false)
            return
        }
        let undoManager = self.undoManager
        if let undoManager { root.registerUndo(of: removal, isRemoved: true, on: undoManager, in: self) }
        showRemovalToast(removal, on: undoManager, offersUndo: true)
    }

    private func showRemovalToast(_ removal: LibraryRemoval, on undoManager: UndoManager?, offersUndo: Bool) {
        let title = String(localized: "Tracks Removed")
        let detail = String(localized: "Removed \(countText(removal.ids.count, "track")) from Library (files kept on disk)")
        guard offersUndo else {
            showToast(title, detail: detail)
            return
        }
        showToast(title, detail: detail, actionTitle: String(localized: "Undo")) { [weak self, weak undoManager] in
            guard let self else { return }
            // Used up here, so Edit > Undo goes on with the step before this one.
            undoManager?.removeAllActions(withTarget: removal)
            let root = primaryState ?? self
            removal.then { [weak root, weak self] in
                guard let root, let self else { return }
                await root.takeBack(removal, in: self)
            }
        }
    }

    /// `window` is where the songs were removed, and where the messages belong.
    private func registerUndo(of removal: LibraryRemoval, isRemoved: Bool, on undoManager: UndoManager, in window: AppState) {
        trackRegisteredUndoManager(undoManager)
        // The undo manager does not keep its target, so the closure does.
        undoManager.registerUndo(withTarget: removal) { [removal, weak self, weak window, weak undoManager] _ in
            guard let self, let undoManager,
                  self.activeLibraryGeneration == removal.libraryGeneration, !self.isSwitchingLibrary else { return }
            self.registerUndo(of: removal, isRemoved: !isRemoved, on: undoManager, in: window ?? self)
            removal.then { [weak self, weak window] in
                guard let self else { return }
                if isRemoved {
                    await self.takeBack(removal, in: window ?? self)
                } else {
                    _ = await self.carryOut(removal, in: window ?? self)
                }
            }
        }
        undoManager.setActionName(String(localized: "Remove from Library"))
    }

    private func carryOut(_ removal: LibraryRemoval, in window: AppState) async -> Bool {
        guard removal.record == nil, activeLibraryGeneration == removal.libraryGeneration, beginWriteOperation() else { return false }
        defer { endWriteOperation() }
        let ids = removal.ids
        do {
            removal.record = try await database.removeTracksKeepingRecord(ids: Array(ids))
        } catch {
            window.showToast(String(localized: "Remove Failed"), detail: error.plainText, isError: true)
            return false
        }
        if let currentID = currentTrack?.id, ids.contains(currentID) {
            playbackEngine.stop()
            currentTrack = nil
            if activeAlbumSessionTracker != nil {
                endAlbumSessionOnInterrupt()
            }
        }
        if manualPlaylists.contains(where: { $0.trackIDs.contains { ids.contains($0) } }) {
            manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
        }
        try? await spotlightIndexer.deleteTracks(ids: Array(ids))
        let stats = try? await database.fetchLibraryStats()
        removal.queueBefore = queueManager.snapshot()
        applyDeletedTrackIDs(ids, refreshedStats: stats)
        removal.queueAfter = queueManager.snapshot()
        reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
        return true
    }

    private func takeBack(_ removal: LibraryRemoval, in window: AppState) async {
        guard let record = removal.record,
              activeLibraryGeneration == removal.libraryGeneration, beginWriteOperation() else { return }
        defer { endWriteOperation() }
        do {
            let rescanned = try await database.restoreRemovedTracks(record)
            removal.record = nil
            await follow(rescanned)
        } catch {
            window.showToast(String(localized: "Undo Failed"), detail: error.plainText, isError: true)
            return
        }
        manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
        await reloadTracksFromDatabase()
        await putQueueBack(after: removal)
        reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
        window.showToast(
            String(localized: "Tracks Restored"),
            detail: String(localized: "\(countText(record.trackIDs.count, "track")) back in the library")
        )
        indexInSpotlight(record.trackIDs)
    }

    /// A scan has added some of the files again before the undo. Whatever plays or waits under those new entries goes on
    /// as the restored songs.
    private func follow(_ rescanned: [UUID: UUID]) async {
        guard !rescanned.isEmpty else { return }
        var queue = queueManager.snapshot()
        if queue.queue.contains(where: { rescanned[$0] != nil }) {
            queue.queue = queue.queue.map { rescanned[$0] ?? $0 }
            queue.originalOrder = queue.originalOrder.map { rescanned[$0] ?? $0 }
            queueManager.restore(from: queue)
        }
        if let playing = currentTrack, let restoredID = rescanned[playing.id],
           let restored = try? await database.fetchTrack(id: restoredID) {
            currentTrack = restored
        }
        let gone = Set(rescanned.keys)
        try? await spotlightIndexer.deleteTracks(ids: Array(gone))
        applyDeletedTrackIDs(gone)
    }

    /// Up Next gets the songs back unless it has been changed since.
    private func putQueueBack(after removal: LibraryRemoval) async {
        guard let before = removal.queueBefore, let after = removal.queueAfter,
              before.queue != after.queue, queueManager.queue == after.queue else {
            syncQueueSnapshot()
            return
        }
        restoreQueueOrder(from: before)
        syncQueueSnapshot()
        if currentTrack == nil, let id = queueManager.currentTrackID, let track = await resolveFullTrack(id: id) {
            currentTrack = track
        }
        preloadNextInEngine()
    }

    private func indexInSpotlight(_ ids: [UUID]) {
        guard preferences.spotlightIndexingEnabled else { return }
        let database = database
        let indexer = spotlightIndexer
        Task.detached(priority: .utility) {
            for start in stride(from: 0, to: ids.count, by: 500) {
                let tracks = (try? await database.fetchTracks(ids: Array(ids[start..<min(start + 500, ids.count)]))) ?? []
                try? await indexer.indexTracks(tracks)
            }
        }
    }
}
