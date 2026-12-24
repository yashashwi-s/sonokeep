import SwiftUI
import UIKit
import XCTest
import SonoKeepCore
@testable import SonoKeep

/// Every look the app can show, measured with the contrast formula of WCAG 2.2: small text needs 4.5:1, icons and
/// large text 3:1. The colours are read back from the finished palette the pages use.
final class MobileLooksTests: XCTestCase {
    private struct Look {
        let name: String
        let dark: Bool
        let settings: MobileStudioSettings
        let seed: ArtworkColorSeed?
        let flags: StudioAccessibilityFlags
    }

    private struct Page {
        let name: String
        let color: Color
    }

    // MARK: - Reading colours

    private func rgb(_ color: Color, dark: Bool) -> StudioSRGB {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        let readable = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertTrue(readable)
        XCTAssertEqual(alpha, 1, accuracy: 0.001, "A see-through colour cannot be measured alone")
        return StudioSRGB(red: Double(red), green: Double(green), blue: Double(blue))
    }

    private func contrast(_ ink: Color, _ page: Color, dark: Bool) -> Double {
        rgb(ink, dark: dark).contrastRatio(against: rgb(page, dark: dark))
    }

    private func makePalette(_ look: Look) -> MobileThemePalette {
        MobileDesignTokens.palette(CosmeticPreferences(), .free, settings: look.settings, dark: look.dark,
                                   seed: look.seed, flags: look.flags)
    }

    // MARK: - The looks

    private var accents: [StudioAccentSource] {
        let presets: [StudioAccentSource] = StudioAccentPresetID.allCases.map { .preset($0) }
        let entered: [StudioAccentSource] = ["#777777", "#FF0000", "#FFFF00"].map { .custom(hex: $0) }
        return [.system, .ink] + presets + entered
    }

    private func makeSettings(_ skin: StudioSkinID, dark: Bool, accent: StudioAccentSource) -> MobileStudioSettings {
        var settings = MobileStudioSettings()
        settings.look.skin = skin
        settings.look.scheme = dark ? .dark : .light
        settings.look.accentSource = accent
        return settings
    }

    private func variants(_ skin: StudioSkinID, dark: Bool, accent: StudioAccentSource) -> [Look] {
        let base = makeSettings(skin, dark: dark, accent: accent)
        let name = "\(skin.rawValue) \(dark ? "dark" : "light") \(accent)"
        let more = StudioAccessibilityFlags(increaseContrast: true)
        var looks = [
            Look(name: name, dark: dark, settings: base, seed: nil, flags: .standard),
            Look(name: name + " more contrast", dark: dark, settings: base, seed: nil, flags: more)
        ]
        var washed = base
        washed.look.accentScope = .fullAtmosphere
        looks.append(Look(name: name + " washed", dark: dark, settings: washed, seed: nil, flags: .standard))
        washed.look.artworkMatching = .fullAtmosphere
        for cover in [StudioSRGB.white, StudioSRGB(r: 0, g: 0, b: 255), StudioSRGB(r: 200, g: 30, b: 40)] {
            let seed = ArtworkColorSeed(primary: cover, secondary: cover)
            looks.append(Look(name: name + " cover \(cover.hexString)", dark: dark, settings: washed, seed: seed,
                              flags: .standard))
        }
        return looks
    }

    /// Page colours a listener can enter, some of them hard on the text.
    private func enteredPages(_ skin: StudioSkinID, dark: Bool) -> [Look] {
        let entered: [(canvas: String, surface: String)] = [
            ("#0E71E0", "#FD77B0"), ("#235551", "#82568B"), ("#34A20F", "#0B0D04"), ("#FFFFFF", "#000000")
        ]
        return entered.map { pages in
            var settings = makeSettings(skin, dark: dark, accent: .system)
            settings.look.themeOverrides.light.canvasHex = pages.canvas
            settings.look.themeOverrides.light.surfaceHex = pages.surface
            settings.look.themeOverrides.dark.canvasHex = pages.canvas
            settings.look.themeOverrides.dark.surfaceHex = pages.surface
            let name = "\(skin.rawValue) \(dark ? "dark" : "light") pages \(pages.canvas) \(pages.surface)"
            return Look(name: name, dark: dark, settings: settings, seed: nil, flags: .standard)
        }
    }

    // MARK: - Measuring

    private func tooLow(_ look: Look) -> [String] {
        let palette = makePalette(look)
        let surfaces = palette.studio.surfaces
        let pages = [
            Page(name: "page", color: palette.canvasBackground),
            Page(name: "row", color: palette.surfaceBackground),
            Page(name: "sidebar", color: surfaces.sidebar.color),
            Page(name: "raised", color: surfaces.raised.color),
            Page(name: "selected row", color: palette.selectionBackground)
        ]
        let washes = [
            Page(name: "accent wash", color: palette.accentSoftFill),
            Page(name: "title bar", color: palette.headerBackground),
            Page(name: "player bar", color: palette.transportBackground)
        ]
        let text = [
            Page(name: "first text", color: palette.primaryInk),
            Page(name: "second text", color: palette.secondaryInk),
            Page(name: "third text", color: palette.tertiaryInk),
            Page(name: "accent", color: palette.accentColor)
        ]
        let warnings = [
            Page(name: "red", color: palette.criticalColor),
            Page(name: "amber", color: palette.cautionColor)
        ]
        var found = lows(text, on: pages + washes, look)
        found += lows(warnings, on: pages, look)
        let label = Page(name: "button label", color: palette.onFill)
        found += lows([label], on: [Page(name: "button", color: palette.accentButtonFill)], look)
        let player = Page(name: "player accent", color: palette.playerAccent)
        found += lows([player], on: [Page(name: "player wash", color: palette.playerSoftFill), washes[2]], look)
        return found
    }

