import Foundation
import SonoKeepCore

/// Typed error returned by `ListenBrainzClient`.
public enum ListenBrainzError: Error, LocalizedError, Sendable, Equatable {
    case missingToken
    case httpError(statusCode: Int, message: String)
    case invalidPayload(String)

    public var isRetryable: Bool {
        switch self {
        case .httpError(let status, _):
            return status == 429 || (500...599).contains(status)
        case .missingToken, .invalidPayload:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            return String(localized: "ListenBrainz user token is missing")
        case .httpError(let status, let message):
            return String(localized: "ListenBrainz HTTP \(String(status)): \(message)")
        case .invalidPayload(let detail):
            return String(localized: "ListenBrainz invalid payload: \(detail)")
        }
    }
}

/// ListenBrainz v1 API client (`https://api.listenbrainz.org/1/submit-listens`).
public actor ListenBrainzClient {
    public static let baseURL = URL(string: "https://api.listenbrainz.org/1")!
    public static let maxImportBatchSize = 1000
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

    /// Validates a ListenBrainz user token via `GET /1/validate-token`.
    public func validateToken(_ token: String) async throws -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ListenBrainzError.missingToken }

        let url = Self.baseURL.appendingPathComponent("validate-token")
        let response = try await httpClient.get(url: url, headers: headers(token: trimmed))
        guard response.isSuccess else {
            throw ListenBrainzError.httpError(
                statusCode: response.statusCode,
                message: String(data: response.data, encoding: .utf8) ?? ""
            )
        }
        let decoded = try JSONDecoder().decode(LBValidateTokenDTO.self, from: response.data)
        return decoded.valid
    }

    /// Submits a `playing_now` notification (omits `listened_at` per ListenBrainz v1 spec).
    public func submitPlayingNow(track: Track, token: String) async throws {
        let trimmed = try validatedToken(token)
        let artist = track.primaryArtist.isEmpty ? track.artistDisplay : track.primaryArtist
        let title = track.displayTitle
        guard !artist.isEmpty, !title.isEmpty else {
            throw ListenBrainzError.invalidPayload(String(localized: "Track must have artist and title for playing_now"))
        }

        let payload = LBSubmitListensPayload(
            listenType: "playing_now",
            payload: [
                LBListenEntry(
                    listenedAt: nil,
                    trackMetadata: LBTrackMetadata(
                        artistName: artist,
                        trackName: title,
                        releaseName: track.album.isEmpty ? nil : track.album,
                        additionalInfo: LBAdditionalInfo(
                            mediaPlayer: "SonoKeep",
                            submissionClient: "SonoKeep",
                            submissionClientVersion: SonoKeepIntegrationsModule.version,
                            durationMs: track.effectiveDurationSeconds > 0 ? Int(clamped: (track.effectiveDurationSeconds * 1000).rounded()) : nil,
                            recordingMBID: Self.validMBID(track.musicBrainzRecordingID),
                            releaseMBID: Self.validMBID(track.musicBrainzReleaseID),
                            artistMBIDs: Self.validMBID(track.musicBrainzArtistID).map { [$0] }
                        )
                    )
                )
            ]
        )
        try await postListens(payload, token: trimmed)
    }

    /// Submits a single completed listen (`listen_type: "single"`).
    public func submitSingle(_ item: ScrobbleQueueItem, token: String) async throws {
        let trimmed = try validatedToken(token)
        let payload = LBSubmitListensPayload(
            listenType: "single",
            payload: [makeListenEntry(from: item)]
        )
        try await postListens(payload, token: trimmed)
    }

    /// Submits a batch of completed listens (`listen_type: "import"`), chunking at 1000 items max.
    public func submitImport(_ items: [ScrobbleQueueItem], token: String) async throws {
        let trimmed = try validatedToken(token)
        guard !items.isEmpty else { return }

        var startIndex = 0
        while startIndex < items.count {
            let endIndex = min(startIndex + Self.maxImportBatchSize, items.count)
            let chunk = items[startIndex..<endIndex].map(makeListenEntry(from:))
            startIndex = endIndex

            let payload = LBSubmitListensPayload(
                listenType: "import",
                payload: chunk
            )
            try await postListens(payload, token: trimmed)
        }
    }

    // MARK: - Helpers

    /// ListenBrainz refuses the whole listen when an ID in the tags is not one, for example two in one field.
    private static func validMBID(_ raw: String?) -> String? {
        raw.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }?.uuidString.lowercased()
    }

    private func validatedToken(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ListenBrainzError.missingToken }
        return trimmed
    }

    private func headers(token: String) -> [String: String] {
        [
            "Authorization": "Token \(token)",
            "User-Agent": userAgent,
            "Accept": "application/json"
        ]
    }

    private func makeListenEntry(from item: ScrobbleQueueItem) -> LBListenEntry {
        LBListenEntry(
            listenedAt: Int(item.playedAt.timeIntervalSince1970),
            trackMetadata: LBTrackMetadata(
                artistName: item.artist,
                trackName: item.title,
                releaseName: item.album?.isEmpty == false ? item.album : nil,
                additionalInfo: LBAdditionalInfo(
                    mediaPlayer: "SonoKeep",
                    submissionClient: "SonoKeep",
                    submissionClientVersion: SonoKeepIntegrationsModule.version,
                    durationMs: item.durationSeconds > 0 ? Int(clamped: (item.durationSeconds * 1000).rounded()) : nil,
                    recordingMBID: Self.validMBID(item.musicBrainzRecordingID),
                    releaseMBID: nil,
                    artistMBIDs: nil
                )
            )
        )
    }

    private func postListens(_ payload: LBSubmitListensPayload, token: String) async throws {
        let url = Self.baseURL.appendingPathComponent("submit-listens")
        let encoder = JSONEncoder()
        let body = try encoder.encode(payload)
        let response = try await httpClient.postJSON(url: url, body: body, headers: headers(token: token))
        guard response.isSuccess else {
            let msg = String(data: response.data, encoding: .utf8) ?? ""
            throw ListenBrainzError.httpError(statusCode: response.statusCode, message: msg)
        }
    }
}

