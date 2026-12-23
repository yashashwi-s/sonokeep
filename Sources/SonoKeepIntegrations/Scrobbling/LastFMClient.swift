import CryptoKit
import Foundation
import SonoKeepCore

/// Imported track statistics from a Last.fm user profile (`user.getTopTracks` + `user.getLovedTracks`).
public struct LastFMTrackStat: Codable, Sendable, Hashable {
    public let artist: String
    public let title: String
    public let playCount: Int
    public let isLoved: Bool
    public let mbid: String?

    public init(
        artist: String,
        title: String,
        playCount: Int,
        isLoved: Bool = false,
        mbid: String? = nil
    ) {
        self.artist = artist
        self.title = title
        self.playCount = playCount
        self.isLoved = isLoved
        self.mbid = mbid
    }
}

/// Strategy when merging Last.fm play counts into local tracks.
public enum PlayCountMergeStrategy: String, Codable, CaseIterable, Sendable, Hashable {
    /// Keep `max(localPlayCount, remotePlayCount)`.
    case keepMaximum
    /// Replace local play count with Last.fm's count.
    case replaceWithRemote
    /// Add Last.fm's count to the local play count.
    case addToLocal
}

/// Result of matching a Last.fm play-count stat against a local `Track`.
public struct LastFMPlayCountMatch: Codable, Sendable, Hashable {
    public let trackID: UUID
    public let currentPlayCount: Int
    public let importedPlayCount: Int
    public let mergedPlayCount: Int
    public let isLoved: Bool
    public let matchedStat: LastFMTrackStat

    public init(
        trackID: UUID,
        currentPlayCount: Int,
        importedPlayCount: Int,
        mergedPlayCount: Int,
        isLoved: Bool,
        matchedStat: LastFMTrackStat
    ) {
        self.trackID = trackID
        self.currentPlayCount = currentPlayCount
        self.importedPlayCount = importedPlayCount
        self.mergedPlayCount = mergedPlayCount
        self.isLoved = isLoved
        self.matchedStat = matchedStat
    }
}

/// Summary of a Last.fm `track.scrobble` batch submission.
public struct LastFMScrobbleBatchResult: Codable, Sendable, Hashable {
    public let acceptedCount: Int
    public let ignoredCount: Int
    public let batchCount: Int

    public init(acceptedCount: Int, ignoredCount: Int, batchCount: Int) {
        self.acceptedCount = acceptedCount
        self.ignoredCount = ignoredCount
        self.batchCount = batchCount
    }
}

/// Last.fm desktop authentication session returned by `auth.getSession`.
public struct LastFMSession: Codable, Sendable, Hashable {
    public let username: String
    public let sessionKey: String
    public let isSubscriber: Bool

    public init(username: String, sessionKey: String, isSubscriber: Bool = false) {
        self.username = username
        self.sessionKey = sessionKey
        self.isSubscriber = isSubscriber
    }
}

/// Typed Last.fm API error supporting retry classification.
public enum LastFMError: Error, LocalizedError, Sendable, Equatable {
    case missingCredentials(String)
    case apiError(code: Int, message: String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)

    public var isRetryable: Bool {
        switch self {
        case .apiError(let code, _):
            // 11: Service Offline, 16: Temporary error, 29: Rate limit exceeded
            return code == 11 || code == 16 || code == 29
        case .httpError(let status, _):
            return status == 429 || (500...599).contains(status)
        case .missingCredentials, .invalidResponse:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingCredentials(let detail):
            return String(localized: "Last.fm credentials missing: \(detail)")
        case .apiError(let code, let message):
            return String(localized: "Last.fm API error \(code): \(message)")
        case .httpError(let status, let message):
            return String(localized: "Last.fm HTTP \(String(status)): \(message)")
        case .invalidResponse(let detail):
            return String(localized: "Last.fm invalid response: \(detail)")
        }
    }
}

