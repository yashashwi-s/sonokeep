import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. The part of number 70 that needs no app: import, undo, redo in the database.
final class VirtualTagSameKeyCoreTests: XCTestCase {
    func testReplaceAndBack() async throws {
        let db = try LibraryDatabase.inMemory()
        let own = VirtualTagDefinition(id: UUID(), key: "mine", displayName: "Own", expression: "title", isBuiltIn: false)
        let other = VirtualTagDefinition(id: UUID(), key: "mine", displayName: "Other", expression: "album", isBuiltIn: false)
        try await db.upsertVirtualTag(own)
        try await db.upsertVirtualTag(other)
        var now = try await db.fetchVirtualTags().filter { $0.key == "mine" }
        XCTAssertEqual(now.map(\.displayName), ["Other"])
        try await db.upsertVirtualTag(own)
        try await db.deleteVirtualTag(id: other.id)
        now = try await db.fetchVirtualTags().filter { $0.key == "mine" }
        XCTAssertEqual(now.map(\.displayName), ["Own"])
    }
}
