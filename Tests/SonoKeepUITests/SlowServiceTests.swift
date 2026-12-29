import SonoKeepIntegrations
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Last.fm and other services that take long to answer, or never do, while music plays.
@MainActor
final class SlowServiceTests: XCTestCase {
    private var folder: URL!
    private var state: AppState?

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSlow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        state?.playbackEngine.stop()
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try await super.tearDown()
    }

    /// Answers after twenty seconds, as a network does that lets nothing through.
    private final class SilentNetwork: HTTPClientProtocol {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            try await Task.sleep(for: .seconds(20))
            throw URLError(.timedOut)
        }
    }

    /// Starting a song waited for Last.fm: what comes after the start, such as a restored session, came half a minute late.
    func testASongDoesNotWaitForLastFM() async throws {
        try XCTSkipIf(CoreAudioDeviceManager().defaultOutputDevice() == nil, "Needs an audio output")
        let state = AppState(
            appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true),
            httpClient: SilentNetwork()
        )
        self.state = state
        await state.ensureBootstrapped()
        state.volume = 0
        await state.scrobbleManager.updateConfiguration(ScrobbleConfiguration(
            lastFMEnabled: true, lastFMAPIKey: "k", lastFMAPISecret: "s", lastFMSessionKey: "sk"
        ))
        let file = folder.appendingPathComponent("1.wav")
        try TestFixtures.writeSilentWAV(to: file, durationSeconds: 30)
        let song = Track(
            filePath: file.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 2,
            durationSeconds: 30, isLossless: true, title: "Song", artists: ["Artist"], album: "Album"
        )
        try await state.database.upsertTracks([song])
        let began = ContinuousClock.now
        await state.playTrack(song, inContext: [song])
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(10))
        XCTAssertEqual(state.playbackEngine.currentTrack?.id, song.id)
    }

    /// Plays that wait in another library showed as pending there, but "Flush Offline Queue" sent none of them.
    func testWaitingPlaysOfTheLibraryThatWasOpenedAreSent() async throws {
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        self.state = state
        await state.ensureBootstrapped()
        let main = try XCTUnwrap(state.activeLibraryEntry)
        let other = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        let play = ScrobbleQueueItem(
            service: .lastFM, artist: "Artist", title: "Song", durationSeconds: 200, playedAt: Date(timeIntervalSince1970: 1_790_000_000)
        )
        try await state.database.enqueueScrobble(play)
        let back = await state.switchLibrary(to: main)
        XCTAssertTrue(back.succeeded)
        let none = await state.scrobbleManager.pendingItems()
        XCTAssertFalse(none.contains { $0.id == play.id })

        let again = await state.switchLibrary(to: other)
        XCTAssertTrue(again.succeeded)
        XCTAssertEqual(state.scrobbleQueue.map(\.id), [play.id])
        let waiting = await state.scrobbleManager.pendingItems()
        XCTAssertTrue(waiting.contains { $0.id == play.id })
    }
}
