import AppKit
import SonoKeepCore
import XCTest
@testable import SonoKeepUI

@MainActor
final class LibraryOpeningTests: XCTestCase {
    /// A library that needs work is opened beside the main thread. It has to come back like any other, and errors too.
    func testALibraryThatNeedsWorkOpensLikeAnyOther() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepOpening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.sqlite")
        let new = try LibraryOpening.open(file)
        try await new.upsertTrack(Track(filePath: "/a.flac", title: "One"))
        await new.close()

        // A new library has not been looked at for this system yet.
        XCTAssertTrue(LibraryDatabase.needsPreparation(at: file))
        let again = try LibraryOpening.open(file)
        let titles = try await again.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles, ["One"])
        await again.close()
        XCTAssertFalse(LibraryDatabase.needsPreparation(at: file))

        try Data(repeating: 7, count: 8_192).write(to: file)
        XCTAssertThrowsError(try LibraryOpening.open(file))
    }

    func testTheWindowSaysWhatItWaitsFor() throws {
        let panel = LibraryOpening.makePanel()
        defer { panel.close() }
        let stack = try XCTUnwrap(panel.contentView as? NSStackView)
        let texts = stack.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertEqual(texts.count, 2)
        XCTAssertFalse(texts.contains(""))
        XCTAssertTrue(stack.arrangedSubviews.contains { $0 is NSProgressIndicator })
        stack.layoutSubtreeIfNeeded()
        for view in stack.arrangedSubviews {
            XCTAssertTrue(stack.bounds.contains(view.frame), "\(view) \(view.frame)")
            // A label is drawn a little wider than it is placed.
            XCTAssertLessThanOrEqual(view.frame.maxX, stack.bounds.maxX - 15, "\(view) \(view.frame)")
        }
        XCTAssertGreaterThanOrEqual(panel.frame.width, 360)
    }
}
