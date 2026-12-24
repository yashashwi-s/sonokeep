import CoreGraphics
import XCTest
@testable import SonoKeepCore

final class SpectrogramRasterTests: XCTestCase {
    /// The waterfall used to be one filled rectangle per cell. The picture must have the same colour at every point.
    func testPictureEqualsTheSingleRectangles() throws {
        let colors = SpectrogramRaster.colors(for: .thermalMastering)
        for (count, size) in [(64, CGSize(width: 501.5, height: 172)), (20, CGSize(width: 230.25, height: 116.5)), (64, CGSize(width: 40, height: 30))] {
            var history = SpectrogramHistoryBuffer()
            var random: UInt64 = 7
            for _ in 0..<(count == 64 ? 70 : count) {
                history.append(bands: (0..<48).map { _ in
                    random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return max(0, Float(random >> 40) / Float(1 << 24) * 1.2 - 0.2)
                })
            }
            let across = Int(size.width.rounded(.up)), down = Int(size.height.rounded(.up))
            var expected = [StudioSRGB](repeating: colors[0], count: across * down)
            let columnWidth = size.width / 64, bandHeight = size.height / 48
            for (offset, row) in history.orderedFrames.enumerated() {
                let column = CGFloat(64 - history.count + offset)
                let x0 = (column * columnWidth).rounded(.down), x1 = ((column + 1) * columnWidth).rounded(.up)
                for band in 0..<48 where row[band] > 0.004 {
                    let bottom = size.height - CGFloat(band) * bandHeight, top = size.height - CGFloat(band + 1) * bandHeight
                    let cell = CGRect(x: x0, y: top.rounded(.down), width: max(1, x1 - x0), height: max(1, (bottom - top).rounded(.up)))
                    for y in Int(cell.minY)..<Int(cell.maxY) where y >= 0 && y < down {
                        for x in Int(cell.minX)..<Int(cell.maxX) where x < across {
                            expected[y * across + x] = colors[Int((row[band] * 255).rounded())]
                        }
                    }
                }
            }
            let pixels = SpectrogramRaster.pixels(history, colors: colors, width: size.width, height: size.height)
            XCTAssertEqual(pixels, expected.flatMap { [$0.r, $0.g, $0.b, 255] })
        }
    }

    func testColorsRunFromTheFirstToTheLastStop() throws {
        for palette in LiveSpectrogramPalette.allCases {
            let colors = SpectrogramRaster.colors(for: palette)
            XCTAssertEqual(colors.count, 256)
            for stop in palette.stops {
                let expected = try XCTUnwrap(StudioSRGB(hex: stop.hex)), found = colors[Int((stop.position * 255).rounded())]
                XCTAssertEqual(found.redComponent, expected.redComponent, accuracy: 0.01)
                XCTAssertEqual(found.greenComponent, expected.greenComponent, accuracy: 0.01)
                XCTAssertEqual(found.blueComponent, expected.blueComponent, accuracy: 0.01)
            }
        }
        XCTAssertEqual(SpectrogramRaster.pixels(.init(), colors: [], width: 10, height: 10), [])
        XCTAssertEqual(SpectrogramRaster.pixels(.init(), colors: SpectrogramRaster.colors(for: .cobaltLaboratory), width: 0, height: 10), [])
    }

    /// The marks beside the waterfall must point at the band that lights up for a tone of that frequency.
    func testFrequencyMarksPointAtTheirBand() {
        for rate in [32_000.0, 44_100, 96_000] {
            for tick in SpectrogramFrequencyAxis.ticks(sampleRate: rate) where tick.fraction > 0 && tick.fraction < 1 {
                let top = SpectrogramFrequencyAxis.maxFrequencyHz(for: rate)
                let band = Int(48 * log(tick.frequencyHz / 28) / log(top / 28))
                var history = SpectrogramHistoryBuffer()
                history.append(bands: (0..<48).map { $0 == band ? 1 : 0 })
                let colors = SpectrogramRaster.colors(for: .analyticalMonochrome)
                let pixels = SpectrogramRaster.pixels(history, colors: colors, width: 64, height: 480)
                let y = Int(480 * (1 - tick.fraction))
                XCTAssertEqual(pixels[(y * 64 + 63) * 4], colors[255].r, "\(tick.label) at \(rate)")
            }
        }
    }

    func testCurveReadoutBelongsToTheFrequencyUnderThePointer() throws {
        // At 32 kHz the curve ends at 15.84 kHz, so 1 kHz is not at the same share of the points as of the axis.
        let points = EQPlotGeometry.logarithmicFrequencies(count: 256, sampleRate: 32_000)
        let curve = EQResponseSnapshot(frequenciesHz: points, magnitudeDb: points.map { log2($0) },
                                       phaseDegrees: points, sampleRate: 32_000)
        for hz in [20.0, 100, 1_000, 10_000, 15_840] {
            XCTAssertEqual(try XCTUnwrap(curve.magnitudeDb(nearestToFrequencyHz: hz)), log2(hz), accuracy: 0.03)
        }
        XCTAssertEqual(curve.magnitudeDb(nearestToFrequencyHz: 20_000), curve.magnitudeDb.last)
        XCTAssertEqual(curve.magnitudeDb(nearestToFrequencyHz: 1), curve.magnitudeDb.first)
        XCTAssertNil(EQResponseSnapshot(frequenciesHz: [], magnitudeDb: [], phaseDegrees: [], sampleRate: 48_000).magnitudeDb(nearestToFrequencyHz: 1_000))
    }
}
