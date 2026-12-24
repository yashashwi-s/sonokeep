import Foundation
import SonoKeepCore

/// Names of playlists and folders, new folders, and the rules of smart playlists, each with Undo and Redo.
/// Undo takes back only its own change: what another window or the phone has changed since then stays.
@MainActor
extension AppState {
    // MARK: Names

    /// False when the playlist is gone or the name could not be saved.
    @discardableResult
    public func renameManualPlaylist(id: UUID, to name: String) async -> Bool {
        if let primary = primaryState { return await primary.renameManualPlaylist(id: id, to: name) }
        guard let old = manualPlaylists.first(where: { $0.id == id })?.name else { return false }
        guard old != name else { return true }
        guard await changeName(ofPlaylist: id, from: old, to: name) else { return false }
        registerLibraryUndo(String(localized: "Rename Playlist")) { state in
            _ = await state.changeName(ofPlaylist: id, from: name, to: old)
        } redo: { state in
            _ = await state.changeName(ofPlaylist: id, from: old, to: name)
        }
        return true
    }

    private func changeName(ofPlaylist id: UUID, from old: String, to new: String) async -> Bool {
        // Starts from the playlist as it is now, so songs added since are kept.
        guard let index = manualPlaylists.firstIndex(where: { $0.id == id }), manualPlaylists[index].name == old else { return false }
        var renamed = manualPlaylists[index]
        renamed.name = new
        renamed.dateModified = Date()
        manualPlaylists[index] = renamed
        playlistWritesUnderway += 1
        do {
            try await database.upsertManualPlaylist(renamed)
        } catch {
            playlistWritesUnderway -= 1
            if let index = manualPlaylists.firstIndex(where: { $0.id == id }), manualPlaylists[index].name == new {
                manualPlaylists[index].name = old
            }
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return false
        }
        playlistWritesUnderway -= 1
        // The list is in the order of the names. Songs that are being added right now read it again themselves.
        if playlistWritesUnderway == 0, let saved = try? await database.fetchManualPlaylists(), playlistWritesUnderway == 0 {
            manualPlaylists = saved
        }
        updateTabsAfterListsChanged()
        return true
    }

    @discardableResult
    public func renamePlaylistFolder(id: UUID, to name: String) async -> Bool {
        if let primary = primaryState { return await primary.renamePlaylistFolder(id: id, to: name) }
        guard let old = playlistFolders.first(where: { $0.id == id })?.name else { return false }
        guard old != name else { return true }
        guard await changeName(ofFolder: id, from: old, to: name) else { return false }
        registerLibraryUndo(String(localized: "Rename Playlist Folder")) { state in
            _ = await state.changeName(ofFolder: id, from: name, to: old)
        } redo: { state in
            _ = await state.changeName(ofFolder: id, from: old, to: name)
        }
        return true
    }

    private func changeName(ofFolder id: UUID, from old: String, to new: String) async -> Bool {
        guard var folder = playlistFolders.first(where: { $0.id == id }), folder.name == old else { return false }
        folder.name = new
        return await save(folder)
    }

    // MARK: New folders

    @discardableResult
    public func createPlaylistFolder(name: String, parentID: UUID? = nil) async -> Bool {
        if let primary = primaryState { return await primary.createPlaylistFolder(name: name, parentID: parentID) }
        let folder = PlaylistFolder(name: name, parentFolderID: parentID, sortOrder: playlistFolders.count)
        guard await save(folder) else { return false }
        registerUndo(ofNew: .folder(folder.id), String(localized: "New Playlist Folder"))
        return true
    }

    private func save(_ folder: PlaylistFolder) async -> Bool {
        do {
            try await database.upsertPlaylistFolder(folder)
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return false
        }
        playlistFolders = (try? await database.fetchPlaylistFolders()) ?? playlistFolders
        return true
    }

    // MARK: Smart playlists

    /// Saves a new smart playlist or a changed one. False when it could not be saved.
    @discardableResult
    public func upsertSmartPlaylist(_ playlist: SmartPlaylist) async -> Bool {
        await upsertSmartPlaylist(playlist, actionName: String(localized: "Edit Smart Playlist"))
    }

    @discardableResult
    public func renameSmartPlaylist(id: UUID, to name: String) async -> Bool {
        // Starts from the playlist as it is now, not from the copy the menu was opened with.
        guard var playlist = (primaryState ?? self).smartPlaylists.first(where: { $0.id == id }) else { return false }
        guard playlist.name != name else { return true }
        playlist.name = name
        playlist.dateModified = Date()
        return await upsertSmartPlaylist(playlist, actionName: String(localized: "Rename Smart Playlist"))
    }

    private func upsertSmartPlaylist(_ playlist: SmartPlaylist, actionName: String) async -> Bool {
        if let primary = primaryState { return await primary.upsertSmartPlaylist(playlist, actionName: actionName) }
        let old = smartPlaylists.first { $0.id == playlist.id }
        guard await save(playlist) else { return false }
        guard let before = old else {
            registerUndo(ofNew: .smartPlaylist(playlist.id), String(localized: "New Smart Playlist"))
            return true
        }
        guard before.repeating(from: before, to: playlist) != before else { return true }
        registerLibraryUndo(actionName) { state in
            await state.changeSmartPlaylist(from: playlist, to: before)
        } redo: { state in
            await state.changeSmartPlaylist(from: before, to: playlist)
        }
        return true
    }

    private func changeSmartPlaylist(from before: SmartPlaylist, to after: SmartPlaylist) async {
        guard let now = smartPlaylists.first(where: { $0.id == before.id }) else { return }
        var changed = now.repeating(from: before, to: after)
        guard changed != now else { return }
        // The iPhone and iPad take the newer one.
        changed.dateModified = Date()
        _ = await save(changed)
    }

    private func save(_ playlist: SmartPlaylist) async -> Bool {
        do {
            try await database.upsertSmartPlaylist(playlist)
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return false
        }
        smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? smartPlaylists
        updateTabsAfterListsChanged()
        recomputeDisplayedTracks()
        return true
    }
}

extension SmartPlaylist {
    /// Makes the change that led from `before` to `after` in this playlist. What has been changed again since stays.
    func repeating(from before: SmartPlaylist, to after: SmartPlaylist) -> SmartPlaylist {
        var result = self
        func take<Value: Equatable>(_ field: WritableKeyPath<SmartPlaylist, Value>) {
            if self[keyPath: field] == before[keyPath: field] { result[keyPath: field] = after[keyPath: field] }
        }
        take(\.name)
        take(\.folderID)
        take(\.rootGroup)
        take(\.sortBy)
        take(\.sortAscending)
        take(\.limit)
        take(\.wholeAlbumsMode)
        take(\.excludeOffline)
        return result
    }
}
