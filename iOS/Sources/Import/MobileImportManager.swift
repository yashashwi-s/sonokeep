import Foundation
import CryptoKit
import Network
import SonoKeepAudio
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync

public struct MobileImportFailedItem: Codable, Sendable, Equatable {
    public let filename: String
    public let reason: String
    public let stagedFilePath: String?
}

public struct MobileImportReceipt: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let importedCount: Int
    public let duplicateCount: Int
    public let unsupportedCount: Int
    public let failedItems: [MobileImportFailedItem]
    public let importedTrackIDs: [UUID]
}

/// Structured summary produced by any import operation in `MobileImportManager`.
public struct MobileImportReport: Sendable, Equatable {
    public var importedCount: Int
    public var duplicatesSkipped: Int
    public var refusedCount: Int
    public var failedItems: [MobileImportFailedItem] = []
    public var failedCount: Int
    public var linkedFolderFallbackNotice: String?
    public var refusalMessages: [String]
    /// Songs that are only in iCloud and could not be downloaded now.
    public var stillInCloudCount = 0
    /// A folder, or something in it, did not open: no connection, or a drive that is not ready.
    var hasUnreadFolder = false
    public var wasStopped = false

    public init(
        importedCount: Int = 0,
        duplicatesSkipped: Int = 0,
        refusedCount: Int = 0,
        failedCount: Int = 0,
        linkedFolderFallbackNotice: String? = nil,
        refusalMessages: [String] = []
    ) {
        self.importedCount = importedCount
        self.duplicatesSkipped = duplicatesSkipped
        self.refusedCount = refusedCount
        self.failedCount = failedCount
        self.linkedFolderFallbackNotice = linkedFolderFallbackNotice
        self.refusalMessages = refusalMessages
    }

    /// Something was left out, or nothing was added. The new songs in the library would not tell.
    var needsExplanation: Bool {
        hasUnreadFolder || failedCount + refusedCount + stillInCloudCount > 0 || (importedCount == 0 && !wasStopped)
    }

    public var firstRefusalMessage: String? {
        refusalMessages.first
    }

    public var summaryText: String {
        var parts: [String] = []
        if importedCount > 0 {
            parts.append(String(localized: "Added \(countText(importedCount, "song"))."))
        }
        if duplicatesSkipped > 0 {
            parts.append(String(localized: "Skipped \(countText(duplicatesSkipped, "duplicate")) already in your library."))
        }
        if refusedCount > 0 {
            parts.append(String(localized: "Skipped \(countText(refusedCount, "unsupported file"))."))
        }
        if failedCount > 0 {
            parts.append(String(localized: "Could not import \(countText(failedCount, "file"))."))
            // One reason for all of them is worth saying here. The page "Add Music" lists every file.
            let reasons = Set(failedItems.map(\.reason))
            if reasons.count == 1, let reason = reasons.first, !reason.isEmpty { parts.append(reason) }
        }
        if stillInCloudCount > 0 {
            let songs = countText(stillInCloudCount, "song")
            parts.append(String(localized: "Could not download \(songs) from iCloud. Check your internet connection and free storage, then try again."))
        }
        if hasUnreadFolder {
            parts.append(String(localized: "Part of the folder couldn’t be opened. Check its drive or your connection, then add the folder again."))
        }
        if wasStopped {
            parts.append(String(localized: "Stopped before the end."))
        }
        if let notice = linkedFolderFallbackNotice, !notice.isEmpty {
            parts.append(notice)
        }
        if parts.isEmpty {
            return String(localized: "No new audio files were found.")
        }
        return parts.joined(separator: " ")
    }
}

/// Coordinates every standalone (zero-Mac) import path on iPhone and iPad:
/// Files & folder import, Linked Folders with security-scoped bookmarks, Music.app local non-DRM import,
/// Browser Wi-Fi Transfer server, Share Sheet inbox ingestion, Open in SonoKeep, and Sample Music generation.
@MainActor
public final class MobileImportManager: ObservableObject, MobileImportControlling {
    @Published public private(set) var isImporting: Bool = false {
        didSet { if !isImporting { importFraction = nil } }
    }
    /// How much of the import is done, 0 to 1. Nil while the amount is not known.
    @Published private(set) var importFraction: Double?
    /// An import the user waits for has been running long enough to be worth a word on other pages.
    @Published private(set) var isLongImport = false
    @Published public private(set) var importProgressText: String? = nil
    @Published public private(set) var canStopImport = false
    @Published public private(set) var lastImportSummary: String? = nil
    @Published public private(set) var lastRefusalMessage: String? = nil
    @Published public private(set) var wifiTransferURL: String? = nil
    @Published public private(set) var isWiFiTransferRunning: Bool = false
    @Published public private(set) var wifiTransferErrorMessage: String? = nil
    @Published private(set) var isStartingWiFiTransfer = false
    @Published private(set) var incomingWiFiFile: WiFiIncomingFile?

    @Published public private(set) var wifiLoopbackURL: String? = nil
    @Published public private(set) var wifiListeningPort: UInt16? = nil
    @Published public private(set) var wifiTransferPIN: String? = nil
    @Published public private(set) var isLocalWiFiAvailable: Bool = true
    @Published public private(set) var wifiTransfers: [WiFiTransferRecord] = []
    @Published public private(set) var linkedFolders: [LinkedFolderRecord] = []
    @Published public private(set) var lastImportReport: MobileImportReport? = nil

    public nonisolated static let darwinShareInboxStagedNotification = "audio.sonokeep.mobile.shareInboxStaged"

    private var browserTransferReceipt: MobileImportReceipt?
    @Published public private(set) var latestReceipt: MobileImportReceipt?
    @Published public private(set) var retryableFileCount = 0
    private var importSerialTail: Task<Void, Never>?
    private var stopRequested = false
    private var backgroundTime: MobileBackgroundTime?
    private var cloudDownloadTask: Task<Bool, Never>?
    private var sampleTask: Task<(FlightReceipt, [Track]), any Error>?
    /// Songs of the running import that are in the library already.
    private var savedTrackIDs = Set<UUID>()
    /// Artwork hashes already written to `artwork_cache` during the current import.
    private var savedArtworkHashes = Set<String>()
    internal private(set) var artworkSaveCountForTesting = 0
    internal var availableBytesProviderForTesting: (@Sendable (URL) -> Int64?)?
    internal var importOutcomeOverrideForTesting: (@MainActor (URL) -> SingleFileImportOutcome?)?
    private static let songsPerSave = 25
    /// The notes of copied songs that are not in the library yet.
    private var openNotes: [UUID: URL] = [:]
    private var unsavedCopies: UnsavedCopies {
        UnsavedCopies(directory: shareInboxDirectoryURL.deletingLastPathComponent()
            .appendingPathComponent("UnsavedCopies", isDirectory: true))
    }
    private var linkedCopies: LinkedCopies {
        LinkedCopies(file: shareInboxDirectoryURL.deletingLastPathComponent().appendingPathComponent("LinkedCopies.json"))
    }
    /// Tests replace this.
    var downloadFromCloud: @Sendable (URL) async -> Bool = { await MobileImportManager.downloadFromICloud($0) }
    private var hasDarwinShareInboxObserver = false
    private var receiptURL: URL {
        shareInboxDirectoryURL.deletingLastPathComponent().appendingPathComponent("LatestImport.json")
    }
    private var retryDirectory: URL {
        shareInboxDirectoryURL.deletingLastPathComponent().appendingPathComponent("ImportRetry", isDirectory: true)
    }

    public let database: LibraryDatabase?
    public let musicDirectoryURL: URL
    public let artworkCacheDirectoryURL: URL
    public let shareInboxDirectoryURL: URL
    /// Off while the library can't be opened. Shared files then stay where they are: they would only be added to a
    /// list in memory, and be missing from the library afterwards.
    var acceptsSharedFiles = true
    public let linkedFoldersStore: LinkedFoldersStore

    private let appleMusicImporter: AppleMusicAppImporter
    private let preferredWiFiPort: UInt16
    private var wifiServer: WiFiBrowserTransferServer?
    private var pendingWiFiServer: WiFiBrowserTransferServer?
    private var wifiServerGeneration: UInt64 = 0
    /// The windows that show the page of the transfer. An iPad can have several.
    private var wifiTransferWindows = Set<UUID>()
    internal var onAfterWiFiServerStartAwaitForTesting: (@MainActor () async -> Void)?

    private nonisolated static let sidecarImageNames: [String] = [
        "cover.jpg", "cover.jpeg", "cover.png",
        "folder.jpg", "folder.jpeg", "folder.png",
        "front.jpg", "front.jpeg", "front.png",
        "album.jpg", "album.jpeg", "album.png"
    ]

