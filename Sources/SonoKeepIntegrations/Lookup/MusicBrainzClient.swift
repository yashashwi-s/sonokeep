import Foundation
import SonoKeepCore

/// Summary model returned by MusicBrainz release search.
public struct MusicBrainzReleaseSummary: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let artists: [String]
    public let artistIDs: [String]
    public let date: String?
    public let year: Int?
    public let country: String?
    public let barcode: String?
    public let recordLabel: String?
    public let catalogNumber: String?
    public let trackCount: Int?
    public let score: Int
    public let coverArtURL: String

    public init(
        id: String,
        title: String,
        artists: [String],
        artistIDs: [String] = [],
        date: String? = nil,
        year: Int? = nil,
        country: String? = nil,
        barcode: String? = nil,
        recordLabel: String? = nil,
        catalogNumber: String? = nil,
        trackCount: Int? = nil,
        score: Int = 100
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.artistIDs = artistIDs
        self.date = date
        self.year = year ?? HTTPUtilities.parseYear(from: date)
        self.country = country
        self.barcode = barcode
        self.recordLabel = recordLabel
        self.catalogNumber = catalogNumber
        self.trackCount = trackCount
        self.score = score
        self.coverArtURL = "https://coverartarchive.org/release/\(id)/front-500"
    }
}

/// Individual track inside a detailed MusicBrainz release lookup.
public struct MusicBrainzReleaseTrack: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(discNumber)-\(trackNumber)-\(recordingID)" }
    public let discNumber: Int
    public let discTotal: Int
    public let trackNumber: Int
    public let trackTotalOnDisc: Int
    public let title: String
    public let artists: [String]
    public let artistIDs: [String]
    public let recordingID: String
    public let durationSeconds: Double?
    public let isrc: String?

    public init(
        discNumber: Int,
        discTotal: Int,
        trackNumber: Int,
        trackTotalOnDisc: Int,
        title: String,
        artists: [String],
        artistIDs: [String] = [],
        recordingID: String,
        durationSeconds: Double? = nil,
        isrc: String? = nil
    ) {
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.trackNumber = trackNumber
        self.trackTotalOnDisc = trackTotalOnDisc
        self.title = title
        self.artists = artists
        self.artistIDs = artistIDs
        self.recordingID = recordingID
        self.durationSeconds = durationSeconds
        self.isrc = isrc
    }
}

/// Full tracklist and release metadata from `ws/2/release/<mbid>`.
public struct MusicBrainzReleaseDetail: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let albumArtists: [String]
    public let albumArtistIDs: [String]
    public let date: String?
    public let year: Int?
    public let country: String?
    public let barcode: String?
    public let recordLabel: String?
    public let catalogNumber: String?
    public let genres: [String]
    public let discTotal: Int
    public let tracks: [MusicBrainzReleaseTrack]
    public let coverArtURL: String
    /// Many editions have no picture of their own. The archive then has the one of the album.
    public let albumCoverArtURL: String?

    public init(
        id: String,
        title: String,
        albumArtists: [String],
        albumArtistIDs: [String] = [],
        date: String? = nil,
        year: Int? = nil,
        country: String? = nil,
        barcode: String? = nil,
        recordLabel: String? = nil,
        catalogNumber: String? = nil,
        genres: [String] = [],
        discTotal: Int = 1,
        tracks: [MusicBrainzReleaseTrack] = [],
        albumCoverArtURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.albumArtists = albumArtists
        self.albumArtistIDs = albumArtistIDs
        self.date = date
        self.year = year ?? HTTPUtilities.parseYear(from: date)
        self.country = country
        self.barcode = barcode
        self.recordLabel = recordLabel
        self.catalogNumber = catalogNumber
        self.genres = genres
        self.discTotal = discTotal
        self.tracks = tracks
        self.albumCoverArtURL = albumCoverArtURL
        self.coverArtURL = "https://coverartarchive.org/release/\(id)/front-500"
    }

    /// Converts every track on this release into an `AutoTagCandidate`.
    public func toAutoTagCandidates(baseConfidence: Double = 0.85) -> [AutoTagCandidate] {
        tracks.map { track in
            AutoTagCandidate(
                sourceName: "MusicBrainz",
                confidence: baseConfidence,
                title: track.title,
                artists: track.artists.isEmpty ? albumArtists : track.artists,
                album: title,
                albumArtists: albumArtists,
                genres: genres,
                year: year,
                releaseDate: date,
                trackNumber: track.trackNumber,
                trackTotal: track.trackTotalOnDisc,
                discNumber: track.discNumber,
                discTotal: discTotal,
                recordLabel: recordLabel,
                catalogNumber: catalogNumber,
                barcode: barcode,
                isrc: track.isrc,
                musicBrainzRecordingID: track.recordingID,
                musicBrainzReleaseID: id,
                musicBrainzArtistID: track.artistIDs.first ?? albumArtistIDs.first,
                coverArtURL: coverArtURL,
                durationSeconds: track.durationSeconds
            )
        }
    }
}

