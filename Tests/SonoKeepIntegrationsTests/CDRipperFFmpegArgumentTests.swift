#if os(macOS)
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class CDRipperFFmpegArgumentTests: XCTestCase {

    func testCDRipperFFmpegArgumentsRestrictToLocalFileBeforeInput() {
        let inputURL = URL(fileURLWithPath: "/Volumes/Audio CD/1 Audio Track.aiff")
        let outputURL = URL(fileURLWithPath: "/tmp/01 Track.flac")
        let preset = ConversionPreset(
            id: "flac-5",
            name: "FLAC Lossless",
            targetFormat: .flac,
            flacCompressionLevel: 5
        )
        let metadata = CDRipTrackMetadata(
            title: "So What",
            artist: "Miles Davis",
            album: "Kind of Blue",
            year: 1959,
            trackNumber: 1,
            trackTotal: 5
        )

        let args = CDRipperService.ffmpegEncodeArguments(
            inputURL: inputURL,
            outputURL: outputURL,
            preset: preset,
            metadata: metadata
        )

        guard let whitelistIdx = args.firstIndex(of: "-protocol_whitelist"),
              whitelistIdx + 1 < args.count else {
            XCTFail("Missing -protocol_whitelist option in \(args)")
            return
        }
        guard let inputIdx = args.firstIndex(of: "-i"),
              inputIdx + 1 < args.count else {
            XCTFail("Missing -i option in \(args)")
            return
        }

        XCTAssertEqual(args.first, "-nostdin")
        XCTAssertEqual(args[whitelistIdx + 1], "file")
        XCTAssertEqual(args[inputIdx + 1], inputURL.path)
        XCTAssertLessThan(whitelistIdx, inputIdx)
        XCTAssertEqual(args.last, outputURL.path)
    }
}
#endif
