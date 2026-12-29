import Foundation

// MARK: - Wave L4 Offline Discogs Collection CSV Import + SonoKeep Shelf CSV/JSON Round-Trip

/// Errors raised while reading collection CSV files.
public enum PhysicalShelfImportError: Error, Equatable, Sendable, LocalizedError {
    case unreadableEncoding
    case unterminatedQuotedField(line: Int)
    case missingRequiredColumns([String])
    case emptyFile

    public var errorDescription: String? {
        switch self {
        case .unreadableEncoding:
            return String(localized: "The file is not readable text (expected UTF-8 CSV).")
        case .unterminatedQuotedField(let line):
            return String(localized: "A quoted field that starts on line \(line) never ends.")
        case .missingRequiredColumns(let columns):
            return String(localized: "The CSV is missing required columns: \(columns.joined(separator: ", ")).")
        case .emptyFile:
            return String(localized: "The CSV file is empty.")
        }
    }
}

/// Strict RFC 4180 CSV reader and writer (UTF-8 BOM, CRLF/LF/CR, quoted commas, newlines, `""`).
public enum RFC4180CSV {
    /// Parses `text` into records. Blank lines are skipped. Throws on an unterminated quoted field.
    public static func parse(_ text: String) throws -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var fieldWasQuoted = false
        var line = 1
        var quoteStartLine = 1

        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }

        func endField() {
            record.append(String(field))
            field = String.UnicodeScalarView()
            fieldWasQuoted = false
        }
        func endRecord() {
            endField()
            if !(record.count == 1 && record[0].isEmpty) {
                records.append(record)
            }
            record = []
        }

        var i = 0
        let count = scalars.count
        while i < count {
            let c = scalars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < count && scalars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i += 1
                    continue
                }
                if c == "\n" || (c == "\r" && !(i + 1 < count && scalars[i + 1] == "\n")) { line += 1 }
                field.append(c)
                i += 1
                continue
            }
            switch c {
            case "\"":
                if field.isEmpty && !fieldWasQuoted {
                    inQuotes = true
                    fieldWasQuoted = true
                    quoteStartLine = line
                } else {
                    // Lenient: a stray quote inside an unquoted field is kept literally.
                    field.append(c)
                }
            case ",":
                endField()
            case "\r":
                endRecord()
                if i + 1 < count && scalars[i + 1] == "\n" { i += 1 }
                line += 1
            case "\n":
                endRecord()
                line += 1
            default:
                field.append(c)
            }
            i += 1
        }
        if inQuotes {
            throw PhysicalShelfImportError.unterminatedQuotedField(line: quoteStartLine)
        }
        if !field.isEmpty || !record.isEmpty || fieldWasQuoted {
            endRecord()
        }
        return records
    }

    /// Decodes CSV bytes: UTF-8 (BOM optional), UTF-16 with BOM, or Windows-1252 as a last resort.
    public static func decode(_ data: Data) throws -> String {
        let bytes = [UInt8](data.prefix(3))
        if bytes.count >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF)) {
            if let text = String(data: data, encoding: .utf16) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw PhysicalShelfImportError.unreadableEncoding
    }

    /// Quotes a field when it contains a comma, quote, CR, or LF (doubling embedded quotes).
    public static func escape(_ field: String) -> String {
        let needsQuotes = field.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuotes else { return field }
        // Sign by sign: a quotation mark that an accent or a joiner follows is no quotation mark to a text search.
        var quoted = "\"".unicodeScalars
        for scalar in field.unicodeScalars {
            if scalar == "\"" { quoted.append(scalar) }
            quoted.append(scalar)
        }
        quoted.append("\"")
        return String(quoted)
    }

    /// Serializes records with CRLF line endings (RFC 4180).
    public static func write(_ records: [[String]]) -> String {
        records.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}

/// One parsed Discogs collection export row.
public struct DiscogsCollectionRow: Sendable, Hashable {
    public var lineNumber: Int
    public var catalogNumber: String?
    public var artist: String
    public var title: String
    public var label: String?
    public var format: String?
    public var rating: Int?
    public var releasedYear: Int?
    public var releaseID: String?
    public var collectionFolder: String?
    public var dateAdded: Date?
    public var mediaCondition: GoldmineGrade?
    public var sleeveCondition: GoldmineGrade?
    public var notes: String?
    public var barcode: String?
    public var country: String?
    public var matrixRunout: [String]
    public var storageLocation: String?
}

