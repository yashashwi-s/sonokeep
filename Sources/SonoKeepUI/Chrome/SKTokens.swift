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

    // MARK: - Curated Accent Colors (WCAG AA >= 4.5:1 Verified, 100% Free)

    /// White-text-safe solid button / swatch fill (>= 5.12:1 with white text, >= 4.53:1 on light surfaces).
    public static func accentFillNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.controlAccentColor
        case .vermilion:
            return NSColor(srgbRed: 194.0 / 255.0, green: 67.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0) // #C2430E (5.12:1 white-on-fill, 4.53:1 on #F3F1EC)
        case .slateBlue:
            return NSColor(srgbRed: 51.0 / 255.0, green: 92.0 / 255.0, blue: 142.0 / 255.0, alpha: 1.0) // #335C8E (6.86:1 white-on-fill, 6.08:1 on #F3F1EC)
        case .forest:
            return NSColor(srgbRed: 40.0 / 255.0, green: 97.0 / 255.0, blue: 71.0 / 255.0, alpha: 1.0) // #286147 (7.26:1 white-on-fill, 6.44:1 on #F3F1EC)
        case .graphite:
            return NSColor(srgbRed: 75.0 / 255.0, green: 75.0 / 255.0, blue: 73.0 / 255.0, alpha: 1.0) // #4B4B49 (8.74:1 white-on-fill, 7.75:1 on #F3F1EC)
        }
    }

    public static func accentFillColor(for accent: SKAccentColor) -> Color {
        accent == .system ? Color.accentColor : Color(nsColor: accentFillNSColor(for: accent))
    }

    /// Prominent button fill color (always >= 5.12:1 with white foreground text in both Light & Dark appearances).
    public static func buttonFillColor(for accent: SKAccentColor) -> Color {
        accentFillColor(for: accent)
    }

    /// Light-appearance foreground accent (icons, toggles, stars, links, active highlights) — all >= 4.53:1 on #FAF9F6 / #F3F1EC / #FFFFFF.
    public static func accentLightNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.linkColor // >= 4.66:1 on #F3F1EC, 5.00:1 on #FAF9F6, 5.26:1 on #FFFFFF
        case .vermilion, .slateBlue, .forest, .graphite:
            return accentFillNSColor(for: accent)
        }
    }

    /// Dark-appearance foreground accent (icons, toggles, stars, links, active highlights) — all >= 4.53:1 on #1B1B1A / #242422 / #1E1E1E / #323232.
    public static func accentDarkNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.linkColor // >= 4.53:1 on #323232, 5.50:1 on #242422, 5.89:1 on #1E1E1E, 6.09:1 on #1B1B1A
        case .vermilion:
            return NSColor(srgbRed: 245.0 / 255.0, green: 122.0 / 255.0, blue: 66.0 / 255.0, alpha: 1.0) // #F57A42 (4.73:1 on #323232, 5.74:1 on #242422, 6.15:1 on #1E1E1E, 6.36:1 on #1B1B1A)
        case .slateBlue:
            return NSColor(srgbRed: 121.0 / 255.0, green: 168.0 / 255.0, blue: 220.0 / 255.0, alpha: 1.0) // #79A8DC (5.16:1 on #323232, 6.26:1 on #242422, 6.71:1 on #1E1E1E, 6.93:1 on #1B1B1A)
        case .forest:
            return NSColor(srgbRed: 107.0 / 255.0, green: 184.0 / 255.0, blue: 148.0 / 255.0, alpha: 1.0) // #6BB894 (5.44:1 on #323232, 6.60:1 on #242422, 7.07:1 on #1E1E1E, 7.31:1 on #1B1B1A)
        case .graphite:
            return NSColor(srgbRed: 184.0 / 255.0, green: 182.0 / 255.0, blue: 176.0 / 255.0, alpha: 1.0) // #B8B6B0 (6.32:1 on #323232, 7.67:1 on #242422, 8.22:1 on #1E1E1E, 8.50:1 on #1B1B1A)
        }
    }

    /// Adaptive Light/Dark foreground accent NSColor for Studio & Studio Mono themes (H2).
    public static func adaptiveAccentNSColor(for accent: SKAccentColor) -> NSColor {
        if accent == .system {
            return NSColor.linkColor
        }
        let light = accentLightNSColor(for: accent)
        let dark = accentDarkNSColor(for: accent)
        return NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .darkAqua, .aqua,
                .vibrantDark, .vibrantLight,
                .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua
            ])
            switch match {
            case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua:
                return dark
            default:
                return light
            }
        }
    }

    public static func accentTextLightNSColor(for accent: SKAccentColor) -> NSColor {
        switch accent {
        case .system:
            return NSColor.linkColor
        case .vermilion:
            return NSColor(srgbRed: 184.0 / 255.0, green: 67.0 / 255.0, blue: 15.0 / 255.0, alpha: 1.0) // #B8430F (4.84:1 on Paper, 5.46:1 on White)
        case .slateBlue:
            return NSColor(srgbRed: 43.0 / 255.0, green: 81.0 / 255.0, blue: 128.0 / 255.0, alpha: 1.0) // #2B5180 (7.18:1 on Paper, 8.10:1 on White)
        case .forest:
            return NSColor(srgbRed: 34.0 / 255.0, green: 84.0 / 255.0, blue: 61.0 / 255.0, alpha: 1.0) // #22543D (7.74:1 on Paper, 8.74:1 on White)
        case .graphite:
            return NSColor(srgbRed: 69.0 / 255.0, green: 69.0 / 255.0, blue: 67.0 / 255.0, alpha: 1.0) // #454543 (8.51:1 on Paper, 9.61:1 on White)
        }
    }

    public static func accentTextDarkNSColor(for accent: SKAccentColor) -> NSColor {
        accentDarkNSColor(for: accent)
    }

    public static func adaptiveAccentTextNSColor(for accent: SKAccentColor) -> NSColor {
        if accent == .system {
            return NSColor.linkColor
        }
        let light = accentTextLightNSColor(for: accent)
        let dark = accentTextDarkNSColor(for: accent)
        return NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .darkAqua, .aqua,
                .vibrantDark, .vibrantLight,
                .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua
            ])
            switch match {
            case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua:
                return dark
            default:
                return light
            }
        }
    }

    // MARK: - Theme Palette
    public struct Palette: Sendable {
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

        /// Prominent button fill color with guaranteed >= 5.12:1 white-text contrast in both Light & Dark appearances.
        public var buttonFillColor: Color {
            SKTokens.buttonFillColor(for: accentColor)
        }

        /// WCAG AA button fill tint for `.borderedProminent` buttons and window `.tint(...)` (C1 / H2).
        /// Uses the white-text-safe fill (`buttonFillColor`, >= 5.12:1 with white text) when a curated accent is chosen,
        /// and `nil` when using `.system` so macOS system accent renders legible prominent buttons.
        public var buttonTint: Color? {
            switch accentColor {
            case .system:
                return nil
            case .vermilion, .slateBlue, .forest, .graphite:
                return buttonFillColor
            }
        }

        /// WCAG AA accent text ink for small labels on light vs dark surfaces (P1-5 / P1-B / v1.1).
        public var accentText: Color {
            if accentColor == .system {
                return preset == .studioMono ? Color(nsColor: .labelColor) : Color(nsColor: .linkColor)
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

        /// WCAG AA critical red ink resolved explicitly for Braun Paper/Graphite and adaptively for Studio themes (C5).
        /// Always independent from user accent color.
        public var criticalTextColor: Color {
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
            switch preset {
            case .braunPaper: return SKTokens.cautionTextLight
            case .braunGraphite: return SKTokens.cautionTextDark
            case .studio, .studioMono:
                return Color(nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(red: 229.0 / 255.0, green: 174.0 / 255.0, blue: 50.0 / 255.0, alpha: 1.0)
                        : NSColor(red: 138.0 / 255.0, green: 90.0 / 255.0, blue: 0.0 / 255.0, alpha: 1.0)
                })
            }
        }

        public func chartStep(_ step: Int) -> Color {
            let opacities: [Double] = [1.0, 0.72, 0.48, 0.28, 0.12]
            let idx = max(0, min(opacities.count - 1, step))
            return ink.opacity(opacities[idx])
        }
    }

    public static func palette(
        for preset: SKThemePreset,
        accent: SKAccentColor? = nil,
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> Palette {
        let resolvedAccent: SKAccentColor
        if let explicitAccent = accent {
            resolvedAccent = explicitAccent
        } else {
            switch preset {
            case .braunPaper, .braunGraphite:
                resolvedAccent = .vermilion
            case .studio, .studioMono:
                resolvedAccent = .system
            }
        }

        // H2: Adaptive foreground accent tint so icons, stars, toggles, active pills, and links
        // pass WCAG AA (>= 4.5:1) on BOTH Light and Dark backgrounds across all 5 accents.
        let resolvedAccentForeground: Color = {
            if resolvedAccent == .system && preset == .studioMono {
                return Color(nsColor: .labelColor)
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
            let ink = Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 26.0 / 255.0)
            return Palette(
                preset: .braunPaper,
                accentColor: resolvedAccent,
                background: Color(red: 243.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0),
                surface: Color(red: 249.0 / 255.0, green: 248.0 / 255.0, blue: 244.0 / 255.0),
                ink: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.74 : 0.64),
                hairline: ink.opacity(increaseContrast ? 0.34 : 0.18),
                accent: resolvedAccentForeground,
                preferredColorScheme: .light
            )
        case .braunGraphite:
            let ink = Color(red: 237.0 / 255.0, green: 235.0 / 255.0, blue: 230.0 / 255.0)
            return Palette(
                preset: .braunGraphite,
                accentColor: resolvedAccent,
                background: Color(red: 27.0 / 255.0, green: 27.0 / 255.0, blue: 26.0 / 255.0),
                surface: Color(red: 36.0 / 255.0, green: 36.0 / 255.0, blue: 34.0 / 255.0),
                ink: ink,
                secondaryInk: ink.opacity(increaseContrast ? 0.84 : 0.72),
                tertiaryInk: ink.opacity(increaseContrast ? 0.72 : 0.60),
                hairline: ink.opacity(increaseContrast ? 0.34 : 0.18),
                accent: resolvedAccentForeground,
                preferredColorScheme: .dark
            )
        case .studio:
            return Palette(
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
            return Palette(
                preset: .studioMono,
                accentColor: resolvedAccent,
                background: Color(nsColor: .windowBackgroundColor),
                surface: Color(nsColor: .controlBackgroundColor),
                ink: Color(nsColor: .labelColor),
                secondaryInk: Color(nsColor: .labelColor).opacity(increaseContrast ? 0.88 : 0.78),
                tertiaryInk: Color(nsColor: .labelColor).opacity(increaseContrast ? 0.80 : 0.68),
                hairline: Color(nsColor: .labelColor).opacity(increaseContrast ? 0.40 : 0.24),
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
                    .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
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
            return "LOSSLESS"
        case .verifiedHiRes:
            if let sr = sampleRateHz, sr > 48_000 {
                let khz = sr / 1000.0
                let formatted = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))k" : String(format: "%.1fk", khz)
                return "HI-RES ✓ \(formatted)"
            }
            return "HI-RES ✓"
        case .inconclusive:
            return "? CHECK"
        case .upsampled44to48:
            return "⚠ UPSAMPLED 44.1"
        case .fakeHiRes:
            if let cut = cutoffHz, cut > 0 {
                return "⚠ UPSAMPLED \(Self.snappedStandardSourceRateKHz(fromCutoffHz: cut))"
            }
            return "⚠ UPSAMPLED 44.1"
        case .fakeLossless:
            if let cut = cutoffHz, cut > 0 {
                return String(format: "✕ LOSSY · %.0f kHz", cut / 1000.0)
            }
            return "✕ LOSSY"
        case .lossy:
            if let cut = cutoffHz, cut > 0 {
                return String(format: "LOSSY · %.0f kHz", cut / 1000.0)
            }
            return "LOSSY"
        }
    }

    private var confidenceSuffix: String {
        guard let conf = confidence, verdict != .unscanned else { return "" }
        if conf >= 0.85 { return ", high confidence" }
        if conf >= 0.65 { return ", moderate confidence" }
        return ", low confidence"
    }

    public var accessibilitySummary: String {
        let base: String
        switch verdict {
        case .unscanned: base = "Integrity: not scanned"
        case .verifiedLossless: base = "Integrity: verified lossless"
        case .verifiedHiRes:
            if let sr = sampleRateHz, sr > 48_000 {
                base = "Integrity: verified hi-res, \(Int(sr / 1000.0)) kilohertz"
            } else {
                base = "Integrity: verified hi-res"
            }
        case .inconclusive: base = "Integrity: inconclusive, inspect spectrogram"
        case .upsampled44to48: base = "Integrity: upsampled from 44.1 kilohertz"
        case .fakeHiRes:
            if let cut = cutoffHz, cut > 0 {
                base = "Integrity: upsampled from \(Self.snappedStandardSourceRateKHz(fromCutoffHz: cut)) kilohertz"
            } else {
                base = "Integrity: upsampled source"
            }
        case .fakeLossless:
            if let cut = cutoffHz, cut > 0 {
                base = "Integrity: lossy origin, cutoff at \(Int(cut / 1000.0)) kilohertz"
            } else {
                base = "Integrity: lossy origin disguised as lossless"
            }
        case .lossy: base = "Integrity: lossy format"
        }
        return base + confidenceSuffix
    }

    public var body: some View {
        let font = SKTokens.monoCaption(textSize, weight: verdict.isSuspect ? .semibold : .regular)
        switch verdict {
        case .unscanned:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.tertiaryInk)
                .accessibilityLabel(accessibilitySummary)
        case .verifiedLossless, .lossy:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.secondaryInk)
                .accessibilityLabel(accessibilitySummary)
        case .verifiedHiRes:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.ink)
                .accessibilityLabel(accessibilitySummary)
        case .inconclusive:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(
                    Capsule()
                        .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )
                .accessibilityLabel(accessibilitySummary)
        case .upsampled44to48, .fakeHiRes:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.cautionTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(SKTokens.cautionColor.opacity(0.12), in: Capsule())
                .accessibilityLabel(accessibilitySummary)
        case .fakeLossless:
            Text(displayText)
                .font(font)
                .foregroundStyle(palette.criticalTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.criticalTextColor.opacity(0.10), in: Capsule())
                .accessibilityLabel(accessibilitySummary)
        }
    }
}
