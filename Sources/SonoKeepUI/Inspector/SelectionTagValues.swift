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

/// Whether the selection contains any CUE sub-tracks, and whether all selected tracks are CUE sub-tracks.
struct SelectionCueFacts: Equatable, Sendable {
    var hasAny = false
    var isOnly = false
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
    var cueFacts = SelectionCueFacts()

    init() {}

    /// Nil when `isCancelled` said so on the way.
    init?(of tracks: [Track], isCancelled: () -> Bool = { false }) {
        guard let computed = Self.compute(tracks, isCancelled: isCancelled) else { return nil }
        self = computed
    }

    private static func compute(_ tracks: [Track], isCancelled: () -> Bool) -> SelectionTagValues? {
        guard !tracks.isEmpty else { return SelectionTagValues() }
        if isCancelled() { return nil }

        var customKeys = Set<String>()
        let singlePass: SelectionTagValues? = tracks.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return SelectionTagValues() }
            let count = buffer.count

            // Seed baselines from the first track without copying the full Track struct.
            let firstTitle = base.pointee.title
            let firstAlbum = base.pointee.album
            let firstTrackNumber = base.pointee.trackNumber
            let firstTrackTotal = base.pointee.trackTotal
            let firstDiscNumber = base.pointee.discNumber
            let firstDiscTotal = base.pointee.discTotal
            let firstYear = base.pointee.year
            let firstOriginalYear = base.pointee.originalYear
            let firstReleaseDate = base.pointee.releaseDate ?? ""
            let firstGrouping = base.pointee.grouping ?? ""
            let firstComment = base.pointee.comment ?? ""
            let firstRecordLabel = base.pointee.recordLabel ?? ""
            let firstCatalogNumber = base.pointee.catalogNumber ?? ""
            let firstBPM = base.pointee.bpm
            let firstMusicalKey = base.pointee.musicalKey ?? ""
            let firstWork = base.pointee.work ?? ""
            let firstMovement = base.pointee.movement ?? ""
            let firstMovementNumber = base.pointee.movementNumber
            let firstMovementTotal = base.pointee.movementTotal
            let firstOrchestra = base.pointee.orchestra ?? ""
            let firstSortTitle = base.pointee.sortTitle ?? ""
            let firstSortArtist = base.pointee.sortArtist ?? ""
            let firstSortAlbum = base.pointee.sortAlbum ?? ""
            let firstSortAlbumArtist = base.pointee.sortAlbumArtist ?? ""
            let firstSortComposer = base.pointee.sortComposer ?? ""

            var mixedTitle = false
            var mixedAlbum = false
            var mixedTrackNumber = false
            var mixedTrackTotal = false
            var mixedDiscNumber = false
            var mixedDiscTotal = false
            var mixedYear = false
            var mixedOriginalYear = false
            var mixedReleaseDate = false
            var mixedGrouping = false
            var mixedComment = false
            var mixedRecordLabel = false
            var mixedCatalogNumber = false
            var mixedBPM = false
            var mixedMusicalKey = false
            var mixedWork = false
            var mixedMovement = false
            var mixedMovementNumber = false
            var mixedMovementTotal = false
            var mixedOrchestra = false
            var mixedSortTitle = false
            var mixedSortArtist = false
            var mixedSortAlbum = false
            var mixedSortAlbumArtist = false
            var mixedSortComposer = false

            var artistsAcc = ListAccumulator(base.pointee.artists)
            var albumArtistsAcc = ListAccumulator(base.pointee.albumArtists)
            var genresAcc = ListAccumulator(base.pointee.genres)
            var composersAcc = ListAccumulator(base.pointee.composers)
            var conductorsAcc = ListAccumulator(base.pointee.conductors)
            var performersAcc = ListAccumulator(base.pointee.performers)
            var moodsAcc = ListAccumulator(base.pointee.moods)

