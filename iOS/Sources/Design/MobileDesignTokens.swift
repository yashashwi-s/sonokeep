import SwiftUI
import UIKit
import SonoKeepCore

// MARK: - Multi-Window Scene Identifiers

/// Canonical scene identifiers used by `WindowGroup(id:)` and `@Environment(\.openWindow)` on iPadOS.
public enum MobileWindowID {
    public static let main = "main"
    public static let nowPlaying = "now-playing"
}

// MARK: - Responsive Stage Manager & iPad Breakpoints

/// Width-driven layout tier so iPad windows resized in Stage Manager adapt smoothly without clipping.
public enum MobileWidthClass: String, Sendable, Equatable {
    /// Phone or very narrow Stage Manager window (< 600 pt).
    case compact
    /// Split-view / medium Stage Manager window (600 pt ..< 920 pt).
    case medium
    /// Full iPad landscape or wide Stage Manager window (>= 920 pt).
    case expanded
}

/// Live layout metrics passed down the iPad/iPhone view hierarchy from `GeometryReader`.
public struct MobileLayoutMetrics: Sendable, Equatable {
    public let containerWidth: CGFloat
    public let containerHeight: CGFloat
    public let widthClass: MobileWidthClass

    public static let compactDefault = MobileLayoutMetrics(containerWidth: 390, containerHeight: 844)
    public static let regularDefault = MobileLayoutMetrics(containerWidth: 1024, containerHeight: 768)

    public init(containerWidth: CGFloat, containerHeight: CGFloat) {
        self.containerWidth = containerWidth
        self.containerHeight = containerHeight
        if containerWidth < 600 {
            self.widthClass = .compact
        } else if containerWidth < 920 {
            self.widthClass = .medium
        } else {
            self.widthClass = .expanded
        }
    }

    public init(size: CGSize) {
        self.init(containerWidth: size.width, containerHeight: size.height)
    }

    /// Adaptive album grid column count that respects Stage Manager width and Dynamic Type accessibility sizes.
    public func albumGridColumnCount(for dynamicTypeSize: DynamicTypeSize) -> Int {
        if dynamicTypeSize.isAccessibilitySize {
            switch widthClass {
            case .compact: return 1
            case .medium: return 2
            case .expanded: return 3
            }
        }
        switch widthClass {
        case .compact:
            return containerWidth >= 460 ? 3 : 2
        case .medium:
            return containerWidth >= 760 ? 4 : 3
        case .expanded:
            if containerWidth >= 1220 { return 6 }
            if containerWidth >= 1040 { return 5 }
            return 4
        }
    }

    /// Adaptive `GridItem` specification for album and artwork grids.
    public func albumGridColumns(for dynamicTypeSize: DynamicTypeSize) -> [GridItem] {
        let count = albumGridColumnCount(for: dynamicTypeSize)
        return Array(
            repeating: GridItem(.flexible(minimum: 110), spacing: gridSpacing, alignment: .top),
            count: count
        )
    }

    public var gridSpacing: CGFloat {
        switch widthClass {
        case .compact: return MobileDesignTokens.space12
        case .medium: return MobileDesignTokens.space16
        case .expanded: return MobileDesignTokens.space20
        }
    }

    public var horizontalMargin: CGFloat {
        switch widthClass {
        case .compact: return MobileDesignTokens.space16
        case .medium: return MobileDesignTokens.space20
        case .expanded: return MobileDesignTokens.space24
        }
    }

    /// Whether Now Playing should show the side-by-side iPad split layout or fall back to stacked vertical layout.
    public func nowPlayingUsesSplitLayout(dynamicTypeSize: DynamicTypeSize) -> Bool {
        if dynamicTypeSize >= .accessibility3 {
            return containerWidth >= 900
        }
        return containerWidth >= 680
    }

    /// Ideal leading column width for `IPadNowPlayingSplitView`.
    public var nowPlayingLeadingColumnWidth: CGFloat {
        let ratio: CGFloat = widthClass == .expanded ? 0.46 : 0.48
        return min(520, max(310, containerWidth * ratio))
    }

    /// Ideal artwork edge length inside the Now Playing leading column.
    public func nowPlayingArtworkSize(inSplitLayout: Bool) -> CGFloat {
        if inSplitLayout {
            let maxByWidth = nowPlayingLeadingColumnWidth - (horizontalMargin * 2)
            // Reserve space for header, metadata, telemetry pill, scrubber, transport row, and AirPlay/EQ/Sleep row
            let maxByHeight = max(150, containerHeight - 430)
            let cap: CGFloat = containerHeight >= 980 ? 400 : 340
            return min(cap, max(150, min(maxByWidth, maxByHeight)))
        }
        let maxByWidth = containerWidth - (horizontalMargin * 2)
        let maxByHeight = max(180, containerHeight * 0.36)
        return min(320, max(180, min(maxByWidth, maxByHeight)))
    }
}

// MARK: - Resolved Theme Palette

