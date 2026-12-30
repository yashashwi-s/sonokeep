import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
import SonoKeepCore

final class AudioMeterDetectorTests: XCTestCase {
    private func sine(rate: Int, milliseconds: Int) -> [Float] {
        let amplitude = sqrt(2.0) * pow(10.0, -18.0 / 20)
        let step = 2 * Double.pi * 1000 / Double(rate)
        return (0..<(rate * milliseconds / 1000)).map { Float(amplitude * sin(step * Double($0))) }
    }

    func testCalibratedSineStepDeflectionOvershootAndSilence() {
        for rate in [44_100, 48_000, 96_000, 192_000] {
            var detector = AudioMeterDetector(sampleRate: Double(rate))
            let tone = sine(rate: rate, milliseconds: 300)
            let attack = detector.process(left: tone, right: tone)
            XCTAssertEqual(pow(10.0, Double(attack.leftVU) / 20), 0.99, accuracy: 0.005)
            XCTAssertEqual(attack.rightVU, 0, accuracy: 0.15)
            let extra = sine(rate: rate, milliseconds: 100)
            let overshoot = detector.process(left: extra, right: extra)
            XCTAssertEqual(pow(10.0, Double(overshoot.leftVU) / 20), 1.0125, accuracy: 0.004)
            let silence = [Float](repeating: 0, count: rate)
            let rest = detector.process(left: silence, right: silence)
            XCTAssertLessThan(rest.leftVU, -75)
            XCTAssertLessThan(rest.rightVU, -75)
            XCTAssertEqual(rest.leftSamplePeakDB, -60)
        }
    }

    func testAmplitudeScaleAndStereoIndependence() {
        var detector = AudioMeterDetector(sampleRate: 48_000)
        let tone = sine(rate: 48_000, milliseconds: 1000)
        let frame = detector.process(left: tone, right: tone.map { $0 / 2 })
        XCTAssertEqual(frame.leftVU, 0, accuracy: 0.03)
        XCTAssertEqual(frame.rightVU, -6.0206, accuracy: 0.03)
        XCTAssertEqual(frame.leftSamplePeakDB - frame.rightSamplePeakDB, 6.0206, accuracy: 0.001)
        XCTAssertEqual(AudioTelemetrySnapshot.vuDeflectionAngle(vu: -120), -50)
        XCTAssertEqual(AudioTelemetrySnapshot.vuDeflectionAngle(vu: 0), 20.79458, accuracy: 0.0001)
        XCTAssertEqual(AudioTelemetrySnapshot.vuDeflectionAngle(vu: 3), 50)
        XCTAssertEqual(AudioTelemetrySnapshot.vuDeflectionAngle(vu: 20), 50)
    }

    func testSampleClockHoldDecayOverloadLatchAndReset() {
        var detector = AudioMeterDetector(sampleRate: 48_000)
        let impulse = detector.process(left: [-1], right: [0.5])
        XCTAssertEqual(impulse.leftSamplePeakDB, 0)
        XCTAssertEqual(impulse.rightSamplePeakDB, -6.0206, accuracy: 0.001)
        XCTAssertTrue(impulse.leftOverload)
        XCTAssertFalse(impulse.rightOverload)

        let second = [Float](repeating: 0, count: 48_000)
        let held = detector.process(left: second, right: second)
        XCTAssertEqual(held.leftSamplePeakDB, -60)
        XCTAssertEqual(held.leftHeldSamplePeakDB, 0)
        XCTAssertEqual(held.rightHeldSamplePeakDB, -6.0206, accuracy: 0.001)
        let decayed = detector.process(left: second, right: second)
        XCTAssertEqual(decayed.leftHeldSamplePeakDB, -20, accuracy: 0.001)
        XCTAssertEqual(decayed.rightHeldSamplePeakDB, -26.0206, accuracy: 0.001)
        XCTAssertTrue(decayed.leftOverload)
        detector.resetPeaks()
        XCTAssertEqual(detector.snapshot.leftHeldSamplePeakDB, -60)
        XCTAssertFalse(detector.snapshot.leftOverload)
        let threshold = detector.process(left: [0.989], right: [-0.988])
        XCTAssertTrue(threshold.leftOverload)
        XCTAssertFalse(threshold.rightOverload)
    }

