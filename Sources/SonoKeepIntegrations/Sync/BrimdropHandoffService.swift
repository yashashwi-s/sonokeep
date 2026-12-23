#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Abstraction over `NSWorkspace` so Brimdrop app discovery and handoff launching can be unit-tested cleanly.
public protocol BrimdropWorkspaceProviding: Sendable {
    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL?
    func urlForApplication(toOpen url: URL) -> URL?
    @MainActor func open(_ url: URL) -> Bool
    @MainActor func revealInFinder(_ urls: [URL])
}

/// Production `NSWorkspace` implementation for macOS Brimdrop discovery and handoff.
public struct SystemBrimdropWorkspace: BrimdropWorkspaceProviding {
    public init() {}

    public func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    public func urlForApplication(toOpen url: URL) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: url)
    }

    @MainActor
    public func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    @MainActor
    public func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

/// Transfer manifest written inside a staged Brimdrop album folder (`brimdrop-manifest.json`).
public struct BrimdropTransferManifest: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = 1

    public struct TrackEntry: Codable, Sendable, Hashable {
        public let trackID: UUID
        public let title: String
        public let artist: String
        public let trackNumber: Int?
        public let discNumber: Int?
        public let durationSeconds: Double
        public let relativePath: String
        public let fileSize: Int64
        public let sha256: String

        public init(
            trackID: UUID,
            title: String,
            artist: String,
            trackNumber: Int?,
            discNumber: Int?,
            durationSeconds: Double,
            relativePath: String,
            fileSize: Int64,
            sha256: String
        ) {
            self.trackID = trackID
            self.title = title
            self.artist = artist
            self.trackNumber = trackNumber
            self.discNumber = discNumber
            self.durationSeconds = durationSeconds
            self.relativePath = relativePath
            self.fileSize = fileSize
            self.sha256 = sha256
        }
    }

    public let schemaVersion: Int
    public let createdAt: Date
    public let sourceApp: String
    public let albumTitle: String
    public let albumArtist: String
    public let year: Int?
    public let playlistRelativePath: String
    public let artworkRelativePath: String?
    public let artworkSHA256: String?
    public let totalBytes: Int64
    public let tracks: [TrackEntry]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        createdAt: Date = Date(),
        sourceApp: String = "SonoKeep",
        albumTitle: String,
        albumArtist: String,
        year: Int?,
        playlistRelativePath: String,
        artworkRelativePath: String?,
        artworkSHA256: String?,
        totalBytes: Int64,
        tracks: [TrackEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.sourceApp = sourceApp
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.year = year
        self.playlistRelativePath = playlistRelativePath
        self.artworkRelativePath = artworkRelativePath
        self.artworkSHA256 = artworkSHA256
        self.totalBytes = totalBytes
        self.tracks = tracks
    }
}

/// Represents a fully staged album package ready for Brimdrop or macOS fallback sharing.
public struct BrimdropAlbumPackage: Codable, Sendable, Hashable {
    public let albumTitle: String
    public let albumArtist: String
    public let stagingDirectoryURL: URL
    public let manifestURL: URL
    public let playlistURL: URL
    public let artworkURL: URL?
    public let audioFileURLs: [URL]
    public let manifest: BrimdropTransferManifest
    public let handoffURL: URL

    /// Ordered file URLs suitable for macOS Share Sheet (`NSSharingServicePicker` / `ShareLink`).
    public var shareableFileURLs: [URL] {
        var urls: [URL] = audioFileURLs
        if let artworkURL {
            urls.append(artworkURL)
        }
        urls.append(playlistURL)
        return urls
    }

    public init(
        albumTitle: String,
        albumArtist: String,
        stagingDirectoryURL: URL,
        manifestURL: URL,
        playlistURL: URL,
        artworkURL: URL?,
        audioFileURLs: [URL],
        manifest: BrimdropTransferManifest,
        handoffURL: URL
    ) {
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.stagingDirectoryURL = stagingDirectoryURL
        self.manifestURL = manifestURL
        self.playlistURL = playlistURL
        self.artworkURL = artworkURL
        self.audioFileURLs = audioFileURLs
        self.manifest = manifest
        self.handoffURL = handoffURL
    }
}

/// Detection state for a locally installed Brimdrop Mac companion app.
public struct BrimdropAvailability: Sendable, Hashable {
    public let isInstalled: Bool
    public let applicationURL: URL?
    public let supportsURLScheme: Bool
    public let webFallbackURL: URL

    public init(
        isInstalled: Bool,
        applicationURL: URL?,
        supportsURLScheme: Bool,
        webFallbackURL: URL = BrimdropHandoffService.webFallbackURL
    ) {
        self.isInstalled = isInstalled
        self.applicationURL = applicationURL
        self.supportsURLScheme = supportsURLScheme
        self.webFallbackURL = webFallbackURL
    }
}

