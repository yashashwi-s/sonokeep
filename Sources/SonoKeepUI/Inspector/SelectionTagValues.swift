import Foundation
import SonoKeepCore

/// What several songs have in common. Stops at the first difference, because Select All can mean 50,000 songs and about forty fields.
/// Hands out the place of a song in memory, because a song given to a closure is copied with all its fields.
enum SharedTrackValues {
    typealias Song = UnsafePointer<Track>

    private static func withSongs<Result>(_ tracks: [Track], _ body: (_ start: Song, _ places: Range<Int>) -> Result) -> Result? {
        tracks.withUnsafeBufferPointer { songs in songs.baseAddress.map { body($0, songs.indices) } }
    }

    /// The value all songs have, or nil when they differ or there are none.
    static func value<Value: Equatable>(in tracks: [Track], _ read: (Song) -> Value) -> Value? {
        guard !tracks.isEmpty else { return nil }
        return withSongs(tracks) { start, places -> Value? in
            let first = read(start)
            return places.dropFirst().allSatisfy { read(start + $0) == first } ? first : nil
        } ?? nil
    }

    static func contains(in tracks: [Track], _ matches: (Song) -> Bool) -> Bool {
        withSongs(tracks) { start, places in places.contains { matches(start + $0) } } ?? false
    }

    /// The entries all songs have, in the order of the first song, and whether any song has others.
    static func list(in tracks: [Track], _ read: (Song) -> [String]) -> (common: [String], isMixed: Bool) {
        guard !tracks.isEmpty else { return ([], false) }
        return withSongs(tracks) { start, places -> (common: [String], isMixed: Bool) in
            let first = read(start)
            var common = Set(first), isMixed = false
            for place in places.dropFirst() {
                let entries = read(start + place)
                if entries == first { continue }
                isMixed = true
                common.formIntersection(entries)
                if common.isEmpty { break }
            }
            return (isMixed ? first.filter(common.contains) : first, isMixed)
        } ?? ([], false)
    }

    static func forEach(in tracks: [Track], _ body: (Song) -> Void) {
        _ = withSongs(tracks) { start, places -> Void in
            for place in places { body(start + place) }
        }
    }

    /// Whether both lists hold the same songs in the same order, whatever their tags say.
    static func areSameSongs(_ a: [Track], _ b: [Track]) -> Bool {
        guard a.count == b.count else { return false }
        return LongLists.isSame(a, b) || a.indices.allSatisfy { a[$0].id == b[$0].id }
    }
}

/// Play totals of the selected songs.
struct SelectionStats: Equatable, Sendable {
    var plays = 0
    var skips = 0
    var lastPlayed: Date?
    var allSkipped = false
    var anySkipped = false
}

/// Everything the Tags page of the inspector shows for the selected songs. A field in `mixed` has different values;
/// its text is then empty, and a list holds what all songs share.
struct SelectionTagValues: Equatable, Sendable {
    struct CustomField: Equatable, Sendable {
        let key: String
        let value: String
    }

    var texts: [String: String] = [:]
    var lists: [String: [String]] = [:]
    var mixed: Set<String> = []
    var isCompilation = false
    var isGapless = false
    var rating = 0
    var isLoved = false
    var customFields: [CustomField] = []
    var stats = SelectionStats()

    init() {}

    /// Nil when `isCancelled` said so on the way.
    init?(of tracks: [Track], isCancelled: () -> Bool = { false }) {
        guard !tracks.isEmpty else { return }

        for (key, read) in Self.textFields {
            if isCancelled() { return nil }
            texts[key] = shared(key, in: tracks, orElse: "", read)
        }
        for (key, read) in Self.listFields {
            if isCancelled() { return nil }
            let (common, isMixed) = SharedTrackValues.list(in: tracks, read)
            lists[key] = common
            if isMixed { mixed.insert(key) }
        }
        isCompilation = shared("isCompilation", in: tracks, orElse: false) { $0.pointee.isCompilation }
        isGapless = shared("isGapless", in: tracks, orElse: false) { $0.pointee.isGapless }
        rating = shared("rating", in: tracks, orElse: 0) { $0.pointee.rating }
        isLoved = shared("isLoved", in: tracks, orElse: false) { $0.pointee.isLoved }

        if isCancelled() { return nil }
        var customKeys = Set<String>()
        var totals = SelectionStats()
        var skipped = 0
        SharedTrackValues.forEach(in: tracks) { song in
            if !song.pointee.customFields.isEmpty { customKeys.formUnion(song.pointee.customFields.keys) }
            totals.plays += song.pointee.playCount
            totals.skips += song.pointee.skipCount
            if let played = song.pointee.lastPlayed { totals.lastPlayed = max(totals.lastPlayed ?? played, played) }
            if song.pointee.isSkippedInAutomation { skipped += 1 }
        }
        totals.anySkipped = skipped > 0
        totals.allSkipped = skipped == tracks.count
        stats = totals

        for key in customKeys.sorted() {
            if isCancelled() { return nil }
            let value = shared("custom:\(key)", in: tracks, orElse: "") { ($0.pointee.customFields[key] ?? []).joined(separator: "; ") }
            customFields.append(CustomField(key: key, value: value))
        }
        if isCancelled() { return nil }
    }