// MARK: - ListenBrainz JSON DTOs

private struct LBValidateTokenDTO: Decodable {
    let valid: Bool
}

private struct LBSubmitListensPayload: Encodable {
    let listenType: String
    let payload: [LBListenEntry]

    enum CodingKeys: String, CodingKey {
        case listenType = "listen_type"
        case payload
    }
}

private struct LBListenEntry: Encodable {
    let listenedAt: Int?
    let trackMetadata: LBTrackMetadata

    enum CodingKeys: String, CodingKey {
        case listenedAt = "listened_at"
        case trackMetadata = "track_metadata"
    }
}

private struct LBTrackMetadata: Encodable {
    let artistName: String
    let trackName: String
    let releaseName: String?
    let additionalInfo: LBAdditionalInfo

    enum CodingKeys: String, CodingKey {
        case artistName = "artist_name"
        case trackName = "track_name"
        case releaseName = "release_name"
        case additionalInfo = "additional_info"
    }
}

private struct LBAdditionalInfo: Encodable {
    let mediaPlayer: String
    let submissionClient: String
    let submissionClientVersion: String
    let durationMs: Int?
    let recordingMBID: String?
    let releaseMBID: String?
    let artistMBIDs: [String]?

    enum CodingKeys: String, CodingKey {
        case mediaPlayer = "media_player"
        case submissionClient = "submission_client"
        case submissionClientVersion = "submission_client_version"
        case durationMs = "duration_ms"
        case recordingMBID = "recording_mbid"
        case releaseMBID = "release_mbid"
        case artistMBIDs = "artist_mbids"
    }
}
