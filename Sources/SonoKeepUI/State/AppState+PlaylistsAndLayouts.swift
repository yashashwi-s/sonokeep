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

    public func upsertSmartPlaylist(_ playlist: SmartPlaylist) async {
        if let primary = primaryState {
            await primary.upsertSmartPlaylist(playlist)
            return
        }
        try? await database.upsertSmartPlaylist(playlist)
        self.smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        updateTabsAfterListsChanged()
        recomputeDisplayedTracks()
    }

    public func deleteSmartPlaylist(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteSmartPlaylist(id: id)
            if case .smartPlaylist(let cur) = destination, cur == id { destination = .allTracks }
            return
        }
        try? await database.deleteSmartPlaylist(id: id)
        self.smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        updateTabsAfterListsChanged()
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
        undoManager: UndoManager?
    ) async {
        guard var p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        let previousIDs = p.trackIDs
        guard previousIDs != trackIDs else { return }
        p.trackIDs = trackIDs
        p.dateModified = Date()
        do {
            try await database.upsertManualPlaylist(p)
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return
        }
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        recomputeDisplayedTracks()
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
            showToast(toastTitle, detail: toastDetail)
        }
    }

    func registerManualPlaylistUndo(
        playlistID: UUID,
        previousIDs: [UUID],
        nextIDs: [UUID],
        actionName: String,
        on undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: self) { target in
            target.registerManualPlaylistUndo(
                playlistID: playlistID,
                previousIDs: nextIDs,
                nextIDs: previousIDs,
                actionName: actionName,
                on: undoManager
            )
            Task { @MainActor in
                await target.setManualPlaylistTrackIDs(
                    playlistID: playlistID,
                    trackIDs: previousIDs,
                    actionName: actionName,
                    toastTitle: nil,
                    toastDetail: nil,
                    undoManager: nil
                )
            }
        }
        undoManager.setActionName(actionName)
    }

    public func importDroppedURLs(
        _ urls: [URL],
        targetPlaylistID: UUID? = nil,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) async {
        if let primary = primaryState {
            await primary.importDroppedURLs(urls, targetPlaylistID: targetPlaylistID, isMacAppStore: isMacAppStore)
            return
        }
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        var directories: [URL] = []
        var audioFiles: [URL] = []
        var cueFiles: [URL] = []
        var playlistFiles: [URL] = []
        var skippedWMACount = 0

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let url = rawURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                directories.append(url)
            } else {
                let ext = url.pathExtension.lowercased()
                if ext == "cue" {
                    cueFiles.append(url)
                } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                    playlistFiles.append(url)
                } else if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    audioFiles.append(url)
                } else if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    skippedWMACount += 1
                }
            }
        }

        for dirURL in directories {
            if let existing = sources.first(where: {
                URL(fileURLWithPath: $0.rootPath, isDirectory: true).standardizedFileURL.path == dirURL.path
            }) {
                await scanSource(existing, isMacAppStore: isMacAppStore)
            } else {
                await addSource(url: dirURL, mode: .nonDestructive)
            }
        }

        var newlyImported: [Track] = []
        var resolvedTrackIDs: [UUID] = []
        var cueBackingPaths = Set<String>()

        for cueURL in cueFiles {
            if let sheet = try? CueSheetEngine.parse(url: cueURL) {
                let audioURL = cueURL.deletingLastPathComponent()
                    .appendingPathComponent(sheet.audioFileName)
                    .standardizedFileURL
                guard fm.fileExists(atPath: audioURL.path) else { continue }
                cueBackingPaths.insert(audioURL.path.lowercased())
                let existing = ((try? await database.fetchTracks(filePath: audioURL.path)) ?? [])
                    .filter { $0.cueSheetPath != nil }
                if !existing.isEmpty {
                    resolvedTrackIDs.append(contentsOf: existing.map(\.id))
                } else if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audioURL, sourceID: nil) {
                    newlyImported.append(contentsOf: cueTracks)
                    resolvedTrackIDs.append(contentsOf: cueTracks.map(\.id))
                }
            }
        }

        for fileURL in audioFiles {
            if cueBackingPaths.contains(fileURL.path.lowercased()) { continue }
            let existing = (try? await database.fetchTracks(filePath: fileURL.path)) ?? []
            if let match = existing.first {
                resolvedTrackIDs.append(match.id)
                continue
            }
            if let (track, artworks) = try? MetadataIO.readTrack(at: fileURL, sourceID: nil) {
                var t = track
                if let front = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
                   let info = ArtworkManager.inspectImage(front.data) {
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                    t.hasFrontCover = true
                    try? await database.saveArtwork(
                        hash: info.sha256,
                        mimeType: info.mimeType,
                        width: info.width,
                        height: info.height,
                        data: front.data
                    )
                }
                newlyImported.append(t)
                resolvedTrackIDs.append(t.id)
            }
        }

        if !newlyImported.isEmpty {
            try? await database.upsertTracks(newlyImported)
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(newlyImported)
            }
            await reloadTracksFromDatabase()
        }

        if let targetPlaylistID, !resolvedTrackIDs.isEmpty {
            await addTracks(resolvedTrackIDs, toManualPlaylist: targetPlaylistID)
            if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                let playlistName = manualPlaylists.first(where: { $0.id == targetPlaylistID })?.name ?? String(localized: "Playlist")
                showToast(
                    String(localized: "Added to \(playlistName)"),
                    detail: "\(countText(resolvedTrackIDs.count, "track")). \(wmaNotice)",
                    durationSeconds: 6.0
                )
            }
        } else if !newlyImported.isEmpty {
            if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                showToast(
                    String(localized: "Imported Tracks"),
                    detail: String(localized: "Added \(countText(newlyImported.count, "track")). \(wmaNotice)"),
                    durationSeconds: 6.0
                )
            } else {
                showToast(String(localized: "Imported Tracks"), detail: String(localized: "Added \(countText(newlyImported.count, "track"))"))
            }
        } else if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
            showToast(String(localized: "WMA Files Skipped"), detail: wmaNotice, durationSeconds: 6.0)
        }

        for plURL in playlistFiles {
            await importPlaylistFile(plURL)
        }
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
        let imported: ImportedPlaylist
        do {
            imported = try PlaylistFileIO.importPlaylist(from: url)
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
        selectedTrackIDs.subtract(ids)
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
                manualPlaylists: manuals,
                smartPlaylists: smarts
            )
        }.value
    }

    public func deleteManualPlaylist(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteManualPlaylist(id: id)
            if case .manualPlaylist(let cur) = destination, cur == id { destination = .allTracks }
            return
        }
        try? await database.deleteManualPlaylist(id: id)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        updateTabsAfterListsChanged()
    }

    public func renameManualPlaylist(id: UUID, to name: String) async {
        if let primary = primaryState {
            await primary.renameManualPlaylist(id: id, to: name)
            return
        }
        // Start from the current playlist, not the caller's copy, so songs added since are kept.
        guard var playlist = manualPlaylists.first(where: { $0.id == id }) else { return }
        playlist.name = name
        playlist.dateModified = Date()
        try? await database.upsertManualPlaylist(playlist)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        updateTabsAfterListsChanged()
    }

    /// Puts a playlist into a folder, or back to the top level for nil.
    public func moveManualPlaylist(id: UUID, toFolder folderID: UUID?) async {
        let initiatingUndo = self.undoManager
        await (primaryState ?? self).moveManualPlaylist(id: id, toFolder: folderID, undoManager: initiatingUndo)
    }

    private func moveManualPlaylist(id: UUID, toFolder folderID: UUID?, undoManager: UndoManager?) async {
        guard var playlist = manualPlaylists.first(where: { $0.id == id }), playlist.folderID != folderID else { return }
        let previous = playlist.folderID
        playlist.folderID = folderID
        playlist.dateModified = Date()
        do {
            try await database.upsertManualPlaylist(playlist)
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return
        }
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        if let undoManager { registerFolderUndo(playlistID: id, previous: previous, next: folderID, on: undoManager) }
    }

    private func registerFolderUndo(playlistID: UUID, previous: UUID?, next: UUID?, on undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { target in
            target.registerFolderUndo(playlistID: playlistID, previous: next, next: previous, on: undoManager)
            Task { @MainActor in await target.moveManualPlaylist(id: playlistID, toFolder: previous, undoManager: nil) }
        }
        undoManager.setActionName(String(localized: "Move to Folder"))
    }

    public func renamePlaylistFolder(id: UUID, to name: String) async {
        if let primary = primaryState {
            await primary.renamePlaylistFolder(id: id, to: name)
            return
        }
        guard var folder = playlistFolders.first(where: { $0.id == id }) else { return }
        folder.name = name
        try? await database.upsertPlaylistFolder(folder)
        self.playlistFolders = (try? await database.fetchPlaylistFolders()) ?? self.playlistFolders
    }

    public func deletePlaylistFolder(id: UUID) async {
        if let primary = primaryState {
            await primary.deletePlaylistFolder(id: id)
            return
        }
        try? await database.deletePlaylistFolder(id: id)
        self.playlistFolders = (try? await database.fetchPlaylistFolders()) ?? self.playlistFolders
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
    }

    public func createPlaylistFolder(name: String, parentID: UUID? = nil) async {
        if let primary = primaryState {
            await primary.createPlaylistFolder(name: name, parentID: parentID)
            return
        }
        let f = PlaylistFolder(name: name, parentFolderID: parentID, sortOrder: playlistFolders.count)
        try? await database.upsertPlaylistFolder(f)
        self.playlistFolders = (try? await database.fetchPlaylistFolders()) ?? self.playlistFolders
    }

    public func upsertVirtualTag(_ def: VirtualTagDefinition) async {
        if let primary = primaryState {
            await primary.upsertVirtualTag(def)
            return
        }
        try? await database.upsertVirtualTag(def)
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
    }

    public func deleteVirtualTag(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteVirtualTag(id: id)
            return
        }
        try? await database.deleteVirtualTag(id: id)
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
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

    private func writeLayout(_ layout: WorkspaceLayout) async {
        try? await database.upsertSavedLayout(layout)
        publishSavedLayouts((try? await database.fetchSavedLayouts()) ?? savedLayouts)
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
        await writeLayout(layout)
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
        await writeLayout(updated)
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
        await writeLayout(updated)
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
        await writeLayout(copy)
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
        try? await database.deleteSavedLayout(id: id)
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
        await writeLayout(canonical)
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
