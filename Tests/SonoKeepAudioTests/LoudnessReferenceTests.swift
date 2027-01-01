@testable import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeepMetadata
import XCTest

/// Cases found by measuring the app against a reference written from ITU-R BS.1770-5 and EBU Tech 3341/3342 alone.
final class LoudnessReferenceTests: XCTestCase {
    /// A tone at a quarter of the sample rate rises 3 dB above its samples. Only the last eight samples of this song carry it.
    func testAPeakInTheLastSamplesOfASongIsSeen() {
        var song = [Float](repeating: 0, count: 44_100)
        for (index, sign) in [1, 1, -1, -1, 1, 1, -1, -1].enumerated() { song[44_092 + index] = Float(sign) * 0.9 }
        let scanned = ReplayGainScanner.analyzePCM(samples: [song, song], sampleRate: 44_100)
        XCTAssertGreaterThan(20 * log10(scanned.truePeak), 2)
        let print = MasterFingerprintAnalyzer.analyzePCM(interleaved: song, sampleRate: 44_100, channels: 1)
        XCTAssertGreaterThan(print.truePeakDBTP, 2)
    }
}
