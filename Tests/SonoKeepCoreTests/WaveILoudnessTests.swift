import Foundation
import XCTest
@testable import SonoKeepCore

final class WaveILoudnessTests: XCTestCase {

    // MARK: - StudioStageStyle.jogDisc & StudioMeterFace.nagraSilver

    func testNewStageAndMeterFaceEntitlementAndCodableParity() throws {
        XCTAssertEqual(StudioStageStyle.jogDisc.displayName, "Machined Disc")
        XCTAssertEqual(StudioStageStyle.jogDisc.systemImage, "record.circle")
        XCTAssertFalse(StudioStageStyle.jogDisc.summary.isEmpty)
        XCTAssertTrue(StudioStageStyle.jogDisc.isStudioPass)
        XCTAssertEqual(StudioStageStyle.allCases.last, .jogDisc)
        XCTAssertEqual(StudioStageStyle(rawValue: "jogDisc"), .jogDisc)

        XCTAssertEqual(StudioMeterFace.nagraSilver.displayName, "Field Silver")
        XCTAssertEqual(StudioMeterFace.nagraSilver.summary, "Brushed silver dial from a portable tape recorder")
        XCTAssertTrue(StudioMeterFace.nagraSilver.isStudioPass)
        XCTAssertEqual(StudioMeterFace.allCases.last, .nagraSilver)
        XCTAssertEqual(StudioMeterFace(rawValue: "nagraSilver"), .nagraSilver)

        let paid = StudioAppearancePreferences(stageStyle: .jogDisc, meterFace: .nagraSilver)
        let profile = StudioProfileDocument(name: "Wave I", sharedAppearance: paid)
        let decoded = try JSONDecoder().decode(StudioProfileDocument.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded.sharedAppearance.stageStyle, .jogDisc)
        XCTAssertEqual(decoded.sharedAppearance.meterFace, .nagraSilver)
        XCTAssertEqual(decoded.paidFeatures(for: .macOS), [.stageStyle, .meterFace])
        XCTAssertEqual(decoded.paidFeatures(for: .iOS), [.stageStyle, .meterFace])

        let free = paid.resolvedForEntitlement(hasStudioPass: false)
        XCTAssertEqual(free.stageStyle, .standard)
        XCTAssertEqual(free.meterFace, .standard)
        XCTAssertTrue(free.usedStudioPassFeatures.isEmpty)
    }

    // MARK: - LoudnessTelemetrySample & LoudnessHistoryBuffer

    func testLoudnessHistoryBufferRingOrderSanitizationAndReset() throws {
        var buffer = LoudnessHistoryBuffer(maxFrames: 4)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertFalse(buffer.isFull)
        XCTAssertNil(buffer.latest)

        buffer.append(LoudnessTelemetrySample(momentaryLUFS: -18, shortTermLUFS: -19, truePeakDBTP: -1.5))
        buffer.append(LoudnessTelemetrySample(momentaryLUFS: .nan, shortTermLUFS: .infinity, truePeakDBTP: -.infinity))
        buffer.append(LoudnessTelemetrySample(momentaryLUFS: -14, shortTermLUFS: -15, truePeakDBTP: 0.2))
        buffer.append(LoudnessTelemetrySample(momentaryLUFS: -12, shortTermLUFS: -13, truePeakDBTP: -0.4))
        XCTAssertTrue(buffer.isFull)

        // Evicts oldest (-18) on 5th append
        buffer.append(LoudnessTelemetrySample(momentaryLUFS: -10, shortTermLUFS: -11, truePeakDBTP: -0.1))
        let ordered = buffer.orderedSamples
        XCTAssertEqual(ordered.count, 4)
        XCTAssertEqual(ordered[0], LoudnessTelemetrySample(momentaryLUFS: -70, shortTermLUFS: -70, truePeakDBTP: -96))
        XCTAssertEqual(ordered[1].momentaryLUFS, -14)
        XCTAssertEqual(ordered[2].momentaryLUFS, -12)
        XCTAssertEqual(ordered[3].momentaryLUFS, -10)
        XCTAssertEqual(buffer.latest, ordered.last)

        let encoded = try JSONEncoder().encode(ordered[0])
        let decoded = try JSONDecoder().decode(LoudnessTelemetrySample.self, from: encoded)
        XCTAssertEqual(decoded, ordered[0])

        buffer.reset()
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertNil(buffer.latest)
        XCTAssertTrue(buffer.orderedSamples.isEmpty)
    }

