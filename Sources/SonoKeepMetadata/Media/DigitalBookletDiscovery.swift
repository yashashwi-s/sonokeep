import Foundation
import PDFKit
import SonoKeepCore

/// Categorizes a discovered digital booklet, liner note, or physical-release scan asset.
public enum DigitalBookletAssetKind: String, Codable, CaseIterable, Sendable, Hashable {
    case pdf
    case bookletScan
    case linerNotes
    case inlay
    case tray
    case backCover
    case discMedia
    case scan

    /// Deterministic display priority (PDFs first, followed by liner notes/booklets, then scans).
    public var sortPriority: Int {
        switch self {
        case .pdf: return 0
        case .bookletScan: return 1
        case .linerNotes: return 2
        case .inlay: return 3
        case .tray: return 4
        case .backCover: return 5
        case .discMedia: return 6
        case .scan: return 7
        }
    }

    public var displayLabel: String {
        switch self {
        case .pdf: return String(localized: "Digital Booklet (PDF)")
        case .bookletScan: return String(localized: "Booklet Scan")
        case .linerNotes: return String(localized: "Liner Notes")
        case .inlay: return String(localized: "Inlay")
        case .tray: return String(localized: "Tray")
        case .backCover: return String(localized: "Back Cover")
        case .discMedia: return String(localized: "Disc Media")
        case .scan: return String(localized: "booklet.scan", defaultValue: "Scan")
        }
    }
}

/// A discovered digital booklet PDF or liner-note image scan inside an album folder.
public struct DigitalBookletAsset: Codable, Sendable, Hashable, Identifiable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let kind: DigitalBookletAssetKind
    public let displayName: String
    public let relativePath: String
    public let fileExtension: String
    public let fileSize: Int64
    public let pageCount: Int?

    public var isPDF: Bool {
        kind == .pdf
    }

    public init(
        url: URL,
        kind: DigitalBookletAssetKind,
        displayName: String,
        relativePath: String,
        fileExtension: String,
        fileSize: Int64,
        pageCount: Int? = nil
    ) {
        self.url = url.standardizedFileURL
        self.kind = kind
        self.displayName = displayName
        self.relativePath = relativePath
        self.fileExtension = fileExtension.lowercased()
        self.fileSize = fileSize
        self.pageCount = pageCount
    }
}

/// Deterministic scan summary for an album folder's digital booklets and liner-note scans.
public struct DigitalBookletDiscoveryResult: Codable, Sendable, Hashable {
    public let albumDirectoryURL: URL
    public let assets: [DigitalBookletAsset]

    public var pdfBooklets: [DigitalBookletAsset] {
        assets.filter(\.isPDF)
    }

    public var imageScans: [DigitalBookletAsset] {
        assets.filter { !$0.isPDF }
    }

    public var isEmpty: Bool {
        assets.isEmpty
    }

    public init(albumDirectoryURL: URL, assets: [DigitalBookletAsset]) {
        self.albumDirectoryURL = albumDirectoryURL.standardizedFileURL
        self.assets = assets
    }
}

/// App Store sandbox-safe scanner that discovers PDF digital booklets and liner-note scans
/// (`*booklet*`, `*liner*`, `*scan*`, `*back*`, `*tray*`, `*inlay*`, `*cd*`) in an album folder
/// with deterministic ordering (PDFs first, then scans).
public enum DigitalBookletDiscovery {

