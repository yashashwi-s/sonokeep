import AppKit
import MediaPlayer
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// What the seek bars and Control Center say about the place in a song while it changes.
@MainActor
final class PlayerPlaceTests: XCTestCase {
    private var state: AppState!
    private var songs: [Track] = []

    override func setUp() async throws {
        try await super.setUp()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepPlayerPlace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        songs = MacRobot.songs(2)
        songs[0].durationSeconds = 100
        songs[1].durationSeconds = 200
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        try await super.tearDown()
    }

    /// The engine is in the second song already, and its news have not reached the seek bars yet.
    private func joinTheSecondSong() {
        state.playbackProgress.currentTimeSeconds = 99
        state.playbackProgress.durationSeconds = 100
        state.playbackEngine.configureLiveRenderStateForTesting(
            track: songs[1], startSeconds: 0, mediaSpeedRate: 1, renderedOutputFrames: 0,
            outputLatencySeconds: 0, stalePublishedTimeSeconds: 0
        )
        state.currentTrack = songs[1]
    }

    /// Control Center said 1:39 of 1:40 beside the next song, and nothing corrected it until Pause.
    func testControlCenterHearsThePlaceOfTheSongThatJoined() {
        joinTheSecondSong()
        let place = state.placeForControlCenter
        XCTAssertEqual(place.elapsed, 0, accuracy: 0.1)
        XCTAssertEqual(place.duration, 200, accuracy: 0.1)
    }

    /// A blind test plays in secret: its time must not get out.
    func testABlindTestTellsControlCenterNothing() {
        joinTheSecondSong()
        state.isABXBlindSessionActive = true
        XCTAssertEqual(state.placeForControlCenter.elapsed, 99, accuracy: 0.1)
        state.isABXBlindSessionActive = false
    }

    /// Control Center only had a cover when some other page happened to have read it.
    func testTheCoverIsReadForControlCenter() async throws {
        let picture = Data([1, 2, 3, 4])
        try await state.database.saveArtwork(hash: "cover-1", mimeType: "image/png", width: 1, height: 1, data: picture)
        songs[0].artworkHash = "cover-1"
        state.currentTrack = songs[0]
        XCTAssertNil(state.artworkCache.cachedRawData(hash: "cover-1"))
        state.updateExternalNowPlaying()
        await eventually { self.state.artworkCache.cachedRawData(hash: "cover-1") != nil }
        XCTAssertEqual(state.artworkCache.cachedRawData(hash: "cover-1"), picture)
    }

    /// The cache for covers holds 12 MB. A larger one was read, thrown away at once and never shown.
    func testAVeryLargeCoverReachesControlCenter() async throws {
        let picture = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        // What stands after the end of a PNG is not looked at.
        let scan = try XCTUnwrap(picture.representation(using: .png, properties: [:])) + Data(count: 13 * 1_024 * 1_024)
        try await state.database.saveArtwork(hash: "cover-large", mimeType: "image/png", width: 30, height: 20, data: scan)
        songs[0].artworkHash = "cover-large"
        state.currentTrack = songs[0]
        state.updateExternalNowPlaying()
        let isShown = await eventually { self.state.nowPlayingController.cachedArtwork != nil }
        XCTAssertTrue(isShown)
    }

    /// A scan of 3,000 pixels a side was unpacked in full for every song.
    func testControlCenterGetsASmallCover() throws {
        let scan = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1_500, pixelsHigh: 1_000, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try XCTUnwrap(scan.representation(using: .png, properties: [:]))
        XCTAssertEqual(NowPlayingController.smallCopy(of: png)?.size, NSSize(width: 600, height: 400))
        XCTAssertNil(NowPlayingController.smallCopy(of: Data([1, 2, 3])))
        let bounds = try XCTUnwrap(NowPlayingController.makeArtwork(from: png)?.bounds)
        XCTAssertEqual(bounds.width, 600, accuracy: 1)
        XCTAssertEqual(bounds.height, 400, accuracy: 1, "A cover that is not a square keeps its shape")
    }

    /// The cover was asked for once only, although a song without one had been on the player since.
    func testTheCoverIsReadAgainAfterASongWithoutOne() async throws {
        try await state.database.saveArtwork(hash: "cover-2", mimeType: "image/png", width: 1, height: 1, data: Data([5, 6]))
        songs[0].artworkHash = "cover-2"
        state.currentTrack = songs[0]
        state.updateExternalNowPlaying()
        await eventually { self.state.artworkCache.cachedRawData(hash: "cover-2") != nil }
        state.currentTrack = songs[1]
        state.updateExternalNowPlaying()
        state.artworkCache.clear()
        state.currentTrack = songs[0]
        state.updateExternalNowPlaying()
        let isBack = await eventually { self.state.artworkCache.cachedRawData(hash: "cover-2") != nil }
        XCTAssertTrue(isBack)
    }

    /// Let go after the next song had begun, the seek bar threw that song to another place.
    func testADragOfTheSeekBarMeansTheSongItBeganIn() {
        let first = UUID(), second = UUID()
        var drag = SeekDrag()
        XCTAssertTrue(drag.isMeant(for: first))
        drag.move(in: first)
        drag.move(in: first)
        XCTAssertTrue(drag.isMeant(for: first))
        drag.move(in: second)
        XCTAssertFalse(drag.isMeant(for: second))
        XCTAssertFalse(drag.isMeant(for: nil))
        drag.end()
        drag.move(in: second)
        XCTAssertTrue(drag.isMeant(for: second))
    }
}
