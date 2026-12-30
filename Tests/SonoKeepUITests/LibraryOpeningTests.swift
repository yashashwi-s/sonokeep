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

    /// At every start the page said for a moment that there are no songs and that a music folder has to be added.
    func testALibraryIsNotCalledEmptyBeforeItsSongsAreRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepOpening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        try await library.upsertTracks((0..<900).map { Track(filePath: "/\($0).flac", title: "Song \($0)") })
        await library.close()

        // A library that is held in memory, and one that is read page by page.
        for pageByPage in [false, true] {
            let state = AppState(appDataDirectory: folder, launchOverrides: LaunchOverrides(suppressOnboarding: true))
            if pageByPage { state.virtualizationThreshold = 100 }
            var isStarted = false, wasCalledEmpty = false
            let start = Task { await state.ensureBootstrapped(); isStarted = true }
            let end = Date().addingTimeInterval(30)
            while !isStarted || state.effectiveDisplayedTrackCount == 0, Date() < end {
                if state.hasReadLibrary, state.isListReady, state.effectiveDisplayedTrackCount == 0 { wasCalledEmpty = true }
                await Task.yield()
            }
            await start.value
            XCTAssertEqual(state.isVirtualizedLibraryMode, pageByPage)
            XCTAssertEqual(state.effectiveDisplayedTrackCount, 900)
            XCTAssertTrue(state.isListReady)
            XCTAssertFalse(wasCalledEmpty, pageByPage ? "read page by page" : "held in memory")
            await state.database.close()
        }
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
