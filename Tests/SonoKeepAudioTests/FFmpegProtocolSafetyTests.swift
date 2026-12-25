import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class FFmpegProtocolSafetyTests: XCTestCase {

    private func assertWhitelistBeforeInput(
        _ args: [String],
        expectedWhitelist: String,
        expectedInput: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let whitelistIdx = args.firstIndex(of: "-protocol_whitelist") else {
            XCTFail("Missing -protocol_whitelist option in \(args)", file: file, line: line)
            return
        }
        guard whitelistIdx + 1 < args.count else {
            XCTFail("-protocol_whitelist is missing its value in \(args)", file: file, line: line)
            return
        }
        XCTAssertEqual(args[whitelistIdx + 1], expectedWhitelist, file: file, line: line)

        guard let inputIdx = args.firstIndex(of: "-i") else {
            XCTFail("Missing -i option in \(args)", file: file, line: line)
            return
        }
        guard inputIdx + 1 < args.count else {
            XCTFail("-i is missing its input path in \(args)", file: file, line: line)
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

    func testPipeDecoderArgumentsRestrictToFileAndPipeBeforeInput() {
        let inputPath = "/tmp/album/track01.wma"
        let args = FFmpegPipeDecoder.decodeArguments(
            inputPath: inputPath,
            absoluteStart: 0,
            durationSeconds: nil,
            sampleRate: 48_000,
            channels: 2
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file,pipe", expectedInput: inputPath)
        XCTAssertEqual(args.first, "-nostdin")
        XCTAssertEqual(args.last, "pipe:1")
        XCTAssertFalse(args.contains("-ss"))
        XCTAssertFalse(args.contains("-t"))
    }

    func testPipeDecoderArgumentsWithSeekAndDurationKeepWhitelistBeforeInput() {
        let inputPath = "/tmp/album/sheet.ape"
        let args = FFmpegPipeDecoder.decodeArguments(
            inputPath: inputPath,
            absoluteStart: 12.5,
            durationSeconds: 30.25,
            sampleRate: 44_100,
            channels: 2
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file,pipe", expectedInput: inputPath)
        XCTAssertTrue(args.contains("-ss"))
        XCTAssertTrue(args.contains("-t"))
        XCTAssertEqual(args.last, "pipe:1")
    }

    func testProbeArgumentsRestrictToLocalFileBeforeInput() {
        let inputPath = "/tmp/album/track01.wma"
        let args = FFmpegPipeDecoder.probeArguments(inputPath: inputPath)

        assertWhitelistBeforeInput(args, expectedWhitelist: "file", expectedInput: inputPath)
    }

    func testFormatConverterArgumentsRestrictToLocalFileBeforeInput() {
        let inputPath = "/tmp/source.flac"
        let outputPath = "/tmp/output.mp3"
        let preset = ConversionPreset(
            id: "mp3-320",
            name: "MP3 320 kbps",
            targetFormat: .mp3,
            bitrateKbps: 320
        )

        let args = FormatConverter.ffmpegConversionArguments(
            sourcePath: inputPath,
            outputPath: outputPath,
            preset: preset,
            sourceFormat: .flac,
            sourceBitDepth: 24,
            sourceSampleRate: 96_000,
            trimStartSeconds: 5.0,
            trimEndSeconds: 65.0,
            level: 1.0,
            codecArgs: ["-c:a", "libmp3lame", "-b:a", "320k"]
        )

        assertWhitelistBeforeInput(args, expectedWhitelist: "file", expectedInput: inputPath)
        XCTAssertEqual(args.last, outputPath)
        XCTAssertTrue(args.contains("-ss"))
        XCTAssertTrue(args.contains("-t"))
    }
}