/// Rate-limited MusicBrainz v2 & AcoustID v2 client.
///
/// Enforces at least 1.1 seconds between consecutive MusicBrainz API requests,
/// at least 350 ms between consecutive AcoustID API requests (reentrancy-safe slot reservation),
/// and always attaches a compliant `User-Agent` header.
public actor MusicBrainzClient {
    public static var defaultUserAgent: String { SonoKeepUserAgent.value }
    public static let minimumSpacingSeconds: TimeInterval = 1.1
    public static let acoustIDMinimumSpacingSeconds: TimeInterval = 0.35

    private let httpClient: any HTTPClientProtocol
    public let userAgent: String
    private let minRequestInterval: TimeInterval
    private let acoustIDMinRequestInterval: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let sleepHandler: @Sendable (TimeInterval) async throws -> Void
    private var nextMusicBrainzSlotAt: Date?
    private var nextAcoustIDSlotAt: Date?

    private let musicBrainzBaseURL = URL(string: "https://musicbrainz.org/ws/2")!
    private let acoustIDBaseURL = URL(string: "https://api.acoustid.org/v2/lookup")!

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        userAgent: String = SonoKeepUserAgent.value,
        minRequestInterval: TimeInterval = MusicBrainzClient.minimumSpacingSeconds,
        acoustIDMinRequestInterval: TimeInterval = MusicBrainzClient.acoustIDMinimumSpacingSeconds,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        sleepHandler: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) {
        self.httpClient = httpClient
        self.userAgent = userAgent
        self.minRequestInterval = max(0, minRequestInterval)
        self.acoustIDMinRequestInterval = max(0, acoustIDMinRequestInterval)
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler ?? { seconds in
            guard seconds > 0 else { return }
            let nanos = UInt64(seconds * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
    }

    // MARK: - Rate Limiting (Actor-Reentrancy-Safe Slot Reservation)

    private func enforceMusicBrainzRateLimit() async throws {
        guard minRequestInterval > 0 else { return }
        let now = nowProvider()
        let scheduledAt: Date
        if let nextSlot = nextMusicBrainzSlotAt, nextSlot > now {
            scheduledAt = nextSlot
        } else {
            scheduledAt = now
        }
        // Reserve the next slot BEFORE awaiting so concurrent callers serialize cleanly
        nextMusicBrainzSlotAt = scheduledAt.addingTimeInterval(minRequestInterval)

        let delay = scheduledAt.timeIntervalSince(now)
        if delay > 0 {
            try await sleepHandler(delay)
        }
    }

    private func enforceAcoustIDRateLimit() async throws {
        guard acoustIDMinRequestInterval > 0 else { return }
        let now = nowProvider()
        let scheduledAt: Date
        if let nextSlot = nextAcoustIDSlotAt, nextSlot > now {
            scheduledAt = nextSlot
        } else {
            scheduledAt = now
        }
        nextAcoustIDSlotAt = scheduledAt.addingTimeInterval(acoustIDMinRequestInterval)

        let delay = scheduledAt.timeIntervalSince(now)
        if delay > 0 {
            try await sleepHandler(delay)
        }
    }

    /// MusicBrainz answers 503 when it is busy or asked too quickly, and expects the app to try again a little later.
    /// On bad days it does so to four requests of five, so this goes on for about twenty seconds.
    private func musicBrainzResponse(for url: URL) async throws -> HTTPResponse {
        var attempt = 1
        while true {
            try await enforceMusicBrainzRateLimit()
            let response = try await httpClient.get(url: url, headers: musicBrainzHeaders())
            guard response.statusCode == 503, attempt < 10 else { return response }
            let requested = HTTPUtilities.parseRetryAfter(response.headerValue(for: "Retry-After"), now: nowProvider())
            try await sleepHandler(min(15, max(Double((attempt + 2) / 3), requested ?? 0)))
            attempt += 1
        }
    }

    private func musicBrainzHeaders() -> [String: String] {
        [
            "User-Agent": userAgent,
            "Accept": "application/json"
        ]
    }

    // MARK: - Recording Search

    /// Queries `ws/2/recording?query=...&fmt=json` and maps matches into `[AutoTagCandidate]`.
    public func searchRecordings(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        isrc: String? = nil,
        limit: Int = 10
    ) async throws -> [AutoTagCandidate] {
        var terms: [String] = []
        if let isrc = isrc?.trimmingCharacters(in: .whitespacesAndNewlines), !isrc.isEmpty {
            terms.append("isrc:\(Self.escapeLucene(isrc))")
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            terms.append("recording:\"\(Self.escapeLucenePhrase(title))\"")
        }
        if let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            terms.append("artist:\"\(Self.escapeLucenePhrase(artist))\"")
        }
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            terms.append("release:\"\(Self.escapeLucenePhrase(Self.albumToAskFor(album)))\"")
        }
        guard !terms.isEmpty else {
            return []
        }

        let query = terms.joined(separator: " AND ")
        guard let url = HTTPUtilities.url(musicBrainzBaseURL.appendingPathComponent("recording"), query: [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: String(max(1, min(100, limit))))
        ]) else {
            throw SonoKeepError.invalidQuery("Unable to build MusicBrainz recording search URL")
        }

        let response = try await musicBrainzResponse(for: url)
        guard response.isSuccess else {
            throw SonoKeepError.networkError("MusicBrainz recording search failed with HTTP \(response.statusCode)")
        }

        let decoded: MBRecordingSearchResponse
        do {
            decoded = try JSONDecoder().decode(MBRecordingSearchResponse.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode MusicBrainz recording search response: \(error.localizedDescription)")
        }

        var candidates: [AutoTagCandidate] = []
        for rec in decoded.recordings {
            let recArtists = Self.extractArtists(from: rec.artistCredit)
            let recArtistIDs = Self.extractArtistIDs(from: rec.artistCredit)
            let recDuration = rec.length.map { Double($0) / 1000.0 }
            let recScore = min(1.0, max(0.0, Double(rec.score ?? 50) / 100.0))
            let recGenres = Self.extractGenres(genres: rec.genres, tags: rec.tags)
            let recISRC = rec.isrcs?.first

            if let releases = rec.releases, !releases.isEmpty {
                for release in releases {
                    let medium = release.media?.first
                    let trackInfo = medium?.track?.first
                    let trackNum = trackInfo?.position ?? trackInfo?.number.flatMap { Int($0) }
                    let trackTotal = medium?.trackCount ?? release.trackCount
                    let discNum = medium?.position ?? 1
                    // A search only lists the disc with the song on it. The tracks tell whether there are others.
                    let isOnlyDisc = release.trackCount == nil || medium?.trackCount == nil || release.trackCount == medium?.trackCount
                    let discTotal = discNum == 1 && isOnlyDisc ? release.media?.count ?? 1 : nil
                    let releaseArtists = Self.extractArtists(from: release.artistCredit)
                    let labelEntry = release.labelInfo?.first
                    let releaseDate = release.date

                    candidates.append(AutoTagCandidate(
                        sourceName: "MusicBrainz",
                        confidence: recScore,
                        title: trackInfo?.title ?? rec.title,
                        artists: recArtists,
                        album: release.title,
                        albumArtists: releaseArtists.isEmpty ? recArtists : releaseArtists,
                        genres: recGenres,
                        year: HTTPUtilities.parseYear(from: releaseDate),
                        releaseDate: releaseDate,
                        trackNumber: trackNum,
                        trackTotal: trackTotal,
                        discNumber: discNum,
                        discTotal: discTotal,
                        recordLabel: labelEntry?.label?.name,
                        catalogNumber: labelEntry?.catalogNumber,
                        barcode: release.barcode,
                        isrc: recISRC,
                        musicBrainzRecordingID: rec.id,
                        musicBrainzReleaseID: release.id,
                        musicBrainzArtistID: recArtistIDs.first,
                        // Many editions have no picture of their own. The archive then has the one of the album.
                        coverArtURL: release.releaseGroup?.id.map { "https://coverartarchive.org/release-group/\($0)/front-1200" }
                            ?? "https://coverartarchive.org/release/\(release.id)/front-500",
                        durationSeconds: trackInfo?.length.map { Double($0) / 1000.0 } ?? recDuration,
                        isStudioAlbum: release.isStudioAlbum
                    ))
                }
            } else {
                candidates.append(AutoTagCandidate(
                    sourceName: "MusicBrainz",
                    confidence: recScore,
                    title: rec.title,
                    artists: recArtists,
                    genres: recGenres,
                    isrc: recISRC,
                    musicBrainzRecordingID: rec.id,
                    musicBrainzArtistID: recArtistIDs.first,
                    durationSeconds: recDuration
                ))
            }
        }
        return candidates
    }

    // MARK: - Release Search & Tracklist Lookup

    /// Queries `ws/2/release?query=...&fmt=json` for album-level releases.
    public func searchReleases(
        album: String? = nil,
        artist: String? = nil,
        barcode: String? = nil,
        limit: Int = 10
    ) async throws -> [MusicBrainzReleaseSummary] {
        var terms: [String] = []
        if let barcode = barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !barcode.isEmpty {
            terms.append("barcode:\(Self.escapeLucene(barcode))")
        }
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            terms.append("release:\"\(Self.escapeLucenePhrase(Self.albumToAskFor(album)))\"")
        }
        if let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            terms.append("artist:\"\(Self.escapeLucenePhrase(artist))\"")
        }
        guard !terms.isEmpty else { return [] }

        guard let url = HTTPUtilities.url(musicBrainzBaseURL.appendingPathComponent("release"), query: [
            URLQueryItem(name: "query", value: terms.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: String(max(1, min(100, limit))))
        ]) else {
            throw SonoKeepError.invalidQuery("Unable to build MusicBrainz release search URL")
        }

        let response = try await musicBrainzResponse(for: url)
        guard response.isSuccess else {
            throw SonoKeepError.networkError("MusicBrainz release search failed with HTTP \(response.statusCode)")
        }

        let decoded: MBReleaseSearchResponse
        do {
            decoded = try JSONDecoder().decode(MBReleaseSearchResponse.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode MusicBrainz release search response: \(error.localizedDescription)")
        }

        return decoded.releases.map { rel in
            let label = rel.labelInfo?.first
            return MusicBrainzReleaseSummary(
                id: rel.id,
                title: rel.title,
                artists: Self.extractArtists(from: rel.artistCredit),
                artistIDs: Self.extractArtistIDs(from: rel.artistCredit),
                date: rel.date,
                country: rel.country,
                barcode: rel.barcode,
                recordLabel: label?.label?.name,
                catalogNumber: label?.catalogNumber,
                trackCount: rel.trackCount,
                score: rel.score ?? 50
            )
        }
    }

    /// Queries `ws/2/release/<mbid>?inc=recordings+artists+labels+release-groups+genres&fmt=json`.
    public func lookupRelease(mbid: String) async throws -> MusicBrainzReleaseDetail {
        let cleanMBID = mbid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMBID.isEmpty else {
            throw SonoKeepError.invalidQuery("Release MBID cannot be empty")
        }

        var components = URLComponents(
            url: musicBrainzBaseURL.appendingPathComponent("release").appendingPathComponent(cleanMBID),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "inc", value: "recordings+artists+labels+release-groups+genres"),
            URLQueryItem(name: "fmt", value: "json")
        ]
        guard let url = components.url else {
            throw SonoKeepError.invalidQuery("Unable to build MusicBrainz release lookup URL")
        }

        let response = try await musicBrainzResponse(for: url)
        guard response.isSuccess else {
            throw SonoKeepError.networkError("MusicBrainz release lookup failed with HTTP \(response.statusCode)")
        }

        let decoded: MBReleaseLookupResponse
        do {
            decoded = try JSONDecoder().decode(MBReleaseLookupResponse.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode MusicBrainz release detail: \(error.localizedDescription)")
        }

        let albumArtists = Self.extractArtists(from: decoded.artistCredit)
        let albumArtistIDs = Self.extractArtistIDs(from: decoded.artistCredit)
        let label = decoded.labelInfo?.first
        let releaseGenres = Self.extractGenres(
            genres: (decoded.genres ?? []) + (decoded.releaseGroup?.genres ?? []),
            tags: (decoded.tags ?? []) + (decoded.releaseGroup?.tags ?? [])
        )
        let mediaList = decoded.media ?? []
        let discTotal = max(1, mediaList.count)

        var tracks: [MusicBrainzReleaseTrack] = []
        for (mediumIdx, medium) in mediaList.enumerated() {
            let discNum = medium.position ?? (mediumIdx + 1)
            let mediumTracks = medium.tracks ?? medium.track ?? []
            let trackTotal = medium.trackCount ?? mediumTracks.count
            for (trackIdx, item) in mediumTracks.enumerated() {
                let trackNum = item.position ?? item.number.flatMap { Int($0) } ?? (trackIdx + 1)
                let trackArtists = Self.extractArtists(from: item.artistCredit ?? item.recording?.artistCredit)
                let trackArtistIDs = Self.extractArtistIDs(from: item.artistCredit ?? item.recording?.artistCredit)
                let durationMs = item.length ?? item.recording?.length
                tracks.append(MusicBrainzReleaseTrack(
                    discNumber: discNum,
                    discTotal: discTotal,
                    trackNumber: trackNum,
                    trackTotalOnDisc: trackTotal,
                    title: item.title ?? item.recording?.title ?? "",
                    artists: trackArtists.isEmpty ? albumArtists : trackArtists,
                    artistIDs: trackArtistIDs.isEmpty ? albumArtistIDs : trackArtistIDs,
                    recordingID: item.recording?.id ?? item.id ?? "",
                    durationSeconds: durationMs.map { Double($0) / 1000.0 },
                    isrc: item.recording?.isrcs?.first
                ))
            }
        }

        return MusicBrainzReleaseDetail(
            id: decoded.id,
            title: decoded.title,
            albumArtists: albumArtists,
            albumArtistIDs: albumArtistIDs,
            date: decoded.date ?? decoded.releaseGroup?.firstReleaseDate,
            country: decoded.country,
            barcode: decoded.barcode,
            recordLabel: label?.label?.name,
            catalogNumber: label?.catalogNumber,
            genres: releaseGenres,
            discTotal: discTotal,
            tracks: tracks,
            albumCoverArtURL: decoded.releaseGroup?.id.map { "https://coverartarchive.org/release-group/\($0)/front-1200" }
        )
    }

    // MARK: - AcoustID Fingerprint Lookup

    /// Queries `https://api.acoustid.org/v2/lookup` with a Chromaprint fingerprint and duration.
    public func lookupAcoustID(
        fingerprint: String,
        durationSeconds: Int,
        clientAPIKey: String
    ) async throws -> [AutoTagCandidate] {
        let trimmedFP = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = clientAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFP.isEmpty, durationSeconds > 0, !trimmedKey.isEmpty else {
            throw SonoKeepError.invalidQuery(String(localized: "AcoustID lookup requires non-empty fingerprint, positive duration, and API key"))
        }

        let formItems: [(String, String)] = [
            ("client", trimmedKey),
            ("meta", "recordings releasegroups releases tracks compress"),
            ("duration", String(durationSeconds)),
            ("fingerprint", trimmedFP),
            ("format", "json")
        ]
        try await enforceAcoustIDRateLimit()
        let response = try await httpClient.postForm(
            url: acoustIDBaseURL,
            formItems: formItems,
            headers: [
                "User-Agent": userAgent,
                "Accept": "application/json"
            ]
        )
        guard response.isSuccess else {
            throw SonoKeepError.networkError("AcoustID lookup failed with HTTP \(response.statusCode)")
        }

        let decoded: AcoustIDLookupResponse
        do {
            decoded = try JSONDecoder().decode(AcoustIDLookupResponse.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode AcoustID response: \(error.localizedDescription)")
        }

        if decoded.status.lowercased() != "ok" {
            let msg = decoded.error?.message ?? String(localized: "Unknown AcoustID error")
            throw SonoKeepError.networkError(String(localized: "AcoustID error: \(msg)"))
        }

        var candidates: [AutoTagCandidate] = []
        for result in decoded.results ?? [] {
            let score = min(1.0, max(0.0, result.score))
            for recording in result.recordings ?? [] {
                let artists = (recording.artists ?? []).map(\.name)
                let primaryArtistID = recording.artists?.first?.id
                let duration = recording.duration

                if let releaseGroups = recording.releasegroups, !releaseGroups.isEmpty {
                    for rg in releaseGroups {
                        let rgArtists = (rg.artists ?? []).map(\.name)
                        if let releases = rg.releases, !releases.isEmpty {
                            for rel in releases {
                                let medium = rel.mediums?.first
                                let track = medium?.tracks?.first
                                let releaseDate = Self.formatAcoustIDDate(rel.date)
                                candidates.append(AutoTagCandidate(
                                    sourceName: "AcoustID",
                                    confidence: score,
                                    title: track?.title ?? recording.title,
                                    artists: artists.isEmpty ? rgArtists : artists,
                                    album: rel.title ?? rg.title,
                                    albumArtists: rgArtists.isEmpty ? artists : rgArtists,
                                    year: rel.date?.year,
                                    releaseDate: releaseDate,
                                    trackNumber: track?.position,
                                    trackTotal: medium?.trackCount,
                                    discNumber: medium?.position,
                                    discTotal: rel.mediumCount,
                                    musicBrainzRecordingID: recording.id,
                                    musicBrainzReleaseID: rel.id,
                                    musicBrainzArtistID: primaryArtistID,
                                    coverArtURL: "https://coverartarchive.org/release/\(rel.id)/front-500",
                                    durationSeconds: duration
                                ))
                            }
                        } else {
                            candidates.append(AutoTagCandidate(
                                sourceName: "AcoustID",
                                confidence: score,
                                title: recording.title,
                                artists: artists.isEmpty ? rgArtists : artists,
                                album: rg.title,
                                albumArtists: rgArtists.isEmpty ? artists : rgArtists,
                                musicBrainzRecordingID: recording.id,
                                musicBrainzArtistID: primaryArtistID,
                                durationSeconds: duration
                            ))
                        }
                    }
                } else {
                    candidates.append(AutoTagCandidate(
                        sourceName: "AcoustID",
                        confidence: score,
                        title: recording.title,
                        artists: artists,
                        musicBrainzRecordingID: recording.id,
                        musicBrainzArtistID: primaryArtistID,
                        durationSeconds: duration
                    ))
                }
            }
        }
        return candidates
    }

    // MARK: - Helpers

    internal static func escapeLucene(_ value: String) -> String {
        let special: Set<Character> = ["+", "-", "&", "|", "!", "(", ")", "{", "}", "[", "]", "^", "\"", "~", "*", "?", ":", "\\", "/"]
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            if special.contains(ch) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }

    /// "The Wall (CD 2)" is one release called "The Wall" there, and a search for the whole name finds nothing.
    private static func albumToAskFor(_ album: String) -> String {
        AlbumGrouper.stripDiscSuffix(from: album).baseTitle
    }

    internal static func escapeLucenePhrase(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func extractArtists(from credits: [MBArtistCredit]?) -> [String] {
        guard let credits else { return [] }
        return credits.compactMap { credit in
            let name = credit.name ?? credit.artist?.name
            guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
    }

    private static func extractArtistIDs(from credits: [MBArtistCredit]?) -> [String] {
        guard let credits else { return [] }
        return credits.compactMap { $0.artist?.id }
    }

    private static func extractGenres(genres: [MBGenreOrTag]?, tags: [MBGenreOrTag]?) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        let combined = ((genres ?? []) + (tags ?? [])).sorted { ($0.count ?? 0) > ($1.count ?? 0) }
        for item in combined {
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                ordered.append(trimmed.capitalized)
            }
        }
        return Array(ordered.prefix(5))
    }

    private static func formatAcoustIDDate(_ date: AcoustIDPartialDate?) -> String? {
        guard let year = date?.year else { return nil }
        if let month = date?.month {
            if let day = date?.day {
                return String(format: "%04d-%02d-%02d", year, month, day)
            }
            return String(format: "%04d-%02d", year, month)
        }
        return String(format: "%04d", year)
    }
}