/// How an imported edition was matched to local files.
public enum PhysicalEditionMatchMethod: String, Codable, Sendable, Hashable, CaseIterable {
    case barcode
    case catalogNumber
    case artistAndTitle
}

/// Local album matched for one edition.
public struct PhysicalEditionMatch: Sendable, Hashable {
    public let editionID: UUID
    public let albumKey: String
    public let method: PhysicalEditionMatchMethod
    public let trackIDs: [UUID]
}

/// Result of a Discogs collection import.
public struct DiscogsCollectionImportResult: Sendable, Equatable {
    public let editions: [PhysicalEdition]
    public let links: [PhysicalEditionLink]
    public let matches: [PhysicalEditionMatch]
    /// Editions kept stand-alone (no local album matched).
    public let unmatchedEditionIDs: [UUID]
    public let skippedRowCount: Int
}

/// Offline Discogs collection CSV importer. The user exports the CSV from their Discogs account and
/// picks the file; nothing is fetched. Matching runs against the local catalogue only.
public enum DiscogsCollectionCSVImporter {
    /// Canonical header keys (lowercased, alphanumerics only) → field.
    enum Field: String, CaseIterable {
        case catalogNumber, artist, title, label, format, rating, released, releaseID
        case collectionFolder, dateAdded, notes, mediaCondition, sleeveCondition
        case barcode, country, matrixRunout, storageLocation
    }

    static let headerAliases: [String: Field] = [
        "catalog": .catalogNumber, "catalognumber": .catalogNumber, "catno": .catalogNumber,
        "artist": .artist,
        "title": .title,
        "label": .label,
        "format": .format,
        "rating": .rating, "collectionrating": .rating,
        "released": .released, "year": .released,
        "releaseid": .releaseID,
        "collectionfolder": .collectionFolder, "folder": .collectionFolder,
        "dateadded": .dateAdded,
        "collectionnotes": .notes, "notes": .notes,
        "collectionmediacondition": .mediaCondition, "mediacondition": .mediaCondition,
        "collectionsleevecondition": .sleeveCondition, "sleevecondition": .sleeveCondition,
        "barcode": .barcode, "collectionbarcode": .barcode,
        "country": .country,
        "matrixrunout": .matrixRunout, "collectionmatrixrunout": .matrixRunout,
        "storagelocation": .storageLocation, "collectionstoragelocation": .storageLocation
    ]

