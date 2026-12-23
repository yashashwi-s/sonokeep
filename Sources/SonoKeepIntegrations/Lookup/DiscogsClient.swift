import Foundation
import SonoKeepCore

/// Release search hit returned by `api.discogs.com/database/search`.
public struct DiscogsSearchResult: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let title: String
    public let artist: String?
    public let albumTitle: String
    public let year: Int?
    public let country: String?
    public let genres: [String]
    public let styles: [String]
    public let labels: [String]
    public let catalogNumber: String?
    public let barcodes: [String]
    public let coverImageURL: String?
    public let thumbURL: String?
    public let resourceURL: String?

    public init(
        id: Int,
        title: String,
        artist: String? = nil,
        albumTitle: String? = nil,
        year: Int? = nil,
        country: String? = nil,
        genres: [String] = [],
        styles: [String] = [],
        labels: [String] = [],
        catalogNumber: String? = nil,
        barcodes: [String] = [],
        coverImageURL: String? = nil,
        thumbURL: String? = nil,
        resourceURL: String? = nil
    ) {
        self.id = id
        self.title = title
        let split = DiscogsClient.splitSearchTitle(title)
        self.artist = artist ?? split.artist
        self.albumTitle = albumTitle ?? split.album
        self.year = year
        self.country = country
        self.genres = genres
        self.styles = styles
        self.labels = labels
        self.catalogNumber = catalogNumber
        self.barcodes = barcodes
        self.coverImageURL = coverImageURL
        self.thumbURL = thumbURL
        self.resourceURL = resourceURL
    }

    public func toAutoTagCandidate(confidence: Double = 0.70) -> AutoTagCandidate {
        let artistsList = artist.map { [$0] } ?? []
        return AutoTagCandidate(
            sourceName: "Discogs",
            confidence: confidence,
            title: nil,
            artists: artistsList,
            album: albumTitle,
            albumArtists: artistsList,
            genres: Array(Set(genres + styles)).sorted(),
            year: year,
            releaseDate: year.map(String.init),
            recordLabel: labels.first,
            catalogNumber: catalogNumber,
            barcode: barcodes.first,
            discogsReleaseID: String(id),
            coverArtURL: coverImageURL ?? thumbURL
        )
    }
}

/// Individual track inside a detailed Discogs release.
public struct DiscogsTrackItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(position)-\(title)" }
    public let position: String
    public let discNumber: Int?
    public let trackNumber: Int?
    public let title: String
    public let durationSeconds: Double?
    public let artists: [String]

    public init(
        position: String,
        discNumber: Int? = nil,
        trackNumber: Int? = nil,
        title: String,
        durationSeconds: Double? = nil,
        artists: [String] = []
    ) {
        self.position = position
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.title = title
        self.durationSeconds = durationSeconds
        self.artists = artists
    }
}

/// Detailed Discogs release from `api.discogs.com/releases/<id>`.
public struct DiscogsReleaseDetail: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let title: String
    public let artists: [String]
    public let year: Int?
    public let releaseDate: String?
    public let country: String?
    public let genres: [String]
    public let styles: [String]
    public let recordLabel: String?
    public let catalogNumber: String?
    public let barcode: String?
    public let coverImageURL: String?
    public let tracks: [DiscogsTrackItem]

    public init(
        id: Int,
        title: String,
        artists: [String],
        year: Int? = nil,
        releaseDate: String? = nil,
        country: String? = nil,
        genres: [String] = [],
        styles: [String] = [],
        recordLabel: String? = nil,
        catalogNumber: String? = nil,
        barcode: String? = nil,
        coverImageURL: String? = nil,
        tracks: [DiscogsTrackItem] = []
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.year = year ?? HTTPUtilities.parseYear(from: releaseDate)
        self.releaseDate = releaseDate
        self.country = country
        self.genres = genres
        self.styles = styles
        self.recordLabel = recordLabel
        self.catalogNumber = catalogNumber
        self.barcode = barcode
        self.coverImageURL = coverImageURL
        self.tracks = tracks
    }

    public func toAutoTagCandidates(baseConfidence: Double = 0.80) -> [AutoTagCandidate] {
        let totalDiscs = max(1, tracks.compactMap(\.discNumber).max() ?? 1)
        let mergedGenres = genres + styles.filter { !genres.contains($0) }
        return tracks.enumerated().map { index, track in
            let disc = track.discNumber ?? 1
            let tracksOnDisc = tracks.filter { ($0.discNumber ?? 1) == disc }.count
            return AutoTagCandidate(
                sourceName: "Discogs",
                confidence: baseConfidence,
                title: track.title,
                artists: track.artists.isEmpty ? artists : track.artists,
                album: title,
                albumArtists: artists,
                genres: mergedGenres,
                year: year,
                releaseDate: releaseDate,
                trackNumber: track.trackNumber ?? (index + 1),
                trackTotal: tracksOnDisc,
                discNumber: disc,
                discTotal: totalDiscs,
                recordLabel: recordLabel,
                catalogNumber: catalogNumber,
                barcode: barcode,
                discogsReleaseID: String(id),
                coverArtURL: coverImageURL,
                durationSeconds: track.durationSeconds
            )
        }
    }
}

