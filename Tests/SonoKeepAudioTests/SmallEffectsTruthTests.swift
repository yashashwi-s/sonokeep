import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class SmallEffectsTruthTests: XCTestCase {
    /// How much more level a tone needs at 58 phon than at 78 phon, compared with 1 kHz (ISO 226:2023, worked out apart from the app).
    func testNightContourFollowsTheHearingCurves() {
        let wanted: [(hz: Double, db: Double)] = [
            (20, 10.5), (31.5, 9.4), (50, 8.1), (80, 6.7), (125, 5.3), (200, 3.8), (315, 2.4), (500, 1.2), (1_000, 0),
            (2_000, -0.7), (4_000, -0.8), (8_000, 0.2), (10_000, 1.3), (12_500, 3.0)
        ]
        let settings = NightContourSettings(isEnabled: true, listeningVolumeLinear: 0.1, targetTrackLUFS: -14)
        XCTAssertEqual(settings.computedBassBoostDb, 6.7, accuracy: 0.15)
        XCTAssertEqual(settings.computedTrebleBoostDb, 1.3, accuracy: 0.15)
        for rate in [44_100.0, 192_000] {
            let dsp = NightContourDSP(sampleRate: rate)
            dsp.configure(settings)
            for point in wanted {
                XCTAssertEqual(dsp.magnitudeResponseDb(atFrequencyHz: point.hz), point.db, accuracy: 1, "\(point.hz) Hz at \(rate)")
            }
            // What the screen says for 80 Hz and 10 kHz is what is heard there.
            XCTAssertEqual(dsp.magnitudeResponseDb(atFrequencyHz: 80), settings.computedBassBoostDb, accuracy: 0.15)
            XCTAssertEqual(dsp.magnitudeResponseDb(atFrequencyHz: 10_000), settings.computedTrebleBoostDb, accuracy: 0.15)
        }
    }

    /// "1/3-Oct Noise": half the power of the middle at the edges of the third octave.
    func testProbeNoiseIsAThirdOfAnOctaveWide() {
        let rate = 48_000.0
        let config = EarMatchProbeConfig(mode: .narrowbandNoise, frequencyHz: 1_000, durationSeconds: 12)
        let noise = EarMatchSweepGenerator.render(config: config, sampleRate: rate).left
        func level(_ octaves: Double) -> Double {
            // Power in a few narrow windows around the frequency.
            var power = 0.0
            let hz = 1_000 * pow(2, octaves)
            for offset in stride(from: -10.0, through: 10, by: 0.5) {
                let step = 2 * Double.pi * (hz + offset) / rate
                var (re, im) = (0.0, 0.0)
                for (i, sample) in noise.enumerated() where i % 4 == 0 {
                    re += Double(sample) * cos(step * Double(i))
                    im += Double(sample) * sin(step * Double(i))
                }
                power += re * re + im * im
            }
            return 10 * log10(power)
        }
        let edges = (level(-1.0 / 6) + level(1.0 / 6)) / 2
        XCTAssertEqual(edges - level(0), -3, accuracy: 1)
    }

    /// Switched on while quiet music plays, the bass comes in without a bump louder than the music before and after.
    func testNightContourComesInWithoutABump() {
        let night = NightContourDSP(sampleRate: 48_000)
        var sound: [Float] = []
        for block in 0..<100 {
            if block == 20 {
                night.configure(NightContourSettings(
                    isEnabled: true, referenceSPLdB: 78, listeningVolumeLinear: 0.05, targetTrackLUFS: -14,
                    maxBassBoostDb: 15, maxTrebleBoostDb: 9
                ))
            }
            var left = (0..<512).map { Float(0.1 * sin(2 * .pi * 1_000 * Double(block * 512 + $0) / 48_000 + 1)) }
            var right = left
            night.processStereo(left: &left, right: &right, frameCount: 512)
            sound += left
        }
        let steady = sound.suffix(5_000).map(abs).max() ?? 0
        XCTAssertLessThan(sound.map(abs).max() ?? 1, steady * 1.3)
    }
}
