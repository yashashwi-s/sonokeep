import Foundation
import SonoKeepCore

/// Songs that belong to one album, as far as their folder, their tags and their lengths tell.
public struct AlbumTagGroup: Sendable, Identifiable, Hashable {
    public var id: UUID
    public var tracks: [Track]
    /// What to ask for: from the tags, or from the name of the folder when the tags say nothing.
    public var album: String
    public var artist: String

    public init(id: UUID = UUID(), tracks: [Track], album: String, artist: String) {
        self.id = id
        self.tracks = tracks
        self.album = album
        self.artist = artist
    }
}

/// Sorts a selection into albums.
public enum AlbumTagGrouper {
    public static func groups(of tracks: [Track]) -> [AlbumTagGroup] {
        struct Bucket { var folder: String; var album: String; var tracks: [Track] }
        var buckets: [Bucket] = []
        var placeByKey: [String: Int] = [:]
        for track in tracks {
            let folder = albumFolder(of: track.filePath).path
            let album = AutoTagMatcher.normalizeForComparison(withoutDisc(track.album))
            let key = "\(folder)\u{1F}\(album)"
            if let place = placeByKey[key] {
                buckets[place].tracks.append(track)
            } else {
                placeByKey[key] = buckets.count
                buckets.append(Bucket(folder: folder, album: album, tracks: [track]))
            }
        }

        // A few songs without an album tag belong to the album of their folder, when there is only one. Many of them are
        // a folder of loose songs that one album happens to lie in.
        let placesByFolder = Dictionary(grouping: buckets.indices, by: { buckets[$0].folder })
        for places in placesByFolder.values where places.count == 2 {
            guard let bare = places.first(where: { buckets[$0].album.isEmpty }),
                  let named = places.first(where: { !buckets[$0].album.isEmpty }),
                  buckets[bare].tracks.count <= buckets[named].tracks.count else { continue }
            buckets[named].tracks += buckets[bare].tracks
            buckets[bare].tracks = []
        }

        // One album whose songs lie in several folders, such as a collection filed by artist. Two copies of an album
        // have the same numbers twice and stay apart.
        var placeByAlbum: [String: Int] = [:]
        for place in buckets.indices where !buckets[place].tracks.isEmpty && !buckets[place].album.isEmpty {
            let artists = Set(buckets[place].tracks.map { AutoTagMatcher.normalizeForComparison($0.albumArtists.joined(separator: " ")) })
            guard artists.count == 1, let artist = artists.first, !artist.isEmpty else { continue }
            let key = "\(artist)\u{1F}\(buckets[place].album)"
            guard let first = placeByAlbum[key] else { placeByAlbum[key] = place; continue }
            let numbers = (buckets[first].tracks + buckets[place].tracks).map { song in number(of: song).map { "\(song.discNumber ?? 1)-\($0)" } }
            guard !numbers.contains(nil), Set(numbers).count == numbers.count else { continue }
            buckets[first].tracks += buckets[place].tracks
            buckets[place].tracks = []
        }

        return buckets.filter { !$0.tracks.isEmpty }.flatMap { bucket in
            byArtist(bucket.tracks).flatMap(copies).map { group(of: $0, folder: URL(fileURLWithPath: bucket.folder)) }
        }
    }

    /// "Greatest Hits" of two artists in one folder: the numbers come twice, and each artist has every number once.
    private static func byArtist(_ tracks: [Track]) -> [[Track]] {
        func repeats(_ songs: [Track]) -> Bool {
            let numbers = songs.compactMap { song in number(of: song).map { "\(disc(of: song) ?? 1)-\($0)" } }
            return Set(numbers).count < numbers.count
        }
        guard repeats(tracks) else { return [tracks] }
        var order: [String] = [], songs: [String: [Track]] = [:]
        for track in tracks {
            let artist = AutoTagMatcher.normalizeForComparison(track.albumArtists.first ?? track.primaryArtist)
            if songs[artist] == nil { order.append(artist) }
            songs[artist, default: []].append(track)
        }
        let parts = order.compactMap { songs[$0] }
        return parts.count > 1 && parts.allSatisfy { $0.count > 1 && !repeats($0) } ? parts : [tracks]
    }

