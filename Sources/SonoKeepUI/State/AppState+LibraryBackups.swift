import Foundation
import SonoKeepCore
import SonoKeepMetadata

public struct LibraryBackupFile: Identifiable, Sendable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let date: Date
    public let size: Int64
}

public struct LibraryRecoveryNotice: Identifiable, Sendable {
    public enum Problem: Sendable {
        case cannotOpen(String)
        case damaged
    }

    public let id = UUID()
    public let problem: Problem
    public let latestBackup: LibraryBackupFile?
}

// MARK: - Automatic Backups

extension AppState {
    public var libraryBackupsFolder: URL {
        activeLibraryDirectory.appendingPathComponent("Backups", isDirectory: true)
    }

    /// Newest first.
    public func libraryBackups() async -> [LibraryBackupFile] {
        let folder = libraryBackupsFolder
        return await Task.detached(priority: .userInitiated) { Self.backupFiles(in: folder) }.value
    }

    /// Makes a backup whenever the newest one is older than the interval, also right after a start. Counting only the time
    /// the app is open would never reach a day for people who quit it every evening.
    public func startAutoBackupLoop() {
        backupTask?.cancel()
        guard primaryState == nil, !isUsingInMemoryDatabase else { return }
        let folder = libraryBackupsFolder
        backupTask = Task { [weak self] in
            // The first minute belongs to the user.
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                guard let hours = self?.preferences.autoBackupIntervalHours else { return }
                let newest = await Task.detached(priority: .utility) { Self.backupFiles(in: folder).first?.date }.value
                guard !Task.isCancelled else { return }
                let due = Self.nextBackupDate(after: newest, intervalHours: hours, now: Date())
                if due <= Date() { await self?.createDatabaseBackup(silent: true) }
                // Checks the clock again instead of trusting one long wait, because the Mac may sleep in between.
                try? await Task.sleep(for: .seconds(min(max(due.timeIntervalSinceNow, 900), 3_600)))
            }
        }
    }

    nonisolated static func nextBackupDate(after newest: Date?, intervalHours: Int, now: Date) -> Date {
        guard let newest else { return now }
        return min(newest, now).addingTimeInterval(Double(max(1, intervalHours)) * 3_600)
    }

    @discardableResult
    public func createDatabaseBackup(silent: Bool = false) async -> Bool {
        if let primary = primaryState { return await primary.createDatabaseBackup(silent: silent) }
        guard !isUsingInMemoryDatabase, let file = database.databaseURL else {
            if !silent {
                showToast(String(localized: "Backup Unavailable"), detail: String(localized: "Running in temporary in-memory database mode."), isError: true)
            }
            return false
        }
        // An empty library must not push out backups of a full one.
        if silent && libraryStats.totalTracks == 0 { return false }
        guard !isSwitchingLibrary, beginWriteOperation() else { return false }
        defer { endWriteOperation() }
        let generation = activeLibraryGeneration
        let folder = libraryBackupsFolder
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = folder.appendingPathComponent("library-backup-\(stamp).sqlite")
        do {
            try await Task.detached(priority: silent ? .utility : .userInitiated) {
                try LibraryDatabase.copyLibraryFile(at: file, to: destination)
                for old in Self.backupsToRemove(Self.backupFiles(in: folder)) {
                    try? FileManager.default.removeItem(at: old.url)
                }
            }.value
            hasSaidFailedBackup = false
            if !silent { showToast(String(localized: "Backup Created"), detail: destination.lastPathComponent, file: destination) }
            return true
        } catch {
            if error is LibraryFileDamagedError, activeLibraryGeneration == generation {
                await offerLibraryBackup(.damaged)
            } else if !silent || (!hasSaidFailedBackup && activeLibraryGeneration == generation) {
                hasSaidFailedBackup = true
                showToast(String(localized: "Backup Failed"), detail: error.plainText, isError: true, durationSeconds: silent ? 12 : 3.5)
            }
            return false
        }
    }

    nonisolated static func backupFiles(in folder: URL) -> [LibraryBackupFile] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(backupFileKeys), options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix("library-backup-") }
            .compactMap { backupFile(at: $0) }.sorted { $0.date > $1.date }
    }

    private nonisolated static var backupFileKeys: Set<URLResourceKey> { [.creationDateKey, .contentModificationDateKey, .fileSizeKey] }

    private nonisolated static func backupFile(at url: URL) -> LibraryBackupFile? {
        guard let values = try? url.resourceValues(forKeys: backupFileKeys),
              let date = values.creationDate ?? values.contentModificationDate else { return nil }
        return LibraryBackupFile(url: url, date: date, size: Int64(values.fileSize ?? 0))
    }

    /// The backups and the copies an update made of the library before it changed anything, newest first. These copies are only
    /// for a library that does not open: they are never cleared away with the backups.
    nonisolated static func filesToGoBackTo(in backups: URL, library: URL) -> [LibraryBackupFile] {
        let copies = (5...LibraryDatabase.currentSchemaVersion).compactMap {
            backupFile(at: LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: $0))
        }
        return (backupFiles(in: backups) + copies).sorted { $0.date > $1.date }
    }

    /// Keeps the three newest backups and one for each earlier day, ten in all. A mistake is often noticed days later.
    nonisolated static func backupsToRemove(_ newestFirst: [LibraryBackupFile], keep: Int = 10) -> [LibraryBackupFile] {
        guard newestFirst.count > keep else { return [] }
        var kept = Set(newestFirst.prefix(3).map(\.url))
        var days = Set<Date>()
        for file in newestFirst where kept.count < keep && days.insert(Calendar.current.startOfDay(for: file.date)).inserted {
            kept.insert(file.url)
        }
        for file in newestFirst where kept.count < keep { kept.insert(file.url) }
        return newestFirst.filter { !kept.contains($0.url) }
    }
}

