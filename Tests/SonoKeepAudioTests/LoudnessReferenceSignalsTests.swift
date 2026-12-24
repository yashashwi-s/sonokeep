import Foundation
@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeepMetadata
import XCTest

/// The test signals of EBU Tech 3341 (loudness) and 3342 (loudness range) with the results the EBU demands.
/// 3341-2, 3341-3, 3342-2 and 3342-3 are left out here, because they are parts of the others; all ten passed on 25 December.
/// Both meters of the app have to pass: the one behind ReplayGain and the one behind the player and the analysis.
final class LoudnessReferenceSignalsTests: XCTestCase {

    private struct Signal {
        let name: String
        /// Level of each channel in dBFS, and how long it lasts.
        let parts: [(levels: [Double], seconds: Double)]
        var loudness: Double?
        var range: Double?
    }

    private func stereo(_ parts: [(Double, Double)]) -> [(levels: [Double], seconds: Double)] {
        parts.map { ([$0.0, $0.0], $0.1) }
    }

    func testBothMetersPassTheSignalsOfTheEBU() {
        let signals = [
            Signal(name: "3341-1", parts: stereo([(-23, 20)]), loudness: -23),
            Signal(name: "3341-4", parts: stereo([(-72, 10), (-36, 10), (-23, 60), (-36, 10), (-72, 10)]), loudness: -23),
            Signal(name: "3341-5", parts: stereo([(-26, 20), (-20, 20.1), (-26, 20)]), loudness: -23),
            Signal(name: "3341-6", parts: [([-28, -28, -24, -.infinity, -30, -30], 20)], loudness: -23),
            Signal(name: "3342-1", parts: stereo([(-20, 20), (-30, 20)]), range: 10),
            Signal(name: "3342-4", parts: stereo([(-50, 20), (-35, 20), (-20, 20), (-35, 20), (-50, 20)]), range: 15)
        ]
        // The weighting filter is worked out for each rate. A low one keeps the test quick; the tone is 1 kHz in all.
        let rate = 8_000.0
        for signal in signals {
            let channels = signal.parts[0].levels.count
            var forGain = ReplayGainScanner.LoudnessAccumulator(sampleRate: rate, channels: channels)
            var forPlayer = BroadcastLoudnessDetector(sampleRate: rate)
            for part in signal.parts {
                let gains = part.levels.map { Float(pow(10, $0 / 20)) }
                // Whole periods of the tone, so the parts follow each other without a jump.
                let period = (0..<8).map { Float(sin(2 * Double.pi * Double($0) / 8)) }
                let frames = Int(rate * part.seconds)
                let samples = (0..<frames * channels).map { period[($0 / channels) % 8] * gains[$0 % channels] }
                samples.withUnsafeBufferPointer {
                    forGain.consumeInterleaved($0.baseAddress!, frameCount: frames)
                    forPlayer.processInterleaved($0.baseAddress!, frameCount: frames, channels: channels, sampleRate: rate)
                }
            }
            if let loudness = signal.loudness {
                XCTAssertEqual(forGain.finish().trackResult.integratedLUFS, loudness, accuracy: 0.1, signal.name)
                XCTAssertEqual(Double(forPlayer.integratedLUFS), loudness, accuracy: 0.1, signal.name)
            }
            if let range = signal.range {
                XCTAssertEqual(Double(forPlayer.loudnessRangeLU), range, accuracy: 1, signal.name)
            }
        }
    }
}
