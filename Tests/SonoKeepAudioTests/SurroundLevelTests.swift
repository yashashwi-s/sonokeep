import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Surround is turned down by up to 9 dB before it is mixed to stereo. With loudness levelling it has to come out as loud as
/// every other song all the same.
final class SurroundLevelTests: XCTestCase {
    private let rate = 48_000.0, frames = 48_000 * 2

    private func loudness(_ samples: [Float], channels: Int) -> Double {
        var detector = BroadcastLoudnessDetector(sampleRate: rate), samples = samples
        samples.withUnsafeMutableBufferPointer {
            detector.processInterleaved($0.baseAddress!, frameCount: frames, channels: channels, sampleRate: rate)
        }
        return Double(detector.integratedLUFS)
    }

    private func loudest(_ samples: [Float]) -> Float { samples.map(abs).max() ?? 0 }

    /// What the player gives to the speakers for a file with these samples and the gain SonoKeep measured for it.
    private func played(_ samples: [Float], channels: Int, prevent: Bool) -> (loudness: Double, peak: Float) {
        var song = Track(filePath: "/a.flac")
        song.replayGainTrackDb = -18 - loudness(samples, channels: channels)
        song.replayGainTrackPeak = Double(loudest(samples))
        var settings = ReplayGainSettings()
        settings.mode = .track
        settings.preampDb = 0
        settings.preventClipping = prevent
        let gain = ReplayGainProcessor.compute(
            track: song, settings: settings, isSequentialAlbumPlayback: false, channels: channels
        )
        let processor = ReplayGainProcessor(sampleRate: rate)
        processor.configure(computation: gain, preventClipping: prevent, sampleRate: rate, immediate: true)
        var left = [Float](repeating: 0, count: frames), right = left
        StreamingStereoResampler.deinterleaveToStereo(
            interleaved: samples, channels: channels, frames: frames, left: &left, right: &right
        )
        processor.processStereo(left: &left, right: &right, frameCount: frames)
        var stereo: [Float] = []
        for frame in 0..<frames { stereo += [left[frame], right[frame]] }
        return (loudness(stereo, channels: 2), loudest(stereo))
    }

    func testSurroundIsAsLoudAsStereo() {
        for channels in 1...8 {
            for level: Float in [0.05, 0.9] {
                var random = SystemRandomNumberGenerator()
                // Different music in every channel, the sides behind quieter than the front.
                let samples = (0..<frames * channels).map { index -> Float in
                    let share: Float = index % channels < 3 ? level : level * 0.4
                    return Float.random(in: -share...share, using: &random)
                }
                // Without the limiter a quiet song is not raised, because nothing would catch its peaks.
                for prevent in level < 0.5 ? [true] : [true, false] {
                    let result = played(samples, channels: channels, prevent: prevent)
                    // Sides count 1.5 dB more in the measurement and 3 dB less in the mix.
                    XCTAssertEqual(result.loudness, -18, accuracy: 1.6, "\(channels) channels at \(level), limiter \(prevent)")
                    XCTAssertLessThanOrEqual(result.peak, 1)
                }
            }
        }
    }

    func testAllChannelsLoudTogetherNeverClip() {
        for channels in 3...8 {
            let samples = (0..<frames * channels).map { index -> Float in
                let frame = index / channels
                // Quiet for most of the song, so that levelling raises it, and then everything at once.
                let level: Float = frame % 48_000 < 2_000 ? 1 : 0.02
                return level * sin(Float(frame % 48_000) * 0.05)
            }
            XCTAssertLessThanOrEqual(played(samples, channels: channels, prevent: true).peak, 0.97)
        }
    }

    func testOnlyMeasuredSurroundIsRaised() {
        var settings = ReplayGainSettings()
        settings.mode = .track
        settings.preampDb = 0
        settings.nonReplayGainPreampDb = -6
        var song = Track(filePath: "/a.flac")
        func gain(_ channels: Int) -> Double {
            ReplayGainProcessor.compute(
                track: song, settings: settings, isSequentialAlbumPlayback: false, channels: channels
            ).appliedGainDb
        }
        XCTAssertEqual(gain(6), -6)
        song.replayGainTrackDb = -9
        XCTAssertEqual(gain(1), -9)
        XCTAssertEqual(gain(2), -9)
        XCTAssertEqual(gain(6), -1.345, accuracy: 0.001)
        // Without the limiter surround is raised no further than its loudest sample allows.
        song.replayGainTrackDb = -3
        settings.preventClipping = false
        XCTAssertEqual(gain(6), 0)
        song.replayGainTrackDb = 4
        XCTAssertEqual(gain(6), 4)

        // Between two songs of a crossfade each keeps its own level.
        var stereo = song
        stereo.replayGainTrackDb = -9
        song.replayGainTrackDb = -9
        settings.preventClipping = true
        let scale = ReplayGainProcessor.crossfadeScale(
            from: stereo, to: song, settings: settings, isSequentialAlbumPlayback: false, channels: (2, 6)
        )
        XCTAssertEqual(20 * log10(Double(scale)), 7.655, accuracy: 0.001)
    }

    func testTheMixIsTurnedDownByWhatTheLevelGivesBack() {
        for channels in 1...12 {
            var left: [Float] = [0], right: [Float] = [0]
            StreamingStereoResampler.deinterleaveToStereo(
                interleaved: [1] + [Float](repeating: 0, count: channels - 1), channels: channels, frames: 1, left: &left, right: &right
            )
            XCTAssertEqual(-20 * log10(Double(left[0])), SurroundMixLevel.quieterDb(channels: channels), accuracy: 0.0001, "\(channels)")
        }
    }

    /// The blind test and the comparison of two editions play the same mix.
    func testABlindTestAgainstSurroundIsLevel() {
        func print(_ channels: Int) -> MasterFingerprint {
            MasterFingerprint(
                integratedLUFS: -18, loudnessRangeLU: 5, truePeakDBTP: -1, samplePeakDBFS: -1, dynamicRangeDR: 12, crestFactorDB: 12,
                durationSeconds: 100, sampleRate: 48_000, channels: channels
            )
        }
        XCTAssertEqual(EditionDiff.compute(editionA: print(2), editionB: print(6)).loudnessMatchGainDbForB, 7.655, accuracy: 0.001)
        XCTAssertEqual(EditionDiff.compute(editionA: print(6), editionB: print(2)).loudnessMatchGainDbForB, -7.655, accuracy: 0.001)
        XCTAssertEqual(EditionDiff.compute(editionA: print(2), editionB: print(2)).loudnessMatchGainDbForB, 0)
    }
}
