import Foundation
import XCTest
@testable import SonoKeepAudio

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
        await fulfillment(of: [initial], timeout: 2)
        let late = expectation(description: "Late subscriber receives DoP status")
        let b = distributor.addObserver { frame in
            XCTAssertFalse(frame.isAvailable)
            XCTAssertFalse(frame.leftOverload)
            XCTAssertNotNil(frame.unavailableReason)
            late.fulfill()
        }
        await fulfillment(of: [late], timeout: 2)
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
        await fulfillment(of: [both], timeout: 2)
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
}