// MARK: - MusicBrainz JSON DTOs

private struct MBRecordingSearchResponse: Decodable {
    let recordings: [MBRecordingDTO]
}

private struct MBRecordingDTO: Decodable {
    let id: String
    let score: Int?
    let title: String
    let length: Int?
    let artistCredit: [MBArtistCredit]?
    let releases: [MBRecordingReleaseDTO]?
    let isrcs: [String]?
    let genres: [MBGenreOrTag]?
    let tags: [MBGenreOrTag]?

    enum CodingKeys: String, CodingKey {
        case id, score, title, length, releases, isrcs, genres, tags
        case artistCredit = "artist-credit"
    }
}

private struct MBArtistCredit: Decodable {
    let name: String?
    let joinphrase: String?
    let artist: MBArtistDTO?
}

private struct MBArtistDTO: Decodable {
    let id: String
    let name: String
}

private struct MBGenreOrTag: Decodable {
    let name: String
    let count: Int?
}

private struct MBLabelInfoDTO: Decodable {
    let catalogNumber: String?
    let label: MBLabelDTO?

    enum CodingKeys: String, CodingKey {
        case catalogNumber = "catalog-number"
        case label
    }
}

private struct MBLabelDTO: Decodable {
    let id: String?
    let name: String
}

private struct MBRecordingReleaseDTO: Decodable {
    let id: String
    let title: String
    let date: String?
    let country: String?
    let barcode: String?
    let trackCount: Int?
    let artistCredit: [MBArtistCredit]?
    let labelInfo: [MBLabelInfoDTO]?
    let media: [MBMediumDTO]?
    let status: String?
    let releaseGroup: MBReleaseGroupDTO?