/// Native iOS/iPadOS visual palette derived from `CosmeticPreferences` and `SupporterEntitlement`.
/// Uses system materials and solid semantic surfaces only. Never paints custom glass, gradients, or glows.
public struct MobileThemePalette: Sendable, Equatable {
    public let freeTheme: SKThemePreset
    public let supporterTheme: SupporterThemePreset?
    public let freeAccent: SKAccentColor
    public let supporterAccent: SupporterAccentColor?
    public let effectiveNowPlayingStyle: NowPlayingStyle
    public let effectiveAppIcon: AlternateAppIcon
    public let increaseContrast: Bool

    /// Optional SwiftUI `.tint(...)` value for foreground controls, icons, and links.
    /// `nil` when using the default system accent on non-monochrome themes so iOS controls keep native tint.
    public let accentTint: Color?
    /// Optional SwiftUI `.tint(...)` value for `.borderedProminent` buttons verified >= 4.65:1 against white text.
    /// Non-nil for all custom accents and for `Studio Mono` + `System` so monochrome mode never leaks system blue.
    public let buttonTint: Color?
    /// Concrete foreground accent color for icons, selection states, and active controls.
    public let accentColor: Color
    /// Solid button fill color verified for WCAG AA contrast (>= 4.65:1) with white foreground text.
    public let accentButtonFill: Color
    /// Soft translucent wash derived from the active accent for pills, chips, and subtle badges.
    public let accentSoftFill: Color
    /// Focused selection fill harmonized with the active surface and accent.
    public let selectionBackground: Color
    /// Subtle border color for selected cards, pills, and active drop targets.
    public let selectionBorder: Color
    /// Preferred color scheme enforced by explicit light/dark theme presets, or `nil` to follow iOS appearance.
    public let preferredColorScheme: ColorScheme?

    public let canvasBackground: Color
    public let groupedBackground: Color
    public let surfaceBackground: Color
    public let primaryInk: Color
    public let secondaryInk: Color
    public let tertiaryInk: Color
    public let separator: Color
    public let criticalColor: Color
    public let cautionColor: Color

    public var hairlineWidth: CGFloat {
        increaseContrast ? 1.0 : 0.5
    }

    public var usesCustomSurface: Bool {
        supporterTheme != nil || freeTheme != .studio
    }

    public var activeAccentDisplayName: String {
        if let supporterAccent {
            return supporterAccent.displayName
        }
        return freeAccent.displayName
    }

    public var activeThemeDisplayName: String {
        if let supporterTheme {
            return supporterTheme.displayName
        }
        return MobileDesignTokens.themeDisplayName(for: freeTheme)
    }
}

// MARK: - Central Mobile Design Tokens

/// Native iOS 17.0+ / iPadOS 17.0+ design tokens shared across SonoKeep for iPhone and iPad
/// (with progressive iOS 18 and iOS 26 enhancements where available).
/// Mirrors the 5 free macOS accents (`SKAccentColor`) and adds optional Supporter cosmetic palettes.
public enum MobileDesignTokens {
    // MARK: - Spacing
    public static let space4: CGFloat = 4
    public static let space8: CGFloat = 8
    public static let space12: CGFloat = 12
    public static let space16: CGFloat = 16
    public static let space20: CGFloat = 20
    public static let space24: CGFloat = 24
    public static let space32: CGFloat = 32
    public static let space40: CGFloat = 40

    // MARK: - Corner Radii
    public static let artworkCompactRadius: CGFloat = 6
    public static let artworkCardRadius: CGFloat = 10
    public static let artworkHeroRadius: CGFloat = 14
    public static let controlRadius: CGFloat = 10
    public static let cardRadius: CGFloat = 12

    // MARK: - Touch Targets
    public static let minTapTarget: CGFloat = 44

    // MARK: - Typography (San Francisco System Fonts, Dynamic Type Ready)
    public static let screenTitleFont: Font = .title2.weight(.semibold)
    public static let sectionTitleFont: Font = .title3.weight(.semibold)
    public static let trackTitleFont: Font = .title3.weight(.semibold)
    public static let rowTitleFont: Font = .body
    public static let rowSubtitleFont: Font = .subheadline
    public static let captionFont: Font = .caption
    public static let telemetryFont: Font = .caption.monospacedDigit()
    public static let timestampFont: Font = .caption.monospacedDigit()
    public static let technicalLabelFont: Font = .caption2.monospaced()

