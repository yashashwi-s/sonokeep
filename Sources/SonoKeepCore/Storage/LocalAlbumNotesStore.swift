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

    /// Shared store backed by `<Application Support>/SonoKeep/album-notes.json`.
    public static let shared = LocalAlbumNotesStore()

    public let storageURL: URL
    private var recordsByKey: [String: AlbumNoteRecord]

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
        self.recordsByKey = Self.loadFromDiskUnchecked(at: storageURL.standardizedFileURL)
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

    public func note(forKey albumKey: String) -> AlbumNoteRecord? {
        recordsByKey[albumKey]
    }

    public func note(for track: Track) -> AlbumNoteRecord? {
        recordsByKey[Self.albumKey(for: track)]
    }

    public func note(for album: GroupedAlbum) -> AlbumNoteRecord? {
        recordsByKey[Self.albumKey(for: album)]
    }

    /// Returns all saved non-empty album notes sorted alphabetically by artist then album title.
    public func allNotes() -> [AlbumNoteRecord] {
        Self.sortedRecords(Array(recordsByKey.values))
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
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAcquired = acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedNote.isEmpty && trimmedAcquired.isEmpty {
            recordsByKey.removeValue(forKey: albumKey)
            try persistToDisk(timestamp: updatedAt)
            return nil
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
        recordsByKey[albumKey] = record
        try persistToDisk(timestamp: updatedAt)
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
        recordsByKey.removeValue(forKey: albumKey)
        try persistToDisk(timestamp: Date())
    }

    /// Reloads notes directly from `storageURL` on disk.
    public func reloadFromDisk() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path) else {
            recordsByKey = [:]
            return
        }
        let data = try Data(contentsOf: storageURL)
        recordsByKey = try Self.decodeRecords(from: data)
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

        let archive = AlbumNotesArchive(
            schemaVersion: 1,
            updatedAt: timestamp,
            notes: Self.sortedRecords(Array(recordsByKey.values))
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)
        try data.write(to: storageURL, options: [.atomic])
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

    private static func loadFromDiskUnchecked(at url: URL) -> [String: AlbumNoteRecord] {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? decodeRecords(from: data) else {
            return [:]
        }
        return decoded
    }

    private static func decodeRecords(from data: Data) throws -> [String: AlbumNoteRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let list: [AlbumNoteRecord]
        if let archive = try? decoder.decode(AlbumNotesArchive.self, from: data) {
            list = archive.notes
        } else {
            list = try decoder.decode([AlbumNoteRecord].self, from: data)
        }

        var map: [String: AlbumNoteRecord] = [:]
        map.reserveCapacity(list.count)
        for item in list where !item.isEmpty {
            map[item.albumKey] = item
        }
        return map
    }
}
