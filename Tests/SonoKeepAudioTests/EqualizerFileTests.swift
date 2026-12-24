import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Equalizer files from other programs against Equalizer APO's own formulas (BiQuad.cpp), written down here a second time.
final class EqualizerFileTests: XCTestCase {
    private enum Width { case q(Double), octaves(Double), slope(Double) }

    private func apo(_ type: EQFilterType, _ hz: Double, _ gain: Double = 0, _ width: Width, corner: Bool = false,
                     at frequency: Double) -> Double {
        let a = pow(10, gain / 40)
        var centre = hz
        if corner {
            let s: Double
            switch width {
            case .slope(let value): s = value
            case .q(let q): s = 1 / ((1 / (q * q) - 2) / (a + 1 / a) + 1)
            case .octaves: s = 1
            }
            let factor = pow(10, abs(gain) / 80 / s)
            centre = type == .lowShelf ? hz * factor : hz / factor
        }
        let w = 2 * Double.pi * centre / 48_000, sn = sin(w), cs = cos(w)
        let alpha: Double
        switch width {
        case .q(let q): alpha = sn / (2 * q)
        case .octaves(let n): alpha = sn * sinh(log(2.0) / 2 * n * w / sn)
        case .slope(let s): alpha = sn / 2 * sqrt((a + 1 / a) * (1 / s - 1) + 2)
        }
        // A shelf with this alpha is the same as one with Q = sin(w) / (2 alpha).
        return BiquadCoefficients.design(type: type, frequencyHz: centre, sampleRate: 48_000, gainDb: gain, q: sn / (2 * alpha))
            .magnitudeResponseDb(atFrequencyHz: frequency, sampleRate: 48_000)
    }

    private let frequencies = stride(from: 0.0, through: 1.0, by: 0.01).map { 20 * pow(1_000, $0) }

    private func curve(_ profile: EqualizerAPOParsedProfile, _ hz: Double) -> Double {
        EQPlotGeometry.combinedMagnitudeDB(bands: profile.bands, preampDb: profile.preampDb, at: hz)
    }

    func testFilterLinesSoundAsInEqualizerAPO() {
        let lines: [(String, (Double) -> Double)] = [
            ("ON PK Fc 1,000 Hz Gain 6.0 dB Q 2.00", { self.apo(.peaking, 1_000, 6, .q(2), at: $0) }),
            ("ON PK Fc 1\u{A0}250 Hz Gain -6,0 dB Q 2,00", { self.apo(.peaking, 1_250, -6, .q(2), at: $0) }),
            ("ON PK Fc 105,5 Hz Gain 6 dB Q 2", { self.apo(.peaking, 105.5, 6, .q(2), at: $0) }),
            ("ON PK Fc 1.5kHz Gain 6dB Q 2", { self.apo(.peaking, 1_500, 6, .q(2), at: $0) }),
            ("ON Modal Fc 100 Hz Gain 3.0 dB Q 5.41 T60 target 100 ms", { self.apo(.peaking, 100, 3, .q(5.41), at: $0) }),
            ("ON PEQ Fc 9000 Hz Gain 8 dB BW Oct 1.5", { self.apo(.peaking, 9_000, 8, .octaves(1.5), at: $0) }),
            ("ON LS Fc 300 Hz Gain 5.0 dB", { self.apo(.lowShelf, 300, 5, .slope(0.9), at: $0) }),
            ("ON HSC Fc 3000 Hz Gain -12 dB", { self.apo(.highShelf, 3_000, -12, .slope(0.9), at: $0) }),
            ("ON LS 6dB Fc 50.0 Hz Gain 7.2 dB", { self.apo(.lowShelf, 50, 7.2, .slope(0.5), corner: true, at: $0) }),
            ("ON HS 12dB Fc 500 Hz Gain 5.0 dB", { self.apo(.highShelf, 500, 5, .slope(1), corner: true, at: $0) }),
            ("ON LSC 10.8 dB Fc 300 Hz Gain 5.0 dB", { self.apo(.lowShelf, 300, 5, .slope(0.9), at: $0) }),
            ("ON HS Fc 5000 Hz Gain 8 dB Q 0.6", { self.apo(.highShelf, 5_000, 8, .q(0.6), corner: true, at: $0) }),
            ("ON HSC Fc 5000 Hz Gain 8 dB Q 0.6", { self.apo(.highShelf, 5_000, 8, .q(0.6), at: $0) }),
            ("ON LP Fc 8000 Hz", { self.apo(.lowPass, 8_000, 0, .q(0.5.squareRoot()), at: $0) }),
            ("ON NO Fc 800 Hz", { self.apo(.notch, 800, 0, .q(30), at: $0) })
        ]
        for (line, expected) in lines {
            let parsed = EqualizerAPOCodec.parse("Filter Settings file\r\n\r\nFilter 1: \(line)\r\n")
            XCTAssertEqual(parsed.warnings, [], line)
            for hz in frequencies { XCTAssertEqual(curve(parsed, hz), expected(hz), accuracy: 0.01, "\(line) at \(hz) Hz") }
        }
    }

