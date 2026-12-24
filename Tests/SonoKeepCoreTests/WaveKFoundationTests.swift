import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore

final class WaveKFoundationTests: XCTestCase {

    // MARK: - Reference Palette & Studio Pass Entitlements

    func testWaveKReferencePaletteMeetsWCAGContrastThresholds() {
        for (name, palette) in [("Light", WaveKReferencePalette.light), ("Dark", WaveKReferencePalette.dark)] {
            let bg = palette.instrumentPaper
            XCTAssertGreaterThanOrEqual(palette.primaryInk.contrastRatio(against: bg), 14.0, "\(name) primaryInk contrast")
            XCTAssertGreaterThanOrEqual(palette.secondaryInk.contrastRatio(against: bg), 6.0, "\(name) secondaryInk contrast")
            XCTAssertGreaterThanOrEqual(palette.terracottaLow.contrastRatio(against: bg), 5.9, "\(name) terracotta contrast")
            XCTAssertGreaterThanOrEqual(palette.celadonHigh.contrastRatio(against: bg), 6.0, "\(name) celadon contrast")
            XCTAssertGreaterThanOrEqual(palette.steelReference.contrastRatio(against: bg), 5.2, "\(name) steel contrast")
            XCTAssertGreaterThanOrEqual(palette.oxblood.contrastRatio(against: bg), 8.0, "\(name) oxblood contrast")
            XCTAssertGreaterThanOrEqual(palette.prussian.contrastRatio(against: bg), 6.9, "\(name) prussian contrast")
        }
    }

    func testToolPagesTakeThePageColourOfEveryLook() {
        for skin in StudioSkinID.allCases {
            for isDark in [false, true] {
                let page = StudioSurfacePalette.palette(for: skin, isDark: isDark).canvas
                let palette = WaveKReferencePalette.resolved(isDark: isDark).on(page)
                XCTAssertEqual(palette.instrumentPaper, page, "\(skin) dark=\(isDark)")
                XCTAssertEqual(palette.primaryInk, WaveKReferencePalette.resolved(isDark: isDark).primaryInk)
            }
        }
        // A page of someone's own in mid grey, or a dark page under light inks, would hide the inks: keep the paper.
        for page in ["#8A8A8A", "#101010"] {
            XCTAssertEqual(WaveKReferencePalette.light.on(StudioSRGB(hex: page)!), .light, page)
        }
    }