/// Resolved delivery action for handing off a staged album to Android.
public enum BrimdropDeliveryAction: Sendable, Hashable {
    /// Local Brimdrop app is installed and can receive `brimdrop://` handoff directly.
    case brimdropApp(applicationURL: URL?, handoffURL: URL)
    /// Brimdrop is not installed locally; present macOS Share Sheet for staged files.
    case macOSShareSheet(items: [URL])
    /// Brimdrop is not installed locally; reveal the staged album folder in Finder.
    case finderReveal(directoryURL: URL, items: [URL])
    /// Brimdrop is not installed locally; open the Brimdrop web app (`https://brimdrop.vercel.app`) alongside Finder reveal.
    case webAppFallback(webURL: URL, stagingDirectoryURL: URL)
}

/// Preferred fallback behavior when the local Brimdrop macOS app is not installed.
public enum BrimdropFallbackPreference: String, Codable, CaseIterable, Sendable, Hashable {
    case webAppAndFinder
    case macOSShareSheet
    case finderRevealOnly
}

/// Packages selected albums (audio files + embedded/folder artwork + `.m3u8` playlist + manifest)
/// for sending to Android via Brimdrop, with clean fallbacks when Brimdrop isn't installed locally.
public final class BrimdropHandoffService: Sendable {
    public static let urlScheme = "brimdrop"
    public static let webFallbackURL = URL(string: "https://brimdrop.vercel.app")!
    public static let knownBundleIdentifiers: [String] = [
        "com.brimdrop.mac",
        "app.brimdrop.mac",
        "dev.brimdrop.Brimdrop",
        "com.brimdrop.Brimdrop"
    ]

    private let workspace: BrimdropWorkspaceProviding
    private let stagingRootURL: URL

    public init(
        workspace: BrimdropWorkspaceProviding = SystemBrimdropWorkspace(),
        stagingRootURL: URL? = nil
    ) {
        self.workspace = workspace
        if let stagingRootURL {
            self.stagingRootURL = stagingRootURL.standardizedFileURL
        } else {
            self.stagingRootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("SonoKeep-Brimdrop", isDirectory: true)
                .standardizedFileURL
        }
    }

    // MARK: - Brimdrop App Availability

    /// Checks whether the Brimdrop macOS app or `brimdrop://` URL scheme handler is installed locally.
    public func checkAvailability() -> BrimdropAvailability {
        for bundleID in Self.knownBundleIdentifiers {
            if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                let schemeSupported = workspace.urlForApplication(toOpen: URL(string: "\(Self.urlScheme)://send")!) != nil
                return BrimdropAvailability(
                    isInstalled: true,
                    applicationURL: appURL,
                    supportsURLScheme: schemeSupported
                )
            }
        }

        if let schemeProbe = URL(string: "\(Self.urlScheme)://send"),
           let appURL = workspace.urlForApplication(toOpen: schemeProbe) {
            return BrimdropAvailability(
                isInstalled: true,
                applicationURL: appURL,
                supportsURLScheme: true
            )
        }

