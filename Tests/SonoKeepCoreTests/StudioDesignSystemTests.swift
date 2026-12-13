import CoreGraphics
import XCTest
@testable import SonoKeepCore

final class StudioDesignSystemTests: XCTestCase {

    func testAll200SurfaceTextAndDetailPairsExceedWCAGAA() {
        var minTextRatio = Double.greatestFiniteMagnitude
        var minDetailRatio = Double.greatestFiniteMagnitude

        for skin in StudioSkinID.allCases {
            for isDark in [false, true] {
                let surfaces = StudioSurfacePalette.palette(for: skin, isDark: isDark)
                for bg in surfaces.allReadingBackgrounds {
                    let textRatio = surfaces.text.contrastRatio(against: bg)
                    let detailRatio = surfaces.detail.contrastRatio(against: bg)
                    minTextRatio = min(minTextRatio, textRatio)
                    minDetailRatio = min(minDetailRatio, detailRatio)
                    XCTAssertGreaterThanOrEqual(
                        textRatio, 9.0,
                        "Text contrast too low for \(skin) isDark=\(isDark) on \(bg.hexString): \(textRatio)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        detailRatio, 6.0,
                        "Detail contrast too low for \(skin) isDark=\(isDark) on \(bg.hexString): \(detailRatio)"
                    )
                }
            }
        }
        XCTAssertGreaterThanOrEqual(minTextRatio, 9.35)
        XCTAssertGreaterThanOrEqual(minDetailRatio, 6.24)
    }

    func testAll10CalibratedAccentsMeetContrastAndSwatchParity() {
        for accent in StudioAccentPresetID.allCases {
            for isDark in [false, true] {
                let (fill, onFill) = accent.swatchAndFill(isDark: isDark)
                let fillLabelRatio = fill.contrastRatio(against: onFill)
                XCTAssertGreaterThanOrEqual(
                    fillLabelRatio, 4.5,
                    "onFill contrast too low for \(accent) isDark=\(isDark): \(fillLabelRatio)"
                )

                let fg = accent.foreground(isDark: isDark)
                for skin in StudioSkinID.allCases {
                    let surfaces = StudioSurfacePalette.palette(for: skin, isDark: isDark)
                    for bg in surfaces.allReadingBackgrounds {
                        let ratio = fg.contrastRatio(against: bg)
                        XCTAssertGreaterThanOrEqual(
                            ratio, 4.5,
                            "Foreground contrast failed for \(accent) on \(skin) isDark=\(isDark) bg=\(bg.hexString): \(ratio)"
                        )
                    }

                    let resolved = StudioColorResolver.resolve(
                        skin: skin,
                        isDark: isDark,
                        accentSource: .preset(accent)
                    )
                    XCTAssertEqual(resolved.accent.swatch, resolved.accent.fill, "Swatch must match fill 1:1")
                }
            }
        }
    }

    func testOKLCHCustomHexSolverHandlesExtremesWithoutAlteringUserDisk() {
        let extremeHexes = ["#FFFFFF", "#000000", "#FFFF00", "#00FF00", "#FF00FF", "#123456"]
        for hex in extremeHexes {
            let entered = StudioSRGB(hex: hex)!
            for skin in [StudioSkinID.studio, .paper, .obsidian, .cobalt] {
                for isDark in [false, true] {
                    let resolved = StudioColorResolver.resolve(
                        skin: skin,
                        isDark: isDark,
                        accentSource: .custom(hex: hex)
                    )
                    XCTAssertEqual(resolved.accent.swatch, entered, "User custom disk must stay intact")
                    XCTAssertGreaterThanOrEqual(
                        resolved.accent.fill.contrastRatio(against: resolved.accent.onFill),
                        4.5
                    )
                    for bg in resolved.surfaces.allReadingBackgrounds {
                        XCTAssertGreaterThanOrEqual(
                            resolved.accent.foreground.contrastRatio(against: bg),
                            4.5,
                            "Custom \(hex) foreground failed AA on \(skin) isDark=\(isDark)"
                        )
                    }
                }
            }
        }
    }