    func testWaveformPresentationIsFreeBackwardCompatibleAndSurvivesDormantMerges() throws {
        // 1. Legacy JSON without waveformPresentation decodes to .monochrome
        let legacyJSON = Data(#"{"schemaVersion":2,"skin":"studio"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(StudioAppearancePreferences.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.waveformPresentation, .monochrome)

        // 2. Unknown future enum rawValue degrades cleanly to .monochrome
        let unknownJSON = Data(#"{"schemaVersion":2,"skin":"studio","waveformPresentation":"hyperspectral_v99"}"#.utf8)
        let decodedUnknown = try JSONDecoder().decode(StudioAppearancePreferences.self, from: unknownJSON)
        XCTAssertEqual(decodedUnknown.waveformPresentation, .monochrome)

        // 3. .referenceSpectral is 100% free (never triggers Studio Pass) and survives entitlement loss
        var freePrefs = StudioAppearancePreferences.default
        freePrefs.waveformPresentation = .referenceSpectral
        XCTAssertTrue(freePrefs.usedStudioPassFeatures.isEmpty)
        XCTAssertEqual(freePrefs.resolvedForEntitlement(hasStudioPass: false).waveformPresentation, .referenceSpectral)

        // 4. Free user switching waveformPresentation preserves dormant Studio Pass skin/accent
        var persistedPaid = StudioAppearancePreferences.default
        persistedPaid.skin = .obsidian
        persistedPaid.accentSource = .preset(.prussianInk)
        persistedPaid.waveformPresentation = .monochrome

        let baseFree = persistedPaid.resolvedForEntitlement(hasStudioPass: false)
        var editedFree = baseFree
        editedFree.waveformPresentation = .referenceSpectral

        let merged = persistedPaid.mergingFreeChanges(from: editedFree, baselineFree: baseFree)
        XCTAssertEqual(merged.waveformPresentation, .referenceSpectral)
        XCTAssertEqual(merged.skin, .obsidian, "Dormant Studio Pass skin must survive free waveform toggle")
        XCTAssertEqual(merged.accentSource, .preset(.prussianInk), "Dormant Studio Pass accent must survive free waveform toggle")
    }

    // MARK: - K1 Spectral Waveform Layout & Loupe

    func testSpectralWaveformDownsamplingColorAndLoupeGeometry() {
        let lowBin = SpectralWaveformBin(lowPower: 0.9, midPower: 0.05, highPower: 0.05)
        let highBin = SpectralWaveformBin(lowPower: 0.05, midPower: 0.05, highPower: 0.9)
        let peaks: [Float] = [0.2, 0.8, 0.4, 0.6]
        let rms: [Float] = [0.1, 0.5, 0.2, 0.4]
        let bins: [SpectralWaveformBin] = [lowBin, lowBin, highBin, highBin]

        let cols = SpectralWaveformLayout.columns(peaks: peaks, rms: rms, spectralBins: bins, targetColumns: 2)
        XCTAssertEqual(cols.count, 2)
        XCTAssertEqual(cols[0].peak, 0.8, accuracy: 1e-6)
        XCTAssertEqual(cols[1].peak, 0.6, accuracy: 1e-6)
        XCTAssertGreaterThan(cols[0].bin.normalizedWeights.low, 0.85)
        XCTAssertGreaterThan(cols[1].bin.normalizedWeights.high, 0.85)

        let pcts = lowBin.percentages
        XCTAssertEqual(pcts.low + pcts.mid + pcts.high, 100)
        XCTAssertEqual(SpectralWaveformBin.silent.percentages.low, 0)

        // Silence suppresses color to neutral ink even in spectral mode
        let silentInk = SpectralWaveformLayout.inkColor(for: .silent, isDark: true, presentation: .referenceSpectral)
        XCTAssertEqual(silentInk, WaveKReferencePalette.dark.primaryInk)

        // Low-dominant bin differs clearly from high-dominant bin in spectral mode
        let lowInk = SpectralWaveformLayout.inkColor(for: lowBin, isDark: true, presentation: .referenceSpectral)
        let highInk = SpectralWaveformLayout.inkColor(for: highBin, isDark: true, presentation: .referenceSpectral)
        XCTAssertNotEqual(lowInk, highInk)

        // Loupe clamping stays strictly inside container margins
        XCTAssertEqual(
            SpectralWaveformLayout.clampedLoupeCenterX(anchorX: 4, loupeWidth: 168, containerWidth: 600, edgePadding: 8),
            92,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            SpectralWaveformLayout.clampedLoupeCenterX(anchorX: 598, loupeWidth: 168, containerWidth: 600, edgePadding: 8),
            508,
            accuracy: 1e-6
        )

        // 4x loupe window extracts measured buckets without crashing at boundaries
        let manyPeaks = (0..<120).map { Float($0) / 119.0 }
        let loupe = SpectralWaveformLayout.loupeWindow(peaks: manyPeaks, progress: 0.5, zoomFactor: 4.0, targetColumns: 30)
        XCTAssertEqual(loupe.columns.count, 30)
        XCTAssertEqual(loupe.centerFraction, 0.5, accuracy: 0.08)
    }

    // MARK: - K2 Mastering EQ Geometry

    func testEQPlotGeometryRoundTripsPhaseBreaksAndOverlappingNodeCycling() {
        for rate in [44_100.0, 48_000.0, 96_000.0, 192_000.0] {
            for hz in [20.0, 100.0, 1_000.0, 8_000.0, 18_000.0] {
                let nx = EQPlotGeometry.normalizedX(forFrequencyHz: hz)
                let back = EQPlotGeometry.frequencyHz(forNormalizedX: nx, sampleRate: rate)
                XCTAssertEqual(back, hz, accuracy: hz * 0.002)
            }
        }
        // Low sample rate clamps editable frequency below Nyquist
        XCTAssertLessThanOrEqual(EQPlotGeometry.maxEditableFrequencyHz(sampleRate: 22_050), 22_050 * 0.495 + 1e-6)

        for db in [-18.0, -6.5, 0.0, 4.25, 18.0] {
            let ny = EQPlotGeometry.normalizedY(forGainDb: db)
            XCTAssertEqual(EQPlotGeometry.gainDb(forNormalizedY: ny), db, accuracy: 1e-9)
        }

        // Phase wrap breaks at +-180 discontinuities
        let segments = EQPlotGeometry.continuousPhaseSegments(phaseDegrees: [160, 175, -175, -150, -179, 178])
        XCTAssertEqual(segments, [0..<2, 2..<5, 5..<6])

        // Narrow plot suppresses colliding ticks
        let wideTicks = EQPlotGeometry.visibleFrequencyTicks(plotWidth: 720, minLabelSpacing: 34)
        let narrowTicks = EQPlotGeometry.visibleFrequencyTicks(plotWidth: 260, minLabelSpacing: 44)
        XCTAssertEqual(wideTicks.count, EQPlotGeometry.standardTickFrequencies.count)
        XCTAssertLessThan(narrowTicks.count, wideTicks.count)

        // Overlapping handles cycle deterministically on repeated selection
        let b1 = EQBand(frequencyHz: 1_000, gainDb: 3.0, q: 1.0, filterType: .peaking)
        let b2 = EQBand(frequencyHz: 1_010, gainDb: 3.1, q: 1.5, filterType: .peaking)
        let px = EQPlotGeometry.normalizedX(forFrequencyHz: 1_005) * 600
        let py = EQPlotGeometry.normalizedY(forGainDb: 3.0) * 300
        let firstHit = EQPlotGeometry.hitTestBand(pointX: px, pointY: py, plotWidth: 600, plotHeight: 300, bands: [b1, b2], selectedBandID: nil)
        let secondHit = EQPlotGeometry.hitTestBand(pointX: px, pointY: py, plotWidth: 600, plotHeight: 300, bands: [b1, b2], selectedBandID: firstHit)
        XCTAssertNotNil(firstHit)
        XCTAssertNotNil(secondHit)
        XCTAssertNotEqual(firstHit, secondHit)

        // HP/LP lock gain
        XCTAssertFalse(EQPlotGeometry.supportsGainAdjustment(.highPass))
        XCTAssertFalse(EQPlotGeometry.supportsGainAdjustment(.lowPass))
        XCTAssertTrue(EQPlotGeometry.supportsGainAdjustment(.peaking))
    }

    // MARK: - K3 Record Rack Geometry & Contrast

    func testRecordRackSpineSizingContrastAndShelfPartitioning() {
        for surface in [RecordRackSurface.mac, .iPhone, .iPad] {
            let thin = RecordRackLayout.spineWidth(trackCount: 1, discCount: 1, surface: surface)
            let thick = RecordRackLayout.spineWidth(trackCount: 40, discCount: 3, surface: surface)
            XCTAssertGreaterThanOrEqual(thin, surface.minSpineWidth)
            XCTAssertLessThanOrEqual(thick, surface.maxSpineWidth)
            XCTAssertGreaterThan(thick, thin)
        }

        // Contrast solver guarantees >= 4.5:1 even for notoriously tricky mid-grey / mid-chroma artwork hexes
        let trickyHexes = ["#808080", "#767676", "#C48A3A", "#30A060", "#111111", "#FFFFFF"]
        for hex in trickyHexes {
            let sig = ArtworkArchiveSignature(
                artworkHash: hex,
                classification: .chromatic,
                dominantOKLCH: .init(l: 0.55, c: 0.12, h: 45),
                averageLightness: 0.55,
                chromaticCoverage: 0.8,
                primaryHex: hex
            )
            for isDark in [false, true] {
                let pal = RecordRackLayout.spinePalette(signature: sig, isDark: isDark)
                XCTAssertGreaterThanOrEqual(
                    pal.paper.contrastRatio(against: pal.primaryInk),
                    4.5,
                    "Spine text contrast failed for \(hex) dark=\(isDark)"
                )
            }
        }
        // Missing artwork falls back cleanly with >= 4.5:1 contrast
        for isDark in [false, true] {
            let missing = RecordRackLayout.spinePalette(signature: nil, isDark: isDark)
            XCTAssertGreaterThanOrEqual(missing.paper.contrastRatio(against: missing.primaryInk), 4.5)
        }

        // Shelf partitioning covers every item contiguously
        let items = (0..<65).map { idx in
            RecordRackItem(id: "alb-\(idx)", title: "Album \(idx)", artist: "Artist", trackCount: (idx % 18) + 1)
        }
        let rows = RecordRackLayout.partitionShelves(items: items, availableWidth: 800, surface: .mac)
        XCTAssertGreaterThan(rows.count, 1)
        let covered = rows.flatMap { Array($0.itemRange) }
        XCTAssertEqual(covered, Array(0..<65))
    }

    // MARK: - K4 Archive Editions Geometry & CoreGraphics PNG Export

    func testArchiveEditionAllSixGeometriesOrderingAndPrivacySafePNGExport() throws {
        // 1. Exact tile sizes & dimensions for all 6 combinations
        let expectedTiles: [Int: Int] = [3: 696, 4: 516, 5: 408]
        for (grid, expectedTile) in expectedTiles {
            let sq = ArchiveEditionGeometry(gridSize: grid, format: .square)
            XCTAssertEqual(sq.width, 2_400)
            XCTAssertEqual(sq.height, 2_400)
            XCTAssertEqual(sq.tileSize, expectedTile)
            XCTAssertNil(sq.indexStripRect)
            XCTAssertEqual(sq.tileRect(row: 0, column: 0), CGRect(x: 132, y: 168, width: expectedTile, height: expectedTile))

            let pt = ArchiveEditionGeometry(gridSize: grid, format: .portrait)
            XCTAssertEqual(pt.width, 2_400)
            XCTAssertEqual(pt.height, 3_000)
            XCTAssertEqual(pt.tileSize, expectedTile)
            XCTAssertNotNil(pt.indexStripRect)
        }

        // 2. Unentitled options resolve Studio Pass print finishes cleanly back to .standard
        let paidOpts = ArchiveEditionOptions(gridSize: 4, format: .portrait, title: "Autumn Jazz", treatment: .carbonPrint)
        XCTAssertEqual(paidOpts.resolved(hasStudioPass: false).treatment, .standard)
        XCTAssertEqual(paidOpts.resolved(hasStudioPass: true).treatment, .carbonPrint)

        // 3. Deterministic ordering
        let rawItems = [
            ArchiveEditionItem(albumID: "a", title: "Kind of Blue", artist: "Miles Davis", year: 1959, artworkHash: "h1", hueSortKey: 210),
            ArchiveEditionItem(albumID: "b", title: "A Love Supreme", artist: "John Coltrane", year: 1965, artworkHash: nil, hueSortKey: 30),
            ArchiveEditionItem(albumID: "c", title: "Time Out", artist: "Dave Brubeck", year: 1959, artworkHash: "h2", hueSortKey: 120)
        ]
        XCTAssertEqual(ArchiveEditionRenderer.orderedItems(rawItems, by: .hue).map(\.albumID), ["b", "c", "a"])
        XCTAssertEqual(ArchiveEditionRenderer.orderedItems(rawItems, by: .chronological).map(\.albumID), ["c", "a", "b"])

        // 4. Real PNG render with non-square artwork + missing artwork placeholder; exact 2400×3000 & zero private paths
        let nonSquarePNG = try makeSamplePNGData(width: 160, height: 100)
        let pngData = try XCTUnwrap(ArchiveEditionRenderer.renderPNGData(
            items: rawItems,
            options: ArchiveEditionOptions(gridSize: 3, format: .portrait, title: "Private Collection", showIndex: true, showArtistNames: false, treatment: .archivePaper),
            hasStudioPass: false,
            artworkDataByHash: ["h1": nonSquarePNG]
        ))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
        let cgImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(cgImg.width, 2_400)
        XCTAssertEqual(cgImg.height, 3_000)

        let rawLatin = String(decoding: pngData, as: UTF8.self)
        XCTAssertFalse(rawLatin.contains("/Users/"), "Exported Archive Edition PNG must never embed private filesystem paths")
    }

    // MARK: - Round 2 Regressions (N2, N3, M7, M8)

    func testN2ThreeNodeOverlapHitTestCyclingIsTransitiveAndComplete() {
        let b1 = EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.0, filterType: .peaking)
        let b2 = EQBand(frequencyHz: 1_012, gainDb: 0.2, q: 1.0, filterType: .peaking)
        let b3 = EQBand(frequencyHz: 1_025, gainDb: 0.4, q: 1.0, filterType: .peaking)
        let bands = [b1, b2, b3]

        let clickX = EQPlotGeometry.normalizedX(forFrequencyHz: 1_012) * 800.0
        let clickY = EQPlotGeometry.normalizedY(forGainDb: 0.2) * 300.0

        let first = EQPlotGeometry.hitTestBand(pointX: clickX, pointY: clickY, plotWidth: 800, plotHeight: 300, bands: bands, selectedBandID: nil, hitRadius: 24)
        let second = EQPlotGeometry.hitTestBand(pointX: clickX, pointY: clickY, plotWidth: 800, plotHeight: 300, bands: bands, selectedBandID: first, hitRadius: 24)
        let third = EQPlotGeometry.hitTestBand(pointX: clickX, pointY: clickY, plotWidth: 800, plotHeight: 300, bands: bands, selectedBandID: second, hitRadius: 24)
        let fourth = EQPlotGeometry.hitTestBand(pointX: clickX, pointY: clickY, plotWidth: 800, plotHeight: 300, bands: bands, selectedBandID: third, hitRadius: 24)

        XCTAssertNotNil(first)
        XCTAssertEqual(Set([first, second, third].compactMap { $0 }), Set([b1.id, b2.id, b3.id]), "3 overlapping nodes must visit all 3 nodes without skipping")
        XCTAssertEqual(fourth, first, "4th click must wrap cleanly back to the 1st candidate")
    }

    func testN3SpectralPercentagesAlwaysSumTo100UnderHalfPercentTies() {
        let edgeBins: [SpectralWaveformBin] = [
            SpectralWaveformBin(lowPower: 0.335, midPower: 0.330, highPower: 0.335),
            SpectralWaveformBin(lowPower: 0.495, midPower: 0.010, highPower: 0.495),
            SpectralWaveformBin(lowPower: 1.0 / 3.0, midPower: 1.0 / 3.0, highPower: 1.0 / 3.0),
            SpectralWaveformBin(lowPower: 0.505, midPower: 0.000, highPower: 0.495),
            SpectralWaveformBin(lowPower: 0.001, midPower: 0.998, highPower: 0.001)
        ]
        for bin in edgeBins {
            let p = bin.percentages
            XCTAssertEqual(p.low + p.mid + p.high, 100, "Percentages must sum to exactly 100 for \(bin), got \(p)")
            XCTAssertGreaterThanOrEqual(p.low, 0)
            XCTAssertGreaterThanOrEqual(p.mid, 0)
            XCTAssertGreaterThanOrEqual(p.high, 0)
        }
        let silent = SpectralWaveformBin.silent.percentages
        XCTAssertEqual(silent.low, 0)
        XCTAssertEqual(silent.mid, 0)
        XCTAssertEqual(silent.high, 0)
    }

    func testM7AndM8PNGMetadataExcludesPrivateTitleAndAllSixMultilingualExportsSucceed() throws {
        let coverPNG = try makeSamplePNGData(width: 128, height: 128)
        let longCJKTitle = "東京レコード音楽収集典蔵版 /Users/secret/private_vault/my_rips_2026_confidential"
        let items = (0..<25).map { idx in
            ArchiveEditionItem(
                albumID: "ml-\(idx)",
                title: idx.isMultiple(of: 3)
                    ? "坂本龍一・戦場のメリークリスマス完全限定盤オリジナルマスター \(idx + 1)"
                    : (idx.isMultiple(of: 3) ? "Album \(idx)" : "Beethoven: Symphonie Nr. 9 d-Moll op. 125 (Live) #\(idx + 1)"),
                artist: idx.isMultiple(of: 2) ? "東京フィルハーモニー交響楽団 & 田中はるか" : "Berliner Philharmoniker",
                year: 1960 + idx,
                artworkHash: idx == 2 ? nil : "c1"
            )
        }

        for grid in ArchiveEditionOptions.validGridSizes {
            for format in ArchiveEditionFormat.allCases {
                let opts = ArchiveEditionOptions(
                    gridSize: grid,
                    format: format,
                    title: longCJKTitle,
                    showIndex: format == .portrait,
                    showArtistNames: true,
                    treatment: .archivePaper
                )
                let pngData = try XCTUnwrap(ArchiveEditionRenderer.renderPNGData(
                    items: Array(items.prefix(grid * grid)),
                    options: opts,
                    hasStudioPass: true,
                    artworkDataByHash: ["c1": coverPNG]
                ))
                let src = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
                let cgImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
                XCTAssertEqual(cgImg.width, 2_400)
                XCTAssertEqual(cgImg.height, format == .square ? 2_400 : 3_000)

                // M7: Inspect real ImageIO PNG metadata dictionary to confirm zero arbitrary title / path leakage
                let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
                let pngDict = (props[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
                let desc = (pngDict[kCGImagePropertyPNGDescription] as? String) ?? ""
                XCTAssertFalse(desc.contains("/Users/"), "PNG Description must not contain private paths: \(desc)")
                XCTAssertFalse(desc.contains("secret"), "PNG Description must not embed arbitrary user title text: \(desc)")
                XCTAssertEqual(desc, "SonoKeep Archive Edition (\(grid)x\(grid))")
            }
        }
    }

    private func makeSamplePNGData(width: Int, height: Int) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.58, 0.27, 0.16, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
}
