import CoreGraphics
import XCTest
import SonoKeepTestSupport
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

    /// The system draws white text on its own prominent buttons and segmented switches, whatever the accent.
    func testSystemButtonsKeepReadableWhiteTextWithEveryAccent() {
        let sources: [StudioAccentSource] = [.system, .ink, .custom(hex: "#FFFF00"), .custom(hex: "#FFFFFF"), .custom(hex: "#000000")]
            + StudioAccentPresetID.allCases.map(StudioAccentSource.preset)
        for skin in StudioSkinID.allCases {
            for isDark in [false, true] {
                for source in sources {
                    let accent = StudioColorResolver.resolve(skin: skin, isDark: isDark, accentSource: source).accent
                    XCTAssertGreaterThanOrEqual(StudioSRGB.white.contrastRatio(against: accent.whiteTextFill), 4.5, "\(source) on \(skin), dark \(isDark)")
                    if accent.onFill == .white { XCTAssertEqual(accent.whiteTextFill, accent.fill, "\(source) needs no change") }
                }
            }
        }
        // Vermilion stays a red-orange, only deeper.
        let vermilion = StudioColorResolver.resolve(skin: .obsidian, isDark: true, accentSource: .preset(.vermilion)).accent
        XCTAssertEqual(vermilion.whiteTextFill.oklch.h, vermilion.fill.oklch.h, accuracy: 0.12)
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
        XCTAssertEqual(degraded.artworkMatching, .subtleChromeWash, "Subtle Tint is included free on all platforms; Editorial Wash degrades to Subtle Tint")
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

    func testWave1V1ToV2MigrationAndTabbedSlotInvariants() throws {
        // 1. Legacy v1 StudioRightPanelSlot JSON (no `tabs` array) migrates cleanly to single-tab slot
        let v1SlotJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","content":"upNext","source":"playing"}
        """
        let decodedSlot = try JSONDecoder().decode(StudioRightPanelSlot.self, from: Data(v1SlotJSON.utf8))
        XCTAssertEqual(decodedSlot.tabs.count, 1)
        XCTAssertEqual(decodedSlot.content, .upNext)
        XCTAssertFalse(decodedSlot.isTabbed)

        // 2. Adding tabs, preventing duplicates, cycling, and removing tabs
        var slot = decodedSlot
        slot.addTab(content: .trackInfo, source: .selection)
        slot.addTab(content: .trackInfo, source: .playing) // duplicate module must not double-add
        XCTAssertEqual(slot.tabs.count, 2)
        XCTAssertTrue(slot.isTabbed)
        XCTAssertEqual(slot.content, .trackInfo)
        slot.selectNextTab(step: 1)
        XCTAssertEqual(slot.content, .upNext)
        let activeID = slot.activeTabID
        XCTAssertFalse(slot.removeTab(id: activeID))
        XCTAssertEqual(slot.tabs.count, 1)
        XCTAssertFalse(slot.isTabbed)

        // 3. v1 .sonokeeptheme JSON decodes cleanly with v2 validator
        let v1ThemeJSON = """
        {
          "kind": "sonokeeptheme",
          "version": 1,
          "name": "Classic Paper",
          "skin": "paper",
          "scheme": "light",
          "accentSource": {"preset": {"_0": "vermilion"}},
          "accentScope": "controlsAndSelections",
          "artworkMatching": "off",
          "zebraStyle": "subtle",
          "ratingGlyph": "stars"
        }
        """
        let v1Theme = try StudioThemeDocument.decodeValidated(from: Data(v1ThemeJSON.utf8))
        XCTAssertEqual(v1Theme.version, 1)
        XCTAssertEqual(v1Theme.toAppearancePreferences().skin, .paper)

        // 4. v2 .sonokeeptheme with parent inheritance & custom fonts round-trips cleanly
        let customAppearance = StudioAppearancePreferences(
            skin: .paper,
            scheme: .light,
            accentSource: .preset(.vermilion),
            customFonts: StudioCustomFonts(
                headings: StudioFontRoleSpec(familyName: "Georgia", weight: .semibold),
                body: StudioFontRoleSpec(familyName: "Helvetica Neue", weight: .regular),
                technical: StudioFontRoleSpec(familyName: "Menlo", weight: .regular)
            ),
            themeOverrides: StudioThemeInheritanceOverrides(
                light: StudioThemeColorOverrideSet(canvasHex: "#FAF3E4", surfaceHex: "#FFFDF8")
            )
        )
        let v2Doc = StudioThemeDocument(name: "Warm Studio", appearance: customAppearance)
        let v2Data = try v2Doc.encodeValidated()
        let v2Decoded = try StudioThemeDocument.decodeValidated(from: v2Data)
        XCTAssertEqual(v2Decoded.version, 2)
        XCTAssertEqual(v2Decoded.parentSkin, .paper)
        XCTAssertEqual(v2Decoded.toAppearancePreferences().customFonts, customAppearance.customFonts)
        XCTAssertEqual(v2Decoded.toAppearancePreferences().themeOverrides, customAppearance.themeOverrides)
    }

    func testWave1TransportMetadataTemplateResolutionAndBadgeSuppression() {
        let track = Track(
            filePath: "/Music/KindOfBlue/01 So What.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            dynamicRangeDR: 14,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            year: 1959
        )
        let standard = StudioTransportMetadataTemplate(preset: .standard).resolve(for: track)
        XCTAssertEqual(standard.line1, "So What")
        XCTAssertEqual(standard.line2, "Miles Davis · Kind of Blue")
        XCTAssertFalse(standard.includesTechnicalBadge)

        let audiophile = StudioTransportMetadataTemplate(preset: .audiophile).resolve(for: track)
        XCTAssertEqual(audiophile.line1, "So What")
        XCTAssertTrue(audiophile.line2.contains("FLAC"))
        XCTAssertTrue(audiophile.line2.contains("96 kHz"))
        XCTAssertTrue(audiophile.line2.contains("24-bit"))
        XCTAssertTrue(audiophile.line2.contains("DR14"))
        XCTAssertTrue(audiophile.includesTechnicalBadge, "Duplicate technical badge should suppress when template already renders technical tokens")

        // Missing fields must never leave orphaned separators or empty line 1
        let sparseTrack = Track(filePath: "/Music/Track01.flac", title: "Untitled Sketch")
        let classical = StudioTransportMetadataTemplate(preset: .classical).resolve(for: sparseTrack)
        XCTAssertEqual(classical.line1, "Untitled Sketch", "Line 1 must fall back to display title when work/composer missing")
        XCTAssertFalse(classical.line2.hasPrefix("·"))
        XCTAssertFalse(classical.line2.hasSuffix("·"))
    }

    func testWave1ParentThemeOverridesMaintainContrast() {
        // Deliberately hostile dark-on-dark / light-on-light canvas override must auto-clamp text for >= 4.5:1 readability
        let hostileLight = StudioThemeInheritanceOverrides(
            light: StudioThemeColorOverrideSet(canvasHex: "#181818", surfaceHex: "#202020", sidebarHex: "#121212")
        )
        let resolved = StudioColorResolver.resolve(
            skin: .paper,
            isDark: false,
            accentSource: .preset(.vermilion),
            themeOverrides: hostileLight
        )
        XCTAssertTrue(resolved.overridesAdjustedForReadability)
        for bg in resolved.surfaces.allReadingBackgrounds {
            XCTAssertGreaterThanOrEqual(resolved.surfaces.text.contrastRatio(against: bg), 4.5)
            XCTAssertGreaterThanOrEqual(resolved.surfaces.detail.contrastRatio(against: bg), 4.5)
        }
    }

    func testWave1AlphabetIndexAnchorsAndNonAlphaHiding() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let tracks = [
            Track(filePath: "/m/1.flac", title: "1999", artists: ["Prince"], album: "1999"),
            Track(filePath: "/m/2.flac", title: "All Blues", artists: ["Miles Davis"], album: "Kind of Blue"),
            Track(filePath: "/m/3.flac", title: "Blue in Green", artists: ["Miles Davis"], album: "Kind of Blue"),
            Track(filePath: "/m/4.flac", title: "So What", artists: ["Miles Davis"], album: "Kind of Blue"),
            Track(filePath: "/m/5.flac", title: "Zebra", artists: ["Beach House"], album: "Teen Dream")
        ]
        try await db.upsertTracks(tracks)

        let store = VirtualizedTrackStore(database: db, pageSize: 2)
        let titleAnchors = try await store.alphabetIndexAnchors(
            sort: TrackSortSpec(field: "title", ascending: true),
            query: "",
            sourceID: nil
        )
        XCTAssertEqual(titleAnchors.map(\.letter), ["#", "A", "B", "S", "Z"])
        XCTAssertEqual(titleAnchors.first(where: { $0.letter == "S" })?.firstRowIndex, 3)
        XCTAssertEqual(titleAnchors.first(where: { $0.letter == "Z" })?.firstRowIndex, 4)

        // Non-alphabetical sort (duration) must hide rail by returning empty anchors
        let durationAnchors = try await store.alphabetIndexAnchors(
            sort: TrackSortSpec(field: "duration", ascending: true),
            query: "",
            sourceID: nil
        )
        XCTAssertTrue(durationAnchors.isEmpty)
    }

    func testWave1StudioPassEntitlementAndFallback() {
        var workspace = StudioWorkspaceExtensions(
            viewMode: .albumTracks,
            sidebarArtworkMode: .sleeve,
            browserPlacement: .left,
            browserFacetKeys: [
                BrowserPaneField.genre.rawValue,
                BrowserPaneField.albumArtist.rawValue,
                BrowserPaneField.album.rawValue,
                BrowserPaneField.year.rawValue,
                "virtual:mood"
            ],
            rightPanelSlots: [
                StudioRightPanelSlot(tabs: [
                    StudioRightPanelTab(content: .trackInfo, source: .selection),
                    StudioRightPanelTab(content: .meters, source: .playing)
                ]),
                StudioRightPanelSlot(content: .upNext, source: .playing)
            ],
            transportPlacement: .top,
            transportMetadata: StudioTransportMetadataTemplate(preset: .audiophile),
            seekbarStyle: .minimalLine,
            showStatusBar: true,
            browserPresentation: .thumbnails,
            thumbnailSize: .large,
            showAlphabetIndex: true,
            pinnedToolbarCommands: [.toggleEqualizer, .toggleAutoDJ]
        )
        let features = Set(workspace.usedStudioPassFeatures)
        // Strictly decorative workspace cosmetics belong in Studio Pass
        XCTAssertTrue(features.contains(.sidebarArtworkCard))
        XCTAssertTrue(features.contains(.premiumSeekbarStyle))
        // ALL functional layout, panel arrangement, hybrid view, thumbnail facets, metadata templates,
        // transport placement/height, status bar, alphabet index, and analytical meters are 100% free (D1/D2)
        XCTAssertFalse(features.contains(.albumAndTracksHybrid))
        XCTAssertFalse(features.contains(.topTransport))
        XCTAssertFalse(features.contains(.tabbedRightPanel))
        XCTAssertFalse(features.contains(.stackedRightPanel))
        XCTAssertFalse(features.contains(.transportMetadataTemplate))
        XCTAssertFalse(features.contains(.thumbnailBrowser))
        XCTAssertFalse(features.contains(.studioTransportHeight))
        XCTAssertFalse(features.contains(.statusBar))
        XCTAssertFalse(features.contains(.alphabetIndex))
        XCTAssertFalse(features.contains(.leftColumnBrowser))
        XCTAssertFalse(features.contains(.extendedBrowserFacets))
        XCTAssertFalse(features.contains(.customToolbarCommands))
        XCTAssertFalse(StudioSeekbarStyle.miniSpectrum.isStudioPass)

        let freeResolved = workspace.resolvedForEntitlement(hasStudioPass: false)
        // Only decorative ornaments fall back without Studio Pass
        XCTAssertEqual(freeResolved.sidebarArtworkMode, .off)
        XCTAssertEqual(freeResolved.seekbarStyle, .waveformBar)
        // Functional workspace customizations survive 100% free!
        XCTAssertEqual(freeResolved.viewMode, .albumTracks)
        XCTAssertEqual(freeResolved.transportPlacement, .top)
        XCTAssertEqual(freeResolved.transportMetadata.preset, .audiophile)
        XCTAssertEqual(freeResolved.browserPresentation, .thumbnails)
        XCTAssertEqual(freeResolved.rightPanelSlots.count, 2)
        XCTAssertTrue(freeResolved.rightPanelSlots[0].isTabbed)
        XCTAssertEqual(freeResolved.browserPlacement, .left)
        XCTAssertEqual(freeResolved.browserFacetKeys.count, 5)
        XCTAssertTrue(freeResolved.showStatusBar)
        XCTAssertTrue(freeResolved.showAlphabetIndex)
        XCTAssertEqual(freeResolved.pinnedToolbarCommands, [.toggleEqualizer, .toggleAutoDJ])

        // Original saved decorative settings remain untouched
        XCTAssertEqual(workspace.sidebarArtworkMode, .sleeve)
        XCTAssertEqual(workspace.seekbarStyle, .minimalLine)
        workspace.showStatusBar = true
        XCTAssertTrue(workspace.showStatusBar)
    }

    // MARK: - Wave 1 Remediation Evidence Tests (H2, H5, H7, H8, M5, M7, M8)

    func testWave1HostileMixedOverridesMaintainContrastUnderNormalAndIncreasedContrast() {
        let hostile = StudioThemeInheritanceOverrides(
            light: StudioThemeColorOverrideSet(
                canvasHex: "#000000",
                surfaceHex: "#FFFFFF",
                sidebarHex: "#888888",
                accentHex: "#FFFF00"
            ),
            dark: StudioThemeColorOverrideSet(
                canvasHex: "#FFFFFF",
                surfaceHex: "#000000",
                sidebarHex: "#777777",
                accentHex: "#001133"
            )
        )
        for isDark in [false, true] {
            for incContrast in [false, true] {
                let minText: Double = incContrast ? 7.0 : 4.5
                let minAccent: Double = incContrast ? 7.0 : 4.5
                let resolved = StudioColorResolver.resolve(
                    skin: isDark ? .graphite : .paper,
                    isDark: isDark,
                    accentSource: .preset(.vermilion),
                    accessibility: StudioAccessibilityFlags(
                        increaseContrast: incContrast,
                        reduceTransparency: false,
                        differentiateWithoutColor: false,
                        reduceMotion: false
                    ),
                    themeOverrides: hostile
                )
                XCTAssertTrue(resolved.overridesAdjustedForReadability, "Hostile overrides must report readability adjustment (dark=\(isDark), inc=\(incContrast))")
                for bg in resolved.surfaces.allReadingBackgrounds {
                    XCTAssertGreaterThanOrEqual(
                        resolved.surfaces.text.contrastRatio(against: bg),
                        minText,
                        "Primary text failed contrast on dark=\(isDark) inc=\(incContrast)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        resolved.surfaces.detail.contrastRatio(against: bg),
                        minText,
                        "Detail text failed contrast on dark=\(isDark) inc=\(incContrast)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        resolved.accent.foreground.contrastRatio(against: bg),
                        minAccent,
                        "Accent foreground failed contrast on dark=\(isDark) inc=\(incContrast)"
                    )
                }
                XCTAssertGreaterThanOrEqual(
                    resolved.accent.onFill.contrastRatio(against: resolved.accent.fill),
                    minText,
                    "Button onFill failed contrast on dark=\(isDark) inc=\(incContrast)"
                )
            }
        }
        XCTAssertEqual(hostile.light.canvasHex, "#000000")
        XCTAssertEqual(hostile.dark.canvasHex, "#FFFFFF")
    }

    func testWave1MidLuminanceAndPresetIncreaseContrastMeetSevenToOne() {
        // H5: Ordinary mid-luminance grays and all 10 curated presets MUST hit >= 7.0:1 button contrast under Increase Contrast
        // while keeping swatch == requested.
        let midCustomHexes = ["#777777", "#808080", "#6E7B8B", "#7A6F5D"]
        let flags = StudioAccessibilityFlags(
            increaseContrast: true,
            reduceTransparency: false,
            differentiateWithoutColor: false,
            reduceMotion: false
        )
        for hex in midCustomHexes {
            let requested = StudioSRGB(hex: hex)!
            for isDark in [false, true] {
                let resolved = StudioColorResolver.resolve(
                    skin: isDark ? .graphite : .paper,
                    isDark: isDark,
                    accentSource: .custom(hex: hex),
                    accessibility: flags
                )
                XCTAssertEqual(resolved.accent.swatch, requested, "Swatch must preserve requested custom color \(hex)")
                XCTAssertGreaterThanOrEqual(
                    resolved.accent.onFill.contrastRatio(against: resolved.accent.fill),
                    7.0,
                    "Mid-luminance custom accent \(hex) failed 7:1 Increase Contrast button fill (dark=\(isDark))"
                )
                for bg in resolved.surfaces.allReadingBackgrounds {
                    XCTAssertGreaterThanOrEqual(
                        resolved.accent.foreground.contrastRatio(against: bg),
                        7.0,
                        "Mid-luminance custom accent \(hex) failed 7:1 foreground contrast (dark=\(isDark))"
                    )
                }
            }
        }
        for preset in StudioAccentPresetID.allCases {
            for isDark in [false, true] {
                let resolved = StudioColorResolver.resolve(
                    skin: isDark ? .studio : .paper,
                    isDark: isDark,
                    accentSource: .preset(preset),
                    accessibility: flags
                )
                XCTAssertGreaterThanOrEqual(
                    resolved.accent.onFill.contrastRatio(against: resolved.accent.fill),
                    7.0,
                    "Preset \(preset.rawValue) failed 7:1 Increase Contrast button fill (dark=\(isDark))"
                )
                for bg in resolved.surfaces.allReadingBackgrounds {
                    XCTAssertGreaterThanOrEqual(
                        resolved.accent.foreground.contrastRatio(against: bg),
                        7.0,
                        "Preset \(preset.rawValue) failed 7:1 foreground contrast (dark=\(isDark))"
                    )
                }
            }
        }
    }

    func testWave1ImportValidationRejectsOversizedTokensInvalidKeysAndDuplicateInspectors() throws {
        // M5: Build every invalid fixture by mutating ONE field of an otherwise completely valid encoded StudioLayoutDocument,
        // and assert the SPECIFIC StudioDocumentError.invalidField(field:...) so unrelated decoding failures cannot pass.
        let baseDoc = StudioLayoutDocument(name: "Valid Base", layout: WorkspaceLayout(name: "Valid Base"))
        let baseData = try baseDoc.encodeValidated()
        func makeMutatedData(_ mutateExtensions: (inout [String: Any]) -> Void) throws -> Data {
            var root = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
            var ext = try XCTUnwrap(root["extensions"] as? [String: Any])
            mutateExtensions(&ext)
            root["extensions"] = ext
            return try JSONSerialization.data(withJSONObject: root)
        }
        func assertInvalidField(_ data: Data, expectedField: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try StudioLayoutDocument.decodeValidated(from: data), file: file, line: line) { error in
                guard case StudioDocumentError.invalidField(let field, _) = error else {
                    XCTFail("Expected StudioDocumentError.invalidField(\(expectedField)), got \(error)", file: file, line: line)
                    return
                }
                XCTAssertEqual(field, expectedField, file: file, line: line)
            }
        }

        // 1. Oversized line1Tokens array (> 8 tokens)
        let oversizedData = try makeMutatedData { ext in
            ext["transportMetadata"] = [
                "preset": "custom",
                "line1Tokens": [
                    ["title": [:]], ["artist": [:]], ["album": [:]], ["year": [:]],
                    ["genre": [:]], ["format": [:]], ["bitDepth": [:]], ["sampleRate": [:]], ["dynamicRange": [:]]
                ],
                "line2Tokens": []
            ]
        }
        assertInvalidField(oversizedData, expectedField: "transportMetadata.line1Tokens")

        // 2. Invalid custom field key
        let badKeyData = try makeMutatedData { ext in
            ext["transportMetadata"] = [
                "preset": "custom",
                "line1Tokens": [["customField": ["_0": "<script>alert(1)</script>"]]],
                "line2Tokens": []
            ]
        }
        assertInvalidField(badKeyData, expectedField: "transportMetadata.line1Tokens")

        // 3. Unsupported separator
        let badSepData = try makeMutatedData { ext in
            ext["transportMetadata"] = [
                "preset": "custom",
                "line1Tokens": [["title": [:]], ["separator": ["_0": " ||| "]], ["artist": [:]]],
                "line2Tokens": []
            ]
        }
        assertInvalidField(badSepData, expectedField: "transportMetadata.line1Tokens")

        // 4. Duplicate Inspector across two slots
        let id1 = UUID().uuidString
        let id2 = UUID().uuidString
        let dupInspectorData = try makeMutatedData { ext in
            ext["rightPanelSlots"] = [
                ["id": UUID().uuidString, "tabs": [["id": id1, "content": "inspector", "source": "selection"]], "activeTabID": id1],
                ["id": UUID().uuidString, "tabs": [["id": id2, "content": "inspector", "source": "selection"]], "activeTabID": id2]
            ]
        }
        assertInvalidField(dupInspectorData, expectedField: "rightPanelSlots")

        // 5. Too many right panel slots (> 2) must be rejected before normalization!
        let s1 = UUID().uuidString
        let s2 = UUID().uuidString
        let s3 = UUID().uuidString
        let threeSlotsData = try makeMutatedData { ext in
            ext["rightPanelSlots"] = [
                ["id": UUID().uuidString, "tabs": [["id": s1, "content": "trackInfo", "source": "selection"]], "activeTabID": s1],
                ["id": UUID().uuidString, "tabs": [["id": s2, "content": "upNext", "source": "playing"]], "activeTabID": s2],
                ["id": UUID().uuidString, "tabs": [["id": s3, "content": "liveLyrics", "source": "playing"]], "activeTabID": s3]
            ]
        }
        assertInvalidField(threeSlotsData, expectedField: "rightPanelSlots")

        // 6. Duplicate tab module inside one slot must be rejected before normalization!
        let d1 = UUID().uuidString
        let d2 = UUID().uuidString
        let dupTabModuleData = try makeMutatedData { ext in
            ext["rightPanelSlots"] = [
                [
                    "id": UUID().uuidString,
                    "tabs": [
                        ["id": d1, "content": "upNext", "source": "playing"],
                        ["id": d2, "content": "upNext", "source": "playing"]
                    ],
                    "activeTabID": d1
                ]
            ]
        }
        assertInvalidField(dupTabModuleData, expectedField: "rightPanelSlots")

        // 7. More than 4 pinned toolbar commands must be rejected before normalization!
        let fivePinnedData = try makeMutatedData { ext in
            ext["pinnedToolbarCommands"] = [
                "toggleAutoDJ", "toggleEqualizer", "cycleReplayGain", "toggleTheaterMode", "toggleStatusBar"
            ]
        }
        assertInvalidField(fivePinnedData, expectedField: "pinnedToolbarCommands")

        // 8. Valid 2-slot, 5-tab layout encodes & decodes cleanly preserving all 5 tabs & active IDs
        let slot0Tabs = [
            StudioRightPanelTab(content: .trackInfo, source: .selection),
            StudioRightPanelTab(content: .artwork, source: .playing),
            StudioRightPanelTab(content: .liveLyrics, source: .playing)
        ]
        let slot1Tabs = [
            StudioRightPanelTab(content: .upNext, source: .playing),
            StudioRightPanelTab(content: .inspector, source: .selection)
        ]
        let validExt = StudioWorkspaceExtensions(
            rightPanelSlots: [
                StudioRightPanelSlot(tabs: slot0Tabs, activeTabID: slot0Tabs[1].id),
                StudioRightPanelSlot(tabs: slot1Tabs, activeTabID: slot1Tabs[1].id)
            ],
            transportPlacement: .top,
            showStatusBar: true
        )
        let validDoc = StudioLayoutDocument(name: "Five Tabs", layout: WorkspaceLayout(name: "Five Tabs", studioExtensions: validExt))
        let encoded = try validDoc.encodeValidated()
        let decoded = try StudioLayoutDocument.decodeValidated(from: encoded)
        XCTAssertEqual(decoded.extensions.rightPanelSlots.count, 2)
        XCTAssertEqual(decoded.extensions.rightPanelSlots[0].tabs.count, 3)
        XCTAssertEqual(decoded.extensions.rightPanelSlots[1].tabs.count, 2)
        XCTAssertEqual(decoded.extensions.rightPanelSlots[0].activeTabID, slot0Tabs[1].id)
        XCTAssertEqual(decoded.extensions.rightPanelSlots[1].activeTabID, slot1Tabs[1].id)
    }

    func testWave1MultiValuedFacetArtworkMatchesSplitFacetsDeterministically() async throws {
        // M7: Multi-valued genres & artists split identically to fetchDistinctBrowserFacets,
        // and both (hash, path) come from ONE deterministic track.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-m7-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let db = try LibraryDatabase(url: tmpDir.appendingPathComponent("m7.sqlite"))

        let tNoArt = Track(
            filePath: "/m7/01-noart.flac",
            format: .flac,
            durationSeconds: 120,
            artworkHash: nil,
            title: "No Art",
            artists: ["Miles", "Elena"],
            album: "Split Album",
            albumArtists: ["Miles", "Elena"],
            genres: ["Jazz", "Electronic"]
        )
        let tWithArt = Track(
            filePath: "/m7/02-art.flac",
            format: .flac,
            durationSeconds: 180,
            artworkHash: "hash-shared-art",
            title: "With Art",
            artists: ["Miles", "Elena"],
            album: "Split Album",
            albumArtists: ["Miles", "Elena"],
            genres: ["Jazz", "Electronic"]
        )
        try await db.upsertTracks([tNoArt, tWithArt])

        let artMaps = try await db.fetchFacetRepresentativeArtwork(fields: [.genre, .artist, .albumArtist], sourceID: nil)
        XCTAssertEqual(artMaps.count, 3)

        // Every split individual value must match the deterministic track with artwork (hash AND path from tWithArt)
        for genre in ["Jazz", "Electronic"] {
            let entry = try XCTUnwrap(artMaps[0][genre], "Missing split genre artwork for \(genre)")
            XCTAssertEqual(entry.hash, "hash-shared-art")
            XCTAssertEqual(entry.path, "/m7/02-art.flac")
        }
        for artist in ["Miles", "Elena"] {
            let entry = try XCTUnwrap(artMaps[1][artist], "Missing split artist artwork for \(artist)")
            XCTAssertEqual(entry.hash, "hash-shared-art")
            XCTAssertEqual(entry.path, "/m7/02-art.flac")
        }
        let joinedAlbumArtist = try XCTUnwrap(artMaps[2]["Miles; Elena"], "Album Artist must match joined facet format")
        XCTAssertEqual(joinedAlbumArtist.hash, "hash-shared-art")
        XCTAssertEqual(joinedAlbumArtist.path, "/m7/02-art.flac")
    }

    func testWave1DormantPremiumPreservationOnFreeMerge() {
        let savedLook = StudioAppearancePreferences(
            skin: .obsidian,
            scheme: .dark,
            accentSource: .preset(.amber),
            customFonts: StudioCustomFonts(
                headings: StudioFontRoleSpec(familyName: "Georgia", weight: .semibold),
                body: StudioFontRoleSpec(familyName: "Helvetica Neue", weight: .regular),
                technical: StudioFontRoleSpec(familyName: "Menlo", weight: .regular)
            ),
            themeOverrides: StudioThemeInheritanceOverrides(
                dark: StudioThemeColorOverrideSet(canvasHex: "#101215")
            )
        )
        let baseFreeLook = savedLook.resolvedForEntitlement(hasStudioPass: false)
        var editedFreeLook = baseFreeLook
        editedFreeLook.accentSource = .preset(.vermilion)
        let mergedLook = savedLook.mergingFreeChanges(from: editedFreeLook, baselineFree: baseFreeLook)
        XCTAssertEqual(mergedLook.skin, .obsidian)
        XCTAssertEqual(mergedLook.customFonts, savedLook.customFonts)
        XCTAssertEqual(mergedLook.themeOverrides, savedLook.themeOverrides)
        XCTAssertEqual(mergedLook.lastFreeAccent, .preset(.vermilion))

        let savedWorkspace = StudioWorkspaceExtensions(
            sidebarArtworkMode: .sleeve,
            rightPanelSlots: [
                StudioRightPanelSlot(tabs: [
                    StudioRightPanelTab(content: .trackInfo, source: .selection),
                    StudioRightPanelTab(content: .liveLyrics, source: .playing)
                ]),
                StudioRightPanelSlot(content: .upNext, source: .playing)
            ],
            transportPlacement: .top,
            seekbarStyle: .minimalLine,
            showStatusBar: true,
            browserPresentation: .thumbnails,
            showAlphabetIndex: true
        )
        let baseFreeWS = savedWorkspace.resolvedForEntitlement(hasStudioPass: false)
        var editedFreeWS = baseFreeWS
        editedFreeWS.hideEmptySidebarSections = true
        let mergedWS = savedWorkspace.mergingFreeChanges(from: editedFreeWS, baselineFree: baseFreeWS)
        XCTAssertEqual(mergedWS.sidebarArtworkMode, .sleeve, "Dormant decorative sidebar sleeve must survive free edits")
        XCTAssertEqual(mergedWS.seekbarStyle, .minimalLine, "Dormant decorative thin seekbar must survive free edits")
        XCTAssertEqual(mergedWS.transportPlacement, .top)
        XCTAssertEqual(mergedWS.rightPanelSlots.count, 2)
        XCTAssertTrue(mergedWS.showStatusBar)
        XCTAssertTrue(mergedWS.hideEmptySidebarSections)

        let savedListening = StudioListeningPreferences(
            theaterStage: .hifiConsole,
            theaterPresentation: .workspaceTab,
            miniPlayerStyle: .compactDeck,
            miniPlayerDock: .topEdge,
            miniPlayerAlwaysOnTop: false
        )
        let baseFreeListening = savedListening.resolvedForEntitlement(hasStudioPass: false)
        var editedFreeListening = baseFreeListening
        editedFreeListening.miniPlayerAlwaysOnTop = true
        let mergedListening = savedListening.mergingFreeChanges(from: editedFreeListening, baselineFree: baseFreeListening)
        XCTAssertEqual(mergedListening.theaterPresentation, .workspaceTab)
        XCTAssertEqual(mergedListening.miniPlayerDock, .topEdge)
        XCTAssertTrue(mergedListening.miniPlayerAlwaysOnTop)
    }

    func testWave1Scale200kAlphabetAnchorsUnloadedPageJumpAndScopedStats() async throws {
        // H7, H8, M7, M8: 200,000-track SQLite scale verification
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-200k-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("scale200k.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let prefixes = [
            "01", "Alpha", "Bravo", "Charlie", "Delta", "Éclair", "Foxtrot", "Golf",
            "Hotel", "India", "Juliet", "Kilo", "Lima", "Mike", "November", "Oscar",
            "Papa", "Quebec", "Romeo", "Sierra", "Tango", "Uniform", "Victor",
            "Whiskey", "Xray", "Yankee", "Zulu", "夜明け"
        ]
        let batchSize = 10_000
        let totalCount = 200_000
        for batchStart in stride(from: 0, to: totalCount, by: batchSize) {
            var batch: [Track] = []
            batch.reserveCapacity(batchSize)
            for i in batchStart..<(batchStart + batchSize) {
                let p = prefixes[i % prefixes.count]
                let artist = "Artist \(p)"
                let album = "Album \(p) \(i % 40)"
                batch.append(Track(
                    filePath: "/scale200k/\(i).flac",
                    fileSize: 30_000_000,
                    format: .flac,
                    durationSeconds: 240.0,
                    artworkHash: "art-\(i % 28)",
                    title: "\(p) Track \(i)",
                    artists: [artist],
                    album: album,
                    albumArtists: [artist],
                    genres: [i % 2 == 0 ? "Jazz" : "Classical"],
                    year: i % 5 == 0 ? 1995 : 2020
                ))
            }
            try await db.upsertTracks(batch)
        }

        let store = VirtualizedTrackStore(database: db, pageSize: 200)
        let sort = TrackSortSpec(field: "title", ascending: true)

        // 1. Cold alphabet index computation on 200k tracks
        let coldStart = ContinuousClock.now
        let anchors = try await store.alphabetIndexAnchors(sort: sort, query: "", sourceID: nil)
        let coldElapsed = coldStart.duration(to: .now)
        let coldMs = Double(coldElapsed.components.seconds) * 1000.0 + Double(coldElapsed.components.attoseconds) / 1e15
        XCTAssertTrue(anchors.contains(where: { $0.letter == "#" }))
        XCTAssertTrue(anchors.contains(where: { $0.letter == "E" }))
        XCTAssertTrue(anchors.contains(where: { $0.letter == "S" }))
        XCTAssertTrue(anchors.contains(where: { $0.letter == "Z" }))
        XCTAssertTrue(anchors.contains(where: { $0.letter == "漢" }), "Non-Latin CJK must get distinct bucket instead of collapsing into #")
        XCTAssertLessThan(coldMs, timeLimit(500), "Cold 200k alphabet index took \(coldMs) ms")

        // 2. Warm cached hit
        let warmStart = ContinuousClock.now
        let warmAnchors = try await store.alphabetIndexAnchors(sort: sort, query: "", sourceID: nil)
        let warmElapsed = warmStart.duration(to: .now)
        let warmMs = Double(warmElapsed.components.seconds) * 1000.0 + Double(warmElapsed.components.attoseconds) / 1e15
        XCTAssertEqual(warmAnchors, anchors)
        XCTAssertLessThan(warmMs, timeLimit(25), "Warm cached 200k alphabet index took \(warmMs) ms")

        // 3. Direct jump to unloaded "S" and "Z" sections must fetch ONLY the destination page
        //    AND verify the EXACT row at firstRowIndex starts with "S" / "Z" (proving collation alignment, M8)!
        let pagesBefore = store.fetchedPageCountForDiagnostics
        let sAnchor = try XCTUnwrap(anchors.first(where: { $0.letter == "S" }))
        let zAnchor = try XCTUnwrap(anchors.first(where: { $0.letter == "Z" }))
        let jumpStart = ContinuousClock.now
        let sPage = try await store.prefetchPage(pageIndex: sAnchor.firstRowIndex / store.pageSize, sort: sort, query: "", sourceID: nil)
        let zPage = try await store.prefetchPage(pageIndex: zAnchor.firstRowIndex / store.pageSize, sort: sort, query: "", sourceID: nil)
        let jumpElapsed = jumpStart.duration(to: .now)
        let jumpMs = Double(jumpElapsed.components.seconds) * 1000.0 + Double(jumpElapsed.components.attoseconds) / 1e15
        let pagesAfter = store.fetchedPageCountForDiagnostics
        XCTAssertEqual(pagesAfter - pagesBefore, 2, "Direct jumps to S and Z must load exactly 2 pages, never intermediate pages")
        let sLocalIdx = sAnchor.firstRowIndex % store.pageSize
        let zLocalIdx = zAnchor.firstRowIndex % store.pageSize
        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: sPage[sLocalIdx].title), "S", "Row at S anchor offset must start with S (got \(sPage[sLocalIdx].title))")
        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: zPage[zLocalIdx].title), "Z", "Row at Z anchor offset must start with Z (got \(zPage[zLocalIdx].title))")
        if sLocalIdx > 0 {
            XCTAssertNotEqual(LibraryDatabase.alphabetBucket(for: sPage[sLocalIdx - 1].title), "S", "Row immediately before S anchor must precede S")
        }
        XCTAssertLessThan(jumpMs, timeLimit(250), "Direct unloaded jumps at 200k took \(jumpMs) ms")

        // 4. Single-scope SQLite Status Bar aggregate on 200k tracks
        let aggStart = ContinuousClock.now
        let fullStats = try await store.scopeAggregateStats(
            query: "",
            sourceID: nil,
            selectedTrackIDs: nil,
            virtualTags: VirtualTagDefinition.builtIns
        )
        let aggElapsed = aggStart.duration(to: .now)
        let aggMs = Double(aggElapsed.components.seconds) * 1000.0 + Double(aggElapsed.components.attoseconds) / 1e15
        XCTAssertEqual(fullStats.count, totalCount)
        XCTAssertEqual(fullStats.durationSeconds, Double(totalCount) * 240.0, accuracy: 0.1)
        XCTAssertEqual(fullStats.totalBytes, Int64(totalCount) * 30_000_000)
        XCTAssertLessThan(aggMs, timeLimit(750), "200k scope aggregate took \(aggMs) ms")

        // 5. H8 & M8 broadened 200k query benchmarks:
        //    (a) Broad pureSQLFilter ("year:1995" -> 40,000 matches, alphabetically sorted):
        //        verify BOTH exact destination rows at S & Z offsets AND preceding row boundary!
        let yearStart = ContinuousClock.now
        let yearAnchors = try await store.alphabetIndexAnchors(sort: sort, query: "year:1995", sourceID: nil)
        let yearStats = try await store.scopeAggregateStats(query: "year:1995", sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        let yearS = try XCTUnwrap(yearAnchors.first(where: { $0.letter == "S" }))
        let yearZ = try XCTUnwrap(yearAnchors.first(where: { $0.letter == "Z" }))
        let yearSPage = try await store.prefetchPage(pageIndex: yearS.firstRowIndex / store.pageSize, sort: sort, query: "year:1995", sourceID: nil)
        let yearZPage = try await store.prefetchPage(pageIndex: yearZ.firstRowIndex / store.pageSize, sort: sort, query: "year:1995", sourceID: nil)
        let yearElapsed = yearStart.duration(to: .now)
        let yearMs = Double(yearElapsed.components.seconds) * 1000.0 + Double(yearElapsed.components.attoseconds) / 1e15
        XCTAssertEqual(yearStats.count, totalCount / 5)
        let yearSLocal = yearS.firstRowIndex % store.pageSize
        let yearZLocal = yearZ.firstRowIndex % store.pageSize
        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: yearSPage[yearSLocal].title), "S", "Broad filtered S anchor must land on S track (got \(yearSPage[yearSLocal].title))")
        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: yearZPage[yearZLocal].title), "Z", "Broad filtered Z anchor must land on Z track (got \(yearZPage[yearZLocal].title))")
        if yearSLocal > 0 {
            XCTAssertNotEqual(LibraryDatabase.alphabetBucket(for: yearSPage[yearSLocal - 1].title), "S", "Row before broad filtered S anchor must precede S")
        }
        XCTAssertLessThan(yearMs, timeLimit(1_500), "200k broad pureSQLFilter year:1995 anchors + stats + jumps took \(yearMs) ms")

        //    (b) Broad FTS ("genre:Jazz" -> 100,000 matches): in the chosen order, with anchors and exact totals.
        let jazzStart = ContinuousClock.now
        let jazzAnchors = try await store.alphabetIndexAnchors(sort: sort, query: "genre:Jazz", sourceID: nil)
        let jazzStats = try await store.scopeAggregateStats(query: "genre:Jazz", sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        let jazzElapsed = jazzStart.duration(to: .now)
        let jazzMs = Double(jazzElapsed.components.seconds) * 1000.0 + Double(jazzElapsed.components.attoseconds) / 1e15
        let jazzTango = try XCTUnwrap(jazzAnchors.first { $0.letter == "T" }).firstRowIndex
        let jazzPage = try await store.fetchPage(offset: jazzTango - 1, limit: 2, sort: sort, query: "genre:Jazz")
        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: jazzPage[1].title), "T")
        XCTAssertNotEqual(LibraryDatabase.alphabetBucket(for: jazzPage[0].title), "T")
        XCTAssertEqual(jazzStats.count, totalCount / 2)
        XCTAssertLessThan(jazzMs, timeLimit(1_500), "200k genre:Jazz stats took \(jazzMs) ms")

        let cjkStart = ContinuousClock.now
        let cjkAnchors = try await store.alphabetIndexAnchors(sort: sort, query: "夜明け", sourceID: nil)
        let cjkStats = try await store.scopeAggregateStats(query: "夜明け", sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        let cjkElapsed = cjkStart.duration(to: .now)
        let cjkMs = Double(cjkElapsed.components.seconds) * 1000.0 + Double(cjkElapsed.components.attoseconds) / 1e15
        XCTAssertEqual(cjkAnchors.map(\.letter), ["漢"])
        XCTAssertGreaterThan(cjkStats.count, 7_000)
        XCTAssertLessThan(cjkMs, timeLimit(1_500), "200k CJK free-text SQL fast-path took \(cjkMs) ms")

        let vtStart = ContinuousClock.now
        let vtAnchors = try await store.alphabetIndexAnchors(sort: sort, query: "virtual:decade:1990s", sourceID: nil)
        let vtStats = try await store.scopeAggregateStats(query: "virtual:decade:1990s", sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        let vtElapsed = vtStart.duration(to: .now)
        let vtMs = Double(vtElapsed.components.seconds) * 1000.0 + Double(vtElapsed.components.attoseconds) / 1e15
        XCTAssertEqual(vtStats.count, totalCount / 5)
        XCTAssertFalse(vtAnchors.isEmpty)

        // 6. Cold virtualized facet representative artwork returns real hashes without full hydration
        let artMaps = try await db.fetchFacetRepresentativeArtwork(fields: [.genre, .albumArtist], sourceID: nil)
        XCTAssertEqual(artMaps.count, 2)
        XCTAssertNotNil(artMaps[0]["Jazz"]?.hash)
        XCTAssertNotNil(artMaps[1]["Artist Sierra"]?.hash)

        print(String(format: "[200k SCALE METRICS] coldAlpha=%.2fms warmAlpha=%.2fms dualJump=%.2fms scopeAgg=%.2fms year1995=%.2fms jazzStats=%.2fms cjk=%.2fms vtag=%.2fms pagesLoaded=%d",
                     coldMs, warmMs, jumpMs, aggMs, yearMs, jazzMs, cjkMs, vtMs, pagesAfter - pagesBefore))
    }

    func testWave1FreeTextCJKPerformerMoodStyleAndCustomFieldParity() async throws {
        // H7/H8: Single free-text CJK search matching ONLY performers, moods, styles, or custom-field VALUES
        // must produce identical visible rows, alphabet anchors, and Status Bar aggregate stats,
        // while rejecting decoy matches that only appear in custom-field KEYS.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-cjk-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let db = try LibraryDatabase(url: tmpDir.appendingPathComponent("cjk_parity.sqlite"))

        let performerTrack = Track(
            filePath: "/cjk/1.flac", fileSize: 11_000_000, format: .flac, durationSeconds: 201,
            title: "Alpha Suite", artists: ["Studio Ensemble"], album: "Sessions",
            performers: ["チェロ奏者 佐藤"]
        )
        let moodTrack = Track(
            filePath: "/cjk/2.flac", fileSize: 12_000_000, format: .flac, durationSeconds: 202,
            title: "Bravo Etude", artists: ["Studio Ensemble"], album: "Sessions",
            moods: ["静寂の夜"]
        )
        let styleTrack = Track(
            filePath: "/cjk/3.flac", fileSize: 13_000_000, format: .flac, durationSeconds: 203,
            title: "Charlie Sonata", artists: ["Studio Ensemble"], album: "Sessions",
            styles: ["室内楽モダン"]
        )
        let customValTrack = Track(
            filePath: "/cjk/4.flac", fileSize: 14_000_000, format: .flac, durationSeconds: 204,
            title: "Delta Nocturne", artists: ["Studio Ensemble"], album: "Sessions",
            customFields: ["EDITION": ["特製リマスター"]]
        )
        let customKeyDecoy = Track(
            filePath: "/cjk/5.flac", fileSize: 15_000_000, format: .flac, durationSeconds: 205,
            title: "Zulu Decoy", artists: ["Studio Ensemble"], album: "Sessions",
            customFields: ["チェロ奏者": ["Plain Value Only"]]
        )
        try await db.upsertTracks([performerTrack, moodTrack, styleTrack, customValTrack, customKeyDecoy])

        let store = VirtualizedTrackStore(database: db, pageSize: 50)
        let sort = TrackSortSpec(field: "title", ascending: true)

        let cases: [(query: String, expectedTrack: Track, expectedLetter: String)] = [
            ("チェロ奏者", performerTrack, "A"),
            ("静寂", moodTrack, "B"),
            ("室内楽", styleTrack, "C"),
            ("特製リマスター", customValTrack, "D")
        ]

        for testCase in cases {
            let page = try await store.fetchPage(offset: 0, limit: 50, sort: sort, query: testCase.query, sourceID: nil)
            let anchors = try await store.alphabetIndexAnchors(sort: sort, query: testCase.query, sourceID: nil)
            let stats = try await store.scopeAggregateStats(query: testCase.query, sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)

            XCTAssertEqual(page.map(\.id), [testCase.expectedTrack.id], "Visible rows mismatch for '\(testCase.query)'")
            XCTAssertEqual(anchors.map(\.letter), [testCase.expectedLetter], "Alphabet anchor mismatch for '\(testCase.query)'")
            XCTAssertEqual(anchors.first?.firstRowIndex, 0)
            XCTAssertEqual(stats.count, 1, "Status Bar stats count mismatch for '\(testCase.query)'")
            XCTAssertEqual(stats.totalBytes, testCase.expectedTrack.fileSize, "Status Bar bytes mismatch for '\(testCase.query)'")
            XCTAssertEqual(stats.durationSeconds, testCase.expectedTrack.durationSeconds, accuracy: 0.1)
        }

        // Quoted trailing whitespace ("静寂 ") must preserve rawNeedle and return 0 across page, anchors, AND stats!
        let quotedSpaceQuery = "\"静寂 \""
        let qsPage = try await store.fetchPage(offset: 0, limit: 50, sort: sort, query: quotedSpaceQuery, sourceID: nil)
        let qsAnchors = try await store.alphabetIndexAnchors(sort: sort, query: quotedSpaceQuery, sourceID: nil)
        let qsStats = try await store.scopeAggregateStats(query: quotedSpaceQuery, sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        XCTAssertTrue(qsPage.isEmpty, "Quoted trailing whitespace must not match '静寂の夜'")
        XCTAssertTrue(qsAnchors.isEmpty, "Quoted trailing whitespace anchors must agree with empty page")
        XCTAssertEqual(qsStats.count, 0, "Quoted trailing whitespace stats must agree with empty page")

        // NFC/NFD byte-sequence LIKE pattern parity: stored NFD decomposed Japanese dakuten ("か\u{3099}" = "が")
        // matched by NFC precomposed query ("が") across page, anchors, and stats!
        let nfdPerformer = "か\u{3099}きくけこ"
        let nfdTrack = Track(
            filePath: "/cjk/6.flac", fileSize: 16_000_000, format: .flac, durationSeconds: 206,
            title: "Echo Sonata", artists: ["Studio Ensemble"], album: "Sessions",
            performers: [nfdPerformer]
        )
        try await db.upsertTracks([nfdTrack])
        store.invalidate()
        let nfcQuery = "がき"
        let nfcPage = try await store.fetchPage(offset: 0, limit: 50, sort: sort, query: nfcQuery, sourceID: nil)
        let nfcAnchors = try await store.alphabetIndexAnchors(sort: sort, query: nfcQuery, sourceID: nil)
        let nfcStats = try await store.scopeAggregateStats(query: nfcQuery, sourceID: nil, selectedTrackIDs: nil, virtualTags: VirtualTagDefinition.builtIns)
        XCTAssertEqual(nfcPage.map(\.id), [nfdTrack.id], "NFC query must match NFD-stored performer")
        XCTAssertEqual(nfcAnchors.map(\.letter), ["E"])
        XCTAssertEqual(nfcStats.count, 1)
    }

    func testWaveG4CollectionsArchivalInksFramesEvaluatorAndPracticeLoops() async throws {
        // 1. All 8 new archival inks & all 4 Studio Collections meet 4.5:1 normal and 7.0:1 Increase Contrast
        let archivalInks: [StudioAccentPresetID] = [
            .prussianInk, .terracotta, .burnishedBrass, .pineSlate,
            .oxblood, .machinedTitanium, .indigoCarbon, .oliveDrab
        ]
        let sampleArt = ArtworkColorSeed(
            primary: StudioSRGB(hex: "#E64A19")!,
            secondary: StudioSRGB(hex: "#1E88E5")!
        )
        for ink in archivalInks {
            XCTAssertTrue(ink.isStudioPass)
            for isDark in [false, true] {
                for ic in [false, true] {
                    let minRatio = ic ? 7.0 : 4.5
                    let resolved = StudioColorResolver.resolve(
                        skin: isDark ? .graphite : .paper,
                        isDark: isDark,
                        accentSource: .preset(ink),
                        artworkMatching: .fullAtmosphere,
                        artworkSeed: sampleArt,
                        accessibility: StudioAccessibilityFlags(increaseContrast: ic)
                    )
                    for bg in resolved.surfaces.allReadingBackgrounds {
                        XCTAssertGreaterThanOrEqual(
                            resolved.accent.foreground.contrastRatio(against: bg),
                            minRatio,
                            "Archival ink \(ink) dark=\(isDark) ic=\(ic) failed contrast"
                        )
                    }
                    XCTAssertGreaterThanOrEqual(resolved.surfaces.text.contrastRatio(against: resolved.transportBackground), minRatio)
                    XCTAssertGreaterThanOrEqual(resolved.surfaces.detail.contrastRatio(against: resolved.transportBackground), minRatio)
                }
            }
        }

        // 2. All 4 Living Lookbook collections apply cleanly and preserve functional preferences
        for recipe in StudioCollectionRecipe.allRecipes {
            var base = StudioAppearancePreferences.default
            base.lastFreeSkin = .paper
            let applied = recipe.appliedAppearance(to: base)
            XCTAssertEqual(applied.lastFreeSkin, .paper)
            XCTAssertTrue(recipe.matches(appearance: applied, frame: recipe.artworkFrame))
            let isDark = recipe.scheme == .dark
            let resolved = StudioColorResolver.resolve(
                skin: applied.skin,
                isDark: isDark,
                accentSource: applied.accentSource,
                artworkMatching: applied.artworkMatching,
                artworkSeed: sampleArt,
                typographyOverride: applied.typographyOverride,
                themeOverrides: applied.themeOverrides
            )
            XCTAssertGreaterThanOrEqual(resolved.surfaces.text.contrastRatio(against: resolved.surfaces.canvas), 4.5)
            XCTAssertGreaterThanOrEqual(resolved.surfaces.text.contrastRatio(against: resolved.transportBackground), 4.5)
        }

        // 3. Subtle Tint is FREE on Mac & Mobile; Editorial Wash degrades to Subtle Tint when unentitled
        XCTAssertFalse(StudioArtworkMatchingMode.subtleChromeWash.isStudioPassOnMac)
        XCTAssertFalse(StudioArtworkMatchingMode.subtleChromeWash.isStudioPassOnMobile)
        XCTAssertTrue(StudioArtworkMatchingMode.fullAtmosphere.isStudioPassOnMac)
        var subtlePrefs = StudioAppearancePreferences.default
        subtlePrefs.artworkMatching = .subtleChromeWash
        XCTAssertTrue(subtlePrefs.usedStudioPassFeatures.isEmpty)
        XCTAssertEqual(subtlePrefs.resolvedForEntitlement(hasStudioPass: false, isMobile: false).artworkMatching, .subtleChromeWash)
        var washPrefs = StudioAppearancePreferences.default
        washPrefs.artworkMatching = .fullAtmosphere
        XCTAssertEqual(washPrefs.resolvedForEntitlement(hasStudioPass: false, isMobile: false).artworkMatching, .subtleChromeWash)

        // 4. Legacy frame serialization & pixel-snapped metrics across all 4 LOD tiers
        let legacyJSON = Data("[\"clean\",\"keyline\",\"sleeve\",\"floatingPrint\",\"jewelCase\"]".utf8)
        let decodedFrames = try JSONDecoder().decode([StudioArtworkFrameStyle].self, from: legacyJSON)
        XCTAssertEqual(decodedFrames, [.clean, .keyline, .sleeve, .floatingPrint, .jewelCase])
        XCTAssertEqual(StudioArtworkFrameMetrics.compute(style: .sleeve, slotSize: 36).discGrooveRadii.count, 0)
        XCTAssertEqual(StudioArtworkFrameMetrics.compute(style: .sleeve, slotSize: 60).discGrooveRadii.count, 6)
        XCTAssertEqual(StudioArtworkFrameMetrics.compute(style: .sleeve, slotSize: 120).discGrooveRadii.count, 12)
        XCTAssertEqual(StudioArtworkFrameMetrics.compute(style: .sleeve, slotSize: 320).discGrooveRadii.count, 18)
        XCTAssertEqual(StudioArtworkFrameMetrics.compute(style: .jewelCase, slotSize: 320).jewelRidgeXPositions.count, 5)

        // 5. Profile Duplication & Platform-Aware Paid Feature Evaluator
        let freeBaseProfile = StudioProfileDocument(
            name: "Desk",
            sharedAppearance: .default,
            artworkFrame: .clean,
            widgetSkin: .standard,
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .vinylTurntable)
        )
        XCTAssertTrue(freeBaseProfile.paidFeatures(for: .macOS).isEmpty, "Paid iPhone override must never lock free Mac apply")
        XCTAssertTrue(freeBaseProfile.paidFeatures(for: .iOS).contains(.mobilePlayerStage))
        XCTAssertTrue(freeBaseProfile.paidFeatures(for: .all).contains(.mobilePlayerStage))

        let frameOnlyProfile = StudioProfileDocument(name: "Framed", artworkFrame: .jewelCase)
        XCTAssertTrue(frameOnlyProfile.paidFeatures(for: .macOS).contains(.artworkFrame))
        let dup1 = frameOnlyProfile.duplicated(existingNames: ["Framed"])
        let dup2 = frameOnlyProfile.duplicated(existingNames: ["Framed", dup1.name])
        XCTAssertEqual(dup1.name, "Framed Copy")
        XCTAssertEqual(dup2.name, "Framed Copy 2")
        XCTAssertNotEqual(dup1.id, frameOnlyProfile.id)
        XCTAssertEqual(dup1.artworkFrame, .jewelCase)

        // 6. Named TrackPracticeLoop validation, ±0.25s nudging, and SQLite CRUD
        let trackID = UUID()
        XCTAssertTrue(TrackPracticeLoop.isValidRange(start: 10.0, end: 15.0, trackDuration: 120.0))
        XCTAssertFalse(TrackPracticeLoop.isValidRange(start: 10.0, end: 10.2, trackDuration: 120.0))
        XCTAssertEqual(TrackPracticeLoop.nudgedStart(currentStart: 10.0, currentEnd: 15.0, delta: 0.25, trackDuration: 120.0), 10.25)
        XCTAssertNil(TrackPracticeLoop.nudgedStart(currentStart: 14.5, currentEnd: 14.8, delta: 0.25, trackDuration: 120.0))
        XCTAssertEqual(TrackPracticeLoop.nudgedEnd(currentStart: 10.0, currentEnd: 15.0, delta: -0.25, trackDuration: 120.0), 14.75)

        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("wave_g4_loops_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        let db = try LibraryDatabase(url: dbURL)
        let loop = TrackPracticeLoop(trackID: trackID, trackPath: "/music/solo.flac", name: "Second chorus", startSeconds: 72.5, endSeconds: 88.75)
        try await db.upsertPracticeLoop(loop)
        let fetched = try await db.fetchPracticeLoops(forTrackID: trackID, trackPath: "/music/solo.flac")
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].name, "Second chorus")
        XCTAssertEqual(fetched[0].startSeconds, 72.5, accuracy: 0.001)
        XCTAssertEqual(fetched[0].endSeconds, 88.75, accuracy: 0.001)
        try await db.deletePracticeLoop(id: loop.id)
        let afterDelete = try await db.fetchPracticeLoops(forTrackID: trackID, trackPath: "/music/solo.flac")
        XCTAssertTrue(afterDelete.isEmpty)
        await db.close()
    }

    func testMacAppIconAppearancePersistenceAndEntitlementResolution() throws {
        // Default is free
        let freeDefault = StudioAppearancePreferences.default
        XCTAssertEqual(freeDefault.appIcon, .standard)
        XCTAssertTrue(freeDefault.usedStudioPassFeatures.isEmpty)

        // Alternate app icons are strictly Studio Pass cosmetics and degrade to .standard when unentitled
        for icon in AlternateAppIcon.allCases where icon != .standard {
            let paid = StudioAppearancePreferences(appIcon: icon)
            XCTAssertTrue(paid.usedStudioPassFeatures.contains(.alternateAppIcon))
            XCTAssertEqual(paid.resolvedForEntitlement(hasStudioPass: true).appIcon, icon)
            XCTAssertEqual(paid.resolvedForEntitlement(hasStudioPass: false).appIcon, .standard)

            let encoded = try JSONEncoder().encode(paid)
            let decoded = try JSONDecoder().decode(StudioAppearancePreferences.self, from: encoded)
            XCTAssertEqual(decoded.appIcon, icon)
        }

        // Legacy JSON without appIcon key safely defaults to .standard
        let legacyJSON = Data("{\"schemaVersion\":2,\"skin\":\"studio\"}".utf8)
        let decodedLegacy = try JSONDecoder().decode(StudioAppearancePreferences.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.appIcon, .standard)

        // Merging free changes preserves dormant paid appIcon
        let storedPaid = StudioAppearancePreferences(skin: .studio, scheme: .light, appIcon: .reelToReel)
        let baselineFree = storedPaid.resolvedForEntitlement(hasStudioPass: false)
        var editedFree = baselineFree
        editedFree.scheme = .dark
        let merged = storedPaid.mergingFreeChanges(from: editedFree, baselineFree: baselineFree)
        XCTAssertEqual(merged.scheme, .dark)
        XCTAssertEqual(merged.appIcon, .reelToReel)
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

    func testDefaultButtonsUseWhiteTextOnTheMacAccent() throws {
        for isDark in [false, true] {
            for hex in ["#3478F6", "#007AFF", "#953D96", "#E0383E", "#8C8C8C"] {
                let accent = try XCTUnwrap(StudioSRGB(hex: hex))
                let roles = StudioColorResolver.resolve(
                    skin: .studio, isDark: isDark, accentSource: .system, hostSystemAccentFallback: accent
                ).accent
                XCTAssertEqual(roles.onFill, .white, hex)
                XCTAssertGreaterThanOrEqual(roles.onFill.contrastRatio(against: roles.fill), 4.5, hex)
            }
            let yellow = try XCTUnwrap(StudioSRGB(hex: "#FFC726"))
            let roles = StudioColorResolver.resolve(
                skin: .studio, isDark: isDark, accentSource: .system, hostSystemAccentFallback: yellow
            ).accent
            XCTAssertEqual(roles.onFill, .black, "White on yellow cannot be read")
        }
    }

    func testBlueAndRosewoodButtonsUseWhiteTextInLightLooks() {
        for accent in [StudioAccentPresetID.slateBlue, .rosewood, .cobalt] {
            let roles = StudioColorResolver.resolve(skin: .studio, isDark: false, accentSource: .preset(accent)).accent
            XCTAssertEqual(roles.onFill, .white, accent.rawValue)
            XCTAssertEqual(roles.onFill, accent.swatchAndFill(isDark: false).onFill, accent.rawValue)
        }
    }

    func testCountsReadNaturally() {
        XCTAssertEqual(countText(0, "track"), "0 tracks")
        XCTAssertEqual(countText(1, "track"), "1 track")
        XCTAssertEqual(countText(2, "CUE track"), "2 CUE tracks")
        XCTAssertEqual(transferSpeedText(48_600_000), "48.6 MB/s")
        XCTAssertEqual(transferSpeedText(51_000_000), "51.0 MB/s")
        XCTAssertEqual(transferSpeedText(.infinity).suffix(2), "/s")
        XCTAssertEqual([0, 42, 59.9, 60, 3_599, 3_600, 5_400, 86_400, 104_400].map { shortTimeText($0) },
                       ["0s", "42s", "59s", "1m", "59m", "1h 0m", "1h 30m", "1d 0h", "1d 5h"])
        XCTAssertEqual(shortTimeText(330, in: [.minutes, .seconds]), "5m 30s")
        XCTAssertEqual(shortTimeText(12 * 86_400, in: [.days]), "12d")
        XCTAssertEqual(shortTimeText(.nan), "0s")
        XCTAssertEqual(decadeText(1970), "1970s")
    }

    /// A translation with a missing or wrong placeholder shows nonsense or crashes, and only in that language.
    func testEveryTranslationFitsItsPhrase() throws {
        let placeholder = try NSRegularExpression(pattern: #"%(?:(\d+)\$)?[-+0 #]*\d*(?:\.\d+)?(@|lld|ld|d|lf|f|llu|u)"#)
        func placeholders(_ text: String) -> [String] {
            let text = text.replacingOccurrences(of: "%%", with: "") as NSString
            return placeholder.matches(in: text as String, range: NSRange(location: 0, length: text.length)).enumerated().map { index, match in
                let position = match.range(at: 1).location == NSNotFound ? String(index + 1) : text.substring(with: match.range(at: 1))
                return position + text.substring(with: match.range(at: 2))
            }
        }
        for path in ["Sources/SonoKeepApp/Resources/Localizable.xcstrings", "iOS/Sources/Resources/Localizable.xcstrings"] {
            let file = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.repository.appendingPathComponent(path))) as? [String: Any]
            let phrases = try XCTUnwrap(file?["strings"] as? [String: [String: Any]])
            XCTAssertGreaterThan(phrases.count, 4_000)
            for (phrase, entry) in phrases {
                var values: [String: [String]] = [:]
                for (language, content) in entry["localizations"] as? [String: [String: Any]] ?? [:] {
                    values[language] = try sentences(content, "\(path) \(language): '\(phrase)'")
                }
                // A phrase that is the same in every language has no translations at all.
                guard !values.isEmpty else { continue }
                XCTAssertTrue(Set(values.keys).isSuperset(of: ["de", "es", "fr", "ja", "ko", "zh-Hans"]), "\(path): '\(phrase)' lacks a language")
                let expected = Set(placeholders(values["en"]?.last ?? phrase))
                for (language, forms) in values {
                    for value in forms {
                        XCTAssertFalse(value.isEmpty, "\(path) \(language): '\(phrase)' is empty")
                        XCTAssertTrue(expected.isSuperset(of: placeholders(value)), "\(path) \(language): '\(phrase)' became '\(value)'")
                    }
                    XCTAssertEqual(Set(forms.map { Set(placeholders($0)) }).count, 1, "\(path) \(language): singular and plural of '\(phrase)' differ in their placeholders")
                }
            }
        }
    }

    /// A sentence that sends people to a button, a page or a setting has to call it what it is called there, in every language.
    func testSentencesNameButtonsAndPagesAsTheyAreCalled() throws {
        let named: [(catalog: String, sentence: String, names: [String])] = [
            ("Sources/SonoKeepApp", "If files were moved or renamed, open Workbench ▸ Library Health and choose Moved-File Relinker.", ["Workbench", "Library Health", "Moved-File Relinker"]),
            ("Sources/SonoKeepApp", "Open Moved-File Relinker to find them", ["Moved-File Relinker"]),
            ("Sources/SonoKeepApp", "Use Workbench ▸ CUE & Convert to split", ["Workbench", "CUE & Convert"]),
            ("Sources/SonoKeepApp", "Press ⌘Z to undo recent tag edits", ["Tag Workbench", "Snapshots & Undo"]),
            ("Sources/SonoKeepApp", "Use the multi-pane Column Browser", ["Albums"]),
            ("Sources/SonoKeepApp", "The main keyboard shortcuts as they are set at first.", ["Settings", "Shortcuts"]),
            ("Sources/SonoKeepApp", "Smart Playlists update by themselves.", ["all", "any", "none"]),
            ("Sources/SonoKeepApp", "Turn on Safe Tag Writing in Settings ▸ General when", ["Safe Tag Writing", "Settings", "General"]),
            ("Sources/SonoKeepApp", "Turn on Allow changes from external links", ["Allow changes from external links", "Settings", "Integrations"]),
            ("iOS/Sources", "If storage is full, free up space in iOS Settings", ["Try Opening Library Again"])
        ]
        for (folder, sentence, names) in named {
            let path = "\(folder)/Resources/Localizable.xcstrings"
            let file = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.repository.appendingPathComponent(path))) as? [String: Any]
            let phrases = try XCTUnwrap(file?["strings"] as? [String: [String: Any]])
            func texts(_ key: String) throws -> [String: String] {
                let content = try XCTUnwrap(phrases[key]?["localizations"] as? [String: [String: Any]], "\(path): '\(key)'")
                var texts = content.compactMapValues { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
                if texts["en"] == nil { texts["en"] = key }
                return texts
            }
            let key = try XCTUnwrap(phrases.keys.first { $0.hasPrefix(sentence) }, "\(path): '\(sentence)'")
            let shown = try texts(key)
            XCTAssertEqual(shown.count, 7, key)
            for name in names {
                for (language, word) in try texts(name) {
                    XCTAssertTrue(shown[language]?.contains(word) == true, "\(language): '\(shown[language] ?? "")' does not say '\(word)'")
                }
            }
        }
    }

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// What one language can show for a phrase: one sentence, or the singular and the plural one.
    private func sentences(_ content: [String: Any], _ name: String) throws -> [String] {
        func text(_ part: [String: Any]?) -> String? {
            (part?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        func forms(_ part: [String: Any]) throws -> [String] {
            let variations = part["variations"] as? [String: Any]
            let plural = try XCTUnwrap(variations?["plural"] as? [String: [String: Any]], name)
            XCTAssertEqual(Set(plural.keys), ["one", "other"], name)
            return [try XCTUnwrap(text(plural["one"]), name), try XCTUnwrap(text(plural["other"]), name)]
        }
        if content["variations"] != nil { return try forms(content) }
        let sentence = try XCTUnwrap(text(content), name)
        guard let parts = content["substitutions"] as? [String: [String: Any]] else {
            XCTAssertFalse(sentence.contains("%#@"), name)
            return [sentence]
        }
        var result = [sentence, sentence]
        for (part, rule) in parts {
            let position = try XCTUnwrap(rule["argNum"] as? Int, name)
            let kind = try XCTUnwrap(rule["formatSpecifier"] as? String, name)
            XCTAssertTrue(sentence.contains("%#@\(part)@"), name)
            for (index, form) in try forms(rule).enumerated() {
                XCTAssertTrue(form.contains("%arg"), name)
                let number = form.replacingOccurrences(of: "%arg", with: "%\(position)$\(kind)")
                result[index] = result[index].replacingOccurrences(of: "%#@\(part)@", with: number)
            }
        }
        XCTAssertFalse(result.contains { $0.contains("%#@") }, name)
        return result
    }

    /// The words a person sees, through Apple's own catalogue compiler: 1 is singular (in French 0 is too),
    /// and large numbers keep the separators of the language.
    func testOneIsSingularInTheCompiledCatalogue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalogue = Self.repository.appendingPathComponent("Sources/SonoKeepApp/Resources/Localizable.xcstrings")
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["xcstringstool", "compile", catalogue.path, "--output-directory", folder.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)

        func shown(_ phrase: String.LocalizationValue, in language: String) throws -> String {
            let words = try XCTUnwrap(Bundle(path: folder.appendingPathComponent("\(language).lproj").path))
            return String(localized: phrase, bundle: words, locale: Locale(identifier: language))
        }
        func number(_ value: Int, in language: String) -> String {
            value.formatted(.number.locale(Locale(identifier: language)))
        }

        // One number, with a text behind it.
        XCTAssertEqual(try shown("\(0) selected · \("x")", in: "fr"), "0 sélectionné · x")
        XCTAssertEqual(try shown("\(1) selected · \("x")", in: "fr"), "1 sélectionné · x")
        XCTAssertEqual(try shown("\(2) selected · \("x")", in: "fr"), "2 sélectionnés · x")
        XCTAssertEqual(try shown("\(12_000) selected · \("x")", in: "fr"), number(12_000, in: "fr") + " sélectionnés · x")
        XCTAssertEqual(try shown("\(0) plays", in: "en"), "0 plays")
        XCTAssertEqual(try shown("\(1) plays", in: "en"), "1 play")
        XCTAssertEqual(try shown("\(12_000) plays", in: "en"), "12,000 plays")
        XCTAssertEqual(try shown("\(1) plays", in: "de"), "1 Wiedergabe")
        XCTAssertEqual(try shown("\(1) plays", in: "ja"), try shown("\(2) plays", in: "ja").replacingOccurrences(of: "2", with: "1"))

        // The number stands behind a text.
        XCTAssertEqual(try shown("\("Jazz"): \(1) tracks", in: "es"), "Jazz: 1 pista")
        XCTAssertEqual(try shown("\("Jazz"): \(2) tracks", in: "es"), "Jazz: 2 pistas")

        // Two and three numbers: each language turns on the one its grammar follows.
        XCTAssertEqual(try shown("\(1) of \(1) tracks", in: "en"), "1 of 1 track")
        XCTAssertEqual(try shown("\(1) of \(12_000) tracks", in: "en"), "1 of 12,000 tracks")
        XCTAssertEqual(try shown("\(1) of \(5) tracks", in: "de"), "1 von 5 Titeln")
        XCTAssertEqual(try shown("\(1) of \(5) tracks", in: "es"), "1 de 5 pistas")
        XCTAssertEqual(try shown("\(1) of \(5) tracks", in: "fr"), "1 piste sur 5")
        XCTAssertEqual(try shown("\(2) of \(12_000) tracks", in: "fr"), "2 pistes sur " + number(12_000, in: "fr"))
        XCTAssertEqual(try shown("\(1) hours \(2) minutes \(1) seconds", in: "en"), "1 hour 2 minutes 1 second")
        XCTAssertEqual(try shown("\(2) hours \(1) minutes \(0) seconds", in: "de"), "2 Stunden 1 Minute 0 Sekunden")
        XCTAssertEqual(try shown("\(1) local tracks across \(1) albums · 100% offline & private", in: "en"), "1 local track across 1 album · 100% offline & private")
    }

    func testMovementNamesDropTheNumberShownBesideThem() {
        XCTAssertEqual((1...12).map(romanNumeral), ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII"])
        XCTAssertEqual([40, 49, 90, 99, 100, 0].map(romanNumeral), ["XL", "XLIX", "XC", "XCIX", "100", "0"])
        XCTAssertEqual(movementName("I. Poco sostenuto – Vivace", besideNumber: 1), "Poco sostenuto – Vivace")
        XCTAssertEqual(movementName("iv: Allegro con brio", besideNumber: 4), "Allegro con brio")
        XCTAssertEqual(movementName("2.Allegretto", besideNumber: 2), "Allegretto")
        XCTAssertEqual(movementName("III – Presto", besideNumber: 3), "Presto")
        for title in ["1.5 Miles", "1-2-3", "I Feel Fine", "10. Sarabande", "IV. Finale", "I.", "Allegro"] {
            XCTAssertEqual(movementName(title, besideNumber: 1), title)
        }
        XCTAssertEqual(movementName("I. Allegro", besideNumber: nil), "I. Allegro")
    }

    func testUnsavedEqualizerPresetIsShownByItsTranslatedName() {
        XCTAssertEqual(EQPreset(id: "custom-live", name: "Custom").displayName, String(localized: "Custom"))
        XCTAssertEqual(EQPreset(name: "Kitchen").displayName, "Kitchen")
    }
}
