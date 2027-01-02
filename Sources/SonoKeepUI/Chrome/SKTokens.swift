import AppKit
import SwiftUI
import SonoKeepCore

/// Central Braun / Dieter Rams visual design tokens for SonoKeep v2.
/// Every v2 view consumes SKTokens rather than hard-coded colors, radii, or body font sizes.
public enum SKTokens {
    // MARK: - Spacing (8pt grid; 4 only inside compact controls)
    public static let space4: CGFloat = 4
    public static let space8: CGFloat = 8
    public static let space12: CGFloat = 12
    public static let space16: CGFloat = 16
    public static let space24: CGFloat = 24
    public static let space32: CGFloat = 32

    // MARK: - Corner Radii
    public static let controlRadius: CGFloat = 4
    public static let cardRadius: CGFloat = 5
    public static let artworkRadius: CGFloat = 3

    // MARK: - Hairline
    public static func hairlineWidth(increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) -> CGFloat {
        increaseContrast ? 1.0 : 0.5
    }

    public static func hairlineWidth(displayScale: CGFloat, increaseContrast: Bool = false) -> CGFloat {
        let pixel = 1.0 / max(1.0, displayScale)
        return increaseContrast ? 2 * pixel : pixel
    }

    // MARK: - Status Colors (No green; normal/good states use ink + check glyph)
    // C5: Adaptive WCAG AA critical red — #B91C1C (>5.7:1 on Paper / Light Studio) on light, #FF736B (>6.4:1 on Graphite / >4.8:1 on Dark Studio) on dark.
    public static let criticalColorLightNS = NSColor(srgbRed: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0, alpha: 1.0)
    public static let criticalColorDarkNS = NSColor(srgbRed: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0, alpha: 1.0)
    public static let criticalNSColor = NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [
            .darkAqua, .aqua,
            .vibrantDark, .vibrantLight,
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua
        ])
        switch match {
        case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua:
            return SKTokens.criticalColorDarkNS
        default:
            return SKTokens.criticalColorLightNS
        }
    }
    public static let criticalColor = Color(nsColor: criticalNSColor)
    // Distinct ochre-amber hue so caution never collides with Braun signal orange (#E2561D).
    public static let cautionColor = Color(red: 196.0 / 255.0, green: 138.0 / 255.0, blue: 16.0 / 255.0)
    // WCAG AA text-contrast caution variants (P1-9): #8A5A00 (~5.6:1 on Braun Paper #F9F8F4) and #E5AE32 (~8.9:1 on dark).
    public static let cautionTextLight = Color(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0)
    public static let cautionTextDark = Color(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0)
    public static let braunSignalOrange = Color(red: 226.0 / 255.0, green: 86.0 / 255.0, blue: 29.0 / 255.0)

    // MARK: - Motion
    public static func standardAnimation(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.15)
    }
    /// For a panel that slides in or out at the edge of the window.
    public static func panelAnimation(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28)
    }

    // MARK: - Curated Accent Colors (WCAG AA >= 4.5:1 Verified, 100% Free)

    private static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [
            .darkAqua, .aqua,
            .vibrantDark, .vibrantLight,
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua
        ])
        switch match {
        case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua:
            return true
        default:
            return false
        }
    }

    private static func dynamicNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            isDarkAppearance(appearance) ? dark : light
        }
    }

    /// Light-mode white-text-safe solid button / swatch fill (>= 5.18:1 with white text, >= 4.58:1 on light surfaces).
    public static func accentFillLightNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.controlAccentColor
        case .vermilion:
            return NSColor(srgbRed: 194.0 / 255.0, green: 65.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0) // #C2410E (5.18:1 white-on-fill, 4.58:1 on #F3F1EC)
        case .slateBlue:
            return NSColor(srgbRed: 41.0 / 255.0, green: 93.0 / 255.0, blue: 155.0 / 255.0, alpha: 1.0) // #295D9B (6.70:1 white-on-fill, 5.94:1 on #F3F1EC)
        case .forest:
            return NSColor(srgbRed: 31.0 / 255.0, green: 107.0 / 255.0, blue: 73.0 / 255.0, alpha: 1.0) // #1F6B49 (6.45:1 white-on-fill, 5.71:1 on #F3F1EC)
        case .graphite:
            return NSColor(srgbRed: 72.0 / 255.0, green: 75.0 / 255.0, blue: 80.0 / 255.0, alpha: 1.0) // #484B50 (8.76:1 white-on-fill, 7.76:1 on #F3F1EC)
        }
    }

    /// Dark-mode white-text-safe solid button / swatch fill (>= 4.69:1 with white text, luminous on dark surfaces).
    public static func accentFillDarkNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.controlAccentColor
        case .vermilion:
            return NSColor(srgbRed: 205.0 / 255.0, green: 71.0 / 255.0, blue: 17.0 / 255.0, alpha: 1.0) // #CD4711 (4.69:1 white-on-fill)
        case .slateBlue:
            return NSColor(srgbRed: 47.0 / 255.0, green: 110.0 / 255.0, blue: 192.0 / 255.0, alpha: 1.0) // #2F6EC0 (5.11:1 white-on-fill)
        case .forest:
            return NSColor(srgbRed: 30.0 / 255.0, green: 123.0 / 255.0, blue: 82.0 / 255.0, alpha: 1.0) // #1E7B52 (5.24:1 white-on-fill)
        case .graphite:
            return NSColor(srgbRed: 104.0 / 255.0, green: 109.0 / 255.0, blue: 118.0 / 255.0, alpha: 1.0) // #686D76 (5.25:1 white-on-fill)
        }
    }

    /// Adaptive Light/Dark solid button / swatch fill (>= 4.69:1 with white text in both appearances).
    public static func adaptiveAccentFillNSColor(for accent: SKAccentColor) -> NSColor {
        if accent == .system {
            return NSColor.controlAccentColor
        }
        return dynamicNSColor(
            light: accentFillLightNSColor(for: accent),
            dark: accentFillDarkNSColor(for: accent)
        )
    }

    /// White-text-safe solid button / swatch fill (>= 4.69:1 with white text, >= 4.58:1 on light surfaces).
    public static func accentFillNSColor(for accent: SKAccentColor) -> NSColor {
        adaptiveAccentFillNSColor(for: accent)
    }

    public static func accentFillColor(for accent: SKAccentColor) -> Color {
        accent == .system ? Color.accentColor : Color(nsColor: accentFillNSColor(for: accent))
    }

    /// Swatch preview fill resolved explicitly for a given light/dark scheme.
    public static func swatchColor(for accent: SKAccentColor, isDark: Bool) -> Color {
        if accent == .system {
            return Color.accentColor
        }
        return Color(nsColor: isDark ? accentFillDarkNSColor(for: accent) : accentFillLightNSColor(for: accent))
    }

    /// Prominent button fill color (always >= 4.69:1 with white foreground text in both Light & Dark appearances).
    public static func buttonFillColor(for accent: SKAccentColor) -> Color {
        accentFillColor(for: accent)
    }

    /// Light-appearance foreground accent (icons, toggles, stars, links, active highlights) — all >= 4.79:1 on #FAF9F6 / #F3F1EC / #F6F4EE / #FDFCF9 / #FFFFFF.
    public static func accentLightNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.linkColor
        case .vermilion:
            return NSColor(srgbRed: 190.0 / 255.0, green: 62.0 / 255.0, blue: 12.0 / 255.0, alpha: 1.0) // #BE3E0C (4.79:1 on #F3F1EC, 4.95:1 on #F6F4EE)
        case .slateBlue:
            return NSColor(srgbRed: 38.0 / 255.0, green: 87.0 / 255.0, blue: 146.0 / 255.0, alpha: 1.0) // #265792 (6.50:1 on #F3F1EC, 6.72:1 on #F6F4EE)
        case .forest:
            return NSColor(srgbRed: 27.0 / 255.0, green: 98.0 / 255.0, blue: 66.0 / 255.0, alpha: 1.0) // #1B6242 (6.48:1 on #F3F1EC, 6.70:1 on #F6F4EE)
        case .graphite:
            return NSColor(srgbRed: 68.0 / 255.0, green: 71.0 / 255.0, blue: 76.0 / 255.0, alpha: 1.0) // #44474C (8.26:1 on #F3F1EC, 8.54:1 on #F6F4EE)
        }
    }

    /// Dark-appearance foreground accent (icons, toggles, stars, links, active highlights) — all >= 4.79:1 on #18191B / #222427 / #1B1B1A / #242422 / #1E1E1E / #323232.
    public static func accentDarkNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.linkColor
        case .vermilion:
            return NSColor(srgbRed: 245.0 / 255.0, green: 124.0 / 255.0, blue: 68.0 / 255.0, alpha: 1.0) // #F57C44 (4.79:1 on #323232, 6.06:1 on #222427, 6.66:1 on #18191B)
        case .slateBlue:
            return NSColor(srgbRed: 114.0 / 255.0, green: 174.0 / 255.0, blue: 244.0 / 255.0, alpha: 1.0) // #72AEF4 (5.54:1 on #323232, 7.01:1 on #222427, 7.71:1 on #18191B)
        case .forest:
            return NSColor(srgbRed: 90.0 / 255.0, green: 197.0 / 255.0, blue: 149.0 / 255.0, alpha: 1.0) // #5AC595 (6.02:1 on #323232, 7.62:1 on #222427, 8.38:1 on #18191B)
        case .graphite:
            return NSColor(srgbRed: 192.0 / 255.0, green: 195.0 / 255.0, blue: 202.0 / 255.0, alpha: 1.0) // #C0C3CA (7.27:1 on #323232, 9.20:1 on #222427, 10.12:1 on #18191B)
        }
    }

    /// Adaptive Light/Dark foreground accent NSColor for Studio & Studio Mono themes (H2).
    public static func adaptiveAccentNSColor(for accent: SKAccentColor) -> NSColor {
        if accent == .system {
            return NSColor.linkColor
        }
        return dynamicNSColor(
            light: accentLightNSColor(for: accent),
            dark: accentDarkNSColor(for: accent)
        )
    }

    public static func accentTextLightNSColor(for accent: SKAccentColor) -> NSColor {
        accentLightNSColor(for: accent)
    }

    public static func accentTextDarkNSColor(for accent: SKAccentColor) -> NSColor {
        accentDarkNSColor(for: accent)
    }

    public static func adaptiveAccentTextNSColor(for accent: SKAccentColor) -> NSColor {
        adaptiveAccentNSColor(for: accent)
    }

    // MARK: - Studio Mono Adaptive Pure Monochrome Surface Tokens

    private static let studioMonoBackgroundLightNS = NSColor(srgbRed: 244.0 / 255.0, green: 244.0 / 255.0, blue: 243.0 / 255.0, alpha: 1.0) // #F4F4F3
    private static let studioMonoBackgroundDarkNS = NSColor(srgbRed: 22.0 / 255.0, green: 22.0 / 255.0, blue: 22.0 / 255.0, alpha: 1.0) // #161616
    private static let studioMonoSurfaceLightNS = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0) // #FFFFFF
    private static let studioMonoSurfaceDarkNS = NSColor(srgbRed: 32.0 / 255.0, green: 32.0 / 255.0, blue: 32.0 / 255.0, alpha: 1.0) // #202020
    private static let studioMonoInkLightNS = NSColor(srgbRed: 20.0 / 255.0, green: 20.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0) // #141414
    private static let studioMonoInkDarkNS = NSColor(srgbRed: 240.0 / 255.0, green: 240.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0) // #F0F0F0

    private static let studioMonoBackgroundNS = dynamicNSColor(light: studioMonoBackgroundLightNS, dark: studioMonoBackgroundDarkNS)
    private static let studioMonoSurfaceNS = dynamicNSColor(light: studioMonoSurfaceLightNS, dark: studioMonoSurfaceDarkNS)
    private static let studioMonoInkNS = dynamicNSColor(light: studioMonoInkLightNS, dark: studioMonoInkDarkNS)

    // MARK: - Theme Palette
    public struct Palette: Sendable, Equatable {
        fileprivate enum CacheIdentity: Hashable, Sendable {
            case resolved(ResolvedStudioPalette, Bool?)
            case legacy(SKThemePreset, SKAccentColor, Bool)
        }

        fileprivate let cacheIdentity: CacheIdentity
        public internal(set) var resolved: ResolvedStudioPalette? = nil

        public static func == (lhs: Palette, rhs: Palette) -> Bool {
            lhs.cacheIdentity == rhs.cacheIdentity
        }
        public var onFill: Color { resolved?.accent.onFill.color ?? .white }
        public var playerAccent: Color { resolved?.playerAccent.foreground.color ?? accent }
        public var coverRadius: CGFloat { resolved?.coverCorner.radiusPoints ?? SKTokens.artworkRadius }
        public var fontDesign: Font.Design {
            switch resolved?.typography {
            case .editorialSerif: .serif
            case .technicalMono: .monospaced
            case .rounded: .rounded
            default: .default
            }
        }
        public let preset: SKThemePreset
        public let accentColor: SKAccentColor
        public let background: Color
        public let surface: Color
        public let ink: Color
        public let secondaryInk: Color
        public let tertiaryInk: Color
        public let hairline: Color
        public let accent: Color
        public let preferredColorScheme: ColorScheme?

        /// Appearance-aware prominent button fill NSColor (>= 4.69:1 white-text contrast in both Light and Dark).
        public var buttonFillNSColor: NSColor {
            if let resolved { return resolved.accent.fill.ns }
            if preset == .studioMono && accentColor == .system {
                return SKTokens.dynamicNSColor(
                    light: NSColor(srgbRed: 38.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0),
                    dark: NSColor(srgbRed: 82.0 / 255.0, green: 82.0 / 255.0, blue: 82.0 / 255.0, alpha: 1.0)
                )
            }
            switch preset {
            case .braunPaper:
                return SKTokens.accentFillLightNSColor(for: accentColor)
            case .braunGraphite:
                return SKTokens.accentFillDarkNSColor(for: accentColor)
            case .studio, .studioMono:
                return SKTokens.adaptiveAccentFillNSColor(for: accentColor)
            }
        }

        /// Behind a chosen tab or filter, with `ink` on it. The accent colour is for the main action of a page and for what is switched on.
        public var chosenFill: Color { ink.opacity(0.15) }

        /// The same for the system's own segments, on which the system writes in white.
        var chosenSegmentTint: Color {
            resolved?.surfaces.detail.deepenedForWhiteText.color
                ?? Color(nsColor: SKTokens.dynamicNSColor(light: NSColor(white: 0.42, alpha: 1), dark: NSColor(white: 0.36, alpha: 1)))
        }

        /// Prominent button fill color with guaranteed >= 4.69:1 white-text contrast in both Light and Dark appearances.
        public var buttonFillColor: Color {
            if let resolved { return resolved.accent.fill.color }
            return (accentColor == .system && preset != .studioMono) ? Color.accentColor : Color(nsColor: buttonFillNSColor)
        }

        /// WCAG AA button fill tint for `.borderedProminent` buttons and window `.tint(...)` (C1 / H2).
        /// Uses the surface-matched white-text-safe fill (`buttonFillColor`) when a curated accent or Studio Mono is chosen,
        /// and `nil` when using `.system` on non-monochrome themes so macOS system accent renders legible prominent buttons.
        public var buttonTint: Color? {
            if let resolved { return resolved.accent.whiteTextFill.color }
            return (accentColor == .system && preset != .studioMono) ? nil : buttonFillColor
        }

        /// WCAG AA accent text ink for small labels on light vs dark surfaces (P1-5 / P1-B / v1.1).
        public var accentText: Color {
            if let resolved { return resolved.accent.foreground.color }
            if accentColor == .system {
                return preset == .studioMono ? Color(nsColor: SKTokens.studioMonoInkNS) : Color(nsColor: .linkColor)
            }
            switch preset {
            case .braunPaper:
                return Color(nsColor: SKTokens.accentTextLightNSColor(for: accentColor))
            case .braunGraphite:
                return Color(nsColor: SKTokens.accentTextDarkNSColor(for: accentColor))
            case .studio, .studioMono:
                return Color(nsColor: SKTokens.adaptiveAccentTextNSColor(for: accentColor))
            }
        }

        /// Soft translucent wash derived from the active accent (AppKit NSColor) for pills, chips, active lines, and subtle badges.
        public var accentSoftFillNSColor: NSColor {
            if let resolved { return resolved.accent.softWash.ns }
            if accentColor == .system && preset == .studioMono {
                return SKTokens.dynamicNSColor(
                    light: SKTokens.studioMonoInkLightNS.withAlphaComponent(0.08),
                    dark: SKTokens.studioMonoInkDarkNS.withAlphaComponent(0.12)
                )
            }
            switch preset {
            case .braunPaper:
                return SKTokens.accentLightNSColor(for: accentColor).withAlphaComponent(0.11)
            case .braunGraphite:
                return SKTokens.accentDarkNSColor(for: accentColor).withAlphaComponent(0.16)
            case .studio, .studioMono:
                return SKTokens.dynamicNSColor(
                    light: SKTokens.accentLightNSColor(for: accentColor).withAlphaComponent(0.11),
                    dark: SKTokens.accentDarkNSColor(for: accentColor).withAlphaComponent(0.17)
                )
            }
        }

        /// Soft translucent wash derived from the active accent for pills, chips, active lines, and subtle badges.
        public var accentSoftFill: Color {
            Color(nsColor: accentSoftFillNSColor)
        }

        /// Refined focused selection highlight tint (AppKit NSColor) that harmonizes with the chosen surface and accent.
        public var selectionBackgroundNSColor: NSColor {
            if let resolved { return resolved.accent.softWash.ns }
            if accentColor == .system {
                if preset == .studioMono {
                    return SKTokens.dynamicNSColor(
                        light: SKTokens.studioMonoInkLightNS.withAlphaComponent(0.10),
                        dark: SKTokens.studioMonoInkDarkNS.withAlphaComponent(0.16)
                    )
                }
                switch preset {
                case .braunPaper:
                    return NSColor.controlAccentColor.withAlphaComponent(0.14)
                case .braunGraphite:
                    return NSColor.controlAccentColor.withAlphaComponent(0.24)
                case .studio, .studioMono:
                    return SKTokens.dynamicNSColor(
                        light: NSColor.controlAccentColor.withAlphaComponent(0.14),
                        dark: NSColor.controlAccentColor.withAlphaComponent(0.24)
                    )
                }
            }
            switch preset {
            case .braunPaper:
                return SKTokens.accentLightNSColor(for: accentColor).withAlphaComponent(0.14)
            case .braunGraphite:
                return SKTokens.accentDarkNSColor(for: accentColor).withAlphaComponent(0.21)
            case .studio, .studioMono:
                return SKTokens.dynamicNSColor(
                    light: SKTokens.accentLightNSColor(for: accentColor).withAlphaComponent(0.14),
                    dark: SKTokens.accentDarkNSColor(for: accentColor).withAlphaComponent(0.22)
                )
            }
        }

        /// Refined unfocused selection highlight tint (AppKit NSColor).
        public var selectionUnfocusedBackgroundNSColor: NSColor {
            if let resolved { return resolved.inactiveSelection.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0, alpha: 0.07)
            case .braunGraphite:
                return NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09)
            case .studio:
                return NSColor.unemphasizedSelectedContentBackgroundColor
            case .studioMono:
                return SKTokens.dynamicNSColor(
                    light: SKTokens.studioMonoInkLightNS.withAlphaComponent(0.07),
                    dark: SKTokens.studioMonoInkDarkNS.withAlphaComponent(0.10)
                )
            }
        }

        /// Refined focused selection highlight tint (SwiftUI Color).
        public var selectionBackground: Color {
            Color(nsColor: selectionBackgroundNSColor)
        }

        /// Refined unfocused selection highlight tint (SwiftUI Color).
        public var selectionUnfocusedBackground: Color {
            Color(nsColor: selectionUnfocusedBackgroundNSColor)
        }

        /// Crisp subtle border color for selected cards, pills, and active drop targets.
        public var selectionBorder: Color {
            if let resolved { return resolved.accent.ring.color }
            if accentColor == .system && preset == .studioMono {
                return ink.opacity(0.32)
            }
            return accent.opacity(0.42)
        }

        public var resolvedCustomFonts: StudioCustomFonts {
            resolved?.customFonts ?? .default
        }

        public var overridesAdjustedForReadability: Bool {
            resolved?.overridesAdjustedForReadability ?? false
        }

        private static func swiftUIWeight(_ choice: StudioFontWeightChoice) -> Font.Weight {
            switch choice {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }

        private static func nsWeight(_ choice: StudioFontWeightChoice) -> NSFont.Weight {
            switch choice {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }

        private func customNSFont(
            for spec: StudioFontRoleSpec,
            size: CGFloat,
            fallbackDesign: NSFontDescriptor.SystemDesign,
            requireFixedPitch: Bool = false
        ) -> NSFont {
            StudioFontCache.shared.resolveNSFont(
                familyName: spec.familyName,
                weight: spec.weight,
                size: size,
                fallbackDesign: fallbackDesign,
                requireFixedPitch: requireFixedPitch
            )
        }

        public func headingFont(size: CGFloat) -> Font {
            let spec = resolvedCustomFonts.headings
            if let family = spec.familyName, !family.isEmpty,
               StudioFontCache.shared.isFamilyAvailable(family) {
                return Font.custom(family, size: size).weight(Self.swiftUIWeight(spec.weight))
            }
            let design: Font.Design = {
                switch resolved?.typography ?? .system {
                case .system: return .default
                case .editorialSerif: return .serif
                case .technicalMono: return .monospaced
                case .rounded: return .rounded
                }
            }()
            return Font.system(size: size, weight: Self.swiftUIWeight(spec.weight), design: design)
        }

        public func bodyFont(size: CGFloat) -> Font {
            let spec = resolvedCustomFonts.body
            if let family = spec.familyName, !family.isEmpty,
               StudioFontCache.shared.isFamilyAvailable(family) {
                return Font.custom(family, size: size).weight(Self.swiftUIWeight(spec.weight))
            }
            let design: Font.Design = (resolved?.typography == .technicalMono) ? .monospaced : .default
            return Font.system(size: size, weight: Self.swiftUIWeight(spec.weight), design: design)
        }

        public func technicalFont(size: CGFloat) -> Font {
            let spec = resolvedCustomFonts.technical
            if let family = spec.familyName, !family.isEmpty,
               StudioFontCache.shared.isFixedPitchFamily(family) {
                return Font.custom(family, size: size).weight(Self.swiftUIWeight(spec.weight)).monospacedDigit()
            }
            return Font.system(size: size, weight: Self.swiftUIWeight(spec.weight), design: .monospaced).monospacedDigit()
        }

        public func bodyNSFont(size: CGFloat, bold: Bool = false) -> NSFont {
            var spec = resolvedCustomFonts.body
            if bold { spec.weight = .semibold }
            let design: NSFontDescriptor.SystemDesign = (resolved?.typography == .technicalMono) ? .monospaced : .default
            return customNSFont(for: spec, size: size, fallbackDesign: design, requireFixedPitch: false)
        }

        public func technicalNSFont(size: CGFloat) -> NSFont {
            customNSFont(for: resolvedCustomFonts.technical, size: size, fallbackDesign: .monospaced, requireFixedPitch: true)
        }

        /// Computes table row height accounting for actual installed body AND technical font line metrics so tall fonts never clip.
        public func effectiveTableRowHeight(density: SKRowDensity, textSize: SKTextSize) -> CGFloat {
            let base = CGFloat(density.tableRowHeight(for: textSize))
            guard resolvedCustomFonts.body.isCustom || resolvedCustomFonts.technical.isCustom else { return base }
            let bodyFont = bodyNSFont(size: CGFloat(textSize.bodyFontSize))
            let techFont = technicalNSFont(size: CGFloat(max(10, textSize.captionFontSize)))
            let bodyLineHeight = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading)
            let techLineHeight = ceil(techFont.ascender - techFont.descender + techFont.leading)
            let tallest = max(bodyLineHeight, techLineHeight)
            let minPadding: CGFloat = density == .compact ? 8 : 12
            return max(base, tallest + minPadding)
        }

        /// Direct AppKit NSColor accessors for bridged views (TrackTableView, headers, chrome).
        public var backgroundNSColor: NSColor {
            if let resolved { return resolved.surfaces.canvas.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0, alpha: 1.0)
            case .braunGraphite:
                return NSColor(srgbRed: 24.0 / 255.0, green: 25.0 / 255.0, blue: 27.0 / 255.0, alpha: 1.0)
            case .studio:
                return NSColor.windowBackgroundColor
            case .studioMono:
                return SKTokens.studioMonoBackgroundNS
            }
        }

        public var surfaceNSColor: NSColor {
            if let resolved { return resolved.surfaces.surface.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 253.0 / 255.0, green: 252.0 / 255.0, blue: 249.0 / 255.0, alpha: 1.0)
            case .braunGraphite:
                return NSColor(srgbRed: 34.0 / 255.0, green: 36.0 / 255.0, blue: 39.0 / 255.0, alpha: 1.0)
            case .studio:
                return NSColor.controlBackgroundColor
            case .studioMono:
                return SKTokens.studioMonoSurfaceNS
            }
        }

        public var inkNSColor: NSColor {
            if let resolved { return resolved.surfaces.text.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0, alpha: 1.0)
            case .braunGraphite:
                return NSColor(srgbRed: 236.0 / 255.0, green: 238.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0)
            case .studio:
                return NSColor.labelColor
            case .studioMono:
                return SKTokens.studioMonoInkNS
            }
        }

        public var secondaryInkNSColor: NSColor {
            if let resolved { return resolved.surfaces.detail.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0, alpha: 0.68)
            case .braunGraphite:
                return NSColor(srgbRed: 236.0 / 255.0, green: 238.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.70)
            case .studio:
                return NSColor.secondaryLabelColor
            case .studioMono:
                return SKTokens.dynamicNSColor(
                    light: SKTokens.studioMonoInkLightNS.withAlphaComponent(0.74),
                    dark: SKTokens.studioMonoInkDarkNS.withAlphaComponent(0.74)
                )
            }
        }

        public var hairlineNSColor: NSColor {
            if let resolved { return resolved.surfaces.hairline.ns }
            switch preset {
            case .braunPaper:
                return NSColor(srgbRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0, alpha: 0.14)
            case .braunGraphite:
                return NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.13)
            case .studio:
                return NSColor.separatorColor
            case .studioMono:
                return SKTokens.dynamicNSColor(
                    light: SKTokens.studioMonoInkLightNS.withAlphaComponent(0.16),
                    dark: SKTokens.studioMonoInkDarkNS.withAlphaComponent(0.18)
                )
            }
        }

        /// WCAG AA critical red ink resolved explicitly for Braun Paper/Graphite and adaptively for Studio themes (C5).
        /// Always independent from user accent color.
        public var criticalTextColor: Color {
            if let resolved { return resolved.isDark ? Color(nsColor: SKTokens.criticalColorDarkNS) : Color(nsColor: SKTokens.criticalColorLightNS) }
            switch preset {
            case .braunPaper:
                return Color(nsColor: SKTokens.criticalColorLightNS)
            case .braunGraphite:
                return Color(nsColor: SKTokens.criticalColorDarkNS)
            case .studio, .studioMono:
                return SKTokens.criticalColor
            }
        }

        /// WCAG AA caution text ink for light vs dark surfaces (P1-9).
        /// Always independent from user accent color.
        public var cautionTextColor: Color {
            if let resolved { return resolved.isDark ? SKTokens.cautionTextDark : SKTokens.cautionTextLight }
            switch preset {
            case .braunPaper: return SKTokens.cautionTextLight
            case .braunGraphite: return SKTokens.cautionTextDark
            case .studio, .studioMono:
                return Color(nsColor: SKTokens.dynamicNSColor(
                    light: NSColor(srgbRed: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0, alpha: 1.0),
                    dark: NSColor(srgbRed: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0, alpha: 1.0)
                ))
            }
        }

        public func chartStep(_ step: Int) -> Color {
            let opacities: [Double] = [1.0, 0.72, 0.48, 0.28, 0.12]
            let idx = max(0, min(opacities.count - 1, step))
            return ink.opacity(opacities[idx])
        }
    }

    private struct PaletteMemoKey: Hashable, Sendable {
        let appearance: StudioAppearancePreferences
        let dark: Bool
        let seed: ArtworkColorSeed?
        let increaseContrast: Bool
        let reduceTransparency: Bool
        let differentiateWithoutColor: Bool
        let reduceMotion: Bool
        let hostSystemAccentFallback: StudioSRGB?
    }

    private final class PaletteMemoCache: @unchecked Sendable {
        static let shared = PaletteMemoCache()
        private let lock = NSLock()
        private var storage: [PaletteMemoKey: Palette] = [:]

        func palette(for key: PaletteMemoKey) -> Palette? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func store(_ palette: Palette, for key: PaletteMemoKey) {
            lock.lock()
            defer { lock.unlock() }
            if storage.count >= 32 {
                storage.removeAll(keepingCapacity: true)
            }
            storage[key] = palette
        }
    }

    public static func palette(appearance a: StudioAppearancePreferences, dark: Bool,
                               seed: ArtworkColorSeed? = nil, increaseContrast: Bool = false) -> Palette {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let differentiateWithoutColor = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hostAccent = StudioSRGB(ns: .controlAccentColor)
        let memoKey = PaletteMemoKey(
            appearance: a,
            dark: dark,
            seed: seed,
            increaseContrast: increaseContrast,
            reduceTransparency: reduceTransparency,
            differentiateWithoutColor: differentiateWithoutColor,
            reduceMotion: reduceMotion,
            hostSystemAccentFallback: hostAccent
        )
        if let cached = PaletteMemoCache.shared.palette(for: memoKey) {
            return cached
        }

        let scheme: ColorScheme? = a.scheme == .automatic ? nil : (a.scheme == .dark ? .dark : .light)
        let r = StudioColorResolver.resolve(
            skin: a.skin, isDark: scheme.map { $0 == .dark } ?? dark,
            accentSource: a.accentSource, scope: a.accentScope, artworkMatching: a.artworkMatching,
            artworkSeed: seed, typographyOverride: a.typographyOverride,
            coverCornerOverride: a.coverCornerOverride, chromeStyleOverride: a.chromeStyleOverride,
            zebraStyle: a.zebraStyle, ratingGlyph: a.ratingGlyph,
            accessibility: .init(increaseContrast: increaseContrast,
                                 reduceTransparency: reduceTransparency,
                                 differentiateWithoutColor: differentiateWithoutColor,
                                 reduceMotion: reduceMotion),
            hostSystemAccentFallback: hostAccent,
            customFonts: a.customFonts,
            themeOverrides: a.themeOverrides)
        let legacy: SKAccentColor
        if case .preset(let preset) = a.accentSource { legacy = preset.legacyFreeAccent } else { legacy = .system }
        let schemeFlag: Bool? = scheme.map { $0 == .dark }
        let built = Palette(cacheIdentity: .resolved(r, schemeFlag), resolved: r,
                            preset: a.skin.legacyFreeTheme, accentColor: legacy,
                            background: r.surfaces.canvas.color, surface: r.surfaces.surface.color,
                            ink: r.surfaces.text.color, secondaryInk: r.surfaces.detail.color,
                            tertiaryInk: r.surfaces.detail.color, hairline: r.surfaces.hairline.color,
                            accent: r.accent.foreground.color, preferredColorScheme: scheme)
        PaletteMemoCache.shared.store(built, for: memoKey)
        return built
    }

    // Compatibility for callers that explicitly request the legacy white-label palettes.
    public static func palette(
        for preset: SKThemePreset,
        accent: SKAccentColor? = nil,
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> Palette {
        let resolvedAccent: SKAccentColor = accent ?? SKAccentColor.defaultAccent(for: preset)

        // H2: Adaptive foreground accent tint so icons, stars, toggles, active pills, and links
        // pass WCAG AA (>= 4.5:1) on BOTH Light and Dark backgrounds across all 5 accents.
        let resolvedAccentForeground: Color = {
            if resolvedAccent == .system && preset == .studioMono {
                return Color(nsColor: studioMonoInkNS)
            }
            switch preset {
            case .braunPaper:
                return Color(nsColor: accentLightNSColor(for: resolvedAccent))
            case .braunGraphite:
                return Color(nsColor: accentDarkNSColor(for: resolvedAccent))
            case .studio, .studioMono:
                return Color(nsColor: adaptiveAccentNSColor(for: resolvedAccent))
            }
        }()

        switch preset {
        case .braunPaper:
            let ink = Color(red: 28.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0)
            return Palette(
                cacheIdentity: .legacy(.braunPaper, resolvedAccent, increaseContrast),
                preset: .braunPaper,
                accentColor: resolvedAccent,
                background: Color(red: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0), // #F6F4EE warm archival cream
                surface: Color(red: 253.0 / 255.0, green: 252.0 / 255.0, blue: 249.0 / 255.0),    // #FDFCF9 elevated ivory
                ink: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.70),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.65),
                hairline: ink.opacity(increaseContrast ? 0.30 : 0.14),
                accent: resolvedAccentForeground,
                preferredColorScheme: .light
            )
        case .braunGraphite:
            let ink = Color(red: 236.0 / 255.0, green: 238.0 / 255.0, blue: 240.0 / 255.0)
            return Palette(
                cacheIdentity: .legacy(.braunGraphite, resolvedAccent, increaseContrast),
                preset: .braunGraphite,
                accentColor: resolvedAccent,
                background: Color(red: 24.0 / 255.0, green: 25.0 / 255.0, blue: 27.0 / 255.0),    // #18191B matte graphite canvas
                surface: Color(red: 34.0 / 255.0, green: 36.0 / 255.0, blue: 39.0 / 255.0),       // #222427 elevated matte surface
                ink: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.86 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.60),
                hairline: Color.white.opacity(increaseContrast ? 0.28 : 0.13),
                accent: resolvedAccentForeground,
                preferredColorScheme: .dark
            )
        case .studio:
            return Palette(
                cacheIdentity: .legacy(.studio, resolvedAccent, increaseContrast),
                preset: .studio,
                accentColor: resolvedAccent,
                background: Color(nsColor: .windowBackgroundColor),
                surface: Color(nsColor: .controlBackgroundColor),
                ink: Color(nsColor: .labelColor),
                secondaryInk: Color(nsColor: .secondaryLabelColor),
                tertiaryInk: Color(nsColor: increaseContrast ? .secondaryLabelColor : .tertiaryLabelColor),
                hairline: Color(nsColor: .separatorColor),
                accent: resolvedAccentForeground,
                preferredColorScheme: nil
            )
        case .studioMono:
            let monoInk = Color(nsColor: studioMonoInkNS)
            return Palette(
                cacheIdentity: .legacy(.studioMono, resolvedAccent, increaseContrast),
                preset: .studioMono,
                accentColor: resolvedAccent,
                background: Color(nsColor: studioMonoBackgroundNS),
                surface: Color(nsColor: studioMonoSurfaceNS),
                ink: monoInk,
                secondaryInk: monoInk.opacity(increaseContrast ? 0.88 : 0.76),
                tertiaryInk: monoInk.opacity(increaseContrast ? 0.80 : 0.68),
                hairline: monoInk.opacity(increaseContrast ? 0.36 : 0.16),
                accent: resolvedAccentForeground,
                preferredColorScheme: nil
            )
        }
    }

    // MARK: - Typography Helpers
    public static func bodyFont(_ size: SKTextSize, weight: Font.Weight = .regular) -> Font {
        .system(size: size.bodyFontSize, weight: weight)
    }

    public static func captionFont(_ size: SKTextSize, weight: Font.Weight = .regular) -> Font {
        .system(size: size.captionFontSize, weight: weight)
    }

    public static func monoCaption(_ size: SKTextSize = .standard, weight: Font.Weight = .regular) -> Font {
        .system(size: max(10, size.captionFontSize - 1), weight: weight, design: .monospaced)
    }

    public static func reportHeroFont(compact: Bool = false) -> Font {
        .system(size: compact ? 48 : 72, weight: .light).monospacedDigit()
    }
}