    // MARK: - Motion (Respects Reduce Motion)
    public static func standardAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.22)
    }

    public static func subtleAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }

    // MARK: - Status Colors (WCAG AA Independent of User Accent)
    public static let criticalColor = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0, alpha: 1.0)
        }
        return UIColor(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0, alpha: 1.0)
    })

    public static let cautionColor = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0, alpha: 1.0)
        }
        return UIColor(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0, alpha: 1.0)
    })

    // MARK: - Free Mac-Matched Accents (All 5 Free)

    private static func accentForegroundRGB(for accent: SKAccentColor) -> (light: (Double, Double, Double), dark: (Double, Double, Double)) {
        switch accent {
        case .system:
            return ((0, 122, 255), (10, 132, 255))
        case .vermilion:
            // #B63A0A light (4.88:1 even on Sepia Tape, 5.20:1 on Paper), #F57C44 dark (Mac SKTokens)
            return ((182, 58, 10), (245, 124, 68))
        case .slateBlue:
            // #265792 light, #72AEF4 dark (Mac SKTokens)
            return ((38, 87, 146), (114, 174, 244))
        case .forest:
            // #1B6242 light, #5AC595 dark (Mac SKTokens)
            return ((27, 98, 66), (90, 197, 149))
        case .graphite:
            // #44474C cool architectural slate light, #C0C3CA cool silver dark (Mac SKTokens)
            return ((68, 71, 76), (192, 195, 202))
        }
    }

    private static func accentFillRGB(for accent: SKAccentColor) -> (light: (Double, Double, Double), dark: (Double, Double, Double)) {
        switch accent {
        case .system:
            return ((0, 122, 255), (10, 132, 255))
        case .vermilion:
            // #C2410E light (5.18:1 white), #CD4711 dark (4.66:1 white) — exact Mac SKTokens
            return ((194, 65, 14), (205, 71, 17))
        case .slateBlue:
            // #295D9B light (6.70:1 white), #2F6EC0 dark (5.11:1 white) — exact Mac SKTokens
            return ((41, 93, 155), (47, 110, 192))
        case .forest:
            // #1F6B49 light (6.45:1 white), #1E7B52 dark (5.24:1 white) — exact Mac SKTokens
            return ((31, 107, 73), (30, 123, 82))
        case .graphite:
            // #484B50 light (8.76:1 white), #686D76 dark (5.20:1 white) — exact Mac SKTokens
            return ((72, 75, 80), (104, 109, 118))
        }
    }

    /// Adaptive foreground color for the 5 free accents matching macOS `SKTokens`.
    public static func accentColor(for accent: SKAccentColor) -> Color {
        if accent == .system {
            return Color.accentColor
        }
        let rgb = accentForegroundRGB(for: accent)
        return adaptiveColor(light: rgb.light, dark: rgb.dark)
    }

    /// Adaptive Light/Dark solid button fill color for the 5 free accents (>= 4.66:1 against white text).
    public static func accentButtonFill(for accent: SKAccentColor) -> Color {
        if accent == .system {
            return Color.accentColor
        }
        let rgb = accentFillRGB(for: accent)
        return adaptiveColor(light: rgb.light, dark: rgb.dark)
    }

    /// Preview swatch color for free accent pickers.
    public static func swatchColor(for accent: SKAccentColor) -> Color {
        switch accent {
        case .system:
            return Color(uiColor: .tintColor)
        case .vermilion, .slateBlue, .forest, .graphite:
            return accentButtonFill(for: accent)
        }
    }

    // MARK: - Optional Supporter Accents (Cosmetic Only)

    private static func accentForegroundRGB(for accent: SupporterAccentColor) -> (light: (Double, Double, Double), dark: (Double, Double, Double)) {
        switch accent {
        case .amber:
            return ((154, 91, 0), (240, 178, 74))
        case .cobalt:
            return ((31, 79, 163), (118, 165, 248))
        case .rosewood:
            return ((142, 46, 66), (229, 128, 150))
        case .sage:
            return ((60, 102, 80), (136, 186, 159))
        case .copper:
            return ((153, 73, 34), (228, 145, 102))
        case .plum:
            return ((105, 54, 120), (195, 142, 211))
        }
    }

    private static func accentFillRGB(for accent: SupporterAccentColor) -> (light: (Double, Double, Double), dark: (Double, Double, Double)) {
        switch accent {
        case .amber:
            // Light 5.43:1 white, Dark 4.85:1 white
            return ((154, 91, 0), (164, 98, 0))
        case .cobalt:
            // Light 7.76:1 white, Dark 5.30:1 white
            return ((31, 79, 163), (45, 104, 204))
        case .rosewood:
            // Light 8.02:1 white, Dark 5.94:1 white
            return ((142, 46, 66), (174, 58, 84))
        case .sage:
            // Light 7.02:1 white, Dark 5.51:1 white
            return ((52, 98, 74), (58, 116, 86))
        case .copper:
            // Light 6.31:1 white, Dark 5.07:1 white
            return ((153, 73, 34), (176, 84, 40))
        case .plum:
            // Light 8.75:1 white, Dark 6.44:1 white
            return ((105, 54, 120), (132, 68, 152))
        }
    }

    public static func accentColor(for accent: SupporterAccentColor) -> Color {
        let rgb = accentForegroundRGB(for: accent)
        return adaptiveColor(light: rgb.light, dark: rgb.dark)
    }

    /// Adaptive Light/Dark solid button fill color for Supporter accents (>= 4.85:1 against white text).
    public static func accentButtonFill(for accent: SupporterAccentColor) -> Color {
        let rgb = accentFillRGB(for: accent)
        return adaptiveColor(light: rgb.light, dark: rgb.dark)
    }

    /// Preview swatch color for Supporter accent pickers.
    public static func swatchColor(for accent: SupporterAccentColor) -> Color {
        accentButtonFill(for: accent)
    }

    /// Consistent user-facing theme display name across iPhone and iPad.
    public static func themeDisplayName(for theme: SKThemePreset) -> String {
        theme == .braunGraphite ? "Graphite Dark" : theme.displayName
    }

    // MARK: - Studio Mono Adaptive Monochrome Tokens (Synced with Mac SKTokens)

    private static let studioMonoCanvasLight: (Double, Double, Double) = (244, 244, 243)   // #F4F4F3
    private static let studioMonoCanvasDark: (Double, Double, Double) = (22, 22, 22)       // #161616
    private static let studioMonoSurfaceLight: (Double, Double, Double) = (255, 255, 255)  // #FFFFFF
    private static let studioMonoSurfaceDark: (Double, Double, Double) = (32, 32, 32)      // #202020
    private static let studioMonoInkLight: (Double, Double, Double) = (20, 20, 20)         // #141414
    private static let studioMonoInkDark: (Double, Double, Double) = (240, 240, 240)       // #F0F0F0
    private static let studioMonoButtonFillLight: (Double, Double, Double) = (40, 40, 40)  // 14.74:1 vs white
    private static let studioMonoButtonFillDark: (Double, Double, Double) = (104, 104, 104) // 5.57:1 vs white

    // MARK: - Palette Resolution

    private enum ResolvedSchemeMode {
        case light
        case dark
        case adaptive
    }

    private static func fixedOrAdaptive(
        light: (Double, Double, Double),
        dark: (Double, Double, Double),
        mode: ResolvedSchemeMode,
        lightAlpha: Double = 1.0,
        darkAlpha: Double = 1.0
    ) -> Color {
        switch mode {
        case .light:
            return Color(red: light.0 / 255.0, green: light.1 / 255.0, blue: light.2 / 255.0, opacity: lightAlpha)
        case .dark:
            return Color(red: dark.0 / 255.0, green: dark.1 / 255.0, blue: dark.2 / 255.0, opacity: darkAlpha)
        case .adaptive:
            return adaptiveColor(light: light, dark: dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha)
        }
    }

    public static func palette(
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        increaseContrast: Bool = false
    ) -> MobileThemePalette {
        let activeSupporterTheme = cosmetics.activeSupporterTheme(entitlement: entitlement)
        let activeSupporterAccent = cosmetics.activeSupporterAccent(entitlement: entitlement)
        let effectiveStyle = cosmetics.effectiveNowPlayingStyle(entitlement: entitlement)
        let effectiveIcon = cosmetics.effectiveAppIcon(entitlement: entitlement)

        let schemeMode: ResolvedSchemeMode = {
            if let supporterTheme = activeSupporterTheme {
                switch supporterTheme {
                case .midnightOLED, .warmVinyl: return .dark
                case .nordicFrost, .sepiaTape: return .light
                }
            }
            switch cosmetics.freeTheme {
            case .braunPaper: return .light
            case .braunGraphite: return .dark
            case .studio, .studioMono: return .adaptive
            }
        }()

        let isStudioMonoSystem = activeSupporterTheme == nil
            && cosmetics.freeTheme == .studioMono
            && activeSupporterAccent == nil
            && cosmetics.freeAccent == .system

        let accentTint: Color?
        let buttonTint: Color?
        let resolvedAccentColor: Color
        let resolvedButtonFill: Color
        let accentSoftFill: Color
        let selectionBackground: Color
        let selectionBorder: Color

        if isStudioMonoSystem {
            let monoInk = adaptiveColor(light: studioMonoInkLight, dark: studioMonoInkDark)
            let monoButtonFill = adaptiveColor(light: studioMonoButtonFillLight, dark: studioMonoButtonFillDark)
            accentTint = monoInk
            buttonTint = monoButtonFill
            resolvedAccentColor = monoInk
            resolvedButtonFill = monoButtonFill
            accentSoftFill = adaptiveColor(
                light: studioMonoInkLight,
                dark: studioMonoInkDark,
                lightAlpha: 0.08,
                darkAlpha: 0.12
            )
            selectionBackground = adaptiveColor(
                light: studioMonoInkLight,
                dark: studioMonoInkDark,
                lightAlpha: 0.10,
                darkAlpha: 0.16
            )
            selectionBorder = monoInk.opacity(0.32)
        } else if let supporterAccent = activeSupporterAccent {
            let fgRGB = accentForegroundRGB(for: supporterAccent)
            let fillRGB = accentFillRGB(for: supporterAccent)
            let fg = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode)
            let fill = fixedOrAdaptive(light: fillRGB.light, dark: fillRGB.dark, mode: schemeMode)
            accentTint = fg
            buttonTint = fill
            resolvedAccentColor = fg
            resolvedButtonFill = fill
            accentSoftFill = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode, lightAlpha: 0.11, darkAlpha: 0.17)
            selectionBackground = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode, lightAlpha: 0.14, darkAlpha: 0.22)
            selectionBorder = fg.opacity(0.42)
        } else {
            switch cosmetics.freeAccent {
            case .system:
                accentTint = nil
                buttonTint = nil
                resolvedAccentColor = Color.accentColor
                resolvedButtonFill = Color.accentColor
                accentSoftFill = Color.accentColor.opacity(schemeMode == .dark ? 0.16 : 0.12)
                selectionBackground = Color.accentColor.opacity(schemeMode == .dark ? 0.22 : 0.15)
                selectionBorder = Color.accentColor.opacity(0.42)
            case .vermilion, .slateBlue, .forest, .graphite:
                let fgRGB = accentForegroundRGB(for: cosmetics.freeAccent)
                let fillRGB = accentFillRGB(for: cosmetics.freeAccent)
                let fg = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode)
                let fill = fixedOrAdaptive(light: fillRGB.light, dark: fillRGB.dark, mode: schemeMode)
                accentTint = fg
                buttonTint = fill
                resolvedAccentColor = fg
                resolvedButtonFill = fill
                accentSoftFill = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode, lightAlpha: 0.11, darkAlpha: 0.17)
                selectionBackground = fixedOrAdaptive(light: fgRGB.light, dark: fgRGB.dark, mode: schemeMode, lightAlpha: 0.14, darkAlpha: 0.22)
                selectionBorder = fg.opacity(0.42)
            }
        }

        if let supporterTheme = activeSupporterTheme {
            return paletteForSupporterTheme(
                supporterTheme,
                cosmetics: cosmetics,
                supporterAccent: activeSupporterAccent,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: resolvedAccentColor,
                accentButtonFill: resolvedButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                effectiveNowPlayingStyle: effectiveStyle,
                effectiveAppIcon: effectiveIcon,
                increaseContrast: increaseContrast
            )
        }

        return paletteForFreeTheme(
            cosmetics.freeTheme,
            cosmetics: cosmetics,
            supporterAccent: activeSupporterAccent,
            accentTint: accentTint,
            buttonTint: buttonTint,
            accentColor: resolvedAccentColor,
            accentButtonFill: resolvedButtonFill,
            accentSoftFill: accentSoftFill,
            selectionBackground: selectionBackground,
            selectionBorder: selectionBorder,
            effectiveNowPlayingStyle: effectiveStyle,
            effectiveAppIcon: effectiveIcon,
            increaseContrast: increaseContrast
        )
    }

    private static func paletteForFreeTheme(
        _ theme: SKThemePreset,
        cosmetics: CosmeticPreferences,
        supporterAccent: SupporterAccentColor?,
        accentTint: Color?,
        buttonTint: Color?,
        accentColor: Color,
        accentButtonFill: Color,
        accentSoftFill: Color,
        selectionBackground: Color,
        selectionBorder: Color,
        effectiveNowPlayingStyle: NowPlayingStyle,
        effectiveAppIcon: AlternateAppIcon,
        increaseContrast: Bool
    ) -> MobileThemePalette {
        switch theme {
        case .studio:
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: nil,
                canvasBackground: Color(uiColor: .systemBackground),
                groupedBackground: Color(uiColor: .systemGroupedBackground),
                surfaceBackground: Color(uiColor: .secondarySystemBackground),
                primaryInk: Color(uiColor: .label),
                secondaryInk: Color(uiColor: .secondaryLabel),
                tertiaryInk: Color(uiColor: increaseContrast ? .secondaryLabel : .tertiaryLabel),
                separator: Color(uiColor: increaseContrast ? .opaqueSeparator : .separator),
                criticalColor: criticalColor,
                cautionColor: cautionColor
            )
        case .studioMono:
            let monoInk = adaptiveColor(light: studioMonoInkLight, dark: studioMonoInkDark)
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: nil,
                canvasBackground: adaptiveColor(light: studioMonoCanvasLight, dark: studioMonoCanvasDark),
                groupedBackground: adaptiveColor(light: studioMonoCanvasLight, dark: studioMonoCanvasDark),
                surfaceBackground: adaptiveColor(light: studioMonoSurfaceLight, dark: studioMonoSurfaceDark),
                primaryInk: monoInk,
                secondaryInk: monoInk.opacity(increaseContrast ? 0.88 : 0.76),
                tertiaryInk: monoInk.opacity(increaseContrast ? 0.80 : 0.68),
                separator: adaptiveColor(
                    light: studioMonoInkLight,
                    dark: studioMonoInkDark,
                    lightAlpha: increaseContrast ? 0.36 : 0.16,
                    darkAlpha: increaseContrast ? 0.36 : 0.18
                ),
                criticalColor: criticalColor,
                cautionColor: cautionColor
            )
        case .braunPaper:
            // Synced with macOS SKTokens: #F6F4EE canvas, #FDFCF9 surface, #1C1B19 ink
            let ink = Color(red: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0)
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0),
                groupedBackground: Color(red: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0),
                surfaceBackground: Color(red: 253.0 / 255.0, green: 252.0 / 255.0, blue: 249.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.76 : 0.66),
                separator: ink.opacity(increaseContrast ? 0.30 : 0.14),
                criticalColor: Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0),
                cautionColor: Color(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0)
            )
        case .braunGraphite:
            // Synced with macOS SKTokens: cool architectural charcoal #18191B / #222427 / #ECEEF0
            let ink = Color(red: 236.0 / 255.0, green: 238.0 / 255.0, blue: 240.0 / 255.0)
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .dark,
                canvasBackground: Color(red: 24.0 / 255.0, green: 25.0 / 255.0, blue: 27.0 / 255.0),
                groupedBackground: Color(red: 24.0 / 255.0, green: 25.0 / 255.0, blue: 27.0 / 255.0),
                surfaceBackground: Color(red: 34.0 / 255.0, green: 36.0 / 255.0, blue: 39.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.86 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.76 : 0.64),
                separator: Color.white.opacity(increaseContrast ? 0.28 : 0.13),
                criticalColor: Color(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0),
                cautionColor: Color(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0)
            )
        }
    }

    private static func paletteForSupporterTheme(
        _ supporterTheme: SupporterThemePreset,
        cosmetics: CosmeticPreferences,
        supporterAccent: SupporterAccentColor?,
        accentTint: Color?,
        buttonTint: Color?,
        accentColor: Color,
        accentButtonFill: Color,
        accentSoftFill: Color,
        selectionBackground: Color,
        selectionBorder: Color,
        effectiveNowPlayingStyle: NowPlayingStyle,
        effectiveAppIcon: AlternateAppIcon,
        increaseContrast: Bool
    ) -> MobileThemePalette {
        switch supporterTheme {
        case .midnightOLED:
            let ink = Color(red: 244.0 / 255.0, green: 244.0 / 255.0, blue: 246.0 / 255.0)
            return MobileThemePalette(
                freeTheme: cosmetics.freeTheme,
                supporterTheme: supporterTheme,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .dark,
                canvasBackground: Color.black,
                groupedBackground: Color.black,
                surfaceBackground: Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 20.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.86 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.76 : 0.62),
                separator: ink.opacity(increaseContrast ? 0.34 : 0.20),
                criticalColor: Color(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0),
                cautionColor: Color(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0)
            )
        case .warmVinyl:
            let ink = Color(red: 241.0 / 255.0, green: 232.0 / 255.0, blue: 221.0 / 255.0)
            return MobileThemePalette(
                freeTheme: cosmetics.freeTheme,
                supporterTheme: supporterTheme,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .dark,
                canvasBackground: Color(red: 30.0 / 255.0, green: 25.0 / 255.0, blue: 22.0 / 255.0),
                groupedBackground: Color(red: 30.0 / 255.0, green: 25.0 / 255.0, blue: 22.0 / 255.0),
                surfaceBackground: Color(red: 43.0 / 255.0, green: 36.0 / 255.0, blue: 32.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.85 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.76 : 0.62),
                separator: ink.opacity(increaseContrast ? 0.34 : 0.18),
                criticalColor: Color(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0),
                cautionColor: Color(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0)
            )
        case .nordicFrost:
            let ink = Color(red: 24.0 / 255.0, green: 32.0 / 255.0, blue: 42.0 / 255.0)
            return MobileThemePalette(
                freeTheme: cosmetics.freeTheme,
                supporterTheme: supporterTheme,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 238.0 / 255.0, green: 243.0 / 255.0, blue: 248.0 / 255.0),
                groupedBackground: Color(red: 238.0 / 255.0, green: 243.0 / 255.0, blue: 248.0 / 255.0),
                surfaceBackground: Color(red: 247.0 / 255.0, green: 250.0 / 255.0, blue: 252.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.76 : 0.66),
                separator: ink.opacity(increaseContrast ? 0.32 : 0.16),
                criticalColor: Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0),
                cautionColor: Color(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0)
            )
        case .sepiaTape:
            let ink = Color(red: 43.0 / 255.0, green: 34.0 / 255.0, blue: 26.0 / 255.0)
            return MobileThemePalette(
                freeTheme: cosmetics.freeTheme,
                supporterTheme: supporterTheme,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                buttonTint: buttonTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                accentSoftFill: accentSoftFill,
                selectionBackground: selectionBackground,
                selectionBorder: selectionBorder,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 241.0 / 255.0, green: 234.0 / 255.0, blue: 222.0 / 255.0),
                groupedBackground: Color(red: 241.0 / 255.0, green: 234.0 / 255.0, blue: 222.0 / 255.0),
                surfaceBackground: Color(red: 248.0 / 255.0, green: 243.0 / 255.0, blue: 235.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.78 : 0.68),
                separator: ink.opacity(increaseContrast ? 0.34 : 0.18),
                criticalColor: Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0),
                cautionColor: Color(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0)
            )
        }
    }

    // MARK: - Formatting Helpers

    /// Formats playback timestamps as `m:ss` or `h:mm:ss`.
    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Formats remaining time with a leading minus sign (`-m:ss`).
    public static func formatRemainingDuration(current: Double, total: Double) -> String {
        let remaining = max(0, total - current)
        return "-\(formatDuration(remaining))"
    }

    /// Formats a sample rate in Hz cleanly (`44.1 kHz`, `48 kHz`, `96 kHz`, `192 kHz`).
    public static func formatSampleRate(hz: Int) -> String {
        guard hz > 0 else { return "-" }
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        return String(format: "%.1f kHz", Double(hz) / 1000.0)
    }

    /// Plain summary string for a `Track` artist list (`"; "` separator matching macOS).
    public static func artistDisplayName(for track: Track) -> String {
        let artist = track.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty { return artist }
        let albumArtist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        return albumArtist.isEmpty ? "Unknown Artist" : albumArtist
    }

    /// Plain summary string for a `Track` title.
    public static func trackDisplayTitle(for track: Track) -> String {
        let trimmed = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return URL(fileURLWithPath: track.filePath).deletingPathExtension().lastPathComponent
    }

    private static func adaptiveColor(
        light: (Double, Double, Double),
        dark: (Double, Double, Double),
        lightAlpha: Double = 1.0,
        darkAlpha: Double = 1.0
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let rgb = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(red: rgb.0 / 255.0, green: rgb.1 / 255.0, blue: rgb.2 / 255.0, alpha: alpha)
        })
    }
}

