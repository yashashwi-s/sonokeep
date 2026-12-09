import Foundation
import SonoKeepCore

/// Storage location category detected for a folder linked through the iOS Files picker.
public enum LinkedFolderProviderKind: String, Codable, Sendable, Hashable, CaseIterable {
    case onDevice
    case iCloudDrive
    case externalDrive
    case networkServer
    case cloudProvider

    public var displayName: String {
        switch self {
        case .onDevice:
            return "On This Device"
        case .iCloudDrive:
            return "iCloud Drive"
        case .externalDrive:
            return "External Drive"
        case .networkServer:
            return "Network Server"
        case .cloudProvider:
            return "Cloud Folder"
        }
    }

    public var systemImage: String {
        switch self {
        case .onDevice:
            return "iphone"
        case .iCloudDrive:
            return "icloud"
        case .externalDrive:
            return "externaldrive"
        case .networkServer:
            return "server.rack"
        case .cloudProvider:
            return "folder.badge.gearshape"
        }
    }
}

/// Persisted metadata and iOS security-scoped bookmark for a linked music folder.
public struct LinkedFolderRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var displayName: String
    public var rootPath: String
    public var bookmarkData: Data
    public var providerKind: LinkedFolderProviderKind
    public var isInPlaceLinked: Bool
    public var createdAt: Date
    public var lastScannedAt: Date?
    public var lastTrackCount: Int
    public var isCurrentlyAvailable: Bool

    public init(
        id: UUID = UUID(),
        displayName: String,
        rootPath: String,
        bookmarkData: Data,
        providerKind: LinkedFolderProviderKind,
        isInPlaceLinked: Bool = true,
        createdAt: Date = Date(),
        lastScannedAt: Date? = nil,
        lastTrackCount: Int = 0,
        isCurrentlyAvailable: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.rootPath = rootPath
        self.bookmarkData = bookmarkData
        self.providerKind = providerKind
        self.isInPlaceLinked = isInPlaceLinked
        self.createdAt = createdAt
        self.lastScannedAt = lastScannedAt
        self.lastTrackCount = lastTrackCount
        self.isCurrentlyAvailable = isCurrentlyAvailable
    }

    public func asLibrarySource() -> LibrarySource {
        LibrarySource(
            id: id,
            name: displayName,
            rootPath: rootPath,
            isExternal: providerKind == .externalDrive,
            isNetwork: providerKind == .networkServer || providerKind == .iCloudDrive || providerKind == .cloudProvider,
            isOnline: isCurrentlyAvailable,
            managementMode: .nonDestructive,
            watchEnabled: true,
            lastScanDate: lastScannedAt,
            bookmarkData: bookmarkData
        )
    }
}

/// Result of attempting to create a persistent in-place linked folder bookmark on iOS/iPadOS.
public enum LinkedFolderCreationResult: Sendable {
    case linked(record: LinkedFolderRecord, resolvedURL: URL)
    case fallbackToCopy(reason: String)
}

/// Result of resolving a persisted linked folder bookmark for rescanning or playback.
public struct ResolvedLinkedFolder: Sendable {
    public let record: LinkedFolderRecord
    public let url: URL
    public let wasStale: Bool
}

/// Persists security-scoped folder bookmarks (`URL.bookmarkData(options: .minimalBookmark)`) so linked folders
/// on iCloud Drive, On My iPhone/iPad, USB-C external drives, SMB shares, and File Providers stay in place
/// without duplicating audio bytes into the app container.
public final class LinkedFoldersStore: @unchecked Sendable {
    public let storageURL: URL
    private let lock = NSLock()
    private var records: [LinkedFolderRecord] = []

    public init(storageURL: URL = MobileAppGroup.containerURL.appendingPathComponent("linked-folders.json")) {
        self.storageURL = storageURL
        self.records = Self.loadFromDisk(url: storageURL)
    }

    /// Executes `body` while holding security-scoped resource access for `url` when granted by the OS.
    public static func withSecurityScopedAccess<T>(to url: URL, _ body: (URL) throws -> T) rethrows -> T {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try body(url)
    }

    /// Executes an async `body` while holding security-scoped resource access for `url`.
    public static func withSecurityScopedAccess<T>(to url: URL, _ body: (URL) async throws -> T) async rethrows -> T {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try await body(url)
    }

