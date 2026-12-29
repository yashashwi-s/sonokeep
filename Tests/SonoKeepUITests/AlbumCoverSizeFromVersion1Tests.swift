import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Version 1.0 had one size of the album covers for the whole app, now each layout has its own.
@MainActor
final class AlbumCoverSizeFromVersion1Tests: XCTestCase {
    func testTheChosenSizeIsTakenOverOnce() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepCovers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "SonoKeepCovers-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let state = AppState(appDataDirectory: folder)
        await state.ensureBootstrapped()
        defer {
            defaults.removePersistentDomain(forName: suite)
            state.database.closeSynchronously()
            try? FileManager.default.removeItem(at: folder)
        }

        // Nothing was chosen: the layouts stay as they are.
        var layouts = try await state.database.fetchSavedLayouts()
        let untouched = layouts
        await state.takeOverAlbumCoverSize(into: &layouts, userDefaults: defaults)
        XCTAssertEqual(layouts, untouched)

        defaults.set(208.0, forKey: "albumGrid.cardSize")
        await state.takeOverAlbumCoverSize(into: &layouts, userDefaults: defaults)
        let stored = try await state.database.fetchSavedLayouts()
        XCTAssertEqual(stored.first { $0.id == WorkspaceLayout.albumsID }?.effectiveStudioExtensions.albumCoverZoomPoints, 208)
        XCTAssertEqual(layouts.first { $0.id == WorkspaceLayout.albumsID }?.effectiveStudioExtensions.albumCoverZoomPoints, 208)

        // Later starts leave a size that was chosen since then alone.
        var again = untouched
        await state.takeOverAlbumCoverSize(into: &again, userDefaults: defaults)
        XCTAssertEqual(again, untouched)
    }
}