    func testDetectorTimingIsIndependentOfBlockSize() {
        var whole = AudioMeterDetector(sampleRate: 48_000)
        var split = whole
        var signal = sine(rate: 48_000, milliseconds: 1700)
        signal[1] = 1
        whole.process(left: signal, right: signal)
        for start in stride(from: 0, to: signal.count, by: 137) {
            let part = Array(signal[start..<min(start + 137, signal.count)])
            split.process(left: part, right: part)
        }
        XCTAssertEqual(whole.snapshot.leftVU, split.snapshot.leftVU)
        XCTAssertEqual(whole.snapshot.rightHeldSamplePeakDB, split.snapshot.rightHeldSamplePeakDB)
        XCTAssertTrue(split.snapshot.leftOverload)
    }

    private func push(_ samples: [Float], to tap: AudioTelemetryTap, dop: Bool = false) {
        samples.withUnsafeBufferPointer { buffer in
            tap.pushAudioThread(left: buffer.baseAddress!, right: buffer.baseAddress!,
                                frameCount: buffer.count, sampleRate: 48_000, isDoP: dop)
        }
    }

    func testTapMeasuresDiscardedFFTWindowAndWrappedRingAndExcludesDoP() {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        push(Array(repeating: 0, count: AudioTelemetryTap.ringCapacityFrames - 8), to: tap)
        _ = tap.pollFrame(isPlaying: true)
        var signal = [Float](repeating: 0, count: AudioTelemetryTap.fftSize * 3)
        signal[2] = -1
        push(signal, to: tap)
        let result = tap.pollFrame(isPlaying: true)
        XCTAssertEqual(result.leftSamplePeakDB, 0)
        XCTAssertTrue(result.leftOverload)
        XCTAssertEqual(result.spectrum48.max(), 0)
        tap.resetPeaks()
        XCTAssertFalse(tap.pollFrame(isPlaying: true).leftOverload)
        push([1], to: tap)
        tap.requestFlush()
        push([0.5], to: tap)
        XCTAssertEqual(tap.pollFrame(isPlaying: true).leftSamplePeakDB, -6.0206, accuracy: 0.001)
        push([1], to: tap, dop: true)
        let unavailable = tap.pollFrame(isPlaying: true)
        XCTAssertFalse(unavailable.isAvailable)
        XCTAssertFalse(unavailable.leftOverload)
        push([0], to: tap)
        XCTAssertEqual(tap.pollFrame(isPlaying: true).leftHeldSamplePeakDB, -60)
    }

    @MainActor
    func testLateSubscriberAlsoReceivesDoPExclusion() async {
        let tap = AudioTelemetryTap()
        let distributor = tap.distributor
        push([1], to: tap, dop: true)
        let initial = expectation(description: "DoP unavailable")
        var received = false
        let a = distributor.addObserver { frame in
            if !frame.isAvailable && !received {
                received = true
                initial.fulfill()
            }
        }
        await fulfillment(of: [initial], timeout: timeLimit(10))
        let late = expectation(description: "Late subscriber receives DoP status")
        let b = distributor.addObserver { frame in
            XCTAssertFalse(frame.isAvailable)
            XCTAssertFalse(frame.leftOverload)
            XCTAssertNotNil(frame.unavailableReason)
            late.fulfill()
        }
        await fulfillment(of: [late], timeout: timeLimit(10))
        distributor.removeObserver(a)
        distributor.removeObserver(b)
    }