            let firstIsCompilation = base.pointee.isCompilation
            let firstIsGapless = base.pointee.isGapless
            let firstRating = base.pointee.rating
            let firstIsLoved = base.pointee.isLoved
            var mixedIsCompilation = false
            var mixedIsGapless = false
            var mixedRating = false
            var mixedIsLoved = false

            var totals = SelectionStats()
            var skipped = 0
            var cueCount = 0

            // Single cache-hot pass over all tracks for text, numeric, list, scalar, stats, CUE facts, and custom keys.
            for i in 0..<count {
                if (i & 0x3FF) == 0, isCancelled() { return nil }
                let p = base + i

                if !p.pointee.customFields.isEmpty {
                    customKeys.formUnion(p.pointee.customFields.keys)
                }
                totals.plays += p.pointee.playCount
                totals.skips += p.pointee.skipCount
                if let played = p.pointee.lastPlayed {
                    totals.lastPlayed = max(totals.lastPlayed ?? played, played)
                }
                if p.pointee.isSkippedInAutomation { skipped += 1 }
                if p.pointee.cueSheetPath != nil || p.pointee.cueTrackNumber != nil { cueCount += 1 }

                if i == 0 { continue }

                if !mixedTitle && p.pointee.title != firstTitle { mixedTitle = true }
                if !mixedAlbum && p.pointee.album != firstAlbum { mixedAlbum = true }
                if !mixedTrackNumber && p.pointee.trackNumber != firstTrackNumber { mixedTrackNumber = true }
                if !mixedTrackTotal && p.pointee.trackTotal != firstTrackTotal { mixedTrackTotal = true }
                if !mixedDiscNumber && p.pointee.discNumber != firstDiscNumber { mixedDiscNumber = true }
                if !mixedDiscTotal && p.pointee.discTotal != firstDiscTotal { mixedDiscTotal = true }
                if !mixedYear && p.pointee.year != firstYear { mixedYear = true }
                if !mixedOriginalYear && p.pointee.originalYear != firstOriginalYear { mixedOriginalYear = true }
                if !mixedReleaseDate && !matchesOptionalText(p.pointee.releaseDate, expected: firstReleaseDate) { mixedReleaseDate = true }
                if !mixedGrouping && !matchesOptionalText(p.pointee.grouping, expected: firstGrouping) { mixedGrouping = true }
                if !mixedComment && !matchesOptionalText(p.pointee.comment, expected: firstComment) { mixedComment = true }
                if !mixedRecordLabel && !matchesOptionalText(p.pointee.recordLabel, expected: firstRecordLabel) { mixedRecordLabel = true }
                if !mixedCatalogNumber && !matchesOptionalText(p.pointee.catalogNumber, expected: firstCatalogNumber) { mixedCatalogNumber = true }
                if !mixedBPM && p.pointee.bpm != firstBPM { mixedBPM = true }
                if !mixedMusicalKey && !matchesOptionalText(p.pointee.musicalKey, expected: firstMusicalKey) { mixedMusicalKey = true }
                if !mixedWork && !matchesOptionalText(p.pointee.work, expected: firstWork) { mixedWork = true }
                if !mixedMovement && !matchesOptionalText(p.pointee.movement, expected: firstMovement) { mixedMovement = true }
                if !mixedMovementNumber && p.pointee.movementNumber != firstMovementNumber { mixedMovementNumber = true }
                if !mixedMovementTotal && p.pointee.movementTotal != firstMovementTotal { mixedMovementTotal = true }
                if !mixedOrchestra && !matchesOptionalText(p.pointee.orchestra, expected: firstOrchestra) { mixedOrchestra = true }
                if !mixedSortTitle && !matchesOptionalText(p.pointee.sortTitle, expected: firstSortTitle) { mixedSortTitle = true }
                if !mixedSortArtist && !matchesOptionalText(p.pointee.sortArtist, expected: firstSortArtist) { mixedSortArtist = true }
                if !mixedSortAlbum && !matchesOptionalText(p.pointee.sortAlbum, expected: firstSortAlbum) { mixedSortAlbum = true }
                if !mixedSortAlbumArtist && !matchesOptionalText(p.pointee.sortAlbumArtist, expected: firstSortAlbumArtist) { mixedSortAlbumArtist = true }
                if !mixedSortComposer && !matchesOptionalText(p.pointee.sortComposer, expected: firstSortComposer) { mixedSortComposer = true }

                if !artistsAcc.isExhausted { artistsAcc.observe(p.pointee.artists) }
                if !albumArtistsAcc.isExhausted { albumArtistsAcc.observe(p.pointee.albumArtists) }
                if !genresAcc.isExhausted { genresAcc.observe(p.pointee.genres) }
                if !composersAcc.isExhausted { composersAcc.observe(p.pointee.composers) }
                if !conductorsAcc.isExhausted { conductorsAcc.observe(p.pointee.conductors) }
                if !performersAcc.isExhausted { performersAcc.observe(p.pointee.performers) }
                if !moodsAcc.isExhausted { moodsAcc.observe(p.pointee.moods) }

                if !mixedIsCompilation && p.pointee.isCompilation != firstIsCompilation { mixedIsCompilation = true }
                if !mixedIsGapless && p.pointee.isGapless != firstIsGapless { mixedIsGapless = true }
                if !mixedRating && p.pointee.rating != firstRating { mixedRating = true }
                if !mixedIsLoved && p.pointee.isLoved != firstIsLoved { mixedIsLoved = true }
            }

