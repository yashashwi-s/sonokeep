import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync

/// Structured summary produced by any import operation in `MobileImportManager`.
public struct MobileImportReport: Sendable, Equatable {
    public var importedCount: Int
    public var duplicatesSkipped: Int
    public var refusedCount: Int
    public var failedCount: Int
    public var linkedFolderFallbackNotice: String?
    public var refusalMessages: [String]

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

    public var firstRefusalMessage: String? {
        refusalMessages.first
    }

    public var summaryText: String {
        var parts: [String] = []
        if importedCount > 0 {
            let noun = importedCount == 1 ? "song" : "songs"
            parts.append("Added \(importedCount) \(noun).")
        }
        if duplicatesSkipped > 0 {
            let noun = duplicatesSkipped == 1 ? "duplicate" : "duplicates"
            parts.append("Skipped \(duplicatesSkipped) \(noun) already in your library.")
        }
        if refusedCount > 0 {
            let noun = refusedCount == 1 ? "file" : "files"
            parts.append("Skipped \(refusedCount) unsupported \(noun).")
        }
        if failedCount > 0 {
            let noun = failedCount == 1 ? "file" : "files"
            parts.append("Could not read \(failedCount) \(noun).")
        }
        if let notice = linkedFolderFallbackNotice, !notice.isEmpty {
            parts.append(notice)
        }
        if parts.isEmpty {
            return "No new audio files were found."
        }
        return parts.joined(separator: " ")
    }
}

/// Coordinates every standalone (zero-Mac) import path on iPhone and iPad:
/// Files & folder import, Linked Folders with security-scoped bookmarks, Music.app local non-DRM import,
/// Browser Wi-Fi Transfer server, Share Sheet inbox ingestion, Open in SonoKeep, and Sample Music generation.
@MainActor
public final class MobileImportManager: ObservableObject, MobileImportControlling {
    @Published public private(set) var isImporting: Bool = false
    @Published public private(set) var importProgressText: String? = nil
    @Published public private(set) var lastImportSummary: String? = nil
    @Published public private(set) var lastRefusalMessage: String? = nil
    @Published public private(set) var wifiTransferURL: String? = nil
    @Published public private(set) var isWiFiTransferRunning: Bool = false
    @Published public private(set) var wifiTransferErrorMessage: String? = nil

    @Published public private(set) var wifiLoopbackURL: String? = nil
    @Published public private(set) var wifiListeningPort: UInt16? = nil
    @Published public private(set) var wifiTransferPIN: String? = nil
    @Published public private(set) var isLocalWiFiAvailable: Bool = true
    @Published public private(set) var wifiTransfers: [WiFiTransferRecord] = []
    @Published public private(set) var linkedFolders: [LinkedFolderRecord] = []
    @Published public private(set) var lastImportReport: MobileImportReport? = nil

    public let database: LibraryDatabase?
    public let musicDirectoryURL: URL
    public let artworkCacheDirectoryURL: URL
    public let shareInboxDirectoryURL: URL
    public let linkedFoldersStore: LinkedFoldersStore

    private let appleMusicImporter: AppleMusicAppImporter
    private let preferredWiFiPort: UInt16
    private var wifiServer: WiFiBrowserTransferServer?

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
        self.linkedFoldersStore = linkedFoldersStore ?? LinkedFoldersStore()
        self.appleMusicImporter = appleMusicImporter
        self.preferredWiFiPort = preferredWiFiPort
        self.linkedFolders = self.linkedFoldersStore.allRecords()

