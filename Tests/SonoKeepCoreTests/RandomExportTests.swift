import Foundation
import XCTest
@testable import SonoKeepCore

/// Whatever a song, a play or a record on the shelf is called has to come out of an exported file again.
///
/// `SONOKEEP_BACKUP_ROUNDS` runs more rounds, `SONOKEEP_BACKUP_START` starts from another round.
final class RandomExportTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 3 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func text() -> String {
            (0..<(1 + below(7))).map { _ in RandomExportTests.pieces[below(RandomExportTests.pieces.count)] }.joined()
        }
        /// Apple's JSONSerialization, which reads custom fields and some artists from the library, drops an invisible U+FEFF at the start of a text.
        mutating func fieldText() -> String { String(text().unicodeScalars.drop { $0 == "\u{FEFF}" }.map(Character.init)) }
        mutating func maybe() -> String? { chance(60) ? text() : nil }
    }

    /// Among them what breaks files of tables: quotation marks, line breaks of every kind, and signs that melt together.
    private static let pieces = [
        "a", "Zoë", "e\u{301}", " ", ",", ";", "\"", "\"\"", "\"\u{301}", ",\u{301}", "\u{301}", "\u{FE0F}", "\n", "\r", "\r\n", "\t", "\u{1}", "\u{1F}",
        "\u{2028}", "\u{85}", "\u{FEFF}", "👩‍👩‍👧", "🇩🇪", "日本", "=1+1", "'", "\\", "%", "}", "-", "@", "العربية",
    ]

    private func rounds(_ usual: Int, _ check: (Int, inout Random) async throws -> Void) async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_BACKUP_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + (environment["SONOKEEP_BACKUP_ROUNDS"].flatMap(Int.init) ?? usual)) {
            var random = Random(round)
            try await check(round, &random)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    /// Swift takes texts of different bytes as equal.
    private func same(_ a: String?, _ b: String?, _ what: String, line: UInt = #line) {
        XCTAssertEqual(a.map { Array($0.utf8) }, b.map { Array($0.utf8) }, "\(what): \(a.debugDescription) became \(b.debugDescription)", line: line)
    }

    func testSongsComeOutOfTheFilesAsTheyAre() async throws {
        try await rounds(60) { round, random in
            let db = try LibraryDatabase.inMemory()
            var songs: [Track] = []
            for n in 0..<4 {
                var t = Track(filePath: "/Music/\(n) \(random.text()).flac", format: .flac, title: random.text(), artists: [random.fieldText()], album: random.text())
                t.comment = random.maybe()
                t.lyricsPlain = random.maybe().map { "La " + $0 }
                t.grouping = random.maybe()
                t.customFields = random.chance(50) ? [random.fieldText(): [random.fieldText(), random.fieldText()]] : [:]
                t.rating = random.below(101)
                t.playCount = random.below(99)
                t.dateAdded = Date(timeIntervalSince1970: Double(random.below(2_000_000_000)))
                t.dateModified = t.dateAdded
                songs.append(t)
            }
            try await db.upsertTracks(songs)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }

            try await db.exportTracksToCSV(url: file)
            let table = try RFC4180CSV.parse(RFC4180CSV.decode(Data(contentsOf: file)))
            XCTAssertEqual(table.count, songs.count + 1, "round \(round)")
            guard let head = table.first else { return }
            for line in table.dropFirst() {
                guard line.count == head.count else { XCTFail("round \(round): a line has \(line.count) cells"); continue }
                let cells = Dictionary(uniqueKeysWithValues: zip(head, line))
                guard let song = songs.first(where: { $0.id.uuidString == cells["ID"] }) else { XCTFail("round \(round): lost song"); continue }
                same(song.title, cells["Title"], "round \(round) title")
                same(song.filePath, cells["FilePath"], "round \(round) path")
                same(song.artists[0], cells["Artists"], "round \(round) artist")
                same(song.album, cells["Album"], "round \(round) album")
                same(song.comment ?? "", cells["Comment"], "round \(round) comment")
                same(song.grouping ?? "", cells["Grouping"], "round \(round) grouping")
                XCTAssertEqual(String(song.rating), cells["Rating"])
                XCTAssertEqual(LibraryDatabase.decodeCustomFields(cells["CustomFieldsJSON"] ?? ""), song.customFields, "round \(round)")
            }

            try await db.exportTracksToJSON(url: file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let back = try decoder.decode([Track].self, from: Data(contentsOf: file))
            XCTAssertEqual(back.count, songs.count)
            for song in songs {
                guard let copy = back.first(where: { $0.id == song.id }) else { XCTFail("round \(round): lost song"); continue }
                same(song.title, copy.title, "round \(round) title")
                same(song.filePath, copy.filePath, "round \(round) path")
                same(song.lyricsPlain, copy.lyricsPlain, "round \(round) lyrics")
                same(song.comment, copy.comment, "round \(round) comment")
                XCTAssertEqual(song.customFields, copy.customFields, "round \(round)")
                XCTAssertEqual(song.dateAdded, copy.dateAdded, "round \(round)")
            }
        }
    }

    func testTheListeningHistoryComesOutAsItIs() async throws {
        try await rounds(200) { round, random in
            let plays = (0..<4).map { n in
                PlayHistoryEntry(trackID: UUID(), trackTitle: random.text(), artistDisplay: random.text(), album: random.text(),
                                 playedAt: Date(timeIntervalSince1970: Double(1_000_000_000 - n)), durationPlayedSeconds: 1.5, completed: random.chance(50))
            }
            let table = try RFC4180CSV.parse(ListeningJournalService.exportCSV(plays))
            XCTAssertEqual(table.count, plays.count + 1, "round \(round)")
            for (play, line) in zip(plays, table.dropFirst()) {
                guard line.count == 6 else { XCTFail("round \(round): a line has \(line.count) cells"); continue }
                // A tab keeps a spreadsheet from running a name as a formula.
                func plain(_ cell: String, _ text: String) -> String { cell == "\t" + text ? text : cell }
                same(play.artistDisplay, plain(line[0], play.artistDisplay), "round \(round) artist")
                same(play.album, plain(line[1], play.album), "round \(round) album")
                same(play.trackTitle, plain(line[2], play.trackTitle), "round \(round) title")
                XCTAssertEqual(line[5], String(play.completed))
            }
        }
    }

    func testTheShelfComesBackAsItIs() async throws {
        try await rounds(150) { round, random in
            var links: [PhysicalEditionLink] = []
            let shelf = (0..<3).map { _ -> PhysicalEdition in
                let day = Date(timeIntervalSince1970: Double(random.below(2_000_000_000)) / 3)
                let edition = PhysicalEdition(
                    albumKey: random.maybe(), artist: random.text(), title: random.text(), format: .other, formatDescription: random.maybe(),
                    label: random.maybe(), catalogNumber: random.maybe(), barcode: random.maybe(), country: random.maybe(),
                    releaseYear: random.chance(50) ? 1900 + random.below(130) : nil,
                    matrixRunout: random.chance(50) ? ["A\(random.below(9))", "B \"x\""] : [], acquiredOn: random.chance(50) ? day : nil,
                    acquiredFrom: random.maybe(), storageLocation: random.maybe(), notes: random.maybe(), rating: random.chance(50) ? random.below(6) : nil,
                    collectionFolder: random.maybe(), createdAt: day
                )
                if random.chance(50) { links.append(PhysicalEditionLink(editionID: edition.id, trackID: UUID(), createdAt: day)) }
                return edition
            }
            let csv = try PhysicalShelfExporter.importCSV(RFC4180CSV.decode(Data(PhysicalShelfExporter.exportCSV(editions: shelf, links: links).utf8)))
            let json = try PhysicalShelfExporter.importJSON(PhysicalShelfExporter.exportJSON(editions: shelf, links: links))
            for back in [csv, json] {
                XCTAssertEqual(back.editions, shelf, "round \(round)")
                XCTAssertEqual(Set(back.links), Set(links), "round \(round)")
                for (a, b) in zip(shelf, back.editions) {
                    same(a.title, b.title, "round \(round) title")
                    same(a.artist, b.artist, "round \(round) artist")
                    same(a.notes, b.notes, "round \(round) notes")
                }
            }
        }
    }
}