    func testLoudnessTargetReferenceValues() {
        XCTAssertEqual(LoudnessTargetReference.replayGain18.targetLUFS, -18.0)
        XCTAssertEqual(LoudnessTargetReference.streaming14.targetLUFS, -14.0)
        XCTAssertEqual(LoudnessTargetReference.ebuR128.targetLUFS, -23.0)
        XCTAssertEqual(LoudnessTargetReference.appleSoundCheck16.targetLUFS, -16.0)
        XCTAssertTrue(LoudnessTargetReference.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    // MARK: - JogDiscGeometry

    func testJogDiscGeometryRotationCounterAndScrubClamping() {
        let rpm = 33.333333333333336
        let start = JogDiscGeometry(elapsedSeconds: 0, durationSeconds: 180)
        XCTAssertEqual(start.discAngleRadians, 0, accuracy: 1e-12)
        XCTAssertEqual(start.dimpleAngleRadians, 0, accuracy: 1e-12)
        XCTAssertEqual(start.progressFraction, 0, accuracy: 1e-12)
        XCTAssertEqual(start.counterText, "00:00.0")

        // One full revolution at 33.333... RPM takes 1.8 seconds
        let oneRev = JogDiscGeometry(elapsedSeconds: 1.8, durationSeconds: 180, rpm: rpm)
        XCTAssertEqual(oneRev.discAngleRadians, 2.0 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(oneRev.dimpleAngleRadians, 0, accuracy: 1e-9)
        XCTAssertEqual(oneRev.progressFraction, 0.01, accuracy: 1e-12)
        XCTAssertEqual(oneRev.counterText, "00:01.8")

        let mid = JogDiscGeometry(elapsedSeconds: 65.34, durationSeconds: 130.68)
        XCTAssertEqual(mid.counterText, "01:05.3")
        XCTAssertEqual(mid.progressFraction, 0.5, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(mid.dimpleAngleRadians, 0)
        XCTAssertLessThan(mid.dimpleAngleRadians, 2.0 * Double.pi)

        // Unknown / invalid inputs stay safe
        let invalid = JogDiscGeometry(elapsedSeconds: .nan, durationSeconds: -5)
        XCTAssertEqual(invalid.discAngleRadians, 0)
        XCTAssertEqual(invalid.progressFraction, 0)
        XCTAssertEqual(invalid.counterText, "00:00.0")

        // Clockwise scrubs forward, counter-clockwise scrubs backward, clamped cleanly
        let fwd = JogDiscGeometry.seekTarget(currentSeconds: 30, durationSeconds: 100, angularDeltaRadians: .pi, secondsPerRevolution: 6.0)
        XCTAssertEqual(fwd, 33.0, accuracy: 1e-9)
        let back = JogDiscGeometry.seekTarget(currentSeconds: 30, durationSeconds: 100, angularDeltaRadians: -2.0 * .pi, secondsPerRevolution: 6.0)
        XCTAssertEqual(back, 24.0, accuracy: 1e-9)
        XCTAssertEqual(JogDiscGeometry.seekTarget(currentSeconds: 2, durationSeconds: 100, angularDeltaRadians: -10 * .pi), 0)
        XCTAssertEqual(JogDiscGeometry.seekTarget(currentSeconds: 98, durationSeconds: 100, angularDeltaRadians: 10 * .pi), 100)
        XCTAssertEqual(JogDiscGeometry.seekTarget(currentSeconds: 10, durationSeconds: 0, angularDeltaRadians: .pi), 0)
    }

    // MARK: - CrossfeedFrequencyCurve

    func testCrossfeedFrequencyCurveMonotonicityAndILD() {
        let curve = CrossfeedFrequencyCurve.compute(
            cutoffHz: CrossfeedPreset.default.cutoffHz,
            feedLevelDb: CrossfeedPreset.default.feedLevelDb,
            pointCount: 64
        )
        XCTAssertEqual(curve.count, 64)
        XCTAssertEqual(curve.first?.frequencyHz ?? 0, 20.0, accuracy: 1e-6)
        XCTAssertEqual(curve.last?.frequencyHz ?? 0, 20_000.0, accuracy: 1e-3)

        // Contralateral magnitude strictly decreases as frequency rises
        for i in 1..<curve.count {
            XCTAssertGreaterThan(curve[i].frequencyHz, curve[i - 1].frequencyHz)
            XCTAssertLessThan(curve[i].contralateralDB, curve[i - 1].contralateralDB)
            XCTAssertGreaterThanOrEqual(curve[i].ipsilateralDB, curve[i - 1].ipsilateralDB - 1e-9)
        }

        // Exact CrossfeedDSP DC limits for 700 Hz / 4.5 dB @ 48 kHz: Direct ≈ -4.06 dB, Crossfeed ≈ -8.56 dB, ILD ≈ 4.50 dB
        let bass = curve[0]
        XCTAssertEqual(bass.ipsilateralDB, -4.06, accuracy: 0.06)
        XCTAssertEqual(bass.contralateralDB, -8.56, accuracy: 0.06)
        XCTAssertEqual(bass.ildDB, 4.50, accuracy: 0.08)

        // Above the crossover the direct sound settles just under 2 dB down. That keeps a centred voice even in tone.
        let treblePoint = curve.min(by: { abs($0.frequencyHz - 10_000) < abs($1.frequencyHz - 10_000) })!
        XCTAssertEqual(treblePoint.ipsilateralDB, -1.95, accuracy: 0.02)
        XCTAssertGreaterThan(treblePoint.ildDB, 20.0)
        XCTAssertEqual(treblePoint.ildDB, treblePoint.ipsilateralDB - treblePoint.contralateralDB, accuracy: 1e-9)

        // Off preset yields flat 0 dB ipsilateral and muted contralateral
        let off = CrossfeedFrequencyCurve.compute(preset: .off, pointCount: 16)
        XCTAssertEqual(off.count, 16)
        XCTAssertTrue(off.allSatisfy { $0.ipsilateralDB == 0 && $0.contralateralDB <= -96 })
    }

    func testJogDiscSegmentDeadzoneNyquistAxisAndCrossfeedSampleRate() {
        // Fast drag segment crossing directly through center spindle triggers deadzone re-anchor
        XCTAssertTrue(JogDiscGeometry.segmentCrossesDeadzone(
            fromX: -45, fromY: 2, toX: 45, toY: -2, deadzoneRadius: 14
        ))
        // Rim scrubbing well outside the spindle does not trigger deadzone
        XCTAssertFalse(JogDiscGeometry.segmentCrossesDeadzone(
            fromX: 60, fromY: -25, toX: 60, toY: 25, deadzoneRadius: 14
        ))
        // Off-center chord missing the circle by a clear margin returns false
        XCTAssertFalse(JogDiscGeometry.segmentCrossesDeadzone(
            fromX: -40, fromY: 25, toX: 40, toY: 25, deadzoneRadius: 14
        ))

        // Waterfall frequency axis matches AudioTelemetryTap's Nyquist ceiling at lower sample rates
        XCTAssertEqual(SpectrogramFrequencyAxis.maxFrequencyHz(for: 22_050), 11_025, accuracy: 1e-6)
        let lowRateTicks = SpectrogramFrequencyAxis.ticks(sampleRate: 22_050, compact: false)
        XCTAssertEqual(lowRateTicks.first?.label, "11 kHz")
        XCTAssertEqual(lowRateTicks.first?.fraction, 1.0)
        XCTAssertEqual(lowRateTicks.last?.label, "28 Hz")
        XCTAssertEqual(lowRateTicks.last?.fraction, 0.0)
        XCTAssertTrue(lowRateTicks.allSatisfy { $0.frequencyHz <= 11_025.0 })

        let standardTicks = SpectrogramFrequencyAxis.ticks(sampleRate: 48_000, compact: false)
        XCTAssertEqual(standardTicks.first?.label, "20 kHz")
        let oneK = try! XCTUnwrap(standardTicks.first(where: { $0.frequencyHz == 1_000.0 }))
        XCTAssertEqual(oneK.fraction, log(1_000.0 / 28.0) / log(20_000.0 / 28.0), accuracy: 1e-9)

        // Crossfeed digital curve reflects sample rate differences accurately near treble
        let curve44 = CrossfeedFrequencyCurve.compute(preset: .default, pointCount: 64, sampleRate: 44_100)
        let curve96 = CrossfeedFrequencyCurve.compute(preset: .default, pointCount: 64, sampleRate: 96_000)
        XCTAssertNotEqual(curve44.last!.ipsilateralDB, curve96.last!.ipsilateralDB)
    }
}
