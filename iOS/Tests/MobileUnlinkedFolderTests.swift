import Foundation
import XCTest
@testable import SonoKeep

/// Playback and covers look a linked folder up at any moment, also while it is scanned or unlinked. What they know about
/// it can be old by the time they are done.
final class MobileUnlinkedFolderTests: XCTestCase {
    func testLookingAFolderUpNeitherBringsItBackNorForgetsItsScan() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileUnlinkedFolder-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let list = root.appendingPathComponent("linked-folders.json")

        let store = LinkedFoldersStore(storageURL: list)
        guard case .linked(let record, _) = store.linkFolder(at: folder) else { return XCTFail("not linked") }
        var old = record
        old.rootPath = "/an/older/place/Music"
        store.upsert(old)
        store.updateScanStats(id: record.id, trackCount: 5_000, isAvailable: true)

        XCTAssertEqual(store.resolve(record: old)?.record.rootPath, record.rootPath)
        XCTAssertEqual(store.record(id: record.id)?.rootPath, record.rootPath, "It follows the folder to its new place")
        XCTAssertEqual(store.record(id: record.id)?.lastTrackCount, 5_000, "The scan that ended meanwhile counts")

        store.remove(id: record.id)
        _ = store.resolve(record: old)
        XCTAssertNil(store.record(id: record.id), "An unlinked folder stays away")
        XCTAssertTrue(LinkedFoldersStore(storageURL: list).allRecords().isEmpty)
    }
}
