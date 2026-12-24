import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class DuplicateQualityRankerP014Tests: XCTestCase {
    func testGenuine16_441AlwaysOutranksUpsampled24_48WithHigherDRTagsArtAndPlays() throws {
        // Exact P0-14 counterexample from Opus 5.5 High Audit Pass #1:
        // Genuine 16/44.1 verified lossless with DR 6, sparse tags, no art, 0 plays
        // MUST outrank upsampled 24/48 with DR 14, complete tags, 1400px art, and 50 plays.
        var genuine = Track(filePath: "/Music/genuine.flac")
        genuine.fileSize = 28_000_000
        genuine.format = .flac
        genuine.sampleRate = 44_100
        genuine.bitDepth = 16
        genuine.bitrateKbps = 900
        genuine.durationSeconds = 240
        genuine.isLossless = true
        genuine.title = "Track"
        genuine.dynamicRangeDR = 6
        genuine.artworkWidth = 0
        genuine.artworkHeight = 0
        genuine.spectralVerdict = SpectralVerdict.verifiedLossless.rawValue
        genuine.effectiveCutoffHz = 22_000

        var upsampled = Track(filePath: "/Music/upsampled.flac")
        upsampled.fileSize = 64_000_000
        upsampled.format = .flac
        upsampled.sampleRate = 48_000
        upsampled.bitDepth = 24
        upsampled.bitrateKbps = 2_100
        upsampled.durationSeconds = 240
        upsampled.isLossless = true
        upsampled.title = "Track"
        upsampled.artists = ["Artist"]
        upsampled.album = "Album"
        upsampled.albumArtists = ["Artist"]
        upsampled.genres = ["Jazz"]
        upsampled.trackNumber = 1
        upsampled.year = 2020
        upsampled.rating = 100
        upsampled.playCount = 50
        upsampled.dynamicRangeDR = 14
        upsampled.artworkWidth = 1400
        upsampled.artworkHeight = 1400
        upsampled.spectralVerdict = SpectralVerdict.upsampled44to48.rawValue
        upsampled.effectiveCutoffHz = 22_050

        let ranked = try XCTUnwrap(DuplicateQualityRanker.rank(tracks: [upsampled, genuine]))
        XCTAssertEqual(ranked.recommendedKeepTrackID, genuine.id, "Genuine 16/44.1 must strictly outrank upsampled 24/48 regardless of DR/tags/art/plays.")
        XCTAssertEqual(ranked.rankedCopies.first?.trackID, genuine.id)
        XCTAssertEqual(ranked.rankedCopies.last?.trackID, upsampled.id)
    }

    func testALowBitrateIsJudgedByTheCodec() {
        func isCalledLow(_ format: AudioFormat, _ kbps: Int) -> Bool {
            let track = Track(filePath: "/a", format: format, sampleRate: 48_000, bitrateKbps: kbps, isLossless: false)
            return DuplicateQualityRanker.evaluate(track: track).warnings.contains { $0.contains("kbps") }
        }
        XCTAssertFalse(isCalledLow(.opus, 160))
        XCTAssertTrue(isCalledLow(.opus, 64))
        XCTAssertFalse(isCalledLow(.aac, 128))
        XCTAssertTrue(isCalledLow(.mp3, 128))
        XCTAssertFalse(isCalledLow(.mp3, 192))
    }
}