// MARK: - Restoring

extension AppState {
    func offerLibraryBackup(_ problem: LibraryRecoveryNotice.Problem) async {
        guard libraryRecoveryNotice == nil else { return }
        let folder = libraryBackupsFolder, library = activeLibraryDirectory.appendingPathComponent("library.sqlite")
        let latest = await Task.detached(priority: .userInitiated) {
            Self.filesToGoBackTo(in: folder, library: library).first { LibraryDatabase.isIntactLibrary(at: $0.url) }
        }.value
        reviewPromptManager.recordSessionError()
        libraryRecoveryNotice = LibraryRecoveryNotice(problem: problem, latestBackup: latest)
    }

    /// Opens a backup as a library of its own and switches to it. The current library and the backup stay as they are.
    @discardableResult
    public func restoreLibraryBackup(from backup: URL) async -> LibrarySwitchOutcome {
        if let primary = primaryState { return await primary.restoreLibraryBackup(from: backup) }
        let current = activeLibraryEntry ?? LibraryCatalogEntry(
            name: String(localized: "Main Library"), directoryPath: activeLibraryDirectory.path
        )
        let values = try? backup.resourceValues(forKeys: [.creationDateKey])
        let day = (values?.creationDate ?? Date()).formatted(date: .abbreviated, time: .shortened)
        let folder = appDataDirectory
            .appendingPathComponent("Libraries", isDirectory: true)
            .appendingPathComponent("Backup-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .standardizedFileURL
        let notes = activeLibraryDirectory.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        let work = runningWork.begin(String(localized: "Opening the backup…"), canStop: false)
        defer { runningWork.end(work) }
        do {
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let library = folder.appendingPathComponent("library.sqlite")
                try fm.copyItem(at: backup, to: library)
                // A file saved while an app had it open keeps its latest changes next to it.
                try? fm.copyItem(atPath: backup.path + "-wal", toPath: library.path + "-wal")
                try LibraryDatabase.prepareRestoredLibrary(at: library)
                await Self.forgetPairedPhones(inCopy: library)
                try LocalAlbumNotesStore.writeNotes(
                    ofBackup: LibraryDatabase.takeAlbumNotes(outOf: library), andOf: notes,
                    to: folder.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
                )
            }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            let message = error is LibraryFileDamagedError
                ? String(localized: "This backup is damaged or isn’t a SonoKeep library. Choose another one.")
                : error.plainText
            return LibrarySwitchOutcome(succeeded: false, activeLibrary: current, errorMessage: message)
        }

        let entry = LibraryCatalogEntry(
            name: String(localized: "\(current.name) (backup from \(day))"), directoryPath: folder.path
        )
        let outcome = await switchLibrary(to: entry, stopActivePlayback: true)
        if outcome.succeeded {
            libraryRecoveryNotice = nil
        } else {
            pendingLibrarySwitchPrecheck = nil
            libraryCatalog.removeAll { $0.id == entry.id }
            persistLibraryCatalog()
            try? FileManager.default.removeItem(at: folder)
        }
        return outcome
    }
}

