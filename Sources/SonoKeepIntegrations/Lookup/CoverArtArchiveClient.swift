import Foundation
import ImageIO
import SonoKeepCore

/// Preferred image resolution when downloading from Cover Art Archive.
public enum CoverArtPreferredSize: String, Codable, CaseIterable, Sendable, Hashable {
    case thumbnail250
    case thumbnail500
    case thumbnail1200
    case full
}

/// Single artwork image entry in a Cover Art Archive release manifest.
public struct CoverArtItem: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: ArtworkKind
    public let types: [String]
    public let isFront: Bool
    public let isBack: Bool
    public let comment: String
    public let fullImageURL: URL
    public let thumbnail250URL: URL?
    public let thumbnail500URL: URL?
    public let thumbnail1200URL: URL?

    public init(
        id: String,
        kind: ArtworkKind,
        types: [String],
        isFront: Bool,
        isBack: Bool,
        comment: String = "",
        fullImageURL: URL,
        thumbnail250URL: URL? = nil,
        thumbnail500URL: URL? = nil,
        thumbnail1200URL: URL? = nil
    ) {
        self.id = id
        self.kind = kind
        self.types = types
        self.isFront = isFront
        self.isBack = isBack
        self.comment = comment
        self.fullImageURL = fullImageURL
        self.thumbnail250URL = thumbnail250URL
        self.thumbnail500URL = thumbnail500URL
        self.thumbnail1200URL = thumbnail1200URL
    }

    public func url(for preferredSize: CoverArtPreferredSize) -> URL {
        switch preferredSize {
        case .thumbnail250:
            return thumbnail250URL ?? thumbnail500URL ?? fullImageURL
        case .thumbnail500:
            return thumbnail500URL ?? thumbnail1200URL ?? fullImageURL
        case .thumbnail1200:
            return thumbnail1200URL ?? fullImageURL
        case .full:
            return fullImageURL
        }
    }
}

/// Parsed Cover Art Archive manifest for a MusicBrainz release.
public struct CoverArtManifest: Codable, Sendable, Hashable {
    public let releaseMBID: String
    public let releaseURL: String?
    public let images: [CoverArtItem]

    public init(releaseMBID: String, releaseURL: String? = nil, images: [CoverArtItem]) {
        self.releaseMBID = releaseMBID
        self.releaseURL = releaseURL
        self.images = images
    }

    public var frontCover: CoverArtItem? {
        images.first(where: { $0.kind == .frontCover || $0.isFront })
    }

    public var backCover: CoverArtItem? {
        images.first(where: { $0.kind == .backCover || $0.isBack })
    }

    public var bookletPages: [CoverArtItem] {
        images.filter { $0.kind == .booklet }
    }

    public var mediaImages: [CoverArtItem] {
        images.filter { $0.kind == .media }
    }

    public func images(of kind: ArtworkKind) -> [CoverArtItem] {
        images.filter { $0.kind == kind }
    }
}

