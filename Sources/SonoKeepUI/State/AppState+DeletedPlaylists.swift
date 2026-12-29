import Foundation
import SonoKeepCore

/// What a deletion in the sidebar took away, so that Undo can put it back as it was.
@MainActor
final class DeletedPlaylists {
    enum Item {
        case playlist(UUID), smartPlaylist(UUID), folder(UUID)

        var actionName: String {
            switch self {
            case .playlist: return String(localized: "Delete Playlist")
            case .smartPlaylist: return String(localized: "Delete Smart Playlist")
            case .folder: return String(localized: "Delete Folder")
            }
        }
    }

    /// A tab that showed the deleted list. It is on All Tracks since then.
    struct Page {
        weak var window: AppState?
        var tab: WorkspaceTab
        var hadOwnTitle: Bool
        var replacement: WorkspaceTab?
    }

    let item: Item
    var playlist: ManualPlaylist?
    var smartPlaylist: SmartPlaylist?
    var folder: PlaylistFolder?
    /// What was directly inside the folder. It stays in the library, on the top level.
    var playlistsInside: [UUID] = []
    var smartPlaylistsInside: [UUID] = []
    var foldersInside: [UUID] = []
    var pages: [Page] = []

    init(_ item: Item) { self.item = item }
}

@MainActor
extension AppState {
    public func deleteManualPlaylist(id: UUID) async { await deleteWithUndo(.playlist(id)) }

    public func deleteSmartPlaylist(id: UUID) async { await deleteWithUndo(.smartPlaylist(id)) }

    /// Playlists and folders inside it go to the top level.
    public func deletePlaylistFolder(id: UUID) async { await deleteWithUndo(.folder(id)) }

    private func deleteWithUndo(_ item: DeletedPlaylists.Item) async {
        if let primary = primaryState { return await primary.deleteWithUndo(item) }
        let deleted = DeletedPlaylists(item)
        guard await delete(deleted) else { return }
        registerLibraryUndo(item.actionName) { state in
            await state.putBack(deleted)
        } redo: { state in
            _ = await state.delete(deleted)
        }
    }

    /// Undo takes a new playlist or folder away again. Redo brings it back with what it had in it by then.
    func registerUndo(ofNew item: DeletedPlaylists.Item, _ actionName: String) {
        let created = DeletedPlaylists(item)
        registerLibraryUndo(actionName) { state in
            _ = await state.delete(created)
        } redo: { state in
            await state.putBack(created)
        }
    }

    /// Notes what is there now and deletes it. False when there was nothing to delete or it did not work.
    private func delete(_ deleted: DeletedPlaylists) async -> Bool {
        do {
            switch deleted.item {
            case .playlist(let id):
                guard let playlist = manualPlaylists.first(where: { $0.id == id }) else { return false }
                deleted.playlist = playlist
                deleted.pages = pages(showing: .manualPlaylist(id))
                try await database.deleteManualPlaylist(id: id)
            case .smartPlaylist(let id):
                guard let playlist = smartPlaylists.first(where: { $0.id == id }) else { return false }
                deleted.smartPlaylist = playlist
                deleted.pages = pages(showing: .smartPlaylist(id))
                try await database.deleteSmartPlaylist(id: id)
            case .folder(let id):
                guard let folder = playlistFolders.first(where: { $0.id == id }) else { return false }
                deleted.folder = folder
                deleted.playlistsInside = manualPlaylists.filter { $0.folderID == id }.map(\.id)
                deleted.smartPlaylistsInside = smartPlaylists.filter { $0.folderID == id }.map(\.id)
                deleted.foldersInside = playlistFolders.filter { $0.parentFolderID == id }.map(\.id)
                try await database.deletePlaylistFolder(id: id)
            }
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return false
        }
        await reloadPlaylists()
        for index in deleted.pages.indices {
            let id = deleted.pages[index].tab.id
            deleted.pages[index].replacement = deleted.pages[index].window?.tabs.first { $0.id == id }
        }
        return true
    }

    private func putBack(_ deleted: DeletedPlaylists) async {
        do {
            // A folder can be gone by now, then the list goes to the top level.
            func folderStillThere(_ id: UUID?) -> UUID? { playlistFolders.contains { $0.id == id } ? id : nil }
            // The iPhone and iPad take the newer of a deletion and a change, so what comes back counts as changed now.
            if var playlist = deleted.playlist {
                playlist.folderID = folderStillThere(playlist.folderID)
                playlist.dateModified = Date()
                try await database.upsertManualPlaylist(playlist)
            }
            if var playlist = deleted.smartPlaylist {
                playlist.folderID = folderStillThere(playlist.folderID)
                playlist.dateModified = Date()
                try await database.upsertSmartPlaylist(playlist)
            }
            if var folder = deleted.folder {
                folder.parentFolderID = folderStillThere(folder.parentFolderID)
                try await database.upsertPlaylistFolder(folder)
                // Only what is still on the top level goes back into the folder, with the songs and the name it has now.
                for var inside in playlistFolders where deleted.foldersInside.contains(inside.id) && inside.parentFolderID == nil {
                    inside.parentFolderID = folder.id
                    try await database.upsertPlaylistFolder(inside)
                }
                for var inside in manualPlaylists where deleted.playlistsInside.contains(inside.id) && inside.folderID == nil {
                    inside.folderID = folder.id
                    try await database.upsertManualPlaylist(inside)
                }
                for var inside in smartPlaylists where deleted.smartPlaylistsInside.contains(inside.id) && inside.folderID == nil {
                    inside.folderID = folder.id
                    try await database.upsertSmartPlaylist(inside)
                }
            }
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
        }
        await reloadPlaylists()
        for page in deleted.pages { page.window?.putBack(page) }
    }

    private func reloadPlaylists() async {
        playlistFolders = (try? await database.fetchPlaylistFolders()) ?? playlistFolders
        manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
        smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? smartPlaylists
        updateTabsAfterListsChanged()
        recomputeDisplayedTracks()
    }

    private func pages(showing destination: SidebarDestination) -> [DeletedPlaylists.Page] {
        ([self] + otherWindows).flatMap { window in
            window.tabs.filter { $0.destination == destination }.map {
                DeletedPlaylists.Page(window: window, tab: $0, hadOwnTitle: window.customTitledTabIDs.contains($0.id))
            }
        }
    }

    /// Shows the list in its tab again, unless the tab was used for something else since.
    private func putBack(_ page: DeletedPlaylists.Page) {
        guard let index = tabs.firstIndex(where: { $0.id == page.tab.id }), tabs[index] == page.replacement else { return }
        guard page.tab.id == activeTabID else {
            tabs[index] = page.tab
            if page.hadOwnTitle { customTitledTabIDs.insert(page.tab.id) }
            return
        }
        destination = page.tab.destination
        if searchQuery != page.tab.searchQuery { searchQuery = page.tab.searchQuery }
        if focusFilter != page.tab.focusFilter { focusFilter = page.tab.focusFilter }
        if columnBrowserSelections != page.tab.columnBrowserSelections { columnBrowserSelections = page.tab.columnBrowserSelections }
        if metadataPivotFilters != page.tab.metadataPivotFilters { metadataPivotFilters = page.tab.metadataPivotFilters }
        if extraFacetSelections != page.tab.extraFacetSelections { extraFacetSelections = page.tab.extraFacetSelections }
        if page.hadOwnTitle, let index = tabs.firstIndex(where: { $0.id == page.tab.id }) {
            customTitledTabIDs.insert(page.tab.id)
            tabs[index].title = page.tab.title
        }
    }
}
