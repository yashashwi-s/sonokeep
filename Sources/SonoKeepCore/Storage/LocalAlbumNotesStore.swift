import Foundation

// MARK: - Album Note Models

/// A personal local journal entry attached to an album (memories, pressing notes, where/when acquired).
/// Persisted in plain human-readable JSON (`album-notes.json`) with zero cloud or database lock-in.
public struct AlbumNoteRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String { albumKey }
    public var albumKey: String
    public var albumTitle: String
    public var albumArtist: String
    public var note: String
    public var acquiredNote: String
    public var updatedAt: Date

    public var isEmpty: Bool {
        note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        albumKey: String,
        albumTitle: String,
        albumArtist: String,
        note: String = "",
        acquiredNote: String = "",
        updatedAt: Date = Date()
    ) {
        self.albumKey = albumKey
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.note = note
        self.acquiredNote = acquiredNote
        self.updatedAt = updatedAt
    }
}

/// Versioned, human-readable JSON envelope written to `album-notes.json`.
public struct AlbumNotesArchive: Codable, Sendable, Hashable {
    public let schemaVersion: Int
    public let updatedAt: Date
    public let notes: [AlbumNoteRecord]

    public init(schemaVersion: Int = 1, updatedAt: Date = Date(), notes: [AlbumNoteRecord]) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.notes = notes
    }
}

// MARK: - Local Album Notes Store