    public init(
        database: LibraryDatabase? = nil,
        musicDirectoryURL: URL = MobileAppGroup.musicDirectoryURL,
        artworkCacheDirectoryURL: URL = MobileAppGroup.artworkCacheDirectoryURL,
        shareInboxDirectoryURL: URL = MobileAppGroup.shareInboxDirectoryURL,
        linkedFoldersStore: LinkedFoldersStore? = nil,
        appleMusicImporter: AppleMusicAppImporter = AppleMusicAppImporter(),
        preferredWiFiPort: UInt16 = WiFiBrowserTransferServer.defaultPort
    ) {
        if let database {
            self.database = database
        } else {
            self.database = try? LibraryDatabase(url: MobileAppGroup.databaseURL)
        }
        self.musicDirectoryURL = musicDirectoryURL
        self.artworkCacheDirectoryURL = artworkCacheDirectoryURL
        self.shareInboxDirectoryURL = shareInboxDirectoryURL
        self.linkedFoldersStore = linkedFoldersStore ?? .shared
        self.appleMusicImporter = appleMusicImporter
        self.preferredWiFiPort = preferredWiFiPort
        self.linkedFolders = self.linkedFoldersStore.allRecords()

        try? FileManager.default.createDirectory(at: musicDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artworkCacheDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: shareInboxDirectoryURL, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: receiptURL) {
            latestReceipt = try? JSONDecoder().decodeStored(MobileImportReceipt.self, from: data)
        }
        retryableFileCount = stagedFiles(in: retryDirectory).count

        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterAddObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let manager = Unmanaged<MobileImportManager>.fromOpaque(observer).takeUnretainedValue()
                    Task { @MainActor in
                        await manager.ingestShareExtensionInbox()
                    }
                },
                Self.darwinShareInboxStagedNotification as CFString,
                nil,
                .deliverImmediately
            )
            hasDarwinShareInboxObserver = true
        }
    }

    deinit {
        wifiServer?.stop()
        if hasDarwinShareInboxObserver {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterRemoveObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(Self.darwinShareInboxStagedNotification as CFString),
                nil
            )
        }
    }

    /// Serializes all import entry points in FIFO order so concurrent triggers (e.g. Share Inbox +
    /// Linked Folder rescan + Files picker + Wi-Fi uploads) never corrupt `isImporting` state or
    /// race on file moves and SQLite commits.
    private func runSerializedImport<T>(_ operation: @MainActor () async throws -> T) async rethrows -> T {
        let previous = importSerialTail
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        importSerialTail = Task { @MainActor in
            await previous?.value
            for await _ in stream {}
        }
        await previous?.value
        stopRequested = false
        savedTrackIDs = []
        savedArtworkHashes = []
        artworkSaveCountForTesting = 0
        openNotes = [:]
        backgroundTime = importBackgroundTime()
        defer {
            backgroundTime?.end()
            backgroundTime = nil
            continuation.finish()
        }
        return try await operation()
    }

    /// The user can end a long import. Songs that are already added stay.
    public func stopImport() {
        guard canStopImport else { return }
        canStopImport = false
        stopRequested = true
        importProgressText = String(localized: "Stopping")
        cloudDownloadTask?.cancel()
        sampleTask?.cancel()
    }

    /// The user deleted every song. "Added 7 songs." on the page of the empty library would be about songs that are gone.
    func forgetLastResult() {
        lastImportSummary = nil
        lastRefusalMessage = nil
    }

    /// Says whether music is arriving from the Mac. The covers come first, before any song that has them.
    var isSyncing: () -> Bool = { false }

    /// After the last song was removed. An import that still runs has saved covers of songs that are not in the library
    /// yet, so this waits for its end.
    func giveBackRoomOfEmptyLibrary() async {
        await runSerializedImport { await giveBackRoomIfEmpty() }
    }

    private func giveBackRoomIfEmpty() async {
        guard let database, !isSyncing() else { return }
        _ = try? await database.giveBackRoomOfEmptyLibrary()
    }

    private func showProgress(_ text: String, _ step: Int, of total: Int) {
        guard !stopRequested else { return }
        importProgressText = text
        importFraction = total > 1 ? Double(step) / Double(total) : nil
    }

    /// For imports the user started and waits for: they can be stopped, and the screen stays on, because a locked
    /// iPhone gives the app only a few more seconds.
    private func whileTheUserWaits<T>(_ operation: @MainActor () async -> T) async -> T {
        let awake = UUID()
        SharedIdleTimerCoordinator.shared.acquire(token: awake)
        canStopImport = true
        let patience = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isLongImport = true }
        }
        defer {
            patience.cancel()
            isLongImport = false
            canStopImport = false
            SharedIdleTimerCoordinator.shared.release(token: awake)
        }
        return await operation()
    }

    private func importBackgroundTime() -> MobileBackgroundTime {
        MobileBackgroundTime("Import") { [weak self] in self?.cloudDownloadTask?.cancel() }
    }

    /// Asked before every file. When iOS gives the app no more time, the import goes on at the next visit.
    private func mayGoOn() async -> Bool {
        if backgroundTime?.isOver == true {
            await MobileBackgroundWork.waitUntilForeground()
            backgroundTime = importBackgroundTime()
        }
        return !stopRequested
    }

    /// Saves a long import on the way. Everything would be lost if iOS ended the app before the last song.
    /// Uses a monotonic `cursor` so an interleaved already-saved track (e.g. `giveFile`) or a transient SQLite
    /// write error never strands earlier unsaved tracks outside a fixed trailing window.
    @discardableResult
    private func saveOnTheWay(
        _ tracks: inout [Track],
        cursor: inout Int,
        in database: LibraryDatabase
    ) async -> [UUID] {
        let start = min(cursor, tracks.count)
        var unsavedIndices: [Int] = []
        unsavedIndices.reserveCapacity(Self.songsPerSave)
        for idx in start..<tracks.count where !savedTrackIDs.contains(tracks[idx].id) {
            unsavedIndices.append(idx)
        }
        guard unsavedIndices.count >= Self.songsPerSave else { return [] }
        let unsaved = unsavedIndices.map { tracks[$0] }
        guard (try? await database.upsertTracks(unsaved)) != nil else { return [] } // The end of the import tries again.
        let newlySavedIDs = unsaved.map(\.id)
        savedTrackIDs.formUnion(newlySavedIDs)
        // Their row in the library counts from now on. The lyrics of 50,000 songs would take hundreds of megabytes here.
        for idx in unsavedIndices {
            tracks[idx].lyricsPlain = nil
            tracks[idx].lyricsSyncedLRC = nil
            tracks[idx].waveformPeaks = []
        }
        cursor = tracks.count
        await forgetNotes(of: unsaved)
        return newlySavedIDs
    }

    /// The library has these songs now.
    private func forgetNotes(of tracks: [Track]) async {
        let notes = tracks.compactMap { openNotes.removeValue(forKey: $0.id) }
        guard !notes.isEmpty else { return }
        let copies = unsavedCopies
        await Task.detached(priority: .userInitiated) { notes.forEach(copies.remove) }.value
    }

    // MARK: - Songs an Import Left Behind

    /// Adds songs whose file reached the Music folder but not the library, because iOS ended the app in between.
    func addCopiesLeftBehind() async {
        let copies = unsavedCopies
        let musicDirectory = musicDirectoryURL
        await runSerializedImport {
            let leftovers = await Task.detached(priority: .utility) { copies.leftovers(in: musicDirectory) }.value
            guard let database, !leftovers.isEmpty else { return }
            await performAddLeftovers(leftovers, copies: copies, database: database)
        }
    }

    private func performAddLeftovers(
        _ leftovers: [UnsavedCopies.Leftover], copies: UnsavedCopies, database: LibraryDatabase
    ) async {
        defer {
            isImporting = false
            importProgressText = nil
        }
        var report = MobileImportReport()
        var tracks: [Track] = []
        var seenHashes = Set<String>()
        var namesInUse: Set<String>?
        leftoverLoop: for (index, leftover) in leftovers.enumerated() {
            guard await mayGoOn() else { break }
            let path = leftover.file.path
            do {
                if try await database.fetchTrack(filePath: path) != nil {
                    // It was saved, only the note stayed.
                    copies.remove(leftover.note)
                    continue
                }
            } catch {
                continue // The next start tries again.
            }
            isImporting = true
            showProgress(String(localized: "Importing \(index + 1) of \(leftovers.count)"), index, of: leftovers.count)
            let outcome = await importSingleFile(
                sourceURL: leftover.file, preferredFilename: leftover.file.lastPathComponent, database: database,
                inPlace: true, sourceID: nil, linkedRootURL: nil, seenHashes: &seenHashes
            )
            switch outcome {
            case .imported(var track):
                track.filePath = path
                openNotes[track.id] = leftover.note
                tracks.append(track)
            case .duplicate(let existing):
                // The same music was added another way since. A song without a hash is one of `tracks`.
                if namesInUse == nil { namesInUse = await namesInMusicFolder(database) }
                if let namesInUse, !namesInUse.contains(leftover.file.lastPathComponent) {
                    let others = existing.contentSHA256 == nil ? tracks.map(\.filePath) : [existing.filePath]
                    await removeSpareCopy(leftover.file, others: others)
                }
                copies.remove(leftover.note)
            case .refused(let reason), .failed(let reason):
                report.failedItems.append(retainForRetry(
                    leftover.file, reason: reason, filename: leftover.file.lastPathComponent
                ))
                copies.remove(leftover.note)
            case .outOfSpace(let reason, let isVolumeExhausted):
                report.failedItems.append(retainForRetry(
                    leftover.file, reason: reason, filename: leftover.file.lastPathComponent
                ))
                copies.remove(leftover.note)
                if isVolumeExhausted {
                    for rest in leftovers.dropFirst(index + 1) {
                        report.failedItems.append(
                            MobileImportFailedItem(filename: rest.file.lastPathComponent, reason: reason, stagedFilePath: nil)
                        )
                    }
                    break leftoverLoop
                }
            }
        }
        guard !tracks.isEmpty || !report.failedItems.isEmpty else { return }
        await finishBatch(tracks, report: report, database: database, managedCopies: Set(tracks.map(\.id)))
    }

    /// The files songs in the library use, whatever the path to the Music folder was when they were saved: it changes
    /// with an update of the app. Nil when the library could not be read.
    private func namesInMusicFolder(_ database: LibraryDatabase) async -> Set<String>? {
        guard let songs = try? await database.fetchAllTracks() else { return nil }
        let folder = "/\(musicDirectoryURL.lastPathComponent)/"
        return await Task.detached(priority: .utility) {
            var names = Set<String>()
            for song in songs {
                guard let range = song.filePath.range(of: folder, options: .backwards) else { continue }
                names.insert(String(song.filePath[range.upperBound...]))
            }
            return names
        }.value
    }

    private func removeSpareCopy(_ copy: URL, others: [String]) async {
        await Task.detached(priority: .utility) {
            for other in others {
                // Reading a song that is only in iCloud would wait for its download.
                guard !Self.isOnlyInCloud(URL(fileURLWithPath: other)), UnsavedCopies.isSpare(copy, of: other) else { continue }
                try? FileManager.default.removeItem(at: copy)
                return
            }
        }.value
    }

    // MARK: - Files, Linked Folders & Open in SonoKeep

    /// Imports individual audio files or recursively scans selected folders.
    /// When `linkFolderIfPossible` is true, folders are linked in place via security-scoped bookmarks whenever
    /// the storage provider permits persistent access, falling back cleanly to copying into `musicDirectoryURL`.
    public func importFileURLs(_ urls: [URL], linkFolderIfPossible: Bool) async {
        guard !urls.isEmpty else { return }
        await runSerializedImport {
            await whileTheUserWaits {
                await performImportFileURLs(urls, linkFolderIfPossible: linkFolderIfPossible)
            }
        }
    }

    /// Adds a file that was opened from another app, and returns its song. The library may have had it before.
    func addOpenedFile(_ url: URL) async -> Track? {
        await importFileURLs([url], linkFolderIfPossible: false)
        // Before another import writes its own report.
        let isRefused = (lastImportReport?.refusedCount ?? 0) > 0
        guard let database else { return nil }
        let hash = await Task.detached(priority: .userInitiated) {
            LinkedFoldersStore.withSecurityScopedAccess(to: url) { try? SyncSHA256.hashFile(at: $0) }
        }.value
        var song: Track?
        if let hash { song = try? await database.fetchTrack(contentSHA256: hash) }
        if isHandedOver(url) {
            let isInMusic = if let song { await hasOwnFile(song) } else { false }
            await runSerializedImport { letGoOfHandedOverFile(url, isKept: isInMusic || isRefused) }
        }
        return song
    }

    /// iOS copies a song from Mail, AirDrop or another app's "Open in" into this folder and leaves it to SonoKeep to
    /// delete it. Nobody else can: the folder is not to be seen in Files.
    var handedOverDirectoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Inbox", isDirectory: true)

    private func isHandedOver(_ url: URL) -> Bool {
        guard let folder = handedOverDirectoryURL else { return false }
        return url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
    }

    /// A song whose file is gone needs the one that was handed over, for example when there was no space for it.
    private func hasOwnFile(_ song: Track) async -> Bool {
        if song.cueTrackNumber != nil { return true }
        return await !hasLostItsFile(song)
    }

    /// The library has its own copy, or can't use the file. Otherwise it waits under "Files to Try Again".
    private func letGoOfHandedOverFile(_ url: URL, isKept: Bool) {
        if isKept {
            try? FileManager.default.removeItem(at: url)
        } else {
            _ = retainForRetry(url, reason: "", filename: url.lastPathComponent)
        }
        retryableFileCount = stagedFiles(in: retryDirectory).count
    }

    /// Copies that stayed because iOS ended the app before the song was added. A file that arrived a moment ago is just
    /// being opened.
    func clearHandedOverFiles(olderThan age: TimeInterval = 3_600) async {
        guard acceptsSharedFiles, let database, let folder = handedOverDirectoryURL else { return }
        await runSerializedImport {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.addedToDirectoryDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]
            )) ?? []
            for file in files {
                let values = try? file.resourceValues(forKeys: [.addedToDirectoryDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true, let added = values?.addedToDirectoryDate,
                      Date().timeIntervalSince(added) >= age, await mayGoOn() else { continue }
                let hash = await Task.detached(priority: .utility) { try? SyncSHA256.hashFile(at: file) }.value
                guard let hash else { continue }
                do {
                    let song = try await database.fetchTrack(contentSHA256: hash)
                    let isKept = if let song { await hasOwnFile(song) } else { false }
                    letGoOfHandedOverFile(file, isKept: isKept)
                } catch {
                    continue // The next start tries again.
                }
            }
        }
    }

    private func performImportFileURLs(_ urls: [URL], linkFolderIfPossible: Bool) async {
        guard let database else {
            var report = MobileImportReport()
            report.failedItems = urls.map {
                MobileImportFailedItem(filename: $0.lastPathComponent, reason: String(localized: "Your library could not be opened. Close SonoKeep and open it again."), stagedFilePath: nil)
            }
            applyFinishedReport(report, imported: [])
            return
        }

        isImporting = true
        importProgressText = String(localized: "Preparing import")
        lastRefusalMessage = nil
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var newlyImportedTracks: [Track] = []
        var flushCursor = 0
        var managedCopies = Set<UUID>()
        var seenHashes = Set<String>()
        var changedKnownSongs = false

        for (index, rawURL) in urls.enumerated() {
            guard await mayGoOn() else {
                report.wasStopped = true
                break
            }
            let isDir: Bool = LinkedFoldersStore.withSecurityScopedAccess(to: rawURL) { scopedURL in
                (try? scopedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            }

            if isDir {
                if linkFolderIfPossible {
                    let folders = linkedFoldersStore
                    let linkResult = await Task.detached(priority: .userInitiated) { folders.linkFolder(at: rawURL) }.value
                    switch linkResult {
                    case .linked(let record, let resolvedURL):
                        for other in folders.allRecords() where other.id != record.id {
                            // Another folder may have had this path until now. Its songs go with it.
                            let old = try? await database.fetchSource(id: other.id)
                            if await follow(other, from: old?.rootPath, in: database) { changedKnownSongs = true }
                        }
                        let known = try? await database.fetchSource(id: record.id)
                        _ = await follow(record, from: known?.rootPath, in: database)
                        try? await database.upsertSource(record.asLibrarySource())
                        // Choosing the folder again asks for all of its songs, also for those removed from the library.
                        RemovedLinkedSongs.forget(folder: record.id, under: record.rootPath)
                        let folderResult = await scanDirectory(
                            at: resolvedURL,
                            database: database,
                            inPlace: true,
                            sourceID: record.id,
                            linkedRootURL: resolvedURL,
                            downloadsFromICloud: true,
                            seenHashes: &seenHashes
                        )
                        report.hasUnreadFolder = report.hasUnreadFolder || folderResult.hasUnreadFolder
                        report.importedCount += folderResult.report.importedCount
                        report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                        report.refusedCount += folderResult.report.refusedCount
                        report.failedCount += folderResult.report.failedCount
                        report.failedItems.append(contentsOf: folderResult.report.failedItems)
                        report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                        report.stillInCloudCount += folderResult.report.stillInCloudCount
                        report.wasStopped = report.wasStopped || folderResult.report.wasStopped
                        newlyImportedTracks.append(contentsOf: folderResult.tracks)
                        if !folderResult.refreshedTrackIDs.isEmpty { changedKnownSongs = true }
                        let found = await findAgain(folderResult.duplicatePaths, in: record, database: database)
                        report.duplicatesSkipped -= found.count
                        newlyImportedTracks.append(contentsOf: found)

                        let totalInSource = (try? await database.fetchScanManifest(sourceID: record.id).values.reduce(0) { $0 + $1.count }) ?? folderResult.totalKnownTrackCount
                        linkedFoldersStore.updateScanStats(
                            id: record.id,
                            trackCount: max(totalInSource, folderResult.totalKnownTrackCount),
                            isAvailable: true
                        )
                        if let refreshed = linkedFoldersStore.record(id: record.id) {
                            try? await database.upsertSource(refreshed.asLibrarySource())
                        }
                        linkedFolders = linkedFoldersStore.allRecords()

                    case .fallbackToCopy(let reason):
                        let folderResult = await scanDirectory(
                            at: rawURL,
                            database: database,
                            inPlace: false,
                            sourceID: nil,
                            linkedRootURL: nil,
                            downloadsFromICloud: true,
                            seenHashes: &seenHashes
                        )
                        report.hasUnreadFolder = report.hasUnreadFolder || folderResult.hasUnreadFolder
                        report.importedCount += folderResult.report.importedCount
                        report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                        report.refusedCount += folderResult.report.refusedCount
                        report.failedCount += folderResult.report.failedCount
                        report.failedItems.append(contentsOf: folderResult.report.failedItems)
                        report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                        report.stillInCloudCount += folderResult.report.stillInCloudCount
                        report.wasStopped = report.wasStopped || folderResult.report.wasStopped
                        // It says that the files were copied.
                        if !folderResult.tracks.isEmpty { report.linkedFolderFallbackNotice = reason }
                        managedCopies.formUnion(folderResult.tracks.map(\.id))
                        newlyImportedTracks.append(contentsOf: folderResult.tracks)
                    }
                } else {
                    let folderResult = await scanDirectory(
                        at: rawURL,
                        database: database,
                        inPlace: false,
                        sourceID: nil,
                        linkedRootURL: nil,
                        downloadsFromICloud: true,
                        seenHashes: &seenHashes
                    )
                    report.hasUnreadFolder = report.hasUnreadFolder || folderResult.hasUnreadFolder
                    report.importedCount += folderResult.report.importedCount
                    report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                    report.refusedCount += folderResult.report.refusedCount
                    report.failedCount += folderResult.report.failedCount
                    report.failedItems.append(contentsOf: folderResult.report.failedItems)
                    report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                    report.stillInCloudCount += folderResult.report.stillInCloudCount
                    report.wasStopped = report.wasStopped || folderResult.report.wasStopped
                    managedCopies.formUnion(folderResult.tracks.map(\.id))
                    newlyImportedTracks.append(contentsOf: folderResult.tracks)
                }
            } else {
                if urls.count > 1 {
                    showProgress(String(localized: "Importing \(index + 1) of \(urls.count)"), index, of: urls.count)
                }
                if Self.isOnlyInCloud(rawURL) {
                    showProgress(String(localized: "Downloading \(index + 1) of \(urls.count) from iCloud"),
                                 index, of: urls.count)
                    guard await fetchFromCloud(rawURL) else {
                        if stopRequested {
                            report.wasStopped = true
                            break
                        }
                        report.stillInCloudCount += 1
                        continue
                    }
                }
                let alreadyInMusicDir = rawURL.resolvingSymlinksInPath().standardizedFileURL.path
                    .hasPrefix(musicDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path + "/")
                let outcome = await importSingleFileWithSecurityScope(
                    sourceURL: rawURL,
                    preferredFilename: rawURL.lastPathComponent,
                    database: database,
                    inPlace: alreadyInMusicDir,
                    sourceID: nil,
                    linkedRootURL: nil,
                    seenHashes: &seenHashes
                )
                if !alreadyInMusicDir, case .imported(let track) = outcome { managedCopies.insert(track.id) }
                applySingleOutcome(outcome, filename: rawURL.lastPathComponent, to: &report, newlyImported: &newlyImportedTracks)
                await saveOnTheWay(&newlyImportedTracks, cursor: &flushCursor, in: database)
                if case .outOfSpace(let reason, true) = outcome {
                    for rest in urls.dropFirst(index + 1) {
                        report.failedCount += 1
                        report.failedItems.append(
                            MobileImportFailedItem(filename: rest.lastPathComponent, reason: reason, stagedFilePath: nil)
                        )
                    }
                    break
                }
            }
        }

        await finishBatch(
            newlyImportedTracks, report: report, database: database,
            managedCopies: managedCopies, removedTracks: changedKnownSongs
        )
    }

    /// Re-scans every linked folder when the app comes back, to discover newly added files without copying.
    /// It never downloads anything the user did not ask for.
    public func rescanLinkedFolders() async {
        await runSerializedImport {
            await performRescanLinkedFolders(downloadsFromICloud: false)
        }
    }

    /// The same because the user asked for it: new songs that are only in iCloud are downloaded.
    public func rescanLinkedFoldersNow() async {
        await runSerializedImport {
            await whileTheUserWaits {
                await performRescanLinkedFolders(downloadsFromICloud: true)
            }
        }
    }

    private func performRescanLinkedFolders(downloadsFromICloud: Bool) async {
        guard let database else { return }
        let currentFolders = linkedFoldersStore.allRecords()
        guard !currentFolders.isEmpty else { return }

        isImporting = true
        importProgressText = String(localized: "Scanning linked folders")
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var newlyImportedTracks: [Track] = []
        var removedAnyTracks = false
        var updatedOfflineState = false
        var seenHashes = Set<String>()
        // Removed at the end: a song missing in one folder may have been moved to the next one.
        var missingTrackIDs: [UUID] = []
        // One of them may be a file in another folder that could not be read just now.
        var missingSongs: [TrackScanFingerprint] = []
        var unreadableNames = Set<String>()
        var unreadableSizes = Set<Int64>()
        var otherPlaces: [UUID: SongPlace] = [:]
        var sawEveryFolder = true

        let knownSources = (try? await database.fetchSources()) ?? []
        let awayFolders = Set(knownSources.filter { !$0.isOnline }.map(\.id))
        let knownRoots = Dictionary(knownSources.map { ($0.id, $0.rootPath) }, uniquingKeysWith: { first, _ in first })
        let folders = linkedFoldersStore
        for record in currentFolders {
            guard await mayGoOn() else {
                report.wasStopped = true
                break
            }
            showProgress(String(localized: "Scanning \(record.displayName)"), 0, of: 0)
            // Asking for a folder on a server or in a cloud app can take seconds, and the screen must not wait for it.
            let found = await Task.detached(priority: .userInitiated) { () -> ResolvedLinkedFolder? in
                guard let resolved = folders.resolve(record: record), Self.canReadFolder(resolved.url) else { return nil }
                return resolved
            }.value
            guard let resolved = found else {
                sawEveryFolder = false
                if await setSource(record.id, isOffline: true, in: database) { updatedOfflineState = true }
                linkedFoldersStore.updateScanStats(id: record.id, trackCount: record.lastTrackCount, isAvailable: false)
                continue
            }

            // The drive is back, and all of its songs with it. In a folder that was there all the time a song can still be
            // away, because it is only in iCloud. Each of them came back here and went again with every start of the app.
            if awayFolders.contains(record.id), await setSource(record.id, isOffline: false, in: database) {
                updatedOfflineState = true
            }

            let newRoot = resolved.record.rootPath
            if await follow(resolved.record, from: knownRoots[record.id], in: database) { updatedOfflineState = true }

            let existingManifest = (try? await database.fetchScanManifest(sourceID: record.id)) ?? [:]
            let folderResult = await scanDirectory(
                at: resolved.url,
                database: database,
                inPlace: true,
                sourceID: record.id,
                linkedRootURL: resolved.url,
                existingManifest: existingManifest,
                downloadsFromICloud: downloadsFromICloud,
                seenHashes: &seenHashes
            )

            report.importedCount += folderResult.report.importedCount
            report.duplicatesSkipped += folderResult.report.duplicatesSkipped
            report.refusedCount += folderResult.report.refusedCount
            report.failedCount += folderResult.report.failedCount
            report.failedItems.append(contentsOf: folderResult.report.failedItems)
            report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
            report.stillInCloudCount += folderResult.report.stillInCloudCount
            report.wasStopped = report.wasStopped || folderResult.report.wasStopped
            newlyImportedTracks.append(contentsOf: folderResult.tracks)
            unreadableNames.formUnion(folderResult.unreadableNames)
            unreadableSizes.formUnion(folderResult.unreadableSizes)
            for (id, path) in folderResult.duplicatePaths {
                otherPlaces[id] = SongPlace(path: path, rootPath: newRoot, sourceID: record.id)
            }
            // The drive can be pulled out, or its server go away, in the middle of the scan.
            let isStillThere = await Task.detached(priority: .userInitiated) { Self.canReadFolder(resolved.url) }.value
            if folderResult.isIncomplete || !isStillThere { sawEveryFolder = false }

            // Mark evicted iCloud Drive placeholders (`*.icloud` / `.notDownloaded`) offline instead of
            // deleting them from SQLite so play counts, ratings, playlists, and bookmarks are preserved.
            // The same goes for a folder that could not be read completely: missing is not the same as deleted.
            var evictedTrackIDs: [UUID] = []
            var staleTrackIDs: [UUID] = []
            for (path, fingerprints) in existingManifest where !folderResult.discoveredPaths.contains(path) {
                let isUncertain = folderResult.isIncomplete || !isStillThere || folderResult.evictedPaths.contains(path)
                for known in fingerprints where !folderResult.refreshedTrackIDs.contains(known.id) {
                    if isUncertain || folderResult.mayBeUnreadable(known) {
                        evictedTrackIDs.append(known.id)
                    } else {
                        staleTrackIDs.append(known.id)
                        missingSongs.append(known)
                    }
                }
            }
            // "01.mp3" was deleted and "02.mp3" has its name now. The first song played the music of the second.
            // A file that is only in iCloud may be its own, whatever name it has.
            for known in folderResult.displacedSongs where !folderResult.refreshedTrackIDs.contains(known.id) {
                if folderResult.isIncomplete || !isStillThere || !folderResult.evictedPaths.isEmpty
                    || folderResult.mayBeUnreadable(known) {
                    evictedTrackIDs.append(known.id)
                } else {
                    staleTrackIDs.append(known.id)
                    missingSongs.append(known)
                }
            }
            if !folderResult.refreshedTrackIDs.isEmpty { updatedOfflineState = true }
            let alreadyAway = Set(existingManifest.values.joined().filter(\.isOffline).map(\.id))
            if await markOffline(evictedTrackIDs.filter { !alreadyAway.contains($0) }, in: database) { updatedOfflineState = true }
            let backAgain = alreadyAway.subtracting(evictedTrackIDs).subtracting(staleTrackIDs)
                .subtracting(folderResult.refreshedTrackIDs)
            if await markOffline(Array(backAgain), isOffline: false, in: database) { updatedOfflineState = true }
            missingTrackIDs.append(contentsOf: staleTrackIDs)
            if !isStillThere {
                try? await database.markSourceOffline(sourceID: record.id, isOffline: true)
                updatedOfflineState = true
            }

            let knownCount = existingManifest.values.reduce(0) { $0 + $1.count }
            let remainingExisting = knownCount - staleTrackIDs.count
            let updatedTotal = remainingExisting + folderResult.tracks.count
            linkedFoldersStore.updateScanStats(id: record.id, trackCount: updatedTotal, isAvailable: isStillThere)
            if let refreshed = linkedFoldersStore.record(id: record.id) {
                try? await database.upsertSource(refreshed.asLibrarySource())
            }
        }

        if !missingTrackIDs.isEmpty {
            if report.wasStopped || !sawEveryFolder {
                // The folders that were not looked at, or not completely, may have them.
                if await markOffline(missingTrackIDs, in: database) { updatedOfflineState = true }
            } else {
                let doubtful = Set(missingSongs.filter { known in
                    otherPlaces[known.id] == nil && (unreadableSizes.contains(known.fileSize)
                        || unreadableNames.contains(URL(fileURLWithPath: known.filePath).lastPathComponent))
                }.map(\.id))
                if await markOffline(Array(doubtful), in: database) { updatedOfflineState = true }
                let gone = missingTrackIDs.filter { !doubtful.contains($0) }
                await removeMissingSongs(gone, otherPlaces: otherPlaces, database: database)
                removedAnyTracks = true
            }
        }

        linkedFolders = linkedFoldersStore.allRecords()
        if !downloadsFromICloud {
            // Nobody asked for this scan. The files it leaves out are the same ones every time the app is opened, so
            // it only speaks about new songs, and the last import stays on its page.
            report = MobileImportReport()
            if newlyImportedTracks.isEmpty {
                if removedAnyTracks || updatedOfflineState {
                    NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
                }
                return
            }
        }
        if !newlyImportedTracks.isEmpty || report != MobileImportReport() || removedAnyTracks || updatedOfflineState {
            await finishBatch(
                newlyImportedTracks,
                report: report,
                database: database,
                removedTracks: removedAnyTracks || updatedOfflineState
            )
        }
    }

    /// The songs keep everything when their folder was renamed or moved. Reading every file again would take hours.
    /// Returns whether any song has another path now.
    private func follow(_ folder: LinkedFolderRecord, from oldRoot: String?, in database: LibraryDatabase) async -> Bool {
        let newRoot = folder.rootPath
        guard let oldRoot, oldRoot != newRoot,
              let moved = try? await database.relocateSource(folder.asLibrarySource(), from: oldRoot) else { return false }
        RemovedLinkedSongs.follow(folder: folder.id, from: oldRoot, to: newRoot)
        NotificationCenter.default.post(name: .sonoKeepMobileFolderDidMove, object: nil,
                                        userInfo: ["from": oldRoot, "to": newRoot])
        return moved > 0
    }

    /// Songs of the library that were found in a folder the user chose, while their own file can't be found: the drive has
    /// another path now, and iOS no longer knows it by the old link. They stay the same songs, in the new place.
    private func findAgain(
        _ paths: [UUID: String], in folder: LinkedFolderRecord, database: LibraryDatabase
    ) async -> [Track] {
        guard !paths.isEmpty, let songs = try? await database.fetchTracks(ids: Array(paths.keys)) else { return [] }
        var places: [UUID: SongPlace] = [:]
        for song in songs {
            guard song.cueTrackNumber == nil, let path = paths[song.id] else { continue }
            let isLost: Bool
            if song.filePath == path { isLost = song.isOffline } else { isLost = await hasLostItsFile(song) }
            if isLost { places[song.id] = SongPlace(path: path, rootPath: folder.rootPath, sourceID: folder.id) }
        }
        guard let found = try? await move(Array(places.keys), to: places, in: database) else { return [] }
        savedTrackIDs.formUnion(found.map(\.id))
        return found
    }

    private func hasLostItsFile(_ song: Track) async -> Bool {
        let folders = linkedFoldersStore
        let music = musicDirectoryURL
        return await Task.detached(priority: .userInitiated) {
            let access = folders.beginSecurityScopedAccess(forFilePath: song.filePath)
            defer { access?() }
            let file = MobileTrackPathResolver.resolveFileURL(for: song, musicDirectoryURL: music, linkedFolders: folders)
            return file == nil && !Self.isOnlyInCloud(URL(fileURLWithPath: song.filePath))
        }.value
    }

    /// Where the same music was found while the song's own file was missing.
    private struct SongPlace: Sendable {
        let path: String
        let rootPath: String
        let sourceID: UUID
    }

    private nonisolated static func canReadFolder(_ url: URL) -> Bool {
        LinkedFoldersStore.withSecurityScopedAccess(to: url) { scopedURL in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: scopedURL.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
                && FileManager.default.isReadableFile(atPath: scopedURL.path)
        }
    }

    /// Marks a whole folder as away or there again. Returns whether that changed any song: the lists on screen were
    /// loaded before the scan and have to hear about it.
    private func setSource(_ id: UUID, isOffline: Bool, in database: LibraryDatabase) async -> Bool {
        let before = (try? await database.fetchLibraryStats())?.offlineTrackCount
        try? await database.markSourceOffline(sourceID: id, isOffline: isOffline)
        return (try? await database.fetchLibraryStats())?.offlineTrackCount != before
    }

    /// Songs that can't be found now keep their hearts, ratings, plays and playlists. Returns whether anything changed.
    private func markOffline(_ ids: [UUID], isOffline: Bool = true, in database: LibraryDatabase) async -> Bool {
        guard !ids.isEmpty else { return false }
        let changed = try? await database.changeMobileTracks(ids) { track in
            guard track.isOffline != isOffline else { return false }
            track.isOffline = isOffline
            return true
        }
        return changed?.isEmpty == false
    }

    /// Every folder was read completely. A song that was moved from one linked folder to another stays the same song.
    private func removeMissingSongs(
        _ ids: [UUID], otherPlaces: [UUID: SongPlace], database: LibraryDatabase
    ) async {
        let movedIDs = ids.filter { otherPlaces[$0] != nil }
        _ = try? await move(movedIDs, to: otherPlaces, in: database)
        let goneIDs = ids.filter { otherPlaces[$0] == nil }
        if !goneIDs.isEmpty { try? await database.deleteTracks(ids: goneIDs) }
    }

    private func move(_ ids: [UUID], to places: [UUID: SongPlace], in database: LibraryDatabase) async throws -> [Track] {
        guard !ids.isEmpty else { return [] }
        return try await database.changeMobileTracks(ids) { track in
            guard let place = places[track.id] else { return false }
            track.filePath = place.path
            track.sourceID = place.sourceID
            if place.path.hasPrefix(place.rootPath + "/") {
                track.relativePath = String(place.path.dropFirst(place.rootPath.count + 1))
            }
            track.isOffline = false
            return true
        }
    }

    /// Removes a linked folder bookmark and optionally removes its indexed tracks from the library database.
    public func unlinkFolder(id: UUID, removeTracks: Bool = true) async {
        // After a running scan. It could not save what it found any more, not even the songs of other folders.
        await runSerializedImport {
            if let database {
                do {
                    if removeTracks, await !handOverSongs(of: id, in: database) { throw MobileMusicError.busy }
                    try await database.deleteSource(id: id, deleteTracks: removeTracks)
                } catch {
                    // The folder stays linked: without it, its songs would stay in the library and could not be played.
                    lastImportSummary = String(localized: "Couldn’t save to the library.")
                    return
                }
            }
            linkedFoldersStore.remove(id: id)
            linkedCopies.save([:], folder: id)
            linkedFolders = linkedFoldersStore.allRecords()
            RemovedLinkedSongs.handOver(from: id, to: linkedFolders)
            if removeTracks, let database {
                if (try? await database.fetchTrackCount()) == 0 {
                    forgetLastResult()
                    await giveBackRoomIfEmpty()
                }
                NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
            }
        }
    }

    /// One linked folder can lie inside another. Songs that are still in a linked folder stay in the library with their
    /// hearts, ratings and playlists: without this they would leave now and come back as new songs with the next scan.
    /// Returns false when that could not be saved. Then the folder stays linked, so that nothing is lost.
    private func handOverSongs(of id: UUID, in database: LibraryDatabase) async -> Bool {
        let folders = linkedFoldersStore.allRecords()
        guard let root = folders.first(where: { $0.id == id })?.rootPath else { return true }
        let others = folders.filter {
            $0.id != id && ($0.rootPath.hasPrefix(root + "/") || root.hasPrefix($0.rootPath + "/"))
        }
        guard !others.isEmpty else { return true }
        do {
            var owners: [UUID: LinkedFolderRecord] = [:]
            for (path, songs) in try await database.fetchScanManifest(sourceID: id) {
                guard let folder = others.first(where: { path.hasPrefix($0.rootPath + "/") }) else { continue }
                for song in songs { owners[song.id] = folder }
            }
            let owned = owners
            try await database.changeMobileTracks(Array(owned.keys)) { track in
                guard let folder = owned[track.id] else { return false }
                track.sourceID = folder.id
                track.relativePath = String(track.filePath.dropFirst(folder.rootPath.count + 1))
                return true
            }
            for folder in others {
                let added = owned.values.reduce(0) { $0 + ($1.id == folder.id ? 1 : 0) }
                guard added > 0 else { continue }
                linkedFoldersStore.updateScanStats(
                    id: folder.id, trackCount: folder.lastTrackCount + added,
                    isAvailable: folder.isCurrentlyAvailable, scannedAt: folder.lastScannedAt ?? Date()
                )
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Sample Music

    nonisolated static let flightPackID = "audio.sonokeep.listening-room"

    /// Preserve the original, explicitly requested sample library and its classical
    /// metadata. A preview always keeps the actual seven files that were auditioned.
    public func importSampleMusic() async {
        _ = try? await keepFlight(nil)
    }

    /// The page that asked for the songs may be closed when it fails, so "Add Music" can say it too.
    @discardableResult
    func keepFlight(
        _ flight: ListeningFlight?, onStep: @escaping @MainActor @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> FlightReceipt {
        do {
            return try await addFlight(flight, onStep: onStep)
        } catch {
            lastImportSummary = error is CancellationError
                ? String(localized: "Stopped before the end.") : error.plainText
            throw error
        }
    }

    private func addFlight(
        _ flight: ListeningFlight?, onStep: @escaping @MainActor @Sendable (Int, Int) -> Void
    ) async throws -> FlightReceipt {
        try await runSerializedImport {
            try Task.checkCancellation()
            guard let database else { throw MobileMusicError.busy }
            isImporting = true
            importProgressText = wm("flight.preparing")
            lastRefusalMessage = nil
            canStopImport = true
            defer {
                sampleTask = nil
                canStopImport = false
                isImporting = false
                importProgressText = nil
            }
            let root = musicDirectoryURL.appendingPathComponent("ListeningRoom-v1", isDirectory: true)
            let task = Task.detached(priority: .userInitiated) {
                try await Self.stageFlight(flight, root: root, database: database) { [weak self] step, total in
                    await self?.showProgress(String(localized: "Importing \(step) of \(total)"), step - 1, of: total)
                    await onStep(step, total)
                }
            }
            sampleTask = task
            let (receipt, added) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            applyFinishedReport(MobileImportReport(duplicatesSkipped: receipt.entries.count - added.count), imported: added)
            return receipt
        }
    }

    private nonisolated static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// Removes the sample songs of an attempt that iOS cut off by ending the app: files without a song in the library,
    /// which would take up space for good. Every attempt has a folder of its own with a UUID as its name.
    private nonisolated static func removeInterruptedAttempts(
        in root: URL, prior: FlightReceipt?, database: LibraryDatabase
    ) async {
        let fm = FileManager.default
        let known = Set((prior?.entries ?? []).map { folderName(ofFileAt: $0.filePath) })
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        let suspects = names.filter { UUID(uuidString: $0) != nil && !known.contains($0) }
        guard !suspects.isEmpty, let songs = try? await database.fetchAllTracks() else { return }
        // The name of the folder and not its path: the path of the Music folder changes with an update of the app.
        let used = Set(songs.map { folderName(ofFileAt: $0.filePath) })
        for name in suspects where !used.contains(name) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(atPath: folder.path),
                  files.allSatisfy({ $0.hasSuffix(".wav") || $0.hasSuffix(".lrc") }) else { continue }
            try? fm.removeItem(at: folder)
        }
    }

    private nonisolated static func folderName(ofFileAt path: String) -> String {
        URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
    }

    private nonisolated static func stageFlight(_ requested: ListeningFlight?, root: URL,
                                                database: LibraryDatabase,
                                                onStep: @Sendable (Int, Int) async -> Void) async throws -> (FlightReceipt, [Track]) {
        let fm = FileManager.default
        let prior = try await database.fetchFlightReceipt(packID: flightPackID)
        let version = requested?.revision ?? prior?.packRevision ?? 0
        let flight: ListeningFlight?
        if version == 0 { flight = nil }
        else if let requested { flight = requested }
        else { flight = try await ListeningFlightPack.load() }
        let legacy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: legacy) }
        let inputs: [URL]
        if let flight { inputs = flight.tracks.map { URL(fileURLWithPath: $0.filePath) } }
        else {
            try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
            inputs = try SampleMusicGenerator().generateSampleLibrary(in: legacy).flatMap(\.audioFileURLs)
        }
        guard inputs.count == 7 else { throw MobileMusicError.invalid }
        let source = LibrarySource(id: prior?.sourceID ?? UUID(), name: wm("flight.title"),
                                   rootPath: root.path, watchEnabled: false)
        await removeInterruptedAttempts(in: root, prior: prior, database: database)
        let attempt = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var created: [URL] = []
        var committed = false
        defer {
            if !committed {
                for url in created { try? fm.removeItem(at: url) }
                if (try? fm.contentsOfDirectory(atPath: attempt.path))?.isEmpty == true {
                    try? fm.removeItem(at: attempt)
                }
            }
        }
        var entries: [FlightReceiptEntry] = []
        var rows: [Track] = [], added: [Track] = []
        var art: [String: CachedArtwork] = [:]
        var measurements: [MapMeasurementRecord] = []
        var features: [SonicFeaturesRecord] = []
        for (i, input) in inputs.enumerated() {
            try Task.checkCancellation()
            await onStep(i + 1, inputs.count)
            let item = flight?.catalogue[i]
            let key = item?.key ?? "legacy.\(i)"
            let hash = try digest(input)
            guard item == nil || item?.sha256 == hash else { throw CocoaError(.fileReadCorruptFile) }
            let previous = prior?.entries.first { $0.catalogueKey == key && $0.contentDigest == hash }
            if let previous, let row = try await database.fetchTrack(id: previous.trackID) {
                let file = URL(fileURLWithPath: row.filePath)
                if !fm.fileExists(atPath: row.filePath), previous.isOwnedCopy,
                   file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") {
                    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: input, to: file)
                    created.append(file)
                }
                guard row.canListenLocally, try digest(file) == hash else { throw MobileMusicError.invalid }
                rows.append(row)
                entries.append(previous)
                continue
            }
            if let existing = try await database.fetchTrack(contentSHA256: hash),
               existing.canListenLocally, try digest(URL(fileURLWithPath: existing.filePath)) == hash {
                entries.append(FlightReceiptEntry(catalogueKey: key, trackID: existing.id,
                    filePath: existing.filePath, contentDigest: hash, isOwnedCopy: false, artworkHash: existing.artworkHash))
                rows.append(existing)
                continue
            }
            try fm.createDirectory(at: attempt, withIntermediateDirectories: true)
            let file = attempt.appendingPathComponent(key + ".wav")
            try fm.copyItem(at: input, to: file)
            created.append(file)
            let lrc = file.deletingPathExtension().appendingPathExtension("lrc")
            try fm.copyItem(at: input.deletingPathExtension().appendingPathExtension("lrc"), to: lrc)
            created.append(lrc)
            guard try digest(file) == hash else { throw CocoaError(.fileReadCorruptFile) }
            let parsed = try MetadataIO.readTrack(at: file, sourceID: source.id)
            var row = flight?.tracks[i] ?? parsed.track
            guard !row.title.isEmpty, row.effectiveDurationSeconds > 0 else { throw MobileMusicError.invalid }
            if try await database.fetchTrack(id: row.id) != nil { row.id = UUID() }
            row.dateAdded = Date()
            row.dateModified = parsed.track.dateModified
            row.filePath = file.path
            row.relativePath = attempt.lastPathComponent + "/" + file.lastPathComponent
            row.contentSHA256 = hash
            row.fileHash = hash
            row.lyricsSyncedLRC = try String(contentsOf: lrc, encoding: .utf8)
            row.isGapless = true
            row.albumType = "album"
            row.albumReleaseType = .album
            let bytes = item.flatMap { flight?.artwork[$0.artworkHash] } ?? parsed.artworks.first?.data
            guard let bytes, let dims = ArtworkManager.inspectImage(bytes) else { throw MobileMusicError.invalid }
            row.artworkHash = dims.sha256
            row.artworkWidth = dims.width
            row.artworkHeight = dims.height
            art[dims.sha256] = CachedArtwork(hash: dims.sha256, mimeType: dims.mimeType, width: dims.width,
                                             height: dims.height, data: bytes)
            if let item, let fp = flight?.fingerprints[item.trackID] {
                let analysis = try await SonicAnalysisEngine().analyze(track: row)
                let scalar = MapMeasurementWriter.record(from: fp, for: row)
                measurements.append(MapMeasurementWriter.record(from: analysis, for: row, existing: scalar))
                features.append(SonicFeaturesRecord(trackID: row.id, vector: analysis.vector.toBytes(),
                                                     bpm: analysis.measuredBPM))
            }
            entries.append(FlightReceiptEntry(catalogueKey: key, trackID: row.id, filePath: file.path,
                                              contentDigest: hash, artworkHash: row.artworkHash))
            rows.append(row)
            added.append(row)
        }
        try Task.checkCancellation()
        let payload = PreparedFlightImport(packID: flightPackID, packRevision: version, source: source,
            tracks: rows, artworkRecords: Array(art.values), entries: entries,
            mapMeasurements: measurements, sonicFeatures: features)
        let receipt = try await database.commitFlight(payload)
        committed = true
        return (receipt, added)
    }

    public func importFromAppleMusicLibrary() async -> (imported: Int, skippedDRMOrCloud: Int, message: String) {
        await runSerializedImport {
            await whileTheUserWaits {
                await performImportFromAppleMusicLibrary()
            }
        }
    }

    private func performImportFromAppleMusicLibrary() async -> (imported: Int, skippedDRMOrCloud: Int, message: String) {
        guard let database else {
            let msg = String(localized: "Your library could not be opened. Close SonoKeep and open it again.")
            lastImportSummary = msg
            return (0, 0, msg)
        }

        isImporting = true
        importProgressText = String(localized: "Checking Music app library")
        lastRefusalMessage = nil
        defer {
            isImporting = false
            importProgressText = nil
        }

        final class TrackCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [Track] = []
            private var failures: [MobileImportFailedItem] = []
            private var refusals: [String] = []
            func fail(_ item: MobileImportFailedItem) { lock.withLock { failures.append(item) } }
            func refuse(_ reason: String) { lock.withLock { refusals.append(reason) } }
            func report() -> MobileImportReport {
                lock.withLock {
                    var report = MobileImportReport(refusedCount: refusals.count, refusalMessages: refusals)
                    report.failedItems = failures
                    return report
                }
            }
            func append(_ track: Track) { lock.withLock { items.append(track) } }
            func all() -> [Track] { lock.withLock { items } }
            /// The song that the next file is for, because its own is gone. The songs come one after the other.
            private var lost: Track?
            func setLost(_ song: Track?) { lock.withLock { lost = song } }
            func takeLost() -> Track? { lock.withLock { defer { lost = nil }; return lost } }
        }
        let collector = TrackCollector()
        // Read once: each song of the Music app is asked about only once, before it is added.
        let knownSong = MusicAppSongs.lookup()

        let summary = await appleMusicImporter.importLocalSongs(
            progress: { [weak self] status, step, total in
                await self?.showProgress(status, step, of: total)
            },
            mayGoOn: { [weak self] in await self?.mayGoOn() ?? false },
            hasSong: { [weak self] persistentID in
                collector.setLost(nil)
                guard let id = knownSong(persistentID),
                      let song = try? await database.fetchTrack(id: id) else { return false }
                if await self?.hasOwnFile(song) ?? true { return true }
                collector.setLost(song)
                return false
            },
            didAdd: { persistentID in
                if let song = collector.all().last { MusicAppSongs.remember(persistentID, as: song.id) }
            },
            isAlreadyImported: { [weak self] exportedURL in
                let hash = await Task.detached(priority: .userInitiated) {
                    try? SyncSHA256.hashFile(at: exportedURL)
                }.value
                guard let hash, !hash.isEmpty,
                      let song = try? await database.fetchTrack(contentSHA256: hash) else { return false }
                if await self?.hasOwnFile(song) ?? true { return true }
                collector.setLost(song)
                return false
            },
            importExportedFile: { [weak self] exportedURL, suggestedFilename in
                guard let self else { return .failed(String(localized: "Importer unavailable.")) }
                let outcome = await self.importExportedAppleMusicFile(
                    exportedURL: exportedURL,
                    suggestedFilename: suggestedFilename,
                    lostSong: collector.takeLost(),
                    database: database
                )
                switch outcome {
                case .imported(let track):
                    do {
                        try await database.upsertTrack(track)
                        await self.forgetNotes(of: [track])
                        collector.append(track)
                        return .imported
                    } catch {
                        let failure = await self.retainForRetry(URL(fileURLWithPath: track.filePath),
                                                                reason: String(localized: "Couldn’t save this song to the library."),
                                                                filename: suggestedFilename)
                        collector.fail(failure)
                        return .failed(failure.reason)
                    }
                case .duplicate:
                    return .duplicate
                case .refused(let reason):
                    collector.refuse(reason)
                    return .refused(reason)
                case .failed(let reason), .outOfSpace(let reason, _):
                    collector.fail(MobileImportFailedItem(filename: suggestedFilename, reason: reason, stagedFilePath: nil))
                    return .failed(reason)
                }
            }
        )

        guard summary.hadAccess else {
            // Nothing was looked at. The page of the last import keeps its numbers.
            lastImportSummary = summary.message
            return (0, 0, summary.message)
        }
        let importedTracks = collector.all()
        var report = collector.report()
        report.duplicatesSkipped = summary.duplicatesSkipped
        let unidentified = summary.failed - report.failedItems.count - report.refusedCount
        for _ in 0..<max(0, unidentified) {
            report.failedItems.append(MobileImportFailedItem(
                filename: String(localized: "Song from the Music app"), reason: String(localized: "Couldn’t export this song."), stagedFilePath: nil
            ))
        }
        var classificationNotice: String?
        if !importedTracks.isEmpty {
            savedTrackIDs.formUnion(importedTracks.map(\.id))
            do {
                try await finalizeImportedTracks(importedTracks, in: database)
            } catch {
                // Each song was already committed. Only album classification failed.
                classificationNotice = String(localized: "Songs were added, but album details couldn’t be updated.")
            }
        }
        applyFinishedReport(report, imported: importedTracks)
        let stopNotice = stopRequested ? String(localized: "Stopped before the end.") : nil
        lastImportSummary = [summary.message, stopNotice, classificationNotice].compactMap { $0 }.joined(separator: " ")
        return (summary.imported, summary.skippedDRMOrCloud, summary.message)
    }

    /// - Parameter lostSong: the song of the library this file belongs to, when its own file is gone. No checksum tells
    ///   that, because iOS writes a new date into every file it exports.
    func importExportedAppleMusicFile(
        exportedURL: URL,
        suggestedFilename: String,
        lostSong: Track?,
        database: LibraryDatabase
    ) async -> SingleFileImportOutcome {
        if let lostSong {
            let hash = await Task.detached(priority: .userInitiated) { try? SyncSHA256.hashFile(at: exportedURL) }.value
            return await giveFile(
                exportedURL, named: suggestedFilename, inPlace: false, to: lostSong, checksum: hash, database: database
            )
        }
        var localSeen = Set<String>()
        return await importSingleFileWithSecurityScope(
            sourceURL: exportedURL,
            preferredFilename: suggestedFilename,
            database: database,
            inPlace: false,
            sourceID: nil,
            linkedRootURL: nil,
            seenHashes: &localSeen
        )
    }

    // MARK: - Browser Wi-Fi Transfer Server

    public func startWiFiTransferServer() async {
        if isWiFiTransferRunning, wifiServer != nil {
            return
        }

        wifiServerGeneration &+= 1
        let activeGeneration = wifiServerGeneration
        pendingWiFiServer?.stop()
        pendingWiFiServer = nil
        wifiTransferErrorMessage = nil

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWiFiTransfer-\(UUID().uuidString)", isDirectory: true)

        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            onFileReceived: { [weak self] stagedURL, originalFilename in
                guard let self else {
                    return .failed(reason: String(localized: "Import service is unavailable."))
                }
                return await self.handleIncomingWiFiFile(stagedURL: stagedURL, originalFilename: originalFilename)
            },
            onTransferRecorded: { [weak self] record in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.wifiTransfers.insert(record, at: 0)
                    if self.wifiTransfers.count > 200 {
                        self.wifiTransfers.removeLast(self.wifiTransfers.count - 200)
                    }
                    if case .refused(let reason) = record.status {
                        self.lastRefusalMessage = reason
                    }
                }
            },
            onReceiving: { [weak self] file in
                // In this order: the last call says that nothing is on its way any more.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    MainActor.assumeIsolated {
                        self.incomingWiFiFile = self.isWiFiTransferRunning ? file : nil
                    }
                }
            }
        )
        self.pendingWiFiServer = server
        isStartingWiFiTransfer = true

        do {
            let info = try await server.start(preferredPort: preferredWiFiPort)
            if let hook = onAfterWiFiServerStartAwaitForTesting {
                await hook()
            }
            guard !Task.isCancelled, self.wifiServerGeneration == activeGeneration, self.pendingWiFiServer === server else {
                server.stop()
                if self.pendingWiFiServer === server {
                    self.isStartingWiFiTransfer = false
                    self.pendingWiFiServer = nil
                }
                return
            }
            self.pendingWiFiServer = nil
            self.isStartingWiFiTransfer = false
            self.wifiServer = server
            self.wifiTransferURL = info.displayURL
            self.wifiLoopbackURL = info.loopbackURL
            self.wifiListeningPort = info.port
            self.wifiTransferPIN = info.sessionPIN
            self.isLocalWiFiAvailable = info.isLocalWiFi
            self.browserTransferReceipt = nil
            self.isWiFiTransferRunning = true
            self.wifiTransferErrorMessage = nil
        } catch {
            server.stop()
            if self.pendingWiFiServer === server {
                self.isStartingWiFiTransfer = false
                self.pendingWiFiServer = nil
            }
            guard !Task.isCancelled, self.wifiServerGeneration == activeGeneration else {
                return
            }
            self.isStartingWiFiTransfer = false
            self.wifiServer = nil
            self.wifiTransferURL = nil
            self.wifiLoopbackURL = nil
            self.wifiListeningPort = nil
            self.wifiTransferPIN = nil
            self.isWiFiTransferRunning = false
            let message = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Wi-Fi transfer could not start. Check that Wi-Fi is on, then try again.")
            )
            self.wifiTransferErrorMessage = message
            self.lastImportSummary = message
        }
    }

    /// The device joined another network or left it. The server goes on, but its address is a new one.
    func refreshWiFiTransferAddress(_ address: WiFiAddressResolver.ResolvedAddress = WiFiAddressResolver.currentLocalAddress()) {
        guard isWiFiTransferRunning, let port = wifiListeningPort else { return }
        let url = address.webAddress(port: port)
        if wifiTransferURL != url { wifiTransferURL = url }
        if isLocalWiFiAvailable != address.isLocalWiFi { isLocalWiFiAvailable = address.isLocalWiFi }
    }

    /// A window shows the page of the transfer, or is back on screen with it.
    func showWiFiTransfer(in window: UUID) {
        wifiTransferWindows.insert(window)
    }

    /// The page was closed or its window left the screen. Another window may still wait for an upload, and there is
    /// only one server for all of them.
    func hideWiFiTransfer(in window: UUID) {
        guard wifiTransferWindows.remove(window) != nil, wifiTransferWindows.isEmpty else { return }
        stopWiFiTransferServer()
    }

    public func stopWiFiTransferServer() {
        wifiServerGeneration &+= 1
        pendingWiFiServer?.stop()
        pendingWiFiServer = nil
        wifiServer?.stop()
        wifiServer = nil
        isStartingWiFiTransfer = false
        incomingWiFiFile = nil
        isWiFiTransferRunning = false
        wifiTransferURL = nil
        wifiLoopbackURL = nil
        wifiListeningPort = nil
        wifiTransferPIN = nil
        wifiTransferErrorMessage = nil
    }

    private func handleIncomingWiFiFile(stagedURL: URL, originalFilename: String) async -> WiFiUploadImportOutcome {
        await runSerializedImport {
            await performHandleIncomingWiFiFile(stagedURL: stagedURL, originalFilename: originalFilename)
        }
    }

    private func performHandleIncomingWiFiFile(stagedURL: URL, originalFilename: String) async -> WiFiUploadImportOutcome {
        guard let database else {
            let reason = String(localized: "Your library could not be opened. Close SonoKeep and open it again.")
            var report = MobileImportReport()
            report.failedItems.append(retainForRetry(stagedURL, reason: reason, filename: originalFilename))
            applyFinishedReport(report, imported: [], fromBrowser: true)
            return .failed(reason: reason)
        }

        var localSeen = Set<String>()
        let outcome = await importSingleFileWithSecurityScope(
            sourceURL: stagedURL,
            preferredFilename: originalFilename,
            database: database,
            inPlace: false,
            sourceID: nil,
            linkedRootURL: nil,
            seenHashes: &localSeen
        )

        var report = MobileImportReport()
        var tracks: [Track] = []
        applySingleOutcome(outcome, filename: originalFilename, to: &report, newlyImported: &tracks)
        switch outcome {
        case .imported(let track):
            do {
                try await finalizeImportedTracks([track], in: database)
            } catch {
                let reason = String(localized: "Couldn’t save this song to the library.")
                if !savedTrackIDs.contains(track.id) {
                    report.failedItems.append(retainForRetry(URL(fileURLWithPath: track.filePath),
                                                             reason: reason, filename: originalFilename))
                } else {
                    report.failedItems.append(MobileImportFailedItem(filename: originalFilename, reason: reason, stagedFilePath: nil))
                }
                applyFinishedReport(report, imported: [], fromBrowser: true)
                return .failed(reason: reason)
            }
            applyFinishedReport(report, imported: tracks, fromBrowser: true)
            lastImportSummary = String(localized: "Added \(track.displayTitle) over Wi-Fi.")
            return .imported(title: track.displayTitle, artist: track.artistDisplay)
        case .duplicate(let existing):
            applyFinishedReport(report, imported: [], fromBrowser: true)
            return .duplicate(existingTitle: existing.displayTitle)
        case .refused(let reason):
            applyFinishedReport(report, imported: [], fromBrowser: true)
            return .refused(reason: reason)
        case .failed(let reason):
            report.failedItems = [retainForRetry(stagedURL, reason: reason, filename: originalFilename)]
            applyFinishedReport(report, imported: [], fromBrowser: true)
            return .failed(reason: reason)
        case .outOfSpace(let reason, _):
            report.failedItems = [retainForRetry(stagedURL, reason: reason, filename: originalFilename)]
            applyFinishedReport(report, imported: [], fromBrowser: true)
            return .outOfSpace(reason: reason)
        }
    }

    // MARK: - Share Extension Inbox Ingestion

    /// Ingests all audio files queued in `MobileAppGroup.shareInboxDirectoryURL` by `SonoKeepShareExtension`.
    public func ingestShareExtensionInbox() async {
        guard acceptsSharedFiles else { return }
        await runSerializedImport {
            let files = stagedFiles(in: shareInboxDirectoryURL)
            guard !files.isEmpty else { return }
            await whileTheUserWaits { await processStagedFiles(files) }
        }
    }

    public func retryFailedImports() async {
        await runSerializedImport {
            let files = stagedFiles(in: retryDirectory)
            guard !files.isEmpty else { return }
            await whileTheUserWaits { await processStagedFiles(files) }
        }
    }

    /// The files that wait under "Files to Try Again".
    func failedFiles() -> [URL] { stagedFiles(in: retryDirectory) }

    /// Files that will never be readable would otherwise ask to be tried again for ever.
    /// Only those somebody was asked about: a shared file that failed since then is still to be tried again.
    func deleteFailedImports(_ asked: [URL]) async {
        let names = Set(asked.map(\.lastPathComponent))
        await runSerializedImport {
            for file in stagedFiles(in: retryDirectory) where names.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
            retryableFileCount = stagedFiles(in: retryDirectory).count
        }
    }

    // Enumerate only our private directories. A receipt is never authority to delete an arbitrary path.
    private func stagedFiles(in directory: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )) ?? []
        return entries.filter { url in
            !["tmp", "skpart", "json"].contains(url.pathExtension.lowercased())
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func retainForRetry(_ url: URL, reason: String, filename: String? = nil) -> MobileImportFailedItem {
        let fm = FileManager.default
        let name = filename.map { WiFiBrowserTransferServer.sanitizeFilename($0) }
            ?? Self.stripInboxTimestampPrefix(from: url.lastPathComponent)
        var retained: URL? = nil
        if url.deletingLastPathComponent().standardizedFileURL == retryDirectory.standardizedFileURL {
            retained = url
        } else {
            do {
                try fm.createDirectory(at: retryDirectory, withIntermediateDirectories: true)
                let destination = retryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8))__\(Self.shortName(name))")
                try fm.moveItem(at: url, to: destination)
                retained = destination
            } catch {
                // Report nil stagedFilePath so callers never reference a transient path that fails or disappears.
                retained = nil
            }
        }
        return MobileImportFailedItem(filename: name, reason: reason, stagedFilePath: retained?.path)
    }

    private func processStagedFiles(_ files: [URL]) async {
        guard !files.isEmpty else { return }
        isImporting = true
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var tracks: [Track] = []
        var flushCursor = 0
        var pendingImported: [(trackID: UUID, url: URL)] = []
        var pendingDuplicateURLs: [URL] = []
        var seenHashes = Set<String>()
        for (index, url) in files.enumerated() {
            guard await mayGoOn() else {
                report.wasStopped = true
                // The rest waits under "Files to Try Again" instead of starting by itself at the next visit.
                for rest in files[index...] { _ = retainForRetry(rest, reason: "") }
                break
            }
            showProgress(String(localized: "Importing shared file \(index + 1) of \(files.count)"), index, of: files.count)
            guard let database else {
                report.failedItems.append(retainForRetry(url, reason: String(localized: "Your library could not be opened. Close SonoKeep and open it again.")))
                continue
            }
            let name = Self.stripInboxTimestampPrefix(from: url.lastPathComponent)
            let outcome = await importSingleFileWithSecurityScope(
                sourceURL: url, preferredFilename: name, database: database, inPlace: false,
                sourceID: nil, linkedRootURL: nil, seenHashes: &seenHashes
            )
            switch outcome {
            case .failed(let reason):
                report.failedItems.append(retainForRetry(url, reason: reason))
            case .outOfSpace(let reason, _):
                report.failedItems.append(retainForRetry(url, reason: reason))
            case .refused:
                applySingleOutcome(outcome, filename: name, to: &report, newlyImported: &tracks)
                try? FileManager.default.removeItem(at: url)
            case .duplicate(let existing) where existing.contentSHA256 != nil:
                // A previously committed row already owns this content.
                report.duplicatesSkipped += 1
                try? FileManager.default.removeItem(at: url)
            case .duplicate:
                // A duplicate may refer to another item in this still-uncommitted transaction.
                pendingDuplicateURLs.append(url)
            case .imported(let track):
                tracks.append(track)
                if savedTrackIDs.contains(track.id) {
                    try? FileManager.default.removeItem(at: url)
                } else {
                    pendingImported.append((track.id, url))
                }
                let flushed = await saveOnTheWay(&tracks, cursor: &flushCursor, in: database)
                if !flushed.isEmpty {
                    let flushedSet = Set(flushed)
                    pendingImported.removeAll { entry in
                        if flushedSet.contains(entry.trackID) {
                            try? FileManager.default.removeItem(at: entry.url)
                            return true
                        }
                        return false
                    }
                    if flushCursor == tracks.count && !pendingDuplicateURLs.isEmpty {
                        report.duplicatesSkipped += pendingDuplicateURLs.count
                        for dupURL in pendingDuplicateURLs {
                            try? FileManager.default.removeItem(at: dupURL)
                        }
                        pendingDuplicateURLs.removeAll()
                    }
                }
            }
            if case .outOfSpace(let reason, true) = outcome {
                for rest in files.dropFirst(index + 1) {
                    let restName = Self.stripInboxTimestampPrefix(from: rest.lastPathComponent)
                    let existingRetryPath = rest.deletingLastPathComponent().standardizedFileURL == retryDirectory.standardizedFileURL
                        ? rest.path
                        : nil
                    report.failedItems.append(
                        MobileImportFailedItem(filename: restName, reason: reason, stagedFilePath: existingRetryPath)
                    )
                }
                break
            }
        }
        if let database {
            do {
                try await finalizeImportedTracks(tracks, in: database)
                report.duplicatesSkipped += pendingDuplicateURLs.count
                for entry in pendingImported { try? FileManager.default.removeItem(at: entry.url) }
                for dupURL in pendingDuplicateURLs { try? FileManager.default.removeItem(at: dupURL) }
            } catch {
                let kept = tracks.filter { savedTrackIDs.contains($0.id) }
                for track in tracks where !savedTrackIDs.contains(track.id) {
                    try? FileManager.default.removeItem(atPath: track.filePath)
                }
                let uncommittedURLs = pendingImported.map(\.url) + pendingDuplicateURLs
                report.failedItems += uncommittedURLs.map { retainForRetry($0, reason: String(localized: "Couldn’t save to the library.")) }
                tracks = kept
            }
        }
        applyFinishedReport(report, imported: tracks)
    }

    // MARK: - Core Pipeline Helpers

    internal enum SingleFileImportOutcome: Sendable {
        case imported(Track)
        case duplicate(existing: Track)
        case refused(reason: String)
        case failed(reason: String)
        case outOfSpace(reason: String, isVolumeExhausted: Bool)
    }

    private struct DirectoryScanResult {
        var report: MobileImportReport
        var tracks: [Track]
        var discoveredPaths: Set<String>
        var evictedPaths: Set<String>
        var totalKnownTrackCount: Int
        /// Songs already in the library whose file was edited, renamed or moved inside the folder.
        var refreshedTrackIDs: Set<UUID>
        /// Songs whose file name another song of the folder has now.
        var displacedSongs: [TrackScanFingerprint]
        /// Part of the folder was not read, so a song that was not seen may still be there under another name.
        var isIncomplete: Bool
        var hasUnreadFolder: Bool
        /// Files with the same music as a song in the library, by the song's ID.
        var duplicatePaths: [UUID: String]
        /// Files that could not be read this time.
        var unreadableNames: Set<String>
        var unreadableSizes: Set<Int64>

        /// A renamed song is only recognised by reading its file. A name or a size that fits is reason enough to wait.
        func mayBeUnreadable(_ known: TrackScanFingerprint) -> Bool {
            unreadableSizes.contains(known.fileSize)
                || unreadableNames.contains(URL(fileURLWithPath: known.filePath).lastPathComponent)
        }
    }

    private func scanDirectory(
        at rootURL: URL,
        database: LibraryDatabase,
        inPlace: Bool,
        sourceID: UUID?,
        linkedRootURL: URL?,
        existingManifest: [String: [TrackScanFingerprint]] = [:],
        downloadsFromICloud: Bool,
        seenHashes: inout Set<String>
    ) async -> DirectoryScanResult {
        // Reading the folder, and comparing it with what the library knows, takes seconds for many thousand songs.
        let removedPaths = sourceID == nil ? [] : RemovedLinkedSongs.allPaths()
        let copyNotes = linkedCopies
        let knownCopies: [String: LinkedCopies.Copy] = await Task.detached(priority: .userInitiated) {
            sourceID.map(copyNotes.copies(inFolder:)) ?? [:]
        }.value
        let scan: FolderScan = await Task.detached(priority: .userInitiated) {
            LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { scopedRoot in
                Self.scanFolder(
                    scopedRoot, manifest: existingManifest, leavingOut: inPlace ? removedPaths : [],
                    skipsUnchanged: inPlace, downloadsFromICloud: downloadsFromICloud
                )
            }
        }.value
        let candidates = scan.toRead
        var evictedPaths = scan.evictedPaths
        let presentPaths = scan.localPaths.union(scan.evictedPaths)
        let knownIDs = Set(existingManifest.values.joined().map(\.id))

        var report = MobileImportReport()
        var tracks: [Track] = []
        var flushCursor = 0
        // All of them, also when the user stops before the end: a file that was not read yet is still there.
        var discoveredPaths = scan.localPaths
        var refreshedTrackIDs = Set<UUID>()
        var displacedSongs: [TrackScanFingerprint] = []
        // Files with other music than the song that had their name, until it is known whether that song has another name now.
        var newMusic: [(track: Track, url: URL, prior: TrackScanFingerprint)] = []
        var duplicatePaths: [UUID: String] = [:]
        // Songs whose name belongs to another file, and only the next scan can say whether theirs is gone.
        var unclear: [TrackScanFingerprint] = []
        var unreadableNames = Set<String>()
        var unreadableSizes = Set<Int64>()
        var failedDownloads = 0
        var hitVolumeExhaustion = false
        var copies = knownCopies.filter { presentPaths.contains($0.key) }
        let sidecarCache = SidecarArtworkDirectoryCache()

        for (idx, candidate) in candidates.enumerated() {
            guard await mayGoOn() else {
                report.wasStopped = true
                break
            }
            let fileURL = candidate.url
            let standardizedPath = candidate.path

            if evictedPaths.contains(standardizedPath) {
                showProgress(String(localized: "Downloading \(idx + 1) of \(candidates.count) from iCloud"),
                             idx, of: candidates.count)
                LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                    for next in candidates.dropFirst(idx + 1).prefix(3) {
                        try? FileManager.default.startDownloadingUbiquitousItem(at: next.url)
                    }
                }
                let arrived = await LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                    await fetchFromCloud(fileURL)
                }
                guard arrived else {
                    if stopRequested {
                        report.wasStopped = true
                        break
                    }
                    report.stillInCloudCount += 1
                    failedDownloads += 1
                    // Without a connection every other song would fail the same way.
                    if failedDownloads == 3 {
                        report.stillInCloudCount += candidates.count - idx - 1
                        break
                    }
                    continue
                }
                failedDownloads = 0
                evictedPaths.remove(standardizedPath)
                discoveredPaths.insert(standardizedPath)
            }
            showProgress(String(localized: "Importing \(idx + 1) of \(candidates.count)"), idx, of: candidates.count)

            var facts: (size: Int64, modified: Date)?
            if sourceID != nil {
                facts = LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in LinkedCopies.facts(fileURL) }
            }
            let outcome: SingleFileImportOutcome
            if let owner = await songWithSameMusic(as: knownCopies[standardizedPath], facts: facts, database: database) {
                outcome = .duplicate(existing: owner)
            } else {
                outcome = await LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                    await importSingleFile(
                        sourceURL: fileURL,
                        preferredFilename: fileURL.lastPathComponent,
                        database: database,
                        inPlace: inPlace,
                        sourceID: sourceID,
                        linkedRootURL: linkedRootURL,
                        seenHashes: &seenHashes,
                        sidecarCache: sidecarCache
                    )
                }
                copies[standardizedPath] = nil
                if case .duplicate(let owner) = outcome, let hash = owner.contentSHA256, let facts {
                    copies[standardizedPath] = LinkedCopies.Copy(
                        size: facts.size, modified: facts.modified, contentSHA256: hash
                    )
                }
            }
            var priorEntries = existingManifest[standardizedPath] ?? []
            if inPlace, priorEntries.isEmpty, case .imported(let fromFile) = outcome {
                priorEntries = await earlierVersions(of: fromFile, path: standardizedPath, database: database)
            }
            // A song whose own file is awaited can still have this name. The title and the length tell whose file it is.
            if inPlace, case .imported(let fromFile) = outcome, priorEntries.count > 1,
               priorEntries.allSatisfy({ $0.cueTrackNumber == nil }) {
                let songs = (try? await database.fetchTracks(ids: priorEntries.map(\.id))) ?? []
                if let owner = songs.first(where: { Self.isSameSong($0, as: fromFile) }) {
                    priorEntries.removeAll { $0.id != owner.id }
                } else {
                    unclear += priorEntries
                }
            }
            if inPlace, case .imported(let fromFile) = outcome, priorEntries.count == 1, let prior = priorEntries.first,
               prior.cueTrackNumber == nil, existingManifest[standardizedPath] != nil,
               let song = try? await database.fetchTrack(id: prior.id),
               refreshedTrackIDs.contains(prior.id) || abs(song.durationSeconds - fromFile.durationSeconds) > 0.1 {
                newMusic.append((fromFile, fileURL, prior))
                continue
            }
            if inPlace, let refreshedID = await refreshKnownTrack(
                for: outcome, at: fileURL, path: standardizedPath, sourceID: sourceID, linkedRootURL: linkedRootURL,
                priorEntries: priorEntries, knownIDs: knownIDs,
                presentPaths: presentPaths, database: database
            ) {
                refreshedTrackIDs.insert(refreshedID)
                displacedSongs += (existingManifest[standardizedPath] ?? []).filter {
                    $0.id != refreshedID && $0.cueTrackNumber == nil
                }
                continue
            }
            // It looked like the file of a missing song and is not: the user removed this one from the library.
            if existingManifest[standardizedPath] == nil, removedPaths.contains(standardizedPath) {
                if case .failed = outcome {} else { continue }
            }
            // Removed from the library while its changed file was read: it would come back as a new song.
            if sourceID != nil, existingManifest[standardizedPath] != nil, !removedPaths.contains(standardizedPath),
               RemovedLinkedSongs.allPaths().contains(standardizedPath) {
                continue
            }
            switch outcome {
            case .duplicate(let match) where match.cueTrackNumber == nil:
                duplicatePaths[match.id] = standardizedPath
                // A copy of another song has the name of this one now. It played the music of the other for good.
                if inPlace {
                    for known in existingManifest[standardizedPath] ?? [] where known.id != match.id && known.cueTrackNumber == nil {
                        guard match.contentSHA256 != nil else {
                            unclear.append(known)
                            continue
                        }
                        // With the same title or length it is the same song from another album: then it plays the right music.
                        guard let song = try? await database.fetchTrack(id: known.id),
                              song.title.lowercased() != match.title.lowercased(),
                              abs(song.durationSeconds - match.durationSeconds) > 0.1 else { continue }
                        displacedSongs.append(known)
                    }
                }
            case .failed:
                unreadableNames.insert(fileURL.lastPathComponent)
                let size = LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                    try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
                }
                if let size, size > 0 { unreadableSizes.insert(Int64(size)) }
            case .imported, .duplicate, .refused, .outOfSpace:
                break
            }
            applySingleOutcome(outcome, filename: fileURL.lastPathComponent, to: &report, newlyImported: &tracks)
            await saveOnTheWay(&tracks, cursor: &flushCursor, in: database)
            if case .outOfSpace(let reason, true) = outcome {
                hitVolumeExhaustion = true
                for rest in candidates.dropFirst(idx + 1) {
                    report.failedCount += 1
                    report.failedItems.append(
                        MobileImportFailedItem(filename: rest.url.lastPathComponent, reason: reason, stagedFilePath: nil)
                    )
                }
                break
            }
        }

        // Songs whose own file was not seen under its name, or has the name of another one now.
        var lost: [UUID: TrackScanFingerprint] = [:]
        for (path, known) in existingManifest where !presentPaths.contains(path) {
            for song in known where song.cueTrackNumber == nil { lost[song.id] = song }
        }
        for song in displacedSongs + unclear + newMusic.map(\.prior) { lost[song.id] = song }
        for id in refreshedTrackIDs { lost[id] = nil }

        // Who numbers an album anew often changes its tags too, and then no checksum fits any more. The title and the
        // length still tell whose file it is.
        if inPlace, !lost.isEmpty, !newMusic.isEmpty || !tracks.isEmpty {
            var lostByTitle: [String: [Track]] = [:]
            for song in (try? await database.fetchTracks(ids: Array(lost.keys))) ?? [] {
                lostByTitle[song.title.lowercased(), default: []].append(song)
            }
            /// The lost song that has this file now. Two with one title are told apart by their album.
            func owner(of file: Track) -> TrackScanFingerprint? {
                let found = (lostByTitle[file.title.lowercased()] ?? []).filter {
                    lost[$0.id] != nil && Self.isSameSong($0, as: file)
                }
                let sameAlbum = found.filter { $0.album == file.album }
                guard let song = sameAlbum.first ?? (found.count == 1 ? found.first : nil) else { return nil }
                return lost[song.id]
            }
            func give(_ file: Track, to song: TrackScanFingerprint) async -> Bool {
                guard let id = await refreshKnownTrack(
                    for: .imported(file), at: URL(fileURLWithPath: file.filePath), path: file.filePath, sourceID: sourceID,
                    linkedRootURL: linkedRootURL, priorEntries: [song], knownIDs: knownIDs, presentPaths: presentPaths,
                    database: database
                ) else { return false }
                lost[id] = nil
                refreshedTrackIDs.insert(id)
                return true
            }
            var others: [(track: Track, url: URL, prior: TrackScanFingerprint)] = []
            for file in newMusic {
                if let song = owner(of: file.track), await give(file.track, to: song) {
                    displacedSongs.append(file.prior)
                } else {
                    others.append(file)
                }
            }
            newMusic = others
            var left: [Track] = []
            for file in tracks {
                var whole = file
                let isSaved = savedTrackIDs.contains(file.id)
                guard let song = owner(of: file) else {
                    left.append(file)
                    continue
                }
                // Saved on the way: its lyrics are only there.
                if isSaved, let saved = try? await database.fetchTracks(ids: [file.id], includeBlobs: true).first { whole = saved }
                guard await give(whole, to: song) else {
                    left.append(file)
                    continue
                }
                report.importedCount -= 1
                if isSaved {
                    try? await database.deleteTracks(ids: [file.id])
                    savedTrackIDs.remove(file.id)
                }
            }
            if left.count != tracks.count {
                tracks = left
                flushCursor = 0
            }
        }

        // A renamed song that is only in iCloud looks like a new one until it was downloaded. Under the name of another song
        // it looks like that one, but then its size is not the same.
        let unread = evictedPaths
        let sizesInCloud: [String: Int64] = lost.isEmpty || unread.isEmpty ? [:] : await Task.detached(priority: .utility) {
            LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                Dictionary(uniqueKeysWithValues: unread.compactMap { path in Self.sizeInCloud(path).map { (path, $0) } })
            }
        }.value
        let lostSizes = Set(lost.values.map(\.fileSize))
        let hasUnreadCloudFiles = evictedPaths.contains { path in
            let size = sizesInCloud[path]
            guard let known = existingManifest[path] else {
                return !removedPaths.contains(path) || size.map(lostSizes.contains) == true
            }
            return !known.contains { !refreshedTrackIDs.contains($0.id) && (size == nil || size == $0.fileSize) }
        }
        for (fromFile, fileURL, prior) in newMusic {
            let isFoundElsewhere = refreshedTrackIDs.contains(prior.id)
            // Its own file may be one that could not be read this time. The next scan reads this one again.
            if !isFoundElsewhere, report.wasStopped || hasUnreadCloudFiles || unreadableSizes.contains(prior.fileSize)
                || unreadableNames.contains(fileURL.lastPathComponent) { continue }
            // Found elsewhere: a song was put in before it, and the others were numbered anew. Otherwise its file was edited.
            if !isFoundElsewhere, let refreshedID = await refreshKnownTrack(
                for: .imported(fromFile), at: fileURL, path: fromFile.filePath, sourceID: sourceID, linkedRootURL: linkedRootURL,
                priorEntries: [prior], knownIDs: knownIDs, presentPaths: presentPaths, database: database
            ) {
                refreshedTrackIDs.insert(refreshedID)
                continue
            }
            if RemovedLinkedSongs.allPaths().contains(fromFile.filePath) { continue }
            applySingleOutcome(.imported(fromFile), filename: fileURL.lastPathComponent, to: &report, newlyImported: &tracks)
            await saveOnTheWay(&tracks, cursor: &flushCursor, in: database)
        }

        if let sourceID, copies != knownCopies {
            let found = copies
            await Task.detached(priority: .utility) { copyNotes.save(found, folder: sourceID) }.value
        }

        let foundNothing = scan.isEmpty && evictedPaths.isEmpty && !existingManifest.isEmpty
        return DirectoryScanResult(
            report: report,
            tracks: tracks,
            discoveredPaths: discoveredPaths,
            evictedPaths: evictedPaths,
            totalKnownTrackCount: scan.unchangedCount + refreshedTrackIDs.count + tracks.count,
            refreshedTrackIDs: refreshedTrackIDs,
            displacedSongs: displacedSongs,
            isIncomplete: scan.isIncomplete || report.wasStopped || hasUnreadCloudFiles || foundNothing || hitVolumeExhaustion,
            hasUnreadFolder: scan.isIncomplete,
            duplicatePaths: duplicatePaths,
            unreadableNames: unreadableNames,
            unreadableSizes: unreadableSizes
        )
    }

    /// The song this file was before its tags were changed. The scan does not know it when the folder was chosen again,
    /// or when it belongs to another linked folder around this one. A song of another length is another song.
    private func earlierVersions(
        of fromFile: Track, path: String, database: LibraryDatabase
    ) async -> [TrackScanFingerprint] {
        let songs = (try? await database.fetchTracks(filePath: path)) ?? []
        return songs.filter { Self.isEarlierVersion($0, of: fromFile) }.map { song in
            TrackScanFingerprint(
                id: song.id, filePath: song.filePath, fileSize: song.fileSize, dateModified: song.dateModified,
                cueTrackNumber: song.cueTrackNumber, sourceID: song.sourceID
            )
        }
    }

    /// Older versions of the app read the wrong length from some files, for example an MP3 whose bitrate varies, and none
    /// from others. Then the title and the album say whether it is the same song.
    nonisolated static func isEarlierVersion(_ song: Track, of fromFile: Track) -> Bool {
        if abs(song.durationSeconds - fromFile.durationSeconds) < 2 { return true }
        guard song.cueTrackNumber == nil else { return false }
        return song.durationSeconds <= 0 || (song.title == fromFile.title && song.album == fromFile.album)
    }

    /// The same song in a file whose tags were changed.
    private nonisolated static func isSameSong(_ song: Track, as file: Track) -> Bool {
        song.title.lowercased() == file.title.lowercased() && abs(song.durationSeconds - file.durationSeconds) < 0.1
    }

    /// The song of the library with the same music as a file that did not change since it was read.
    private func songWithSameMusic(
        as copy: LinkedCopies.Copy?, facts: (size: Int64, modified: Date)?, database: LibraryDatabase
    ) async -> Track? {
        guard let copy, let facts, facts.size == copy.size,
              abs(facts.modified.timeIntervalSince(copy.modified)) < 1.5 else { return nil }
        return try? await database.fetchTrack(contentSHA256: copy.contentSHA256)
    }

    /// A folder compared with what the library knows about it.
    private struct FolderScan: Sendable {
        struct File: Sendable {
            let url: URL
            let path: String
        }
        /// New or changed files, those that are only in iCloud last.
        var toRead: [File] = []
        var localPaths = Set<String>()
        var evictedPaths = Set<String>()
        var unchangedCount = 0
        var isEmpty = false
        var isIncomplete = false
    }

    private nonisolated static func scanFolder(
        _ root: URL, manifest: [String: [TrackScanFingerprint]], leavingOut removedPaths: Set<String>,
        skipsUnchanged: Bool, downloadsFromICloud: Bool
    ) -> FolderScan {
        func canonicalPath(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let found = enumerateAudioCandidates(in: root)
        var scan = FolderScan()
        scan.isIncomplete = found.isIncomplete
        // The user removed a song from the library and deleted its file later. When the others are numbered anew, one of
        // them has its name.
        var songsBySize: [Int64: [TrackScanFingerprint]]?
        func isFileOfMissingSong(_ url: URL) -> Bool {
            if songsBySize == nil {
                songsBySize = Dictionary(grouping: manifest.values.joined().filter { $0.cueTrackNumber == nil }, by: \.fileSize)
            }
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return false }
            return songsBySize?[Int64(size)]?.contains {
                isUnchanged(url, since: $0) && !isUnchanged(URL(fileURLWithPath: $0.filePath), since: $0)
            } ?? false
        }
        for url in found.candidates {
            // Each path leaves objects of the system behind, and nothing would free them before the last of 50,000.
            autoreleasepool {
                let path = canonicalPath(url)
                scan.localPaths.insert(path)
                if let known = manifest[path], let first = known.first {
                    // Another song can still have this path from a scan that did not see its own file.
                    if skipsUnchanged, isUnchanged(url, since: first),
                       known.allSatisfy({ $0.cueTrackNumber != nil || isUnchanged(url, since: $0) }) {
                        scan.unchangedCount += 1
                        return
                    }
                } else if removedPaths.contains(path), !isFileOfMissingSong(url) {
                    return
                }
                scan.toRead.append(FolderScan.File(url: url, path: path))
            }
        }
        var hasDownloads = false
        for url in found.evicted {
            // The song itself may not exist, only its stand-in. iOS gives such a path another beginning (/private/var
            // instead of /var) than the library has, so the folder is asked.
            let path = canonicalPath(url.deletingLastPathComponent()) + "/" + url.lastPathComponent
            scan.evictedPaths.insert(path)
            // A song the library already knows is not downloaded again: iOS may have removed it to make room.
            guard downloadsFromICloud, manifest[path] == nil else { continue }
            hasDownloads = true
            guard !removedPaths.contains(path) else { continue }
            scan.toRead.append(FolderScan.File(url: url, path: path))
        }
        scan.isEmpty = found.candidates.isEmpty && !hasDownloads
        return scan
    }

    private nonisolated static func isUnchanged(_ url: URL, since known: TrackScanFingerprint) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return false }
        let modified = values.contentModificationDate ?? .distantPast
        return Int64(size) == known.fileSize && abs(modified.timeIntervalSince(known.dateModified)) < 1.5
    }

    /// Keeps a song's rating, plays, playlists and library-only edits when its linked file was edited, renamed or moved.
    /// Returns nil when the file is new to the library and should be imported.
    private func refreshKnownTrack(
        for outcome: SingleFileImportOutcome,
        at fileURL: URL,
        path: String,
        sourceID: UUID?,
        linkedRootURL: URL?,
        priorEntries: [TrackScanFingerprint],
        knownIDs: Set<UUID>,
        presentPaths: Set<String>,
        database: LibraryDatabase
    ) async -> UUID? {
        switch outcome {
        case .imported(let fromFile):
            guard priorEntries.count == 1, let prior = priorEntries.first, prior.cueTrackNumber == nil,
                  let changed = try? await database.changeMobileTracks([prior.id], includeBlobs: true, { existing in
                      var updated = fromFile
                      updated.preserveUnrelatedLibraryOverrides(from: existing, clearedOnDiskFields: [])
                      updated.contentSHA256 = fromFile.contentSHA256
                      if let owner = existing.sourceID, owner != sourceID {
                          updated.sourceID = owner
                          updated.relativePath = existing.relativePath
                      }
                      existing = updated
                      return true
                  }) else { return nil }
            return changed.first?.id

        case .duplicate(let match):
            guard knownIDs.contains(match.id), match.sourceID == sourceID, match.cueTrackNumber == nil,
                  let existing = try? await database.fetchTrack(id: match.id) else { return nil }
            let priorPath = URL(fileURLWithPath: existing.filePath).resolvingSymlinksInPath().standardizedFileURL.path
            // A second copy of a song that is still in its old place stays a duplicate. When songs were numbered anew, another
            // one has that place now.
            let known = TrackScanFingerprint(
                id: existing.id, filePath: priorPath, fileSize: existing.fileSize, dateModified: existing.dateModified
            )
            let isStillInItsPlace = LinkedFoldersStore.withSecurityScopedAccess(to: linkedRootURL ?? fileURL) { _ in
                Self.isUnchanged(URL(fileURLWithPath: priorPath), since: known)
            }
            guard priorPath == path || !presentPaths.contains(priorPath) || !isStillInItsPlace else { return nil }
            var relativePath: String?
            if let root = linkedRootURL?.resolvingSymlinksInPath().standardizedFileURL.path, path.hasPrefix(root + "/") {
                relativePath = String(path.dropFirst(root.count + 1))
            }
            let newRelativePath = relativePath
            let values = LinkedFoldersStore.withSecurityScopedAccess(to: linkedRootURL ?? fileURL) { _ in
                try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            }
            let size = values?.fileSize
            let modified = values?.contentModificationDate
            let changed = try? await database.changeMobileTracks([existing.id]) { song in
                song.filePath = path
                if let newRelativePath { song.relativePath = newRelativePath }
                if let size { song.fileSize = Int64(size) }
                if let modified { song.dateModified = modified }
                song.isOffline = false
                return true
            }
            return changed?.first?.id

        case .refused, .failed, .outOfSpace:
            return nil
        }
    }

    private func importSingleFileWithSecurityScope(
        sourceURL: URL,
        preferredFilename: String,
        database: LibraryDatabase,
        inPlace: Bool,
        sourceID: UUID?,
        linkedRootURL: URL?,
        seenHashes: inout Set<String>
    ) async -> SingleFileImportOutcome {
        await LinkedFoldersStore.withSecurityScopedAccess(to: sourceURL) { scopedURL in
            await importSingleFile(
                sourceURL: scopedURL,
                preferredFilename: preferredFilename,
                database: database,
                inPlace: inPlace,
                sourceID: sourceID,
                linkedRootURL: linkedRootURL,
                seenHashes: &seenHashes
            )
        }
    }

    private func importSingleFile(
        sourceURL: URL,
        preferredFilename: String,
        database: LibraryDatabase,
        inPlace: Bool,
        sourceID: UUID?,
        linkedRootURL: URL?,
        seenHashes: inout Set<String>,
        sidecarCache: SidecarArtworkDirectoryCache? = nil
    ) async -> SingleFileImportOutcome {
        if let override = importOutcomeOverrideForTesting?(sourceURL) {
            return override
        }
        // 1. Extension-level DSD / WMA refusal check
        let preferredExt = URL(fileURLWithPath: preferredFilename).pathExtension.lowercased()
        let sourceExt = sourceURL.pathExtension.lowercased()
        let effectiveExt = !preferredExt.isEmpty ? preferredExt : sourceExt

        if SupportedMobileFormats.refusedExtensions.contains(effectiveExt) {
            let reason = SupportedMobileFormats.evaluate(fileExtension: effectiveExt).refusalReason
                ?? SupportedMobileFormats.unknownRefusalReason
            return .refused(reason: reason)
        }

        // 2. Magic-byte format inspection + SHA-256 content hashing off the main actor
        //    (coordinating ubiquitous / iCloud Drive items so evicted files materialize cleanly).
        let inspectionResult: Result<(format: AudioFormat, contentSHA256: String), Error> = await Task.detached(priority: .userInitiated) {
            Self.withCoordinatedUbiquitousRead(at: sourceURL) { readableURL -> Result<(format: AudioFormat, contentSHA256: String), Error> in
                do {
                    let detectedMagic = MetadataIO.detectMagicFormat(at: readableURL)
                    let resolvedFormat = detectedMagic ?? AudioFormat.from(fileExtension: effectiveExt)
                    let decision = SupportedMobileFormats.evaluate(format: resolvedFormat)
                    if case .refused(_, let reason) = decision {
                        return .failure(MobileImportRefusalError(reason: reason))
                    }
                    if detectedMagic == nil {
                        return .failure(MobileImportFailureError(reason: String(localized: "This audio file appears to be damaged and couldn't be read.")))
                    }
                    let hash = try SyncSHA256.hashFile(at: readableURL)
                    return .success((resolvedFormat, hash))
                } catch {
                    return .failure(error)
                }
            }
        }.value

        let contentSHA256: String
        switch inspectionResult {
        case .success(let info):
            contentSHA256 = info.contentSHA256
        case .failure(let err as MobileImportRefusalError):
            return .refused(reason: err.reason)
        case .failure(let err as MobileImportFailureError):
            return .failed(reason: err.reason)
        case .failure(let err):
            return .failed(reason: UserFacingErrorFormatter.format(
                err,
                fallback: String(localized: "Could not read this audio file.")
            ))
        }

        // 3. Content-hash deduplication (by audio bytes, never by filename)
        do {
            if let existing = try await database.fetchTrack(contentSHA256: contentSHA256) {
                // Songs found in a linked folder are looked at together, in `findAgain`.
                if sourceID == nil, existing.cueTrackNumber == nil, await hasLostItsFile(existing) {
                    return await giveFile(
                        sourceURL, named: preferredFilename, inPlace: inPlace, to: existing, database: database
                    )
                }
                seenHashes.insert(contentSHA256)
                return .duplicate(existing: existing)
            }
        } catch {
            return .failed(reason: String(localized: "Couldn’t check the library for duplicates."))
        }
        if seenHashes.contains(contentSHA256) {
            return .duplicate(existing: Track(filePath: sourceURL.path, title: preferredFilename))
        }

        // 4. Read metadata, copy into app music container if not linked in place, load sidecar lyrics & artwork
        let musicDir = self.musicDirectoryURL
        let copies = unsavedCopies
        let availableBytesProvider = self.availableBytesProviderForTesting

        let preparedResult: Result<(track: Track, artworkToCache: CachedArtwork?, note: URL?), Error> = await Task.detached(priority: .userInitiated) {
            Self.withCoordinatedUbiquitousRead(at: sourceURL) { readableSourceURL -> Result<(track: Track, artworkToCache: CachedArtwork?, note: URL?), Error> in
                let finalURL: URL
                var copiedLRCURL: URL? = nil
                var note: URL? = nil
                do {
                    if inPlace {
                        finalURL = readableSourceURL.resolvingSymlinksInPath().standardizedFileURL
                    } else {
                        let copied = try Self.copyIntoMusicDirectory(
                            sourceURL: readableSourceURL,
                            preferredFilename: preferredFilename,
                            musicDirectoryURL: musicDir,
                            copies: copies,
                            availableBytesProvider: availableBytesProvider
                        )
                        finalURL = copied.audioURL
                        note = copied.note
                        copiedLRCURL = copied.copiedLRCURL
                    }
                } catch {
                    return .failure(error)
                }

                do {
                    let (parsedTrack, embeddedArtworks) = try MetadataIO.readTrack(at: finalURL, sourceID: sourceID)
                    var track = parsedTrack
                    track.filePath = finalURL.path
                    track.contentSHA256 = contentSHA256
                    track.fileHash = contentSHA256
                    track.dateAdded = Date()

                    if let linkedRootURL {
                        let rootPrefix = linkedRootURL.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                        if finalURL.path.hasPrefix(rootPrefix) {
                            track.relativePath = String(finalURL.path.dropFirst(rootPrefix.count))
                        }
                    } else {
                        let musicPrefix = musicDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                        if finalURL.path.hasPrefix(musicPrefix) {
                            track.relativePath = String(finalURL.path.dropFirst(musicPrefix.count))
                        }
                    }

                    if track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let stem = URL(fileURLWithPath: preferredFilename).deletingPathExtension().lastPathComponent
                        track.title = stem.isEmpty ? finalURL.deletingPathExtension().lastPathComponent : stem
                    }

                    // Sidecar `.lrc` / `.txt` lyrics discovery (source location first, then destination)
                    if track.lyricsSyncedLRC == nil || track.lyricsPlain == nil {
                        let sidecar = LyricsManager.readSidecarLyrics(for: readableSourceURL)
                            ?? LyricsManager.readSidecarLyrics(for: finalURL)
                        if let sidecar {
                            if track.lyricsSyncedLRC == nil {
                                track.lyricsSyncedLRC = sidecar.syncedLRC
                            }
                            if track.lyricsPlain == nil {
                                track.lyricsPlain = sidecar.plainText
                            }
                        }
                    }

                    // Embedded or sidecar folder artwork extraction & disk caching
                    var cachedArt: CachedArtwork? = nil
                    if let primaryEmbedded = embeddedArtworks.first(where: { $0.kind == .frontCover }) ?? embeddedArtworks.first,
                       let dims = ArtworkManager.inspectImage(primaryEmbedded.data) {
                        cachedArt = CachedArtwork(
                            hash: dims.sha256,
                            mimeType: dims.mimeType,
                            width: dims.width,
                            height: dims.height,
                            data: primaryEmbedded.data
                        )
                    } else {
                        let sourceDir = readableSourceURL.deletingLastPathComponent()
                        if let sidecarCache {
                            cachedArt = sidecarCache.artwork(forDirectory: sourceDir) { dir in
                                Self.loadAndInspectSidecarArtwork(in: dir)
                            }
                        } else {
                            cachedArt = Self.loadAndInspectSidecarArtwork(in: sourceDir)
                        }
                    }

                    if let cachedArt {
                        track.artworkHash = cachedArt.hash
                        track.artworkWidth = cachedArt.width
                        track.artworkHeight = cachedArt.height
                        track.hasFrontCover = true
                    }

                    return .success((track, cachedArt, note))
                } catch {
                    if !inPlace {
                        try? FileManager.default.removeItem(at: finalURL)
                        if let copiedLRCURL {
                            try? FileManager.default.removeItem(at: copiedLRCURL)
                        }
                        if let note { copies.remove(note) }
                    }
                    return .failure(error)
                }
            }
        }.value

        switch preparedResult {
        case .success(let prepared):
            seenHashes.insert(contentSHA256)
            if let note = prepared.note { openNotes[prepared.track.id] = note }
            if let art = prepared.artworkToCache, !savedArtworkHashes.contains(art.hash) {
                if (try? await database.saveArtwork(
                    hash: art.hash,
                    mimeType: art.mimeType,
                    width: art.width,
                    height: art.height,
                    data: art.data
                )) != nil {
                    savedArtworkHashes.insert(art.hash)
                    artworkSaveCountForTesting += 1
                }
            }
            return .imported(prepared.track)
        case .failure(let error):
            let formatted = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not import this audio file.")
            )
            if Self.isOutOfSpaceError(error) {
                let freeBytes = availableBytesProvider?(musicDir) ?? Self.availableVolumeBytes(for: musicDir)
                let isVolumeExhausted = freeBytes == nil || (freeBytes ?? 0) <= Self.copyStorageReserveBytes
                return .outOfSpace(reason: formatted, isVolumeExhausted: isVolumeExhausted)
            }
            return .failed(reason: formatted)
        }
    }

    /// The library knows this music, but its file is gone, with a drive for example. The song keeps its heart, plays and
    /// playlists and gets the file that was added now. "Already in your library" would leave it silent for good.
    private func giveFile(
        _ sourceURL: URL, named preferredFilename: String, inPlace: Bool, to song: Track, checksum: String? = nil,
        database: LibraryDatabase
    ) async -> SingleFileImportOutcome {
        let musicDir = musicDirectoryURL
        let copies = unsavedCopies
        let availableBytesProvider = self.availableBytesProviderForTesting
        let copied: Result<(file: URL, note: URL?), Error> = await Task.detached(priority: .userInitiated) {
            Self.withCoordinatedUbiquitousRead(at: sourceURL) { readableURL -> Result<(file: URL, note: URL?), Error> in
                if inPlace { return .success((readableURL.resolvingSymlinksInPath().standardizedFileURL, nil)) }
                do {
                    let copy = try Self.copyIntoMusicDirectory(
                        sourceURL: readableURL, preferredFilename: preferredFilename,
                        musicDirectoryURL: musicDir, copies: copies,
                        availableBytesProvider: availableBytesProvider
                    )
                    return .success((copy.audioURL, copy.note))
                } catch {
                    return .failure(error)
                }
            }
        }.value
        switch copied {
        case .failure(let error):
            let formatted = UserFacingErrorFormatter.format(
                error, fallback: String(localized: "Could not import this audio file.")
            )
            if Self.isOutOfSpaceError(error) {
                let freeBytes = availableBytesProvider?(musicDir) ?? Self.availableVolumeBytes(for: musicDir)
                let isVolumeExhausted = freeBytes == nil || (freeBytes ?? 0) <= Self.copyStorageReserveBytes
                return .outOfSpace(reason: formatted, isVolumeExhausted: isVolumeExhausted)
            }
            return .failed(reason: formatted)
        case .success(let copy):
            let path = copy.file.path
            let resolvedPath = copy.file.resolvingSymlinksInPath().standardizedFileURL.path
            let musicPrefix = musicDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let changed = try? await database.changeMobileTracks([song.id]) { track in
                track.filePath = path
                track.relativePath = resolvedPath.hasPrefix(musicPrefix)
                    ? String(resolvedPath.dropFirst(musicPrefix.count)) : nil
                track.sourceID = nil
                track.isOffline = false
                if let checksum { track.contentSHA256 = checksum }
                return true
            }
            guard let found = changed?.first else {
                // The note stays, so the next start finds the copy.
                return .failed(reason: String(localized: "Couldn’t save this song to the library."))
            }
            if let note = copy.note { copies.remove(note) }
            savedTrackIDs.insert(found.id)
            return .imported(found)
        }
    }

    /// Songs that may belong to the same albums as `imported`. A song or an album at a time (Wi-Fi transfer) reads
    /// only those albums; reading the whole library once per song made long transfers slower with every song.
    nonisolated static func libraryTracks(sharingAlbumsWith imported: [Track], in database: LibraryDatabase) async -> [Track] {
        let albums = Set(imported.map(\.album))
        let hasUntitledAlbum = albums.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard albums.count <= 8, !hasUntitledAlbum else {
            return (try? await database.fetchAllTracks()) ?? []
        }
        var found: [UUID: Track] = [:]
        for album in albums {
            for track in (try? await database.fetchTracks(matchingAlbum: album)) ?? [] {
                found[track.id] = track
            }
        }
        return Array(found.values)
    }

    private func finalizeImportedTracks(_ imported: [Track], in database: LibraryDatabase) async throws {
        guard !imported.isEmpty else { return }

        let existing = await Self.libraryTracks(sharingAlbumsWith: imported, in: database)
        let releaseTypes = await Task.detached(priority: .userInitiated) {
            Self.releaseTypes(imported: imported, existing: existing)
        }.value

        // Songs saved on the way may have been played, rated or removed since. Their row in the library counts.
        // In parts: reading a whole new library at once takes several hundred megabytes.
        let savedIDs = savedTrackIDs.intersection(imported.map(\.id))
        let saved = Array(savedIDs)
        for start in stride(from: 0, to: saved.count, by: 500) {
            let part = Array(saved[start..<min(start + 500, saved.count)])
            try await database.changeMobileTracks(part) { track in
                guard let releaseType = releaseTypes[track.id], releaseType != track.albumReleaseType else { return false }
                track.albumReleaseType = releaseType
                return true
            }
        }
        // Last, so that an error means that none of these is in the library.
        var unsaved = imported.filter { !savedIDs.contains($0.id) }
        for index in unsaved.indices {
            if let releaseType = releaseTypes[unsaved[index].id] { unsaved[index].albumReleaseType = releaseType }
        }
        try await database.upsertTracks(unsaved)
        await forgetNotes(of: imported)
    }

    /// Groups newly imported tracks with any existing tracks belonging to the same albums so
    /// `AlbumGrouper` classifies single/EP/album/compilation accurately.
    private nonisolated static func releaseTypes(imported: [Track], existing: [Track]) -> [UUID: AlbumReleaseType] {
        let affectedAlbumKeys = Set(imported.map { AlbumGrouper.canonicalAlbumKey(for: $0) })
        let importedIDs = Set(imported.map(\.id))
        let relatedExisting = existing.filter {
            !importedIDs.contains($0.id) && affectedAlbumKeys.contains(AlbumGrouper.canonicalAlbumKey(for: $0))
        }
        var types: [UUID: AlbumReleaseType] = [:]
        for album in AlbumGrouper.group(tracks: relatedExisting + imported) {
            for track in album.tracks { types[track.id] = album.releaseType }
        }
        return types
    }

    private func finishBatch(
        _ tracks: [Track], report: MobileImportReport, database: LibraryDatabase,
        managedCopies: Set<UUID> = [], removedTracks: Bool = false
    ) async {
        var result = report
        do {
            try await finalizeImportedTracks(tracks, in: database)
            applyFinishedReport(result, imported: tracks, removedTracks: removedTracks)
        } catch {
            let kept = tracks.filter { savedTrackIDs.contains($0.id) }
            for track in tracks where !savedTrackIDs.contains(track.id) {
                let url = URL(fileURLWithPath: track.filePath)
                let reason = String(localized: "Couldn’t save to the library.")
                // Move only copies created by this operation, never a linked or user-owned original.
                if managedCopies.contains(track.id) {
                    result.failedItems.append(retainForRetry(url, reason: reason, filename: url.lastPathComponent))
                } else {
                    result.failedItems.append(MobileImportFailedItem(filename: url.lastPathComponent,
                                                                    reason: reason, stagedFilePath: nil))
                }
            }
            applyFinishedReport(result, imported: kept, removedTracks: removedTracks)
        }
    }

    private func applySingleOutcome(
        _ outcome: SingleFileImportOutcome,
        filename: String,
        to report: inout MobileImportReport,
        newlyImported: inout [Track]
    ) {
        switch outcome {
        case .imported(let track):
            report.importedCount += 1
            newlyImported.append(track)
        case .duplicate:
            report.duplicatesSkipped += 1
        case .refused(let reason):
            report.refusedCount += 1
            if !report.refusalMessages.contains(reason) {
                report.refusalMessages.append(reason)
            }
        case .failed(let reason), .outOfSpace(let reason, _):
            report.failedCount += 1
            report.failedItems.append(MobileImportFailedItem(filename: filename, reason: reason, stagedFilePath: nil))
        }
    }

    private func applyFinishedReport(
        _ result: MobileImportReport, imported: [Track], removedTracks: Bool = false, fromBrowser: Bool = false
    ) {
        var report = result
        report.importedCount = imported.count
        report.failedCount = report.failedItems.count
        var receipt = MobileImportReceipt(
            timestamp: Date(), importedCount: imported.count, duplicateCount: report.duplicatesSkipped,
            unsupportedCount: report.refusedCount, failedItems: report.failedItems, importedTrackIDs: imported.map(\.id)
        )
        if fromBrowser {
            // The browser sends one file at a time; "Latest Import" counts the whole transfer.
            if let earlier = browserTransferReceipt {
                receipt = MobileImportReceipt(
                    timestamp: receipt.timestamp,
                    importedCount: earlier.importedCount + receipt.importedCount,
                    duplicateCount: earlier.duplicateCount + receipt.duplicateCount,
                    unsupportedCount: earlier.unsupportedCount + receipt.unsupportedCount,
                    failedItems: earlier.failedItems + receipt.failedItems,
                    importedTrackIDs: earlier.importedTrackIDs + receipt.importedTrackIDs
                )
            }
            browserTransferReceipt = receipt
        }
        latestReceipt = receipt
        retryableFileCount = stagedFiles(in: retryDirectory).count
        lastImportReport = report
        lastImportSummary = report.summaryText
        lastRefusalMessage = report.firstRefusalMessage
        do {
            try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
        } catch {
            lastImportSummary = String(localized: "\(report.summaryText) The list of added songs couldn’t be saved.")
        }
        if !imported.isEmpty || removedTracks {
            NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
        }
    }

    // MARK: - Non-Isolated Filesystem Utilities

    private nonisolated static let copyStorageReserveBytes: Int64 = 64 * 1024 * 1024 // 64 MiB

    private nonisolated static func withCoordinatedUbiquitousRead<T>(
        at url: URL,
        _ body: (URL) -> T
    ) -> T {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        let isUbiquitous = values?.isUbiquitousItem == true
        let isPlaceholder = url.lastPathComponent.hasPrefix(".") && url.lastPathComponent.hasSuffix(".icloud")
        // Dropbox and others also hand out files that only arrive when a coordinated read asks for them.
        guard isUbiquitous || isPlaceholder || !FileManager.default.isReadableFile(atPath: url.path) else {
            return body(url)
        }
        if values?.ubiquitousItemDownloadingStatus != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        var coordError: NSError?
        var output: T?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
            output = body(coordinatedURL)
        }
        if let output {
            return output
        }
        return body(url)
    }

    /// iCloud Drive keeps a song that is not on the device as an empty stand-in called `.Song.flac.icloud`,
    /// or as the file itself with nothing in it.
    nonisolated static func isOnlyInCloud(_ url: URL) -> Bool {
        LinkedFoldersStore.withSecurityScopedAccess(to: url) { url in
            let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            if values?.isUbiquitousItem == true { return values?.ubiquitousItemDownloadingStatus == .notDownloaded }
            let standIn = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
            return !FileManager.default.fileExists(atPath: url.path) && FileManager.default.fileExists(atPath: standIn.path)
        }
    }

    /// The size of a song that is only in iCloud. The stand-in is a small list of what iOS knows about the file.
    private nonisolated static func sizeInCloud(_ path: String) -> Int64? {
        let url = URL(fileURLWithPath: path)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 { return Int64(size) }
        let standIn = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        guard let data = try? Data(contentsOf: standIn),
              let facts = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let size = facts["NSURLFileSizeKey"] as? NSNumber, size.int64Value > 0 else { return nil }
        return size.int64Value
    }

    /// Waits for one song from iCloud. Leaving the app interrupts the wait, not the import.
    private func fetchFromCloud(_ url: URL) async -> Bool {
        while await mayGoOn() {
            let download = downloadFromCloud
            let task = Task { await download(url) }
            cloudDownloadTask = task
            let arrived = await task.value
            cloudDownloadTask = nil
            if arrived { return true }
            if backgroundTime?.isOver != true { return false }
        }
        return false
    }

    nonisolated static func downloadFromICloud(_ url: URL) async -> Bool {
        final class Reader: @unchecked Sendable {
            let coordinator = NSFileCoordinator(filePresenter: nil)
        }
        let reader = Reader()
        // The read below waits for as long as it takes. Without a connection that can be for ever.
        let guardian = Task {
            for _ in 0..<180 {
                try await Task.sleep(for: .seconds(10))
                guard await hasConnection() else { break }
            }
            reader.coordinator.cancel()
        }
        defer { guardian.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let isReadable = LinkedFoldersStore.withSecurityScopedAccess(to: url) { url -> Bool in
                        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                        var isReadable = false
                        var problem: NSError?
                        reader.coordinator.coordinate(readingItemAt: url, options: [], error: &problem) { ready in
                            isReadable = FileManager.default.isReadableFile(atPath: ready.path)
                        }
                        return isReadable
                    }
                    continuation.resume(returning: isReadable)
                }
            }
        } onCancel: {
            reader.coordinator.cancel()
        }
    }

    private nonisolated static func hasConnection() async -> Bool {
        for await path in NWPathMonitor() { return path.status == .satisfied }
        return true
    }

    private nonisolated static func enumerateAudioCandidates(
        in rootURL: URL
    ) -> (candidates: [URL], evicted: [URL], isIncomplete: Bool) {
        let fm = FileManager.default
        var isIncomplete = false
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey
            ],
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in
                isIncomplete = true
                return true
            }
        ) else {
            return ([], [], true)
        }

        let knownAudioExtensions = SupportedMobileFormats.supportedExtensions
            .union(SupportedMobileFormats.refusedExtensions)

        var results: [URL] = []
        var evicted: [URL] = []
        while let next = autoreleasepool(invoking: { enumerator.nextObject() }) {
            guard let itemURL = next as? URL else { continue }
            autoreleasepool {
                let name = itemURL.lastPathComponent
                let vals = try? itemURL.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isDirectoryKey,
                    .isUbiquitousItemKey,
                    .ubiquitousItemDownloadingStatusKey
                ])

                if vals?.isDirectory == true {
                    if name.hasPrefix(".") {
                        enumerator.skipDescendants()
                    }
                    return
                }

                // Detect evicted iCloud Drive placeholder files (`.Track.flac.icloud`) so rescans
                // mark the track offline instead of permanently deleting it from SQLite.
                if name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > ".icloud".count + 1 {
                    let realName = String(name.dropFirst().dropLast(".icloud".count))
                    let ext = URL(fileURLWithPath: realName).pathExtension.lowercased()
                    if knownAudioExtensions.contains(ext) {
                        evicted.append(itemURL.deletingLastPathComponent().appendingPathComponent(realName))
                    }
                    return
                }

                if name.hasPrefix(".") || name.hasPrefix("._") {
                    return
                }
                // A file whose facts can't be read is there, but it can't be compared: the drive may be on its way out.
                if vals == nil { isIncomplete = true }
                guard vals?.isRegularFile == true else {
                    return
                }
                let ext = itemURL.pathExtension.lowercased()
                guard knownAudioExtensions.contains(ext) else {
                    return
                }
                if vals?.isUbiquitousItem == true && vals?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    evicted.append(itemURL)
                    return
                }
                results.append(itemURL)
            }
        }
        func inOrder(_ urls: [URL]) -> [URL] {
            urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return (inOrder(results), inOrder(evicted), isIncomplete)
    }

    /// A file name has room for 255 bytes. A second file with the same name gets "-2", and a file to try again a mark in
    /// front, so a name that is nearly that long is cut. Names from Windows can be too long from the start.
    nonisolated static func shortName(_ name: String) -> String {
        let limit = 240
        guard name.utf8.count > limit else { return name }
        let ext = URL(fileURLWithPath: name).pathExtension
        let ending = ext.isEmpty || ext.utf8.count > 10 ? "" : ".\(ext)"
        var stem = String(name.dropLast(ending.count))
        while !stem.isEmpty, stem.utf8.count + ending.utf8.count > limit { stem.removeLast() }
        return stem + ending
    }

    internal nonisolated static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    private nonisolated static func availableVolumeBytes(for directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        return resolveAvailableVolumeBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity.map(Int64.init)
        )
    }

    private nonisolated static func isOutOfSpaceError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOSPC {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.ENOSPC.rawValue) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfSpaceError(underlying)
        }
        return false
    }

    private nonisolated static func copyIntoMusicDirectory(
        sourceURL: URL,
        preferredFilename: String,
        musicDirectoryURL: URL,
        copies: UnsavedCopies,
        availableBytesProvider: (@Sendable (URL) -> Int64?)? = nil
    ) throws -> (audioURL: URL, copiedLRCURL: URL?, note: URL) {
        let fm = FileManager.default
        try fm.createDirectory(at: musicDirectoryURL, withIntermediateDirectories: true)

        // Check available device storage before copying large lossless audio files.
        let sourceSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let available = availableBytesProvider?(musicDirectoryURL) ?? availableVolumeBytes(for: musicDirectoryURL)
        if let available,
           available <= copyStorageReserveBytes || sourceSize > available - copyStorageReserveBytes {
            throw CocoaError(.fileWriteOutOfSpace)
        }

        let safeFileName = shortName(WiFiBrowserTransferServer.sanitizeFilename(preferredFilename))
        let baseStem = URL(fileURLWithPath: safeFileName).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: safeFileName).pathExtension
        let safeStem = baseStem.isEmpty ? UUID().uuidString : baseStem

        let copyID = UUID()
        let tempCopy = UnsavedCopies.temporaryCopy(copyID, in: musicDirectoryURL)
        let note = copies.begin(copyID)
        var isCopied = false
        defer {
            try? fm.removeItem(at: tempCopy)
            if !isCopied { copies.remove(note) }
        }
        try fm.copyItem(at: sourceURL, to: tempCopy)
        // A copy keeps the protection of its original. A song from Mail could not be read while the device is locked,
        // and the music would stop there.
        try? fm.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: tempCopy.path
        )

        /// "01 Intro.mp3" of one album has its lyrics in "01 Intro.lrc". "01 Intro.flac" of another would show them too.
        func isTaken(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.path)
                || fm.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("lrc").path)
        }
        var candidate = musicDirectoryURL.appendingPathComponent(safeFileName)
        var counter = 2
        var finalURL: URL?
        for _ in 0..<100 {
            while isTaken(candidate) {
                let nextName = ext.isEmpty ? "\(safeStem)-\(counter)" : "\(safeStem)-\(counter).\(ext)"
                candidate = musicDirectoryURL.appendingPathComponent(nextName)
                counter += 1
            }
            do {
                copies.name(note, candidate.lastPathComponent)
                try fm.moveItem(at: tempCopy, to: candidate)
                finalURL = candidate
                break
            } catch let cocoaErr as CocoaError where cocoaErr.code == .fileWriteFileExists {
                let nextName = ext.isEmpty ? "\(safeStem)-\(counter)" : "\(safeStem)-\(counter).\(ext)"
                candidate = musicDirectoryURL.appendingPathComponent(nextName)
                counter += 1
            } catch let posixErr as POSIXError where posixErr.code == .EEXIST {
                let nextName = ext.isEmpty ? "\(safeStem)-\(counter)" : "\(safeStem)-\(counter).\(ext)"
                candidate = musicDirectoryURL.appendingPathComponent(nextName)
                counter += 1
            }
        }
        guard let finalURL else {
            throw CocoaError(.fileWriteFileExists)
        }
        isCopied = true

        // Preserve sibling `.lrc` sidecar next to the imported file when available.
        var copiedLRCURL: URL? = nil
        let sourceLRC = sourceURL.deletingPathExtension().appendingPathExtension("lrc")
        if fm.fileExists(atPath: sourceLRC.path) {
            let destLRC = finalURL.deletingPathExtension().appendingPathExtension("lrc")
            if !fm.fileExists(atPath: destLRC.path) {
                if (try? fm.copyItem(at: sourceLRC, to: destLRC)) != nil {
                    copiedLRCURL = destLRC
                }
            }
        }

        return (finalURL, copiedLRCURL, note)
    }

    /// Bounded per-directory sidecar artwork cache used during folder scans to avoid O(N^2)
    /// `contentsOfDirectory` calls and repeated `cover.jpg` reads/hashes for tracks in the same folder.
    internal final class SidecarArtworkDirectoryCache: @unchecked Sendable {
        private enum Entry {
            case missing
            case artwork(CachedArtwork)
        }

        private let lock = NSLock()
        private var order: [String] = []
        private var entries: [String: Entry] = [:]
        private let maxEntries: Int
        private(set) var directoryScanCount = 0

        init(maxEntries: Int = 8) {
            self.maxEntries = max(1, maxEntries)
        }

        func artwork(forDirectory dir: URL, loader: (URL) -> CachedArtwork?) -> CachedArtwork? {
            let key = dir.standardizedFileURL.path
            if let existing = lock.withLock({ entries[key] }) {
                switch existing {
                case .missing: return nil
                case .artwork(let cached): return cached
                }
            }

            let loaded = loader(dir)
            let entry: Entry = loaded.map(Entry.artwork) ?? .missing
            lock.withLock {
                directoryScanCount += 1
                if entries[key] == nil {
                    order.append(key)
                    if order.count > maxEntries {
                        let oldest = order.removeFirst()
                        entries.removeValue(forKey: oldest)
                    }
                }
                entries[key] = entry
            }
            return loaded
        }
    }

    private nonisolated static func loadAndInspectSidecarArtwork(in dir: URL) -> CachedArtwork? {
        guard let artData = loadSidecarArtworkData(in: dir),
              let dims = ArtworkManager.inspectImage(artData) else {
            return nil
        }
        return CachedArtwork(
            hash: dims.sha256,
            mimeType: dims.mimeType,
            width: dims.width,
            height: dims.height,
            data: artData
        )
    }

    private nonisolated static func loadSidecarArtworkData(in dir: URL) -> Data? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let byLowerName = Dictionary(
            entries.map { ($0.lastPathComponent.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for candidateName in sidecarImageNames {
            if let matchURL = byLowerName[candidateName],
               let data = try? Data(contentsOf: matchURL),
               !data.isEmpty {
                return data
            }
        }
        return nil
    }

    private nonisolated static func stripInboxTimestampPrefix(from filename: String) -> String {
        // ShareViewController prefixes staged files with `<8-hex-uuid>__<originalFilename>` to avoid collisions.
        if let separatorRange = filename.range(of: "__") {
            let remainder = String(filename[separatorRange.upperBound...])
            if !remainder.isEmpty {
                return remainder
            }
        }
        return filename
    }
}

private struct MobileImportRefusalError: Error {
    let reason: String
}

private struct MobileImportFailureError: Error {
    let reason: String
}