    func testLegacyMigrationAndRevocationFallbackPreservesDormantPreferences() throws {
        // Legacy AppPreferences without studioAppearance still decodes cleanly
        let legacy = AppPreferences(themePreset: .studioMono, accentColor: .system)
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        XCTAssertEqual(decoded.effectiveStudioAppearance.skin, .mono)
        XCTAssertEqual(decoded.effectiveStudioAppearance.accentSource, .ink)

        // Legacy Supporter mappings
        XCTAssertEqual(StudioSkinID.migrated(freeTheme: .studio, supporterTheme: .midnightOLED).skin, .obsidian)
        XCTAssertEqual(StudioSkinID.migrated(freeTheme: .studio, supporterTheme: .warmVinyl).skin, .vinyl)
        XCTAssertEqual(StudioSkinID.migrated(freeTheme: .studio, supporterTheme: .nordicFrost).skin, .frost)
        XCTAssertEqual(StudioSkinID.migrated(freeTheme: .studio, supporterTheme: .sepiaTape).skin, .copper)

        // Revocation degrades paid choices to lastFree fallback while keeping dormant original
        let paid = StudioAppearancePreferences(
            skin: .cobalt,
            scheme: .dark,
            accentSource: .custom(hex: "#00FFAA"),
            artworkMatching: .fullAtmosphere,
            typographyOverride: .editorialSerif,
            coverCornerOverride: .softSquircle,
            chromeStyleOverride: .softCard,
            ratingGlyph: .hearts,
            lastFreeSkin: .paper,
            lastFreeAccent: .preset(.forest)
        )
        let degraded = paid.resolvedForEntitlement(hasStudioPass: false, isMobile: false)
        XCTAssertEqual(degraded.skin, .paper)
        XCTAssertEqual(degraded.accentSource, .preset(.forest))
        XCTAssertEqual(degraded.artworkMatching, .off)
        XCTAssertEqual(degraded.ratingGlyph, .stars)
        XCTAssertEqual(paid.skin, .cobalt, "Dormant user settings remain untouched")
    }

    func testThemeAndLayoutDocumentValidation() throws {
        let themeDoc = StudioThemeDocument(
            name: "Reading Room",
            appearance: StudioStarterSetupID.classicalArchive.appearance
        )
        let encoded = try themeDoc.encodeValidated()
        let decoded = try StudioThemeDocument.decodeValidated(from: encoded)
        XCTAssertEqual(decoded, themeDoc)

        // Reject invalid hex
        var badTheme = themeDoc
        badTheme.accentSource = .custom(hex: "#ZZZ")
        XCTAssertThrowsError(try badTheme.validate())

        // Reject >256 KiB payload
        let oversized = Data(repeating: 0x20, count: StudioThemeDocument.maxBytes + 1)
        XCTAssertThrowsError(try StudioThemeDocument.decodeValidated(from: oversized))

        // Layout document round-trip and facet bounds check
        var layout = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        layout.studioExtensions = StudioStarterSetupID.musicBeePowerDesk.workspace
        let layoutDoc = StudioLayoutDocument(name: "Power Desk", layout: layout)
        let layoutData = try layoutDoc.encodeValidated()
        let decodedLayout = try StudioLayoutDocument.decodeValidated(from: layoutData)
        XCTAssertEqual(decodedLayout.extensions.viewMode, .albumTracks)
        XCTAssertEqual(decodedLayout.extensions.rightPanelSlots.count, 2)

        var badLayout = layoutDoc
        badLayout.extensions.browserFacetKeys = ["genre"]
        XCTAssertThrowsError(try badLayout.validate())
    }

    func testArtworkPaletteExtractor24BinAndBoundedLRU() async throws {
        let extractor = ArtworkPaletteExtractor(maxEntries: 20)

        // Build a synthetic 64x64 vibrant cobalt & amber split image
        let img = makeSplitImage(leftRGB: (30, 95, 220), rightRGB: (235, 160, 28))
        let seed = await extractor.extractPalette(artworkHash: "split-1", cgImage: img)
        XCTAssertNotNil(seed)

        // Monochrome gray image should fall back cleanly to nil
        let grayImg = makeSplitImage(leftRGB: (128, 128, 128), rightRGB: (120, 120, 120))
        let graySeed = await extractor.extractPalette(artworkHash: "gray-1", cgImage: grayImg)
        XCTAssertNil(graySeed)

        // Bounded LRU eviction check
        for i in 0..<30 {
            _ = await extractor.extractPalette(artworkHash: "item-\(i)", cgImage: img)
        }
        let count = await extractor.cachedCount
        XCTAssertLessThanOrEqual(count, 20)
    }

    private func makeSplitImage(leftRGB: (UInt8, UInt8, UInt8), rightRGB: (UInt8, UInt8, UInt8)) -> CGImage {
        let side = 64
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let idx = (y * side + x) * 4
                let rgb = x < (side * 2 / 3) ? leftRGB : rightRGB
                bytes[idx] = rgb.0
                bytes[idx + 1] = rgb.1
                bytes[idx + 2] = rgb.2
                bytes[idx + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &bytes,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        return ctx.makeImage()!
    }
}