    private mutating func shared<Value: Equatable>(
        _ key: String, in tracks: [Track], orElse none: Value, _ read: (SharedTrackValues.Song) -> Value
    ) -> Value {
        if let value = SharedTrackValues.value(in: tracks, read) { return value }
        mixed.insert(key)
        return none
    }

    private static let textFields: [(key: String, read: @Sendable (SharedTrackValues.Song) -> String)] = [
        ("title", { $0.pointee.title }),
        ("album", { $0.pointee.album }),
        ("trackNumber", { number($0.pointee.trackNumber) }),
        ("trackTotal", { number($0.pointee.trackTotal) }),
        ("discNumber", { number($0.pointee.discNumber) }),
        ("discTotal", { number($0.pointee.discTotal) }),
        ("year", { number($0.pointee.year) }),
        ("originalYear", { number($0.pointee.originalYear) }),
        ("releaseDate", { text($0.pointee.releaseDate) }),
        ("grouping", { text($0.pointee.grouping) }),
        ("comment", { text($0.pointee.comment) }),
        ("recordLabel", { text($0.pointee.recordLabel) }),
        ("catalogNumber", { text($0.pointee.catalogNumber) }),
        ("bpm", { number($0.pointee.bpm) }),
        ("musicalKey", { text($0.pointee.musicalKey) }),
        ("work", { text($0.pointee.work) }),
        ("movement", { text($0.pointee.movement) }),
        ("movementNumber", { number($0.pointee.movementNumber) }),
        ("movementTotal", { number($0.pointee.movementTotal) }),
        ("orchestra", { text($0.pointee.orchestra) }),
        ("sortTitle", { text($0.pointee.sortTitle) }),
        ("sortArtist", { text($0.pointee.sortArtist) }),
        ("sortAlbum", { text($0.pointee.sortAlbum) }),
        ("sortAlbumArtist", { text($0.pointee.sortAlbumArtist) }),
        ("sortComposer", { text($0.pointee.sortComposer) }),
    ]

    private static let listFields: [(key: String, read: @Sendable (SharedTrackValues.Song) -> [String])] = [
        ("artists", { $0.pointee.artists }),
        ("albumArtists", { $0.pointee.albumArtists }),
        ("genres", { $0.pointee.genres }),
        ("composers", { $0.pointee.composers }),
        ("conductors", { $0.pointee.conductors }),
        ("performers", { $0.pointee.performers }),
        ("moods", { $0.pointee.moods }),
    ]

    private static func text(_ value: String?) -> String { value ?? "" }
    private static func number(_ value: Int?) -> String { value.map { String($0) } ?? "" }
}

/// Reads the values of the selected songs: at once for a normal selection, away from the main thread for a very long one.
/// Only the newest selection is ever shown.
@MainActor
final class SelectionValuesReader {
    nonisolated static func isLong(_ tracks: [Track]) -> Bool { tracks.count > 500 }

    private var worker: Task<SelectionTagValues?, Never>?
    private var waiting: Task<Void, Never>?

    func read(_ tracks: [Track], then show: @escaping @MainActor (SelectionTagValues) -> Void) {
        stop()
        guard Self.isLong(tracks) else {
            if let values = SelectionTagValues(of: tracks) { show(values) }
            return
        }
        let worker = Task.detached(priority: .userInitiated) {
            SelectionTagValues(of: tracks, isCancelled: { Task.isCancelled })
        }
        self.worker = worker
        waiting = Task { @MainActor in
            guard let values = await worker.value, !Task.isCancelled else { return }
            show(values)
        }
    }

    func stop() {
        worker?.cancel()
        waiting?.cancel()
        worker = nil
        waiting = nil
    }
}
