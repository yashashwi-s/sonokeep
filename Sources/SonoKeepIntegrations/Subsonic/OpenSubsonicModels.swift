import CryptoKit
import Foundation
import Security
import SonoKeepCore

/// Salted MD5 authentication helpers implementing the Subsonic 1.13+ / OpenSubsonic 1.16.1 token specification:
/// `t = md5(password + salt)` sent alongside `u`, `s`, `v=1.16.1`, `c=SonoKeep`, `f=json`.
public enum OpenSubsonicAuth {
    public static let apiVersion = "1.16.1"
    public static let defaultClientName = "SonoKeep"

    public static func generateSalt(length: Int = 12) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var bytes = [UInt8](repeating: 0, count: max(6, length))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    public static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func token(password: String, salt: String) -> String {
        md5Hex(password + salt)
    }

    /// Constant-time comparison preventing timing side-channels on token or password verification.
    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= (a[i] ^ b[i])
        }
        return diff == 0
    }

    public static func makeQueryItems(
        username: String,
        password: String,
        salt: String = generateSalt(),
        clientName: String = defaultClientName
    ) -> [URLQueryItem] {
        [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token(password: password, salt: salt)),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: apiVersion),
            URLQueryItem(name: "c", value: clientName),
            URLQueryItem(name: "f", value: "json")
        ]
    }

    /// Validates an incoming OpenSubsonic request's auth query parameters (`t`+`s` token auth, or `p` / `enc:` password).
    public static func verifyRequest(
        query: [String: String],
        expectedUsername: String,
        expectedPassword: String
    ) -> Bool {
        guard !expectedUsername.isEmpty, !expectedPassword.isEmpty else { return false }
        guard let user = query["u"], constantTimeEqual(user, expectedUsername) else { return false }

        if let providedToken = query["t"], let salt = query["s"], !salt.isEmpty {
            let expected = token(password: expectedPassword, salt: salt)
            return constantTimeEqual(providedToken.lowercased(), expected)
        }
        if let providedPass = query["p"] {
            if providedPass.hasPrefix("enc:") {
                let hex = String(providedPass.dropFirst(4))
                guard let decoded = decodeHexUTF8(hex) else { return false }
                return constantTimeEqual(decoded, expectedPassword)
            }
            return constantTimeEqual(providedPass, expectedPassword)
        }
        return false
    }

    private static func decodeHexUTF8(_ hex: String) -> String? {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

/// Configuration for connecting SonoKeep to an external OpenSubsonic server (Navidrome, Jellyfin, Gonic, Airsonic-ng).
public struct OpenSubsonicServerConfig: Codable, Sendable, Hashable {
    public var serverURL: String
    public var username: String
    public var isEnabled: Bool

    public init(serverURL: String = "", username: String = "", isEnabled: Bool = false) {
        self.serverURL = serverURL
        self.username = username
        self.isEnabled = isEnabled
    }
}

public enum OpenSubsonicError: Error, LocalizedError, Sendable, Equatable {
    case noServer
    case invalidURL(String)
    case httpStatus(Int)
    case serverError(code: Int, message: String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noServer: return String(localized: "No server selected.")
        case .invalidURL(let raw): return String(localized: "Invalid OpenSubsonic server URL: \(raw)")
        case .httpStatus(let code): return String(localized: "OpenSubsonic server returned HTTP \(String(code)).")
        case .serverError(let code, let message): return String(localized: "OpenSubsonic error \(String(code)): \(message)")
        case .decodingFailed(let detail): return String(localized: "Could not parse OpenSubsonic response: \(detail)")
        }
    }
}

public struct OpenSubsonicPingResponse: Sendable, Equatable {
    public let status: String
    public let version: String
    public let serverType: String?
    public let serverVersion: String?
    public let isOpenSubsonic: Bool
}

public struct OpenSubsonicArtist: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let albumCount: Int
    public let coverArt: String?
}

public struct OpenSubsonicAlbum: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let artist: String
    public let artistId: String?
    public let year: Int?
    public let genre: String?
    public let songCount: Int
    public let duration: Int
    public let coverArt: String?
}

public struct OpenSubsonicSong: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let album: String
    public let artist: String
    public let track: Int?
    public let discNumber: Int?
    public let year: Int?
    public let genre: String?
    public let duration: Int
    public let bitRate: Int?
    public let bitDepth: Int?
    public let samplingRate: Int?
    public let suffix: String?
    public let contentType: String?
    public let size: Int64?
    public let coverArt: String?
    public let albumId: String?
    public let artistId: String?
    public let userRating: Int?
    public let starred: String?
    public let playCount: Int?

    /// Converts an OpenSubsonic song entry into a SonoKeep `Track` backed by a stream or cached local URL.
    public func toTrack(localOrStreamPath: String) -> Track {
        let ext = suffix ?? URL(fileURLWithPath: localOrStreamPath).pathExtension
        let format = AudioFormat.from(fileExtension: ext)
        let resolvedID = UUID(uuidString: id) ?? UUID()
        let resolvedSize: Int64 = size ?? 0
        let resolvedRate: Int = samplingRate ?? 44_100
        let resolvedDepth: Int = bitDepth ?? (format.isLossless ? 16 : 0)
        let resolvedBitrate: Int = bitRate ?? 0
        let resolvedArtists: [String] = artist.isEmpty ? [] : [artist]
        let resolvedGenres: [String] = (genre?.isEmpty == false) ? [genre!] : []
        let resolvedRating: Int = min(5, max(0, userRating ?? 0)) * 20
        let resolvedPlays: Int = playCount ?? 0

        return Track(
            id: resolvedID,
            filePath: localOrStreamPath,
            fileSize: resolvedSize,
            format: format,
            sampleRate: resolvedRate,
            bitDepth: resolvedDepth,
            bitrateKbps: resolvedBitrate,
            durationSeconds: Double(duration),
            isLossless: format.isLossless,
            title: title,
            artists: resolvedArtists,
            album: album,
            albumArtists: resolvedArtists,
            genres: resolvedGenres,
            trackNumber: track,
            discNumber: discNumber,
            year: year,
            rating: resolvedRating,
            playCount: resolvedPlays,
            isLoved: starred != nil
        )
    }
}

public struct OpenSubsonicPlaylist: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let songCount: Int
    public let duration: Int
    public let comment: String?
}

public struct OpenSubsonicSearchResult: Sendable, Equatable {
    public let artists: [OpenSubsonicArtist]
    public let albums: [OpenSubsonicAlbum]
    public let songs: [OpenSubsonicSong]
}
