import Foundation
import XCTest
@testable import SonoKeepCore

final class AudioFormatSyncEligibilityTests: XCTestCase {

    func testAAC256SyncTranscodeEligibilityMatchesPCMLosslessOnly() {
        let eligible: Set<AudioFormat> = [.flac, .alac, .wav, .aiff, .wavpack, .ape]
        let ineligible: Set<AudioFormat> = [.dsf, .dff, .mp3, .aac, .ogg, .opus, .wma, .unknown]

        // Exhaustively cover every AudioFormat case
        XCTAssertEqual(eligible.union(ineligible), Set(AudioFormat.allCases))
        XCTAssertTrue(eligible.isDisjoint(with: ineligible))

        for format in eligible {
            XCTAssertTrue(format.isLossless, "\(format) should be lossless")
            XCTAssertTrue(format.isEligibleForAAC256SyncTranscode, "\(format) should be eligible for AAC-256 sync transcode")
        }

        for format in ineligible {
            XCTAssertFalse(format.isEligibleForAAC256SyncTranscode, "\(format) must not be eligible for AAC-256 sync transcode")
        }

        // DSD formats are lossless yet must stay ineligible for AAC-256 sync transcoding
        XCTAssertTrue(AudioFormat.dsf.isLossless)
        XCTAssertTrue(AudioFormat.dff.isLossless)
        XCTAssertFalse(AudioFormat.dsf.isEligibleForAAC256SyncTranscode)
        XCTAssertFalse(AudioFormat.dff.isEligibleForAAC256SyncTranscode)
    }
}