// MARK: - Environment Keys

private struct MobileThemePaletteKey: EnvironmentKey {
    static let defaultValue: MobileThemePalette = MobileDesignTokens.palette()
}

private struct MobileLayoutMetricsKey: EnvironmentKey {
    static let defaultValue: MobileLayoutMetrics = .compactDefault
}

private struct MobileCosmeticsKey: EnvironmentKey {
    static let defaultValue: CosmeticPreferences = CosmeticPreferences()
}

private struct MobileSupporterEntitlementKey: EnvironmentKey {
    static let defaultValue: SupporterEntitlement = .free
}

private struct IPadOpenNowPlayingActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct IPadSelectSidebarDestinationKey: EnvironmentKey {
    static let defaultValue: ((IPadSidebarDestination) -> Void)? = nil
}

public extension EnvironmentValues {
    var mobileThemePalette: MobileThemePalette {
        get { self[MobileThemePaletteKey.self] }
        set { self[MobileThemePaletteKey.self] = newValue }
    }

    var mobileLayoutMetrics: MobileLayoutMetrics {
        get { self[MobileLayoutMetricsKey.self] }
        set { self[MobileLayoutMetricsKey.self] = newValue }
    }

    var mobileCosmetics: CosmeticPreferences {
        get { self[MobileCosmeticsKey.self] }
        set { self[MobileCosmeticsKey.self] = newValue }
    }

