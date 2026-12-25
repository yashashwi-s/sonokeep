import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// The rules behind the tool pages: blind test, edition compare, harmonic dial, session lines, servers.
final class MobileToolPagesTests: XCTestCase {
    private func song(
        _ title: String, path: String? = nil, format: AudioFormat = .flac, gain: Double? = nil,
        offline: Bool = false, skipped: Bool = false
    ) -> Track {
        var track = Track(filePath: path ?? "/Music/\(title).flac", format: format, title: title,
                          artists: ["Tess Arden"], album: "Low Tide")
        track.replayGainTrackDb = gain
        track.isOffline = offline
        track.isSkippedInAutomation = skipped
        return track
    }

    // MARK: - Blind test

    func testABlindTestNeverTurnsASongUp() {
        let quiet = song("Quiet", gain: 2)
        let loud = song("Loud", gain: -6)
        func gains(_ a: Track, _ b: Track) -> [Double] {
            let config = ABXSessionConfig(trackA: a, trackB: b)
            let comparator = ABXComparatorEngine()
            comparator.startSession(config: config)
            return [a, b].map { MobileABXView.gainTrimDb(for: $0, in: config, match: comparator.levelMatch) }
        }
        XCTAssertEqual(gains(loud, quiet), [-8, 0], "B is quieter, so A is turned down")
        XCTAssertEqual(gains(quiet, loud), [0, -8])
    }

    // MARK: - Edition compare

    func testTheComparePlayheadWaitsForACallAndStopsWithTheHeadphones() {
        typealias Page = MobileEditionCompareView
        XCTAssertEqual(Page.auditionStep(status: .playing, isInterrupted: false), .run)
        XCTAssertEqual(Page.auditionStep(status: .paused, isInterrupted: true), .hold)
        XCTAssertEqual(Page.auditionStep(status: .loading, isInterrupted: false), .hold)
        XCTAssertEqual(Page.auditionStep(status: .paused, isInterrupted: false), .stop)
        XCTAssertEqual(Page.auditionStep(status: .stopped, isInterrupted: false), .stop)
    }
}