/// Thread-safe actor persisting personal album notes to a human-readable, zero-lock-in JSON file
/// (`album-notes.json`) with atomic writes and optional Markdown archive export.
/// Compiles and runs identically on macOS 14+ and iOS 17+.
public actor LocalAlbumNotesStore {
    public static let defaultFilename = "album-notes.json"
    public static let defaultMarkdownFilename = "album-notes.md"
    public static let maxAcquiredNoteLength = 200
    public static let maxNoteLength = 4000

    /// Shared store backed by `<Application Support>/SonoKeep/album-notes.json`.
    public static let shared = LocalAlbumNotesStore()

    public let storageURL: URL
    private var recordsByKey: [String: AlbumNoteRecord]
    private var hasAttemptedInitialLoad = false
    private var needsReloadBeforeWriting = false
    public private(set) var lastLoadErrorMessage: String?

    internal var isLoadedFromDiskForTesting: Bool {
        hasAttemptedInitialLoad
    }

    public var hasUnreadDiskError: Bool {
        ensureLoadedIfNeeded()
        return needsReloadBeforeWriting
    }

    public static var defaultStorageURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("SonoKeep", isDirectory: true)
            .appendingPathComponent(defaultFilename)
    }

    public init(storageURL: URL = LocalAlbumNotesStore.defaultStorageURL) {
        self.storageURL = storageURL.standardizedFileURL
        self.recordsByKey = [:]
    }

    /// Copies a legacy `album-notes.json` file into a new storage destination (such as an iOS App Group
    /// container) if the destination does not yet exist and the legacy file is valid.
    @discardableResult
    public static func migrateLegacyFileIfNeeded(from legacyURL: URL, to destinationURL: URL) -> Bool {
        let source = legacyURL.standardizedFileURL
        let destination = destinationURL.standardizedFileURL
        guard source != destination else { return false }
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path),
              !fm.fileExists(atPath: destination.path) else {
            return false
        }
        do {
            let parent = destination.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try Data(contentsOf: source)
            _ = try decodeRecords(from: data)
            try data.write(to: destination, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Writes the notes for a library that is opened from a backup: those of the backup and those of today, and of two for one
    /// album the newer one. So nothing written since then gets lost, and a backup from another Mac brings its own.
    public static func writeNotes(ofBackup backup: Data?, andOf current: URL, to destination: URL) throws {
        let today = try? Data(contentsOf: current)
        let old = backup.flatMap { try? decodeRecords(from: $0) }, new = today.flatMap { try? decodeRecords(from: $0) }
        guard let old, let new else {
            // Notes that can't be read are kept as they are, too.
            if let only = old != nil ? backup : (today ?? backup) { try only.write(to: destination, options: [.atomic]) }
            return
        }
        try write(old.merging(new) { $0.updatedAt > $1.updatedAt ? $0 : $1 }, to: destination, timestamp: Date())
    }

    // MARK: - Canonical Album Key Helpers

    /// Returns the canonical normalized album key matching `AlbumGrouper.canonicalAlbumKey(for:)`.
    public nonisolated static func albumKey(for track: Track) -> String {
        AlbumGrouper.canonicalAlbumKey(for: track)
    }

    /// Returns the canonical normalized album key for a `GroupedAlbum`.
    public nonisolated static func albumKey(for album: GroupedAlbum) -> String {
        album.id
    }

    /// Computes a canonical normalized album key from explicit display artist and album title strings.
    public nonisolated static func albumKey(albumArtist: String, albumTitle: String) -> String {
        let (baseAlbum, _) = AlbumGrouper.stripDiscSuffix(from: albumTitle)
        let normAlbum = AlbumGrouper.normalizeGroupingToken(baseAlbum.isEmpty ? "Unknown Album" : baseAlbum)
        let cleanArtist = AlbumGrouper.cleanDisplayString(albumArtist)
        let normArtist = AlbumGrouper.normalizeGroupingToken(cleanArtist.isEmpty ? "Unknown Artist" : cleanArtist)
        return "\(normArtist)|\(normAlbum)"
    }

    // MARK: - Read API

    private func ensureLoadedIfNeeded() {
        guard !hasAttemptedInitialLoad else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path) else {
            recordsByKey = [:]
            needsReloadBeforeWriting = false
            lastLoadErrorMessage = nil
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: storageURL.deletingLastPathComponent().path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                hasAttemptedInitialLoad = true
            }
            return
        }
        hasAttemptedInitialLoad = true
        do {
            recordsByKey = try Self.decodeRecords(from: Data(contentsOf: storageURL))
            needsReloadBeforeWriting = false
            lastLoadErrorMessage = nil
        } catch {
            needsReloadBeforeWriting = true
            lastLoadErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't read saved album notes.")
            )
        }
    }

    private func retryReloadFromDiskIfNeeded() {
        if !hasAttemptedInitialLoad {
            ensureLoadedIfNeeded()
            return
        }
        guard needsReloadBeforeWriting else { return }
        do {
            try reloadFromDisk()
            lastLoadErrorMessage = nil
        } catch {
            lastLoadErrorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Couldn't read saved album notes.")
            )
        }
    }

    public func note(forKey albumKey: String) -> AlbumNoteRecord? {
        retryReloadFromDiskIfNeeded()
        return recordsByKey[albumKey]
    }

    public func note(for track: Track) -> AlbumNoteRecord? {
        note(forKey: Self.albumKey(for: track))
    }

    public func note(for album: GroupedAlbum) -> AlbumNoteRecord? {
        note(forKey: Self.albumKey(for: album))
    }

    /// Returns all saved non-empty album notes sorted alphabetically by artist then album title.
    public func allNotes() -> [AlbumNoteRecord] {
        retryReloadFromDiskIfNeeded()
        return Self.sortedRecords(Array(recordsByKey.values))
    }

    // MARK: - Write & Persistence API

    /// Saves or updates an album note atomically on disk.
    /// If both `note` and `acquiredNote` are empty after trimming, deletes the entry and returns `nil`.
    @discardableResult
    public func save(
        albumKey: String,
        albumTitle: String,
        albumArtist: String,
        note: String,
        acquiredNote: String = "",
        updatedAt: Date = Date()
    ) throws -> AlbumNoteRecord? {
        ensureLoadedIfNeeded()
        let trimmedNote = String(
            note.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxNoteLength)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAcquired = String(
            acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxAcquiredNoteLength)
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedNote.isEmpty && trimmedAcquired.isEmpty {
            try commit(nil, forKey: albumKey, timestamp: updatedAt)
            return nil
        }

        // Older than the stored note means an edit made here to a note from a device whose clock runs ahead
        // (a sync never writes an older note), so it has to count as the later one.
        // The file keeps whole seconds. The same time has to hold here and after the app starts again, or the old text wins.
        var updatedAt = Date(timeIntervalSince1970: updatedAt.timeIntervalSince1970.rounded(.up))
        if let stored = self.note(forKey: albumKey), updatedAt < stored.updatedAt
            || (updatedAt == stored.updatedAt && (trimmedNote != stored.note || trimmedAcquired != stored.acquiredNote)) {
            updatedAt = Date(timeIntervalSince1970: stored.updatedAt.timeIntervalSince1970.rounded(.up) + 1)
        }

        let cleanTitle = AlbumGrouper.stripDiscSuffix(from: albumTitle).baseTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = AlbumGrouper.cleanDisplayString(albumArtist)

        let record = AlbumNoteRecord(
            albumKey: albumKey,
            albumTitle: cleanTitle.isEmpty ? "Unknown Album" : cleanTitle,
            albumArtist: cleanArtist.isEmpty ? "Unknown Artist" : cleanArtist,
            note: trimmedNote,
            acquiredNote: trimmedAcquired,
            updatedAt: updatedAt
        )
        try commit(record, forKey: albumKey, timestamp: updatedAt)
        return record
    }

    /// Saves or clears a pre-constructed `AlbumNoteRecord` atomically on disk.
    @discardableResult
    public func save(_ record: AlbumNoteRecord) throws -> AlbumNoteRecord? {
        try save(
            albumKey: record.albumKey,
            albumTitle: record.albumTitle,
            albumArtist: record.albumArtist,
            note: record.note,
            acquiredNote: record.acquiredNote,
            updatedAt: record.updatedAt
        )
    }

    /// Removes the saved note for `albumKey` and persists atomically.
    public func delete(forKey albumKey: String) throws {
        try commit(nil, forKey: albumKey, timestamp: Date())
    }

    private func commit(_ record: AlbumNoteRecord?, forKey key: String, timestamp: Date) throws {
        ensureLoadedIfNeeded()
        // Never overwrite an unreadable journal with an empty, newly initialized dictionary.
        if needsReloadBeforeWriting { try reloadFromDisk() }
        let previous = recordsByKey[key]
        recordsByKey[key] = record
        do {
            try persistToDisk(timestamp: timestamp)
            hasAttemptedInitialLoad = true
        } catch {
            recordsByKey[key] = previous
            throw error
        }
    }

    /// Reloads notes directly from `storageURL` on disk.
    public func reloadFromDisk() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path) else {
            recordsByKey = [:]
            needsReloadBeforeWriting = false
            lastLoadErrorMessage = nil
            var isDirectory: ObjCBool = false
            hasAttemptedInitialLoad = fm.fileExists(
                atPath: storageURL.deletingLastPathComponent().path,
                isDirectory: &isDirectory
            ) && isDirectory.boolValue
            return
        }
        hasAttemptedInitialLoad = true
        needsReloadBeforeWriting = true
        let data = try Data(contentsOf: storageURL)
        recordsByKey = try Self.decodeRecords(from: data)
        needsReloadBeforeWriting = false
        lastLoadErrorMessage = nil
    }

    // MARK: - Zero-Lock-In Markdown Export

    /// Renders all saved album notes as a readable, plain Markdown journal grouped by artist.
    public func exportMarkdown() -> String {
        let sorted = allNotes()
        var lines: [String] = []
        lines.append("# SonoKeep Album Notes")
        lines.append("")

        if sorted.isEmpty {
            lines.append("No album notes recorded yet.")
            return lines.joined(separator: "\n") + "\n"
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone.current
        dateFormatter.dateFormat = "yyyy-MM-dd"

        var currentArtistKey: String? = nil

        for record in sorted {
            let artistKey = AlbumGrouper.normalizeGroupingToken(record.albumArtist)
            if artistKey != currentArtistKey {
                lines.append("## \(record.albumArtist)")
                lines.append("")
                currentArtistKey = artistKey
            }

            lines.append("### \(record.albumTitle)")
            if !record.acquiredNote.isEmpty {
                lines.append("- **Acquired:** \(record.acquiredNote)")
            }
            lines.append("- **Updated:** \(dateFormatter.string(from: record.updatedAt))")
            if !record.note.isEmpty {
                lines.append("")
                lines.append(record.note)
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    /// Writes the Markdown album notes journal atomically to `url` (defaults to `album-notes.md`
    /// alongside `album-notes.json` inside the SonoKeep data folder).
    @discardableResult
    public func writeMarkdownArchive(to url: URL? = nil) throws -> URL {
        let targetURL = url?.standardizedFileURL
            ?? storageURL.deletingLastPathComponent().appendingPathComponent(Self.defaultMarkdownFilename)
        let parent = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let markdown = exportMarkdown()
        guard let data = markdown.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: targetURL, options: [.atomic])
        return targetURL
    }

    // MARK: - Internal Serialization

    private func persistToDisk(timestamp: Date) throws {
        let parent = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Self.write(recordsByKey, to: storageURL, timestamp: timestamp)
    }

    private static func write(_ records: [String: AlbumNoteRecord], to url: URL, timestamp: Date) throws {
        let archive = AlbumNotesArchive(
            schemaVersion: 1,
            updatedAt: timestamp,
            notes: sortedRecords(Array(records.values))
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)
        try data.write(to: url, options: [.atomic])
    }

    private static func sortedRecords(_ records: [AlbumNoteRecord]) -> [AlbumNoteRecord] {
        records.sorted { lhs, rhs in
            let artistCmp = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
            if artistCmp != .orderedSame { return artistCmp == .orderedAscending }
            let albumCmp = lhs.albumTitle.localizedStandardCompare(rhs.albumTitle)
            if albumCmp != .orderedSame { return albumCmp == .orderedAscending }
            return lhs.albumKey < rhs.albumKey
        }
    }

    private static func decodeRecords(from data: Data) throws -> [String: AlbumNoteRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let list: [AlbumNoteRecord]
        if let archive = try? decoder.decodeStored(AlbumNotesArchive.self, from: data) {
            list = archive.notes
        } else {
            list = try decoder.decodeStored([AlbumNoteRecord].self, from: data)
        }

        var map: [String: AlbumNoteRecord] = [:]
        map.reserveCapacity(list.count)
        for item in list where !item.isEmpty {
            map[item.albumKey] = item
        }
        return map
    }
}