    var mobileSupporterEntitlement: SupporterEntitlement {
        get { self[MobileSupporterEntitlementKey.self] }
        set { self[MobileSupporterEntitlementKey.self] = newValue }
    }

    var iPadOpenNowPlayingAction: (() -> Void)? {
        get { self[IPadOpenNowPlayingActionKey.self] }
        set { self[IPadOpenNowPlayingActionKey.self] = newValue }
    }

    var iPadSelectSidebarDestination: ((IPadSidebarDestination) -> Void)? {
        get { self[IPadSelectSidebarDestinationKey.self] }
        set { self[IPadSelectSidebarDestinationKey.self] = newValue }
    }
}

private struct IPadNowPlayingToolbarItemModifier: ViewModifier {
    @Environment(\.iPadOpenNowPlayingAction) private var openNowPlaying
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.toolbar {
            if horizontalSizeClass == .regular, let openNowPlaying {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openNowPlaying()
                    } label: {
                        Image(systemName: "waveform")
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Open Now Playing")
                }
            }
        }
    }
}

private struct MobileProminentButtonTintModifier: ViewModifier {
    @Environment(\.mobileThemePalette) private var palette

    func body(content: Content) -> some View {
        content
            .tint(palette.buttonTint)
            .listItemTint(.fixed(.white))
            .foregroundStyle(.white)
    }
}

