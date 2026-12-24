import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// Reports the end after `readable` frames although the song is longer, as some decoders do when a drive goes away.
private final class CutOffDecoder: PCMStreamDecoder, @unchecked Sendable {
    let format: DecodedAudioFormat
    private(set) var currentFrame: Int64 = 0
    private let readable: Int64
    var isAtEnd: Bool { currentFrame >= readable }

    init(seconds: Double, readableSeconds: Double) {
        format = DecodedAudioFormat(
            sampleRate: 8_000, channels: 2, bitDepth: 16, totalFrames: Int64(seconds * 8_000),
            codecName: "AAC", decoderName: "Test"
        )
        readable = Int64(readableSeconds * 8_000)
    }

    func readFrames(into interleavedBuffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
        let count = min(maxFrames, Int(max(0, readable - currentFrame)))
        for index in 0..<(count * 2) { interleavedBuffer[index] = 0.5 }
        currentFrame += Int64(count)
        return count
    }

    func seek(toFrame frame: Int64) throws { currentFrame = frame }
    func close() {}
}

/// Songs that break off, and what follows them.
final class MobileReviewedPlaybackTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepReviewed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func song(_ title: String, seconds: Double = 60) -> Track {
        Track(filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, sampleRate: 8_000,
              bitDepth: 16, channels: 1, durationSeconds: seconds, title: title, artists: ["Artist"], album: "Album")
    }

    /// Silence is enough here: only the places count.
    private func writeSong(_ title: String, seconds: Double = 60) throws -> Track {
        let track = song(title, seconds: seconds)
        let size = Int(seconds * 8_000) * 2
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + size)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(size))
        file.append(Data(count: size))
        try file.write(to: URL(fileURLWithPath: track.filePath))
        return track
    }

    private func readAll(_ stream: MobileGaplessDecoderStream) throws -> (samples: [Float], names: [String]) {
        var samples: [Float] = []
        var names: [String] = []
        var left = [Float](repeating: 0, count: 4_096)
        var right = left
        while true {
            let result = try stream.readStereoFrames(left: &left, right: &right, maxFrames: 4_096)
            samples.append(contentsOf: left.prefix(result.frames))
            names.append(contentsOf: result.transitions.map(\.nextTrack.title))
            if result.reachedEOF { return (samples, names) }
        }
    }

    @MainActor
    private func makePlayer(database: LibraryDatabase) throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.reviewed.\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - The decoder

    func testADriveThatWentAwayIsNotTheEndOfTheSong() throws {
        for isThere in [true, false] {
            let first = try isThere ? writeSong("There") : song("Away")
            let second = song("Second", seconds: 2)
            let stream = MobileGaplessDecoderStream(
                track: first, decoder: CutOffDecoder(seconds: 60, readableSeconds: 5), outputSampleRate: 8_000
            )
            defer { stream.close() }
            stream.setPreloadedNext(track: second, decoder: CutOffDecoder(seconds: 2, readableSeconds: 2))
            if isThere {
                XCTAssertEqual(try readAll(stream).names, ["Second"], "A damaged file still lets the music go on")
            } else {
                XCTAssertThrowsError(try readAll(stream))
                XCTAssertEqual(stream.currentTrack.id, first.id, "The next song has not begun")
            }
        }
    }

    func testASongDeletedWhileItPlaysStillEndsNormally() throws {
        let stream = MobileGaplessDecoderStream(
            track: song("Away"), decoder: CutOffDecoder(seconds: 60, readableSeconds: 60), outputSampleRate: 8_000
        )
        defer { stream.close() }
        XCTAssertEqual(try readAll(stream).samples.count, 480_000)
    }

    func testASongOpenedInItsMiddleFadesOutAtItsEnd() throws {
        let decoder = CutOffDecoder(seconds: 60, readableSeconds: 60)
        try decoder.seek(toSeconds: 50)
        let stream = MobileGaplessDecoderStream(track: song("Middle"), decoder: decoder, outputSampleRate: 8_000)
        defer { stream.close() }
        stream.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 4)
        let samples = try readAll(stream).samples
        XCTAssertEqual(samples.count, 80_000)
        XCTAssertEqual(samples[8_000], 0.5, accuracy: 0.001, "The fade has not begun yet")
        XCTAssertLessThan(samples[79_000], 0.05, "The last moment is quiet")
    }

    // MARK: - The queue

    /// The whole album lies on the drive that went away.
    @MainActor
    func testTheQueueWaitsAtTheSongThatBrokeOff() async throws {
        for hasMore in [true, false] {
            let database = try LibraryDatabase(inMemory: true)
            let player = try makePlayer(database: database)
            defer { player.stopPlayback() }
            let one = try writeSong("One")
            var songs = [one]
            if hasMore { songs += [song("Two"), song("Three")] }
            await player.play(tracks: songs, startingAt: 0, sourceLabel: nil, elapsedSeconds: 30, startPaused: true)
            let away = folder.appendingPathComponent("away")
            try FileManager.default.moveItem(atPath: one.filePath, toPath: away.path)
            let context = try XCTUnwrap(player.engine.renderContext)
            context.readFailedFlag.store(true, ordering: .releasing)
            await player.handleStreamCompleted()
            XCTAssertEqual(player.currentQueueIndex, 0)
            XCTAssertEqual(player.currentTrack?.id, one.id)
            XCTAssertEqual(player.currentTime, 30, accuracy: 1)
            XCTAssertEqual(player.playbackStatus, .stopped)
            XCTAssertNotNil(player.lastPlaybackError)

            try FileManager.default.moveItem(atPath: away.path, toPath: one.filePath)
            player.togglePlayPause()
            let isBack = await eventually { player.engine.status == .playing && player.isPlaying }
            XCTAssertTrue(isBack)
            XCTAssertEqual(player.engine.currentTrack?.id, one.id)
            XCTAssertGreaterThanOrEqual(player.currentTime, 29)
        }
    }

    @MainActor
    func testTheQueueWaitsAtTheFirstMissingSongAndNotAtTheLast() async throws {
        let player = try makePlayer(database: try LibraryDatabase(inMemory: true))
        defer { player.stopPlayback() }
        let one = try writeSong("One")
        let two = song("Two")
        await player.play(tracks: [one, two, song("Three"), song("Four")], startingAt: 0)
        await player.handleStreamCompleted()
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.currentTrack?.id, two.id)
        XCTAssertEqual(player.currentTime, 0)
        XCTAssertNotNil(player.lastPlaybackError)
    }

    // MARK: - Siri

    /// The message of the first try was still there, and Siri read it out although the music started.
    @MainActor
    func testSiriPlaysASongWhoseDriveIsBack() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let player = try makePlayer(database: database)
        defer { player.stopPlayback() }
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        router.attach(playbackController: player, database: database)
        let one = song("One")
        await player.play(tracks: [one], startingAt: 0)
        XCTAssertNotNil(player.lastPlaybackError)
        _ = try writeSong("One")
        let plays = await router.togglePlayPauseAndWait()
        XCTAssertEqual(plays, true)
        XCTAssertNil(router.lastCommandError)
    }
}