        try? FileManager.default.createDirectory(at: musicDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artworkCacheDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: shareInboxDirectoryURL, withIntermediateDirectories: true)
    }

    deinit {
        wifiServer?.stop()
    }

    // MARK: - Files, Linked Folders & Open in SonoKeep

    /// Imports individual audio files or recursively scans selected folders.
    /// When `linkFolderIfPossible` is true, folders are linked in place via security-scoped bookmarks whenever
    /// the storage provider permits persistent access, falling back cleanly to copying into `musicDirectoryURL`.
    public func importFileURLs(_ urls: [URL], linkFolderIfPossible: Bool) async {
        guard !urls.isEmpty, let database else { return }

        isImporting = true
        importProgressText = "Preparing import"
        lastRefusalMessage = nil
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var newlyImportedTracks: [Track] = []
        var seenHashes = Set<String>()

        for rawURL in urls {
            let isDir: Bool = LinkedFoldersStore.withSecurityScopedAccess(to: rawURL) { scopedURL in
                (try? scopedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            }

            if isDir {
                if linkFolderIfPossible {
                    let linkResult = linkedFoldersStore.linkFolder(at: rawURL)
                    switch linkResult {
                    case .linked(let record, let resolvedURL):
                        try? await database.upsertSource(record.asLibrarySource())
                        let folderResult = await scanDirectory(
                            at: resolvedURL,
                            database: database,
                            inPlace: true,
                            sourceID: record.id,
                            linkedRootURL: resolvedURL,
                            seenHashes: &seenHashes
                        )
                        report.importedCount += folderResult.report.importedCount
                        report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                        report.refusedCount += folderResult.report.refusedCount
                        report.failedCount += folderResult.report.failedCount
                        report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                        newlyImportedTracks.append(contentsOf: folderResult.tracks)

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
                        report.linkedFolderFallbackNotice = reason
                        let folderResult = await scanDirectory(
                            at: rawURL,
                            database: database,
                            inPlace: false,
                            sourceID: nil,
                            linkedRootURL: nil,
                            seenHashes: &seenHashes
                        )
                        report.importedCount += folderResult.report.importedCount
                        report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                        report.refusedCount += folderResult.report.refusedCount
                        report.failedCount += folderResult.report.failedCount
                        report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                        newlyImportedTracks.append(contentsOf: folderResult.tracks)
                    }
                } else {
                    let folderResult = await scanDirectory(
                        at: rawURL,
                        database: database,
                        inPlace: false,
                        sourceID: nil,
                        linkedRootURL: nil,
                        seenHashes: &seenHashes
                    )
                    report.importedCount += folderResult.report.importedCount
                    report.duplicatesSkipped += folderResult.report.duplicatesSkipped
                    report.refusedCount += folderResult.report.refusedCount
                    report.failedCount += folderResult.report.failedCount
                    report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
                    newlyImportedTracks.append(contentsOf: folderResult.tracks)
                }
            } else {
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
                applySingleOutcome(outcome, to: &report, newlyImported: &newlyImportedTracks)
            }
        }

        await finalizeImportedTracks(newlyImportedTracks, in: database)
        applyFinishedReport(report, notifyLibrary: !newlyImportedTracks.isEmpty)
    }

    /// Re-scans every linked folder (on demand or on app foreground) to discover newly added files without copying.
    public func rescanLinkedFolders() async {
        guard let database else { return }
        let currentFolders = linkedFoldersStore.allRecords()
        guard !currentFolders.isEmpty else { return }

        isImporting = true
        importProgressText = "Scanning linked folders"
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var newlyImportedTracks: [Track] = []
        var removedAnyTracks = false
        var seenHashes = Set<String>()

        for record in currentFolders {
            importProgressText = "Scanning \(record.displayName)"
            guard let resolved = linkedFoldersStore.resolve(record: record) else {
                try? await database.markSourceOffline(sourceID: record.id, isOffline: true)
                linkedFoldersStore.updateScanStats(id: record.id, trackCount: record.lastTrackCount, isAvailable: false)
                continue
            }

            let isAccessible: Bool = LinkedFoldersStore.withSecurityScopedAccess(to: resolved.url) { scopedURL in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: scopedURL.path, isDirectory: &isDir)
                    && isDir.boolValue
                    && FileManager.default.isReadableFile(atPath: scopedURL.path)
            }

            guard isAccessible else {
                try? await database.markSourceOffline(sourceID: record.id, isOffline: true)
                linkedFoldersStore.updateScanStats(id: record.id, trackCount: record.lastTrackCount, isAvailable: false)
                continue
            }

            try? await database.markSourceOffline(sourceID: record.id, isOffline: false)

            let existingManifest = (try? await database.fetchScanManifest(sourceID: record.id)) ?? [:]
            let folderResult = await scanDirectory(
                at: resolved.url,
                database: database,
                inPlace: true,
                sourceID: record.id,
                linkedRootURL: resolved.url,
                existingManifest: existingManifest,
                seenHashes: &seenHashes
            )

            report.importedCount += folderResult.report.importedCount
            report.duplicatesSkipped += folderResult.report.duplicatesSkipped
            report.refusedCount += folderResult.report.refusedCount
            report.failedCount += folderResult.report.failedCount
            report.refusalMessages.append(contentsOf: folderResult.report.refusalMessages)
            newlyImportedTracks.append(contentsOf: folderResult.tracks)

            // Remove tracks whose files were deleted from an online linked folder.
            var staleTrackIDs: [UUID] = []
            for (path, fingerprints) in existingManifest where !folderResult.discoveredPaths.contains(path) {
                staleTrackIDs.append(contentsOf: fingerprints.map(\.id))
            }
            if !staleTrackIDs.isEmpty {
                try? await database.deleteTracks(ids: staleTrackIDs)
                removedAnyTracks = true
            }

            let remainingExisting = existingManifest.filter { folderResult.discoveredPaths.contains($0.key) }.values.reduce(0) { $0 + $1.count }
            let updatedTotal = remainingExisting + folderResult.tracks.count
            linkedFoldersStore.updateScanStats(id: record.id, trackCount: updatedTotal, isAvailable: true)
            if let refreshed = linkedFoldersStore.record(id: record.id) {
                try? await database.upsertSource(refreshed.asLibrarySource())
            }
        }

        linkedFolders = linkedFoldersStore.allRecords()
        await finalizeImportedTracks(newlyImportedTracks, in: database)
        applyFinishedReport(report, notifyLibrary: !newlyImportedTracks.isEmpty || removedAnyTracks)
    }

    /// Removes a linked folder bookmark and optionally removes its indexed tracks from the library database.
    public func unlinkFolder(id: UUID, removeTracks: Bool = true) async {
        linkedFoldersStore.remove(id: id)
        linkedFolders = linkedFoldersStore.allRecords()
        if let database {
            try? await database.deleteSource(id: id, deleteTracks: removeTracks)
            if removeTracks {
                NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
            }
        }
    }

    // MARK: - Sample Music

    /// Generates and imports the lossless multi-track gapless sample album with embedded cover art and `.lrc` lyrics.
    public func importSampleMusic() async {
        guard let database else { return }

        isImporting = true
        importProgressText = "Preparing sample album"
        lastRefusalMessage = nil
        defer {
            isImporting = false
            importProgressText = nil
        }

        let targetDir = musicDirectoryURL
        let generated: SampleMusicGenerator.GeneratedSampleAlbum
        do {
            generated = try await Task.detached(priority: .userInitiated) {
                try SampleMusicGenerator().generateAlbum(in: targetDir)
            }.value
        } catch {
            lastImportSummary = "Could not create sample music."
            return
        }

        var report = MobileImportReport()
        var newlyImported: [Track] = []
        var seenHashes = Set<String>()

        for (index, audioURL) in generated.audioFileURLs.enumerated() {
            importProgressText = "Importing sample track \(index + 1) of \(generated.audioFileURLs.count)"
            let outcome = await importSingleFileWithSecurityScope(
                sourceURL: audioURL,
                preferredFilename: audioURL.lastPathComponent,
                database: database,
                inPlace: true,
                sourceID: nil,
                linkedRootURL: musicDirectoryURL,
                seenHashes: &seenHashes
            )
            applySingleOutcome(outcome, to: &report, newlyImported: &newlyImported)
        }

        // Preserve explicit gapless & studio album classification on the sample album.
        for i in newlyImported.indices {
            newlyImported[i].isGapless = true
            newlyImported[i].albumType = "album"
            newlyImported[i].albumReleaseType = .album
        }

        await finalizeImportedTracks(newlyImported, in: database)
        applyFinishedReport(report, notifyLibrary: !newlyImported.isEmpty)
    }

    // MARK: - Music.app Local Library Importer

    public func importFromAppleMusicLibrary() async -> (imported: Int, skippedDRMOrCloud: Int, message: String) {
        guard let database else {
            let msg = "Library database is unavailable."
            lastImportSummary = msg
            return (0, 0, msg)
        }

        isImporting = true
        importProgressText = "Checking Music app library"
        lastRefusalMessage = nil
        defer {
            isImporting = false
            importProgressText = nil
        }

        final class TrackCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [Track] = []
            func append(_ track: Track) { lock.withLock { items.append(track) } }
            func all() -> [Track] { lock.withLock { items } }
        }
        let collector = TrackCollector()

        let summary = await appleMusicImporter.importLocalSongs(
            progress: { [weak self] status in
                await MainActor.run { [weak self] in
                    self?.importProgressText = status
                }
            },
            importExportedFile: { [weak self] exportedURL, suggestedFilename in
                guard let self else { return .failed("Importer unavailable.") }
                let outcome = await self.importExportedAppleMusicFile(
                    exportedURL: exportedURL,
                    suggestedFilename: suggestedFilename,
                    database: database
                )
                switch outcome {
                case .imported(let track):
                    collector.append(track)
                    try? await database.upsertTrack(track)
                    return .imported
                case .duplicate:
                    return .duplicate
                case .refused(let reason):
                    return .refused(reason)
                case .failed(let reason):
                    return .failed(reason)
                }
            }
        )

        let importedTracks = collector.all()
        if !importedTracks.isEmpty {
            await finalizeImportedTracks(importedTracks, in: database)
            NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
        }

        lastImportSummary = summary.message
        return (summary.imported, summary.skippedDRMOrCloud, summary.message)
    }

    private func importExportedAppleMusicFile(
        exportedURL: URL,
        suggestedFilename: String,
        database: LibraryDatabase
    ) async -> SingleFileImportOutcome {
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

        wifiTransferErrorMessage = nil

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWiFiTransfer-\(UUID().uuidString)", isDirectory: true)

        let server = WiFiBrowserTransferServer(
            stagingDirectory: stagingDir,
            onFileReceived: { [weak self] stagedURL, originalFilename in
                guard let self else {
                    return .failed(reason: "Import service is unavailable.")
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
            }
        )

        do {
            let info = try await server.start(preferredPort: preferredWiFiPort)
            self.wifiServer = server
            self.wifiTransferURL = info.displayURL
            self.wifiLoopbackURL = info.loopbackURL
            self.wifiListeningPort = info.port
            self.wifiTransferPIN = info.sessionPIN
            self.isLocalWiFiAvailable = info.isLocalWiFi
            self.isWiFiTransferRunning = true
            self.wifiTransferErrorMessage = nil
        } catch {
            self.wifiServer = nil
            self.wifiTransferURL = nil
            self.wifiLoopbackURL = nil
            self.wifiListeningPort = nil
            self.wifiTransferPIN = nil
            self.isWiFiTransferRunning = false
            let message = UserFacingErrorFormatter.format(
                error,
                fallback: "Could not start the local Wi-Fi transfer server."
            )
            self.wifiTransferErrorMessage = message
            self.lastImportSummary = message
        }
    }

    public func stopWiFiTransferServer() {
        wifiServer?.stop()
        wifiServer = nil
        isWiFiTransferRunning = false
        wifiTransferURL = nil
        wifiLoopbackURL = nil
        wifiListeningPort = nil
        wifiTransferPIN = nil
        wifiTransferErrorMessage = nil
    }

    private func handleIncomingWiFiFile(stagedURL: URL, originalFilename: String) async -> WiFiUploadImportOutcome {
        guard let database else {
            return .failed(reason: "Library database is unavailable.")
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

        switch outcome {
        case .imported(let track):
            await finalizeImportedTracks([track], in: database)
            NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
            lastImportSummary = "Added \(track.displayTitle) over Wi-Fi."
            return .imported(title: track.displayTitle, artist: track.artistDisplay)
        case .duplicate(let existing):
            return .duplicate(existingTitle: existing.displayTitle)
        case .refused(let reason):
            lastRefusalMessage = reason
            return .refused(reason: reason)
        case .failed(let reason):
            return .failed(reason: reason)
        }
    }

    // MARK: - Share Extension Inbox Ingestion

    /// Ingests all audio files queued in `MobileAppGroup.shareInboxDirectoryURL` by `SonoKeepShareExtension`.
    public func ingestShareExtensionInbox() async {
        guard let database else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: shareInboxDirectoryURL.path),
              let entries = try? fm.contentsOfDirectory(
                at: shareInboxDirectoryURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }

        let readyFiles = entries.filter { url in
            let ext = url.pathExtension.lowercased()
            if ext == "tmp" || ext == "skpart" || ext == "json" {
                return false
            }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard !readyFiles.isEmpty else { return }

        isImporting = true
        importProgressText = "Importing shared audio"
        defer {
            isImporting = false
            importProgressText = nil
        }

        var report = MobileImportReport()
        var newlyImported: [Track] = []
        var seenHashes = Set<String>()

        for (idx, inboxFileURL) in readyFiles.enumerated() {
            importProgressText = "Importing shared file \(idx + 1) of \(readyFiles.count)"
            let displayName = Self.stripInboxTimestampPrefix(from: inboxFileURL.lastPathComponent)
            let outcome = await importSingleFileWithSecurityScope(
                sourceURL: inboxFileURL,
                preferredFilename: displayName,
                database: database,
                inPlace: false,
                sourceID: nil,
                linkedRootURL: nil,
                seenHashes: &seenHashes
            )
            applySingleOutcome(outcome, to: &report, newlyImported: &newlyImported)
            try? fm.removeItem(at: inboxFileURL)
        }

        await finalizeImportedTracks(newlyImported, in: database)
        applyFinishedReport(report, notifyLibrary: !newlyImported.isEmpty)
    }

    // MARK: - Core Pipeline Helpers

    private enum SingleFileImportOutcome: Sendable {
        case imported(Track)
        case duplicate(existing: Track)
        case refused(reason: String)
        case failed(reason: String)
    }

    private struct DirectoryScanResult {
        var report: MobileImportReport
        var tracks: [Track]
        var discoveredPaths: Set<String>
        var totalKnownTrackCount: Int
    }

    private func scanDirectory(
        at rootURL: URL,
        database: LibraryDatabase,
        inPlace: Bool,
        sourceID: UUID?,
        linkedRootURL: URL?,
        existingManifest: [String: [TrackScanFingerprint]] = [:],
        seenHashes: inout Set<String>
    ) async -> DirectoryScanResult {
        let candidates: [URL] = await Task.detached(priority: .userInitiated) {
            LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { scopedRoot in
                Self.enumerateAudioCandidates(in: scopedRoot)
            }
        }.value

        var report = MobileImportReport()
        var tracks: [Track] = []
        var discoveredPaths = Set<String>()
        var unchangedCount = 0

        for (idx, fileURL) in candidates.enumerated() {
            let standardizedPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            discoveredPaths.insert(standardizedPath)

            if inPlace, let existingEntries = existingManifest[standardizedPath], let existing = existingEntries.first {
                let isUnchanged: Bool = LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                    guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                          let size = vals.fileSize else {
                        return false
                    }
                    let modDate = vals.contentModificationDate ?? .distantPast
                    return Int64(size) == existing.fileSize && abs(modDate.timeIntervalSince(existing.dateModified)) < 1.5
                }
                if isUnchanged {
                    unchangedCount += 1
                    continue
                }
            }

            importProgressText = "Importing \(idx + 1) of \(candidates.count)"

            let outcome: SingleFileImportOutcome = await LinkedFoldersStore.withSecurityScopedAccess(to: rootURL) { _ in
                await importSingleFile(
                    sourceURL: fileURL,
                    preferredFilename: fileURL.lastPathComponent,
                    database: database,
                    inPlace: inPlace,
                    sourceID: sourceID,
                    linkedRootURL: linkedRootURL,
                    seenHashes: &seenHashes
                )
            }
            applySingleOutcome(outcome, to: &report, newlyImported: &tracks)
        }

        return DirectoryScanResult(
            report: report,
            tracks: tracks,
            discoveredPaths: discoveredPaths,
            totalKnownTrackCount: unchangedCount + tracks.count
        )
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
        seenHashes: inout Set<String>
    ) async -> SingleFileImportOutcome {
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
        let inspectionResult: Result<(format: AudioFormat, contentSHA256: String), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let detectedMagic = MetadataIO.detectMagicFormat(at: sourceURL)
                let resolvedFormat = detectedMagic ?? AudioFormat.from(fileExtension: effectiveExt)
                let decision = SupportedMobileFormats.evaluate(format: resolvedFormat)
                if case .refused(_, let reason) = decision {
                    return .failure(MobileImportRefusalError(reason: reason))
                }
                if detectedMagic == nil {
                    return .failure(MobileImportFailureError(reason: "Could not read audio header in \(preferredFilename)."))
                }
                let hash = try SyncSHA256.hashFile(at: sourceURL)
                return .success((resolvedFormat, hash))
            } catch {
                return .failure(error)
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
                fallback: "Could not read this audio file."
            ))
        }

        // 3. Content-hash deduplication (by audio bytes, never by filename)
        if seenHashes.contains(contentSHA256) {
            if let existing = try? await database.fetchTrack(contentSHA256: contentSHA256) {
                return .duplicate(existing: existing)
            }
            return .duplicate(existing: Track(filePath: sourceURL.path, title: preferredFilename))
        }
        if let existing = try? await database.fetchTrack(contentSHA256: contentSHA256) {
            seenHashes.insert(contentSHA256)
            return .duplicate(existing: existing)
        }

        // 4. Read metadata, copy into app music container if not linked in place, load sidecar lyrics & artwork
        let musicDir = self.musicDirectoryURL
        let artCacheDir = self.artworkCacheDirectoryURL

        let preparedResult: Result<(track: Track, artworkToCache: CachedArtwork?), Error> = await Task.detached(priority: .userInitiated) {
            let finalURL: URL
            do {
                if inPlace {
                    finalURL = sourceURL.resolvingSymlinksInPath().standardizedFileURL
                } else {
                    finalURL = try Self.copyIntoMusicDirectory(
                        sourceURL: sourceURL,
                        preferredFilename: preferredFilename,
                        musicDirectoryURL: musicDir
                    )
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
                    let sidecar = LyricsManager.readSidecarLyrics(for: sourceURL)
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
                let chosenArtData: Data?
                if let primaryEmbedded = embeddedArtworks.first(where: { $0.kind == .frontCover }) ?? embeddedArtworks.first {
                    chosenArtData = primaryEmbedded.data
                } else {
                    chosenArtData = Self.loadSidecarArtworkData(near: sourceURL)
                }

                if let artData = chosenArtData, let dims = ArtworkManager.inspectImage(artData) {
                    track.artworkHash = dims.sha256
                    track.artworkWidth = dims.width
                    track.artworkHeight = dims.height
                    track.hasFrontCover = true
                    cachedArt = CachedArtwork(
                        hash: dims.sha256,
                        mimeType: dims.mimeType,
                        width: dims.width,
                        height: dims.height,
                        data: artData
                    )
                    Self.writeArtworkToDiskCache(cachedArt!, cacheDirectory: artCacheDir)
                }

                return .success((track, cachedArt))
            } catch {
                if !inPlace {
                    try? FileManager.default.removeItem(at: finalURL)
                }
                return .failure(error)
            }
        }.value

        switch preparedResult {
        case .success(let prepared):
            seenHashes.insert(contentSHA256)
            if let art = prepared.artworkToCache {
                try? await database.saveArtwork(
                    hash: art.hash,
                    mimeType: art.mimeType,
                    width: art.width,
                    height: art.height,
                    data: art.data
                )
            }
            return .imported(prepared.track)
        case .failure(let error):
            return .failed(reason: UserFacingErrorFormatter.format(
                error,
                fallback: "Could not import this audio file."
            ))
        }
    }

    private func finalizeImportedTracks(_ imported: [Track], in database: LibraryDatabase) async {
        guard !imported.isEmpty else { return }

        // Group newly imported tracks with any existing tracks belonging to the same albums so
        // `AlbumGrouper` classifies single/EP/album/compilation accurately.
        let affectedAlbumKeys = Set(imported.map { AlbumGrouper.canonicalAlbumKey(for: $0) })
        let existingAll = (try? await database.fetchAllTracks()) ?? []
        let importedIDs = Set(imported.map(\.id))
        let relatedExisting = existingAll.filter {
            !importedIDs.contains($0.id) && affectedAlbumKeys.contains(AlbumGrouper.canonicalAlbumKey(for: $0))
        }

        let grouped = AlbumGrouper.group(tracks: relatedExisting + imported)
        var releaseTypeByTrackID: [UUID: AlbumReleaseType] = [:]
        for album in grouped {
            for t in album.tracks {
                releaseTypeByTrackID[t.id] = album.releaseType
            }
        }

        var classified = imported
        for i in classified.indices {
            if let releaseType = releaseTypeByTrackID[classified[i].id] {
                classified[i].albumReleaseType = releaseType
            }
        }

        try? await database.upsertTracks(classified)
    }

    private func applySingleOutcome(
        _ outcome: SingleFileImportOutcome,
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
        case .failed:
            report.failedCount += 1
        }
    }

    private func applyFinishedReport(_ report: MobileImportReport, notifyLibrary: Bool) {
        lastImportReport = report
        lastImportSummary = report.summaryText
        lastRefusalMessage = report.firstRefusalMessage
        if notifyLibrary {
            NotificationCenter.default.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
        }
    }

    // MARK: - Non-Isolated Filesystem Utilities

    private nonisolated static func enumerateAudioCandidates(in rootURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let knownAudioExtensions = SupportedMobileFormats.supportedExtensions
            .union(SupportedMobileFormats.refusedExtensions)

        var results: [URL] = []
        for case let itemURL as URL in enumerator {
            let name = itemURL.lastPathComponent
            if name.hasPrefix(".") || name.hasPrefix("._") {
                continue
            }
            guard (try? itemURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let ext = itemURL.pathExtension.lowercased()
            if knownAudioExtensions.contains(ext) {
                results.append(itemURL)
            }
        }
        return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private nonisolated static func copyIntoMusicDirectory(
        sourceURL: URL,
        preferredFilename: String,
        musicDirectoryURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: musicDirectoryURL, withIntermediateDirectories: true)

        let safeFileName = WiFiBrowserTransferServer.sanitizeFilename(preferredFilename)
        let baseStem = URL(fileURLWithPath: safeFileName).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: safeFileName).pathExtension
        let safeStem = baseStem.isEmpty ? UUID().uuidString : baseStem

        var candidate = musicDirectoryURL.appendingPathComponent(safeFileName)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(safeStem)-\(counter)" : "\(safeStem)-\(counter).\(ext)"
            candidate = musicDirectoryURL.appendingPathComponent(nextName)
            counter += 1
        }

        let tempCopy = musicDirectoryURL.appendingPathComponent(".\(UUID().uuidString).sktmp")
        defer { try? fm.removeItem(at: tempCopy) }
        try fm.copyItem(at: sourceURL, to: tempCopy)
        try fm.moveItem(at: tempCopy, to: candidate)

        // Preserve sibling `.lrc` sidecar next to the imported file when available.
        let sourceLRC = sourceURL.deletingPathExtension().appendingPathExtension("lrc")
        if fm.fileExists(atPath: sourceLRC.path) {
            let destLRC = candidate.deletingPathExtension().appendingPathExtension("lrc")
            if !fm.fileExists(atPath: destLRC.path) {
                try? fm.copyItem(at: sourceLRC, to: destLRC)
            }
        }

        return candidate
    }

    private nonisolated static func loadSidecarArtworkData(near audioURL: URL) -> Data? {
        let dir = audioURL.deletingLastPathComponent()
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

    private nonisolated static func writeArtworkToDiskCache(_ artwork: CachedArtwork, cacheDirectory: URL) {
        let ext = artwork.mimeType.lowercased().contains("png") ? "png" : "jpg"
        let dest = cacheDirectory.appendingPathComponent("\(artwork.hash).\(ext)")
        guard !FileManager.default.fileExists(atPath: dest.path) else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? artwork.data.write(to: dest, options: .atomic)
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
