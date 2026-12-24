import Foundation
import SonoKeepCore

extension AppState {
    /// Album notes are kept under artist and album name. When an edit gives a whole album another name, its note goes along;
    /// undoing the edit takes it back. Call this after the songs are saved. `before` and `after` are the same songs.
    /// While songs of the album still have the old name, the note stays with them.
    func moveAlbumNotes(before: [Track], after: [Track]) async {
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let renamed = before.filter { old in
            guard let new = afterByID[old.id] else { return false }
            return old.album != new.album || old.albumArtists != new.albumArtists
                || old.isCompilation != new.isCompilation || (new.albumArtists.isEmpty && old.artists != new.artists)
        }
        guard !renamed.isEmpty else { return }
        let store = albumNotesStore, db = database, generation = activeLibraryGeneration
        let notes = await store.allNotes()
        guard !notes.isEmpty else { return }

        let songs = renamed.compactMap { old in afterByID[old.id].map { (old: old, new: $0) } }
        let moves = await Task.detached(priority: .userInitiated) { () -> [(note: AlbumNoteRecord, to: GroupedAlbum)] in
            func baseName(_ album: String) -> String { AlbumGrouper.stripDiscSuffix(from: album).baseTitle }
            var siblings: [String: [Track]] = [:]
            func songsNow(_ album: String) async -> [Track] {
                let name = baseName(album)
                guard !name.isEmpty else { return [] }
                if let known = siblings[name] { return known }
                let found = (try? await db.fetchTracks(matchingAlbum: name)) ?? []
                siblings[name] = found
                return found
            }
            let noted = Dictionary(notes.map { ($0.albumKey, $0) }, uniquingKeysWith: { first, _ in first })
            let notedNames = Set(notes.map { AlbumGrouper.normalizeGroupingToken(baseName($0.albumTitle)) })
            var found: [String: (note: AlbumNoteRecord, to: GroupedAlbum)] = [:]
            for (oldName, group) in Dictionary(grouping: songs, by: { baseName($0.old.album) }) {
                guard notedNames.contains(AlbumGrouper.normalizeGroupingToken(oldName)) else { continue }
                // The album as it was: the songs that were renamed with their old names, and those that still have it.
                let changedIDs = Set(group.map(\.old.id))
                let now = await songsNow(oldName)
                let was = AlbumGrouper.group(tracks: group.map(\.old) + now.filter { !changedIDs.contains($0.id) })
                let still = Set(AlbumGrouper.group(tracks: now).map(\.id))
                for album in was {
                    guard let note = noted[album.id], found[album.id] == nil, !still.contains(album.id),
                          let song = group.first(where: { album.trackIDs.contains($0.old.id) }) else { continue }
                    let named = await songsNow(song.new.album)
                    guard let target = AlbumGrouper.group(tracks: named.isEmpty ? group.map(\.new) : named)
                        .first(where: { $0.trackIDs.contains(song.new.id) }),
                        target.id != album.id, noted[target.id] == nil else { continue }
                    found[album.id] = (note, target)
                }
            }
            return Array(found.values)
        }.value
        guard activeLibraryGeneration == generation, !isSwitchingLibrary else { return }
        for move in moves {
            // First the new place, then the old one goes: nothing is lost if the disk is full.
            // With the time of now, a deletion made by an earlier move cannot win over it at the next iPhone sync.
            guard (try? await store.save(
                albumKey: move.to.id, albumTitle: move.to.title, albumArtist: move.to.albumArtist,
                note: move.note.note, acquiredNote: move.note.acquiredNote
            )) != nil else { continue }
            try? await deleteAlbumNote(forKey: move.note.albumKey)
        }
    }
}
