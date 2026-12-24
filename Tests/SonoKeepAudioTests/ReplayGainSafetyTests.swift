import XCTest
import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio

/// Broken tags and permanent gain can't push the music to silence, noise or clipping.
final class ReplayGainSafetyTests: XCTestCase {
    private func gain(track db: Double?, peak: Double?, prevent: Bool = true) -> ReplayGainComputation {
        var song = Track(filePath: "/a.flac")
        song.replayGainTrackDb = db
        song.replayGainTrackPeak = peak
        var settings = ReplayGainSettings()
        settings.mode = .track
        settings.preampDb = 0
        settings.nonReplayGainPreampDb = 0
        settings.preventClipping = prevent
        return ReplayGainProcessor.compute(track: song, settings: settings, isSequentialAlbumPlayback: false)
    }

    func testPeaksLimitARaiseButNotACut() {
        XCTAssertEqual(gain(track: 9, peak: 0.5).appliedGainDb, 6.0206, accuracy: 0.001)
        XCTAssertEqual(gain(track: 9, peak: 0.5, prevent: false).appliedGainDb, 9)
        XCTAssertEqual(gain(track: -7, peak: 1.0).appliedGainDb, -7)
        XCTAssertEqual(gain(track: -1, peak: 1.5).appliedGainDb, -3.5218, accuracy: 0.001)
    }

    func testBrokenTagsCountAsMissing() {
        for broken in [Double.nan, .infinity, -.infinity, 900, -900] {
            XCTAssertEqual(gain(track: broken, peak: 0.5).linearGain, 1, "\(broken) dB")
        }
        // A peak written as a 16-bit sample value must not make the song silent.
        for broken in [32_767.0, .nan, .infinity, 0, -1] {
            XCTAssertEqual(gain(track: -3, peak: broken).appliedGainDb, -3, "peak \(broken)")
        }
    }

    func testPermanentRaiseStopsBelowFullScale() {
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(9, truePeak: 0.5, lossyFormat: false), 5.92, accuracy: 0.011)
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(9, truePeak: 0.5, lossyFormat: true), 5.02, accuracy: 0.011)
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(3, truePeak: 0.1, lossyFormat: false), 3)
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(3, truePeak: 1.2, lossyFormat: false), 0)
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(-8, truePeak: 1.2, lossyFormat: true), -8)
        XCTAssertEqual(ReplayGainScanner.gainWithoutClipping(.nan, truePeak: 0.5, lossyFormat: false), 0)
    }
}
