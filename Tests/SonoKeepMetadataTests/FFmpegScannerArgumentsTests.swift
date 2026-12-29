import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class FFmpegScannerArgumentsTests: XCTestCase {

    private func assertWhitelistBeforeInput(
        _ args: [String],
        expectedWhitelist: String,
        expectedInput: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let whitelistIdx = args.firstIndex(of: "-protocol_whitelist"),
              whitelistIdx + 1 < args.count else {
            XCTFail("Missing -protocol_whitelist option in \(args)", file: file, line: line)
            return
        }
        XCTAssertEqual(args[whitelistIdx + 1], expectedWhitelist, file: file, line: line)

        guard let inputIdx = args.firstIndex(of: "-i"),
              inputIdx + 1 < args.count else {
            XCTFail("Missing -i option in \(args)", file: file, line: line)
            return
        }
        XCTAssertEqual(args[inputIdx + 1], expectedInput, file: file, line: line)
        XCTAssertLessThan(
            whitelistIdx,
            inputIdx,
            "-protocol_whitelist must appear before -i so it applies to the input demuxer",
            file: file,
            line: line
        )
    }

    func testAudioFingerprinterFFmpegArgumentsRestrictToFileAndPipeBeforeInput() {
        let inputPath = "/tmp/album/track01.wma"
        let args = AudioFingerprinter.ffmpegDecodeArguments(
            inputPath: inputPath,
            targetSampleRate: 11_025.0,
            maxSeconds: 60.0
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file,pipe", expectedInput: inputPath)
        XCTAssertEqual(args.last, "pipe:1")
        XCTAssertTrue(args.contains("-t"))
    }

    func testReplayGainPermanentGainArgumentsRestrictToLocalFileBeforeInput() {
        let inputPath = "/tmp/album/track01.flac"
        let outputPath = "/tmp/album/.gain-temp.flac"
        let args = ReplayGainScanner.permanentGainCommandArguments(
            inputPath: inputPath,
            outputPath: outputPath,
            gainDb: -3.5,
            format: .flac,
            bitDepth: 24,
            bitrateKbps: 0
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file", expectedInput: inputPath)
        XCTAssertEqual(args.last, outputPath)
        XCTAssertTrue(args.contains("-af"))
    }

    func testReplayGainStreamDecodeArgumentsRestrictToFileAndPipeBeforeInput() {
        let inputPath = "/tmp/album/track02.ape"
        let args = ReplayGainScanner.ffmpegDecodeArguments(
            inputPath: inputPath,
            channels: 2,
            sampleRate: 48_000.0
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file,pipe", expectedInput: inputPath)
        XCTAssertEqual(args.last, "pipe:1")
        XCTAssertTrue(args.contains("-f"))
    }
}
