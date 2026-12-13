import Foundation
import XCTest
@testable import SonoKeepAudio

final class AudioTelemetryTapTests: XCTestCase {

    func testZeroOverheadWhenNoObserverRegistered() {
        let tap = AudioTelemetryTap()
        XCTAssertFalse(tap.isObserverActive)

        let left = [Float](repeating: 0.5, count: 512)
        let right = [Float](repeating: 0.5, count: 512)
        left.withUnsafeBufferPointer { lPtr in
            right.withUnsafeBufferPointer { rPtr in
                tap.pushAudioThread(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: 512, sampleRate: 48_000, isDoP: false)
            }
        }
        let frame = tap.pollFrame(isPlaying: true)
        XCTAssertTrue(frame.isAvailable)
        XCTAssertLessThanOrEqual(frame.leftRMSdBFS, -90.0)
    }

    func testSineToneProducesCalibratedRMSAndSpectrumPeak() {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }

        let sr = 48_000.0
        let count = 2048
        let amp: Float = 0.5 // ~ -9.03 dBFS RMS for sine
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let phase = Float(2.0 * Double.pi * 1000.0 * Double(i) / sr)
            left[i] = sinf(phase) * amp
            right[i] = sinf(phase) * (amp * 0.5)
        }

        // Push several windows so 300ms ballistic smoother settles cleanly
        var latest = AudioTelemetryFrame.silent
        for _ in 0..<16 {
            left.withUnsafeBufferPointer { lPtr in
                right.withUnsafeBufferPointer { rPtr in
                    tap.pushAudioThread(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: count, sampleRate: sr, isDoP: false)
                }
            }
            latest = tap.pollFrame(isPlaying: true)
        }

        XCTAssertTrue(latest.isAvailable)
        XCTAssertEqual(latest.spectrum48.count, 48)
        XCTAssertEqual(latest.spectrum24.count, 24)
        // Left is ~6 dB hotter than right
        XCTAssertGreaterThan(latest.leftRMSdBFS, latest.rightRMSdBFS + 4.5)
        XCTAssertGreaterThan(latest.leftRMSdBFS, -12.0)
        XCTAssertLessThan(latest.leftRMSdBFS, -6.0)
        // 1 kHz peak should land in the mid bands (roughly band 20..30), well above band 0
        let maxBand = latest.spectrum48.indices.max(by: { latest.spectrum48[$0] < latest.spectrum48[$1] }) ?? 0
        XCTAssertTrue((18...32).contains(maxBand), "1 kHz sine peaked at unexpected band \(maxBand)")
        XCTAssertGreaterThan(latest.spectrum48[maxBand], 0.55)
    }

    func testDoPModeMarksMetersUnavailableWithoutInspectingPCM() {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }

        let dummy = [Float](repeating: 0.1, count: 256)
        dummy.withUnsafeBufferPointer { ptr in
            tap.pushAudioThread(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 256, sampleRate: 176_400, isDoP: true)
        }
        let frame = tap.pollFrame(isPlaying: true)
        XCTAssertFalse(frame.isAvailable)
        XCTAssertNotNil(frame.unavailableReason)
    }

    func testVUCalibrationReference() {
        // 0 VU = -18 dBFS -> normalized (0 + 20) / 23 = 20 / 23 ≈ 0.8696
        let zeroVU = AudioTelemetryFrame.vuNormalized(fromRMSdBFS: -18.0)
        XCTAssertEqual(zeroVU, 20.0 / 23.0, accuracy: 0.001)
    }
}
