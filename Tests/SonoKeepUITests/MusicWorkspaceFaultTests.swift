import AppKit
import Observation
import SwiftUI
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
        // `setColor` does nothing here, so the bytes are written.
        let paint = try XCTUnwrap(color.usingColorSpace(.deviceRGB))
        let bytes = [paint.redComponent, paint.greenComponent, paint.blueComponent, 1].map { UInt8(($0 * 255).rounded()) }
        let data = try XCTUnwrap(bitmap.bitmapData)
        for y in 0..<8 { for x in 0..<8 { for part in 0..<4 { data[y * bitmap.bytesPerRow + x * 4 + part] = bytes[part] } } }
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

    /// Esc and Back left the rehearsal with its speed still on: all songs after it played slowly, with nothing on the screen to end it.
    func testLeavingRehearsalWithBackRestoresTheSpeed() async throws {
        let song = MacRobot.songs(1)[0]
        state.openMusic(.rehearsal, track: song)
        state.openMusic(.lines, track: song)
        _ = try await state.playbackEngine.applyDrive(PracticeDrive(mode: .lock, rate: 0.75))
        state.musicWorkspace.returnToOrigin()
        XCTAssertTrue(state.showsMusicWorkspace)
        XCTAssertEqual(state.playbackEngine.practiceDrive.rate, 0.75)
        state.musicWorkspace.returnToOrigin()
        XCTAssertFalse(state.showsMusicWorkspace)
        let isRestored = await eventually { self.state.playbackEngine.practiceDrive == .unity }
        XCTAssertTrue(isRestored)
    }

    /// Going to the Sound Map while the waveform was read, and back: it never came.
    func testTheWaveformComesAfterLeavingRehearsalEarly() async throws {
        let file = folder.appendingPathComponent("song.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "Song", durationSeconds: 0.5)
        let song = Track(filePath: file.path, format: .wav, durationSeconds: 0.5, title: "Song", artists: ["A"], album: "B")
        try await state.database.upsertTracks([song])
        state.openMusic(.rehearsal, track: song)
        let page = try XCTUnwrap(state.musicWorkspace.page)
        // As it is when the page went away in between: the song is known, its waveform is not.
        page.deck.load(song, selection: page.selection)
        page.deck.adjust(0.1, end: false, duration: 0.5)
        page.track = song
        let host = NSHostingView(rootView: MusicWorkspaceView(workspace: state.musicWorkspace))
        host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 700)
        let window = RobotWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        let isThere = await eventually { page.deck.waveform != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(page.deck.a, 0.1, accuracy: 0.001, "The chosen passage stays")
    }

    /// "Analyze missing tracks" seemed to do nothing: the page was not told, and stayed without a map after the analysis.
    func testTheSoundMapComesWhenTheAnalysisIsOver() async throws {
        let songs = MacRobot.songs(12)
        try await state.database.upsertTracks(songs)
        state.isAnalyzingSonicLibrary = true
        state.openMusic(.map, track: songs[0])
        let page = try XCTUnwrap(state.musicWorkspace.page)
        let host = NSHostingView(rootView: MusicWorkspaceView(workspace: state.musicWorkspace))
        host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 700)
        let window = RobotWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        for (index, song) in songs.enumerated() {
            let sound = SonicFeatureVector(rawValues: (0..<SonicFeatureVector.dimension).map { Float((index * ($0 + 3)) % 17) / 17 + 0.05 })
            try await state.database.upsertSonicFeatures(SonicFeaturesRecord(
                trackID: song.id, vector: sound.toBytes(), bpm: 100, energy: 0.5, brightness: 0.5, analyzedAt: Date().addingTimeInterval(60)
            ))
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(page.drawing.map)
        state.isAnalyzingSonicLibrary = false
        let isThere = await eventually { page.drawing.map != nil }
        XCTAssertTrue(isThere)
    }

    /// The button on the Sound Map said "Listen" while a song was heard and "Stop" after it, until the pointer moved.
    func testThePageHearsThatListeningBeginsAndEnds() {
        let workspace = MusicWorkspace(state: state)
        let heard = Heard()
        withObservationTracking { _ = workspace.isPreviewing } onChange: { heard.changes += 1 }
        workspace.preview = Task {}
        XCTAssertTrue(workspace.isPreviewing)
        XCTAssertEqual(heard.changes, 1)
        withObservationTracking { _ = workspace.isPreviewing } onChange: { heard.changes += 1 }
        workspace.stopPreview()
        XCTAssertFalse(workspace.isPreviewing)
        XCTAssertEqual(heard.changes, 2)
    }
}

private final class Heard: @unchecked Sendable {
    var changes = 0
}

@MainActor
private final class Interrupted {
    var task: Task<Void, Never>?
}