    var isStudioAlbum: Bool? {
        guard let releaseGroup, let kind = releaseGroup.primaryType else { return nil }
        return kind == "Album" && (releaseGroup.secondaryTypes ?? []).isEmpty && (status ?? "Official") == "Official"
    }

    enum CodingKeys: String, CodingKey {
        case id, title, date, country, barcode, media, status
        case trackCount = "track-count"
        case artistCredit = "artist-credit"
        case labelInfo = "label-info"
        case releaseGroup = "release-group"
    }
}

private struct MBMediumDTO: Decodable {
    let position: Int?
    let trackCount: Int?
    let track: [MBTrackDTO]?
    let tracks: [MBTrackDTO]?

    enum CodingKeys: String, CodingKey {
        case position, track, tracks
        case trackCount = "track-count"
    }
}

private struct MBTrackDTO: Decodable {
    let id: String?
    let number: String?
    let position: Int?
    let title: String?
    let length: Int?
    let artistCredit: [MBArtistCredit]?
    let recording: MBInnerRecordingDTO?

    enum CodingKeys: String, CodingKey {
        case id, number, position, title, length, recording
        case artistCredit = "artist-credit"
    }
}

private struct MBInnerRecordingDTO: Decodable {
    let id: String
    let title: String?
    let length: Int?
    let artistCredit: [MBArtistCredit]?
    let isrcs: [String]?

