import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Bugs found by the audit of 23 December 2026 in the sound path.
@MainActor
final class SoundAuditRegressionTests: XCTestCase {

    func testSongEndingWhilePausedWaitsForResume() {
        let engine = AudioPlaybackEngine()
        let track = Track(filePath: "/tmp/synthetic-end.wav", format: .wav, durationSeconds: 10.0, title: "End")
        engine.setCurrentTrackForTesting(track, durationSeconds: 10)
        engine.setStatusForTesting(.paused)
        var finished = 0
        engine.onTrackFinished = { _ in finished += 1 }
        engine.renderState.onStreamCompleted?(track, engine.playbackGeneration)
        XCTAssertEqual(finished, 0)
        XCTAssertEqual(engine.status, .paused)
    }

    func testNewSleepTimerCancelsAStopThatWasAboutToHappen() {
        let engine = AudioPlaybackEngine()
        engine.startSleepTimer(minutes: 1)
        engine.sleepFadeTriggered = true
        engine.renderState.startSleepFadeOut(durationSeconds: 5)
        XCTAssertTrue(engine.renderState.isSleepStopPending)
        engine.startSleepTimer(minutes: 30)
        XCTAssertFalse(engine.renderState.isSleepStopPending, "The new timer has 30 minutes left")
        engine.cancelSleepTimer()
    }

    /// A correction file made at 44.1 kHz has to work the same with hi-res music.
    func testImpulseKeepsItsLevelAtOtherSampleRates() {
        for (from, to) in [(44_100.0, 96_000.0), (48_000.0, 192_000.0), (44_100.0, 48_000.0), (96_000.0, 44_100.0)] {
            var impulse = [Float](repeating: 0, count: 2048)
            impulse[0] = 1
            let out = ConvolutionEngine.resample(impulse, from: from, to: to)
            // Summing the samples gives the level at 0 Hz.
            let level = 20 * log10(abs(Double(out.reduce(0, +)) * from / to))
            XCTAssertEqual(level, 0.0, accuracy: 0.25, "\(from) to \(to)")
        }
    }

    func testIncomingSongOfACrossfadeKeepsItsOwnLevel() {
        var loud = Track(filePath: "/a.flac"); loud.replayGainTrackDb = -9; loud.replayGainTrackPeak = 0.9
        var quiet = Track(filePath: "/b.flac"); quiet.replayGainTrackDb = -3; quiet.replayGainTrackPeak = 0.5
        var settings = ReplayGainSettings()
        settings.mode = .track
        let up = ReplayGainProcessor.crossfadeScale(from: loud, to: quiet, settings: settings, isSequentialAlbumPlayback: false)
        XCTAssertEqual(20 * log10(Double(up)), 6, accuracy: 0.05)
        let down = ReplayGainProcessor.crossfadeScale(from: quiet, to: loud, settings: settings, isSequentialAlbumPlayback: false)
        XCTAssertEqual(20 * log10(Double(down)), -6, accuracy: 0.05)
        settings.mode = .off
        XCTAssertEqual(ReplayGainProcessor.crossfadeScale(from: loud, to: quiet, settings: settings, isSequentialAlbumPlayback: false), 1)
    }
}