    func testPreampsAddUpAndGraphicCurvesAddToFilters() {
        let parsed = EqualizerAPOCodec.parse("""
        Preamp: -3 dB
        Preamp: -2,5 dB
        Filter: ON PK Fc 1000 Hz Gain 4 dB Q 1
        GraphicEQ: 20 0; 200 0; 20000 -6
        GraphicEQ: 20 2; 20000 2
        """)
        for hz in frequencies {
            let slope = hz < 200 ? 0 : -3 * log10(hz / 200)
            XCTAssertEqual(curve(parsed, hz), -5.5 + 2 + slope + apo(.peaking, 1_000, 4, .q(1), at: hz), accuracy: 0.15, "\(hz) Hz")
        }
    }

    func testLeftAndRightAreNeverMixed() {
        let same = EqualizerAPOCodec.parse("Channel: L\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1\nChannel: R\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1")
        XCTAssertEqual(same.bands.count, 1)
        XCTAssertEqual(same.warnings, [])

        let different = EqualizerAPOCodec.parse("""
        Preamp: -6 dB
        Filter: ON PK Fc 50 Hz Gain 1 dB Q 1
        Channel: L
        Preamp: -1 dB
        Filter: ON PK Fc 100 Hz Gain 3 dB Q 1
        Channel: 2
        Filter: ON PK Fc 200 Hz Gain -4 dB Q 1
        Channel: C LFE
        Filter: ON LP Fc 80 Hz
        """)
        XCTAssertEqual(different.bands.map(\.frequencyHz), [50, 100])
        XCTAssertEqual(different.preampDb, -7, accuracy: 1e-9)
        XCTAssertEqual(different.warnings.count, 1)

        let onlyRight = EqualizerAPOCodec.parse("Channel: R\nFilter: ON PK Fc 200 Hz Gain -4 dB Q 1")
        XCTAssertEqual(onlyRight.bands.map(\.frequencyHz), [200])
        XCTAssertEqual(onlyRight.warnings.count, 1)
    }

    func testWhatCannotBeDoneIsNamed() {
        let filter = "Filter: ON PK Fc 100 Hz Gain 3 dB Q 1\n"
        for line in ["Include: other.txt", "Convolution: room.wav", "Copy: L=R", "Delay: 5 ms", "Filter: ON PK Fc 90 Hz Gain 2 dB",
                     "Filter: ON IIR Order 1 Coefficients 1 0 1 0", "Filter: ON PK Fc 90 Hz Gain `a` dB Q 1"] {
            let parsed = EqualizerAPOCodec.parse(filter + line)
            XCTAssertEqual(parsed.bands.count, 1, line)
            XCTAssertEqual(parsed.warnings.count, 1, line)
            XCTAssertTrue(parsed.warningText.contains(line), parsed.warningText)
        }
        let conditional = EqualizerAPOCodec.parse("If: sampleRate == 44100\n\(filter)Else:\n\(filter)EndIf:\n\(filter)")
        XCTAssertEqual(conditional.bands.count, 1)
        XCTAssertEqual(conditional.warnings.count, 3)

        let devices = EqualizerAPOCodec.parse("Device: Speakers\n\(filter)Device: Headphones\n\(filter)\(filter)Device: all\n\(filter)")
        XCTAssertEqual(devices.bands.count, 2)
        XCTAssertEqual(devices.warnings.count, 1)

        let cut = EqualizerAPOCodec.parse("Preamp: -40 dB\nFilter: ON PK Fc 5 Hz Gain 30 dB Q 200")
        XCTAssertEqual(cut.warnings.count, 4)
        XCTAssertEqual(EqualizerAPOCodec.parse(String(repeating: filter, count: 200)).warnings.count, 1)
    }

