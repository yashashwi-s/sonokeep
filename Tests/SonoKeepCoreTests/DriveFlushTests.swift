import Foundation
import XCTest
@testable import SonoKeepCore

final class DriveFlushTests: XCTestCase {
    func testAFileCanBeFlushedAndAMissingOneIsReported() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flush-\(UUID().uuidString)")
        XCTAssertFalse(DriveFlush.keepOrder(url))
        XCTAssertFalse(DriveFlush.waitUntilStored(url))
        try Data("song".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(DriveFlush.keepOrder(url))
        XCTAssertTrue(DriveFlush.waitUntilStored(url))
        // Read-only files are music files too.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        XCTAssertTrue(DriveFlush.keepOrder(url))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "song")
    }
}
