import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// The reader works two to three seconds ahead. The signal path has to tell what is heard, not what is read.
@MainActor
final class HeardSignalPathTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepHeard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Six seconds, longer than what is buffered. The first song sounds on the left only, the second on the right only.
    private func song(onTheLeft: Bool) throws -> Track {
        let name = onTheLeft ? "left" : "right", frames = 6 * 44_100
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames { samples[frame * 2 + (onTheLeft ? 0 : 1)] = 0.4 }
        let url = folder.appendingPathComponent("\(name).wav")
        try CountedSong.floatWAV(samples, channels: 2, sampleRate: 44_100).write(to: url)
        return Track(
            filePath: url.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2,
            durationSeconds: 6, isLossless: true, title: name, album: name
        )
    }

    func testTheCrossfadeIsShownWhileItIsHeard() async throws {
        let player = OfflinePlayer(songs: [], speed: 2)
        defer { player.close() }
        player.engine.crossfadeSeconds = 1.5
        try await player.engine.play(track: song(onTheLeft: true))
        try player.engine.preloadNext(track: song(onTheLeft: false))
        var shown: [(at: Int, crossfade: Bool)] = []
        while player.engine.status == .playing, player.left.count < 9 * 44_100 {
            await player.listen(1_024)
            shown.append((player.left.count, player.engine.signalPath.nodes.contains { $0.title == "Crossfade" }))
        }
        let start = try XCTUnwrap(player.right.firstIndex { $0 != 0 })
        let end = try XCTUnwrap(player.left.lastIndex { $0 != 0 })
        XCTAssertGreaterThan(end - start, 60_000)
        // What is shown is refreshed five times a second, here every 0.4 seconds of music.
        let late = 30_000
        XCTAssertFalse(shown.contains { $0.crossfade && $0.at < start }, "shown before it is heard")
        XCTAssertFalse(shown.contains { !$0.crossfade && $0.at > start + late && $0.at < end - 2_048 }, "heard and not shown")
        XCTAssertFalse(shown.contains { $0.crossfade && $0.at > end + late }, "shown when it is over")
    }
}