// MARK: - Environment Keys for Theme & Text Size
private struct SKThemePaletteKey: EnvironmentKey {
    static let defaultValue: SKTokens.Palette = SKTokens.palette(for: .studio)
}

private struct SKTextSizeKey: EnvironmentKey {
    static let defaultValue: SKTextSize = .standard
}

private struct SKRowDensityKey: EnvironmentKey {
    static let defaultValue: SKRowDensity = .standard
}

private struct SegmentTint: ViewModifier {
    @Environment(\.skPalette) private var palette
    let color: StudioSRGB?
    func body(content: Content) -> some View { content.tint(color.map(\.deepenedForWhiteText.color) ?? palette.chosenSegmentTint) }
}

private struct WhiteTextTint: ViewModifier {
    @Environment(\.skPalette) private var palette
    let color: StudioSRGB?
    func body(content: Content) -> some View { content.tint(color.map(\.deepenedForWhiteText.color) ?? palette.buttonTint) }
}

// The windows are tinted in the ink of the page, so buttons, menus and sliders are quiet. Only what is switched on, and the one main
// action of a page, wear the accent colour.
private struct AccentTint: ViewModifier {
    @Environment(\.skPalette) private var palette
    func body(content: Content) -> some View { content.tint(palette.buttonTint ?? .accentColor) }
}