    /// Classifies a directory URL into a clear user-facing storage provider category.
    public static func detectProviderKind(for url: URL) -> LinkedFolderProviderKind {
        let path = url.path
        let lowerPath = path.lowercased()

        if let values = try? url.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .volumeIsLocalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey
        ]) {
            if values.isUbiquitousItem == true || lowerPath.contains("com~apple~clouddocs") {
                return .iCloudDrive
            }
            if values.volumeIsLocal == false {
                return .networkServer
            }
            if values.volumeIsRemovable == true || values.volumeIsEjectable == true {
                return .externalDrive
            }
        }

        if lowerPath.contains("com~apple~clouddocs") || lowerPath.contains("icloud") {
            return .iCloudDrive
        }
        if lowerPath.contains("com.apple.filesystems.smb") || lowerPath.contains("/smb") {
            return .networkServer
        }
        if lowerPath.contains("livefiles") || lowerPath.contains("usb") {
            return .externalDrive
        }
        if lowerPath.contains("file provider storage") || lowerPath.contains("cloudstorage") {
            return .cloudProvider
        }
        return .onDevice
    }

    /// Attempts to persist a minimal security-scoped bookmark for `folderURL` and verify direct in-place readability.
    /// If the File Provider does not allow persistent bookmarking or direct directory access, returns `.fallbackToCopy`.
    public func linkFolder(at folderURL: URL) -> LinkedFolderCreationResult {
        return Self.withSecurityScopedAccess(to: folderURL) { scopedURL in
            let standardized = scopedURL.standardizedFileURL
            let resourceValues = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .localizedNameKey])
            guard resourceValues?.isDirectory == true else {
                return .fallbackToCopy(reason: "The selected item is not a linkable folder. Files will be copied into SonoKeep.")
            }

            // Transient Inbox directories delivered by the system cannot be stably linked in place.
            let pathComponents = standardized.pathComponents
            if pathComponents.contains("Inbox") || pathComponents.contains("ShareInbox") {
                return .fallbackToCopy(reason: "This temporary location does not allow linked folders. Files will be copied into SonoKeep.")
            }

            let bookmarkData: Data
            do {
                bookmarkData = try standardized.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                return .fallbackToCopy(
                    reason: "This storage provider does not allow persistent folder links. Files were copied into SonoKeep instead."
                )
            }

            // Confirm the bookmark actually resolves back to a readable directory before keeping tracks in place.
            var isStale = false
            let resolvedURL: URL
            do {
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
            } catch {
                return .fallbackToCopy(
                    reason: "This storage provider does not support direct in-place reads. Files were copied into SonoKeep instead."
                )
            }

            let canReadResolved = Self.withSecurityScopedAccess(to: resolvedURL) { checkURL -> Bool in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: checkURL.path, isDirectory: &isDir), isDir.boolValue else {
                    return false
                }
                guard FileManager.default.isReadableFile(atPath: checkURL.path) else {
                    return false
                }
                return (try? FileManager.default.contentsOfDirectory(at: checkURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) != nil
            }

            guard canReadResolved else {
                return .fallbackToCopy(
                    reason: "This folder could not be read directly in place. Files were copied into SonoKeep instead."
                )
            }

            let canonicalPath = resolvedURL.resolvingSymlinksInPath().standardizedFileURL.path
            let displayName = resourceValues?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = (displayName?.isEmpty == false) ? displayName! : resolvedURL.lastPathComponent
            let providerKind = Self.detectProviderKind(for: resolvedURL)

            let record: LinkedFolderRecord = lock.withLock {
                if let existingIdx = records.firstIndex(where: { $0.rootPath == canonicalPath }) {
                    var updated = records[existingIdx]
                    updated.displayName = safeName
                    updated.bookmarkData = bookmarkData
                    updated.providerKind = providerKind
                    updated.isCurrentlyAvailable = true
                    records[existingIdx] = updated
                    Self.saveToDiskLocked(records: records, url: storageURL)
                    return updated
                } else {
                    let created = LinkedFolderRecord(
                        displayName: safeName,
                        rootPath: canonicalPath,
                        bookmarkData: bookmarkData,
                        providerKind: providerKind,
                        isInPlaceLinked: true,
                        createdAt: Date(),
                        lastScannedAt: nil,
                        lastTrackCount: 0,
                        isCurrentlyAvailable: true
                    )
                    records.append(created)
                    Self.saveToDiskLocked(records: records, url: storageURL)
                    return created
                }
            }

            return .linked(record: record, resolvedURL: resolvedURL)
        }
    }

    public func allRecords() -> [LinkedFolderRecord] {
        lock.withLock {
            records.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
    }

    public func record(id: UUID) -> LinkedFolderRecord? {
        lock.withLock {
            records.first { $0.id == id }
        }
    }

    public func upsert(_ record: LinkedFolderRecord) {
        lock.withLock {
            if let idx = records.firstIndex(where: { $0.id == record.id }) {
                records[idx] = record
            } else {
                records.append(record)
            }
            Self.saveToDiskLocked(records: records, url: storageURL)
        }
    }

    public func updateScanStats(id: UUID, trackCount: Int, isAvailable: Bool, scannedAt: Date = Date()) {
        lock.withLock {
            guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
            records[idx].lastTrackCount = max(0, trackCount)
            records[idx].isCurrentlyAvailable = isAvailable
            records[idx].lastScannedAt = scannedAt
            Self.saveToDiskLocked(records: records, url: storageURL)
        }
    }

    public func remove(id: UUID) {
        lock.withLock {
            records.removeAll { $0.id == id }
            Self.saveToDiskLocked(records: records, url: storageURL)
        }
    }

    /// Resolves a stored linked folder bookmark, refreshing stale bookmark data automatically when possible.
    public func resolve(recordID: UUID) -> ResolvedLinkedFolder? {
        guard let record = record(id: recordID) else { return nil }
        return resolve(record: record)
    }

    /// Resolves `record.bookmarkData` into a live URL, refreshing stale bookmarks when the folder is accessible.
    public func resolve(record: LinkedFolderRecord) -> ResolvedLinkedFolder? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: record.bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            markUnavailable(id: record.id)
            return nil
        }

        var updatedRecord = record
        updatedRecord.rootPath = url.resolvingSymlinksInPath().standardizedFileURL.path

        if isStale {
            let refreshed: Data? = Self.withSecurityScopedAccess(to: url) { scopedURL in
                try? scopedURL.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }
            if let refreshed {
                updatedRecord.bookmarkData = refreshed
                upsert(updatedRecord)
            }
        }

        return ResolvedLinkedFolder(record: updatedRecord, url: url, wasStale: isStale)
    }

    private func markUnavailable(id: UUID) {
        lock.withLock {
            guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
            records[idx].isCurrentlyAvailable = false
            Self.saveToDiskLocked(records: records, url: storageURL)
        }
    }

    private static func loadFromDisk(url: URL) -> [LinkedFolderRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([LinkedFolderRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveToDiskLocked(records: [LinkedFolderRecord], url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
