import Foundation
import SonoKeepCore

/// A single record returned by LRCLIB (`lrclib.net/api/get` or `/api/search`).
public struct LRCLibRecord: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let trackName: String
    public let artistName: String
    public let albumName: String?
    public let duration: Double?
    public let instrumental: Bool
    public let plainLyrics: String?
    public let syncedLyrics: String?

    public init(
        id: Int,
        trackName: String,
        artistName: String,
        albumName: String? = nil,
        duration: Double? = nil,
        instrumental: Bool = false,
        plainLyrics: String? = nil,
        syncedLyrics: String? = nil
    ) {
        self.id = id
        self.trackName = trackName
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.instrumental = instrumental
        self.plainLyrics = plainLyrics
        self.syncedLyrics = syncedLyrics
    }

    public func toLyricsData() -> LyricsData {
        let trimmedPlain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSynced = syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LyricsData(
            plainText: (trimmedPlain?.isEmpty == false) ? trimmedPlain : nil,
            syncedLRC: (trimmedSynced?.isEmpty == false) ? trimmedSynced : nil,
            language: "eng",
            source: "LRCLIB"
        )
    }

    public var hasSyncedLyrics: Bool {
        !(syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var hasAnyLyrics: Bool {
        hasSyncedLyrics || !(plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

/// Free, keyless lyrics lookup client powered by LRCLIB (`https://lrclib.net`).
public actor LyricsLookupClient {
    public static var defaultUserAgent: String { SonoKeepUserAgent.value }

    private let httpClient: any HTTPClientProtocol
    private let userAgent: String
    private let baseURL = URL(string: "https://lrclib.net/api")!

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        userAgent: String = SonoKeepUserAgent.value
    ) {
        self.httpClient = httpClient
        self.userAgent = userAgent
    }

    private func headers() -> [String: String] {
        [
            "User-Agent": userAgent,
            "Accept": "application/json"
        ]
    }

    /// Queries `GET /api/get` for an exact track match. Returns `nil` if LRCLIB returns 404 or instrumental with no lyrics.
    public func getExactLyrics(
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double? = nil
    ) async throws -> LyricsData? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedArtist.isEmpty else {
            return nil
        }

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: trimmedTitle),
            URLQueryItem(name: "artist_name", value: trimmedArtist)
        ]
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            queryItems.append(URLQueryItem(name: "album_name", value: album))
        }
        if let durationSeconds, durationSeconds > 0 {
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(clamped: durationSeconds.rounded()))))
        }

        guard let url = HTTPUtilities.url(baseURL.appendingPathComponent("get"), query: queryItems) else {
            throw SonoKeepError.invalidQuery("Unable to build LRCLIB /api/get URL")
        }

        let response = try await httpClient.get(url: url, headers: headers())
        if response.statusCode == 404 {
            return nil
        }
        guard response.isSuccess else {
            throw SonoKeepError.networkError("LRCLIB exact lookup failed with HTTP \(response.statusCode)")
        }

        let record: LRCLibRecord
        do {
            record = try JSONDecoder().decode(LRCLibRecord.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode LRCLIB exact response: \(error.localizedDescription)")
        }

        let lyrics = record.toLyricsData()
        return lyrics.isEmpty ? nil : lyrics
    }

    /// Queries `GET /api/search` and returns all matching LRCLIB records.
    public func searchLyrics(
        query: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil
    ) async throws -> [LRCLibRecord] {
        var queryItems: [URLQueryItem] = []
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: q))
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            queryItems.append(URLQueryItem(name: "track_name", value: title))
        }
        if let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            queryItems.append(URLQueryItem(name: "artist_name", value: artist))
        }
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            queryItems.append(URLQueryItem(name: "album_name", value: album))
        }
        guard !queryItems.isEmpty else {
            return []
        }

        guard let url = HTTPUtilities.url(baseURL.appendingPathComponent("search"), query: queryItems) else {
            throw SonoKeepError.invalidQuery("Unable to build LRCLIB /api/search URL")
        }

        let response = try await httpClient.get(url: url, headers: headers())
        if response.statusCode == 404 {
            return []
        }
        guard response.isSuccess else {
            throw SonoKeepError.networkError("LRCLIB search failed with HTTP \(response.statusCode)")
        }

        do {
            return try JSONDecoder().decode([LRCLibRecord].self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode LRCLIB search response: \(error.localizedDescription)")
        }
    }

    /// Lyrics of a song: the exact entry when there is one, or else the best entry that is certainly the same song.
    public func fetchLyrics(for track: Track) async throws -> LyricsData? {
        let title = track.displayTitle
        let artist = AlbumGrouper.withoutGuests(track.primaryArtist)
        let duration = track.effectiveDurationSeconds > 0 ? track.effectiveDurationSeconds : nil

        if let exact = try await getExactLyrics(title: title, artist: artist, album: track.album, durationSeconds: duration) {
            return exact
        }

        // Another edition of the album, a guest or "2011 Remaster" in the title must not hide the song.
        let records = try await searchLyrics(title: Self.songName(title), artist: artist.isEmpty ? nil : artist)
        let matches = records.filter(\.hasAnyLyrics).compactMap { record in
            Self.matchQuality(record, title: title, artist: artist, album: track.album, duration: duration).map { (record, $0) }
        }
        guard let best = matches.max(by: { $0.1 < $1.1 })?.0 else { return nil }
        var lyrics = best.toLyricsData()
        if lyrics.syncedLRC != nil, !Self.hasSameTiming(best, duration) {
            // The lines of another recording would run ahead of this one or behind it
            if lyrics.plainText == nil { lyrics.plainText = lyrics.parsedSyncedLines.map(\.text).joined(separator: "\n") }
            lyrics.syncedLRC = nil
        }
        return lyrics.isEmpty ? nil : lyrics
    }

    private static func hasSameTiming(_ record: LRCLibRecord, _ duration: Double?) -> Bool {
        guard let duration, let other = record.duration, other > 0 else { return true }
        return abs(duration - other) <= 4
    }

    /// Nil when the record is another song. The search also returns songs that only share a word.
    static func matchQuality(_ record: LRCLibRecord, title: String, artist: String, album: String, duration: Double?) -> Double? {
        let titleMatch = AutoTagMatcher.normalizedLevenshteinSimilarity(songName(record.trackName), songName(title))
        guard titleMatch >= 0.8 else { return nil }
        var artistMatch = 0.0
        if artist.isEmpty {
            // Without an artist, only the same name and the same length can tell
            guard titleMatch == 1, duration != nil, record.duration != nil, hasSameTiming(record, duration) else { return nil }
        } else {
            let wanted = " \(AutoTagMatcher.normalizeForComparison(artist)) "
            let found = " \(AutoTagMatcher.normalizeForComparison(record.artistName)) "
            // "Queen" and "Queen & David Bowie"
            let isPart = !wanted.allSatisfy(\.isWhitespace) && !found.allSatisfy(\.isWhitespace) && (found.contains(wanted) || wanted.contains(found))
            artistMatch = isPart ? 1 : AutoTagMatcher.normalizedLevenshteinSimilarity(record.artistName, artist)
            guard artistMatch >= 0.75 else { return nil }
        }
        let sameTiming = hasSameTiming(record, duration)
        return titleMatch + artistMatch
            + (sameTiming ? 0.3 : 0)
            + (sameTiming && record.hasSyncedLyrics ? 0.5 : 0)
            + 0.1 * AutoTagMatcher.normalizedLevenshteinSimilarity(record.albumName ?? "", album)
    }

    /// The name of the song itself, without its guests and without the note which release it is from.
    static func songName(_ title: String) -> String {
        let name = title
            .replacing(#/\s*[\(\[][^\)\]]*\b(feat|ft|featuring|remaster|remastered|mono|stereo|explicit|bonus track|(radio|single|album) (edit|version))\b[^\)\]]*[\)\]]/#.ignoresCase(), with: "")
            .replacing(#/\s+-\s+[^-]*\b(remaster|remastered|mono|stereo|bonus track|(radio|single|album) (edit|version))\b.*$/#.ignoresCase(), with: "")
            .replacing(#/\s+(feat\.|ft\.|featuring)\s.*$/#.ignoresCase(), with: "")
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? title : name
    }
}