extension View {
    func accentCheckbox() -> some View { toggleStyle(.checkbox).modifier(AccentTint()) }
}

/// A switch or checkbox in the style of its surroundings. Not in menus, where the system draws the check mark.
struct AccentToggle<Label: View>: View {
    private let isOn: Binding<Bool>
    private let label: Label

    init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.isOn = isOn
        self.label = label()
    }

    var body: some View {
        Toggle(isOn: isOn) { label }.modifier(AccentTint())
    }
}

extension AccentToggle where Label == Text {
    init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }

    @_disfavoredOverload
    init(_ title: some StringProtocol, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}

/// The system draws white text on these two, so they need a deep enough colour. The window's own tint is a text
/// colour, light in dark looks, where white on it can't be read. Pages with their own ink pass that in.
extension View {
    func segmentedSwitch(_ color: StudioSRGB? = nil) -> some View { pickerStyle(.segmented).modifier(SegmentTint(color: color)) }
    /// Segments as wide as their words. Where the row has no room for them, a pop-up menu, so that no word is cut off in any language.
    func segmentsOrMenu() -> some View {
        ViewThatFits(in: .horizontal) {
            segmentedSwitch().labelsHidden().fixedSize().transformPreference(RowMenuKey.self) { $0 = nil }
            pickerStyle(.menu).labelsHidden().fixedSize()
        }
    }
    func prominentButton(_ color: StudioSRGB? = nil) -> some View { buttonStyle(.borderedProminent).modifier(WhiteTextTint(color: color)) }
}