            var result = SelectionTagValues()
            result.texts.reserveCapacity(25)
            recordText(&result, "title", firstTitle, isMixed: mixedTitle)
            recordText(&result, "album", firstAlbum, isMixed: mixedAlbum)
            recordNumber(&result, "trackNumber", firstTrackNumber, isMixed: mixedTrackNumber)
            recordNumber(&result, "trackTotal", firstTrackTotal, isMixed: mixedTrackTotal)
            recordNumber(&result, "discNumber", firstDiscNumber, isMixed: mixedDiscNumber)
            recordNumber(&result, "discTotal", firstDiscTotal, isMixed: mixedDiscTotal)
            recordNumber(&result, "year", firstYear, isMixed: mixedYear)
            recordNumber(&result, "originalYear", firstOriginalYear, isMixed: mixedOriginalYear)
            recordText(&result, "releaseDate", firstReleaseDate, isMixed: mixedReleaseDate)
            recordText(&result, "grouping", firstGrouping, isMixed: mixedGrouping)
            recordText(&result, "comment", firstComment, isMixed: mixedComment)
            recordText(&result, "recordLabel", firstRecordLabel, isMixed: mixedRecordLabel)
            recordText(&result, "catalogNumber", firstCatalogNumber, isMixed: mixedCatalogNumber)
            recordNumber(&result, "bpm", firstBPM, isMixed: mixedBPM)
            recordText(&result, "musicalKey", firstMusicalKey, isMixed: mixedMusicalKey)
            recordText(&result, "work", firstWork, isMixed: mixedWork)
            recordText(&result, "movement", firstMovement, isMixed: mixedMovement)
            recordNumber(&result, "movementNumber", firstMovementNumber, isMixed: mixedMovementNumber)
            recordNumber(&result, "movementTotal", firstMovementTotal, isMixed: mixedMovementTotal)
            recordText(&result, "orchestra", firstOrchestra, isMixed: mixedOrchestra)
            recordText(&result, "sortTitle", firstSortTitle, isMixed: mixedSortTitle)
            recordText(&result, "sortArtist", firstSortArtist, isMixed: mixedSortArtist)
            recordText(&result, "sortAlbum", firstSortAlbum, isMixed: mixedSortAlbum)
            recordText(&result, "sortAlbumArtist", firstSortAlbumArtist, isMixed: mixedSortAlbumArtist)
            recordText(&result, "sortComposer", firstSortComposer, isMixed: mixedSortComposer)