/// Authentic Last.fm API v2.0 client with MD5 `api_sig` request signing,
/// 50-item batch scrobbling, and user play-count / loved-track import.
public actor LastFMClient {
    public static let endpointURL = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    public static let maxBatchSize = 50
    public static var defaultUserAgent: String { SonoKeepUserAgent.value }

    private let httpClient: any HTTPClientProtocol
    private let userAgent: String

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        userAgent: String = SonoKeepUserAgent.value
    ) {
        self.httpClient = httpClient
        self.userAgent = userAgent
    }

    // MARK: - MD5 API Signature

    /// Computes Last.fm v2.0 MD5 `api_sig`:
    /// excludes `format` and `callback`, sorts remaining parameters alphabetically by key,
    /// concatenates `key + value` pairs, appends `apiSecret`, and hashes UTF-8 bytes with MD5.
    public static func computeAPISignature(parameters: [String: String], apiSecret: String) -> String {
        let excluded: Set<String> = ["format", "callback"]
        let sortedKeys = parameters.keys
            .filter { !excluded.contains($0) }
            .sorted()

        var payload = ""
        for key in sortedKeys {
            if let value = parameters[key] {
                payload.append(key)
                payload.append(value)
            }
        }
        payload.append(apiSecret)

        let digest = Insecure.MD5.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Auth

    /// Exchanges an authorized Last.fm token for a permanent session key (`auth.getSession`).
    public func exchangeAuthToken(
        token: String,
        apiKey: String,
        apiSecret: String
    ) async throws -> LastFMSession {
        guard !token.isEmpty, !apiKey.isEmpty, !apiSecret.isEmpty else {
            throw LastFMError.missingCredentials(String(localized: "token, apiKey, and apiSecret are required"))
        }

        let params: [String: String] = [
            "method": "auth.getSession",
            "token": token,
            "api_key": apiKey
        ]
        let data = try await sendSignedPost(parameters: params, apiSecret: apiSecret)
        let decoded = try decodeJSON(LastFMSessionResponseDTO.self, from: data)
        return LastFMSession(
            username: decoded.session.name,
            sessionKey: decoded.session.key,
            isSubscriber: decoded.session.subscriber == 1
        )
    }

    // MARK: - Now Playing & Scrobbling

    /// Sends `track.updateNowPlaying` for the currently playing track.
    public func updateNowPlaying(
        track: Track,
        apiKey: String,
        apiSecret: String,
        sessionKey: String
    ) async throws {
        try validateWriteCredentials(apiKey: apiKey, apiSecret: apiSecret, sessionKey: sessionKey)

        let artist = track.primaryArtist.isEmpty ? track.artistDisplay : track.primaryArtist
        let title = track.displayTitle
        guard !artist.isEmpty, !title.isEmpty else {
            throw LastFMError.invalidResponse(String(localized: "Track must have both artist and title for Now Playing"))
        }

        var params: [String: String] = [
            "method": "track.updateNowPlaying",
            "artist": artist,
            "track": title,
            "api_key": apiKey,
            "sk": sessionKey
        ]
        if !track.album.isEmpty {
            params["album"] = track.album
        }
        if !track.albumArtistDisplay.isEmpty {
            params["albumArtist"] = track.albumArtistDisplay
        }
        if track.effectiveDurationSeconds > 0 {
            params["duration"] = String(Int(clamped: track.effectiveDurationSeconds.rounded()))
        }
        if let trackNum = track.trackNumber, trackNum > 0 {
            params["trackNumber"] = String(trackNum)
        }
        if let mbid = track.musicBrainzRecordingID, !mbid.isEmpty {
            params["mbid"] = mbid
        }

        _ = try await sendSignedPost(parameters: params, apiSecret: apiSecret)
    }

    /// Submits scrobbles in batches of up to 50 items per `track.scrobble` POST request.
    public func scrobbleBatch(
        _ items: [ScrobbleQueueItem],
        apiKey: String,
        apiSecret: String,
        sessionKey: String
    ) async throws -> LastFMScrobbleBatchResult {
        try validateWriteCredentials(apiKey: apiKey, apiSecret: apiSecret, sessionKey: sessionKey)
        guard !items.isEmpty else {
            return LastFMScrobbleBatchResult(acceptedCount: 0, ignoredCount: 0, batchCount: 0)
        }

        var totalAccepted = 0
        var totalIgnored = 0
        var batches = 0

        var startIndex = 0
        while startIndex < items.count {
            let endIndex = min(startIndex + Self.maxBatchSize, items.count)
            let slice = Array(items[startIndex..<endIndex])
            startIndex = endIndex
            batches += 1

            var params: [String: String] = [
                "method": "track.scrobble",
                "api_key": apiKey,
                "sk": sessionKey
            ]

            for (idx, item) in slice.enumerated() {
                params["artist[\(idx)]"] = item.artist
                params["track[\(idx)]"] = item.title
                params["timestamp[\(idx)]"] = String(Int(item.playedAt.timeIntervalSince1970))
                if let album = item.album, !album.isEmpty {
                    params["album[\(idx)]"] = album
                }
                if let albumArtist = item.albumArtist, !albumArtist.isEmpty {
                    params["albumArtist[\(idx)]"] = albumArtist
                }
                if item.durationSeconds > 0 {
                    params["duration[\(idx)]"] = String(Int(clamped: item.durationSeconds.rounded()))
                }
                if let mbid = item.musicBrainzRecordingID, !mbid.isEmpty {
                    params["mbid[\(idx)]"] = mbid
                }
            }

            let data = try await sendSignedPost(parameters: params, apiSecret: apiSecret)
            let decoded = try decodeJSON(LastFMScrobbleResponseDTO.self, from: data)
            totalAccepted += decoded.scrobbles.attr.accepted
            totalIgnored += decoded.scrobbles.attr.ignored
        }

        return LastFMScrobbleBatchResult(
            acceptedCount: totalAccepted,
            ignoredCount: totalIgnored,
            batchCount: batches
        )
    }

    /// Marks or unmarks a track as loved on Last.fm (`track.love` / `track.unlove`).
    public func setTrackLoved(
        artist: String,
        title: String,
        loved: Bool,
        apiKey: String,
        apiSecret: String,
        sessionKey: String
    ) async throws {
        try validateWriteCredentials(apiKey: apiKey, apiSecret: apiSecret, sessionKey: sessionKey)
        let params: [String: String] = [
            "method": loved ? "track.love" : "track.unlove",
            "artist": artist,
            "track": title,
            "api_key": apiKey,
            "sk": sessionKey
        ]
        _ = try await sendSignedPost(parameters: params, apiSecret: apiSecret)
    }

    // MARK: - Play Count & Loved Track Import

    /// Fetches `user.getTopTracks` and `user.getLovedTracks` pages and combines them into `[LastFMTrackStat]`.
    public func importPlayCounts(
        username: String,
        apiKey: String,
        pageLimit: Int = 5,
        perPage: Int = 200
    ) async throws -> [LastFMTrackStat] {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !trimmedKey.isEmpty else {
            throw LastFMError.missingCredentials(String(localized: "username and apiKey are required for play-count import"))
        }
        let maxPages = max(1, pageLimit)
        let limit = max(1, min(1000, perPage))

        // 1. Collect loved tracks first so we can annotate top tracks accurately
        var lovedKeys = Set<String>()
        var lovedRecords: [String: (artist: String, title: String, mbid: String?)] = [:]

        for page in 1...maxPages {
            let data = try await sendPublicGet(parameters: [
                "method": "user.getLovedTracks",
                "user": trimmedUser,
                "api_key": trimmedKey,
                "limit": String(limit),
                "page": String(page),
                "format": "json"
            ])
            let decoded = try decodeJSON(LastFMLovedTracksResponseDTO.self, from: data)
            let tracks = decoded.lovedtracks.track
            for entry in tracks {
                let key = Self.normalizedMatchKey(artist: entry.artist.name, title: entry.name)
                lovedKeys.insert(key)
                let cleanMBID = entry.mbid.flatMap { $0.isEmpty ? nil : $0 }
                lovedRecords[key] = (entry.artist.name, entry.name, cleanMBID)
            }
            let totalPages = decoded.lovedtracks.attr?.totalPages ?? page
            if tracks.isEmpty || page >= totalPages {
                break
            }
        }

        // 2. Collect top tracks with play counts
        var statsByKey: [String: LastFMTrackStat] = [:]
        var orderedKeys: [String] = []

        for page in 1...maxPages {
            let data = try await sendPublicGet(parameters: [
                "method": "user.getTopTracks",
                "user": trimmedUser,
                "api_key": trimmedKey,
                "limit": String(limit),
                "page": String(page),
                "format": "json"
            ])
            let decoded = try decodeJSON(LastFMTopTracksResponseDTO.self, from: data)
            let tracks = decoded.toptracks.track
            for entry in tracks {
                let key = Self.normalizedMatchKey(artist: entry.artist.name, title: entry.name)
                let isLoved = lovedKeys.contains(key)
                let cleanMBID = entry.mbid.flatMap { $0.isEmpty ? nil : $0 }
                if let existing = statsByKey[key] {
                    statsByKey[key] = LastFMTrackStat(
                        artist: existing.artist,
                        title: existing.title,
                        playCount: max(existing.playCount, entry.playcount),
                        isLoved: existing.isLoved || isLoved,
                        mbid: existing.mbid ?? cleanMBID
                    )
                } else {
                    statsByKey[key] = LastFMTrackStat(
                        artist: entry.artist.name,
                        title: entry.name,
                        playCount: entry.playcount,
                        isLoved: isLoved,
                        mbid: cleanMBID
                    )
                    orderedKeys.append(key)
                }
            }
            let totalPages = decoded.toptracks.attr?.totalPages ?? page
            if tracks.isEmpty || page >= totalPages {
                break
            }
        }

        // 3. Include loved tracks that did not appear within topTracks pages
        for (key, loved) in lovedRecords where statsByKey[key] == nil {
            statsByKey[key] = LastFMTrackStat(
                artist: loved.artist,
                title: loved.title,
                playCount: 0,
                isLoved: true,
                mbid: loved.mbid
            )
            orderedKeys.append(key)
        }

        return orderedKeys.compactMap { statsByKey[$0] }
    }

    /// Matches imported Last.fm play counts and loved flags against local library `Track`s.
    public nonisolated func matchPlayCounts(
        stats: [LastFMTrackStat],
        against tracks: [Track],
        strategy: PlayCountMergeStrategy = .keepMaximum
    ) -> [LastFMPlayCountMatch] {
        var byMBID: [String: LastFMTrackStat] = [:]
        var byNormalizedKey: [String: LastFMTrackStat] = [:]

        for stat in stats {
            if let mbid = stat.mbid?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !mbid.isEmpty {
                if let existing = byMBID[mbid] {
                    byMBID[mbid] = LastFMTrackStat(
                        artist: existing.artist,
                        title: existing.title,
                        playCount: max(existing.playCount, stat.playCount),
                        isLoved: existing.isLoved || stat.isLoved,
                        mbid: existing.mbid
                    )
                } else {
                    byMBID[mbid] = stat
                }
            }
            let key = Self.normalizedMatchKey(artist: stat.artist, title: stat.title)
            if let existing = byNormalizedKey[key] {
                byNormalizedKey[key] = LastFMTrackStat(
                    artist: existing.artist,
                    title: existing.title,
                    playCount: max(existing.playCount, stat.playCount),
                    isLoved: existing.isLoved || stat.isLoved,
                    mbid: existing.mbid ?? stat.mbid
                )
            } else {
                byNormalizedKey[key] = stat
            }
        }

        var matches: [LastFMPlayCountMatch] = []
        for track in tracks {
            var matched: LastFMTrackStat?
            if let recID = track.musicBrainzRecordingID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !recID.isEmpty,
               let mbidHit = byMBID[recID] {
                matched = mbidHit
            }
            if matched == nil {
                let candidateArtists = Set([track.primaryArtist, track.artistDisplay] + track.artists)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                for artist in candidateArtists {
                    let key = Self.normalizedMatchKey(artist: artist, title: track.displayTitle)
                    if let hit = byNormalizedKey[key] {
                        matched = hit
                        break
                    }
                }
            }

            guard let stat = matched else { continue }
            let mergedCount: Int
            switch strategy {
            case .keepMaximum:
                mergedCount = max(track.playCount, stat.playCount)
            case .replaceWithRemote:
                mergedCount = stat.playCount
            case .addToLocal:
                mergedCount = track.playCount + stat.playCount
            }

            matches.append(LastFMPlayCountMatch(
                trackID: track.id,
                currentPlayCount: track.playCount,
                importedPlayCount: stat.playCount,
                mergedPlayCount: mergedCount,
                isLoved: track.isLoved || stat.isLoved,
                matchedStat: stat
            ))
        }
        return matches
    }

    /// Applies matched Last.fm stats to a mutable array of tracks and returns updated tracks.
    public nonisolated func applyMatches(
        _ matches: [LastFMPlayCountMatch],
        to tracks: [Track]
    ) -> [Track] {
        let lookup = Dictionary(matches.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        return tracks.map { track in
            guard let match = lookup[track.id] else { return track }
            var copy = track
            copy.playCount = match.mergedPlayCount
            copy.isLoved = match.isLoved
            return copy
        }
    }

    // MARK: - Internal Transport

    private func validateWriteCredentials(apiKey: String, apiSecret: String, sessionKey: String) throws {
        if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LastFMError.missingCredentials(String(localized: "Last.fm API key is empty"))
        }
        if apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LastFMError.missingCredentials(String(localized: "Last.fm API secret is empty"))
        }
        if sessionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LastFMError.missingCredentials(String(localized: "Last.fm session key is empty"))
        }
    }

    private func sendSignedPost(parameters: [String: String], apiSecret: String) async throws -> Data {
        var signedParams = parameters
        signedParams["api_sig"] = Self.computeAPISignature(parameters: parameters, apiSecret: apiSecret)
        signedParams["format"] = "json"

        let orderedItems = signedParams.keys.sorted().map { ($0, signedParams[$0]!) }
        let response = try await httpClient.postForm(
            url: Self.endpointURL,
            formItems: orderedItems,
            headers: [
                "User-Agent": userAgent,
                "Accept": "application/json"
            ]
        )
        try inspectForErrors(response: response)
        return response.data
    }

    private func sendPublicGet(parameters: [String: String]) async throws -> Data {
        var components = URLComponents(url: Self.endpointURL, resolvingAgainstBaseURL: false)!
        components.queryItems = parameters.keys.sorted().map { URLQueryItem(name: $0, value: parameters[$0]) }
        guard let url = components.url else {
            throw LastFMError.invalidResponse("Failed to construct Last.fm query URL")
        }

        let response = try await httpClient.get(
            url: url,
            headers: [
                "User-Agent": userAgent,
                "Accept": "application/json"
            ]
        )
        try inspectForErrors(response: response)
        return response.data
    }

    private func inspectForErrors(response: HTTPResponse) throws {
        // Last.fm often returns JSON error objects even on HTTP 200 or 400
        if let apiError = try? JSONDecoder().decode(LastFMErrorEnvelopeDTO.self, from: response.data),
           let code = apiError.error {
            throw LastFMError.apiError(code: code, message: apiError.message ?? String(localized: "Unknown Last.fm error"))
        }
        guard response.isSuccess else {
            let bodyText = String(data: response.data, encoding: .utf8) ?? ""
            throw LastFMError.httpError(statusCode: response.statusCode, message: bodyText)
        }
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LastFMError.invalidResponse("Failed to decode \(T.self): \(error.localizedDescription)")
        }
    }

    internal static func normalizedMatchKey(artist: String, title: String) -> String {
        let normArtist = AutoTagMatcher.normalizeForComparison(artist)
        let normTitle = AutoTagMatcher.normalizeForComparison(title)
        return "\(normArtist)|\(normTitle)"
    }
}