/// The list at the left of a page with two or three panes. A split view gives it all the width it may have, which leaves too
/// little for the songs in a small window. So it may only take its share of the page.
struct ListPaneWidth: ViewModifier {
    let page: CGFloat
    let ideal: CGFloat
    let most: CGFloat
    var share: CGFloat = 0.36

    static func limit(page: CGFloat, most: CGFloat, share: CGFloat) -> CGFloat {
        page > 0 ? min(most, max(180, (page * share).rounded())) : most
    }

    func body(content: Content) -> some View {
        let limit = Self.limit(page: page, most: most, share: share)
        content.frame(minWidth: 160, idealWidth: min(ideal, limit), maxWidth: limit)
    }
}

/// A list and the songs of what is chosen in it, with a divider to drag. A split view does not get narrower than about 400
/// points, whatever its parts say, and would reach below the sidebar. So a very narrow page shows both side by side without one.
struct ListAndSongs<ListPane: View, SongsPane: View>: View {
    @ViewBuilder let list: () -> ListPane
    @ViewBuilder let songs: () -> SongsPane

    static func isNarrow(_ page: CGFloat) -> Bool { page > 0 && page < 440 }

    var body: some View {
        // Measured around the panes: a split view that is too wide would say so and never become narrow.
        GeometryReader { page in
            if Self.isNarrow(page.size.width) {
                HStack(spacing: 0) {
                    list().frame(width: 160)
                    Divider()
                    songs().frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                // Straight beside the right panel a split view reaches below it when it is as wide as the page, and then asks for less
                // width, which takes it out again: without end, until the system ends the app. Inside a scroll view it does neither.
                HSplitView {
                    list()
                    songs()
                }
                .scrollsSideways(below: 0)
            }
        }
    }
}

/// The chosen row of a list in the soft accent, also while the keyboard is elsewhere. The system's own mark is grey then.
private struct ChosenListRow: ViewModifier {
    @Environment(\.skPalette) private var palette
    let isChosen: Bool

