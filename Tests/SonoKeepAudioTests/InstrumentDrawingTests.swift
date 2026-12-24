import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class InstrumentDrawingTests: XCTestCase {
    func testWholeCurveEqualsPointByPoint() {
        let equalizer = EqualizerDSP(sampleRate: 48_000)
        let points = EQPlotGeometry.logarithmicFrequencies(count: 141, sampleRate: 48_000)
        XCTAssertEqual(equalizer.combinedMagnitudeResponseDb(atFrequenciesHz: points).map { abs($0) }.max() ?? 1, 0, accuracy: 1e-12)

        equalizer.isEnabled = true
        equalizer.preampDb = -4
        equalizer.graphicGainsDb = [3, 0, -2, 0, 5, 0, 0, 1, -6, 2]
        equalizer.parametricBands = [
            EQBand(frequencyHz: 90, gainDb: 5, q: 0.7, filterType: .lowShelf),
            EQBand(frequencyHz: 1_000, gainDb: 12, q: 2, isEnabled: false),
            EQBand(frequencyHz: 12_000, gainDb: 0, q: 0.7, filterType: .lowPass)
        ]
        equalizer.headphoneProfile = HeadphoneProfile(id: "test", name: "Test", manufacturer: "", preampDb: -3,
                                                      bands: [EQBand(frequencyHz: 3_000, gainDb: -5, q: 1.5)])
        for enabled in [true, false] {
            equalizer.isEnabled = enabled
            // The deck's own analysis is the reference: both draw the same equalizer.
            let deck = equalizer.makeResponseSnapshot(sampleCount: 141)
            let curve = equalizer.combinedMagnitudeResponseDb(atFrequenciesHz: deck.frequenciesHz)
            for (index, hz) in deck.frequenciesHz.enumerated() {
                XCTAssertEqual(curve[index], deck.magnitudeDb[index], accuracy: 1e-9, "\(hz) Hz")
                XCTAssertEqual(curve[index], equalizer.combinedMagnitudeResponseDb(atFrequencyHz: hz), accuracy: 1e-12)
            }
        }
    }

    func testHistoryTakesEachMeasuredFrameOnce() async {
        await MainActor.run {
            let history = InstrumentHistory()
            var frame = AudioTelemetryFrame.silent
            frame.spectrum48 = Array(repeating: 0.5, count: 48)
            frame.momentaryLUFS = -20
            frame.truePeakRightDBTP = -3
            for _ in 0..<3 { history.add(frame) }
            history.add(.unavailable(reason: "none"))
            XCTAssertEqual(history.spectrogram.count, 3)
            XCTAssertEqual(history.spectrogram.latest, frame.spectrum48)
            XCTAssertEqual(history.loudness.orderedSamples.map(\.truePeakDBTP), [-3, -3, -3])
            history.resetLoudness()
            XCTAssertEqual(history.loudness.orderedSamples.count, 0)
            XCTAssertEqual(history.spectrogram.count, 3)
            history.reset()
            XCTAssertTrue(history.spectrogram.isEmpty)
        }
    }
}