    @MainActor
    func testDistributorSharesOneConsumerAndStopsWithLastObserver() async {
        let tap = AudioTelemetryTap()
        let distributor = tap.distributor
        XCTAssertTrue(distributor === tap.distributor)
        XCTAssertFalse(distributor.isRunning)
        let both = expectation(description: "Both observers received the impulse")
        both.expectedFulfillmentCount = 2
        var first: AudioMeterSnapshot?
        var second: AudioMeterSnapshot?
        let a = distributor.addObserver { frame in
            if frame.leftOverload && first == nil {
                first = frame
                both.fulfill()
            }
        }
        let b = distributor.addObserver { frame in
            if frame.leftOverload && second == nil {
                second = frame
                both.fulfill()
            }
        }
        XCTAssertTrue(tap.isObserverActive)
        XCTAssertTrue(distributor.isRunning)
        XCTAssertEqual(distributor.observerCount, 2)
        push([1], to: tap)
        // A legacy polling view cannot steal the impulse from subscribers.
        _ = tap.pollFrame(isPlaying: true)
        await fulfillment(of: [both], timeout: timeLimit(10))
        XCTAssertEqual(first, second)
        XCTAssertEqual(first?.leftSamplePeakDB, 0)
        distributor.removeObserver(a)
        distributor.removeObserver(a)
        XCTAssertTrue(tap.isObserverActive)
        XCTAssertEqual(distributor.observerCount, 1)
        distributor.resetPeaks()
        XCTAssertFalse(distributor.latestSnapshot.leftOverload)
        distributor.removeObserver(b)
        XCTAssertFalse(tap.isObserverActive)
        XCTAssertFalse(distributor.isRunning)
        XCTAssertEqual(distributor.observerCount, 0)
        push([1], to: tap)
        XCTAssertFalse(tap.pollFrame(isPlaying: true).leftOverload)
    }

    /// A page on a television keeps the meters measured while the music is paused, for hours.
    @MainActor
    func testMetersAreMeasuredLessOftenWhileNothingPlays() async throws {
        let tap = AudioTelemetryTap()
        let distributor = tap.distributor
        var frames: [AudioMeterSnapshot] = []
        let token = distributor.addObserver { frames.append($0) }
        push([1], to: tap)
        await eventually { frames.contains { $0.leftOverload } }
        XCTAssertFalse(distributor.isSlowForTesting)
        await eventually { distributor.isSlowForTesting }
        XCTAssertTrue(distributor.isSlowForTesting)

        // Another page gets what is known at once, and the first new sound brings the full pace back.
        var late: [AudioMeterSnapshot] = []
        let second = distributor.addObserver { late.append($0) }
        await eventually { !late.isEmpty }
        XCTAssertFalse(late.isEmpty)
        frames = []
        push([0.5], to: tap)
        await eventually { !distributor.isSlowForTesting && frames.contains { $0.leftSamplePeakDB > -7 } }
        XCTAssertFalse(distributor.isSlowForTesting)
        XCTAssertTrue(frames.contains { $0.leftSamplePeakDB > -7 })
        distributor.removeObserver(token)
        distributor.removeObserver(second)
        XCTAssertFalse(distributor.isRunning)
    }

    // MARK: - Wave H stereo field: phase correlation, balance and goniometer

    private func tone(rate: Int, seconds: Double, phase: Double = 0, amplitude: Double = 0.5) -> [Float] {
        let step = 2 * Double.pi * 1000 / Double(rate)
        return (0..<Int(Double(rate) * seconds)).map { Float(amplitude * sin(step * Double($0) + phase)) }
    }