// MARK: - Last.fm JSON DTOs

private struct LastFMErrorEnvelopeDTO: Decodable {
    let error: Int?
    let message: String?
}

private struct LastFMSessionResponseDTO: Decodable {
    let session: SessionDTO

    struct SessionDTO: Decodable {
        let name: String
        let key: String
        let subscriber: Int?
    }
}

private struct LastFMScrobbleResponseDTO: Decodable {
    let scrobbles: ScrobblesContainerDTO

    struct ScrobblesContainerDTO: Decodable {
        let attr: AttrDTO

        enum CodingKeys: String, CodingKey {
            case attr = "@attr"
        }
    }

    struct AttrDTO: Decodable {
        let accepted: Int
        let ignored: Int

        enum CodingKeys: String, CodingKey {
            case accepted, ignored
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            accepted = Self.decodeFlexibleInt(container: c, key: .accepted)
            ignored = Self.decodeFlexibleInt(container: c, key: .ignored)
        }

        private static func decodeFlexibleInt(container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Int {
            if let intVal = try? container.decode(Int.self, forKey: key) {
                return intVal
            }
            if let strVal = try? container.decode(String.self, forKey: key), let parsed = Int(strVal) {
                return parsed
            }
            return 0
        }
    }
}

private struct LastFMPageAttrDTO: Decodable {
    let page: Int
    let totalPages: Int