    /// AutoEQ writes 127 points, and its curves fall steeply towards 20 kHz.
    func testGraphicCurveOfAHeadphoneIsReached() {
        let points: [(Double, Double)] = [
            (20, -0.2), (36, -0.2), (43, -0.9), (59, -2.6), (87, -4.7), (121, -6.8), (178, -8.2), (400, -6.5), (900, -7),
            (1_250, -7.6), (2_000, -5.6), (3_200, -7.8), (4_287, -4.8), (5_337, -6.5), (6_290, -3.5), (7_018, -2.5),
            (8_738, -1.5), (10_298, -1.7), (12_137, -3.5), (14_305, -6.5), (15_961, -9.1), (17_809, -12.3), (19_871, -16)
        ]
        let text = "GraphicEQ: " + points.map { "\($0.0) \($0.1)" }.joined(separator: "; ")
        let profile = HeadphoneProfile.parseAutoEQText(text, name: "Test")
        for rate in [44_100.0, 48_000, 96_000] {
            for hz in frequencies {
                let next = max(1, points.firstIndex { $0.0 >= hz } ?? points.count)
                var wanted = points[points.count - 1].1
                if next < points.count {
                    let (low, high) = (points[next - 1], points[next])
                    wanted = low.1 + (high.1 - low.1) * log(hz / low.0) / log(high.0 / low.0)
                }
                let heard = EQPlotGeometry.combinedMagnitudeDB(
                    bands: profile?.bands ?? [], preampDb: profile?.preampDb ?? 0, at: hz, sampleRate: rate)
                XCTAssertEqual(heard, wanted, accuracy: hz <= 10_000 ? 0.8 : 2, "\(hz) Hz at \(rate)")
            }
        }
    }

    func testExportedFilesComeBackTheSame() {
        var random = RepeatableRandom()
        for _ in 0..<20 {
            var settings = EQSettings(preampDb: random.between(-12, 0))
            settings.graphicGainsDb = (0..<10).map { _ in random.between(-12, 12) }
            settings.parametricBands = EQFilterType.allCases.map {
                EQBand(frequencyHz: 20 * pow(900, random.between(0, 1)), gainDb: random.between(-12, 12),
                       q: pow(10, random.between(-0.7, 1)), filterType: $0)
            }
            let text = EqualizerAPOExporter.exportText(
                name: "A", preampDb: settings.preampDb, graphicGainsDb: settings.graphicGainsDb, parametricBands: settings.parametricBands)
            let parsed = EqualizerAPOCodec.parse(text)
            XCTAssertEqual(parsed.warnings, [])
            for hz in frequencies {
                let before = EQPlotGeometry.combinedMagnitudeDB(bands: settings.allBandsAsFilters, preampDb: settings.preampDb, at: hz)
                if before > -30 { XCTAssertEqual(curve(parsed, hz), before, accuracy: 0.01, "\(hz) Hz\n\(text)") }
            }
        }
    }
}

private struct RepeatableRandom {
    private var state: UInt64 = 42
    mutating func between(_ low: Double, _ high: Double) -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return low + (high - low) * Double(state >> 11) / Double(1 << 53)
    }
}
