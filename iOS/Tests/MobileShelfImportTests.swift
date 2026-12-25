import SonoKeepCore
import XCTest
@testable import SonoKeep

/// A Discogs file read a second time must not undo what somebody entered on the shelf since.
final class MobileShelfImportTests: XCTestCase {
    private let song = Track(
        filePath: "/music/nocturnes.flac", title: "Nocturne", artists: ["Clara Schumann"],
        album: "Nocturnes", albumArtists: ["Clara Schumann"], barcode: "0001234567890"
    )

    private let file = """
    Catalog#,Artist,Title,Label,Format,Released,release_id,Collection Media Condition,Collection Notes,Barcode
    SK-002,Clara Schumann,Nocturnes,Chamber,LP,1853,991001,Near Mint (NM or M-),First press,0001234567890
    ECM 1064,Keith Jarrett,The Concert,ECM,LP,1975,882002,,,
    """

    private func read(_ text: String) throws -> DiscogsCollectionImportResult {
        try DiscogsCollectionCSVImporter.importCollection(csvText: text, libraryTracks: [song])
    }

    func testAnEmptyShelfTakesEverything() throws {
        let merge = ShelfImportMerge(imported: try read(file), shelf: [], links: [:])
        XCTAssertEqual(merge.editions.count, 2)
        XCTAssertEqual(merge.newCount, 2)
        XCTAssertEqual(merge.newLinkedCount, 1)
        XCTAssertEqual(merge.knownCount, 0)
    }

    func testTheSameFileAgainKeepsGradesNotesAndLinks() async throws {
        let database = try LibraryDatabase(inMemory: true)
        defer { database.closeSynchronously() }
        let first = ShelfImportMerge(imported: try read(file), shelf: [], links: [:])
        try await database.replacePhysicalEditionsAndLinks(editions: first.editions, linksByEditionID: first.linksByEditionID)

        var shelf = try await database.fetchAllPhysicalEditions()
        let place = try XCTUnwrap(shelf.firstIndex { $0.catalogNumber == "SK-002" })
        shelf[place].mediaGrade = .good
        shelf[place].notes = "Scratch on side B"
        let mine = PhysicalEditionLink(editionID: shelf[place].id, trackID: UUID())
        try await database.savePhysicalEdition(shelf[place], replaceLinks: true, links: [mine])

        let stored = try await database.fetchAllPhysicalEditions()
        let links = try await database.fetchAllPhysicalEditionLinks()
        let again = ShelfImportMerge(imported: try read(file), shelf: stored, links: links)
        XCTAssertEqual(again.newCount, 0)
        XCTAssertEqual(again.knownCount, 2)
        XCTAssertTrue(again.editions.isEmpty, "Nothing in the file is new")
    }

    func testTheFileFillsWhatIsStillEmpty() throws {
        let first = ShelfImportMerge(imported: try read(file), shelf: [], links: [:])
        let graded = file.replacingOccurrences(of: "882002,,,", with: "882002,Very Good (VG),Gatefold,")
        XCTAssertNotEqual(graded, file)
        let again = ShelfImportMerge(imported: try read(graded), shelf: first.editions, links: first.linksByEditionID)
        XCTAssertEqual(again.editions.count, 1)
        let changed = try XCTUnwrap(again.editions.first)
        XCTAssertEqual(changed.catalogNumber, "ECM 1064")
        XCTAssertEqual(changed.mediaGrade, .veryGood)
        XCTAssertEqual(changed.notes, "Gatefold")
        XCTAssertEqual(again.linksByEditionID[changed.id], [])
    }
}