    /// The same songs twice in one folder, such as an MP3 beside every FLAC, are two copies of the album.
    private static func copies(in tracks: [Track]) -> [[Track]] {
        let byKind = Dictionary(grouping: tracks) { URL(fileURLWithPath: $0.filePath).pathExtension.lowercased() }
        guard byKind.count > 1 else { return [tracks] }
        func songs(_ tracks: [Track]) -> [String: Double] {
            Dictionary(tracks.map { ("\(disc(of: $0) ?? 1)-\(number(of: $0) ?? 0)-\(AutoTagMatcher.normalizeForComparison(plainTitle(of: $0)))", $0.effectiveDurationSeconds) },
                       uniquingKeysWith: { first, _ in first })
        }
        let kinds = byKind.keys.sorted { (byKind[$0]?.count ?? 0, $1) > (byKind[$1]?.count ?? 0, $0) }
        let most = songs(byKind[kinds[0]] ?? [])
        var result: [[Track]] = [byKind[kinds[0]] ?? []]
        for kind in kinds.dropFirst() {
            let own = byKind[kind] ?? []
            let again = songs(own).filter { song in most[song.key].map { abs($0 - song.value) <= 3 } ?? false }.count
            if again * 2 > own.count { result.append(own) } else { result[0] += own }
        }
        guard result.count > 1 else { return [tracks] }
        return result
    }

    private static func group(of tracks: [Track], folder: URL) -> AlbumTagGroup {
        let sorted = tracks.sorted { a, b in
            let (x, y) = ((disc(of: a) ?? 1, number(of: a) ?? .max), (disc(of: b) ?? 1, number(of: b) ?? .max))
            return x != y ? x < y : a.filePath.localizedStandardCompare(b.filePath) == .orderedAscending
        }
        var album = mostCommon(tracks.map { withoutDisc($0.album) })
        var artist = mostCommon(tracks.map { $0.albumArtists.first ?? "" })
        if artist.isEmpty {
            // A collection has another artist for nearly every song, and none of them leads to it.
            let own = mostCommon(tracks.map(\.primaryArtist))
            let same = tracks.filter { AutoTagMatcher.normalizeForComparison($0.primaryArtist) == AutoTagMatcher.normalizeForComparison(own) }.count
            artist = same * 2 > tracks.count ? own : ""
        }
        if album.isEmpty {
            let named = names(fromFolder: folder.lastPathComponent)
            album = named.album
            if artist.isEmpty { artist = named.artist }
        }
        return AlbumTagGroup(tracks: sorted, album: album, artist: artist)
    }

    // MARK: - Names

    /// The folder of the album: "Album/CD 2/01.flac" lies in "Album".
    static func albumFolder(of path: String) -> URL {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        return discNumber(ofFolder: folder.lastPathComponent) == nil ? folder : folder.deletingLastPathComponent()
    }