    func testPhaseCorrelationMonoInvertedQuadratureAndSilence() {
        for rate in [44_100, 48_000, 96_000] {
            let l = tone(rate: rate, seconds: 1)
            var mono = AudioMeterDetector(sampleRate: Double(rate))
            XCTAssertEqual(mono.process(left: l, right: l).phaseCorrelation, 1, accuracy: 1e-5)

            var inverted = AudioMeterDetector(sampleRate: Double(rate))
            XCTAssertEqual(inverted.process(left: l, right: l.map { -$0 }).phaseCorrelation, -1, accuracy: 1e-5)

            var quadrature = AudioMeterDetector(sampleRate: Double(rate))
            let shifted = tone(rate: rate, seconds: 1, phase: .pi / 2)
            XCTAssertEqual(quadrature.process(left: l, right: shifted).phaseCorrelation, 0, accuracy: 0.02)

            var silent = AudioMeterDetector(sampleRate: Double(rate))
            let zeros = [Float](repeating: 0, count: rate)
            let rest = silent.process(left: zeros, right: zeros)
            XCTAssertEqual(rest.phaseCorrelation, 0)
            XCTAssertEqual(rest.stereoBalance, 0)
            XCTAssertTrue(rest.goniometerPoints.allSatisfy { $0 == .origin })
        }
        // Scaling one channel does not change correlation; one dead channel reads 0.
        var scaled = AudioMeterDetector(sampleRate: 48_000)
        let l = tone(rate: 48_000, seconds: 0.5)
        XCTAssertEqual(scaled.process(left: l, right: l.map { $0 * 0.25 }).phaseCorrelation, 1, accuracy: 1e-5)
        var oneSided = AudioMeterDetector(sampleRate: 48_000)
        XCTAssertEqual(oneSided.process(left: l, right: [Float](repeating: 0, count: l.count)).phaseCorrelation, 0)

        // Astra M2 regression: DC-offset anti-phase signals must still read -1.0 (true mean-centered Pearson correlation).
        var dcInverted = AudioMeterDetector(sampleRate: 48_000)
        let dcL = tone(rate: 48_000, seconds: 1.5).map { $0 * 0.2 + 0.5 }
        let dcR = tone(rate: 48_000, seconds: 1.5).map { -$0 * 0.2 + 0.5 }
        XCTAssertEqual(dcInverted.process(left: dcL, right: dcR).phaseCorrelation, -1.0, accuracy: 0.02)
    }

    func testPhaseCorrelationIsSmoothedBlockIndependentAndSettlesAfterSignal() {
        let l = tone(rate: 48_000, seconds: 1)
        var whole = AudioMeterDetector(sampleRate: 48_000)
        var split = whole
        whole.process(left: l, right: l.map { -$0 })
        for start in stride(from: 0, to: l.count, by: 509) {
            let part = Array(l[start..<min(start + 509, l.count)])
            split.process(left: part, right: part.map { -$0 })
        }
        XCTAssertEqual(whole.phaseCorrelation, split.phaseCorrelation, accuracy: 1e-6)
        XCTAssertEqual(whole.stereoBalance, split.stereoBalance, accuracy: 1e-6)

        // Switching from inverted to mono moves the reading through zero, not instantly.
        let short = Array(l.prefix(480)) // 10 ms
        let moving = whole.process(left: short, right: short).phaseCorrelation
        XCTAssertGreaterThan(moving, -1)
        XCTAssertLessThan(moving, 1)

        // Three seconds of digital silence decays the moments below the gate.
        let zeros = [Float](repeating: 0, count: 48_000 * 3)
        XCTAssertEqual(whole.process(left: zeros, right: zeros).phaseCorrelation, 0)

        var paused = AudioMeterDetector(sampleRate: 48_000)
        paused.process(left: l, right: l)
        for _ in 0..<40 { paused.relaxStereoField() }
        XCTAssertEqual(paused.phaseCorrelation, 0)
        XCTAssertTrue(paused.goniometerPoints.isEmpty)
    }

