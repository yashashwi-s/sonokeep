import Foundation

public enum SourceManagementMode: String, Codable, CaseIterable, Sendable, Hashable {
    case nonDestructive
    case managed
}

public struct SourceFilter: Codable, Sendable, Hashable {
    public var includePatterns: [String]
    public var excludePatterns: [String]
    public var allowedFormats: Set<AudioFormat>?
    public var minBitrateKbps: Int?
    public var ignoreHiddenFiles: Bool
    public var followSymlinks: Bool

    public init(
        includePatterns: [String] = [],
        excludePatterns: [String] = ["*/.Trashes/*", "*/._*"],
        allowedFormats: Set<AudioFormat>? = nil,
        minBitrateKbps: Int? = nil,
        ignoreHiddenFiles: Bool = true,
        followSymlinks: Bool = false
    ) {
        self.includePatterns = includePatterns
        self.excludePatterns = excludePatterns
        self.allowedFormats = allowedFormats
        self.minBitrateKbps = minBitrateKbps
        self.ignoreHiddenFiles = ignoreHiddenFiles
        self.followSymlinks = followSymlinks
    }

    public func matchesPath(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let filename = url.lastPathComponent
        if ignoreHiddenFiles && filename.hasPrefix(".") {
            return false
        }
        let ext = url.pathExtension.lowercased()
        let format = AudioFormat.from(fileExtension: ext)
        if let allowedFormats, !allowedFormats.isEmpty, !allowedFormats.contains(format) {
            return false
        }
        for pattern in excludePatterns where !pattern.isEmpty {
            if Self.globMatch(pattern: pattern, text: path) {
                return false
            }
        }
        if !includePatterns.isEmpty {
            let anyIncluded = includePatterns.contains { !($0.isEmpty) && Self.globMatch(pattern: $0, text: path) }
            if !anyIncluded { return false }
        }
        return true
    }

    /// "*.flac" is about the file's name. "Live/*" and "*/Live/*" are about a folder at any depth and everything in it.
    /// "**Live**" is about the whole path.
    public static func globMatch(pattern: String, text path: String) -> Bool {
        // A name can be typed with other accent forms than the folder has on the disk.
        var pattern = pattern.precomposedStringWithCanonicalMapping
        let path = path.precomposedStringWithCanonicalMapping
        var text = path
        if !pattern.contains("/"), !pattern.contains("**") {
            text = (path as NSString).lastPathComponent
        } else {
            if pattern.hasPrefix("*/") {
                pattern = "*" + pattern
            } else if !pattern.hasPrefix("/"), !pattern.hasPrefix("*") {
                pattern = "**/" + pattern
            }
            if pattern.hasSuffix("/*") { pattern += "*" }
        }
        guard let regex = SourceFilterRegexCache.shared.regex(for: pattern) else {
            return false
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }
}

private final class SourceFilterRegexCache: @unchecked Sendable {
    private enum Entry {
        case compiled(NSRegularExpression)
        case invalid
    }

    static let shared = SourceFilterRegexCache()
    private let lock = NSLock()
    private var cache: [String: Entry] = [:]

    func regex(for pattern: String) -> NSRegularExpression? {
        lock.lock()
        if let existing = cache[pattern] {
            lock.unlock()
            switch existing {
            case .compiled(let regex): return regex
            case .invalid: return nil
            }
        }
        lock.unlock()

        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*\\*", with: ".*")
            .replacingOccurrences(of: "\\*", with: "[^/]*")
            .replacingOccurrences(of: "\\?", with: ".")
        let compiled = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive])

        lock.lock()
        if cache.count >= 512 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[pattern] = compiled.map(Entry.compiled) ?? .invalid
        lock.unlock()
        return compiled
    }
}

public struct LibrarySource: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var rootPath: String
    public var volumeUUID: String?
    public var volumeName: String?
    public var isExternal: Bool
    public var isNetwork: Bool
    public var isOnline: Bool
    public var managementMode: SourceManagementMode
    public var managedPattern: String
    public var filter: SourceFilter
    public var watchEnabled: Bool
    public var isInbox: Bool
    public var lastScanDate: Date?
    public var bookmarkData: Data?

    public init(
        id: UUID = UUID(),
        name: String,
        rootPath: String,
        volumeUUID: String? = nil,
        volumeName: String? = nil,
        isExternal: Bool = false,
        isNetwork: Bool = false,
        isOnline: Bool = true,
        managementMode: SourceManagementMode = .nonDestructive,
        managedPattern: String = "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%",
        filter: SourceFilter = SourceFilter(),
        watchEnabled: Bool = true,
        isInbox: Bool = false,
        lastScanDate: Date? = nil,
        bookmarkData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.rootPath = rootPath
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.isExternal = isExternal
        self.isNetwork = isNetwork
        self.isOnline = isOnline
        self.managementMode = managementMode
        self.managedPattern = managedPattern
        self.filter = filter
        self.watchEnabled = watchEnabled
        self.isInbox = isInbox
        self.lastScanDate = lastScanDate
        self.bookmarkData = bookmarkData
    }
}