/// Client for Cover Art Archive (`coverartarchive.org/release/<mbid>`).
public actor CoverArtArchiveClient {
    public static var defaultUserAgent: String { SonoKeepUserAgent.value }
    public static let maxImageBytes: Int = 25 * 1024 * 1024

    private let httpClient: any HTTPClientProtocol
    private let userAgent: String
    private let baseURL = URL(string: "https://coverartarchive.org")!

    public init(
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient(),
        userAgent: String = SonoKeepUserAgent.value
    ) {
        self.httpClient = httpClient
        self.userAgent = userAgent
    }

    /// Fetches `https://coverartarchive.org/release/<mbid>` JSON manifest.
    /// Returns an empty manifest if Cover Art Archive responds with HTTP 404 (no artwork uploaded yet).
    public func fetchManifest(releaseMBID: String) async throws -> CoverArtManifest {
        let trimmed = releaseMBID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidReleaseMBID(trimmed) else {
            throw SonoKeepError.invalidQuery("Invalid release MBID: \(trimmed)")
        }

        let url = baseURL.appendingPathComponent("release").appendingPathComponent(trimmed)
        let response = try await httpClient.get(
            url: url,
            headers: [
                "User-Agent": userAgent,
                "Accept": "application/json"
            ]
        )

        if response.statusCode == 404 {
            return CoverArtManifest(releaseMBID: trimmed, releaseURL: nil, images: [])
        }
        guard response.isSuccess else {
            throw SonoKeepError.networkError("Cover Art Archive manifest fetch failed with HTTP \(response.statusCode)")
        }

        let decoded: CAAManifestDTO
        do {
            decoded = try JSONDecoder().decode(CAAManifestDTO.self, from: response.data)
        } catch {
            throw SonoKeepError.networkError("Failed to decode Cover Art Archive manifest: \(error.localizedDescription)")
        }

        let items: [CoverArtItem] = decoded.images.compactMap { entry in
            guard let fullURL = Self.normalizedHTTPSURL(from: entry.image) else { return nil }
            let types = entry.types ?? []
            let isFront = entry.front ?? false
            let isBack = entry.back ?? false
            let kind = Self.classifyKind(types: types, isFront: isFront, isBack: isBack)
            let thumbs = entry.thumbnails
            let thumb250 = Self.normalizedHTTPSURL(from: thumbs?.size250 ?? thumbs?.small)
            let thumb500 = Self.normalizedHTTPSURL(from: thumbs?.size500 ?? thumbs?.large)
            let thumb1200 = Self.normalizedHTTPSURL(from: thumbs?.size1200)

            return CoverArtItem(
                id: entry.id,
                kind: kind,
                types: types,
                isFront: isFront,
                isBack: isBack,
                comment: entry.comment ?? "",
                fullImageURL: fullURL,
                thumbnail250URL: thumb250,
                thumbnail500URL: thumb500,
                thumbnail1200URL: thumb1200
            )
        }

        return CoverArtManifest(
            releaseMBID: trimmed,
            releaseURL: decoded.release,
            images: items
        )
    }

    /// The front cover of a release, or the picture at `otherwise` when the release has none of its own.
    /// `nil` when neither exists.
    public func frontCover(releaseMBID: String?, otherwise fallback: URL?) async throws -> EmbeddedArtwork? {
        if let releaseMBID, !releaseMBID.isEmpty {
            let manifest = try await fetchManifest(releaseMBID: releaseMBID)
            if let front = manifest.frontCover ?? manifest.images.first {
                return try await downloadImage(from: front, preferredSize: .thumbnail1200)
            }
        }
        guard let fallback else { return nil }
        do {
            return try await downloadImage(url: fallback, kind: .frontCover)
        } catch SonoKeepError.networkError(let detail) where detail.hasSuffix("HTTP 404") {
            return nil
        }
    }

    /// Downloads artwork bytes for a `CoverArtItem` and returns an `EmbeddedArtwork` with detected MIME type & pixel dimensions.
    public func downloadImage(
        from item: CoverArtItem,
        preferredSize: CoverArtPreferredSize = .full
    ) async throws -> EmbeddedArtwork {
        let targetURL = item.url(for: preferredSize)
        return try await downloadImage(url: targetURL, kind: item.kind, description: item.comment)
    }

    /// Downloads artwork from any direct image URL into `EmbeddedArtwork`.
    public func downloadImage(
        url: URL,
        kind: ArtworkKind = .frontCover,
        description: String = ""
    ) async throws -> EmbeddedArtwork {
        let response = try await httpClient.get(
            url: url,
            headers: [
                "User-Agent": userAgent,
                "Accept": "image/*"
            ]
        )
        guard response.isSuccess else {
            throw SonoKeepError.networkError("Artwork download failed with HTTP \(response.statusCode)")
        }
        if let lengthHeader = response.headerValue(for: "Content-Length"),
           let declaredBytes = Int(lengthHeader.trimmingCharacters(in: .whitespacesAndNewlines)),
           declaredBytes > Self.maxImageBytes {
            throw SonoKeepError.networkError(String(localized: "Artwork exceeds maximum allowed size of 25 MiB (\(declaredBytes) bytes)"))
        }
        guard response.data.count <= Self.maxImageBytes else {
            throw SonoKeepError.networkError(String(localized: "Artwork exceeds maximum allowed size of 25 MiB (\(response.data.count) bytes)"))
        }
        guard !response.data.isEmpty else {
            throw SonoKeepError.networkError(String(localized: "Artwork download returned empty image data"))
        }

        let mime = Self.detectMimeType(data: response.data, contentTypeHeader: response.headerValue(for: "Content-Type"))
        let dimensions = Self.extractImageDimensions(from: response.data)
        // A web page about a problem can come with "OK" as well. It must not end up as the cover in a song.
        guard dimensions.width > 0, dimensions.height > 0 else {
            throw SonoKeepError.networkError("Failed to decode the artwork as a picture")
        }

        return EmbeddedArtwork(
            kind: kind,
            mimeType: mime,
            description: description,
            width: dimensions.width,
            height: dimensions.height,
            data: response.data
        )
    }

    // MARK: - Classification & Image Inspection

    public static func classifyKind(types: [String], isFront: Bool, isBack: Bool) -> ArtworkKind {
        let lowered = Set(types.map { $0.lowercased() })
        if isFront || lowered.contains("front") {
            return .frontCover
        }
        if isBack || lowered.contains("back") {
            return .backCover
        }
        if lowered.contains("booklet") || lowered.contains("liner") || lowered.contains("tray") || lowered.contains("spine") {
            return .booklet
        }
        if lowered.contains("medium") || lowered.contains("obi") || lowered.contains("matrix/runout") {
            return .media
        }
        return .other
    }

    public static func isValidReleaseMBID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 36, UUID(uuidString: trimmed) != nil else {
            return false
        }
        for (idx, scalar) in trimmed.unicodeScalars.enumerated() {
            if idx == 8 || idx == 13 || idx == 18 || idx == 23 {
                guard scalar == "-" else { return false }
            } else {
                let isHex = (scalar.value >= 0x30 && scalar.value <= 0x39)
                    || (scalar.value >= 0x41 && scalar.value <= 0x46)
                    || (scalar.value >= 0x61 && scalar.value <= 0x66)
                guard isHex else { return false }
            }
        }
        return true
    }

    internal static func normalizedHTTPSURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if scheme == "https" {
            components.scheme = "https"
            return components.url
        }
        if scheme == "http" {
            let isUpgradeableHost = host == "coverartarchive.org"
                || host == "archive.org"
                || (host.hasSuffix(".archive.org") && !host.hasPrefix("."))
            guard isUpgradeableHost else { return nil }
            components.scheme = "https"
            return components.url
        }
        return nil
    }

    private static let allowedRasterMimeTypes: Set<String> = [
        "image/jpeg",
        "image/png",
        "image/gif",
        "image/webp",
        "image/bmp",
        "image/tiff",
        "image/heic",
        "image/avif"
    ]

    public static func detectMimeType(data: Data, contentTypeHeader: String? = nil) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        if bytes.count >= 6, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 {
            return "image/gif"
        }
        if let header = contentTypeHeader?.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           allowedRasterMimeTypes.contains(header) {
            return header
        }
        return "image/jpeg"
    }

    public static func extractImageDimensions(from data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (width, height)
    }
}