    func body(content: Content) -> some View {
        let systemLook = palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system
        content.listRowBackground(
            isChosen && !systemLook
                ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground)
                : nil
        )
    }
}

extension View {
    func chosenListRow(_ isChosen: Bool) -> some View { modifier(ChosenListRow(isChosen: isChosen)) }
}

/// Two parts in one row, the second at its end. Without room for both, the second goes below the first. Unlike `ViewThatFits`
/// with a row and a stack, every control is built only once, so the page opens faster.
struct RowOrStack: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 6

    private func fits(_ width: CGFloat?, _ ideal: [CGSize]) -> Bool {
        guard let width else { return true }
        return rowWidth(ideal) <= width + 0.5
    }

    private func rowWidth(_ ideal: [CGSize]) -> CGFloat {
        ideal.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, ideal.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        if fits(proposal.width, ideal) {
            let row = rowWidth(ideal)
            let width = proposal.width.map { $0.isFinite ? $0 : row } ?? row
            return CGSize(width: max(row, width), height: ideal.map(\.height).max() ?? 0)
        }
        let width = proposal.width ?? 0
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        return CGSize(width: max(width, sizes.map(\.width).max() ?? 0),
                      height: sizes.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, sizes.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        if fits(bounds.width, ideal) {
            var left = bounds.minX
            for (index, view) in subviews.enumerated() {
                if index == subviews.count - 1, index > 0 {
                    view.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
                } else {
                    view.place(at: CGPoint(x: left, y: bounds.midY), anchor: .leading, proposal: .unspecified)
                    left += ideal[index].width + spacing
                }
            }
            return
        }
        var top = bounds.minY
        for view in subviews {
            let room = ProposedViewSize(width: bounds.width, height: nil)
            view.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading, proposal: room)
            top += view.sizeThatFits(room).height + lineSpacing
        }
    }
}

