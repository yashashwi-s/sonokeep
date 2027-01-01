import Foundation
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeepMetadata
import XCTest

/// Sound compared with numbers that were worked out outside of the app, with scipy from the published formulas.
final class IndependentReferenceTests: XCTestCase {
    private typealias Point = (hz: Double, db: Double, degrees: Double)

    /// Robert Bristow-Johnson's Audio EQ Cookbook, evaluated with scipy.signal.freqz: type, frequency, gain, Q, sample rate.
    private static let filters: [(type: EQFilterType, hz: Double, gain: Double, q: Double, rate: Double, points: [Point])] = [
        (.peaking, 1000, 6, 1.41, 44100, [(500, 1.1368, 15.211), (1100, 5.5655, -10.061)]),
        (.peaking, 1000, 6, 1.41, 96000, [(500, 1.1398, 15.227), (1100, 5.5679, -10.036)]),
        (.peaking, 1000, 6, 1.41, 384000, [(500, 1.1406, 15.231), (1100, 5.5684, -10.029)]),
        (.peaking, 16000, -9, 4, 44100, [(8000, -0.0689, -4.962), (17600, -1.1749, 19.170)]),
        (.peaking, 16000, -9, 4, 96000, [(8000, -0.2262, -8.908), (17600, -4.7423, 28.398)]),
        (.peaking, 16000, -9, 4, 384000, [(8000, -0.2809, -9.896), (17600, -5.5453, 27.662)]),
        (.lowShelf, 105, 6.5, 0.7, 44100, [(52.5, 6.0607, -17.950), (115.5, 2.6748, -29.164)]),
        (.lowShelf, 105, 6.5, 0.7, 96000, [(52.5, 6.0607, -17.950), (115.5, 2.6748, -29.164)]),
        (.lowShelf, 105, 6.5, 0.7, 384000, [(52.5, 6.0607, -17.950), (115.5, 2.6748, -29.164)]),
        (.highShelf, 10000, -5, 0.7, 44100, [(5000, -0.1918, -11.600), (11000, -3.1663, -22.230)]),
        (.highShelf, 10000, -5, 0.7, 96000, [(5000, -0.2976, -13.347), (11000, -2.9866, -22.527)]),
        (.highShelf, 10000, -5, 0.7, 384000, [(5000, -0.3266, -13.749), (11000, -2.9522, -22.572)]),
        (.lowPass, 5000, 0, 0.7071, 44100, [(2500, -0.2317, -41.774), (5500, -4.0155, -98.446)]),
        (.lowPass, 5000, 0, 0.7071, 96000, [(2500, -0.2565, -42.994), (5500, -3.9363, -97.840)]),
        (.lowPass, 5000, 0, 0.7071, 384000, [(2500, -0.2629, -43.294), (5500, -3.9179, -97.697)]),
        (.highPass, 80, 0, 1.2, 44100, [(40, -10.7108, 150.946), (88, 2.1893, 77.096)]),
        (.highPass, 80, 0, 1.2, 96000, [(40, -10.7107, 150.945), (88, 2.1893, 77.097)]),
        (.highPass, 80, 0, 1.2, 384000, [(40, -10.7106, 150.945), (88, 2.1893, 77.097)]),
        (.notch, 3000, 0, 2, 44100, [(1500, -0.4412, -18.108), (3300, -8.6982, 68.447)]),
        (.notch, 3000, 0, 2, 96000, [(1500, -0.4541, -18.366), (3300, -8.9000, 68.966)]),
        (.notch, 3000, 0, 2, 384000, [(1500, -0.4574, -18.431), (3300, -8.9505, 69.094)]),
        (.bandPass, 700, 0, 1, 44100, [(350, -5.1251, 56.337), (770, -0.1560, -10.828)]),
        (.bandPass, 700, 0, 1, 96000, [(350, -5.1201, 56.316), (770, -0.1556, -10.812)]),
        (.bandPass, 700, 0, 1, 384000, [(350, -5.1189, 56.310), (770, -0.1555, -10.808)]),
        (.allPass, 2000, 0, 0.9, 44100, [(1000, 0.0000, -72.593), (2200, 0.0000, 160.213)]),
        (.allPass, 2000, 0, 0.9, 96000, [(1000, -0.0000, -72.960), (2200, 0.0000, 160.441)]),
        (.allPass, 2000, 0, 0.9, 384000, [(1000, -0.0000, -73.052), (2200, 0.0000, 160.498)])
    ]