    /// Supported image extensions for liner-note / booklet scans.
    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "tif", "tiff", "webp"
    ]

    /// Standard subfolder names commonly used for album artwork and booklet scans.
    public static let standardBookletSubdirectories: Set<String> = [
        "scans", "scan", "booklet", "booklets", "artwork", "art", "covers", "liner", "liner notes"
    ]

    /// Keyword-to-kind classification rules applied to lowercased filename stems.
    private static let scanKeywordRules: [(keyword: String, kind: DigitalBookletAssetKind)] = [
        ("booklet", .bookletScan),
        ("liner", .linerNotes),
        ("inlay", .inlay),
        ("tray", .tray),
        ("back", .backCover),
        ("cd", .discMedia),
        ("scan", .scan)
    ]

    /// Scans `albumDirectoryURL` for digital booklet PDFs and liner-note scans.
    ///
    /// - Parameters:
    ///   - albumDirectoryURL: Album folder to inspect.
    ///   - includeStandardSubdirectories: When `true`, also inspects depth-1 subfolders like `Scans/` or `Booklet/`.
    ///   - inspectPDFPageCount: When `true`, reads PDF page count via native `PDFKit`.
    /// - Returns: Deterministic discovery result with PDFs ordered first, followed by image scans.
    public static func discover(
        in albumDirectoryURL: URL,
        includeStandardSubdirectories: Bool = true,
        inspectPDFPageCount: Bool = true
    ) -> DigitalBookletDiscoveryResult {
        let rootURL = albumDirectoryURL.standardizedFileURL
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return DigitalBookletDiscoveryResult(albumDirectoryURL: rootURL, assets: [])
        }

        var discovered: [DigitalBookletAsset] = []
        var visitedPaths: Set<String> = []

        func scanDirectory(_ directoryURL: URL, relativePrefix: String, insideBookletSubdir: Bool) {
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isHiddenKey]
            guard let items = try? fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            for itemURL in items {
                let name = itemURL.lastPathComponent
                if name.hasPrefix(".") || name.hasPrefix("._") { continue }

                guard let values = try? itemURL.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isHidden == true { continue }

                if values.isDirectory == true {
                    if includeStandardSubdirectories && relativePrefix.isEmpty {
                        let lowerDir = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                        let matchesSubdir = standardBookletSubdirectories.contains(lowerDir)
                            || lowerDir.contains("booklet")
                            || lowerDir.contains("scan")
                            || lowerDir.contains("liner")
                        if matchesSubdir {
                            scanDirectory(itemURL, relativePrefix: name, insideBookletSubdir: true)
                        }
                    }
                    continue
                }

                guard values.isRegularFile == true else { continue }
                let standardizedPath = itemURL.standardizedFileURL.path
                guard visitedPaths.insert(standardizedPath).inserted else { continue }

                let ext = itemURL.pathExtension.lowercased()
                let stem = itemURL.deletingPathExtension().lastPathComponent
                let relativePath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                let fileSize = Int64(values.fileSize ?? 0)

                if ext == "pdf" {
                    let pageCount: Int? = inspectPDFPageCount ? PDFDocument(url: itemURL)?.pageCount : nil
                    discovered.append(
                        DigitalBookletAsset(
                            url: itemURL,
                            kind: .pdf,
                            displayName: stem,
                            relativePath: relativePath,
                            fileExtension: ext,
                            fileSize: fileSize,
                            pageCount: pageCount
                        )
                    )
                } else if supportedImageExtensions.contains(ext) {
                    if let kind = classifyScanImage(stem: stem, insideBookletSubdir: insideBookletSubdir) {
                        discovered.append(
                            DigitalBookletAsset(
                                url: itemURL,
                                kind: kind,
                                displayName: stem,
                                relativePath: relativePath,
                                fileExtension: ext,
                                fileSize: fileSize,
                                pageCount: nil
                            )
                        )
                    }
                }
            }
        }

        scanDirectory(rootURL, relativePrefix: "", insideBookletSubdir: false)

        let sorted = discovered.sorted { lhs, rhs in
            if lhs.isPDF != rhs.isPDF {
                return lhs.isPDF && !rhs.isPDF
            }
            if lhs.kind.sortPriority != rhs.kind.sortPriority {
                return lhs.kind.sortPriority < rhs.kind.sortPriority
            }
            let relOrder = lhs.relativePath.localizedStandardCompare(rhs.relativePath)
            if relOrder != .orderedSame {
                return relOrder == .orderedAscending
            }
            return lhs.url.path < rhs.url.path
        }

        return DigitalBookletDiscoveryResult(albumDirectoryURL: rootURL, assets: sorted)
    }

    /// Convenience helper discovering digital booklets for a `Track`'s parent album folder.
    public static func discover(
        for track: Track,
        includeStandardSubdirectories: Bool = true,
        inspectPDFPageCount: Bool = true
    ) -> DigitalBookletDiscoveryResult {
        let dirURL = URL(fileURLWithPath: track.filePath).deletingLastPathComponent()
        return discover(
            in: dirURL,
            includeStandardSubdirectories: includeStandardSubdirectories,
            inspectPDFPageCount: inspectPDFPageCount
        )
    }

    /// Classifies whether an image filename stem matches liner-note/booklet scan rules.
    public static func classifyScanImage(stem: String, insideBookletSubdir: Bool = false) -> DigitalBookletAssetKind? {
        let lower = stem.lowercased()
        for rule in scanKeywordRules {
            if matchesKeyword(rule.keyword, in: lower) {
                return rule.kind
            }
        }
        if insideBookletSubdir {
            // Inside dedicated Scans/ or Booklet/ folders, exclude generic front cover names
            // only if caller explicitly wants cover separated; otherwise treat numbered pages as scans.
            if lower != "cover" && lower != "folder" && lower != "front" {
                return .scan
            }
        }
        return nil
    }

    private static func matchesKeyword(_ keyword: String, in lowercasedStem: String) -> Bool {
        if keyword == "cd" {
            // Match `cd`, `cd1`, `cd_01`, `album-cd`, `disc-cd`, etc. while avoiding false positives
            // inside unrelated words like `acdc` or `abcd` unless delimited.
            if lowercasedStem == "cd" { return true }
            let tokens = lowercasedStem.components(separatedBy: CharacterSet.alphanumerics.inverted)
            for token in tokens where !token.isEmpty {
                if token == "cd" { return true }
                if token.hasPrefix("cd") {
                    let suffix = token.dropFirst(2)
                    if !suffix.isEmpty && suffix.allSatisfy(\.isNumber) {
                        return true
                    }
                }
                if token.hasSuffix("cd") {
                    let prefix = token.dropLast(2)
                    if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                        return true
                    }
                }
            }
            return lowercasedStem.contains("cd-") || lowercasedStem.contains("cd_") || lowercasedStem.contains(" cd")
        }
        return lowercasedStem.contains(keyword)
    }
}
