import Foundation
import SonoKeepCore

/// Finds albums whose songs carry the album's name in different spellings.
///
/// Similar names are not enough: "Led Zeppelin II" and "Led Zeppelin III" can lie in one folder too. Songs only belong
/// together when their track numbers fit into one album.
struct AlbumNameVariants {
    let canonical: String
    let names: Set<String>
    let tracks: [Track]
    /// Set when the songs belong together because they share a folder.
    let folder: String?

    static func find(in tracks: [Track]) -> [AlbumNameVariants] {
        let named = tracks.filter { !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var cleanNames: [String: String] = [:]
        for name in Set(named.map(\.album)) { cleanNames[name] = LibraryHealthScanner.cleanAlbumKey(name) }

        // The same name of the same artist, apart from capitals, spaces and punctuation, wherever the files are
        let spelledDifferently = Dictionary(grouping: named) { "\($0.albumArtistDisplay.lowercased())|\(cleanNames[$0.album] ?? "")" }
            .values.compactMap { AlbumNameVariants($0, folder: nil) }
        let known = Set(spelledDifferently.flatMap { $0.tracks.map(\.id) })

        // Typing mistakes and additions such as "(Remastered)" within one folder
        var inFolders: [AlbumNameVariants] = []
        for (folder, songs) in Dictionary(grouping: named, by: \.directoryPath) {
            let byName = Dictionary(grouping: songs, by: \.album)
            guard byName.count > 1 else { continue }
            var albums: [(words: [String], songs: [Track])] = []
            for (name, songs) in byName.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }) {
                let words = (cleanNames[name] ?? name).split(separator: " ").map(String.init)
                if let index = albums.firstIndex(where: { album in
                    // "Blue Rain" next to "Blue Train" can be two albums. It is a slip when most songs have the other name.
                    let mostSongs = album.songs.count >= 2 && album.songs.count > songs.count
                    return areSpellings(album.words, words, slips: mostSongs)
                        && haveOwnNumbers(album.songs + songs, all: album.words != words)
                }) {
                    albums[index].songs += songs
                } else {
                    albums.append((words, songs))
                }
            }
            let name = URL(fileURLWithPath: folder).lastPathComponent
            inFolders += albums.compactMap { AlbumNameVariants($0.songs, folder: name) }
                .filter { !$0.tracks.allSatisfy { known.contains($0.id) } }
        }
        return (spelledDifferently + inFolders).sorted { ($0.canonical, $0.tracks[0].filePath) < ($1.canonical, $1.tracks[0].filePath) }
    }

    private init?(_ songs: [Track], folder: String?) {
        let names = songs.map(\.album)
        guard Set(names).count > 1, let canonical = LibraryHealthScanner.mostCommon(names) else { return nil }
        self.canonical = canonical
        self.names = Set(names)
        self.tracks = songs
        self.folder = folder
    }

    /// True when no two different songs have the same disc and track number. With `all`, every song needs a number.
    static func haveOwnNumbers(_ songs: [Track], all: Bool = false) -> Bool {
        var titles: [SIMD2<Int>: String] = [:]
        for song in songs {
            guard let number = song.trackNumber else {
                if all { return false }
                continue
            }
            let title = song.displayTitle.lowercased()
            if let other = titles.updateValue(title, forKey: SIMD2(song.discNumber ?? 1, number)), other != title { return false }
        }
        return true
    }

    /// Whether two names, given as words, can be the same one. Typing mistakes only count with `slips`.
    static func areSpellings(_ a: [String], _ b: [String], slips: Bool) -> Bool {
        if a == b { return true }
        let short = a.count <= b.count ? a : b
        let long = a.count <= b.count ? b : a
        if long.count > short.count, Array(long.prefix(short.count)) == short {
            return long.dropFirst(short.count).allSatisfy { editionWords.contains($0) || $0.wholeMatch(of: #/(19|20)\d\d/#) != nil }
        }
        // A single slip, or two in a long name, but never in a number: "Volume 1" and "Volume 2" are two albums.
        guard slips else { return false }
        let first = a.joined(separator: " "), second = b.joined(separator: " ")
        let allowed = min(2, min(first.count, second.count) / 8)
        guard allowed > 0, abs(first.count - second.count) <= allowed, numbers(a) == numbers(b) else { return false }
        return areNeighboursSwapped(first, second) || LibraryHealthScanner.levenshteinDistance(first, second) <= allowed
    }

    /// "Bleu" for "Blue".
    private static func areNeighboursSwapped(_ first: String, _ second: String) -> Bool {
        let a = Array(first), b = Array(second)
        guard a.count == b.count else { return false }
        let places = a.indices.filter { a[$0] != b[$0] }
        guard places.count == 2, places[1] == places[0] + 1 else { return false }
        return a[places[0]] == b[places[1]] && a[places[1]] == b[places[0]]
    }

    private static func numbers(_ words: [String]) -> [String] {
        words.filter { $0.contains(where: \.isNumber) || $0.allSatisfy("ivx".contains) }
    }

    private static let editionWords: Set<String> = [
        "remaster", "remastered", "deluxe", "edition", "version", "expanded", "bonus", "track", "tracks", "special", "limited",
        "anniversary", "digital", "explicit", "reissue", "cd", "lp", "album", "the"
    ]
}