    func testStereoBalance() {
        let l = tone(rate: 48_000, seconds: 1)
        var centred = AudioMeterDetector(sampleRate: 48_000)
        XCTAssertEqual(centred.process(left: l, right: l).stereoBalance, 0, accuracy: 1e-5)
        var leftHeavy = AudioMeterDetector(sampleRate: 48_000)
        XCTAssertEqual(leftHeavy.process(left: l, right: l.map { $0 / 2 }).stereoBalance, -1.0 / 3, accuracy: 1e-4)
        var hardRight = AudioMeterDetector(sampleRate: 48_000)
        XCTAssertEqual(hardRight.process(left: [Float](repeating: 0, count: l.count), right: l).stereoBalance, 1, accuracy: 1e-6)
    }

    func testGoniometerRotationAndDownsampling() {
        let r = Float(0.70710678)
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: 0.5), StereoVectorPoint(x: 0, y: 2 * 0.5 * r))
        XCTAssertEqual(StereoVectorPoint(left: 0.5, right: -0.5), StereoVectorPoint(x: 2 * 0.5 * r, y: 0))
        XCTAssertEqual(StereoVectorPoint(left: 1, right: 0).x, r, accuracy: 1e-7)
        XCTAssertEqual(StereoVectorPoint(left: 1, right: 0).y, r, accuracy: 1e-7)
        XCTAssertEqual(StereoVectorPoint(left: 0, right: 1).x, -r, accuracy: 1e-7)
        XCTAssertEqual(StereoVectorPoint(left: 1, right: 1), StereoVectorPoint(x: 0, y: 1)) // 1.414 clamped
        XCTAssertEqual(StereoVectorPoint(left: -1, right: 1), StereoVectorPoint(x: -1, y: 0))
        XCTAssertEqual(StereoVectorPoint(left: .nan, right: .infinity), .origin)

        var detector = AudioMeterDetector(sampleRate: 48_000)
        let l = tone(rate: 48_000, seconds: 0.1)
        let mono = detector.process(left: l, right: l)
        XCTAssertEqual(mono.goniometerPoints.count, AudioMeterDetector.goniometerCapacity)
        XCTAssertTrue(mono.goniometerPoints.allSatisfy { abs($0.x) < 1e-7 && abs($0.y) <= 0.5 * 2 * r + 1e-6 })
        XCTAssertEqual(mono.goniometerPoints.first?.y ?? 1, 0, accuracy: 1e-7) // sin(0)
        let inverted = detector.process(left: l, right: l.map { -$0 })
        XCTAssertTrue(inverted.goniometerPoints.allSatisfy { abs($0.y) < 1e-7 })

        // Short blocks publish one point per sample, in order; empty blocks keep the last points.
        let tiny = detector.process(left: [0.1, 0.2, 0.3], right: [0, 0, 0])
        XCTAssertEqual(tiny.goniometerPoints, [0.1, 0.2, 0.3].map { StereoVectorPoint(left: $0, right: 0) })
        XCTAssertEqual(detector.process(left: [], right: []).goniometerPoints.count, 3)
        XCTAssertEqual(AudioTelemetryFrame.silent.goniometerPoints, [])
        XCTAssertEqual(AudioTelemetryFrame.silent.phaseCorrelation, 0)
        XCTAssertEqual(AudioTelemetryFrame.unavailable(reason: "x").stereoBalance, 0)
    }

    func testTapPublishesStereoFieldOnFrame() {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }
        let l = tone(rate: 48_000, seconds: 0.05)
        let inverted = l.map { -$0 }
        l.withUnsafeBufferPointer { left in
            inverted.withUnsafeBufferPointer { right in
                tap.pushAudioThread(left: left.baseAddress!, right: right.baseAddress!,
                                    frameCount: l.count, sampleRate: 48_000, isDoP: false)
            }
        }
        let frame = tap.pollFrame(isPlaying: true)
        XCTAssertEqual(frame.phaseCorrelation, -1, accuracy: 1e-5)
        XCTAssertEqual(frame.stereoBalance, 0, accuracy: 1e-5)
        XCTAssertEqual(frame.goniometerPoints.count, 64)
        XCTAssertTrue(frame.goniometerPoints.allSatisfy { abs($0.y) < 1e-6 })
    }
}