private struct MobileGroupedListSurfaceModifier: ViewModifier {
    @Environment(\.mobileThemePalette) private var palette

    @ViewBuilder
    func body(content: Content) -> some View {
        if palette.usesCustomSurface {
            content
                .scrollContentBackground(.hidden)
                .background(palette.groupedBackground)
        } else {
            content
        }
    }
}

private struct MobileSheetThemeModifier: ViewModifier {
    @Environment(\.mobileCosmetics) private var cosmetics
    @Environment(\.mobileSupporterEntitlement) private var entitlement

    func body(content: Content) -> some View {
        content.mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
    }
}

private struct MobileReadableFormMarginsModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var measuredWidth: CGFloat = 0

    func body(content: Content) -> some View {
        let shouldConstrain = horizontalSizeClass == .regular && measuredWidth > 760
        let inset = shouldConstrain ? max(20, floor((measuredWidth - 720) / 2)) : nil
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if abs(measuredWidth - proxy.size.width) > 1 {
                                measuredWidth = proxy.size.width
                            }
                        }
                        .onChange(of: proxy.size.width) { _, newWidth in
                            if abs(measuredWidth - newWidth) > 1 {
                                measuredWidth = newWidth
                            }
                        }
                }
            )
            .contentMargins(.horizontal, inset, for: .scrollContent)
    }
}