    enum CodingKeys: String, CodingKey {
        case id, title, length, isrcs
        case artistCredit = "artist-credit"
    }
}

private struct MBReleaseSearchResponse: Decodable {
    let releases: [MBReleaseSearchItemDTO]
}

private struct MBReleaseSearchItemDTO: Decodable {
    let id: String
    let score: Int?
    let title: String
    let date: String?
    let country: String?
    let barcode: String?
    let trackCount: Int?
    let artistCredit: [MBArtistCredit]?
    let labelInfo: [MBLabelInfoDTO]?

    enum CodingKeys: String, CodingKey {
        case id, score, title, date, country, barcode
        case trackCount = "track-count"
        case artistCredit = "artist-credit"
        case labelInfo = "label-info"
    }
}

private struct MBReleaseGroupDTO: Decodable {
    let id: String?
    let firstReleaseDate: String?
    let genres: [MBGenreOrTag]?
    let tags: [MBGenreOrTag]?
    let primaryType: String?
    let secondaryTypes: [String]?

    enum CodingKeys: String, CodingKey {
        case id, genres, tags
        case firstReleaseDate = "first-release-date"
        case primaryType = "primary-type"
        case secondaryTypes = "secondary-types"
    }
}

private struct MBReleaseLookupResponse: Decodable {
    let id: String
    let title: String
    let date: String?
    let country: String?
    let barcode: String?
    let artistCredit: [MBArtistCredit]?
    let labelInfo: [MBLabelInfoDTO]?
    let releaseGroup: MBReleaseGroupDTO?
    let genres: [MBGenreOrTag]?
    let tags: [MBGenreOrTag]?
    let media: [MBMediumDTO]?

