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
            return String(localized: "On This Device")
        case .iCloudDrive:
            return String(localized: "iCloud Drive")
        case .externalDrive:
            return String(localized: "External Drive")
        case .networkServer:
            return String(localized: "Network Server")
        case .cloudProvider:
            return String(localized: "Cloud Folder")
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
    public static let shared = LinkedFoldersStore()

    public let storageURL: URL
    private let lock = NSLock()
    private var records: [LinkedFolderRecord] = []
    private var lastLoadedModDate: Date?
    private var keepsFoldersOpen = false
    private var openFolders: [UUID: (url: URL, since: Date)] = [:]

    public init(storageURL: URL = MobileAppGroup.containerURL.appendingPathComponent("linked-folders.json")) {
        self.storageURL = storageURL
        let loaded = Self.loadFromDiskWithModDate(url: storageURL)
        self.records = loaded.records
        self.lastLoadedModDate = loaded.modDate
    }

    /// Thread-safe, idempotent guard ensuring every `startAccessingSecurityScopedResource()`
    /// call is balanced by at most one `stopAccessingSecurityScopedResource()` call.
    private final class SecurityScopedLeaseGuard: @unchecked Sendable {
        private let lock = NSLock()
        private let url: URL
        private var released = false

        init(url: URL) {
            self.url = url
        }

        func release() {
            let shouldStop = lock.withLock { () -> Bool in
                guard !released else { return false }
                released = true
                return true
            }
            if shouldStop {
                url.stopAccessingSecurityScopedResource()
            }
        }

        deinit {
            release()
        }
    }

    /// Keeps access to every linked folder for as long as the app runs. Measurements, comparisons, waveforms and tag
    /// readers can then read songs that stay in a linked folder, without each of them asking for access.
    /// Finding the folders can take a moment, so call this off the main thread.
    public func keepFoldersOpen() {
        lock.withLock { keepsFoldersOpen = true }
        for record in allRecords() { _ = resolve(record: record) }
    }

    private func keepOpen(_ url: URL, id: UUID) {
        // Access is renewed now and then, because a drive can be unplugged and connected again.
        let isDue = lock.withLock {
            keepsFoldersOpen && openFolders[id].map { $0.url != url || Date().timeIntervalSince($0.since) > 60 } ?? true
        }
        guard isDue, url.startAccessingSecurityScopedResource() else { return }
        // The folder can have been unlinked in the meantime. Then nobody would close it any more.
        let toClose = lock.withLock { () -> URL? in
            guard records.contains(where: { $0.id == id }) else { return url }
            return openFolders.updateValue((url, Date()), forKey: id)?.url
        }
        toClose?.stopAccessingSecurityScopedResource()
    }

    /// Acquires a balanced security-scoped resource lease for the linked folder containing `filePath`,
    /// resolving and refreshing stale bookmark data as needed. Returns an idempotent closure that
    /// releases the security-scoped access, or `nil` if `filePath` is not inside a linked folder or
    /// the OS did not require/grant security-scoped access.
    public func beginSecurityScopedAccess(forFilePath filePath: String) -> (() -> Void)? {
        guard !filePath.isEmpty else { return nil }
        refreshFromDiskIfModified()

        let rawCandidate = Self.normalizedDirectoryPrefix(
            URL(fileURLWithPath: filePath).standardizedFileURL.path
        )
        let resolvedCandidate = Self.normalizedDirectoryPrefix(
            URL(fileURLWithPath: filePath).resolvingSymlinksInPath().standardizedFileURL.path
        )

        let snapshot = lock.withLock { records }
        guard !snapshot.isEmpty else { return nil }

        var bestMatch: (record: LinkedFolderRecord, prefixLength: Int)?
        for record in snapshot {
            let rawRoot = Self.normalizedDirectoryPrefix(
                URL(fileURLWithPath: record.rootPath).standardizedFileURL.path
            )
            let resolvedRoot = Self.normalizedDirectoryPrefix(
                URL(fileURLWithPath: record.rootPath).resolvingSymlinksInPath().standardizedFileURL.path
            )
            let matchedLength: Int?
            if Self.path(resolvedCandidate, isInsideRoot: resolvedRoot) {
                matchedLength = resolvedRoot.count
            } else if Self.path(rawCandidate, isInsideRoot: rawRoot) {
                matchedLength = rawRoot.count
            } else if Self.path(resolvedCandidate, isInsideRoot: rawRoot) {
                matchedLength = rawRoot.count
            } else if Self.path(rawCandidate, isInsideRoot: resolvedRoot) {
                matchedLength = resolvedRoot.count
            } else {
                matchedLength = nil
            }
            if let len = matchedLength, len > (bestMatch?.prefixLength ?? -1) {
                bestMatch = (record, len)
            }
        }

        guard let matchedRecord = bestMatch?.record,
              let resolved = resolve(record: matchedRecord) else {
            return nil
        }

        guard resolved.url.startAccessingSecurityScopedResource() else {
            return nil
        }
        let lease = SecurityScopedLeaseGuard(url: resolved.url)
        return {
            lease.release()
        }
    }

    private static func normalizedDirectoryPrefix(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func path(_ candidate: String, isInsideRoot root: String) -> Bool {
        guard !root.isEmpty else { return false }
        if candidate == root {
            return true
        }
        return candidate.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private func refreshFromDiskIfModified() {
        let diskModDate = Self.modificationDate(of: storageURL)
        let needsReload = lock.withLock { () -> Bool in
            guard let diskModDate else { return false }
            if let last = lastLoadedModDate, abs(diskModDate.timeIntervalSince(last)) < 0.001 {
                return false
            }
            return true
        }
        guard needsReload else { return }
        let loaded = Self.loadFromDiskWithModDate(url: storageURL)
        guard loaded.modDate != nil else { return }
        lock.withLock {
            records = loaded.records
            lastLoadedModDate = loaded.modDate
        }
    }

    /// Changes the list and saves it. The list is read again first when that failed before, so the folders of a file
    /// that was still locked (the iPhone has not been unlocked since it started) are never overwritten.
    private func change(_ body: (inout [LinkedFolderRecord]) -> Void) {
        refreshFromDiskIfModified()
        lock.withLock {
            body(&records)
            guard lastLoadedModDate != nil || !FileManager.default.fileExists(atPath: storageURL.path) else { return }
            Self.saveToDisk(records, url: storageURL)
            lastLoadedModDate = Self.modificationDate(of: storageURL)
        }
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
                return .fallbackToCopy(reason: String(localized: "The selected item is not a linkable folder. Files will be copied into SonoKeep."))
            }

            // Transient Inbox directories delivered by the system cannot be stably linked in place.
            let pathComponents = standardized.pathComponents
            if pathComponents.contains("Inbox") || pathComponents.contains("ShareInbox") {
                return .fallbackToCopy(reason: String(localized: "This temporary location does not allow linked folders. Files will be copied into SonoKeep."))
            }

            let bookmarkData: Data
            do {
                // From the picker's own URL: a URL made from its path carries no permission, and the
                // folder could not be opened again after the next start.
                bookmarkData = try scopedURL.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                return .fallbackToCopy(
                    reason: String(localized: "Folders in this place can’t stay linked, so the files were copied into SonoKeep.")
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
                    reason: String(localized: "SonoKeep can’t play files directly from this place, so they were copied into SonoKeep.")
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
                    reason: String(localized: "This folder couldn’t be linked, so the files were copied into SonoKeep.")
                )
            }

            let canonicalPath = resolvedURL.resolvingSymlinksInPath().standardizedFileURL.path
            let displayName = resourceValues?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = (displayName?.isEmpty == false) ? displayName! : resolvedURL.lastPathComponent
            let providerKind = Self.detectProviderKind(for: resolvedURL)

            var record = LinkedFolderRecord(
                displayName: safeName,
                rootPath: canonicalPath,
                bookmarkData: bookmarkData,
                providerKind: providerKind
            )
            // Its drive may have another path since the last scan. Without looking, the folder would be linked twice.
            // And a folder that had this path may have another name now: it must not be taken for this one, because
            // the next scan would miss all of its songs here and remove them.
            for old in allRecords() where old.rootPath == canonicalPath || old.displayName == safeName {
                // One that was deleted and copied here again is still the same folder.
                if old.rootPath != canonicalPath || !Self.isInTrash(old) { _ = resolve(record: old) }
            }
            change { records in
                if let index = records.firstIndex(where: { $0.rootPath == canonicalPath }) {
                    records[index].displayName = safeName
                    records[index].bookmarkData = bookmarkData
                    records[index].providerKind = providerKind
                    records[index].isCurrentlyAvailable = true
                    record = records[index]
                } else {
                    records.append(record)
                }
            }

            keepOpen(resolvedURL, id: record.id)
            return .linked(record: record, resolvedURL: resolvedURL)
        }
    }

    public func allRecords() -> [LinkedFolderRecord] {
        refreshFromDiskIfModified()
        return lock.withLock {
            records.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
    }

    public func record(id: UUID) -> LinkedFolderRecord? {
        lock.withLock {
            records.first { $0.id == id }
        }
    }

    public func upsert(_ record: LinkedFolderRecord) {
        change { records in
            if let idx = records.firstIndex(where: { $0.id == record.id }) {
                records[idx] = record
            } else {
                records.append(record)
            }
        }
    }

    public func updateScanStats(id: UUID, trackCount: Int, isAvailable: Bool, scannedAt: Date = Date()) {
        change { records in
            guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
            records[idx].lastTrackCount = max(0, trackCount)
            records[idx].isCurrentlyAvailable = isAvailable
            records[idx].lastScannedAt = scannedAt
        }
    }

    public func remove(id: UUID) {
        change { $0.removeAll { $0.id == id } }
        lock.withLock { openFolders.removeValue(forKey: id) }?.url.stopAccessingSecurityScopedResource()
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
            if let refreshed { updatedRecord.bookmarkData = refreshed }
        }
        // Playback looks songs up by this path, so it has to follow a renamed or moved folder at once. Only these two
        // values: `record` can be old, and the folder can have been scanned or unlinked in the meantime.
        if updatedRecord != record {
            change { records in
                guard let idx = records.firstIndex(where: { $0.id == updatedRecord.id }) else { return }
                records[idx].rootPath = updatedRecord.rootPath
                records[idx].bookmarkData = updatedRecord.bookmarkData
            }
        }
        keepOpen(url, id: record.id)

        return ResolvedLinkedFolder(record: updatedRecord, url: url, wasStale: isStale)
    }

    private static func isInTrash(_ record: LinkedFolderRecord) -> Bool {
        var isStale = false
        let url = try? URL(
            resolvingBookmarkData: record.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale
        )
        return url?.pathComponents.contains(".Trash") == true
    }

    private func markUnavailable(id: UUID) {
        guard record(id: id)?.isCurrentlyAvailable == true else { return }
        change { records in
            guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
            records[idx].isCurrentlyAvailable = false
        }
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    /// `modDate` is nil when the file could not be read, so that it is read again later.
    private static func loadFromDiskWithModDate(url: URL) -> (records: [LinkedFolderRecord], modDate: Date?) {
        let modDate = modificationDate(of: url)
        guard let data = try? Data(contentsOf: url) else { return ([], nil) }
        return ((try? JSONDecoder().decodeStored([LinkedFolderRecord].self, from: data)) ?? [], modDate)
    }

    private static func saveToDisk(_ records: [LinkedFolderRecord], url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Songs the user removed from the library while their file stays in a linked folder. A rescan leaves them out.
/// Choosing the folder again brings them back.
enum RemovedLinkedSongs {
    private static let key = "audio.sonokeep.mobile.removedLinkedSongs.v1"

    static func add(_ tracks: [Track], defaults: UserDefaults = .standard) {
        let linked = tracks.filter { $0.sourceID != nil && !$0.filePath.isEmpty }
        guard !linked.isEmpty else { return }
        var all = stored(in: defaults)
        var known = all.mapValues(Set.init)
        for track in linked {
            let path = URL(fileURLWithPath: track.filePath).resolvingSymlinksInPath().standardizedFileURL.path
            guard let folder = track.sourceID?.uuidString, known[folder, default: []].insert(path).inserted else { continue }
            all[folder, default: []].append(path)
        }
        defaults.set(all, forKey: key)
    }

    /// The folder was renamed or moved, or its drive got another path.
    static func follow(folder id: UUID, from oldRoot: String, to newRoot: String, defaults: UserDefaults = .standard) {
        var all = stored(in: defaults)
        guard let paths = all[id.uuidString] else { return }
        all[id.uuidString] = paths.map { $0.hasPrefix(oldRoot + "/") ? newRoot + $0.dropFirst(oldRoot.count) : $0 }
        defaults.set(all, forKey: key)
    }

    /// The removed files of every folder. One linked folder can lie inside another, and a song removed from one of them
    /// must not come back through the other.
    static func allPaths(defaults: UserDefaults = .standard) -> Set<String> {
        Set(stored(in: defaults).values.joined())
    }

    /// - Parameter root: when given, removed files inside it are forgotten for the other folders too.
    static func forget(folder id: UUID, under root: String? = nil, defaults: UserDefaults = .standard) {
        let before = stored(in: defaults)
        var all = before
        all[id.uuidString] = nil
        if let root {
            for (folder, paths) in all {
                let left = paths.filter { !$0.hasPrefix(root + "/") }
                all[folder] = left.isEmpty ? nil : left
            }
        }
        guard all != before else { return }
        defaults.set(all, forKey: key)
    }

    /// The folder is unlinked. Its removed files stay removed for a linked folder around it or inside it.
    static func handOver(from id: UUID, to folders: [LinkedFolderRecord], defaults: UserDefaults = .standard) {
        var all = stored(in: defaults)
        guard let paths = all.removeValue(forKey: id.uuidString) else { return }
        for path in paths {
            guard let folder = folders.first(where: { path.hasPrefix($0.rootPath + "/") }) else { continue }
            all[folder.id.uuidString, default: []].append(path)
        }
        defaults.set(all, forKey: key)
    }

    private static func stored(in defaults: UserDefaults) -> [String: [String]] {
        defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
    }
}