/// A link in the look's accent. The system's own link style is blue whatever the look.
struct TextLinkStyle: ButtonStyle {
    @Environment(\.skPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.accentText)
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == TextLinkStyle {
    static var textLink: TextLinkStyle { TextLinkStyle() }
}

public extension EnvironmentValues {
    var skPalette: SKTokens.Palette {
        get { self[SKThemePaletteKey.self] }
        set { self[SKThemePaletteKey.self] = newValue }
    }

    var skTextSize: SKTextSize {
        get { self[SKTextSizeKey.self] }
        set { self[SKTextSizeKey.self] = newValue }
    }

    var skRowDensity: SKRowDensity {
        get { self[SKRowDensityKey.self] }
        set { self[SKRowDensityKey.self] = newValue }
    }
}

// MARK: - Shared Card Modifier
public struct SKCardModifier: ViewModifier {
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    var padding: CGFloat

    public init(padding: CGFloat = SKTokens.space16) {
        self.padding = padding
    }

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
            )
    }
}

public extension View {
    func skCard(padding: CGFloat = SKTokens.space16) -> some View {
        modifier(SKCardModifier(padding: padding))
    }
}

// MARK: - Spectral Integrity Label (Opus Spec §4)
public struct SKIntegrityLabel: View {
    public let verdict: SpectralVerdict
    public let sampleRateHz: Double?
    public let cutoffHz: Double?
    public let confidence: Double?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public init(verdict: SpectralVerdict, sampleRateHz: Double? = nil, cutoffHz: Double? = nil, confidence: Double? = nil) {
        self.verdict = verdict
        self.sampleRateHz = sampleRateHz
        self.cutoffHz = cutoffHz
        self.confidence = confidence
    }

    public static func snappedStandardSourceRateKHz(fromCutoffHz cutoffHz: Double) -> String {
        let estimatedKHz = (cutoffHz * 2.0) / 1000.0
        let standards: [(Double, String)] = [(44.1, "44.1"), (48.0, "48"), (88.2, "88.2"), (96.0, "96")]
        let nearest = standards.min(by: { abs($0.0 - estimatedKHz) < abs($1.0 - estimatedKHz) }) ?? (44.1, "44.1")
        return nearest.1
    }