    enum CodingKeys: String, CodingKey {
        case id, title, date, country, barcode, genres, tags, media
        case artistCredit = "artist-credit"
        case labelInfo = "label-info"
        case releaseGroup = "release-group"
    }
}

// MARK: - AcoustID JSON DTOs

private struct AcoustIDLookupResponse: Decodable {
    let status: String
    let results: [AcoustIDResultDTO]?
    let error: AcoustIDErrorDTO?
}

private struct AcoustIDErrorDTO: Decodable {
    let code: Int?
    let message: String?
}

private struct AcoustIDResultDTO: Decodable {
    let id: String
    let score: Double
    let recordings: [AcoustIDRecordingDTO]?
}

private struct AcoustIDRecordingDTO: Decodable {
    let id: String
    let title: String?
    let duration: Double?
    let artists: [AcoustIDArtistDTO]?
    let releasegroups: [AcoustIDReleaseGroupDTO]?
}

private struct AcoustIDArtistDTO: Decodable {
    let id: String?
    let name: String
}

private struct AcoustIDReleaseGroupDTO: Decodable {
    let id: String?
    let title: String?
    let artists: [AcoustIDArtistDTO]?
    let releases: [AcoustIDReleaseDTO]?
}

private struct AcoustIDReleaseDTO: Decodable {
    let id: String
    let title: String?
    let date: AcoustIDPartialDate?
    let mediumCount: Int?
    let mediums: [AcoustIDMediumDTO]?

    enum CodingKeys: String, CodingKey {
        case id, title, date, mediums
        case mediumCount = "medium_count"
    }
}

private struct AcoustIDPartialDate: Decodable {
    let year: Int?
    let month: Int?
    let day: Int?
}

private struct AcoustIDMediumDTO: Decodable {
    let position: Int?
    let trackCount: Int?
    let tracks: [AcoustIDTrackDTO]?

    enum CodingKeys: String, CodingKey {
        case position, tracks
        case trackCount = "track_count"
    }
}

private struct AcoustIDTrackDTO: Decodable {
    let position: Int?
    let title: String?
}
