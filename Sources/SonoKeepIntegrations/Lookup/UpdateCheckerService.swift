import Foundation

/// Opt-in, user-triggered GitHub Releases update checker for direct-download macOS builds (`#if !MAC_APP_STORE`).
/// Never runs automatically in the background so SonoKeep's zero-network default guarantee stays strictly intact.
public struct ReleaseUpdateCheckResult: Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let isUpdateAvailable: Bool
    public let releaseURL: URL
    public let releaseNotes: String

    public init(
        currentVersion: String,
        latestVersion: String,
        isUpdateAvailable: Bool,
        releaseURL: URL,
        releaseNotes: String
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.isUpdateAvailable = isUpdateAvailable
        self.releaseURL = releaseURL
        self.releaseNotes = releaseNotes
    }
}

public enum UpdateCheckerService {
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/yashashwi-s/sonokeep/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/yashashwi-s/sonokeep/releases")!

    /// Compares semantic version strings (e.g. `"1.1.0"` vs `"1.2.0"` or `"v1.1.1"`).
    /// Returns `true` strictly when `candidate` is newer than `current`.
    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let a = parseVersionComponents(candidate)
        let b = parseVersionComponents(current)
        let maxCount = max(a.count, b.count)
        for i in 0..<maxCount {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    public static func parseReleaseJSON(
        _ data: Data,
        currentVersion: String
    ) throws -> ReleaseUpdateCheckResult {
        struct Payload: Decodable {
            let tag_name: String
            let html_url: String?
            let body: String?
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        let normalizedLatest = decoded.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let url = validatedReleaseURL(decoded.html_url)
        return ReleaseUpdateCheckResult(
            currentVersion: currentVersion,
            latestVersion: normalizedLatest,
            isUpdateAvailable: isNewerVersion(normalizedLatest, than: currentVersion),
            releaseURL: url,
            releaseNotes: decoded.body ?? ""
        )
    }

    static func validatedReleaseURL(_ raw: String?) -> URL {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let components = URLComponents(string: raw),
              let url = components.url,
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.user == nil,
              components.password == nil,
              components.port == nil else {
            return releasesPageURL
        }
        let path = components.path
        let rawPercentPath = components.percentEncodedPath
        let pathSegments = path.split(separator: "/", omittingEmptySubsequences: false)
        let rawSegments = rawPercentPath.split(separator: "/", omittingEmptySubsequences: false)
        guard !pathSegments.contains(".."),
              !rawSegments.contains(".."),
              !rawPercentPath.lowercased().contains("%2e"),
              !path.contains("\\") else {
            return releasesPageURL
        }
        let expectedPrefix = "/yashashwi-s/sonokeep/releases"
        let standardizedPath = url.standardized.path
        let matchesPrefix = (path == expectedPrefix || path.hasPrefix(expectedPrefix + "/"))
            && (standardizedPath == expectedPrefix || standardizedPath.hasPrefix(expectedPrefix + "/"))
        return matchesPrefix ? url : releasesPageURL
    }

    #if !MAC_APP_STORE
    /// Explicitly queries GitHub's latest release endpoint ONLY when triggered by the user clicking "Check for Updates…".
    public static func checkLatestRelease(
        currentVersion: String,
        session: URLSession = .shared
    ) async throws -> ReleaseUpdateCheckResult {
        var req = URLRequest(url: latestReleaseAPIURL)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SonoKeep/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "SonoKeepUpdateChecker",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "GitHub Releases returned HTTP \(http.statusCode)."]
            )
        }
        return try parseReleaseJSON(data, currentVersion: currentVersion)
    }
    #endif

    private static func parseVersionComponents(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            .split(separator: "-").first.map(String.init) ?? ""
        return cleaned.split(separator: ".").map { Int($0) ?? 0 }
    }
}