// MARK: - Moved Files

extension Track {
    /// Takes over where another row says the song is, and nothing else.
    mutating func takeLocation(of other: Track) {
        filePath = other.filePath
        sourceID = other.sourceID
        cueSheetPath = other.cueSheetPath
        volumeUUID = other.volumeUUID
        relativePath = other.relativePath
        isOffline = other.isOffline
    }
}

extension AppState {
    /// Points songs at their files in a new place. Ratings, plays and playlists stay with them. If a scan already added the
    /// moved file as a new song, both become one. Returns how many songs were found again.
    @discardableResult
    public func relinkMovedFiles(_ matches: [RelinkCandidate]) async throws -> Int {
        if let primary = primaryState { return try await primary.relinkMovedFiles(matches) }
        guard beginWriteOperation() else { return 0 }
        defer { endWriteOperation() }
        let matchByID = Dictionary(matches.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        // The list of matches may be older than the library. A song that is back where it was stays there, and so does
        // one whose match is gone again.
        let known = try await database.fetchTracks(ids: matches.map(\.trackID), includeBlobs: true)
        // Asking a server for thousands of files takes many seconds, so the window does not wait for it.
        let (foundIDs, volumes) = await Task.detached(priority: .userInitiated) { () -> ([UUID], [UUID: String]) in
            let rows = known.filter { row in
                guard let match = matchByID[row.id] else { return false }
                return !FileManager.default.fileExists(atPath: row.filePath)
                    && FileManager.default.fileExists(atPath: match.candidatePath)
            }
            var volumes: [UUID: String] = [:]
            for row in rows {
                guard let match = matchByID[row.id] else { continue }
                volumes[row.id] = try? URL(fileURLWithPath: match.candidatePath).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            }
            return (rows.map(\.id), volumes)
        }.value
        // As they are now: one can have been rated or played meanwhile.
        let rows = try await database.fetchTracks(ids: foundIDs, includeBlobs: true)
        let operationName = String(localized: "Relink Moved Files (\(rows.count))")
        var transaction = TagEditTransaction(operationName: operationName, modifiedFilesOnDisk: false)
        var updated: [UUID: Track] = [:]
        var replaced: [UUID: UUID] = [:]
        for row in rows {
            guard let match = matchByID[row.id] else { continue }
            var track = row
            track.filePath = match.candidatePath
            track.cueSheetPath = match.cueSheetPath ?? track.cueSheetPath
            track.sourceID = Self.resolveMatchingSourceID(forFilePath: track.filePath, sources: sources)
            track.volumeUUID = volumes[row.id]
            track.relativePath = nil
            track.isOffline = false
            for twin in try await database.fetchTracks(canonicalFilePath: track.filePath)
            where matchByID[twin.id] == nil && twin.cueTrackNumber == track.cueTrackNumber {
                replaced[twin.id] = track.id
                if track.rating == 0 { track.rating = twin.rating }
                track.isLoved = track.isLoved || twin.isLoved
                track.playCount = max(track.playCount, twin.playCount)
                track.skipCount = max(track.skipCount, twin.skipCount)
                track.lastPlayed = [track.lastPlayed, twin.lastPlayed].compactMap(\.self).max()
            }
            updated[track.id] = track
            transaction.snapshots.append(TagSnapshot(
                transactionID: transaction.id, trackID: row.id, filePath: row.filePath, operationName: operationName, previousTrack: row
            ))
        }
        guard !updated.isEmpty else { return 0 }
        try await database.saveTagEdit(Array(updated.values), as: transaction, updatedTracksByID: updated, replacing: replaced)
        tagTransactions = (try? await database.fetchTagTransactions(limit: 100)) ?? tagTransactions
        manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
        await reloadTracksFromDatabase()
        runHealthScan()
        return updated.count
    }
}
