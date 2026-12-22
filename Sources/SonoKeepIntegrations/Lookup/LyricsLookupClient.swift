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

        var components = URLComponents(url: baseURL.appendingPathComponent("get"), resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems
        guard let url = components.url else {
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

        var components = URLComponents(url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems
        guard let url = components.url else {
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

    /// Convenience lookup for a `Track`: tries `/api/get` first, then falls back to `/api/search` selecting the best candidate.
    public func fetchLyrics(for track: Track) async throws -> LyricsData? {
        let title = track.displayTitle
        let artist = track.primaryArtist.isEmpty ? track.artistDisplay : track.primaryArtist
        let album = track.album.isEmpty ? nil : track.album
        let duration = track.effectiveDurationSeconds > 0 ? track.effectiveDurationSeconds : nil

        if let exact = try await getExactLyrics(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: duration
        ) {
            return exact
        }

        let candidates = try await searchLyrics(
            title: title,
            artist: artist.isEmpty ? nil : artist,
            album: album
        )
        let valid = candidates.filter(\.hasAnyLyrics)
        guard !valid.isEmpty else { return nil }

        let ranked = valid.sorted { lhs, rhs in
            scoreRecord(lhs, title: title, artist: artist, duration: duration) >
            scoreRecord(rhs, title: title, artist: artist, duration: duration)
        }
        guard let best = ranked.first else { return nil }
        let data = best.toLyricsData()
        return data.isEmpty ? nil : data
    }

    private func scoreRecord(
        _ record: LRCLibRecord,
        title: String,
        artist: String,
        duration: Double?
    ) -> Double {
        let titleSim = AutoTagMatcher.normalizedLevenshteinSimilarity(record.trackName, title)
        let artistSim = artist.isEmpty ? 0.5 : AutoTagMatcher.normalizedLevenshteinSimilarity(record.artistName, artist)
        var score = titleSim * 0.5 + artistSim * 0.35
        if record.hasSyncedLyrics {
            score += 0.15
        }
        if let targetDur = duration, let recDur = record.duration, targetDur > 0, recDur > 0 {
            let delta = abs(targetDur - recDur)
            if delta <= 2.0 {
                score += 0.10
            } else if delta > 15.0 {
                score -= min(0.25, (delta - 15.0) / 100.0)
            }
        }
        return score
    }
}
