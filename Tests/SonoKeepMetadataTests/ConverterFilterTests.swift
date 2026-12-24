import XCTest
import SonoKeepCore
@testable import SonoKeepMetadata

/// Which conversions go through the resampler and which are rounded with dither. What the filters do to the sound was
/// measured with ffmpeg itself.
final class ConverterFilterTests: XCTestCase {
    private func filter(
        to target: AudioFormat, rate: Int? = nil, from source: AudioFormat = .flac, bits: Int = 16, sourceRate: Int = 44_100
    ) -> String? {
        FormatConverter.pcmFilter(
            preset: ConversionPreset(id: "t", name: "t", targetFormat: target, targetSampleRate: rate),
            sourceFormat: source, sourceBitDepth: bits, sourceSampleRate: sourceRate
        )
    }

    func testLosslessCopiesAreNotTouched() {
        for target in [AudioFormat.flac, .alac, .wav, .aiff, .wavpack] {
            XCTAssertNil(filter(to: target))
            XCTAssertNil(filter(to: target, bits: 24, sourceRate: 96_000))
        }
    }

    func testChangedSoundIsRoundedWithDither() throws {
        let dither = "osf=s16:dither_method=triangular"
        XCTAssertTrue(try XCTUnwrap(filter(to: .flac, rate: 48_000)).hasSuffix(dither))
        XCTAssertEqual(filter(to: .wav, from: .mp3, bits: 0), "aresample=" + dither)
        XCTAssertFalse(try XCTUnwrap(filter(to: .flac, rate: 44_100, bits: 24, sourceRate: 96_000)).contains("dither"))
    }

    func testRateChangesUseTheLongFilter() throws {
        func rate(_ text: String?) throws -> String {
            let text = try XCTUnwrap(text)
            XCTAssertTrue(text.contains("filter_size=256") && text.contains("cutoff=0.975"), text)
            return String(text.dropFirst("aresample=osr=".count).prefix { $0 != ":" })
        }
        XCTAssertEqual(try rate(filter(to: .flac, rate: 44_100, bits: 24, sourceRate: 96_000)), "44100")
        // These formats have an upper limit, and ffmpeg would get there with its short filter.
        XCTAssertEqual(try rate(filter(to: .mp3, bits: 24, sourceRate: 88_200)), "44100")
        XCTAssertEqual(try rate(filter(to: .mp3, bits: 24, sourceRate: 192_000)), "48000")
        XCTAssertEqual(try rate(filter(to: .opus)), "48000")
        XCTAssertEqual(try rate(filter(to: .flac, from: .dsf, bits: 1, sourceRate: 5_644_800)), "176400")
        XCTAssertNil(filter(to: .mp3))
    }
}
