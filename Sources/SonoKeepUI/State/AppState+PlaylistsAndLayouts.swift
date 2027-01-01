import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepSync

@MainActor
extension AppState {
    // MARK: - Playlists & Virtual Tags & Layouts
    public func saveSearchAsSmartPlaylist(name: String) async {
        await saveFocusAsSmartPlaylist(name: name)
    }

    public func createManualPlaylist(name: String, folderID: UUID? = nil, trackIDs: [UUID] = []) async {
        if let primary = primaryState {
            await primary.createManualPlaylist(name: name, folderID: folderID, trackIDs: trackIDs)
            return
        }
        do {
            try await createManualPlaylistChecked(name: name, folderID: folderID, trackIDs: trackIDs)
        } catch {
            showToast(error.plainText)
        }
    }

    func createManualPlaylistChecked(name: String, folderID: UUID? = nil, trackIDs: [UUID]) async throws {
        if let primaryState {
            return try await primaryState.createManualPlaylistChecked(name: name, folderID: folderID, trackIDs: trackIDs)
        }
        guard databaseOpenError == nil, beginWriteOperation() else { throw MusicWorkspaceError.unavailable }
        defer { endWriteOperation() }
        let p = ManualPlaylist(name: name, folderID: folderID, trackIDs: trackIDs)
        try await database.upsertManualPlaylist(p)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        registerUndo(ofNew: .playlist(p.id), String(localized: "New Playlist"))
        showToast(String(localized: "Playlist Created"), detail: name)
    }

