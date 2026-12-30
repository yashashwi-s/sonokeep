import Foundation
import SonoKeepCore

extension AppState {
    /// Album notes are kept under artist and album name. When an edit gives a whole album another name, its note goes along;
    /// undoing the edit takes it back. Call this after the songs are saved. `before` and `after` are the same songs.
    /// While songs of the album still have the old name, the note stays with them.
    func moveAlbumNotes(before: [Track], after: [Track]) async {
        let store = albumNotesStore, db = database, generation = activeLibraryGeneration
        let songs = await Self.workedOut(awayFromMain: after.count > Self.longEdit) { Self.renamedSongs(before: before, after: after) }
        guard !songs.isEmpty else { return }
        let notes = await store.allNotes()
        guard !notes.isEmpty else { return }

        let origins = albumNoteOrigins
        let moves = await Task.detached(priority: .userInitiated) { () -> [(note: AlbumNoteRecord, songs: Set<UUID>, to: GroupedAlbum)] in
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
            var found: [String: (note: AlbumNoteRecord, songs: Set<UUID>, to: GroupedAlbum)] = [:]
            // Two albums that become one: the note of the second would replace that of the first. It stays where it is.
            var taken = Set<String>()
            for (oldName, group) in Dictionary(grouping: songs, by: { baseName($0.old.album) }) {
                guard notedNames.contains(AlbumGrouper.normalizeGroupingToken(oldName)) else { continue }
                // The album as it was: the songs that were renamed with their old names, and those that still have it.
                let changedIDs = Set(group.map(\.old.id))
                let now = await songsNow(oldName)
                let was = AlbumGrouper.group(tracks: group.map(\.old) + now.filter { !changedIDs.contains($0.id) })
                let still = Set(AlbumGrouper.group(tracks: now).map(\.id))
                for album in was {
                    guard let note = noted[album.id], found[album.id] == nil else { continue }
                    let isStill = still.contains(album.id)
                    let origin = origins["\(generation)|\(album.id)"]
                    // Its album joined one that is still there: only Undo takes the note away again, and only the same note.
                    if isStill {
                        guard let origin, origin.note.note == note.note, origin.note.acquiredNote == note.acquiredNote else { continue }
                    }
                    // Usually one new name. After Undo the songs can be in several albums again: the note goes to the one it
                    // came from, and not to one that kept its own.
                    var tried = Set<String>()
                    var place: GroupedAlbum?
                    for song in group where album.trackIDs.contains(song.old.id) {
                        guard tried.insert("\(song.new.albumArtistDisplay)|\(song.new.album)").inserted else { continue }
                        let named = await songsNow(song.new.album)
                        guard let target = AlbumGrouper.group(tracks: named.isEmpty ? group.map(\.new) : named)
                            .first(where: { $0.trackIDs.contains(song.new.id) }),
                            target.id != album.id, noted[target.id] == nil, !taken.contains(target.id) else { continue }
                        if let origin, origin.key == target.id, origin.songs.isSubset(of: target.trackIDs) {
                            place = target
                            break
                        }
                        if !isStill, place == nil { place = target }
                        if origin == nil { break }
                    }
                    guard let place else { continue }
                    taken.insert(place.id)
                    found[album.id] = (note, Set(album.trackIDs), place)
                }
            }
            return Array(found.values)
        }.value
        guard activeLibraryGeneration == generation, !isSwitchingLibrary else { return }
        for move in moves {
            // First the new place, then the old one goes: nothing is lost if the disk is full.
            // Dated after a deletion made by an earlier move, or that would win over it at the next iPhone sync.
            let date = (try? await db.editTime(afterDeletionOf: move.to.id, entityKind: SidecarMergeEngine.EntityKind.albumNote)) ?? Date()
            guard (try? await store.save(
                albumKey: move.to.id, albumTitle: move.to.title, albumArtist: move.to.albumArtist,
                note: move.note.note, acquiredNote: move.note.acquiredNote, updatedAt: date
            )) != nil else { continue }
            try? await deleteAlbumNote(forKey: move.note.albumKey)
            let from = "\(generation)|\(move.note.albumKey)", to = "\(generation)|\(move.to.id)"
            if albumNoteOrigins[from]?.key == move.to.id {
                albumNoteOrigins[from] = nil
            } else {
                albumNoteOrigins[to] = (move.note.albumKey, move.songs, move.note)
            }
        }
    }

    /// The songs whose album may be another one now.
    private nonisolated static func renamedSongs(before: [Track], after: [Track]) -> [(old: Track, new: Track)] {
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return before.compactMap { old in
            guard let new = afterByID[old.id],
                  old.album != new.album || old.albumArtists != new.albumArtists
                    || old.isCompilation != new.isCompilation || (new.albumArtists.isEmpty && old.artists != new.artists)
            else { return nil }
            return (old, new)
        }
    }
}