            result.lists.reserveCapacity(7)
            recordList(&result, "artists", artistsAcc)
            recordList(&result, "albumArtists", albumArtistsAcc)
            recordList(&result, "genres", genresAcc)
            recordList(&result, "composers", composersAcc)
            recordList(&result, "conductors", conductorsAcc)
            recordList(&result, "performers", performersAcc)
            recordList(&result, "moods", moodsAcc)

            if mixedIsCompilation {
                result.mixed.insert("isCompilation")
                result.isCompilation = false
            } else {
                result.isCompilation = firstIsCompilation
            }
            if mixedIsGapless {
                result.mixed.insert("isGapless")
                result.isGapless = false
            } else {
                result.isGapless = firstIsGapless
            }
            if mixedRating {
                result.mixed.insert("rating")
                result.rating = 0
            } else {
                result.rating = firstRating
            }
            if mixedIsLoved {
                result.mixed.insert("isLoved")
                result.isLoved = false
            } else {
                result.isLoved = firstIsLoved
            }

            totals.anySkipped = skipped > 0
            totals.allSkipped = skipped == count
            result.stats = totals
            result.cueFacts = SelectionCueFacts(hasAny: cueCount > 0, isOnly: cueCount == count)
            return result
        }

        guard var result = singlePass else { return nil }

        for key in customKeys.sorted() {
            if isCancelled() { return nil }
            let value = result.shared("custom:\(key)", in: tracks, orElse: "") { ($0.pointee.customFields[key] ?? []).joined(separator: "; ") }
            result.customFields.append(CustomField(key: key, value: value))
        }
        return isCancelled() ? nil : result
    }

    @inline(__always)
    private static func recordText(_ result: inout SelectionTagValues, _ key: String, _ value: String, isMixed: Bool) {
        if isMixed {
            result.mixed.insert(key)
            result.texts[key] = ""
        } else {
            result.texts[key] = value
        }
    }

    @inline(__always)
    private static func recordNumber(_ result: inout SelectionTagValues, _ key: String, _ value: Int?, isMixed: Bool) {
        if isMixed {
            result.mixed.insert(key)
            result.texts[key] = ""
        } else {
            result.texts[key] = number(value)
        }
    }

    @inline(__always)
    private static func recordList(_ result: inout SelectionTagValues, _ key: String, _ acc: ListAccumulator) {
        let (common, isMixed) = acc.finish()
        result.lists[key] = common
        if isMixed { result.mixed.insert(key) }
    }

    private struct ListAccumulator {
        let first: [String]
        private var common: Set<String>?
        private var isMixed = false
        private(set) var isExhausted = false

        init(_ first: [String]) {
            self.first = first
        }

        mutating func observe(_ entries: [String]) {
            if isExhausted || entries == first { return }
            if !isMixed {
                isMixed = true
                if first.isEmpty {
                    isExhausted = true
                    return
                }
                common = Set(first)
            }
            common?.formIntersection(entries)
            if common?.isEmpty == true {
                isExhausted = true
            }
        }

        func finish() -> (common: [String], isMixed: Bool) {
            guard isMixed else { return (first, false) }
            guard let common, !common.isEmpty else { return ([], true) }
            return (first.filter(common.contains), true)
        }
    }

    @inline(__always)
    private static func matchesOptionalText(_ value: String?, expected: String) -> Bool {
        if expected.isEmpty {
            return value == nil || value!.isEmpty
        }
        return value == expected
    }

    private mutating func shared<Value: Equatable>(
        _ key: String, in tracks: [Track], orElse none: Value, _ read: (SharedTrackValues.Song) -> Value
    ) -> Value {
        if let value = SharedTrackValues.value(in: tracks, read) { return value }
        mixed.insert(key)
        return none
    }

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