    static func discNumber(ofFolder name: String) -> Int? {
        guard let match = name.range(of: #"^\s*(cd|dis[ck]|disque|disco)[\s._-]*\d{1,2}\b"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return Int(name[match].filter(\.isNumber))
    }

    /// "Blue Train (Disc 2)" and "Blue Train [CD1]" are "Blue Train".
    static func withoutDisc(_ album: String) -> String {
        album.replacingOccurrences(
            of: #"[\s,;:-]*[(\[]?\b(cd|dis[ck])[\s._-]*\d{1,2}[)\]]?\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "So What (Remastered 2009) [FLAC]" is "So What". Nothing but such an addition stays as it is.
    static func withoutAdditions(_ name: String) -> String {
        let bare = name.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.isEmpty ? name : bare
    }

    /// "Miles Davis - Kind of Blue (1959) [FLAC]" names both, "Kind of Blue" only the album.
    static func names(fromFolder name: String) -> (artist: String, album: String) {
        let bare = name.replacingOccurrences(of: #"[(\[][^)\]]*[)\]]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ")
        let parts = bare.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.range(of: #"^(19|20)\d\d$"#, options: .regularExpression) == nil }
        guard parts.count > 1 else { return ("", parts.first ?? "") }
        return (parts[0], parts.dropFirst().joined(separator: " - "))
    }

    static func disc(of track: Track) -> Int? {
        track.discNumber ?? discNumber(ofFolder: URL(fileURLWithPath: track.filePath).deletingLastPathComponent().lastPathComponent)
    }

    /// The track number of the tags, or the one that the name of the file begins with.
    static func number(of track: Track) -> Int? {
        if let number = track.trackNumber, number > 0 { return number }
        guard track.cueTrackNumber == nil else { return track.cueTrackNumber }
        let name = URL(fileURLWithPath: track.filePath).lastPathComponent
        guard let digits = name.range(of: #"^\s*(\d-)?\d{1,2}(?=[\s._)-])"#, options: .regularExpression) else { return nil }
        return Int(name[digits].split(separator: "-").last?.trimmingCharacters(in: .whitespaces) ?? "")
    }

    /// The title, and for a song without one the name of its file without the number in front.
    static func plainTitle(of track: Track) -> String {
        guard track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return track.title }
        let name = track.displayTitle
        let bare = name.replacingOccurrences(of: #"^\s*(\d-)?\d{1,2}[\s._)-]+"#, with: "", options: .regularExpression)
        return bare.isEmpty ? name : bare
    }

    /// "Track 5", "Titel 05" or "5", as a CD copied without internet has them.
    static func saysNothing(_ title: String) -> Bool {
        title.range(
            of: #"^\s*((audio\s*)?track|titel|title|titre|piste|pista|canci[oó]n|song|トラック|트랙|曲目|音轨)?\s*\d{1,3}\s*$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func mostCommon(_ names: [String]) -> String {
        var count: [String: Int] = [:]
        var order: [String] = []
        for name in names.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty {
            if count[name] == nil { order.append(name) }
            count[name, default: 0] += 1
        }
        let most = count.values.max() ?? 0
        return order.first { count[$0] == most } ?? ""
    }
}

/// How well a release fits the songs of a group, and which song is which.
public struct AlbumTagFit: Sendable, Hashable {
    public let release: MusicBrainzReleaseDetail
    /// The place in `release.tracks` for each song. Songs that are not on the release are missing.
    public let places: [UUID: Int]
    /// 0 to 1.
    public let score: Double
    /// Songs of the release that the group does not have.
    public let missing: Int
    /// How well the song fits that fits least.
    public let weakest: Double

    public func isComplete(for group: AlbumTagGroup) -> Bool { places.count == group.tracks.count && missing == 0 }
    /// Good enough to be offered ticked. Anything else waits until the listener has looked at it.
    public func isSure(for group: AlbumTagGroup) -> Bool { score >= 0.8 && weakest >= 0.6 && places.count == group.tracks.count }
}

/// A release that may be the one, with how well it fits as soon as its songs are known.
public struct AlbumTagChoice: Sendable, Identifiable, Hashable {
    public var id: String { summary.id }
    public var summary: MusicBrainzReleaseSummary
    public var fit: AlbumTagFit?
}

/// Finds the release that fits all songs of an album and says which song is which.
public struct AlbumTagMatcher: Sendable {
    private let client: MusicBrainzClient
    /// Each one is a request, and MusicBrainz allows one a second.
    static let releasesLookedAt = 4

    public init(client: MusicBrainzClient) { self.client = client }

    /// The releases that may fit, the best one first. At least the first one has its songs when anything was found.
    /// Throws when nothing was found because the service could not be asked.
    public func choices(for group: AlbumTagGroup) async throws -> [AlbumTagChoice] {
        var summaries: [MusicBrainzReleaseSummary] = []
        var fits: [AlbumTagFit] = []
        var looked: Set<String> = []
        var problem: Error?

        func look(at id: String) async throws {
            guard looked.insert(id).inserted else { return }
            try Task.checkCancellation()
            fits.append(Self.fit(try await client.lookupRelease(mbid: id), to: group))
        }

        // The tags may name the release already.
        let named = AlbumTagGrouper.mostCommon(group.tracks.map { $0.musicBrainzReleaseID ?? "" })
        if CoverArtArchiveClient.isValidReleaseMBID(named) {
            do { try await look(at: named) } catch let error where !Self.isAnswer(error) { throw error } catch {}
            if let fit = fits.first, fit.isSure(for: group) {
                return [AlbumTagChoice(summary: Self.summary(of: fit.release), fit: fit)]
            }
        }

        func search(_ album: String, _ artist: String) async throws {
            guard !album.isEmpty else { return }
            try Task.checkCancellation()
            let found = try await client.searchReleases(album: album, artist: artist.isEmpty ? nil : artist, limit: 100)
            let known = Set(summaries.map(\.id))
            summaries += found.filter { !known.contains($0.id) }
        }
        func lookAtTheBest() async throws {
            for summary in Self.ranked(summaries, for: group).prefix(Self.releasesLookedAt) {
                do {
                    try await look(at: summary.id)
                } catch {
                    try Task.checkCancellation()
                    if Self.isAnswer(error) { continue }
                    // What was found before the service stopped answering is still good.
                    problem = error
                    break
                }
                // Nothing fits better than this, so the other editions need no request.
                if let fit = fits.last, fit.isComplete(for: group), fit.score >= 0.93 { break }
            }
        }

        try await search(group.album, group.artist)
        let bare = AlbumTagGrouper.withoutAdditions(group.album)
        if summaries.isEmpty, bare != group.album { try await search(bare, group.artist) }
        if summaries.isEmpty, !group.artist.isEmpty { try await search(bare, "") }
        try await lookAtTheBest()
        if fits.isEmpty, let problem { throw problem }

        // A wrong name of the album, or none: the songs themselves know which releases they are on.
        if problem == nil, !fits.contains(where: { $0.score >= 0.6 }) {
            for summary in try await releasesWithSongs(of: group) where !summaries.contains(where: { $0.id == summary.id }) {
                summaries.append(summary)
                try await look(at: summary.id)
                if fits.last?.isSure(for: group) == true { break }
            }
        }

        let fitByID = Dictionary(fits.map { ($0.release.id, $0) }, uniquingKeysWith: { first, _ in first })
        for fit in fits where !summaries.contains(where: { $0.id == fit.release.id }) { summaries.append(Self.summary(of: fit.release)) }
        let rest = Self.ranked(summaries.filter { fitByID[$0.id] == nil }, for: group)
        let own = AlbumTagGrouper.mostCommon(group.tracks.compactMap { $0.year.map(String.init) })
        let best = summaries.compactMap { summary in fitByID[summary.id].map { AlbumTagChoice(summary: summary, fit: $0) } }
            .filter { !($0.fit?.places.isEmpty ?? true) }
            .sorted { Self.order($0, ownYear: Int(own)).lexicographicallyPrecedes(Self.order($1, ownYear: Int(own))) }
        guard !best.isEmpty else { return [] }
        return best + rest.map { AlbumTagChoice(summary: $0, fit: nil) }
    }

    /// The songs of a release that the listener picked.
    public func fit(ofRelease id: String, for group: AlbumTagGroup) async throws -> AlbumTagFit {
        Self.fit(try await client.lookupRelease(mbid: id), to: group)
    }

    /// An answer that says no, such as "there is no such release", is no reason to give up on the album.
    private static func isAnswer(_ error: Error) -> Bool {
        if case SonoKeepError.networkError(let detail) = error { return detail.hasSuffix("HTTP 404") || detail.hasSuffix("HTTP 400") }
        return false
    }

    /// Asks for three songs and counts on which releases they meet.
    private func releasesWithSongs(of group: AlbumTagGroup) async throws -> [MusicBrainzReleaseSummary] {
        let songs = group.tracks.filter { !AlbumTagGrouper.plainTitle(of: $0).isEmpty }
        guard !songs.isEmpty else { return [] }
        let some = Set([0, songs.count / 2, songs.count - 1]).sorted().map { songs[$0] }
        var votes: [String: Int] = [:]
        var found: [String: AutoTagCandidate] = [:]
        for song in some {
            try Task.checkCancellation()
            let answers = try await client.searchRecordings(
                title: AlbumTagGrouper.plainTitle(of: song), artist: song.primaryArtist.isEmpty ? group.artist : song.primaryArtist, limit: 100
            )
            for answer in Dictionary(answers.map { ($0.musicBrainzReleaseID ?? "", $0) }, uniquingKeysWith: { first, _ in first }) where !answer.key.isEmpty {
                votes[answer.key, default: 0] += 1
                found[answer.key] = found[answer.key] ?? answer.value
            }
        }
        let needed = min(2, some.count)
        return found.values.filter { votes[$0.musicBrainzReleaseID ?? ""] ?? 0 >= needed }.sorted { a, b in
            func order(_ candidate: AutoTagCandidate) -> [Double] {
                [-Double(votes[candidate.musicBrainzReleaseID ?? ""] ?? 0),
                 Double(abs((candidate.trackTotal ?? 0) - group.tracks.count)),
                 candidate.isStudioAlbum == true ? 0 : 1, Self.day(candidate.releaseDate)]
            }
            let (x, y) = (order(a), order(b))
            return x != y ? x.lexicographicallyPrecedes(y) : (a.musicBrainzReleaseID ?? "") < (b.musicBrainzReleaseID ?? "")
        }.prefix(Self.releasesLookedAt).map { candidate in
            MusicBrainzReleaseSummary(
                id: candidate.musicBrainzReleaseID ?? "", title: candidate.album ?? "", artists: candidate.albumArtists,
                date: candidate.releaseDate, recordLabel: candidate.recordLabel, catalogNumber: candidate.catalogNumber
            )
        }
    }

    // MARK: - Order

    /// Before their songs are known: the number of songs, then the names, then the year of the tags, then the oldest.
    static func ranked(_ summaries: [MusicBrainzReleaseSummary], for group: AlbumTagGroup) -> [MusicBrainzReleaseSummary] {
        let own = Int(AlbumTagGrouper.mostCommon(group.tracks.compactMap { $0.year.map(String.init) }))
        // Tags often tell how many songs the album has, also when one of them is not there.
        let told = group.tracks.compactMap(\.trackTotal).max().flatMap { $0 > group.tracks.count && $0 < group.tracks.count * 2 ? $0 : nil }
        let keyed = summaries.map { summary -> ([Double], MusicBrainzReleaseSummary) in
            let count = summary.trackCount ?? 0
            let apart = count == 0 ? 3 : min(abs(count - group.tracks.count), told.map { abs(count - $0) } ?? .max)
            let names = nameFit(title: summary.title, artists: summary.artists, group)
            return ([
                // One song more or less weighs as much as a tenth of the name.
                ((1 - names) * 10 + Double(min(apart, 30)) + (count > 0 && count < group.tracks.count ? 2 : 0)).rounded(),
                own != nil && summary.year == own ? 0 : 1, day(summary.date), Double(-summary.score)
            ], summary)
        }
        return keyed.sorted { $0.0 != $1.0 ? $0.0.lexicographicallyPrecedes($1.0) : $0.1.id < $1.1.id }.map(\.1)
    }

    private static func order(_ choice: AlbumTagChoice, ownYear: Int?) -> [Double] {
        [-((choice.fit?.score ?? 0) * 50).rounded(), ownYear != nil && choice.summary.year == ownYear ? 0 : 1, day(choice.summary.date)]
    }

    /// 1959-08-17 as 19590817, and a year alone as 19599999: after the days of the same year.
    private static func day(_ date: String?) -> Double {
        let digits = (date ?? "").filter(\.isNumber).prefix(8)
        return digits.isEmpty ? .infinity : Double(digits + String(repeating: "9", count: 8 - digits.count)) ?? .infinity
    }

    private static func nameFit(title: String, artists: [String], _ group: AlbumTagGroup) -> Double {
        let album = max(
            AutoTagMatcher.normalizedLevenshteinSimilarity(title, group.album),
            0.95 * AutoTagMatcher.normalizedLevenshteinSimilarity(AlbumTagGrouper.withoutAdditions(title), AlbumTagGrouper.withoutAdditions(group.album))
        )
        guard !group.artist.isEmpty else { return album }
        let artist = ([artists.joined(separator: " ")] + artists).map { AutoTagMatcher.normalizedLevenshteinSimilarity($0, group.artist) }.max() ?? 0
        return album * 0.6 + artist * 0.4
    }

    private static func summary(of release: MusicBrainzReleaseDetail) -> MusicBrainzReleaseSummary {
        MusicBrainzReleaseSummary(
            id: release.id, title: release.title, artists: release.albumArtists, artistIDs: release.albumArtistIDs, date: release.date,
            country: release.country, barcode: release.barcode, recordLabel: release.recordLabel, catalogNumber: release.catalogNumber,
            trackCount: release.tracks.count
        )
    }

    // MARK: - Which song is which

    /// Every song gets the place where all songs together fit best: by title, by length, and by disc and number.
    public static func fit(_ release: MusicBrainzReleaseDetail, to group: AlbumTagGroup) -> AlbumTagFit {
        let songs = group.tracks, places = release.tracks
        guard !songs.isEmpty, !places.isEmpty else { return AlbumTagFit(release: release, places: [:], score: 0, missing: places.count, weakest: 0) }
        let titles = songs.map { song -> [Character] in
            let title = AlbumTagGrouper.plainTitle(of: song)
            return AlbumTagGrouper.saysNothing(title) ? [] : letters(title)
        }
        let wanted = places.map { letters($0.title) }
        let bareTitles = songs.map { letters(AlbumTagGrouper.withoutAdditions(AlbumTagGrouper.plainTitle(of: $0))) }
        let bareWanted = places.map { letters(AlbumTagGrouper.withoutAdditions($0.title)) }
        // Numbers that go on over both discs: song 13 is the first one of the second disc.
        let runsOn = release.discTotal > 1 && !songs.contains { (AlbumTagGrouper.disc(of: $0) ?? 1) > 1 }

        let pairs = songs.indices.map { song in
            places.indices.map { place -> Double in
                // "So What (Remastered)" is nearly as good as "So What".
                let names = titles[song].isEmpty ? 0
                    : max(alike(titles[song], wanted[place]), 0.95 * alike(bareTitles[song], bareWanted[place]))
                return pair(songs[song], names: titles[song].isEmpty ? nil : names, with: places[place], countedThrough: runsOn ? place + 1 : nil)
            }
        }
        var found: [UUID: Int] = [:]
        var sum = 0.0, weakest = 1.0
        for (song, place) in bestPairs(pairs) where pairs[song][place] >= 0.45 {
            found[songs[song].id] = place
            // Twelve seconds apart is another take, whatever the title says: somebody has to look at it.
            let worth = isAnotherTake(songs[song], than: places[place]) ? min(pairs[song][place], 0.59) : pairs[song][place]
            sum += worth
            weakest = min(weakest, worth)
        }
        let missing = places.count - found.count
        let score = sum / Double(songs.count) * 0.85 + nameFit(title: release.title, artists: release.albumArtists, group) * 0.15
            - 0.25 * Double(missing) / Double(places.count)
        return AlbumTagFit(release: release, places: found, score: max(0, min(1, score)), missing: missing, weakest: weakest)
    }

    private static func letters(_ title: String) -> [Character] { Array(AutoTagMatcher.normalizeForComparison(title)) }

    private static func alike(_ a: [Character], _ b: [Character]) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        return a == b ? 1 : 1 - Double(AutoTagMatcher.levenshteinDistance(a, b)) / Double(max(a.count, b.count))
    }

    /// 0 to 1. `names` is nil for a song without a title.
    private static func pair(_ song: Track, names: Double?, with place: MusicBrainzReleaseTrack, countedThrough: Int?) -> Double {
        let isSameRecording = song.musicBrainzRecordingID.map { !$0.isEmpty && $0 == place.recordingID } ?? false
        let number = AlbumTagGrouper.number(of: song)
        let disc = AlbumTagGrouper.disc(of: song)
        let position: Double
        if let number {
            if number == place.trackNumber, (disc ?? 1) == place.discNumber || (disc == nil && countedThrough == nil) { position = 1 }
            else if let countedThrough, number == countedThrough { position = 1 }
            else { position = 0 }
        } else {
            position = 0.5
        }
        // A release can have one recording twice. Then the number decides.
        if isSameRecording { return 0.9 + 0.1 * position }
        guard let length = place.durationSeconds, length > 0, song.effectiveDurationSeconds > 0 else { return (names ?? 0) * 0.7 + position * 0.3 }
        let lengths = max(0, min(1, 1 - (abs(length - song.effectiveDurationSeconds) - 2) / 10))
        // "Track 5" is no wrong title but none at all, so the length and the place decide.
        return names.map { $0 * 0.5 + lengths * 0.3 + position * 0.2 } ?? lengths * 0.6 + position * 0.4
    }

    private static func isAnotherTake(_ song: Track, than place: MusicBrainzReleaseTrack) -> Bool {
        if let id = song.musicBrainzRecordingID, !id.isEmpty, id == place.recordingID { return false }
        guard let length = place.durationSeconds, length > 0, song.effectiveDurationSeconds > 0 else { return false }
        return abs(length - song.effectiveDurationSeconds) >= 12
    }

    /// The pairs with the largest sum (the Hungarian method).
    static func bestPairs(_ worth: [[Double]]) -> [(Int, Int)] {
        guard let width = worth.first?.count, width > 0 else { return [] }
        guard worth.count <= width else {
            let turned = (0..<width).map { column in worth.map { $0[column] } }
            return bestPairs(turned).map { ($0.1, $0.0) }
        }
        let rows = worth.count
        var u = [Double](repeating: 0, count: rows + 1), v = [Double](repeating: 0, count: width + 1)
        var rowOf = [Int](repeating: 0, count: width + 1), way = [Int](repeating: 0, count: width + 1)
        for row in 1...rows {
            rowOf[0] = row
            var column = 0
            var least = [Double](repeating: .infinity, count: width + 1)
            var used = [Bool](repeating: false, count: width + 1)
            repeat {
                used[column] = true
                let current = rowOf[column]
                var step = Double.infinity, next = 0
                for j in 1...width where !used[j] {
                    let cost = -worth[current - 1][j - 1] - u[current] - v[j]
                    if cost < least[j] { least[j] = cost; way[j] = column }
                    if least[j] < step { step = least[j]; next = j }
                }
                for j in 0...width {
                    if used[j] { u[rowOf[j]] += step; v[j] -= step } else { least[j] -= step }
                }
                column = next
            } while rowOf[column] != 0
            repeat {
                let before = way[column]
                rowOf[column] = rowOf[before]
                column = before
            } while column != 0
        }
        return (1...width).compactMap { rowOf[$0] == 0 ? nil : (rowOf[$0] - 1, $0 - 1) }
    }
}

/// The changes for one song of an album.
public struct AlbumSongPlan: Sendable, Identifiable, Hashable {
    public var id: UUID { track.id }
    public let track: Track
    /// `nil` for a song that is not on the release. It stays as it is.
    public var changes: AutoTagDiffPlan?
    public var isIncluded: Bool
    public var hasChanges: Bool { isIncluded && changes?.selectedItems.isEmpty == false }
}

/// The old and the new values of every song of an album. Nothing is written before the listener says so.
public struct AlbumTagPlan: Sendable, Hashable {
    public let release: MusicBrainzReleaseDetail
    public var songs: [AlbumSongPlan]

    public init(group: AlbumTagGroup, fit: AlbumTagFit) {
        release = fit.release
        let matcher = AutoTagMatcher()
        let candidates = fit.release.toAutoTagCandidates(baseConfidence: fit.score)
        let ownYear = Int(AlbumTagGrouper.mostCommon(group.tracks.compactMap { $0.year.map(String.init) }))
        // The album keeps the year it has. A song without one gets that year, and not the one of a newer edition.
        let keepsYear = ownYear.map { $0 < fit.release.year ?? 0 } ?? false
            && AutoTagMatcher.normalizeForComparison(group.album) == AutoTagMatcher.normalizeForComparison(fit.release.title)
        // A collection has the years of its songs, and none of them is the year of a song without one.
        let years = group.tracks.compactMap(\.year), isOneYear = years.filter { $0 == ownYear }.count * 2 > years.count
        songs = group.tracks.map { track in
            guard let place = fit.places[track.id], candidates.indices.contains(place) else {
                return AlbumSongPlan(track: track, changes: nil, isIncluded: false)
            }
            var candidate = candidates[place]
            if keepsYear, isOneYear, track.year == nil {
                candidate.year = ownYear
                candidate.releaseDate = nil
            }
            var changes = matcher.buildDiffPlan(for: track, candidate: candidate)
            if keepsYear, track.year != nil {
                changes.setSelected(false, forField: .year)
                changes.setSelected(false, forField: .releaseDate)
            }
            return AlbumSongPlan(track: track, changes: changes, isIncluded: true)
        }
    }

    public var changedSongs: [AlbumSongPlan] { songs.filter(\.hasChanges) }

    /// The fields that get the same value in every song, so they are shown, ticked and corrected once for the album.
    public struct SharedField: Sendable, Identifiable, Hashable {
        public var id: String { "\(field.rawValue)-\(customKey ?? "")" }
        public let field: TagField
        public let customKey: String?
        /// Every value that the songs have now.
        public let oldValues: [String]
        public let newValue: String
        public let isSelected: Bool
        public let songCount: Int
    }

    private static let sharedOrder: [TagField] = [
        .album, .albumArtist, .genre, .year, .releaseDate, .recordLabel, .catalogNumber, .barcode, .trackTotal, .discNumber, .discTotal, .custom
    ]

    public var sharedFields: [SharedField] {
        var found: [String: SharedField] = [:]
        var different: Set<String> = []
        for song in songs {
            for item in song.changes?.items ?? [] where Self.sharedOrder.contains(item.entry.field) {
                let entry = item.entry
                let key = "\(entry.field.rawValue)-\(entry.customKey ?? "")"
                guard let known = found[key] else {
                    found[key] = SharedField(
                        field: entry.field, customKey: entry.customKey, oldValues: [entry.oldValue], newValue: entry.newValue,
                        isSelected: item.isSelected, songCount: 1
                    )
                    continue
                }
                // A tick that is true for some songs only has to be seen at each song.
                if known.newValue != entry.newValue || known.isSelected != item.isSelected { different.insert(key) }
                found[key] = SharedField(
                    field: known.field, customKey: known.customKey,
                    oldValues: known.oldValues.contains(entry.oldValue) ? known.oldValues : known.oldValues + [entry.oldValue],
                    newValue: known.newValue, isSelected: known.isSelected && item.isSelected, songCount: known.songCount + 1
                )
            }
        }
        return found.filter { !different.contains($0.key) }.values.sorted {
            let (a, b) = (Self.sharedOrder.firstIndex(of: $0.field) ?? 0, Self.sharedOrder.firstIndex(of: $1.field) ?? 0)
            return a != b ? a < b : ($0.customKey ?? "") < ($1.customKey ?? "")
        }
    }

    /// Ticks or corrects a field in every song that has it. An emptied field is left alone, never erased.
    public mutating func setShared(_ field: TagField, customKey: String? = nil, selected: Bool? = nil, value: String? = nil) {
        // The songs that had the value of the release already get the corrected one too, or the album falls apart.
        if value != nil, [.album, .albumArtist, .genre, .year, .releaseDate, .recordLabel, .catalogNumber, .barcode, .discTotal].contains(field),
           let known = songs.lazy.compactMap({ $0.changes?.items.first { $0.entry.field == field }?.entry }).first {
            for index in songs.indices where songs[index].changes?.items.contains(where: { $0.entry.field == field }) == false {
                let track = songs[index].track
                songs[index].changes?.items.append(SelectableTagDiffItem(entry: TagDiffEntry(
                    trackID: track.id, trackDisplayTitle: track.displayTitle, filePath: track.filePath, field: field,
                    oldValue: field == .releaseDate ? track.releaseDate ?? "" : known.newValue, newValue: known.newValue
                ), isSelected: false))
            }
        }
        for index in songs.indices { songs[index].set(field, customKey: customKey, selected: selected, value: value) }
    }

    public mutating func set(_ field: TagField, customKey: String? = nil, ofSong id: UUID, selected: Bool? = nil, value: String? = nil) {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return }
        songs[index].set(field, customKey: customKey, selected: selected, value: value)
    }

    public mutating func setIncluded(_ isIncluded: Bool, song id: UUID) {
        guard let index = songs.firstIndex(where: { $0.id == id }), songs[index].changes != nil else { return }
        songs[index].isIncluded = isIncluded
    }

    /// The chosen changes on top of the songs as the library has them now.
    public func applied(to tracks: [Track]) -> [Track] {
        let planned = Dictionary(changedSongs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matcher = AutoTagMatcher()
        return tracks.compactMap { row in
            guard let song = planned[row.id], var changes = song.changes else { return nil }
            if row != song.track {
                // A field that was edited since the search: nobody has seen that value here, so it stays.
                func values(_ track: Track) -> [String: String] {
                    Dictionary(matcher.buildDiffPlan(for: track, candidate: changes.candidate).items.map { ($0.id, $0.entry.oldValue) }, uniquingKeysWith: { first, _ in first })
                }
                let (shown, now) = (values(song.track), values(row))
                // The year and the date are one thing in a file, so an edit of one of them keeps both.
                let isDated = row.year != song.track.year || row.releaseDate != song.track.releaseDate
                changes.items.removeAll { shown[$0.id] != now[$0.id] || isDated && [.year, .releaseDate].contains($0.entry.field) }
            }
            return changes.applySelected(to: row)
        }
    }
}

extension AlbumSongPlan {
    mutating func set(_ field: TagField, customKey: String?, selected: Bool?, value: String?) {
        guard var item = changes?.items.first(where: { $0.entry.field == field && $0.entry.customKey == customKey }),
              let index = changes?.items.firstIndex(where: { $0.id == item.id }) else { return }
        if let value { item.entry.newValue = value }
        item.isSelected = (selected ?? (value != nil || item.isSelected)) && Self.isUsable(item.entry.newValue, for: field)
        changes?.items[index] = item
        // A file keeps only the date, and the year is its beginning. So a corrected year also has to reach the date, and the other way round.
        guard value != nil, item.isSelected, field == .year || field == .releaseDate else { return }
        let year = String(item.entry.newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4))
        guard Self.isUsable(year, for: .year) else { return }
        let other: TagField = field == .year ? .releaseDate : .year
        let own = (other == .year ? track.year.map(String.init) : track.releaseDate) ?? ""
        // "1959" says less than "1959-08-17", which the song or the release may have.
        let whole = [own, other == .releaseDate ? changes?.candidate.releaseDate ?? "" : ""].first { $0.hasPrefix(year) } ?? year
        if let place = changes?.items.firstIndex(where: { $0.entry.field == other }) {
            if changes?.items[place].entry.newValue.hasPrefix(year) == false { changes?.items[place].entry.newValue = whole }
            // The file takes the year from the date, so the library has to have the same one.
            if other == .year { changes?.items[place].isSelected = true }
        } else if !own.hasPrefix(year), other == .year || !own.isEmpty {
            // It was right as long as nobody corrected the other one.
            let entry = TagDiffEntry(
                trackID: track.id, trackDisplayTitle: track.displayTitle, filePath: track.filePath, field: other, oldValue: own, newValue: whole
            )
            changes?.items.append(SelectableTagDiffItem(entry: entry))
        }
    }

    /// Nothing, or a word where a number belongs, would erase the field.
    static func isUsable(_ value: String, for field: TagField) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .year: return Int(text).map { (1000...2999).contains($0) } ?? false
        case .trackNumber, .trackTotal, .discNumber, .discTotal: return Int(text).map { (1...9_999).contains($0) } ?? false
        case .artist, .albumArtist, .genre: return text.contains { $0 != ";" && !$0.isWhitespace }
        default: return !text.isEmpty
        }
    }
}