// MARK: - Cover Art Archive JSON DTOs

private struct CAAManifestDTO: Decodable {
    let release: String?
    let images: [CAAImageDTO]
}

private struct CAAImageDTO: Decodable {
    let id: String
    let types: [String]?
    let front: Bool?
    let back: Bool?
    let comment: String?
    let image: String
    let thumbnails: CAAThumbnailsDTO?

    enum CodingKeys: String, CodingKey {
        case id, types, front, back, comment, image, thumbnails
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let strID = try? c.decode(String.self, forKey: .id) {
            id = strID
        } else if let intID = try? c.decode(Int64.self, forKey: .id) {
            id = String(intID)
        } else {
            id = UUID().uuidString
        }
        types = try c.decodeIfPresent([String].self, forKey: .types)
        front = try c.decodeIfPresent(Bool.self, forKey: .front)
        back = try c.decodeIfPresent(Bool.self, forKey: .back)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
        image = try c.decode(String.self, forKey: .image)
        thumbnails = try c.decodeIfPresent(CAAThumbnailsDTO.self, forKey: .thumbnails)
    }
}

private struct CAAThumbnailsDTO: Decodable {
    let size250: String?
    let size500: String?
    let size1200: String?
    let small: String?
    let large: String?

    enum CodingKeys: String, CodingKey {
        case size250 = "250"
        case size500 = "500"
        case size1200 = "1200"
        case small
        case large
    }
}
