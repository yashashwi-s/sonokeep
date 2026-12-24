import Foundation

/// Sorting by names. Comparing two names the way a reader expects is slow, and in a list of songs the same names come up
/// again and again. So every different name gets its place among the others once, and the songs are sorted by these numbers.
enum TextOrder {
    /// The place of every text among all of them. Texts that compare as the same share a place.
    static func ranks(of texts: [String]) -> [Int] {
        // Swift takes "é" and "e" with an accent sign for one text, the comparison may not. So the bytes decide.
        struct Exact: Hashable {
            let text: String
            static func == (lhs: Exact, rhs: Exact) -> Bool { lhs.text.utf8.elementsEqual(rhs.text.utf8) }
            func hash(into hasher: inout Hasher) { for byte in text.utf8 { hasher.combine(byte) } }
        }
        let keys = texts.map(Exact.init)
        let different = Set(keys).sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
        var places: [Exact: Int] = [:]
        places.reserveCapacity(different.count)
        var place = 0
        for (index, key) in different.enumerated() {
            if index > 0, different[index - 1].text.localizedStandardCompare(key.text) != .orderedSame { place += 1 }
            places[key] = place
        }
        return keys.map { places[$0] ?? 0 }
    }
}

/// The order of the song list for a click on a column title.
public enum TrackListSorter {
    public static func sorted(
        _ tracks: [Track], by field: String, ascending: Bool, virtualTags: [VirtualTagDefinition] = []
    ) -> [Track] {
        guard tracks.count > 1 else { return tracks }
        let names = text(for: field, virtualTags: virtualTags).map { TextOrder.ranks(of: tracks.map($0)) }
        let order = tracks.indices.sorted { left, right in
            var result = names.map { compare($0[left], $0[right]) } ?? .orderedSame
            if result == .orderedSame { result = compareNumbers(tracks[left], tracks[right], by: field) }
            if result != .orderedSame { return result == (ascending ? .orderedAscending : .orderedDescending) }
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
        case "title": return { $0.sortTitle ?? $0.displayTitle }
        case "artist": return { $0.sortArtist ?? $0.artistDisplay }
        case "albumArtist": return { $0.sortAlbumArtist ?? $0.albumArtistDisplay }
        case "genre": return { $0.genreDisplay }
        case "composer": return { $0.sortComposer ?? $0.composerDisplay }
        case "work": return { $0.work ?? "" }
        case "movement": return { $0.movement ?? "" }
        case "conductor": return { $0.conductorDisplay }
        case "format": return { $0.format.displayName }
        case "trackNumber", "year", "duration", "rating", "playCount", "bitrate", "sampleRate", "dynamicRange", "replayGain",
             "integrity", "dateAdded": return nil
        default: return { $0.sortAlbum ?? $0.album }
        }
    }

    private static func compareNumbers(_ a: Track, _ b: Track, by field: String) -> ComparisonResult {
        switch field {
        case "year": return compareOptional(a.year, b.year)
        case "duration": return compare(a.effectiveDurationSeconds, b.effectiveDurationSeconds)
        case "rating": return compare(a.rating, b.rating)
        case "playCount": return compare(a.playCount, b.playCount)
        case "bitrate": return compare(a.bitrateKbps, b.bitrateKbps)
        case "sampleRate": return compare(a.sampleRate, b.sampleRate)
        case "dynamicRange": return compareOptional(a.dynamicRangeDR, b.dynamicRangeDR)
        case "replayGain": return compareOptional(a.replayGainTrackDb, b.replayGainTrackDb)
        case "integrity":
            return compare(SpectralVerdict.resolved(from: a.spectralVerdict).severityRank,
                           SpectralVerdict.resolved(from: b.spectralVerdict).severityRank)
        case "dateAdded": return compare(a.dateAdded, b.dateAdded)
        case "title", "artist", "albumArtist", "genre", "composer", "work", "movement", "conductor", "format": return .orderedSame
        case _ where field.hasPrefix("virtual:"): return .orderedSame
        default: // The songs of an album, and the track number column.
            let disc = compare(a.discNumber ?? 1, b.discNumber ?? 1)
            return disc != .orderedSame ? disc : compare(a.trackNumber ?? 0, b.trackNumber ?? 0)
        }
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    /// Songs without a value come last.
    private static func compareOptional<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        case (let a?, let b?): compare(a, b)
        }
    }
}
