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
            return min(340, max(150, min(maxByWidth, maxByHeight)))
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

    /// Optional SwiftUI `.tint(...)` value. `nil` when using the default system accent so iOS controls keep native tint.
    public let accentTint: Color?
    /// Concrete foreground accent color for icons, selection states, and active controls.
    public let accentColor: Color
    /// Solid button fill color verified for WCAG AA contrast with white foreground text.
    public let accentButtonFill: Color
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
        return freeTheme.displayName
    }
}

// MARK: - Central Mobile Design Tokens

/// Native iOS/iPadOS 26/27 design tokens shared across SonoKeep for iPhone and iPad.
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

    // MARK: - Free Mac-Matched Accents (All 5 Free Forever)

    /// Adaptive foreground color for the 5 free accents matching macOS `SKTokens`.
    public static func accentColor(for accent: SKAccentColor) -> Color {
        switch accent {
        case .system:
            return Color.accentColor
        case .vermilion:
            return adaptiveColor(
                light: (194, 67, 14),
                dark: (245, 122, 66)
            )
        case .slateBlue:
            return adaptiveColor(
                light: (51, 92, 142),
                dark: (121, 168, 220)
            )
        case .forest:
            return adaptiveColor(
                light: (40, 97, 71),
                dark: (107, 184, 148)
            )
        case .graphite:
            return adaptiveColor(
                light: (75, 75, 73),
                dark: (184, 182, 176)
            )
        }
    }

    /// Solid button fill color for the 5 free accents (>= 5.1:1 with white text).
    public static func accentButtonFill(for accent: SKAccentColor) -> Color {
        switch accent {
        case .system:
            return Color.accentColor
        case .vermilion:
            return Color(red: 194.0 / 255.0, green: 67.0 / 255.0, blue: 14.0 / 255.0)
        case .slateBlue:
            return Color(red: 51.0 / 255.0, green: 92.0 / 255.0, blue: 142.0 / 255.0)
        case .forest:
            return Color(red: 40.0 / 255.0, green: 97.0 / 255.0, blue: 71.0 / 255.0)
        case .graphite:
            return Color(red: 75.0 / 255.0, green: 75.0 / 255.0, blue: 73.0 / 255.0)
        }
    }

    /// Preview swatch color for pickers.
    public static func swatchColor(for accent: SKAccentColor) -> Color {
        switch accent {
        case .system:
            return Color(uiColor: .tintColor)
        case .vermilion, .slateBlue, .forest, .graphite:
            return accentButtonFill(for: accent)
        }
    }

    // MARK: - Optional Supporter Accents (Cosmetic Only)

    public static func accentColor(for accent: SupporterAccentColor) -> Color {
        switch accent {
        case .amber:
            return adaptiveColor(light: (154, 91, 0), dark: (240, 178, 74))
        case .cobalt:
            return adaptiveColor(light: (31, 79, 163), dark: (118, 165, 248))
        case .rosewood:
            return adaptiveColor(light: (142, 46, 66), dark: (229, 128, 150))
        case .sage:
            return adaptiveColor(light: (60, 102, 80), dark: (136, 186, 159))
        case .copper:
            return adaptiveColor(light: (153, 73, 34), dark: (228, 145, 102))
        case .plum:
            return adaptiveColor(light: (105, 54, 120), dark: (195, 142, 211))
        }
    }

    public static func accentButtonFill(for accent: SupporterAccentColor) -> Color {
        switch accent {
        case .amber:
            return Color(red: 154.0 / 255.0, green: 91.0 / 255.0, blue: 0.0 / 255.0)
        case .cobalt:
            return Color(red: 31.0 / 255.0, green: 79.0 / 255.0, blue: 163.0 / 255.0)
        case .rosewood:
            return Color(red: 142.0 / 255.0, green: 46.0 / 255.0, blue: 66.0 / 255.0)
        case .sage:
            return Color(red: 60.0 / 255.0, green: 102.0 / 255.0, blue: 80.0 / 255.0)
        case .copper:
            return Color(red: 153.0 / 255.0, green: 73.0 / 255.0, blue: 34.0 / 255.0)
        case .plum:
            return Color(red: 105.0 / 255.0, green: 54.0 / 255.0, blue: 120.0 / 255.0)
        }
    }

    // MARK: - Palette Resolution

    public static func palette(
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        increaseContrast: Bool = false
    ) -> MobileThemePalette {
        let activeSupporterTheme = cosmetics.activeSupporterTheme(entitlement: entitlement)
        let activeSupporterAccent = cosmetics.activeSupporterAccent(entitlement: entitlement)
        let effectiveStyle = cosmetics.effectiveNowPlayingStyle(entitlement: entitlement)
        let effectiveIcon = cosmetics.effectiveAppIcon(entitlement: entitlement)

        let accentTint: Color?
        let resolvedAccentColor: Color
        let resolvedButtonFill: Color

        if let supporterAccent = activeSupporterAccent {
            let fg = accentColor(for: supporterAccent)
            accentTint = fg
            resolvedAccentColor = fg
            resolvedButtonFill = accentButtonFill(for: supporterAccent)
        } else {
            switch cosmetics.freeAccent {
            case .system:
                accentTint = nil
                resolvedAccentColor = Color.accentColor
                resolvedButtonFill = Color.accentColor
            case .vermilion, .slateBlue, .forest, .graphite:
                let fg = accentColor(for: cosmetics.freeAccent)
                accentTint = fg
                resolvedAccentColor = fg
                resolvedButtonFill = accentButtonFill(for: cosmetics.freeAccent)
            }
        }

        if let supporterTheme = activeSupporterTheme {
            return paletteForSupporterTheme(
                supporterTheme,
                cosmetics: cosmetics,
                supporterAccent: activeSupporterAccent,
                accentTint: accentTint,
                accentColor: resolvedAccentColor,
                accentButtonFill: resolvedButtonFill,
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
            accentColor: resolvedAccentColor,
            accentButtonFill: resolvedButtonFill,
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
        accentColor: Color,
        accentButtonFill: Color,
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
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: nil,
                canvasBackground: Color(uiColor: .systemBackground),
                groupedBackground: Color(uiColor: .systemGroupedBackground),
                surfaceBackground: Color(uiColor: .secondarySystemGroupedBackground),
                primaryInk: Color(uiColor: .label),
                secondaryInk: Color(uiColor: .secondaryLabel),
                tertiaryInk: Color(uiColor: increaseContrast ? .secondaryLabel : .tertiaryLabel),
                separator: Color(uiColor: increaseContrast ? .opaqueSeparator : .separator),
                criticalColor: criticalColor,
                cautionColor: cautionColor
            )
        case .studioMono:
            let monoAccent: Color = (supporterAccent == nil && cosmetics.freeAccent == .system)
                ? Color(uiColor: .label)
                : accentColor
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                accentColor: monoAccent,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: nil,
                canvasBackground: Color(uiColor: .systemBackground),
                groupedBackground: Color(uiColor: .systemGroupedBackground),
                surfaceBackground: Color(uiColor: .secondarySystemGroupedBackground),
                primaryInk: Color(uiColor: .label),
                secondaryInk: Color(uiColor: .label).opacity(increaseContrast ? 0.86 : 0.74),
                tertiaryInk: Color(uiColor: .label).opacity(increaseContrast ? 0.76 : 0.62),
                separator: Color(uiColor: increaseContrast ? .opaqueSeparator : .separator),
                criticalColor: criticalColor,
                cautionColor: cautionColor
            )
        case .braunPaper:
            let ink = Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 26.0 / 255.0)
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 243.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0),
                groupedBackground: Color(red: 243.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0),
                surfaceBackground: Color(red: 249.0 / 255.0, green: 248.0 / 255.0, blue: 244.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.60),
                separator: ink.opacity(increaseContrast ? 0.34 : 0.18),
                criticalColor: Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0),
                cautionColor: Color(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0)
            )
        case .braunGraphite:
            let ink = Color(red: 237.0 / 255.0, green: 235.0 / 255.0, blue: 230.0 / 255.0)
            return MobileThemePalette(
                freeTheme: theme,
                supporterTheme: nil,
                freeAccent: cosmetics.freeAccent,
                supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveNowPlayingStyle,
                effectiveAppIcon: effectiveAppIcon,
                increaseContrast: increaseContrast,
                accentTint: accentTint,
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .dark,
                canvasBackground: Color(red: 27.0 / 255.0, green: 27.0 / 255.0, blue: 26.0 / 255.0),
                groupedBackground: Color(red: 27.0 / 255.0, green: 27.0 / 255.0, blue: 26.0 / 255.0),
                surfaceBackground: Color(red: 36.0 / 255.0, green: 36.0 / 255.0, blue: 34.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.60),
                separator: ink.opacity(increaseContrast ? 0.34 : 0.18),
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
        accentColor: Color,
        accentButtonFill: Color,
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
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .dark,
                canvasBackground: Color.black,
                groupedBackground: Color.black,
                surfaceBackground: Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 20.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.86 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.58),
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
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .dark,
                canvasBackground: Color(red: 30.0 / 255.0, green: 25.0 / 255.0, blue: 22.0 / 255.0),
                groupedBackground: Color(red: 30.0 / 255.0, green: 25.0 / 255.0, blue: 22.0 / 255.0),
                surfaceBackground: Color(red: 43.0 / 255.0, green: 36.0 / 255.0, blue: 32.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.85 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.58),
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
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 238.0 / 255.0, green: 243.0 / 255.0, blue: 248.0 / 255.0),
                groupedBackground: Color(red: 238.0 / 255.0, green: 243.0 / 255.0, blue: 248.0 / 255.0),
                surfaceBackground: Color(red: 247.0 / 255.0, green: 250.0 / 255.0, blue: 252.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.60),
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
                accentColor: accentColor,
                accentButtonFill: accentButtonFill,
                preferredColorScheme: .light,
                canvasBackground: Color(red: 241.0 / 255.0, green: 234.0 / 255.0, blue: 222.0 / 255.0),
                groupedBackground: Color(red: 241.0 / 255.0, green: 234.0 / 255.0, blue: 222.0 / 255.0),
                surfaceBackground: Color(red: 248.0 / 255.0, green: 243.0 / 255.0, blue: 235.0 / 255.0),
                primaryInk: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.60),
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

    /// Plain summary string for a `Track` artist list.
    public static func artistDisplayName(for track: Track) -> String {
        let joined = track.artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        if !joined.isEmpty { return joined }
        let albumArtists = track.albumArtists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        return albumArtists.isEmpty ? "Unknown Artist" : albumArtists
    }

    /// Plain summary string for a `Track` title.
    public static func trackDisplayTitle(for track: Track) -> String {
        let trimmed = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return URL(fileURLWithPath: track.filePath).deletingPathExtension().lastPathComponent
    }

    private static func adaptiveColor(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0 / 255.0, green: rgb.1 / 255.0, blue: rgb.2 / 255.0, alpha: 1.0)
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
                    .accessibilityLabel("Open Now Playing")
                }
            }
        }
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
