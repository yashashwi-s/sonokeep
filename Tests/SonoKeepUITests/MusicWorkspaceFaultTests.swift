import AppKit
import Observation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Sound Map, Rehearsal and the other pages of the music workspace.
@MainActor
final class MusicWorkspaceFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepMusic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// An artist with more than 50 songs sent to the Sound Map: the stepper for the stops got a range from 60 to 50, which ends the app.
    func testMoreThanFiftySongsFitOnTheSoundMap() {
        let ids = (0..<60).map { _ in UUID() }
        let drawing = MapDrawing()
        drawing.install(RouteDraft(orderedIDs: ids, pinnedIndices: Array(ids.indices)))
        XCTAssertEqual(drawing.draft.orderedIDs, ids, "No song of the route is lost")
        XCTAssertEqual(drawing.stopRange, 50...50)
        XCTAssertLessThanOrEqual(drawing.pins.count, 50)
        drawing.toggle(55)
        XCTAssertLessThanOrEqual(drawing.pins.count, 50)
        drawing.toggle(3)
        XCTAssertEqual(drawing.stopRange, 49...50)
        XCTAssertEqual(MapDrawing().stopRange, 2...50)
    }

    private func cover(_ color: NSColor) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        for x in 0..<8 { for y in 0..<8 { bitmap.setColor(color, atX: x, y: y) } }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func isRed(_ image: NSImage?) throws -> Bool {
        let tiff = try XCTUnwrap(image?.tiffRepresentation)
        let color = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB))
        return color.redComponent > color.blueComponent
    }

    /// The pointer moves quickly over the Sound Map: the cover of an earlier song stayed beside a song of another album.
    func testTheCoverFollowsTheSongAfterAQuickChange() async throws {
        try await state.database.saveArtwork(hash: "red", mimeType: "image/png", width: 8, height: 8, data: cover(.red))
        try await state.database.saveArtwork(hash: "blue", mimeType: "image/png", width: 8, height: 8, data: cover(.blue))
        var songs = MacRobot.songs(3)
        songs[0].artworkHash = "red"
        songs[1].artworkHash = "blue"
        songs[2].artworkHash = "blue"
        try await state.database.upsertTracks(songs)
        let database = state.database, library = UUID()
        let page = MusicPage(WorkspaceRoute(surface: .map, selection: MusicSelection(libraryID: library, trackID: songs[0].id)))
        await page.hydrate(database)
        XCTAssertTrue(try isRed(page.art))

        // The pointer leaves the second song when its name is there and its cover is not.
        page.selection = MusicSelection(libraryID: library, trackID: songs[1].id)
        let interrupted = Interrupted()
        interrupted.task = Task { await page.hydrate(database) }
        withObservationTracking { _ = page.track } onChange: { MainActor.assumeIsolated { interrupted.task?.cancel() } }
        await interrupted.task?.value
        XCTAssertEqual(page.track?.id, songs[1].id)
        XCTAssertTrue(try isRed(page.art))

        await page.hydrate(database)
        XCTAssertFalse(try isRed(page.art), "The same song again")

        page.selection = MusicSelection(libraryID: library, trackID: songs[2].id)
        await page.hydrate(database)
        XCTAssertFalse(try isRed(page.art), "Another song of the same album")
    }
}

@MainActor
private final class Interrupted {
    var task: Task<Void, Never>?
}
