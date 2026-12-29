import Foundation

/// Sorting by names. Comparing two names the way a reader expects is slow, and in a list of songs the same names come up
/// again and again. So every different name gets its place among the others once, and the songs are sorted by these numbers.
public enum TextOrder {
    /// The place of every text among all of them. Texts that compare as the same share a place.
    public static func ranks(of texts: [String]) -> [Int] {
        guard texts.count > 1 else {
            return texts.isEmpty ? [] : [0]
        }
        // Swift takes "é" and "e" with an accent sign for one text, the comparison may not. So the bytes decide.
        struct Exact: Hashable {
            let text: String
            static func == (lhs: Exact, rhs: Exact) -> Bool { lhs.text.utf8.elementsEqual(rhs.text.utf8) }
            func hash(into hasher: inout Hasher) {
                let hashed: Void? = text.utf8.withContiguousStorageIfAvailable { bytes in
                    hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
                }
                if hashed == nil {
                    for byte in text.utf8 { hasher.combine(byte) }
                }
            }
        }
        var unique: [String] = []
        var uniqueIndex: [Exact: Int] = [:]
        var ids = [Int](repeating: 0, count: texts.count)
        for i in texts.indices {
            let text = texts[i]
            let key = Exact(text: text)
            if let existing = uniqueIndex[key] {
                ids[i] = existing
            } else {
                let newID = unique.count
                unique.append(text)
                uniqueIndex[key] = newID
                ids[i] = newID
            }
        }
        let order = Array(unique.indices).sorted {
            unique[$0].localizedStandardCompare(unique[$1]) == .orderedAscending
        }
        var rankByID = [Int](repeating: 0, count: unique.count)
        var place = 0
        for (index, id) in order.enumerated() {
            if index > 0, unique[order[index - 1]].localizedStandardCompare(unique[id]) != .orderedSame {
                place += 1
            }
            rankByID[id] = place
        }
        var result = [Int](repeating: 0, count: texts.count)
        for i in ids.indices {
            result[i] = rankByID[ids[i]]
        }
        return result
    }
}

/// The order of the song list for a click on a column title.
public enum TrackListSorter {
    public static func sorted(
        _ tracks: [Track], by field: String, ascending: Bool, virtualTags: [VirtualTagDefinition] = []
    ) -> [Track] {
        guard tracks.count > 1 else { return tracks }
        let names = text(for: field, virtualTags: virtualTags).map { TextOrder.ranks(of: tracks.map($0)) }
        // Songs with the same value keep this order in both directions, as in a large library (`LibraryDatabase.rowOrder`).
        let groups = innerText(for: field).map { TextOrder.ranks(of: tracks.map($0)) }
        let keepsAlbums = names != nil && playsAlbums(field)
        let order = tracks.indices.sorted { left, right in
            var result = names.map { compare($0[left], $0[right], ascending) } ?? compareNumbers(tracks[left], tracks[right], by: field, ascending)
            if result == .orderedSame, let groups { result = compare(groups[left], groups[right]) }
            if result == .orderedSame, keepsAlbums {
                result = compare(tracks[left].discNumber ?? 1, tracks[right].discNumber ?? 1)
                if result == .orderedSame { result = compare(tracks[left].trackNumber ?? 0, tracks[right].trackNumber ?? 0) }
            }
            if result != .orderedSame { return result == .orderedAscending }
            // Titles hardly ever repeat, so giving them places first would take longer.
            return tracks[left].displayTitle.localizedStandardCompare(tracks[right].displayTitle) == .orderedAscending
        }
        return order.map { tracks[$0] }
    }

    /// The text a column is sorted by, nil for columns with numbers. Unknown columns sort by album.
    private static func text(for field: String, virtualTags: [VirtualTagDefinition]) -> ((Track) -> String)? {
        if field.hasPrefix("virtual:") {
            guard let tag = virtualTags.first(where: { $0.key == field.dropFirst("virtual:".count) }) else { return { _ in "" } }
            return { VirtualTagEngine.shared.evaluate(definition: tag, for: $0) }
        }
        switch field {
        case "title": return { filled($0.sortTitle) ?? $0.displayTitle }
        case "artist": return { filled($0.sortArtist) ?? $0.artistDisplay }
        case "albumArtist": return { filled($0.sortAlbumArtist) ?? $0.albumArtistDisplay }
        case "genre": return { $0.genreDisplay }
        case "composer": return { filled($0.sortComposer) ?? $0.composerDisplay }
        case "work": return { $0.work ?? "" }
        case "movement": return { $0.movement ?? "" }
        case "conductor": return { $0.conductorDisplay }
        case "format": return { $0.format.displayName }
        case "trackNumber", "year", "duration", "rating", "playCount", "bitrate", "sampleRate", "dynamicRange", "replayGain",
             "integrity", "dateAdded": return nil
        default: return albumName
        }
    }

    /// An empty sort name counts as none.
    private static func filled(_ name: String?) -> String? { name?.isEmpty == false ? name : nil }

    private static func albumName(_ track: Track) -> String { filled(track.sortAlbum) ?? track.album }

    /// Whether the songs of an album follow each other below one value of the column.
    private static func playsAlbums(_ field: String) -> Bool {
        !["title", "artist", "genre", "composer", "work", "movement", "conductor", "format"].contains(field)
    }

    /// What songs with the same value are sorted by next.
    private static func innerText(for field: String) -> ((Track) -> String)? {
        if field == "composer" { return { $0.work ?? "" } }
        return field == "albumArtist" || field.hasPrefix("virtual:") ? albumName : nil
    }

    private static func compareNumbers(_ a: Track, _ b: Track, by field: String, _ ascending: Bool) -> ComparisonResult {
        switch field {
        case "year": return compareOptional(a.year, b.year, ascending)
        case "duration": return compare(a.effectiveDurationSeconds, b.effectiveDurationSeconds, ascending)
        case "rating": return compare(a.rating, b.rating, ascending)
        case "playCount": return compare(a.playCount, b.playCount, ascending)
        case "bitrate": return compare(a.bitrateKbps, b.bitrateKbps, ascending)
        case "sampleRate":
            let rate = compare(a.sampleRate, b.sampleRate, ascending)
            return rate != .orderedSame ? rate : compare(a.bitDepth, b.bitDepth, ascending)
        case "dynamicRange": return compareOptional(a.dynamicRangeDR, b.dynamicRangeDR, ascending)
        case "replayGain":
            return compareOptional(a.replayGainTrackDb ?? a.replayGainAlbumDb, b.replayGainTrackDb ?? b.replayGainAlbumDb, ascending)
        case "integrity":
            return compare(SpectralVerdict.resolved(from: a.spectralVerdict).severityRank,
                           SpectralVerdict.resolved(from: b.spectralVerdict).severityRank, ascending)
        case "dateAdded": return compare(a.dateAdded, b.dateAdded, ascending)
        default: // The track number column.
            let disc = compare(a.discNumber ?? 1, b.discNumber ?? 1, ascending)
            return disc != .orderedSame ? disc : compare(a.trackNumber ?? 999_999, b.trackNumber ?? 999_999, ascending)
        }
    }

    /// `.orderedAscending`: `a` stands above `b`.
    private static func compare<T: Comparable>(_ a: T, _ b: T, _ ascending: Bool = true) -> ComparisonResult {
        a == b ? .orderedSame : (a < b) == ascending ? .orderedAscending : .orderedDescending
    }

    /// Songs without a value come last, in both directions.
    private static func compareOptional<T: Comparable>(_ a: T?, _ b: T?, _ ascending: Bool) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        case (let a?, let b?): compare(a, b, ascending)
        }
    }
}