    /// Lowercased alphanumerics only (`"Catalog#"` → `"catalog"`, `"Matrix / Runout"` → `"matrixrunout"`).
    static func headerKey(_ raw: String) -> String {
        String(raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    // MARK: Parsing

    public static func parseRows(data: Data) throws -> [DiscogsCollectionRow] {
        try parseRows(csvText: RFC4180CSV.decode(data))
    }

    public static func parseRows(csvText: String) throws -> [DiscogsCollectionRow] {
        try parseRowsCountingSkips(csvText: csvText).rows
    }

    static func parseRowsCountingSkips(csvText: String) throws -> (rows: [DiscogsCollectionRow], skipped: Int) {
        let records = try RFC4180CSV.parse(csvText)
        guard let header = records.first else { throw PhysicalShelfImportError.emptyFile }
        var columns: [Field: Int] = [:]
        for (index, name) in header.enumerated() {
            if let field = headerAliases[headerKey(name)], columns[field] == nil {
                columns[field] = index
            }
        }
        let missing = [Field.artist, .title].filter { columns[$0] == nil }.map { $0 == .artist ? "Artist" : "Title" }
        guard missing.isEmpty else { throw PhysicalShelfImportError.missingRequiredColumns(missing) }

        var rows: [DiscogsCollectionRow] = []
        var skipped = 0
        for (offset, record) in records.dropFirst().enumerated() {
            func value(_ field: Field) -> String? {
                guard let index = columns[field], index < record.count else { return nil }
                let trimmed = record[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let artist = value(.artist) ?? ""
            let title = value(.title) ?? ""
            guard !artist.isEmpty || !title.isEmpty else {
                skipped += 1
                continue
            }
            rows.append(DiscogsCollectionRow(
                lineNumber: offset + 2,
                catalogNumber: value(.catalogNumber).flatMap { $0.lowercased() == "none" ? nil : $0 },
                artist: artist,
                title: title,
                label: value(.label),
                format: value(.format),
                rating: value(.rating).flatMap { Int($0) }.flatMap { (0...5).contains($0) && $0 > 0 ? $0 : nil },
                releasedYear: value(.released).flatMap(parseYear),
                releaseID: value(.releaseID),
                collectionFolder: value(.collectionFolder),
                dateAdded: value(.dateAdded).flatMap(parseDate),
                mediaCondition: value(.mediaCondition).flatMap(GoldmineGrade.parse),
                sleeveCondition: value(.sleeveCondition).flatMap(GoldmineGrade.parse),
                notes: value(.notes),
                barcode: value(.barcode),
                country: value(.country),
                matrixRunout: value(.matrixRunout).map(splitMatrix) ?? [],
                storageLocation: value(.storageLocation)
            ))
        }
        return (rows, skipped)
    }

    // MARK: Import

    /// Parses and matches a Discogs export against `libraryTracks`.
    /// Edition IDs are derived deterministically from the row, so re-importing the same file updates
    /// the same editions instead of duplicating them.
    public static func importCollection(csvText: String, libraryTracks: [Track], now: Date = Date()) throws -> DiscogsCollectionImportResult {
        let (rows, skippedRows) = try parseRowsCountingSkips(csvText: csvText)
        let index = LocalCatalogIndex(tracks: libraryTracks)

        var editions: [PhysicalEdition] = []
        var links: [PhysicalEditionLink] = []
        var matches: [PhysicalEditionMatch] = []
        var unmatched: [UUID] = []
        var occurrences: [String: Int] = [:]

        for row in rows {
            let identity = [row.releaseID ?? "", row.artist, row.title, row.catalogNumber ?? "", row.collectionFolder ?? ""].joined(separator: "\u{1F}")
            let occurrence = occurrences[identity, default: 0]
            occurrences[identity] = occurrence + 1
            let id = stableUUID("discogs\u{1F}\(identity)\u{1F}\(occurrence)")

            var edition = PhysicalEdition(
                id: id,
                discogsReleaseID: row.releaseID,
                artist: row.artist,
                title: row.title,
                format: PhysicalMediaFormat.fromDiscogsFormat(row.format ?? ""),
                formatDescription: row.format,
                label: row.label,
                catalogNumber: row.catalogNumber,
                barcode: row.barcode,
                country: row.country,
                releaseYear: row.releasedYear,
                matrixRunout: row.matrixRunout,
                mediaGrade: row.mediaCondition,
                sleeveGrade: row.sleeveCondition,
                acquiredOn: row.dateAdded,
                storageLocation: row.storageLocation,
                notes: row.notes,
                rating: row.rating,
                collectionFolder: row.collectionFolder,
                createdAt: now,
                updatedAt: now
            )

            if let match = index.match(edition: edition) {
                edition.albumKey = match.albumKey
                matches.append(PhysicalEditionMatch(editionID: id, albumKey: match.albumKey, method: match.method, trackIDs: match.trackIDs))
                links.append(contentsOf: match.trackIDs.map {
                    PhysicalEditionLink(editionID: id, trackID: $0, role: .matchedRelease, createdAt: now)
                })
            } else {
                unmatched.append(id)
            }
            editions.append(edition)
        }

        return DiscogsCollectionImportResult(
            editions: editions,
            links: links,
            matches: matches,
            unmatchedEditionIDs: unmatched,
            skippedRowCount: skippedRows
        )
    }

    /// Matches one edition against local tracks (barcode → catalogue number → artist + title).
    public static func match(edition: PhysicalEdition, libraryTracks: [Track]) -> PhysicalEditionMatch? {
        guard let m = LocalCatalogIndex(tracks: libraryTracks).match(edition: edition) else { return nil }
        return PhysicalEditionMatch(editionID: edition.id, albumKey: m.albumKey, method: m.method, trackIDs: m.trackIDs)
    }

    // MARK: Normalization helpers

    /// Digits only, leading zeros removed (UPC-A and EAN-13 compare equal).
    public static func normalizeBarcode(_ raw: String) -> String? {
        let digits = raw.filter(\.isNumber)
        let stripped = String(digits.drop(while: { $0 == "0" }))
        return stripped.count >= 6 ? stripped : nil
    }

    /// Uppercase alphanumerics only (`"CDP 7 46001 2"` → `"CDP7460012"`).
    public static func normalizeCatalogNumber(_ raw: String) -> String? {
        let cleaned = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 3, cleaned != "NONE" else { return nil }
        return cleaned
    }

    static func splitValues(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == ";" || $0 == "|" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func splitMatrix(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == ";" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func parseYear(_ raw: String) -> Int? {
        let digits = raw.prefix(4)
        guard digits.count == 4, let year = Int(digits), year > 1800, year < 3000 else { return nil }
        return year
    }

    static func parseDate(_ raw: String) -> Date? {
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    /// Deterministic name-based UUID (two FNV-1a 64-bit passes, RFC 4122 variant bits set).
    static func stableUUID(_ name: String) -> UUID {
        func fnv(_ seed: UInt64) -> UInt64 {
            var hash: UInt64 = seed
            for byte in name.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
            return hash
        }
        let hi = fnv(0xCBF2_9CE4_8422_2325)
        let lo = fnv(0x84222325_CBF29CE4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8(truncatingIfNeeded: hi >> (56 - 8 * UInt64(i)))
            bytes[8 + i] = UInt8(truncatingIfNeeded: lo >> (56 - 8 * UInt64(i)))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Album-level index of the local catalogue for deterministic matching.
    struct LocalCatalogIndex {
        struct Album {
            let key: String
            let artistKey: String
            let titleKey: String
            let trackIDs: [UUID]
        }

        private(set) var albums: [String: Album] = [:]
        private(set) var byBarcode: [String: Set<String>] = [:]
        private(set) var byCatalog: [String: Set<String>] = [:]
        private(set) var byArtistTitle: [String: Set<String>] = [:]

        init(tracks: [Track]) {
            var grouped: [String: [Track]] = [:]
            for track in tracks where !track.isOffline {
                grouped[AlbumGrouper.canonicalAlbumKey(for: track), default: []].append(track)
            }
            for (key, members) in grouped {
                let ordered = EditionMatcher.playOrder(members)
                let first = ordered[0]
                let artist = EditionTitleNormalizer.normalizeArtist(AlbumGrouper.resolvedAlbumArtist(for: first))
                let title = EditionTitleNormalizer.normalize(AlbumGrouper.stripDiscSuffix(from: first.album).baseTitle)
                albums[key] = Album(key: key, artistKey: artist, titleKey: title, trackIDs: ordered.map(\.id))
                for track in members {
                    if let raw = track.barcode {
                        for value in DiscogsCollectionCSVImporter.splitValues(raw) {
                            if let code = DiscogsCollectionCSVImporter.normalizeBarcode(value) {
                                byBarcode[code, default: []].insert(key)
                            }
                        }
                    }
                    if let raw = track.catalogNumber {
                        for value in DiscogsCollectionCSVImporter.splitValues(raw) {
                            if let cat = DiscogsCollectionCSVImporter.normalizeCatalogNumber(value) {
                                byCatalog[cat, default: []].insert(key)
                            }
                        }
                    }
                }
                if !artist.isEmpty && !title.isEmpty {
                    byArtistTitle["\(artist)|\(title)", default: []].insert(key)
                }
            }
        }

        func match(edition: PhysicalEdition) -> (albumKey: String, method: PhysicalEditionMatchMethod, trackIDs: [UUID])? {
            let artistKey = EditionTitleNormalizer.normalizeArtist(edition.artist)
            let titleKey = EditionTitleNormalizer.normalize(edition.title)

            func resolve(_ keys: Set<String>, requireArtistWhenAmbiguous: Bool) -> Album? {
                let candidates = keys.sorted().compactMap { albums[$0] }
                guard !candidates.isEmpty else { return nil }
                let artistMatches = candidates.filter { !artistKey.isEmpty && $0.artistKey == artistKey }
                if artistMatches.count == 1 { return artistMatches[0] }
                if artistMatches.count > 1 {
                    return artistMatches.first { $0.titleKey == titleKey } ?? artistMatches[0]
                }
                if candidates.count == 1 && !requireArtistWhenAmbiguous { return candidates[0] }
                return nil
            }

            if let raw = edition.barcode {
                var keys = Set<String>()
                for value in DiscogsCollectionCSVImporter.splitValues(raw) {
                    if let code = DiscogsCollectionCSVImporter.normalizeBarcode(value) {
                        keys.formUnion(byBarcode[code] ?? [])
                    }
                }
                if let album = resolve(keys, requireArtistWhenAmbiguous: false) {
                    return (album.key, .barcode, album.trackIDs)
                }
            }
            if let raw = edition.catalogNumber {
                var keys = Set<String>()
                for value in DiscogsCollectionCSVImporter.splitValues(raw) {
                    if let cat = DiscogsCollectionCSVImporter.normalizeCatalogNumber(value) {
                        keys.formUnion(byCatalog[cat] ?? [])
                    }
                }
                if let album = resolve(keys, requireArtistWhenAmbiguous: false) {
                    return (album.key, .catalogNumber, album.trackIDs)
                }
            }
            if !artistKey.isEmpty, !titleKey.isEmpty,
               let keys = byArtistTitle["\(artistKey)|\(titleKey)"],
               let album = keys.sorted().compactMap({ albums[$0] }).first {
                return (album.key, .artistAndTitle, album.trackIDs)
            }
            return nil
        }
    }
}

// MARK: - SonoKeep Shelf Export / Import (CSV + JSON)

/// Portable archive of the physical shelf for share-sheet / Files transfer between devices.
public struct PhysicalShelfArchive: Codable, Sendable, Equatable {
    public static let currentFormatVersion: Int = 1

    public var formatVersion: Int
    public var editions: [PhysicalEdition]
    public var links: [PhysicalEditionLink]

    public init(formatVersion: Int = PhysicalShelfArchive.currentFormatVersion, editions: [PhysicalEdition], links: [PhysicalEditionLink]) {
        self.formatVersion = formatVersion
        self.editions = editions
        self.links = links
    }
}

/// Lossless SonoKeep CSV and JSON exporter/importer for physical editions and their links.
public enum PhysicalShelfExporter {
    public static let csvHeaders: [String] = [
        "id", "album_key", "musicbrainz_release_id", "discogs_release_id", "artist", "title",
        "format", "format_description", "label", "catalog_number", "barcode", "country",
        "release_year", "matrix_runout", "media_grade", "sleeve_grade", "acquired_on",
        "acquired_from", "storage_location", "notes", "rating", "collection_folder",
        "created_at", "updated_at", "linked_tracks"
    ]

    // MARK: CSV

    /// Exports one row per edition. Dates are seconds since 1970 so the round trip is exact.
    /// `linked_tracks` holds `trackID:role` pairs separated by `;`; matrix sides are separated by newlines.
    public static func exportCSV(editions: [PhysicalEdition], links: [PhysicalEditionLink]) -> String {
        let linksByEdition = Dictionary(grouping: links, by: \.editionID)
        var records: [[String]] = [csvHeaders]
        for e in editions {
            let editionLinks = (linksByEdition[e.id] ?? []).sorted { $0.trackID.uuidString < $1.trackID.uuidString }
            records.append([
                e.id.uuidString,
                e.albumKey ?? "",
                e.musicBrainzReleaseID ?? "",
                e.discogsReleaseID ?? "",
                e.artist,
                e.title,
                e.format.rawValue,
                e.formatDescription ?? "",
                e.label ?? "",
                e.catalogNumber ?? "",
                e.barcode ?? "",
                e.country ?? "",
                e.releaseYear.map(String.init) ?? "",
                e.matrixRunout.joined(separator: "\n"),
                e.mediaGrade?.rawValue ?? "",
                e.sleeveGrade?.rawValue ?? "",
                e.acquiredOn.map(timestamp) ?? "",
                e.acquiredFrom ?? "",
                e.storageLocation ?? "",
                e.notes ?? "",
                e.rating.map(String.init) ?? "",
                e.collectionFolder ?? "",
                timestamp(e.createdAt),
                timestamp(e.updatedAt),
                editionLinks.map { "\($0.trackID.uuidString):\($0.role.rawValue):\(timestamp($0.createdAt))" }.joined(separator: ";")
            ])
        }
        return RFC4180CSV.write(records)
    }

    /// Imports a CSV written by `exportCSV`.
    public static func importCSV(_ text: String) throws -> PhysicalShelfArchive {
        let records = try RFC4180CSV.parse(text)
        guard let header = records.first else { throw PhysicalShelfImportError.emptyFile }
        var column: [String: Int] = [:]
        for (index, name) in header.enumerated() { column[name.trimmingCharacters(in: .whitespaces)] = index }
        let required = ["id", "artist", "title", "format"]
        let missing = required.filter { column[$0] == nil }
        guard missing.isEmpty else { throw PhysicalShelfImportError.missingRequiredColumns(missing) }

        var editions: [PhysicalEdition] = []
        var links: [PhysicalEditionLink] = []
        for record in records.dropFirst() {
            func value(_ name: String) -> String? {
                guard let index = column[name], index < record.count, !record[index].isEmpty else { return nil }
                return record[index]
            }
            guard let idText = value("id"), let id = UUID(uuidString: idText) else { continue }
            let createdAt = value("created_at").flatMap(date) ?? Date(timeIntervalSince1970: 0)
            let edition = PhysicalEdition(
                id: id,
                albumKey: value("album_key"),
                musicBrainzReleaseID: value("musicbrainz_release_id"),
                discogsReleaseID: value("discogs_release_id"),
                artist: value("artist") ?? "",
                title: value("title") ?? "",
                format: value("format").flatMap(PhysicalMediaFormat.init(rawValue:)) ?? .other,
                formatDescription: value("format_description"),
                label: value("label"),
                catalogNumber: value("catalog_number"),
                barcode: value("barcode"),
                country: value("country"),
                releaseYear: value("release_year").flatMap { Int($0) },
                matrixRunout: value("matrix_runout").map { $0.components(separatedBy: "\n") } ?? [],
                mediaGrade: value("media_grade").flatMap(GoldmineGrade.init(rawValue:)),
                sleeveGrade: value("sleeve_grade").flatMap(GoldmineGrade.init(rawValue:)),
                acquiredOn: value("acquired_on").flatMap(date),
                acquiredFrom: value("acquired_from"),
                storageLocation: value("storage_location"),
                notes: value("notes"),
                rating: value("rating").flatMap { Int($0) },
                collectionFolder: value("collection_folder"),
                createdAt: createdAt,
                updatedAt: value("updated_at").flatMap(date) ?? createdAt
            )
            editions.append(edition)
            if let linked = value("linked_tracks") {
                for item in linked.split(separator: ";") {
                    let parts = item.split(separator: ":", maxSplits: 2).map(String.init)
                    guard let first = parts.first, let trackID = UUID(uuidString: first) else { continue }
                    let role = parts.count > 1 ? PhysicalEditionLinkRole(rawValue: parts[1]) ?? .matchedRelease : .matchedRelease
                    let linkedAt = parts.count > 2 ? date(parts[2]) ?? createdAt : createdAt
                    links.append(PhysicalEditionLink(editionID: id, trackID: trackID, role: role, createdAt: linkedAt))
                }
            }
        }
        return PhysicalShelfArchive(editions: editions, links: links)
    }

    // MARK: JSON

    public static func exportJSON(editions: [PhysicalEdition], links: [PhysicalEditionLink]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(PhysicalShelfArchive(editions: editions, links: links))
    }

    public static func importJSON(_ data: Data) throws -> PhysicalShelfArchive {
        try PortableSetupBundle.validateJSONTextBytes(data)
        return try JSONDecoder().decode(PhysicalShelfArchive.self, from: data)
    }

    // MARK: Helpers

    static func timestamp(_ date: Date) -> String {
        let value = date.timeIntervalSince1970
        if value == value.rounded() {
            return String(Int64(clamped: value))
        }
        return String(value)
    }

    static func date(_ raw: String) -> Date? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
        return Date(timeIntervalSince1970: value)
    }
}