    public func reorderManualPlaylistTracks(playlistID: UUID, orderedTrackIDs: [UUID]) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.setManualPlaylistTrackIDs(
                playlistID: playlistID,
                trackIDs: orderedTrackIDs,
                actionName: String(localized: "Reorder Playlist"),
                toastTitle: nil,
                toastDetail: nil,
                undoManager: initiatingUndo
            )
            return
        }
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: orderedTrackIDs,
            actionName: String(localized: "Reorder Playlist"),
            toastTitle: nil,
            toastDetail: nil,
            undoManager: initiatingUndo
        )
    }

    func setManualPlaylistTrackIDs(
        playlistID: UUID,
        trackIDs: [UUID],
        actionName: String,
        toastTitle: String?,
        toastDetail: String?,
        toastSeconds: Double = 3.5,
        undoManager: UndoManager?
    ) async {
        guard let index = manualPlaylists.firstIndex(where: { $0.id == playlistID }) else { return }
        let before = manualPlaylists[index]
        let previousIDs = before.trackIDs
        guard previousIDs != trackIDs else { return }
        var p = before
        p.trackIDs = trackIDs
        p.dateModified = Date()
        // Shown at once. While a scan keeps the database busy, the next edit must start from this one, not from the
        // playlist without it.
        manualPlaylists[index] = p
        recomputeDisplayedTracks()
        playlistWritesUnderway += 1
        do {
            try await database.upsertManualPlaylist(p)
        } catch {
            playlistWritesUnderway -= 1
            if let index = manualPlaylists.firstIndex(where: { $0.id == playlistID }), manualPlaylists[index].trackIDs == trackIDs {
                manualPlaylists[index] = before
                recomputeDisplayedTracks()
            }
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return
        }
        playlistWritesUnderway -= 1
        if let undoManager {
            registerManualPlaylistUndo(
                playlistID: playlistID,
                previousIDs: previousIDs,
                nextIDs: trackIDs,
                actionName: actionName,
                on: undoManager
            )
        }
        if let toastTitle, let toastDetail {
            showToast(toastTitle, detail: toastDetail, durationSeconds: toastSeconds)
        }
        // Something else may have read the playlists just before this edit was saved.
        guard playlistWritesUnderway == 0, let saved = try? await database.fetchManualPlaylists(), playlistWritesUnderway == 0 else { return }
        let isStale = saved.first { $0.id == playlistID }?.trackIDs != manualPlaylists.first { $0.id == playlistID }?.trackIDs
        manualPlaylists = saved
        if isStale { recomputeDisplayedTracks() }
    }

    func registerManualPlaylistUndo(
        playlistID: UUID,
        previousIDs: [UUID],
        nextIDs: [UUID],
        actionName: String,
        on undoManager: UndoManager
    ) {
        // Opening another library empties these: a restored copy of a library has playlists with the same ids.
        trackRegisteredUndoManager(undoManager)
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            if let undoManager {
                target.registerManualPlaylistUndo(
                    playlistID: playlistID,
                    previousIDs: nextIDs,
                    nextIDs: previousIDs,
                    actionName: actionName,
                    on: undoManager
                )
            }
            Task { @MainActor in
                guard let now = target.manualPlaylists.first(where: { $0.id == playlistID })?.trackIDs else { return }
                await target.setManualPlaylistTrackIDs(
                    playlistID: playlistID,
                    trackIDs: Self.repeating(from: nextIDs, to: previousIDs, in: now),
                    actionName: actionName,
                    toastTitle: nil,
                    toastDetail: nil,
                    undoManager: nil
                )
            }
        }
        undoManager.setActionName(actionName)
    }

    /// Makes the change that led from `before` to `after` in `now`. Songs that another window or the phone has added or
    /// removed since then stay as they are.
    nonisolated static func repeating(from before: [UUID], to after: [UUID], in now: [UUID]) -> [UUID] {
        guard now != before else { return after }
        /// A song can be in a playlist more than once, so every copy counts for itself.
        struct Copy: Hashable {
            let id: UUID
            let number: Int
        }
        func copies(_ ids: [UUID]) -> [Copy] {
            var seen: [UUID: Int] = [:]
            return ids.map { id in
                seen[id, default: 0] += 1
                return Copy(id: id, number: seen[id, default: 0])
            }
        }
        let old = copies(before), new = copies(after)
        let oldSet = Set(old), newSet = Set(new)
        var result = copies(now).filter { newSet.contains($0) || !oldSet.contains($0) }

        // A new order applies to the songs it was made for. They share out the places they have now.
        if old.filter(newSet.contains) != new.filter(oldSet.contains) {
            let present = Set(result)
            let moved = oldSet.intersection(newSet)
            var ordered = new.filter { moved.contains($0) && present.contains($0) }.makeIterator()
            result = result.map { moved.contains($0) ? (ordered.next() ?? $0) : $0 }
        }

        // What comes back goes behind the song it stood behind.
        let present = Set(result)
        var behind: [Copy?: [Copy]] = [:]
        var previous: Copy?
        for copy in new {
            if present.contains(copy) {
                previous = copy
            } else if !oldSet.contains(copy) {
                behind[previous, default: []].append(copy)
            }
        }
        var merged = behind[nil] ?? []
        for copy in result {
            merged.append(copy)
            merged.append(contentsOf: behind[copy] ?? [])
        }
        return merged.map(\.id)
    }

    /// Adds dropped files and folders to the library, and to a playlist when they were dropped on one. There they keep
    /// the order of the drop, a folder the order of its files, and songs the library already has come along.
    public func importDroppedURLs(
        _ urls: [URL],
        targetPlaylistID: UUID? = nil,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) async {
        let initiatingUndo = self.undoManager
        let target = targetPlaylistID.map(DropTarget.playlist) ?? .library
        await (primaryState ?? self).importDroppedURLs(
            urls, to: target, isMacAppStore: isMacAppStore, undoManager: initiatingUndo
        )
    }

    /// Adds dropped files and folders to the library and to the end of the queue, there in one step for Undo.
    func importDroppedURLsToQueue(_ urls: [URL], isMacAppStore: Bool = AppDistribution.isMacAppStore) async {
        await (primaryState ?? self).importDroppedURLs(urls, to: .queue, isMacAppStore: isMacAppStore, undoManager: nil)
    }

    private enum DropTarget {
        case library, playlist(UUID), queue

        var isLibrary: Bool {
            if case .library = self { return true }
            return false
        }
    }

    private func importDroppedURLs(
        _ urls: [URL], to target: DropTarget, isMacAppStore: Bool, undoManager: UndoManager?
    ) async {
        guard !urls.isEmpty else { return }
        // The files may be on a slow or sleeping drive, so nothing here asks for them on the main thread.
        let dropped = await Task.detached(priority: .userInitiated) { DroppedFiles(urls, isMacAppStore: isMacAppStore) }.value
        if dropped.inOrder.isEmpty, dropped.playlists.isEmpty, dropped.skippedWMACount == 0, !dropped.others.isEmpty {
            // Without a word it would look as if SonoKeep had not noticed them.
            let names = dropped.others.prefix(3).map { "“\($0.lastPathComponent)”" }.formatted(.list(type: .and))
            showToast(
                String(localized: "Files Not Added"), detail: String(localized: "SonoKeep has not found any songs it can play in \(names)."),
                isError: true, durationSeconds: 6.0
            )
            return
        }

        var idsByPath: [String: [UUID]] = [:]
        var unreadableCount = 0, skippedWMACount = 0, wasStopped = false
        if target.isLibrary { await addDroppedFolders(dropped.folders, isMacAppStore: isMacAppStore) }
        for folder in dropped.folders where !target.isLibrary {
            let read = await songsOfDroppedFolder(folder, isMacAppStore: isMacAppStore)
            idsByPath[folder.path] = read.songs.trackIDs
            skippedWMACount += read.songs.skippedWMACount
            wasStopped = read.wasStopped
            if wasStopped { break }
            unreadableCount += read.songs.unreadableCount
        }

        if !wasStopped, dropped.songFileCount > 0 || dropped.skippedWMACount > 0 {
            // With a folder in the drop, its message must not be replaced by "Already in Your Library".
            let saysSo = target.isLibrary || dropped.folders.isEmpty
            if let read = await addDroppedSongs(dropped, saysSo: saysSo, target: target) {
                await keepAccess(to: dropped.audio + dropped.cueSheets, isMacAppStore: isMacAppStore)
                idsByPath.merge(read.songs.idsByPath) { first, _ in first }
                unreadableCount += read.songs.unreadableCount
                wasStopped = read.wasStopped
            } else {
                unreadableCount += dropped.songFileCount
            }
            skippedWMACount += dropped.skippedWMACount
        }

        let songs = dropped.inOrder.flatMap { idsByPath[$0.path] ?? [] }
        let note = Self.dropNote(unreadable: unreadableCount, skippedWMA: skippedWMACount)
        if !songs.isEmpty, case .queue = target {
            appendToQueue(await resolveFullTracks(ids: songs))
            if wasStopped || !note.isEmpty {
                let added = String(localized: "Added to Queue"), count = countText(songs.count, "track")
                let detail = wasStopped ? "\(added) · \(count)" : count
                showToast(
                    wasStopped ? String(localized: "Adding Stopped") : added,
                    detail: note.isEmpty ? detail : "\(detail). \(note)",
                    durationSeconds: 6.0
                )
            }
        } else if !songs.isEmpty, let playlist = targetPlaylist(target) {
            let added = String(localized: "Added to \(playlist.name)")
            let count = countText(songs.count, "track")
            let detail = wasStopped ? "\(added) · \(count)" : count
            await setManualPlaylistTrackIDs(
                playlistID: playlist.id,
                trackIDs: playlist.trackIDs + songs,
                actionName: String(localized: "Add to \(playlist.name)"),
                toastTitle: wasStopped ? String(localized: "Adding Stopped") : added,
                toastDetail: note.isEmpty ? detail : "\(detail). \(note)",
                toastSeconds: note.isEmpty && !wasStopped ? 3.5 : 6.0,
                undoManager: undoManager
            )
        } else if songs.isEmpty, wasStopped, !dropped.folders.isEmpty {
            showToast(String(localized: "Adding Stopped"), detail: String(localized: "Nothing in your library was changed."))
        }

        for plURL in dropped.playlists {
            await importPlaylistFile(plURL)
        }
    }

    /// Asked for again after a long scan: the playlist may have been renamed or deleted while it was running.
    private func targetPlaylist(_ target: DropTarget) -> ManualPlaylist? {
        guard case .playlist(let id) = target else { return nil }
        return manualPlaylists.first { $0.id == id }
    }

    /// The library folder that a dropped folder is, or lies in.
    private func librarySource(holding folder: URL) -> LibrarySource? {
        func root(_ source: LibrarySource) -> String {
            URL(fileURLWithPath: source.rootPath, isDirectory: true).standardizedFileURL.path
        }
        return sources.first { root($0) == folder.path } ?? sources.first { DroppedFiles.isInside(folder.path, folder: root($0)) }
    }

    /// Makes the folder a library folder, or reads the one again that holds it.
    private func addDroppedFolder(_ folder: URL, isMacAppStore: Bool) async {
        if let existing = librarySource(holding: folder) {
            await scanSource(existing, isMacAppStore: isMacAppStore)
        } else {
            await addSource(url: folder, mode: .nonDestructive)
        }
    }

    /// The same for several, in the order of the drop. The new ones are all in the library before the first one is read; see
    /// `addSources`.
    private func addDroppedFolders(_ folders: [URL], isMacAppStore: Bool) async {
        var toRead: [UUID] = [], new: Set<UUID> = []
        for folder in folders {
            var source = librarySource(holding: folder)
            if source == nil {
                source = await saveSource(url: folder)
                if let source { new.insert(source.id) }
            }
            if let source, !toRead.contains(source.id) { toRead.append(source.id) }
        }
        for id in toRead {
            if new.contains(id) {
                await readAddedSources([id])
            } else if let known = sources.first(where: { $0.id == id }) {
                await scanSource(known, isMacAppStore: isMacAppStore)
            }
        }
    }

    /// Scans a dropped folder unless every song in it is known, and returns its songs. A stopped scan returns those it read.
    private func songsOfDroppedFolder(_ folder: URL, isMacAppStore: Bool) async -> (songs: DroppedFiles.Songs, wasStopped: Bool) {
        func read() async -> (songs: DroppedFiles.Songs, wasStopped: Bool)? {
            guard var part = librarySource(holding: folder) else { return nil }
            part.rootPath = folder.path
            let place = part, db = database
            let work = runningWork.begin(String(localized: "Adding files…"))
            defer { runningWork.end(work) }
            let songs = await Task.detached(priority: .userInitiated) {
                try? await DroppedFiles.songs(in: place, isMacAppStore: isMacAppStore, database: db, work: work)
            }.value
            return (songs: songs ?? DroppedFiles.Songs(), wasStopped: work.stopRequested)
        }

        if let known = await read(), known.wasStopped || (known.songs.unreadableCount == 0 && !known.songs.trackIDs.isEmpty) {
            return known
        }
        await addDroppedFolder(folder, isMacAppStore: isMacAppStore)
        var wasStopped = false
        if let source = librarySource(holding: folder) { wasStopped = await !finishesScan(of: source.id) }
        guard let after = await read() else { return (songs: DroppedFiles.Songs(), wasStopped: wasStopped) }
        return (songs: after.songs, wasStopped: wasStopped || after.wasStopped)
    }

    static func dropNote(unreadable: Int, skippedWMA: Int) -> String {
        var notes: [String] = []
        if unreadable > 0 { notes.append(String(localized: "Could not be read: \(countText(unreadable, "file")).")) }
        if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMA) { notes.append(wmaNotice) }
        return notes.joined(separator: " ")
    }

    /// Nil when nothing could be added at all. Songs for a playlist or the queue are announced once they are in it.
    private func addDroppedSongs(
        _ dropped: DroppedFiles, saysSo: Bool, target: DropTarget
    ) async -> (songs: DroppedFiles.Songs, wasStopped: Bool)? {
        guard beginWriteOperation() else { return nil }
        defer { endWriteOperation() }
        let work = runningWork.begin(String(localized: "Adding files…"), total: dropped.songFileCount)
        defer { runningWork.end(work) }
        let db = database
        let read = await Task.detached(priority: .userInitiated) { await dropped.readSongs(database: db, work: work) }.value

        if !read.newTracks.isEmpty {
            do {
                try await database.upsertTracks(read.newTracks)
            } catch {
                showToast(String(localized: "Files Not Added"), detail: error.plainText, isError: true)
                return nil
            }
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(read.newTracks)
            }
            await reloadTracksFromDatabase()
        }

        let result = (songs: read, wasStopped: work.stopRequested)
        guard saysSo else { return result }
        let note = Self.dropNote(unreadable: read.unreadableCount, skippedWMA: dropped.skippedWMACount)
        func say(_ title: String, _ detail: String?, isError: Bool = false) {
            let parts = [detail.map { note.isEmpty ? $0 : $0 + "." }, note.isEmpty ? nil : note].compactMap { $0 }
            showToast(title, detail: parts.joined(separator: " "), isError: isError, durationSeconds: note.isEmpty ? 3.5 : 6.0)
        }

        var isForQueue = false
        if case .queue = target { isForQueue = true }
        if !read.trackIDs.isEmpty, isForQueue || targetPlaylist(target) != nil {
            return result
        } else if work.stopRequested {
            say(String(localized: "Adding Stopped"), String(localized: "Added \(countText(read.newTracks.count, "track"))"))
        } else if !read.newTracks.isEmpty {
            say(String(localized: "Imported Tracks"), String(localized: "Added \(countText(read.newTracks.count, "track"))"))
        } else if !read.trackIDs.isEmpty {
            say(String(localized: "Already in Your Library"), countText(read.trackIDs.count, "track"))
        } else if read.unreadableCount > 0 {
            say(String(localized: "Files Not Added"), nil, isError: true)
        } else if dropped.skippedWMACount > 0 {
            say(String(localized: "WMA Files Skipped"), nil)
        }
        return result
    }

    /// Every track in the library. `allTracks` is empty while a large library is paged from the database, so anything
    /// that compares against or exports the whole library has to ask here instead of reading `allTracks`.
    func wholeLibraryTracks() async throws -> [Track] {
        if !allTracks.isEmpty || libraryStats.totalTracks == 0 { return allTracks }
        return try await database.fetchAllTracks()
    }

    /// The library songs an imported playlist file means, in its order.
    public func matchTrackIDsForImportedPlaylist(_ imported: ImportedPlaylist) async -> [UUID] {
        let entries = imported.entries
        if allTracks.isEmpty {
            let byPath = (try? await database.fetchTrackIDsByLowercasedPaths(entries.map { $0.filePath.lowercased() })) ?? [:]
            let exact = entries.compactMap { byPath[$0.filePath.lowercased()] }
            if exact.count == entries.count { return exact }
        }
        guard let library = try? await wholeLibraryTracks() else { return [] }
        return await Task.detached(priority: .userInitiated) { PlaylistFileIO.matchTracks(entries, in: library) }.value
    }

    /// Makes a playlist from a playlist file. Says so when none of its songs are in the library.
    public func importPlaylistFile(_ url: URL) async {
        let work = musicRoot.runningWork.begin(String(localized: "Importing…"), canStop: false)
        defer { musicRoot.runningWork.end(work) }
        let imported: ImportedPlaylist
        do {
            // From a sleeping drive or a server even a small file can take seconds.
            imported = try await Task.detached(priority: .userInitiated) { try PlaylistFileIO.importPlaylist(from: url) }.value
        } catch {
            showToast(String(localized: "Playlist Not Imported"), detail: UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import playlist file.")), durationSeconds: 6.0)
            return
        }
        let matchedIDs = await matchTrackIDsForImportedPlaylist(imported)
        guard !matchedIDs.isEmpty else {
            showToast(String(localized: "Playlist Not Imported"), detail: String(localized: "None of the songs in “\(imported.name)” are in your library. Add them first, then import the playlist again."), durationSeconds: 6.0)
            return
        }
        await createManualPlaylist(name: imported.name, trackIDs: matchedIDs)
        if matchedIDs.count < imported.entries.count {
            showToast(String(localized: "Playlist Created"), detail: String(localized: "Matched \(matchedIDs.count) of \(imported.entries.count) songs in your library."), durationSeconds: 6.0)
        }
    }

    public func addTracks(_ ids: [UUID], toManualPlaylist playlistID: UUID) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.addTracksInternal(ids, toManualPlaylist: playlistID, undoManager: initiatingUndo)
            return
        }
        await addTracksInternal(ids, toManualPlaylist: playlistID, undoManager: initiatingUndo)
    }

    func addTracksInternal(_ ids: [UUID], toManualPlaylist playlistID: UUID, undoManager: UndoManager?) async {
        guard !ids.isEmpty, let p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        var nextIDs = p.trackIDs
        nextIDs.append(contentsOf: ids)
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: nextIDs,
            actionName: String(localized: "Add to \(p.name)"),
            toastTitle: String(localized: "Added to \(p.name)"),
            toastDetail: countText(ids.count, "track"),
            undoManager: undoManager
        )
    }

    /// Removes every copy of `ids` from the playlist.
    public func removeTracks(_ ids: Set<UUID>, fromManualPlaylist playlistID: UUID) async {
        await removeTracks(ids, fromManualPlaylist: playlistID) { $0.filter { !ids.contains($0) } }
    }

    /// Removes only the given copies of each song. Copies count from 0 at the top of the playlist.
    public func removeTracks(_ copies: [UUID: IndexSet], fromManualPlaylist playlistID: UUID) async {
        await removeTracks(Set(copies.keys), fromManualPlaylist: playlistID) { Self.removing(copies, from: $0) }
    }

    nonisolated static func removing(_ copies: [UUID: IndexSet], from trackIDs: [UUID]) -> [UUID] {
        var seen: [UUID: Int] = [:]
        return trackIDs.filter { id in
            guard let removed = copies[id] else { return true }
            let copy = seen[id, default: 0]
            seen[id] = copy + 1
            return !removed.contains(copy)
        }
    }

    private func removeTracks(
        _ ids: Set<UUID>,
        fromManualPlaylist playlistID: UUID,
        remaining: ([UUID]) -> [UUID]
    ) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.removeTracksInternal(ids, fromManualPlaylist: playlistID, undoManager: initiatingUndo, remaining: remaining)
            selectedTrackIDs.subtract(ids)
            return
        }
        await removeTracksInternal(ids, fromManualPlaylist: playlistID, undoManager: initiatingUndo, remaining: remaining)
        selectedTrackIDs.subtract(ids)
    }

    private func removeTracksInternal(
        _ ids: Set<UUID>,
        fromManualPlaylist playlistID: UUID,
        undoManager: UndoManager?,
        remaining: ([UUID]) -> [UUID]
    ) async {
        guard !ids.isEmpty, let p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        let nextIDs = remaining(p.trackIDs)
        let removedCount = p.trackIDs.count - nextIDs.count
        guard removedCount > 0 else { return }
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: nextIDs,
            actionName: String(localized: "Remove from \(p.name)"),
            toastTitle: String(localized: "Removed from \(p.name)"),
            toastDetail: countText(removedCount, "track"),
            undoManager: undoManager
        )
    }

    /// Removes tracks from SonoKeep's local database and playlists without deleting or modifying files on disk.
    /// Evaluates a smart playlist off the main thread. Reads the rows from SQLite when a large library is not in memory.
    public func smartPlaylistTracks(_ playlist: SmartPlaylist) async -> [Track] {
        let loadedTracks = allTracks
        let needsRows = loadedTracks.isEmpty && libraryStats.totalTracks > 0
        let db = database
        let evaluator = smartPlaylistEvaluator
        let definitions = virtualTags
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let manuals = manualPlaylists
        let smarts = smartPlaylists
        return await Task.detached(priority: .userInitiated) {
            let tracks = needsRows ? ((try? await db.fetchAllTracks()) ?? []) : loadedTracks
            return evaluator.evaluate(
                playlist,
                tracks: tracks,
                virtualTagDefinitions: definitions,
                sourceNames: sourceNames,
                randomSeed: Self.randomOrderSeed,
                manualPlaylists: manuals,
                smartPlaylists: smarts
            )
        }.value
    }

    /// Puts a playlist into a folder, or back to the top level for nil.
    public func moveManualPlaylist(id: UUID, toFolder folderID: UUID?) async {
        let initiatingUndo = self.undoManager
        await (primaryState ?? self).moveManualPlaylist(id: id, toFolder: folderID, undoManager: initiatingUndo)
    }

    private func moveManualPlaylist(id: UUID, toFolder folderID: UUID?, undoManager: UndoManager?) async {
        guard let index = manualPlaylists.firstIndex(where: { $0.id == id }), manualPlaylists[index].folderID != folderID else { return }
        let previous = manualPlaylists[index].folderID
        var playlist = manualPlaylists[index]
        playlist.folderID = folderID
        playlist.dateModified = Date()
        // Shown at once: songs added while a scan keeps the database busy would otherwise put it back into its old folder.
        manualPlaylists[index] = playlist
        playlistWritesUnderway += 1
        do {
            try await database.upsertManualPlaylist(playlist)
        } catch {
            playlistWritesUnderway -= 1
            if let index = manualPlaylists.firstIndex(where: { $0.id == id }), manualPlaylists[index].folderID == folderID {
                manualPlaylists[index].folderID = previous
            }
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return
        }
        playlistWritesUnderway -= 1
        if playlistWritesUnderway == 0, let saved = try? await database.fetchManualPlaylists(), playlistWritesUnderway == 0 {
            manualPlaylists = saved
        }
        if let undoManager { registerFolderUndo(playlistID: id, previous: previous, next: folderID, on: undoManager) }
    }

    private func registerFolderUndo(playlistID: UUID, previous: UUID?, next: UUID?, on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            if let undoManager {
                target.registerFolderUndo(playlistID: playlistID, previous: next, next: previous, on: undoManager)
            }
            Task { @MainActor in
                // Another window may have deleted the folder since.
                let folder = previous.flatMap { id in target.playlistFolders.contains { $0.id == id } ? id : nil }
                await target.moveManualPlaylist(id: playlistID, toFolder: folder, undoManager: nil)
            }
        }
        undoManager.setActionName(String(localized: "Move to Folder"))
    }

    /// Makes one change in the library file. False when that failed: the reason was shown then, and nothing else may happen.
    func isSaved(_ change: @MainActor () async throws -> Void) async -> Bool {
        do {
            try await change()
            return true
        } catch {
            showToast(String(localized: "Save Failed"), detail: error.plainText, isError: true)
            return false
        }
    }

    @discardableResult
    public func upsertVirtualTag(_ def: VirtualTagDefinition) async -> Bool {
        if let primary = primaryState { return await primary.upsertVirtualTag(def) }
        guard await isSaved({ try await database.upsertVirtualTag(def) }) else { return false }
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
        return true
    }

    @discardableResult
    public func deleteVirtualTag(id: UUID) async -> Bool {
        if let primary = primaryState { return await primary.deleteVirtualTag(id: id) }
        guard await isSaved({ try await database.deleteVirtualTag(id: id) }) else { return false }
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
        return true
    }

    // MARK: - Unified Workspace Layouts & Customisation

    func registerCustomisationUndo(
        actionName: String,
        _ handler: @escaping @MainActor (AppState) -> Void
    ) {
        guard let um = undoManagerInFront else { return }
        trackRegisteredUndoManager(um)
        let needsExplicitGroup = !um.groupsByEvent
        if needsExplicitGroup { um.beginUndoGrouping() }
        um.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                handler(target)
            }
        }
        um.setActionName(actionName)
        if needsExplicitGroup { um.endUndoGrouping() }
    }

    /// Undo and Redo for something that belongs to the library that is open now.
    func registerLibraryUndo(
        _ actionName: String,
        undo: @escaping @MainActor (AppState) async -> Void,
        redo: @escaping @MainActor (AppState) async -> Void
    ) {
        let library = activeLibraryGeneration
        registerCustomisationUndo(actionName: actionName) { state in
            guard state.activeLibraryGeneration == library, !state.isSwitchingLibrary else { return }
            state.registerLibraryUndo(actionName, undo: redo, redo: undo)
            Task { await undo(state) }
        }
    }

    public func runGuardingUnsavedInspectorChanges(_ action: @escaping @MainActor () -> Void) {
        if hasUnsavedInspectorChanges {
            if let handler = inspectorUnsavedTransitionHandler {
                handler(action)
            } else {
                pendingInspectorGuardedAction = action
            }
            return
        }
        action()
    }

    public func resolvePendingInspectorGuardedAction(proceed: Bool) {
        let action = pendingInspectorGuardedAction
        pendingInspectorGuardedAction = nil
        if proceed {
            hasUnsavedInspectorChanges = false
            action?()
        }
    }

    public func applyLayout(
        _ layout: WorkspaceLayout,
        persist: Bool = true,
        recordUndo: Bool = true
    ) {
        if persist && layout.id != effectiveActiveLayoutID {
            runGuardingUnsavedInspectorChanges { [weak self] in
                self?.commitApplyLayout(layout, persist: persist, recordUndo: recordUndo)
            }
            return
        }
        commitApplyLayout(layout, persist: persist, recordUndo: recordUndo)
    }

    public func applyBuiltInLayout(
        _ kind: BuiltInLayoutKind,
        persist: Bool = true,
        recordUndo: Bool = true
    ) {
        let target = savedLayouts.first(where: { $0.id == kind.canonicalID || $0.builtInKind == kind })
            ?? WorkspaceLayout.canonicalBuiltIn(for: kind)
        applyLayout(target, persist: persist, recordUndo: recordUndo)
    }

    func commitApplyLayout(
        _ layout: WorkspaceLayout,
        persist: Bool,
        recordUndo: Bool
    ) {
        if layout.builtInKind == .nowPlaying || layout.presentationMode == .nowPlaying {
            let prevWasNowPlaying = isInNowPlaying
            if recordUndo && !prevWasNowPlaying {
                registerCustomisationUndo(actionName: String(localized: "Switch Layout")) { target in
                    target.exitNowPlaying()
                }
            }
            enterNowPlaying()
            return
        }

        let prevLayout = activeLayout
        let prevWasNowPlaying = isInNowPlaying
        let prevDest = destination
        let prevColBrowser = showColumnBrowser
        let prevRightPanel = rightPanel
        let prevSort = sortSpec

        isInNowPlayingMode = false
        nowPlayingReturnSnapshot = nil

        discardStudioDraft()
        self.activeLayout = layout
        studioCenterOverride = nil
        self.showColumnBrowser = layout.showColumnBrowser
        self.rightPanel = layout.rightPanel
        if let tab = InspectorTab(rawValue: layout.inspectorTabRawValue) {
            self.inspectorTab = tab
        }
        self.sortSpec = TrackSortSpec(field: layout.sortColumnID, ascending: layout.sortAscending)

        switch layout.primaryDestination {
        case .albums:
            destination = .albums
        case .artists:
            destination = .artists
        case .classical:
            destination = .classical
        case .tagWorkbench:
            destination = .tagWorkbench
        case .allTracks:
            if layout.builtInKind == .classic {
                if case .albums = destination { destination = .allTracks }
                if case .tagWorkbench = destination { destination = .allTracks }
            } else if !destination.supportsColumnBrowser {
                destination = .allTracks
            }
        case .preserveCurrent:
            break
        }

        preferences.activeLayoutID = layout.id
        preferences.activeLayoutPreset = layout.builtInKind?.legacyPreset
            ?? (layout.presentationMode == .gallery ? .gallery : .browser)

        if persist && !isSecondaryWindow {
            savePreferences()
        }

        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Switch Layout")) { target in
                if prevWasNowPlaying {
                    target.enterNowPlaying()
                } else {
                    target.commitApplyLayout(prevLayout, persist: persist, recordUndo: true)
                    target.destination = prevDest
                    target.showColumnBrowser = prevColBrowser
                    target.rightPanel = prevRightPanel
                    target.sortSpec = prevSort
                }
            }
        }
    }

    public func persistActiveLayoutEdits() {
        // M10: Entering Now Playing (.focus) or restoring session state must never overwrite
        // the user's saved non-Now-Playing layout configuration.
        guard !isRestoringSessionState else { return }
        if isInNowPlaying {
            guard !isSecondaryWindow else { return }
            let nowPlayingPanel = rightPanel
            Task {
                var npLayout = self.savedLayouts.first(where: { $0.id == WorkspaceLayout.nowPlayingID })
                    ?? WorkspaceLayout.canonicalBuiltIn(for: .nowPlaying)
                guard npLayout.rightPanel != nowPlayingPanel else { return }
                npLayout.rightPanel = nowPlayingPanel
                try? await database.upsertSavedLayout(npLayout)
                let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
                self.savedLayouts = fetched
            }
            return
        }
        var layout = activeLayout
        layout.showColumnBrowser = showColumnBrowser
        layout.rightPanel = rightPanel
        layout.inspectorTabRawValue = inspectorTab.rawValue
        layout.sortColumnID = sortSpec.field
        layout.sortAscending = sortSpec.ascending
        self.activeLayout = layout
        if let idx = savedLayouts.firstIndex(where: { $0.id == layout.id }) {
            savedLayouts[idx] = layout
        }
        shareLayoutOptions(layout)
        var written = layout
        if let primaryState, primaryState.activeLayout.id == layout.id {
            // The first window writes this layout as well, with its own page, panels and sort order. Both must say the same.
            written = primaryState.activeLayout
            guard primaryState.savedLayouts.first(where: { $0.id == written.id }) != written else { return }
        }
        if let primaryState, let index = primaryState.savedLayouts.firstIndex(where: { $0.id == written.id }) {
            primaryState.savedLayouts[index] = written
        }
        activeLayoutPersistTask?.cancel()
        activeLayoutPersistTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            try? await self.database.upsertSavedLayout(written)
            guard !Task.isCancelled else { return }
            if let fetched = try? await self.database.fetchSavedLayouts(), !Task.isCancelled {
                self.publishSavedLayouts(fetched)
            }
        }
    }

    /// The list of layouts is the same in every window. The first one passes it on to the others.
    private func publishSavedLayouts(_ layouts: [WorkspaceLayout]) {
        savedLayouts = layouts
        primaryState?.savedLayouts = layouts
    }

    /// Player, status bar, columns and all else that Customize sets belong to the layout, so every window that shows it follows.
    /// Its page, its side panels, their sizes and the sort order stay each window's own.
    private func shareLayoutOptions(_ layout: WorkspaceLayout) {
        for window in otherWindows where window.activeLayout.id == layout.id {
            let next = window.activeLayout.takingOptions(from: layout)
            if next != window.activeLayout { window.activeLayout = next }
        }
    }

    /// Shows a layout that was changed or brought back in all windows that have it open.
    private func showLayoutInItsWindows(_ layout: WorkspaceLayout) {
        for window in [self] + otherWindows where window.activeLayout.id == layout.id {
            window.applyLayout(layout, persist: !window.isSecondaryWindow, recordUndo: false)
        }
    }

    @discardableResult
    private func writeLayout(_ layout: WorkspaceLayout) async -> Bool {
        guard await isSaved({ try await database.upsertSavedLayout(layout) }) else { return false }
        publishSavedLayouts((try? await database.fetchSavedLayouts()) ?? savedLayouts)
        return true
    }

    func buildSnapshotLayout(named name: String, id: UUID = UUID(), sortOrder: Int = 100) -> WorkspaceLayout {
        var layout = activeLayout
        layout.id = id
        layout.name = name
        layout.builtInKind = nil
        layout.sortOrder = sortOrder
        layout.showSidebar = activeLayout.showSidebar && !isInNowPlaying
        layout.showColumnBrowser = showColumnBrowser
        layout.rightPanel = rightPanel
        layout.inspectorTabRawValue = inspectorTab.rawValue
        layout.sortColumnID = sortSpec.field
        layout.sortAscending = sortSpec.ascending
        switch destination {
        case .albums:
            layout.primaryDestination = .albums
            layout.presentationMode = .gallery
        case .artists:
            layout.primaryDestination = .artists
            layout.presentationMode = .standard
        case .classical:
            layout.primaryDestination = .classical
            layout.presentationMode = .standard
        case .tagWorkbench:
            layout.primaryDestination = .tagWorkbench
            layout.presentationMode = .standard
        default:
            layout.primaryDestination = .allTracks
            layout.presentationMode = .standard
        }
        return layout
    }

    @discardableResult
    public func saveCurrentAsLayout(name: String, recordUndo: Bool = true) async -> WorkspaceLayout? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prevActive = activeLayout
        let layout = buildSnapshotLayout(named: trimmed)
        guard await writeLayout(layout) else { return nil }
        self.isInNowPlayingMode = false
        self.nowPlayingReturnSnapshot = nil
        self.activeLayout = layout
        self.preferences.activeLayoutID = layout.id
        self.preferences.activeLayoutPreset = (layout.presentationMode == .gallery) ? .gallery : .browser
        if !isSecondaryWindow {
            savePreferences()
        }
        if recordUndo {
            registerLibraryUndo(String(localized: "Save Layout"), undo: { target in
                _ = await target.deleteLayout(id: layout.id, recordUndo: false)
                target.applyLayout(prevActive, persist: !target.isSecondaryWindow, recordUndo: false)
            }, redo: { target in
                await target.writeLayout(layout)
                target.applyLayout(layout, persist: !target.isSecondaryWindow, recordUndo: false)
            })
        }
        showToast(String(localized: "Layout Saved"), detail: trimmed)
        return layout
    }

    public func updateLayout(id: UUID, recordUndo: Bool = true) async {
        guard let existing = savedLayouts.first(where: { $0.id == id }), !existing.isBuiltIn else { return }
        let updated = buildSnapshotLayout(named: existing.name, id: existing.id, sortOrder: existing.sortOrder)
        guard await writeLayout(updated) else { return }
        if activeLayout.id == updated.id {
            self.activeLayout = updated
        }
        shareLayoutOptions(updated)
        if recordUndo {
            registerLibraryUndo(String(localized: "Update Layout"), undo: { target in
                await target.writeLayout(existing)
                if target.activeLayout.id == existing.id { target.applyLayout(existing, persist: false, recordUndo: false) }
                target.shareLayoutOptions(existing)
            }, redo: { target in
                await target.writeLayout(updated)
                if target.activeLayout.id == updated.id { target.applyLayout(updated, persist: false, recordUndo: false) }
                target.shareLayoutOptions(updated)
            })
        }
        showToast(String(localized: "Layout Updated"), detail: existing.name)
    }

    public func renameLayout(id: UUID, to newName: String, recordUndo: Bool = true) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let existing = savedLayouts.first(where: { $0.id == id }),
              !existing.isBuiltIn else {
            return
        }
        let previousName = existing.name
        guard trimmed != previousName else { return }
        var updated = existing
        updated.name = trimmed
        guard await writeLayout(updated) else { return }
        for window in [self] + otherWindows where window.activeLayout.id == updated.id {
            window.activeLayout.name = trimmed
        }
        if recordUndo {
            registerLayoutNameUndo(id: id, back: previousName, forward: trimmed)
        }
        showToast(String(localized: "Layout Renamed"), detail: trimmed)
    }

    /// The way back is noted at once, so that it becomes Redo and not one more step of Undo.
    private func registerLayoutNameUndo(id: UUID, back: String, forward: String) {
        registerCustomisationUndo(actionName: String(localized: "Rename Layout")) { target in
            target.registerLayoutNameUndo(id: id, back: forward, forward: back)
            Task { await target.renameLayout(id: id, to: back, recordUndo: false) }
        }
    }

    @discardableResult
    public func duplicateLayout(id: UUID, recordUndo: Bool = true) async -> WorkspaceLayout? {
        guard let source = savedLayouts.first(where: { $0.id == id }) else { return nil }
        var copy = source
        copy.id = UUID()
        copy.name = String(localized: "\(source.displayName) Copy")
        copy.builtInKind = nil
        copy.sortOrder = 100
        if copy.presentationMode == .nowPlaying {
            copy.presentationMode = .standard
            copy.showSidebar = true
        }
        guard await writeLayout(copy) else { return nil }
        if recordUndo {
            let added = copy
            registerLibraryUndo(String(localized: "Duplicate Layout"), undo: { target in
                _ = await target.deleteLayout(id: added.id, recordUndo: false)
            }, redo: { target in
                await target.writeLayout(added)
            })
        }
        showToast(String(localized: "Layout Duplicated"), detail: copy.name)
        return copy
    }

    @discardableResult
    public func deleteLayout(id: UUID, recordUndo: Bool = true) async -> Bool {
        guard let existing = savedLayouts.first(where: { $0.id == id }),
              !existing.isBuiltIn else {
            return false
        }
        let wasActive = (activeLayout.id == id)
        // A change still being written would bring the layout back.
        for window in [self] + otherWindows { await window.activeLayoutPersistTask?.value }
        guard await isSaved({ try await database.deleteSavedLayout(id: id) }) else { return false }
        publishSavedLayouts((try? await database.fetchSavedLayouts()) ?? savedLayouts)
        if wasActive {
            applyBuiltInLayout(.songs, persist: !isSecondaryWindow, recordUndo: false)
        }
        // A window that still shows the layout would write it back with the next change.
        let others = otherWindows.filter { $0.activeLayout.id == id }.map { WeakWindow(state: $0) }
        for window in others.compactMap(\.state) {
            window.applyBuiltInLayout(.songs, persist: !window.isSecondaryWindow, recordUndo: false)
        }
        if recordUndo {
            registerLibraryUndo(String(localized: "Delete Layout"), undo: { target in
                await target.writeLayout(existing)
                if wasActive {
                    target.applyLayout(existing, persist: !target.isSecondaryWindow, recordUndo: false)
                }
                for window in others.compactMap(\.state) {
                    window.applyLayout(existing, persist: !window.isSecondaryWindow, recordUndo: false)
                }
            }, redo: { target in
                _ = await target.deleteLayout(id: id, recordUndo: false)
            })
        }
        showToast(String(localized: "Layout Deleted"), detail: existing.name)
        return true
    }

    public func resetBuiltInLayout(id: UUID, recordUndo: Bool = true) async {
        guard let existing = savedLayouts.first(where: { $0.id == id }),
              let kind = existing.builtInKind else {
            return
        }
        let canonical = WorkspaceLayout.canonicalBuiltIn(for: kind)
        guard await writeLayout(canonical) else { return }
        // A window that keeps the old version would write it back with the next change.
        showLayoutInItsWindows(canonical)
        if activeLayout.id != canonical.id, kind == .nowPlaying, isInNowPlaying {
            rightPanel = canonical.rightPanel
        }
        if recordUndo {
            registerLibraryUndo(String(localized: "Reset Layout"), undo: { target in
                await target.writeLayout(existing)
                target.showLayoutInItsWindows(existing)
            }, redo: { target in
                await target.writeLayout(canonical)
                target.showLayoutInItsWindows(canonical)
            })
        }
        showToast(String(localized: "Layout Reset"), detail: canonical.displayName)
    }

    // MARK: - Undoable Customisation Setters

    public func setRightPanel(_ mode: RightPanelMode, recordUndo: Bool = true) {
        if studioDraft != nil {
            if mode == .none {
                rememberCurrentRightPanelIfNonEmpty(forDraft: true)
                editWorkspace { $0.rightPanelSlots = [] }
            } else {
                var layout = activeLayout
                layout.rightPanel = mode
                layout.studioExtensions = nil
                let targetSlots = layout.effectiveStudioExtensions.rightPanelSlots
                editWorkspace { $0.rightPanelSlots = targetSlots }
            }
            return
        }
        guard mode != rightPanel || (mode != .none && activeLayout.effectiveStudioExtensions.rightPanelSlots.isEmpty) else { return }
        if activeLayout.effectiveStudioExtensions.rightPanelSlots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) }) && mode != .artworkInspector {
            runGuardingUnsavedInspectorChanges { [weak self] in
                self?.commitRightPanelChange(mode, recordUndo: recordUndo)
            }
            return
        }
        commitRightPanelChange(mode, recordUndo: recordUndo)
    }

    func rememberCurrentRightPanelIfNonEmpty(forDraft: Bool) {
        let current = studioWorkspace
        guard !current.rightPanelSlots.isEmpty else { return }
        // H2: When unentitled, never overwrite remembered multi-slot/tabbed premium layout with free fallback.
        if !forDraft && !hasStudioPassEntitlement {
            let existing = activeLayout.effectiveStudioExtensions
            if existing.rightPanelSlots.count >= 2 || existing.rightPanelSlots.contains(where: \.isTabbed) {
                lastNonEmptyRightPanelByLayout[activeLayout.id] = RememberedRightPanelArrangement(
                    slots: existing.rightPanelSlots,
                    splitFraction: existing.rightPanelSplitFraction
                )
                return
            }
        }
        let saved = RememberedRightPanelArrangement(
            slots: current.rightPanelSlots,
            splitFraction: current.rightPanelSplitFraction
        )
        if forDraft {
            lastNonEmptyDraftRightPanel = saved
        } else {
            lastNonEmptyRightPanelByLayout[activeLayout.id] = saved
        }
    }

    func commitRightPanelChange(_ mode: RightPanelMode, recordUndo: Bool) {
        let previousMode = rightPanel
        let previousExtensions = activeLayout.studioExtensions
        let previousSlots = activeLayout.effectiveStudioExtensions.rightPanelSlots
        let previousSplit = activeLayout.effectiveStudioExtensions.rightPanelSplitFraction

        if mode == .none {
            rememberCurrentRightPanelIfNonEmpty(forDraft: false)
        }

        var nextSlots: [StudioRightPanelSlot] = []
        if mode != .none {
            var temp = activeLayout
            temp.rightPanel = mode
            temp.studioExtensions = nil
            nextSlots = temp.effectiveStudioExtensions.rightPanelSlots
        }

        applyRightPanelSnapshot(
            mode: mode,
            slots: nextSlots,
            splitFraction: previousSplit,
            hadExplicitExtensions: previousExtensions != nil,
            previousMode: previousMode,
            previousSlots: previousSlots,
            previousSplit: previousSplit,
            previousHadExplicitExtensions: previousExtensions != nil,
            actionName: mode == .none ? String(localized: "Hide Right Panel") : String(localized: "Show \(mode.shortDisplayName)"),
            recordUndo: recordUndo
        )
    }

    /// Unified draft-aware right panel visibility toggle that preserves custom multi-slot arrangements and split ratios.
    public func setRightPanelVisible(_ visible: Bool, recordUndo: Bool = true) {
        if studioDraft != nil {
            let currentlyVisible = !studioWorkspace.rightPanelSlots.isEmpty
            guard visible != currentlyVisible else { return }
            if !visible {
                rememberCurrentRightPanelIfNonEmpty(forDraft: true)
                editWorkspace { $0.rightPanelSlots = [] }
            } else {
                let remembered = lastNonEmptyDraftRightPanel ?? lastNonEmptyRightPanelByLayout[activeLayout.id]
                let fallbackSlots: [StudioRightPanelSlot] = {
                    if let remembered, !remembered.slots.isEmpty { return remembered.slots }
                    var temp = activeLayout
                    temp.rightPanel = lastNonNoneRightPanel == .none ? .artworkInspector : lastNonNoneRightPanel
                    temp.studioExtensions = nil
                    return temp.effectiveStudioExtensions.rightPanelSlots
                }()
                editWorkspace { w in
                    w.rightPanelSlots = fallbackSlots
                    if let remembered {
                        w.rightPanelSplitFraction = remembered.splitFraction
                    }
                }
            }
            return
        }

        let currentlyVisible = !studioWorkspace.rightPanelSlots.isEmpty
        guard visible != currentlyVisible else { return }

        if !visible {
            setRightPanel(.none, recordUndo: recordUndo)
            return
        }

        let previousMode = rightPanel
        let previousExtensions = activeLayout.studioExtensions
        let previousSlots = activeLayout.effectiveStudioExtensions.rightPanelSlots
        let previousSplit = activeLayout.effectiveStudioExtensions.rightPanelSplitFraction

        if let remembered = lastNonEmptyRightPanelByLayout[activeLayout.id], !remembered.slots.isEmpty {
            let resolvedSlots = remembered.slots
            var tempExt = activeLayout.effectiveStudioExtensions
            tempExt.rightPanelSlots = resolvedSlots
            let restoredMode = tempExt.panelMode
            applyRightPanelSnapshot(
                mode: restoredMode,
                slots: resolvedSlots,
                splitFraction: remembered.splitFraction,
                hadExplicitExtensions: true,
                previousMode: previousMode,
                previousSlots: previousSlots,
                previousSplit: previousSplit,
                previousHadExplicitExtensions: previousExtensions != nil,
                actionName: String(localized: "Show Right Panel"),
                recordUndo: recordUndo
            )
        } else {
            let target = lastNonNoneRightPanel == .none ? .artworkInspector : lastNonNoneRightPanel
            setRightPanel(target, recordUndo: recordUndo)
        }
    }

    func applyRightPanelSnapshot(
        mode: RightPanelMode,
        slots: [StudioRightPanelSlot],
        splitFraction: Double,
        hadExplicitExtensions: Bool,
        previousMode: RightPanelMode,
        previousSlots: [StudioRightPanelSlot],
        previousSplit: Double,
        previousHadExplicitExtensions: Bool,
        actionName: String,
        recordUndo: Bool
    ) {
        let perform = { [weak self] in
            guard let self else { return }
            self.rightPanel = mode
            self.activeLayout.rightPanel = mode
            if !self.isInNowPlaying {
                if hadExplicitExtensions || slots.count > 1 || (slots.count == 1 && (slots[0].isTabbed || (slots[0].content != .inspector && slots[0].content != .upNext && slots[0].content != .liveLyrics))) {
                    var ext = self.activeLayout.effectiveStudioExtensions
                    ext.rightPanelSlots = slots
                    ext.rightPanelSplitFraction = splitFraction
                    self.activeLayout.studioExtensions = ext
                } else if self.activeLayout.studioExtensions != nil {
                    self.activeLayout.studioExtensions?.rightPanelSlots = slots
                    self.activeLayout.studioExtensions?.rightPanelSplitFraction = splitFraction
                }
            }
            if !slots.isEmpty {
                self.lastNonEmptyRightPanelByLayout[self.activeLayout.id] = RememberedRightPanelArrangement(
                    slots: slots,
                    splitFraction: splitFraction
                )
            }
            self.persistActiveLayoutEdits()
            if recordUndo {
                self.registerCustomisationUndo(actionName: actionName) { target in
                    target.applyRightPanelSnapshot(
                        mode: previousMode,
                        slots: previousSlots,
                        splitFraction: previousSplit,
                        hadExplicitExtensions: previousHadExplicitExtensions,
                        previousMode: mode,
                        previousSlots: slots,
                        previousSplit: splitFraction,
                        previousHadExplicitExtensions: hadExplicitExtensions,
                        actionName: actionName,
                        recordUndo: true
                    )
                }
            }
        }

        let closingInspector = previousSlots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) }) && !slots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) })
        if closingInspector {
            runGuardingUnsavedInspectorChanges(perform)
        } else {
            perform()
        }
    }

    public func toggleRightPanel() {
        setRightPanelVisible(studioWorkspace.rightPanelSlots.isEmpty)
    }

    public func setThemePreset(_ preset: SKThemePreset, recordUndo: Bool = true) {
        let previous = preferences.themePreset
        guard preset != previous else { return }
        preferences.themePreset = preset
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Change Theme")) { target in
                target.setThemePreset(previous, recordUndo: true)
            }
        }
    }

    public func setAccentColor(_ accent: SKAccentColor, recordUndo: Bool = true) {
        let previous = preferences.accentColor
        guard accent != previous else { return }
        preferences.accentColor = accent
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Change Accent Color")) { target in
                target.setAccentColor(previous, recordUndo: true)
            }
        }
    }

    public func setTextSize(_ size: SKTextSize, recordUndo: Bool = true) {
        let previous = preferences.textSize
        guard size != previous else { return }
        preferences.textSize = size
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Change Text Size")) { target in
                target.setTextSize(previous, recordUndo: true)
            }
        }
    }

    public func setRowDensity(_ density: SKRowDensity, recordUndo: Bool = true) {
        let previous = preferences.rowDensity
        guard density != previous else { return }
        preferences.rowDensity = density
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Change Row Density")) { target in
                target.setRowDensity(previous, recordUndo: true)
            }
        }
    }

    public func resetAppearanceToDefault(recordUndo: Bool = true) {
        let prevTheme = preferences.themePreset
        let prevAccent = preferences.accentColor
        let prevText = preferences.textSize
        let prevDensity = preferences.rowDensity
        guard prevTheme != .studio || prevAccent != .system || prevText != .standard || prevDensity != .standard else { return }

        preferences.themePreset = .studio
        preferences.accentColor = .system
        preferences.textSize = .standard
        preferences.rowDensity = .standard
        savePreferences()

        if recordUndo {
            registerCustomisationUndo(actionName: String(localized: "Reset Appearance")) { target in
                let curTheme = target.preferences.themePreset
                let curAccent = target.preferences.accentColor
                let curText = target.preferences.textSize
                let curDensity = target.preferences.rowDensity
                target.preferences.themePreset = prevTheme
                target.preferences.accentColor = prevAccent
                target.preferences.textSize = prevText
                target.preferences.rowDensity = prevDensity
                target.savePreferences()
                target.registerCustomisationUndo(actionName: String(localized: "Reset Appearance")) { redoTarget in
                    redoTarget.preferences.themePreset = curTheme
                    redoTarget.preferences.accentColor = curAccent
                    redoTarget.preferences.textSize = curText
                    redoTarget.preferences.rowDensity = curDensity
                    redoTarget.savePreferences()
                }
            }
        }
    }

    public func updateSidebarConfig(
        _ next: SidebarCustomization,
        actionName: String = String(localized: "Customize Sidebar"),
        recordUndo: Bool = true
    ) {
        var normalized = next
        normalized.normalize()
        let previous = preferences.sidebarConfig
        guard normalized != previous else { return }
        preferences.sidebarConfig = normalized
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: actionName) { target in
                target.updateSidebarConfig(previous, actionName: actionName, recordUndo: true)
            }
        }
    }

    @discardableResult
    public func setSidebarItemVisible(_ item: SidebarItemID, visible: Bool, recordUndo: Bool = true) -> Bool {
        var next = preferences.sidebarConfig
        guard next.setItemVisible(item, visible: visible) else { return false }
        updateSidebarConfig(next, actionName: visible ? String(localized: "Show Sidebar Item") : String(localized: "Hide Sidebar Item"), recordUndo: recordUndo)
        return true
    }

    @discardableResult
    public func setSidebarSectionVisible(_ section: SidebarSectionID, visible: Bool, recordUndo: Bool = true) -> Bool {
        var next = preferences.sidebarConfig
        guard next.setSectionVisible(section, visible: visible) else { return false }
        updateSidebarConfig(next, actionName: visible ? String(localized: "Show Sidebar Section") : String(localized: "Hide Sidebar Section"), recordUndo: recordUndo)
        return true
    }

    public func moveSidebarSections(fromOffsets source: IndexSet, toOffset destination: Int, recordUndo: Bool = true) {
        var next = preferences.sidebarConfig
        next.moveSections(fromOffsets: source, toOffset: destination)
        updateSidebarConfig(next, actionName: String(localized: "Reorder Sidebar Sections"), recordUndo: recordUndo)
    }

    public func moveSidebarItems(in section: SidebarSectionID, fromOffsets source: IndexSet, toOffset destination: Int, recordUndo: Bool = true) {
        var next = preferences.sidebarConfig
        next.moveItems(in: section, fromOffsets: source, toOffset: destination)
        updateSidebarConfig(next, actionName: String(localized: "Reorder Sidebar Items"), recordUndo: recordUndo)
    }

    public func resetSidebarToDefault(recordUndo: Bool = true) {
        updateSidebarConfig(.default, actionName: String(localized: "Reset Sidebar"), recordUndo: recordUndo)
    }

    public func updateActiveLayoutColumns(
        _ columns: [TableColumnConfig],
        actionName: String = String(localized: "Configure Columns"),
        recordUndo: Bool = true
    ) {
        // Guardrail: at least one column must remain visible and widths clamped to 40...480 pt.
        // Built-in widths pass as they are, so saving a layout never widens the 34 pt "#" column.
        let builtInWidths = Dictionary(uniqueKeysWithValues: TableColumnConfig.defaults.map { ($0.id, $0.width) })
        var sanitized = columns.map { col -> TableColumnConfig in
            var c = col
            if c.width != builtInWidths[c.id] {
                c.width = max(40, min(480, c.width.rounded()))
            }
            return c
        }
        if !sanitized.contains(where: \.isVisible), !sanitized.isEmpty {
            sanitized[0].isVisible = true
        }
        let previous = activeLayout.columns
        guard sanitized != previous else { return }
        activeLayout.columns = sanitized
        persistActiveLayoutEdits()
        if recordUndo {
            registerCustomisationUndo(actionName: actionName) { target in
                target.updateActiveLayoutColumns(previous, actionName: actionName, recordUndo: true)
            }
        }
    }

    public func resetActiveLayoutColumnsToDefault(recordUndo: Bool = true) {
        var defaults = TableColumnConfig.defaults
        let defaultIDs = Set(defaults.map(\.id))
        for vtag in virtualTags {
            let colID = "virtual:\(vtag.key)"
            if !defaultIDs.contains(colID) {
                defaults.append(TableColumnConfig(
                    id: colID,
                    title: vtag.displayName,
                    width: 110,
                    isVisible: false,
                    isVirtualTag: true
                ))
            }
        }
        updateActiveLayoutColumns(defaults, actionName: String(localized: "Reset Columns"), recordUndo: recordUndo)
    }

}

private struct WeakWindow {
    weak var state: AppState?
}