// MARK: - Theme & Artwork View Modifiers

public struct MobileThemeModifier: ViewModifier {
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement

    @Environment(\.colorSchemeContrast) private var contrast

    public init(cosmetics: CosmeticPreferences, entitlement: SupporterEntitlement) {
        self.cosmetics = cosmetics
        self.entitlement = entitlement
    }

    public func body(content: Content) -> some View {
        let resolved = MobileDesignTokens.palette(
            cosmetics: cosmetics,
            entitlement: entitlement,
            increaseContrast: contrast == .increased
        )
        content
            .environment(\.mobileThemePalette, resolved)
            .environment(\.mobileCosmetics, cosmetics)
            .environment(\.mobileSupporterEntitlement, entitlement)
            .tint(resolved.accentTint)
            .preferredColorScheme(resolved.preferredColorScheme)
    }
}

public struct MobileArtworkFrameModifier: ViewModifier {
    public let cornerRadius: CGFloat

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    public init(cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let strokeWidth: CGFloat = contrast == .increased ? 1.0 : 0.5
        content
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.separator, lineWidth: strokeWidth)
            )
    }
}

public extension View {
    /// Applies SonoKeep's native iOS/iPadOS theme palette, tint, and preferred color scheme.
    func mobileTheme(
        cosmetics: CosmeticPreferences,
        entitlement: SupporterEntitlement = .free
    ) -> some View {
        modifier(MobileThemeModifier(cosmetics: cosmetics, entitlement: entitlement))
    }