    private func lows(_ inks: [Page], on pages: [Page], _ look: Look) -> [String] {
        let measuredPages = pages.map { (name: $0.name, color: rgb($0.color, dark: look.dark)) }
        var found: [String] = []
        for ink in inks {
            let color = rgb(ink.color, dark: look.dark)
            for page in measuredPages {
                let value = color.contrastRatio(against: page.color)
                if value < 4.5 {
                    found.append(String(format: "%.2f ", value) + "\(ink.name) on \(page.name), \(look.name)")
                }
            }
        }
        return found
    }

    private func report(_ found: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(found.isEmpty, "\(found.count) too low, first: " + found.prefix(12).joined(separator: "; "),
                      file: file, line: line)
    }

    // MARK: - Tests

    func testTextIsReadableInEveryLook() {
        var found: [String] = []
        for skin in StudioSkinID.allCases {
            for dark in [false, true] {
                for accent in accents {
                    for look in variants(skin, dark: dark, accent: accent) {
                        found += tooLow(look)
                    }
                }
            }
        }
        report(found)
    }

    func testTextIsReadableOnEnteredPageColours() {
        var found: [String] = []
        for skin in StudioSkinID.allCases {
            for dark in [false, true] {
                for look in enteredPages(skin, dark: dark) {
                    found += tooLow(look)
                }
            }
        }
        report(found)
    }

    func testTextIsReadableOnEveryPlayerFace() {
        var found: [String] = []
        let seed = ArtworkColorSeed(primary: .white, secondary: StudioSRGB(r: 255, g: 230, b: 0))
        for playerSkin in StudioMobilePlayerSkin.allCases {
            for skin in StudioSkinID.allCases {
                for dark in [false, true] {
                    var look = makeSettings(skin, dark: dark, accent: .system)
                    look.playerSkin = playerSkin
                    look.look.accentScope = .fullAtmosphere
                    look.look.artworkMatching = .fullAtmosphere
                    let theme = MobileStageTheme(settings: look, dark: dark, seed: seed, flags: .standard)
                    let shown = theme.scheme == .dark
                    let pages = theme.gradient.isEmpty ? [theme.canvas] : theme.gradient
                    for page in pages {
                        for ink in [theme.ink, theme.palette.secondaryInk, theme.palette.playerAccent] {
                            let value = contrast(ink, page, dark: shown)
                            if value < 4.5 {
                                found.append(String(format: "%.2f ", value) + "\(playerSkin.rawValue) \(skin.rawValue)")
                            }
                        }
                    }
                }
            }
        }
        report(found)
    }

    /// One face has a light dial in a black frame. Its accent was black on that black frame.
    func testMeterFacesAreReadableOnTheDialAndOnTheFrame() {
        for face in StudioMeterFace.allCases {
            for dark in [false, true] {
                let style = MobileMeterFaceStyle(face, dark: dark)
                for ink in [style.primaryInk, style.secondaryInk, style.frameAccent, style.frameDanger] {
                    XCTAssertGreaterThanOrEqual(contrast(ink, style.background, dark: dark), 4.5, face.rawValue)
                }
                for ink in [style.dialInk, style.dialPointerInk, style.danger] {
                    XCTAssertGreaterThanOrEqual(contrast(ink, style.dialFill, dark: dark), 4.5, face.rawValue)
                }
            }
        }
    }

    func testSignalPathMarksStandOutOnEveryPage() {
        let marks = [MobileDesignTokens.losslessColor, MobileDesignTokens.processedColor, MobileDesignTokens.convertedColor]
        for skin in StudioSkinID.allCases {
            for dark in [false, true] {
                let surfaces = StudioSurfacePalette.palette(for: skin, isDark: dark)
                for page in [surfaces.canvas, surfaces.surface, surfaces.raised] {
                    for mark in marks {
                        XCTAssertGreaterThanOrEqual(contrast(mark, page.color, dark: dark), 3, skin.rawValue)
                    }
                }
            }
        }
    }

    func testTextColoursOfTheLookAreReadFromTheEnvironment() {
        let look = Look(name: "sage", dark: true, settings: makeSettings(.sage, dark: true, accent: .system), seed: nil,
                        flags: .standard)
        let palette = makePalette(look)
        var values = EnvironmentValues()
        values.mobileThemePalette = palette
        XCTAssertEqual(MobilePaletteInk(role: .secondary).resolve(in: values), palette.secondaryInk)
        XCTAssertEqual(MobilePaletteInk(role: .critical).resolve(in: values), palette.criticalColor)
        XCTAssertEqual(MobilePaletteInk(role: .caution).resolve(in: values), palette.cautionColor)
    }
}