/// Discogs REST API v2 client for searching releases and retrieving full release tracklists.
public actor DiscogsClient {
    public static var defaultUserAgent: String { SonoKeepUserAgent.value }
    public static let authenticatedSpacingSeconds: TimeInterval = 1.05
    public static let unauthenticatedSpacingSeconds: TimeInterval = 2.5

    private let httpClient: any HTTPClientProtocol
    private let userAgent: String
    private var defaultToken: String?
    private let explicitMinInterval: TimeInterval?
    private let nowProvider: @Sendable () -> Date
    private let sleepHandler: @Sendable (TimeInterval) async throws -> Void
    private var nextRequestSlotAt: Date?
    private let baseURL = URL(string: "https://api.discogs.com")!

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        personalToken: String? = nil,
        userAgent: String = SonoKeepUserAgent.value,
        minRequestInterval: TimeInterval? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        sleepHandler: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) {
        self.httpClient = httpClient
        let trimmed = personalToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultToken = (trimmed?.isEmpty == false) ? trimmed : nil
        self.userAgent = userAgent
        self.explicitMinInterval = minRequestInterval.map { max(0, $0) }
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler ?? { seconds in
            guard seconds > 0 else { return }
            let nanos = UInt64(seconds * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
    }

    public func setPersonalToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultToken = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private func effectiveSpacing(token overrideToken: String?) -> TimeInterval {
        if let explicit = explicitMinInterval {
            return explicit
        }
        let hasToken = (overrideToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || (defaultToken?.isEmpty == false)
        return hasToken ? Self.authenticatedSpacingSeconds : Self.unauthenticatedSpacingSeconds
    }

    private func enforceRateLimit(token overrideToken: String?) async throws {
        let spacing = effectiveSpacing(token: overrideToken)
        guard spacing > 0 else { return }
        let now = nowProvider()
        let scheduledAt: Date
        if let nextSlot = nextRequestSlotAt, nextSlot > now {
            scheduledAt = nextSlot
        } else {
            scheduledAt = now
        }
        // Reserve next slot BEFORE suspending to prevent actor-reentrancy bursts
        nextRequestSlotAt = scheduledAt.addingTimeInterval(spacing)

        let delay = scheduledAt.timeIntervalSince(now)
        if delay > 0 {
            try await sleepHandler(delay)
        }
    }

    private func applyRetryAfterIfNeeded(from response: HTTPResponse) {
        guard response.statusCode == 429,
              let retryDelay = HTTPUtilities.parseRetryAfter(response.headerValue(for: "Retry-After"), now: nowProvider()) else {
            return
        }
        let target = nowProvider().addingTimeInterval(retryDelay)
        if let existing = nextRequestSlotAt {
            nextRequestSlotAt = max(existing, target)
        } else {
            nextRequestSlotAt = target
        }
    }

    private func headers(token overrideToken: String?) -> [String: String] {
        var hdrs: [String: String] = [
            "User-Agent": userAgent,
            "Accept": "application/vnd.discogs.v2.discogs+json"
        ]
        let effectiveToken = (overrideToken?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultToken
        if let token = effectiveToken, !token.isEmpty {
            hdrs["Authorization"] = "Discogs token=\(token)"
        }
        return hdrs
    }

    /// Searches Discogs releases (`GET /database/search`).
    public func searchReleases(
        query: String? = nil,
        artist: String? = nil,
        releaseTitle: String? = nil,
        track: String? = nil,
        barcode: String? = nil,
        catalogNumber: String? = nil,
        perPage: Int = 10,
        token: String? = nil
    ) async throws -> [DiscogsSearchResult] {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "type", value: "release"),
            URLQueryItem(name: "per_page", value: String(max(1, min(100, perPage))))
        ]
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            items.append(URLQueryItem(name: "q", value: q))
        }
        if let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            items.append(URLQueryItem(name: "artist", value: artist))
        }
        if let title = releaseTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            items.append(URLQueryItem(name: "release_title", value: title))
        }
        if let track = track?.trimmingCharacters(in: .whitespacesAndNewlines), !track.isEmpty {
            items.append(URLQueryItem(name: "track", value: track))
        }
        if let barcode = barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !barcode.isEmpty {
            items.append(URLQueryItem(name: "barcode", value: barcode))
        }
        if let catno = catalogNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !catno.isEmpty {
            items.append(URLQueryItem(name: "catno", value: catno))
        }
        guard items.count > 2 else { return [] }

        guard let url = HTTPUtilities.url(baseURL.appendingPathComponent("database/search"), query: items) else {
            throw SonoKeepError.invalidQuery("Unable to build Discogs search URL")
        }

        try await enforceRateLimit(token: token)
        let response = try await httpClient.get(url: url, headers: headers(token: token))
        applyRetryAfterIfNeeded(from: response)
        guard response.isSuccess else {
            throw SonoKeepError.networkError("Discogs search failed with HTTP \(response.statusCode)")
        }

        let decoded: DiscogsSearchResponseDTO
        do {
            decoded = try JSONDecoder().decode(DiscogsSearchResponseDTO.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode Discogs search response: \(error.localizedDescription)")
        }

        return decoded.results.map { item in
            let parsedYear = item.year.flatMap { Int($0) }
            return DiscogsSearchResult(
                id: item.id,
                title: item.title,
                year: parsedYear,
                country: item.country,
                genres: item.genre ?? [],
                styles: item.style ?? [],
                labels: item.label ?? [],
                catalogNumber: item.catno,
                barcodes: item.barcode ?? [],
                coverImageURL: item.coverImage,
                thumbURL: item.thumb,
                resourceURL: item.resourceURL
            )
        }
    }

    /// Fetches full release metadata and tracklist (`GET /releases/<id>`).
    public func fetchRelease(id: Int, token: String? = nil) async throws -> DiscogsReleaseDetail {
        let url = baseURL.appendingPathComponent("releases").appendingPathComponent(String(id))
        try await enforceRateLimit(token: token)
        let response = try await httpClient.get(url: url, headers: headers(token: token))
        applyRetryAfterIfNeeded(from: response)
        guard response.isSuccess else {
            throw SonoKeepError.networkError("Discogs release fetch failed with HTTP \(response.statusCode)")
        }

        let decoded: DiscogsReleaseDTO
        do {
            decoded = try JSONDecoder().decode(DiscogsReleaseDTO.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode Discogs release \(id): \(error.localizedDescription)")
        }

        let artists = (decoded.artists ?? []).map { Self.cleanArtistName($0.name) }.filter { !$0.isEmpty }
        let firstLabel = decoded.labels?.first
        let barcode = decoded.identifiers?
            .first(where: { $0.type.lowercased() == "barcode" })?
            .value
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let primaryImage = decoded.images?.first(where: { $0.type?.lowercased() == "primary" }) ?? decoded.images?.first
        let coverURL = primaryImage?.uri ?? decoded.thumb

        var tracks: [DiscogsTrackItem] = []
        var sequentialTrack = 0
        var tracksOnDisc: [Int: Int] = [:]
        for entry in decoded.tracklist ?? [] {
            // Discogs marks section headers with type_ == "heading"
            if let type = entry.type, type.lowercased() == "heading" {
                continue
            }
            sequentialTrack += 1
            var parsedPos = Self.parseTrackPosition(entry.position, fallbackTrack: sequentialTrack)
            let place = tracksOnDisc[parsedPos.disc ?? 1, default: 0] + 1
            tracksOnDisc[parsedPos.disc ?? 1] = place
            // A record begins again at 1 on its second side. As a tag, that would be two songs with one number.
            if entry.position.first?.isLetter == true, !entry.position.uppercased().hasPrefix("CD") { parsedPos.track = place }
            let trackArtists = (entry.artists ?? []).map { Self.cleanArtistName($0.name) }.filter { !$0.isEmpty }
            tracks.append(DiscogsTrackItem(
                position: entry.position,
                discNumber: parsedPos.disc,
                trackNumber: parsedPos.track,
                title: entry.title,
                durationSeconds: Self.parseDuration(entry.duration),
                artists: trackArtists
            ))
        }

        return DiscogsReleaseDetail(
            id: decoded.id,
            title: decoded.title,
            artists: artists,
            year: decoded.year.flatMap { $0 > 0 ? $0 : nil },
            // Discogs writes a day or month it doesn't know as "00"
            releaseDate: decoded.released.map { $0.replacing(#/(-00)+$/#, with: "") },
            country: decoded.country,
            genres: decoded.genres ?? [],
            styles: decoded.styles ?? [],
            recordLabel: firstLabel.map { Self.cleanArtistName($0.name) },
            catalogNumber: firstLabel?.catno,
            barcode: barcode,
            coverImageURL: coverURL,
            tracks: tracks
        )
    }

    /// Searches Discogs and returns candidate track matches (optionally expanding the top releases).
    public func searchTrackCandidates(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        maxReleaseExpansions: Int = 2,
        token: String? = nil
    ) async throws -> [AutoTagCandidate] {
        let searchHits = try await searchReleases(
            artist: artist,
            releaseTitle: album,
            track: title,
            perPage: max(5, maxReleaseExpansions),
            token: token
        )
        guard !searchHits.isEmpty else { return [] }

        var candidates: [AutoTagCandidate] = []
        for hit in searchHits.prefix(max(0, maxReleaseExpansions)) {
            if let detail = try? await fetchRelease(id: hit.id, token: token) {
                candidates.append(contentsOf: detail.toAutoTagCandidates())
            } else {
                candidates.append(hit.toAutoTagCandidate())
            }
        }
        return candidates
    }

    // MARK: - Parsing Helpers

    /// Strips Discogs numeric disambiguation suffixes like `"Pink Floyd (2)"` -> `"Pink Floyd"`.
    public static func cleanArtistName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"\s+\(\d+\)$"#) else {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.stringByReplacingMatches(in: trimmed, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits Discogs `"Artist - Album"` search titles cleanly.
    public static func splitSearchTitle(_ raw: String) -> (artist: String?, album: String) {
        if let range = raw.range(of: " - ") {
            let artist = cleanArtistName(String(raw[..<range.lowerBound]))
            let album = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (artist.isEmpty ? nil : artist, album.isEmpty ? raw : album)
        }
        return (nil, raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Parses Discogs position strings such as `"1"`, `"02"`, `"1-03"`, `"CD2-5"`, `"A1"`, `"B4"`.
    public static func parseTrackPosition(_ position: String, fallbackTrack: Int) -> (disc: Int?, track: Int?) {
        let trimmed = position.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return (1, fallbackTrack) }

        if let direct = Int(trimmed) {
            return (1, direct)
        }

        // Format: "1-03", "2.04", "CD2-5"
        if let regex = try? NSRegularExpression(pattern: #"^(?:CD|DISC)?\s*(\d+)[\-\.\:](\d+)$"#),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
           let r1 = Range(match.range(at: 1), in: trimmed),
           let r2 = Range(match.range(at: 2), in: trimmed),
           let disc = Int(trimmed[r1]),
           let track = Int(trimmed[r2]) {
            return (disc, track)
        }

        // Vinyl side format: "A1", "B2", or "D" for the only song on a side
        if let regex = try? NSRegularExpression(pattern: #"^([A-Z])(\d*)$"#),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
           let sideRange = Range(match.range(at: 1), in: trimmed),
           let numRange = Range(match.range(at: 2), in: trimmed),
           let sideScalar = trimmed[sideRange].unicodeScalars.first {
            let sideIndex = Int(sideScalar.value) - Int(UnicodeScalar("A").value)
            let disc = (sideIndex / 2) + 1
            return (disc, Int(trimmed[numRange]) ?? 1)
        }

        return (1, fallbackTrack)
    }

    /// Parses `"MM:SS"` or `"HH:MM:SS"` Discogs track duration strings into seconds.
    public static func parseDuration(_ raw: String?) -> Double? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let parts = trimmed.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2:
            return parts[0] * 60.0 + parts[1]
        case 3:
            return parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]
        default:
            return nil
        }
    }
}

// MARK: - Discogs JSON DTOs

private struct DiscogsSearchResponseDTO: Decodable {
    let results: [DiscogsSearchItemDTO]
}

private struct DiscogsSearchItemDTO: Decodable {
    let id: Int
    let title: String
    let year: String?
    let country: String?
    let genre: [String]?
    let style: [String]?
    let label: [String]?
    let catno: String?
    let barcode: [String]?
    let coverImage: String?
    let thumb: String?
    let resourceURL: String?

    enum CodingKeys: String, CodingKey {
        case id, title, year, country, genre, style, label, catno, barcode, thumb
        case coverImage = "cover_image"
        case resourceURL = "resource_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        if let strYear = try? c.decode(String.self, forKey: .year) {
            year = strYear
        } else if let intYear = try? c.decode(Int.self, forKey: .year) {
            year = String(intYear)
        } else {
            year = nil
        }
        country = try c.decodeIfPresent(String.self, forKey: .country)
        genre = try c.decodeIfPresent([String].self, forKey: .genre)
        style = try c.decodeIfPresent([String].self, forKey: .style)
        label = try c.decodeIfPresent([String].self, forKey: .label)
        catno = try c.decodeIfPresent(String.self, forKey: .catno)
        barcode = try c.decodeIfPresent([String].self, forKey: .barcode)
        coverImage = try c.decodeIfPresent(String.self, forKey: .coverImage)
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb)
        resourceURL = try c.decodeIfPresent(String.self, forKey: .resourceURL)
    }
}

private struct DiscogsReleaseDTO: Decodable {
    let id: Int
    let title: String
    let artists: [DiscogsArtistDTO]?
    let year: Int?
    let released: String?
    let country: String?
    let genres: [String]?
    let styles: [String]?
    let labels: [DiscogsLabelDTO]?
    let identifiers: [DiscogsIdentifierDTO]?
    let images: [DiscogsImageDTO]?
    let thumb: String?
    let tracklist: [DiscogsTrackDTO]?
}

private struct DiscogsArtistDTO: Decodable {
    let name: String
}

private struct DiscogsLabelDTO: Decodable {
    let name: String
    let catno: String?
}

private struct DiscogsIdentifierDTO: Decodable {
    let type: String
    let value: String
}

private struct DiscogsImageDTO: Decodable {
    let type: String?
    let uri: String?
    let width: Int?
    let height: Int?
}

private struct DiscogsTrackDTO: Decodable {
    let position: String
    let type: String?
    let title: String
    let duration: String?
    let artists: [DiscogsArtistDTO]?

    enum CodingKeys: String, CodingKey {
        case position, title, duration, artists
        case type = "type_"
    }
}
