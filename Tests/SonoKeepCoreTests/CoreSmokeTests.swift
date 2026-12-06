import XCTest
@testable import SonoKeepCore

final class CoreSmokeTests: XCTestCase {
    func testTrackModel() {
        let track = Track(filePath: "/music/test.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true)
        XCTAssertTrue(track.computedIsHiRes)
        XCTAssertEqual(track.formatBadge, "FLAC 96kHz/24-bit")
    }
}
