import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepIntegrations

final class DurationBoundsSafetyTests: XCTestCase {
    func testDiscordActivityFrameHandlesNonFiniteAndHugeDurationsAndElapsed() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_500)

        let nanTrack = Track(
            filePath: "/music/nan.flac",
            format: .flac,
            durationSeconds: .nan,
            title: "NaN Duration",
            artists: ["Artist"],
            album: "Album"
        )
        let nanFrame = try DiscordPresenceClient.makeSetActivityFrame(
            track: nanTrack,
            elapsedSeconds: .nan,
            isPlaying: true,
            now: now,
            pid: 100,
            nonce: "nan-test"
        )
        let nanJson = try nanFrame.jsonDictionary()
        let nanArgs = try XCTUnwrap(nanJson["args"] as? [String: Any])
        let nanActivity = try XCTUnwrap(nanArgs["activity"] as? [String: Any])
        let nanTimestamps = try XCTUnwrap(nanActivity["timestamps"] as? [String: Any])
        XCTAssertEqual(nanTimestamps["start"] as? Int, 1_700_000_500)
        XCTAssertNil(nanTimestamps["end"])

        let hugeTrack = Track(
            filePath: "/music/huge.flac",
            format: .flac,
            durationSeconds: Double(Int64.max),
            title: "Huge Duration",
            artists: ["Artist"],
            album: "Album"
        )
        let hugeFrame = try DiscordPresenceClient.makeSetActivityFrame(
            track: hugeTrack,
            elapsedSeconds: .infinity,
            isPlaying: true,
            now: now,
            pid: 100,
            nonce: "huge-test"
        )
        let hugeJson = try hugeFrame.jsonDictionary()
        let hugeArgs = try XCTUnwrap(hugeJson["args"] as? [String: Any])
        let hugeActivity = try XCTUnwrap(hugeArgs["activity"] as? [String: Any])
        let hugeTimestamps = try XCTUnwrap(hugeActivity["timestamps"] as? [String: Any])
        XCTAssertEqual(hugeTimestamps["start"] as? Int, 1_700_000_500)
        XCTAssertNil(hugeTimestamps["end"])

        let normalTrack = Track(
            filePath: "/music/ok.flac",
            format: .flac,
            durationSeconds: 180.0,
            title: "Normal",
            artists: ["Artist"],
            album: "Album"
        )
        let normalFrame = try DiscordPresenceClient.makeSetActivityFrame(
            track: normalTrack,
            elapsedSeconds: 30.0,
            isPlaying: true,
            now: now,
            pid: 100,
            nonce: "ok-test"
        )
        let normalJson = try normalFrame.jsonDictionary()
        let normalArgs = try XCTUnwrap(normalJson["args"] as? [String: Any])
        let normalActivity = try XCTUnwrap(normalArgs["activity"] as? [String: Any])
        let normalTimestamps = try XCTUnwrap(normalActivity["timestamps"] as? [String: Any])
        XCTAssertEqual(normalTimestamps["start"] as? Int, 1_700_000_470)
        XCTAssertEqual(normalTimestamps["end"] as? Int, 1_700_000_650)
    }

    func testPortableSyncPlanHandlesNonFiniteHugeDurationAndSaturatingByteTotals() throws {
        let dstDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk_portable_bounds_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dstDir) }

        var aacProfile = PortableSyncProfile.defaultProfile(for: .carDrive, destinationURL: dstDir)
        aacProfile.transcodeRule = .transcodeLosslessToAAC(bitrateKbps: 256)

        let nanTrack = Track(
            filePath: "/nonexistent/nan.flac",
            fileSize: 500_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: .nan,
            isLossless: true,
            title: "NaN",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 1
        )
        let hugeTrack = Track(
            filePath: "/nonexistent/huge.flac",
            fileSize: 750_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 1e30,
            isLossless: true,
            title: "Huge",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 2
        )
        var cueTrack = Track(
            filePath: "/nonexistent/album.flac",
            fileSize: 900_000,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 1e30,
            isLossless: true,
            title: "Huge CUE",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 3
        )
        cueTrack.cueStartSeconds = 0
        cueTrack.cueEndSeconds = 1e30

        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(
            profile: aacProfile,
            tracks: [nanTrack, hugeTrack, cueTrack],
            playlists: [],
            destinationURL: dstDir
        )
        XCTAssertEqual(plan.items.count, 3)
        XCTAssertGreaterThanOrEqual(plan.items[0].estimatedBytes, 64_000)
        XCTAssertGreaterThanOrEqual(plan.items[1].estimatedBytes, 64_000)
        XCTAssertGreaterThanOrEqual(plan.estimatedBytesToWrite, 0)

        // Verify saturating addition for bytesToWrite when multiple huge fileSize tracks are copied.
        var copyProfile = PortableSyncProfile.defaultProfile(for: .rockboxIPod, destinationURL: dstDir)
        copyProfile.transcodeRule = .keepOriginal
        let giant1 = Track(
            filePath: "/nonexistent/giant1.flac",
            fileSize: Int64.max - 10,
            format: .flac,
            durationSeconds: 120,
            isLossless: true,
            title: "Giant 1",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 1
        )
        let giant2 = Track(
            filePath: "/nonexistent/giant2.flac",
            fileSize: Int64.max - 10,
            format: .flac,
            durationSeconds: 120,
            isLossless: true,
            title: "Giant 2",
            artists: ["Artist"],
            album: "Album",
            trackNumber: 2
        )
        let giantPlan = engine.planSync(
            profile: copyProfile,
            tracks: [giant1, giant2],
            playlists: [],
            destinationURL: dstDir
        )
        XCTAssertEqual(giantPlan.estimatedBytesToWrite, Int64.max)
    }
}