    enum CodingKeys: String, CodingKey {
        case page, totalPages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = Self.decodeInt(c, key: .page, defaultValue: 1)
        totalPages = Self.decodeInt(c, key: .totalPages, defaultValue: 1)
    }

    private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys, defaultValue: Int) -> Int {
        if let v = try? c.decode(Int.self, forKey: key) { return v }
        if let s = try? c.decode(String.self, forKey: key), let v = Int(s) { return v }
        return defaultValue
    }
}

private struct LastFMTopTracksResponseDTO: Decodable {
    let toptracks: TopTracksContainerDTO

    struct TopTracksContainerDTO: Decodable {
        let track: [TopTrackItemDTO]
        let attr: LastFMPageAttrDTO?

        enum CodingKeys: String, CodingKey {
            case track
            case attr = "@attr"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let arr = try? c.decode([TopTrackItemDTO].self, forKey: .track) {
                track = arr
            } else if let single = try? c.decode(TopTrackItemDTO.self, forKey: .track) {
                track = [single]
            } else {
                track = []
            }
            attr = try c.decodeIfPresent(LastFMPageAttrDTO.self, forKey: .attr)
        }
    }

    struct TopTrackItemDTO: Decodable {
        let name: String
        let playcount: Int
        let mbid: String?
        let artist: ArtistNameDTO