        return BrimdropAvailability(
            isInstalled: false,
            applicationURL: nil,
            supportsURLScheme: false
        )
    }

    // MARK: - Album Staging & Packaging

    /// Packages an album's tracks, artwork (folder cover or extracted embedded cover), `.m3u8` playlist,
    /// and JSON transfer manifest into a clean staging folder.
    public func stageAlbum(
        tracks: [Track],
        albumTitleOverride: String? = nil,
        albumArtistOverride: String? = nil,
        customStagingDirectory: URL? = nil
    ) throws -> BrimdropAlbumPackage {
        let validTracks = tracks.filter { !$0.filePath.isEmpty }
        guard !validTracks.isEmpty else {
            throw SonoKeepError.invalidExpression(String(localized: "Cannot stage an empty album for Brimdrop handoff"))
        }

        let orderedTracks = validTracks.sorted { lhs, rhs in
            let d1 = lhs.discNumber ?? 1
            let d2 = rhs.discNumber ?? 1
            if d1 != d2 { return d1 < d2 }
            let t1 = lhs.trackNumber ?? Int.max
            let t2 = rhs.trackNumber ?? Int.max
            if t1 != t2 { return t1 < t2 }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }

        let firstTrack = orderedTracks[0]
        let albumTitle = nonEmpty(albumTitleOverride)
            ?? nonEmpty(firstTrack.album)
            ?? URL(fileURLWithPath: firstTrack.filePath).deletingLastPathComponent().lastPathComponent
        let albumArtist = nonEmpty(albumArtistOverride)
            ?? nonEmpty(firstTrack.albumArtistDisplay)
            ?? nonEmpty(firstTrack.artistDisplay)
            ?? "Unknown Artist"

        let fm = FileManager.default
        let stagingDir: URL
        if let customStagingDirectory {
            stagingDir = customStagingDirectory.standardizedFileURL
        } else {
            let folderName = sanitizeFileComponent("\(albumArtist) - \(albumTitle)")
            let uniqueFolder = "\(folderName)-\(UUID().uuidString.prefix(8))"
            stagingDir = stagingRootURL.appendingPathComponent(uniqueFolder, isDirectory: true)
        }
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var stagedAudioURLs: [URL] = []
        var stagedTracksForPlaylist: [Track] = []
        var manifestEntries: [BrimdropTransferManifest.TrackEntry] = []
        var totalBytes: Int64 = 0
        var usedFilenames: Set<String> = []

        for (index, track) in orderedTracks.enumerated() {
            let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw SonoKeepError.fileNotFound(sourceURL.path)
            }

            let ext = sourceURL.pathExtension.isEmpty ? track.format.defaultFileExtension : sourceURL.pathExtension
            let trackNum = track.trackNumber ?? (index + 1)
            let baseName = String(format: "%02d - %@", trackNum, sanitizeFileComponent(track.displayTitle))
            let fileName = deduplicatedFileName(base: baseName, ext: ext, used: &usedFilenames)
            let destURL = stagingDir.appendingPathComponent(fileName)

            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: sourceURL, to: destURL)

            let sha256 = try MetadataIO.computeFileSHA256(at: destURL)
            let attrs = try fm.attributesOfItem(atPath: destURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? track.fileSize
            totalBytes += fileSize

            stagedAudioURLs.append(destURL)
            var stagedTrack = track
            stagedTrack.filePath = destURL.path
            stagedTracksForPlaylist.append(stagedTrack)

            manifestEntries.append(
                BrimdropTransferManifest.TrackEntry(
                    trackID: track.id,
                    title: track.displayTitle,
                    artist: track.artistDisplay,
                    trackNumber: track.trackNumber,
                    discNumber: track.discNumber,
                    durationSeconds: track.effectiveDurationSeconds,
                    relativePath: fileName,
                    fileSize: fileSize,
                    sha256: sha256
                )
            )
        }

        // Stage album artwork: prefer embedded artwork (extracted to cover.<ext>) or existing folder sidecar cover
        let (stagedArtworkURL, artworkSHA256) = try stageArtwork(for: orderedTracks, into: stagingDir)
        if let stagedArtworkURL {
            let artSize = ((try? fm.attributesOfItem(atPath: stagedArtworkURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
            totalBytes += artSize
        }

        // Export relative .m3u8 playlist inside the staging folder
        let playlistFileName = "\(sanitizeFileComponent(albumTitle)).m3u8"
        let playlistURL = stagingDir.appendingPathComponent(playlistFileName)
        try PlaylistFileIO.exportPlaylist(
            name: albumTitle,
            tracks: stagedTracksForPlaylist,
            to: playlistURL,
            format: .m3u8,
            useRelativePaths: true
        )

        let manifest = BrimdropTransferManifest(
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            year: firstTrack.year,
            playlistRelativePath: playlistFileName,
            artworkRelativePath: stagedArtworkURL?.lastPathComponent,
            artworkSHA256: artworkSHA256,
            totalBytes: totalBytes,
            tracks: manifestEntries
        )

        let manifestURL = stagingDir.appendingPathComponent("brimdrop-manifest.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: manifestURL, options: [.atomic])

        let handoffURL = buildHandoffURL(
            stagingDirectoryURL: stagingDir,
            manifestURL: manifestURL,
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            trackCount: manifestEntries.count
        )

        return BrimdropAlbumPackage(
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            stagingDirectoryURL: stagingDir,
            manifestURL: manifestURL,
            playlistURL: playlistURL,
            artworkURL: stagedArtworkURL,
            audioFileURLs: stagedAudioURLs,
            manifest: manifest,
            handoffURL: handoffURL
        )
    }

    /// Builds a `brimdrop://` URL scheme handoff link pointing to the staged album folder and manifest.
    public func buildHandoffURL(
        stagingDirectoryURL: URL,
        manifestURL: URL,
        albumTitle: String,
        albumArtist: String,
        trackCount: Int
    ) -> URL {
        var components = URLComponents()
        components.scheme = Self.urlScheme
        components.host = "send"
        components.queryItems = [
            URLQueryItem(name: "staging", value: stagingDirectoryURL.standardizedFileURL.path),
            URLQueryItem(name: "manifest", value: manifestURL.standardizedFileURL.path),
            URLQueryItem(name: "album", value: albumTitle),
            URLQueryItem(name: "artist", value: albumArtist),
            URLQueryItem(name: "tracks", value: String(trackCount))
        ]
        return components.url ?? URL(string: "\(Self.urlScheme)://send")!
    }

    /// Determines the best delivery action for `package` based on whether Brimdrop is installed locally.
    public func resolveDeliveryAction(
        for package: BrimdropAlbumPackage,
        fallbackPreference: BrimdropFallbackPreference = .webAppAndFinder
    ) -> BrimdropDeliveryAction {
        let availability = checkAvailability()
        if availability.isInstalled {
            return .brimdropApp(
                applicationURL: availability.applicationURL,
                handoffURL: package.handoffURL
            )
        }

        switch fallbackPreference {
        case .macOSShareSheet:
            return .macOSShareSheet(items: package.shareableFileURLs)
        case .finderRevealOnly:
            return .finderReveal(directoryURL: package.stagingDirectoryURL, items: package.shareableFileURLs)
        case .webAppAndFinder:
            return .webAppFallback(webURL: Self.webFallbackURL, stagingDirectoryURL: package.stagingDirectoryURL)
        }
    }

    /// Executes the resolved delivery action on macOS (opens `brimdrop://`, reveals in Finder, or opens `https://brimdrop.vercel.app`).
    /// For `.macOSShareSheet`, returns the action without side effects so UI can present `NSSharingServicePicker`.
    @MainActor
    @discardableResult
    public func performHandoff(
        for package: BrimdropAlbumPackage,
        fallbackPreference: BrimdropFallbackPreference = .webAppAndFinder
    ) -> (action: BrimdropDeliveryAction, launched: Bool) {
        let action = resolveDeliveryAction(for: package, fallbackPreference: fallbackPreference)
        switch action {
        case .brimdropApp(_, let handoffURL):
            let ok = workspace.open(handoffURL)
            return (action, ok)
        case .macOSShareSheet:
            return (action, false)
        case .finderReveal(_, let items):
            workspace.revealInFinder(items)
            return (action, true)
        case .webAppFallback(let webURL, let stagingDir):
            workspace.revealInFinder([stagingDir])
            let ok = workspace.open(webURL)
            return (action, ok)
        }
    }

    /// Removes a previously staged temporary album folder.
    public func cleanupStagingDirectory(_ directoryURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: directoryURL.path) {
            try fm.removeItem(at: directoryURL)
        }
    }

    // MARK: - Artwork Helpers

    private func stageArtwork(for tracks: [Track], into stagingDir: URL) throws -> (url: URL?, sha256: String?) {
        let fm = FileManager.default

        // 1. Prefer embedded front cover from the album tracks
        for track in tracks {
            let sourceURL = URL(fileURLWithPath: track.filePath)
            if let artworks = try? MetadataIO.extractArtworks(from: sourceURL),
               let chosen = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
               !chosen.data.isEmpty {
                let ext = fileExtension(forMimeType: chosen.mimeType)
                let destURL = stagingDir.appendingPathComponent("cover.\(ext)")
                try chosen.data.write(to: destURL, options: [.atomic])
                return (destURL, sha256Hex(chosen.data))
            }
        }

        // 2. Fall back to folder sidecar cover image (`cover.*`, `folder.*`, `front.*`, `album.*`, `artwork.*`)
        let candidateStems = ["cover", "folder", "front", "album", "artwork"]
        let candidateExts = ["jpg", "jpeg", "png", "webp"]
        var checkedDirs: Set<String> = []

        for track in tracks {
            let dirURL = URL(fileURLWithPath: track.filePath).deletingLastPathComponent().standardizedFileURL
            guard checkedDirs.insert(dirURL.path).inserted else { continue }
            guard let files = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for stem in candidateStems {
                if let match = files.first(where: { file in
                    let ext = file.pathExtension.lowercased()
                    let name = file.deletingPathExtension().lastPathComponent.lowercased()
                    return name == stem && candidateExts.contains(ext)
                }) {
                    let ext = match.pathExtension.lowercased() == "jpeg" ? "jpg" : match.pathExtension.lowercased()
                    let destURL = stagingDir.appendingPathComponent("cover.\(ext)")
                    let data = try Data(contentsOf: match)
                    try data.write(to: destURL, options: [.atomic])
                    return (destURL, sha256Hex(data))
                }
            }
        }

        return (nil, nil)
    }

    private func fileExtension(forMimeType mime: String) -> String {
        let lower = mime.lowercased()
        if lower.contains("png") { return "png" }
        if lower.contains("webp") { return "webp" }
        if lower.contains("gif") { return "gif" }
        return "jpg"
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func sanitizeFileComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Album" : String(cleaned.prefix(120))
    }

    private func deduplicatedFileName(base: String, ext: String, used: inout Set<String>) -> String {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var candidate = cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
        var counter = 2
        while used.contains(candidate.lowercased()) {
            candidate = cleanExt.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(cleanExt)"
            counter += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
#endif
