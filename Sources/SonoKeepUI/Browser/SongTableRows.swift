import Foundation
import SonoKeepCore

enum SongTableRow {
    case groupHeader(key: String, title: String, subtitle: String, trackIDs: [UUID])
    case track(Track, displayIndex: Int)
}

/// The rows of a list in memory: the list itself, and with groups the places of its songs below their headers. A song has so
/// many fields that copying 50,000 of them makes the window stand still.
struct SongTableRows: RandomAccessCollection, Sendable {
    private enum Place: Sendable {
        case header(key: String, title: String, subtitle: String, trackIDs: [UUID])
        case song(at: Int, displayIndex: Int)
    }

    let tracks: [Track]
    /// The field the songs are grouped by.
    let field: String?
    private let places: [Place]?

    init(tracks: [Track] = []) {
        self.tracks = tracks
        field = nil
        places = nil
    }

    /// The groups in the order of their first song, each with its songs in the order of the list.
    init(tracks: [Track], groupedBy field: String?) {
        self.tracks = tracks
        guard let field, !field.isEmpty else {
            self.field = nil
            places = nil
            return
        }
        self.field = field
        var groups: [(key: String, title: String, songs: [Int])] = []
        var groupByKey: [String: Int] = [:]
        var lastTitle: String?, lastGroup = 0
        for index in tracks.indices {
            let title = Self.groupTitle(for: tracks[index], field: field)
            // Songs of one group mostly follow each other.
            if title != lastTitle {
                let key = title.lowercased()
                if let known = groupByKey[key] {
                    lastGroup = known
                } else {
                    lastGroup = groups.count
                    groupByKey[key] = lastGroup
                    groups.append((key, title, []))
                }
                lastTitle = title
            }
            groups[lastGroup].songs.append(index)
        }

        var placed: [Place] = []
        placed.reserveCapacity(tracks.count + groups.count)
        for group in groups {
            placed.append(.header(
                key: group.key, title: group.title, subtitle: Self.groupSubtitle(for: group.songs, in: tracks),
                trackIDs: group.songs.map { tracks[$0].id }
            ))
            for (number, index) in group.songs.enumerated() { placed.append(.song(at: index, displayIndex: number + 1)) }
        }
        places = placed
    }

    var startIndex: Int { 0 }
    var endIndex: Int { places?.count ?? tracks.count }

    subscript(row: Int) -> SongTableRow {
        guard let places else { return .track(tracks[row], displayIndex: row + 1) }
        switch places[row] {
        case .header(let key, let title, let subtitle, let trackIDs):
            return .groupHeader(key: key, title: title, subtitle: subtitle, trackIDs: trackIDs)
        case .song(let index, let displayIndex):
            return .track(tracks[index], displayIndex: displayIndex)
        }
    }

    /// The table asks this for every row, so it must not take the song out of the list.
    func isHeader(_ row: Int) -> Bool {
        guard let places, case .header = places[row] else { return false }
        return true
    }

    func isFor(_ list: [Track], groupedBy field: String) -> Bool {
        self.field == field && LongLists.isSame(tracks, list)
    }

    /// What a double-click on `row` plays: the songs in the order of the rows, which with groups can be another one than
    /// that of the list, and the place of the clicked one. A playlist can hold a song twice, so its id does not tell.
    func songs(playingFrom row: Int) -> (songs: [Track], place: Int)? {
        guard indices.contains(row), !isHeader(row) else { return nil }
        guard let places else { return (tracks, row) }
        var order: [Int] = []
        order.reserveCapacity(tracks.count)
        var place = 0
        for line in places.indices {
            guard case .song(let index, _) = places[line] else { continue }
            if line == row { place = order.count }
            order.append(index)
        }
        return (order.elementsEqual(tracks.indices) ? tracks : order.map { tracks[$0] }, place)
    }

    func rowByTrackID() -> [UUID: Int] {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(count)
        if let places {
            for row in places.indices {
                if case .song(let index, _) = places[row] { map[tracks[index].id] = row }
            }
        } else {
            for index in tracks.indices { map[tracks[index].id] = index }
        }
        return map
    }

    func hasSameOrder(as other: SongTableRows) -> Bool {
        guard count == other.count else { return false }
        switch (places, other.places) {
        case (nil, nil):
            return tracks.indices.allSatisfy { tracks[$0].id == other.tracks[$0].id }
        case (let mine?, let theirs?):
            return mine.indices.allSatisfy { row in
                switch (mine[row], theirs[row]) {
                case (.song(let a, let oldNumber), .song(let b, let newNumber)):
                    return oldNumber == newNumber && tracks[a].id == other.tracks[b].id
                case (.header(let a, _, _, _), .header(let b, _, _, _)):
                    return a == b
                default:
                    return false
                }
            }
        default:
            return false
        }
    }

    private static func groupTitle(for track: Track, field: String) -> String {
        switch field {
        case "album":
            return track.album.isEmpty ? String(localized: "(No Album)") : track.album
        case "artist":
            let val = track.artistDisplay
            return val.isEmpty ? String(localized: "(Unknown Artist)") : val
        case "composer":
            let val = track.composerDisplay
            return val.isEmpty ? String(localized: "(No Composer)") : val
        case "work":
            let val = track.work ?? ""
            return val.isEmpty ? String(localized: "(No Work)") : val
        case "genre":
            let val = track.genreDisplay
            return val.isEmpty ? String(localized: "(No Genre)") : val
        case "year":
            return track.year.map(String.init) ?? String(localized: "(Unknown Year)")
        default:
            return track.album.isEmpty ? String(localized: "(No Album)") : track.album
        }
    }

    private static func groupSubtitle(for songs: [Int], in tracks: [Track]) -> String {
        let countStr = countText(songs.count, "track")
        var formats = Set<String>()
        var totalDuration = 0.0
        for index in songs {
            formats.insert(tracks[index].format.displayName)
            totalDuration += tracks[index].effectiveDurationSeconds
        }
        let formatStr = formats.count == 1 ? (formats.first ?? "") : String(localized: "\(formats.count) formats")
        let durationStr = SonoKeepFormatters.duration(totalDuration)
        return [countStr, formatStr, durationStr].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Grouped rows of long lists that were put together away from the main thread, so a table finds them ready together with
/// the list. Two of them, for a page and the one before it.
@MainActor
final class GroupedRowsCache {
    private var kept: [SongTableRows] = []

    /// Nil for lists that are put together so fast that the table does it itself.
    nonisolated static func prepared(_ tracks: [Track], groupedBy field: String?) -> SongTableRows? {
        guard let field, !field.isEmpty, tracks.count > LongLists.isLong else { return nil }
        return SongTableRows(tracks: tracks, groupedBy: field)
    }

    func rows(for tracks: [Track], groupedBy field: String) -> SongTableRows? {
        kept.first { $0.isFor(tracks, groupedBy: field) }
    }

    func keep(_ rows: SongTableRows?) {
        guard let rows else { return }
        for old in kept.dropFirst() { LongLists.letGo(old.tracks) }
        kept = [rows] + kept.prefix(1)
    }

    func clear() {
        for old in kept { LongLists.letGo(old.tracks) }
        kept = []
    }
}