        enum CodingKeys: String, CodingKey {
            case name, playcount, mbid, artist
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            if let intCount = try? c.decode(Int.self, forKey: .playcount) {
                playcount = intCount
            } else if let strCount = try? c.decode(String.self, forKey: .playcount), let parsed = Int(strCount) {
                playcount = parsed
            } else {
                playcount = 0
            }
            mbid = try c.decodeIfPresent(String.self, forKey: .mbid)
            artist = try c.decode(ArtistNameDTO.self, forKey: .artist)
        }
    }

    struct ArtistNameDTO: Decodable {
        let name: String
    }
}

private struct LastFMLovedTracksResponseDTO: Decodable {
    let lovedtracks: LovedTracksContainerDTO

    struct LovedTracksContainerDTO: Decodable {
        let track: [LovedTrackItemDTO]
        let attr: LastFMPageAttrDTO?

        enum CodingKeys: String, CodingKey {
            case track
            case attr = "@attr"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let arr = try? c.decode([LovedTrackItemDTO].self, forKey: .track) {
                track = arr
            } else if let single = try? c.decode(LovedTrackItemDTO.self, forKey: .track) {
                track = [single]
            } else {
                track = []
            }
            attr = try c.decodeIfPresent(LastFMPageAttrDTO.self, forKey: .attr)
        }
    }

    struct LovedTrackItemDTO: Decodable {
        let name: String
        let mbid: String?
        let artist: LastFMTopTracksResponseDTO.ArtistNameDTO
    }
}