    /// Re-applies the active theme palette and preferred color scheme on presented child sheets.
    func mobileSheetTheme() -> some View {
        modifier(MobileSheetThemeModifier())
    }

    /// Applies the WCAG-AA white-text-safe button fill tint to `.borderedProminent` CTAs.
    func mobileProminentButtonTint() -> some View {
        modifier(MobileProminentButtonTintModifier())
    }

    /// Paints the active custom theme's grouped background behind `Form` and grouped `List` views.
    func mobileGroupedListSurface() -> some View {
        modifier(MobileGroupedListSurfaceModifier())
    }

    /// Constrains wide grouped forms on 11-inch and 13-inch iPad landscape to a ~720 pt readable measure.
    func mobileReadableFormMargins() -> some View {
        modifier(MobileReadableFormMarginsModifier())
    }

    /// Clips artwork with continuous corners and a contrast-aware hairline border.
    func mobileArtworkFrame(cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius) -> some View {
        modifier(MobileArtworkFrameModifier(cornerRadius: cornerRadius))
    }

    /// Adds the iPad "Open Now Playing" waveform button to pushed detail views while a track is loaded.
    func iPadNowPlayingToolbarItem() -> some View {
        modifier(IPadNowPlayingToolbarItemModifier())
    }

    /// Applies `.presentationSizing(.page)` on iOS 18+ while keeping default sheet sizing on iOS 17.
    @ViewBuilder
    func mobilePresentationSizingPage() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }

    /// Applies `.presentationSizing(.form)` on iOS 18+ while keeping default sheet sizing on iOS 17.
    @ViewBuilder
    func mobilePresentationSizingForm() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.form)
        } else {
            self
        }
    }
}

// MARK: - Reusable Native Artwork Placeholder

/// Minimal system-surface placeholder used when a track or album has no embedded artwork.
public struct MobileArtworkPlaceholderView: View {
    public let systemImage: String
    public let cornerRadius: CGFloat

    @Environment(\.mobileThemePalette) private var palette

    public init(
        systemImage: String = "music.note",
        cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius
    ) {
        self.systemImage = systemImage
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(uiColor: .secondarySystemFill))
            Image(systemName: systemImage)
                .font(.title2.weight(.regular))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
        }
        .aspectRatio(1, contentMode: .fit)
        .mobileArtworkFrame(cornerRadius: cornerRadius)
    }
}