    public var displayText: String {
        switch verdict {
        case .unscanned:
            return "-"
        case .verifiedLossless:
            return String(localized: "LOSSLESS")
        case .verifiedHiRes:
            if let sr = sampleRateHz, sr > 48_000 {
                let khz = sr / 1000.0
                let formatted = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))k" : shownNumber("%.1fk", khz)
                return String(localized: "HI-RES \(formatted)")
            }
            return String(localized: "HI-RES")
        case .inconclusive:
            return String(localized: "CHECK")
        case .upsampled44to48, .fakeHiRes:
            return String(localized: "UPSAMPLED?")
        case .fakeLossless:
            // A guess from the missing high notes, so it is asked rather than stated.
            if let cut = cutoffHz, cut > 0 {
                return String(localized: "LOSSY?") + shownNumber(" · %.0f kHz", cut / 1000.0)
            }
            return String(localized: "LOSSY?")
        case .lossy:
            if let cut = cutoffHz, cut > 0 {
                return String(localized: "LOSSY") + shownNumber(" · %.0f kHz", cut / 1000.0)
            }
            return String(localized: "LOSSY")
        }
    }

    private var statusSymbolName: String? {
        switch verdict {
        case .verifiedHiRes: return "checkmark"
        case .inconclusive: return "questionmark.circle"
        case .upsampled44to48, .fakeHiRes: return "exclamationmark.triangle"
        case .fakeLossless: return "xmark"
        case .unscanned, .verifiedLossless, .lossy: return nil
        }
    }

    @ViewBuilder
    private func badgeContent(font: Font) -> some View {
        if let symbol = statusSymbolName {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: max(9, textSize.captionFontSize - 2), weight: .semibold))
                    .accessibilityHidden(true)
                Text(displayText)
                    .font(font)
            }
        } else {
            Text(displayText)
                .font(font)
        }
    }

    /// The check reads the file's high frequencies, so every result is an estimate and the help says so.
    public var helpText: String {
        switch verdict {
        case .unscanned:
            return String(localized: "Not checked yet.")
        case .verifiedLossless:
            return String(localized: "No sign of lossy encoding. This is an estimate, not proof.")
        case .verifiedHiRes:
            return String(localized: "Has sound above what a CD can hold. This is an estimate, not proof.")
        case .inconclusive:
            return String(localized: "The check couldn't tell. Open the spectrogram to look for yourself.")
        case .upsampled44to48, .fakeHiRes:
            let source = cutoffHz.map { $0 > 0 ? Self.snappedStandardSourceRateKHz(fromCutoffHz: $0) : "44.1" } ?? "44.1"
            return String(localized: "Possibly upsampled from \(source) kHz: there is almost no sound above that range. Quiet or old recordings can look the same.")
        case .fakeLossless:
            return String(localized: "Probably made from a lossy file such as an MP3: the high frequencies stop early.")
        case .lossy:
            return String(localized: "A format such as MP3 or AAC that drops some detail to save space.")
        }
    }

    private var confidenceSuffix: String {
        guard let conf = confidence, verdict != .unscanned else { return "" }
        if conf >= 0.85 { return String(localized: ", high confidence") }
        if conf >= 0.65 { return String(localized: ", moderate confidence") }
        return String(localized: ", low confidence")
    }

    public var accessibilitySummary: String {
        let base: String
        switch verdict {
        case .unscanned: base = String(localized: "Integrity: not scanned")
        case .verifiedLossless: base = String(localized: "Integrity: no sign of lossy encoding")
        case .verifiedHiRes:
            if let sr = sampleRateHz, sr > 48_000 {
                base = String(localized: "Integrity: hi-res, \(Int(sr / 1000.0)) kilohertz")
            } else {
                base = String(localized: "Integrity: hi-res")
            }
        case .inconclusive: base = String(localized: "Integrity: inconclusive, inspect spectrogram")
        case .upsampled44to48: base = String(localized: "Integrity: possibly upsampled from 44.1 kilohertz")
        case .fakeHiRes:
            if let cut = cutoffHz, cut > 0 {
                base = String(localized: "Integrity: possibly upsampled from \(Self.snappedStandardSourceRateKHz(fromCutoffHz: cut)) kilohertz")
            } else {
                base = String(localized: "Integrity: possibly upsampled")
            }
        case .fakeLossless:
            if let cut = cutoffHz, cut > 0 {
                base = String(localized: "Integrity: probably lossy origin, cutoff at \(Int(cut / 1000.0)) kilohertz")
            } else {
                base = String(localized: "Integrity: probably lossy origin")
            }
        case .lossy: base = String(localized: "Integrity: lossy format")
        }
        return base + confidenceSuffix
    }

    public var body: some View {
        label.help(helpText)
    }

    @ViewBuilder
    private var label: some View {
        let font = SKTokens.monoCaption(textSize, weight: verdict.isSuspect ? .semibold : .regular)
        switch verdict {
        case .unscanned:
            badgeContent(font: font)
                .foregroundStyle(palette.tertiaryInk)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        case .verifiedLossless, .lossy:
            badgeContent(font: font)
                .foregroundStyle(palette.secondaryInk)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        case .verifiedHiRes:
            badgeContent(font: font)
                .foregroundStyle(palette.ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        case .inconclusive:
            badgeContent(font: font)
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(
                    Capsule()
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased))
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        case .upsampled44to48, .fakeHiRes:
            badgeContent(font: font)
                .foregroundStyle(palette.cautionTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(SKTokens.cautionColor.opacity(0.12), in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        case .fakeLossless:
            badgeContent(font: font)
                .foregroundStyle(palette.criticalTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.criticalTextColor.opacity(0.10), in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary)
        }
    }
}

// MARK: - Appearance Sync & Themed Presentation Helpers

public extension SKTokens {
    /// Resolves an AppKit `NSAppearance` for a palette's `preferredColorScheme` (`nil` = system automatic).
    static func nsAppearance(for scheme: ColorScheme?) -> NSAppearance? {
        switch scheme {
        case .dark:
            return NSAppearance(named: .darkAqua)
        case .light:
            return NSAppearance(named: .aqua)
        case nil:
            return nil
        @unknown default:
            return nil
        }
    }

    /// Synchronizes an individual `NSWindow` with the active palette's light/dark appearance.
    @MainActor
    static func syncWindowAppearance(_ window: NSWindow?, for scheme: ColorScheme?) {
        guard let window else { return }
        let env = ProcessInfo.processInfo.environment
        if let raw = (env["SONOKEEP_APPEARANCE"] ?? env["MUSICBEE_APPEARANCE"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return
        }
        window.appearance = nsAppearance(for: scheme)
    }

    /// Synchronizes an individual `NSWindow` with a resolved `SKTokens.Palette`.
    @MainActor
    static func syncWindowAppearance(_ window: NSWindow?, for palette: SKTokens.Palette) {
        syncWindowAppearance(window, for: palette.preferredColorScheme)
    }

    /// Synchronizes `NSApp.appearance` with the active palette so auxiliary windows (Settings, Help,
    /// Mini Players, panels) stay coherent even when no primary browser window is open.
    @MainActor
    static func syncAppAppearance(for scheme: ColorScheme?) {
        let env = ProcessInfo.processInfo.environment
        if let raw = (env["SONOKEEP_APPEARANCE"] ?? env["MUSICBEE_APPEARANCE"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return
        }
        guard let app = NSApp else { return }
        app.appearance = nsAppearance(for: scheme)
    }
}

public struct SKThemedPresentationModifier: ViewModifier {
    @ObservedObject private var appState: AppState
    private let syncAppAppearance: Bool
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(appState: AppState, syncAppAppearance: Bool = false) {
        self.appState = appState
        self.syncAppAppearance = syncAppAppearance
    }

    @Environment(\.colorScheme) private var scheme
    private var resolvedPalette: SKTokens.Palette {
        SKTokens.palette(appearance: appState.studioAppearance, dark: scheme == .dark,
            seed: appState.activeArtworkSeed,
            increaseContrast: colorSchemeContrast == .increased
        )
    }

    public func body(content: Content) -> some View {
        let palette = resolvedPalette
        content
            .environmentObject(appState)
            .environment(\.skPalette, palette)
            .environment(\.skTextSize, appState.studioText)
            .environment(\.skRowDensity, appState.studioDensity)
            .environment(\.skArtworkContext, SonoKeepArtworkContext(cache: appState.artworkCache, database: appState.database))
            .environment(\.skArtworkRevision, appState.artworkCacheRevision)
            .fontDesign(palette.fontDesign)
            .tint(palette.ink)
            .preferredColorScheme(palette.preferredColorScheme)
            .onAppear {
                if syncAppAppearance {
                    SKTokens.syncAppAppearance(for: palette.preferredColorScheme)
                }
            }
            .onChange(of: palette.preferredColorScheme) { _, scheme in
                if syncAppAppearance {
                    SKTokens.syncAppAppearance(for: scheme)
                }
            }
    }
}

public extension View {
    /// Applies active SonoKeep theme palette, text size, row density, white-safe button tint,
    /// and preferred color scheme to any sheet, popover, or auxiliary window.
    func skThemedPresentation(appState: AppState, syncAppAppearance: Bool = false) -> some View {
        modifier(SKThemedPresentationModifier(appState: appState, syncAppAppearance: syncAppAppearance))
    }
}

extension StudioSRGB {
    var ns: NSColor { NSColor(srgbRed: redComponent, green: greenComponent, blue: blueComponent, alpha: 1) }
    var color: Color { Color(nsColor: ns) }
    init?(ns: NSColor) {
        guard let rgb = ns.usingColorSpace(.sRGB) else { return nil }
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }
}

struct StudioPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ButtonBody(configuration: configuration)
    }

    private struct ButtonBody: View {
        @Environment(\.skPalette) private var palette
        @Environment(\.isEnabled) private var enabled
        let configuration: Configuration

        var body: some View {
            configuration.label.fontWeight(.medium).padding(.horizontal, 12).padding(.vertical, 5)
                .foregroundStyle(enabled ? palette.onFill : palette.secondaryInk)
                .background(enabled ? palette.buttonFillColor : palette.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(enabled && palette.resolved?.accent.fillNeedsKeyline == true ? palette.selectionBorder : .clear))
                .opacity(configuration.isPressed ? 0.78 : 1)
        }
    }
}

/// Thread-safe cache of installed macOS font families, fixed-pitch capabilities, and resolved NSFont faces (M9).
public final class StudioFontCache: @unchecked Sendable {
    public static let shared = StudioFontCache()

    private struct Key: Hashable {
        let family: String
        let weight: StudioFontWeightChoice
        let sizeTenths: Int
        let designRaw: String
        let requireFixedPitch: Bool
    }

    private let lock = NSLock()
    private var fontCache: [Key: NSFont] = [:]
    private var cachedFamilies: Set<String>?
    private var fixedPitchCache: [String: Bool] = [:]

    private init() {}

    private func availableFamiliesLocked() -> Set<String> {
        if let cachedFamilies {
            return cachedFamilies
        }
        let allSet = Set(NSFontManager.shared.availableFontFamilies)
        cachedFamilies = allSet
        return allSet
    }

    public func isFamilyAvailable(_ family: String) -> Bool {
        guard !family.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return availableFamiliesLocked().contains(family)
    }

    public func isFixedPitchFamily(_ family: String) -> Bool {
        guard !family.isEmpty else { return false }
        lock.lock()
        let available = availableFamiliesLocked().contains(family)
        if !available {
            lock.unlock()
            return false
        }
        if let cached = fixedPitchCache[family] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let isFixed: Bool = {
            guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 13) else {
                return false
            }
            return font.isFixedPitch || NSFontManager.shared.traits(of: font).contains(.fixedPitchFontMask)
        }()

        lock.lock()
        fixedPitchCache[family] = isFixed
        lock.unlock()
        return isFixed
    }

    public func resolveNSFont(
        familyName: String?,
        weight: StudioFontWeightChoice,
        size: CGFloat,
        fallbackDesign: NSFontDescriptor.SystemDesign,
        requireFixedPitch: Bool
    ) -> NSFont {
        let normalizedFamily = (familyName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Key(
            family: normalizedFamily,
            weight: weight,
            sizeTenths: Int((size * 10).rounded()),
            designRaw: fallbackDesign.rawValue,
            requireFixedPitch: requireFixedPitch
        )
        lock.lock()
        if let cached = fontCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: NSFont
        let familyPermitted: Bool = {
            guard !normalizedFamily.isEmpty, isFamilyAvailable(normalizedFamily) else { return false }
            if requireFixedPitch {
                return isFixedPitchFamily(normalizedFamily)
            }
            return true
        }()

        if familyPermitted {
            let traits: NSFontTraitMask = (weight == .bold || weight == .semibold) ? .boldFontMask : []
            let weightInt: Int = {
                switch weight {
                case .regular: return 5
                case .medium: return 6
                case .semibold: return 8
                case .bold: return 9
                }
            }()
            if let matched = NSFontManager.shared.font(withFamily: normalizedFamily, traits: traits, weight: weightInt, size: size) {
                resolved = matched
            } else {
                resolved = Self.systemFallback(size: size, weight: weight, design: fallbackDesign)
            }
        } else {
            resolved = Self.systemFallback(size: size, weight: weight, design: fallbackDesign)
        }

        lock.lock()
        if fontCache.count > 256 {
            fontCache.removeAll(keepingCapacity: true)
        }
        fontCache[key] = resolved
        lock.unlock()
        return resolved
    }

    private static func systemFallback(
        size: CGFloat,
        weight: StudioFontWeightChoice,
        design: NSFontDescriptor.SystemDesign
    ) -> NSFont {
        let nsWeight: NSFont.Weight = {
            switch weight {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }()
        let base = NSFont.systemFont(ofSize: size, weight: nsWeight)
        if let desc = base.fontDescriptor.withDesign(design), let designed = NSFont(descriptor: desc, size: size) {
            return designed
        }
        return base
    }
}

// MARK: - Responsive High-Contrast Studio Switch Style

/// Zero-lag, high-contrast SwiftUI toggle switch replacing macOS Tahoe's sluggish AppKit `NSSwitch`.
/// Responds on the very first frame with a crisp 100 ms slide (instant when Reduce Motion is on)
/// and guaranteed contrast across every Studio skin, Light/Dark appearance, and Increase Contrast.
public struct SKSwitchToggleStyle: ToggleStyle {
    private let showsLabel: Bool

    /// Pass `showsLabel: false` wherever the row already shows the text and the toggle uses `.labelsHidden()`.
    /// SwiftUI doesn't promise to hide a label that a custom style draws. VoiceOver reads the label either way.
    public init(showsLabel: Bool = true) {
        self.showsLabel = showsLabel
    }

    public func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration, showsLabel: showsLabel)
    }

    private struct SwitchBody: View {
        @Environment(\.skPalette) private var palette
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        @State private var isHovering: Bool = false
        /// The value just clicked, shown until the setting itself reports back.
        @State private var pendingValue: Bool? = nil
        @State private var writeTask: Task<Void, Never>? = nil
        let configuration: Configuration
        let showsLabel: Bool

        private var isOn: Bool { pendingValue ?? configuration.isOn }

        private func flip() {
            let next = !isOn
            let setting = configuration.$isOn
            pendingValue = next
            writeTask?.cancel()
            writeTask = Task { @MainActor in
                // Changing a setting can re-render the whole app, so let the knob's own frame draw first.
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard !Task.isCancelled else { return }
                setting.wrappedValue = next
                if setting.wrappedValue != next {
                    // Some settings finish in the background. One that never changes was refused, so go back.
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                }
                pendingValue = nil
            }
        }

        var body: some View {
            let isOn = self.isOn
            let isHighContrast = (contrast == .increased)
            let dims: (width: CGFloat, height: CGFloat, thumb: CGFloat, pad: CGFloat) = {
                switch controlSize {
                case .mini: return (26, 15, 11, 2)
                case .small: return (32, 18, 14, 2)
                default: return (36, 20, 16, 2)
                }
            }()
            let trackFill: Color = {
                if !isEnabled {
                    return palette.ink.opacity(0.14)
                }
                if isOn {
                    return palette.buttonFillColor
                }
                return colorScheme == .dark
                    ? Color.white.opacity(isHighContrast ? 0.24 : (isHovering ? 0.22 : 0.16))
                    : Color.black.opacity(isHighContrast ? 0.24 : (isHovering ? 0.20 : 0.14))
            }()
            let trackStroke: Color = {
                if !isEnabled {
                    return palette.ink.opacity(0.28)
                }
                if isOn {
                    return isHighContrast ? palette.onFill.opacity(0.85) : palette.buttonFillColor.opacity(0.95)
                }
                return colorScheme == .dark
                    ? Color.white.opacity(isHighContrast ? 0.80 : (isHovering ? 0.50 : 0.34))
                    : Color.black.opacity(isHighContrast ? 0.74 : (isHovering ? 0.44 : 0.28))
            }()
            let thumbFill: Color = (isOn && isEnabled) ? palette.onFill : Color.white
            let thumbStroke: Color = (isOn && isEnabled)
                ? Color.black.opacity(0.18)
                : Color.black.opacity(colorScheme == .dark ? 0.38 : 0.28)
            let knobTravel = dims.width - dims.thumb - dims.pad * 2

            Button {
                flip()
            } label: {
                HStack(spacing: 8) {
                    if showsLabel { configuration.label }
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(trackFill)
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(trackStroke, lineWidth: isHighContrast ? 1.5 : 0.85)
                            )
                            .frame(width: dims.width, height: dims.height)

                        Circle()
                            .fill(thumbFill)
                            .overlay(
                                Circle()
                                    .strokeBorder(thumbStroke, lineWidth: 0.5)
                            )
                            .shadow(color: Color.black.opacity(isEnabled ? 0.22 : 0.0), radius: 1, x: 0, y: 0.5)
                            .frame(width: dims.thumb, height: dims.thumb)
                            .offset(x: isOn ? (dims.pad + knobTravel) : dims.pad)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isOn)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovering = hovering
            }
            .onChange(of: configuration.isOn) { _, _ in
                pendingValue = nil
            }
            // VoiceOver meets a system switch, so it says the label, "switch" and on or off in the user's language.
            .accessibilityRepresentation {
                Toggle(isOn: Binding(get: { self.isOn }, set: { _ in flip() })) {
                    configuration.label
                }
                .toggleStyle(.switch)
            }
        }
    }
}
