import Foundation

/// Saves that belong together. All of it is saved or, when anything goes wrong on the way, nothing.
extension LibraryDatabase {
    /// What an import adds and changes. With `writes`, it is only saved when nothing else was saved since that
    /// `writeCount`; false when something was. `onProgress` hears how many tracks are written. When it throws, nothing is saved.
    @discardableResult
    public func saveImport(
        tracks: [Track],
        folders: [PlaylistFolder],
        manualPlaylists: [ManualPlaylist],
        smartPlaylists: [SmartPlaylist],
        ifWriteCountIs writes: Int? = nil,
        onProgress: (@Sendable (Int) throws -> Void)? = nil
    ) throws -> Bool {
        if let writes, try writeCount() != writes { return false }
        try withTransaction {
            try upsertTracks(tracks, onProgress: onProgress)
            for folder in folders { try upsertPlaylistFolder(folder) }
            for playlist in manualPlaylists { try upsertManualPlaylist(playlist) }
            for playlist in smartPlaylists { try upsertSmartPlaylist(playlist) }
        }
        return true
    }

    /// The songs of a tag edit with the record that Undo needs. Both or neither. False, and nothing saved, when something was
    /// written since `writes`. `replacing` are rows that one of these songs now stands for (old ID → remaining ID).
    @discardableResult
    public func saveTagEdit(
        _ tracks: [Track], as transaction: TagEditTransaction, updatedTracksByID: [UUID: Track],
        replacing: [UUID: UUID] = [:], ifWriteCountIs writes: Int? = nil
    ) throws -> Bool {
        if let writes, try writeCount() != writes { return false }
        try withTransaction {
            try upsertTracks(tracks, originDeviceID: "local", joinsTransaction: true)
            try saveTagTransaction(transaction, updatedTracksByID: updatedTracksByID)
            try replaceTracks(replacing)
        }
        return true
    }

    /// The lists of a setup file. `removing` are entries of any of the three kinds that go away with it.
    public func saveSetup(
        layouts: [WorkspaceLayout], smartPlaylists: [SmartPlaylist], virtualTags: [VirtualTagDefinition], removing: Set<UUID> = []
    ) throws {
        try withTransaction {
            for layout in layouts { try upsertSavedLayout(layout) }
            for playlist in smartPlaylists { try upsertSmartPlaylist(playlist) }
            for tag in virtualTags { try upsertVirtualTag(tag) }
            guard !removing.isEmpty else { return }
            for layout in try fetchSavedLayouts() where removing.contains(layout.id) { try deleteSavedLayout(id: layout.id) }
            for playlist in try fetchSmartPlaylists() where removing.contains(playlist.id) { try deleteSmartPlaylist(id: playlist.id) }
            for tag in try fetchVirtualTags() where removing.contains(tag.id) { try deleteVirtualTag(id: tag.id) }
        }
    }
}