    /// Loudness and phase of every filter type, as heard (an impulse in blocks of changing size) and as drawn.
    func testEveryFilterTypeHasTheLevelAndPhaseOfItsFormula() {
        for filter in Self.filters {
            let equalizer = EqualizerDSP(sampleRate: filter.rate)
            let band = EQBand(frequencyHz: filter.hz, gainDb: filter.gain, q: filter.q, filterType: filter.type)
            equalizer.updateConfiguration(
                enabled: true, preampDb: 0, graphicGainsDb: [], parametricBands: [band], headphoneProfile: nil
            )
            equalizer.resetImmediate()
            // Long enough for the filter to come to rest.
            let frames = max(4_096, Int(filter.rate * 8 / filter.hz * max(0.5, filter.q)))
            var left = [Float](repeating: 0, count: frames), right = left
            left[0] = 1
            right[0] = 0.25
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    var start = 0, size = 1
                    while start < frames {
                        let count = min(size, frames - start)
                        equalizer.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: count)
                        start += count
                        size = size * 3 % 2_047 + 1
                    }
                }
            }
            let drawn = BiquadCoefficients.design(
                type: filter.type, frequencyHz: filter.hz, sampleRate: filter.rate, gainDb: filter.gain, q: filter.q
            )
            for point in filter.points {
                let name = "\(filter.type) \(filter.hz) Hz at \(filter.rate), read at \(point.hz) Hz"
                for (sound, scale) in [(left, 1.0), (right, 0.25)] {
                    var real = 0.0, imaginary = 0.0
                    for (i, sample) in sound.enumerated() {
                        let angle = 2 * Double.pi * point.hz * Double(i) / filter.rate
                        real += Double(sample) * cos(angle)
                        imaginary -= Double(sample) * sin(angle)
                    }
                    XCTAssertEqual(20 * log10((real * real + imaginary * imaginary).squareRoot() / scale), point.db, accuracy: 0.002, name)
                    XCTAssertEqual(atan2(imaginary, real) * 180 / .pi, point.degrees, accuracy: 0.02, name)
                }
                let curve = drawn.complexResponse(atFrequencyHz: point.hz, sampleRate: filter.rate)
                XCTAssertEqual(curve.magnitudeDb, point.db, accuracy: 0.001, name)
                XCTAssertEqual(remainder(curve.phaseRadians * 180 / .pi - point.degrees, 360), 0, accuracy: 0.002, name)
            }
        }
    }

    /// A mono file comes out of both speakers. Counted as one channel, it played 3 dB louder than stereo songs after levelling,
    /// and the scan showed another number than the meter of the player. -23 dBFS in both channels is -23 LUFS (EBU Tech 3341).
    func testAMonoFileIsAsLoudAsTheSameSoundInStereo() {
        let rate = 48_000.0, frames = Int(rate * 4)
        let tone = (0..<frames).map { Float(pow(10, -23.0 / 20) * sin(2 * Double.pi * 1_000 * Double($0) / rate)) }
        var forPlayer = BroadcastLoudnessDetector(sampleRate: rate)
        tone.withUnsafeBufferPointer {
            forPlayer.processInterleaved($0.baseAddress!, frameCount: frames, channels: 1, sampleRate: rate)
        }
        XCTAssertEqual(Double(forPlayer.integratedLUFS), -23, accuracy: 0.05)
        XCTAssertEqual(Double(forPlayer.momentaryLUFS), -23, accuracy: 0.05)
        let scan = ReplayGainScanner.analyzePCM(samples: [tone], sampleRate: rate)
        XCTAssertEqual(scan.integratedLUFS, -23, accuracy: 0.05)
        XCTAssertEqual(scan.trackGainDb, 5, accuracy: 0.05)
        XCTAssertEqual(DynamicRangeScanner.analyzePCM(samples: tone, sampleRate: rate, channels: 1).integratedLUFS, -23, accuracy: 0.05)
        XCTAssertEqual(ReplayGainScanner.analyzePCM(samples: [tone, tone], sampleRate: rate).integratedLUFS, scan.integratedLUFS, accuracy: 1e-9)
    }

    /// The advice was read from 80 points, and a narrow boost lies between two of them: +9 dB with Q 16 counted as +4.7 dB.
    func testTheRecommendedPreampFindsNarrowBoosts() {
        for (hz, rate) in [(24.3, 48_000.0), (333, 44_100), (2_525, 48_000), (7_777, 96_000), (13_131, 192_000)] {
            for q in [0.7, 4, 16] {
                let settings = EQSettings(isEnabled: true, parametricBands: [EQBand(frequencyHz: hz, gainDb: 9, q: q)])
                let advice = EqualizerDSP.peakBoostAndRecommendedPreamp(for: settings, sampleRate: rate)
                XCTAssertEqual(advice.peakPositiveDb, 9, accuracy: 0.02, "\(hz) Hz, Q \(q)")
                XCTAssertEqual(advice.recommendedPreampDb, -9, accuracy: 1e-9, "\(hz) Hz, Q \(q)")
            }
        }
        // A steep shelf rises beside its frequency; 13.13 dB is what scipy finds on 200,000 points.
        let shelf = EQSettings(isEnabled: true, parametricBands: [EQBand(frequencyHz: 200, gainDb: -7, q: 8, filterType: .lowShelf)])
        XCTAssertEqual(EqualizerDSP.peakBoostAndRecommendedPreamp(for: shelf).peakPositiveDb, 13.13, accuracy: 0.1)
        let cut = EQSettings(isEnabled: true, parametricBands: [EQBand(frequencyHz: 200, gainDb: -7, q: 1)])
        XCTAssertEqual(EqualizerDSP.peakBoostAndRecommendedPreamp(for: cut).recommendedPreampDb, 0)
    }

    /// Damaged bytes in a 32-bit float file are often read as numbers like 1e38. They must not roar on in the filters.
    func testAHugeBrokenSampleDoesNotRingOnInTheFilters() {
        let equalizer = EqualizerDSP(sampleRate: 48_000)
        equalizer.graphicGainsDb = [12, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        equalizer.isEnabled = true
        let crossfeed = CrossfeedDSP(preset: .jmeier, sampleRate: 48_000)
        equalizer.resetImmediate()

        for process in [equalizer.processStereo, crossfeed.processStereo] {
            var loudest: Float = 0
            for block in 0..<100 {
                var left = [Float](repeating: 0, count: 512), right = left
                if block == 2 { left[100] = 3e38 }
                process(&left, &right, 512)
                if block > 2 { loudest = max(loudest, (left + right).map(abs).max() ?? 0) }
            }
            XCTAssertLessThan(loudest, 1e-6, "silence after the damaged block must be silent")
        }
    }
}
