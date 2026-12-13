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
    public let studio: ResolvedStudioPalette
    public let look: StudioAppearancePreferences
    public let freeTheme: SKThemePreset
    public let supporterTheme: SupporterThemePreset?
    public let freeAccent: SKAccentColor
    public let supporterAccent: SupporterAccentColor?
    public let effectiveNowPlayingStyle: NowPlayingStyle
    public let effectiveAppIcon: AlternateAppIcon
    public let increaseContrast: Bool

    public let accentTint: Color?
    public let buttonTint: Color?
    /// Concrete foreground accent color for icons, selection states, and active controls.
    public let accentColor: Color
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

    public var usesCustomSurface: Bool { true }
    public var activeAccentDisplayName: String { look.accentSource.displayName }
    public var activeThemeDisplayName: String { look.skin.shortName }
    public var onFill: Color { studio.accent.onFill.color }
    public var playerAccent: Color { studio.playerAccent.foreground.color }
    public var radius: CGFloat { studio.coverCorner.radiusPoints }
    var design: Font.Design {
        switch studio.typography {
        case .system: .default
        case .editorialSerif: .serif
        case .technicalMono: .monospaced
        case .rounded: .rounded
        }
    }
}

extension StudioSRGB {
    var color: Color { Color(.sRGB, red: redComponent, green: greenComponent, blue: blueComponent) }
}

// MARK: - Central Mobile Design Tokens

/// Native iOS 17.0+ / iPadOS 17.0+ design tokens shared across SonoKeep for iPhone and iPad
/// (with progressive iOS 18 and iOS 26 enhancements where available).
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

    private static func legacyColor(_ source: StudioAccentSource, fill: Bool) -> Color {
        Color(uiColor: UIColor { traits in
            let roles = StudioColorResolver.resolve(skin: .studio, isDark: traits.userInterfaceStyle == .dark, accentSource: source).accent
            let rgb = fill ? roles.fill : roles.foreground
            return UIColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: 1)
        })
    }

    public static func accentColor(for accent: SKAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: accent), fill: false)
    }
    public static func accentButtonFill(for accent: SKAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: accent), fill: true)
    }
    public static func swatchColor(for accent: SKAccentColor) -> Color { accentButtonFill(for: accent) }
    public static func accentColor(for accent: SupporterAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: .system, supporterAccent: accent), fill: false)
    }
    public static func accentButtonFill(for accent: SupporterAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: .system, supporterAccent: accent), fill: true)
    }
    public static func swatchColor(for accent: SupporterAccentColor) -> Color { accentButtonFill(for: accent) }

    public static func themeDisplayName(for theme: SKThemePreset) -> String {
        StudioSkinID.migrated(freeTheme: theme).skin.shortName
    }

    static func resolve(_ look: StudioAppearancePreferences, dark: Bool, seed: ArtworkColorSeed? = nil,
                        flags: StudioAccessibilityFlags = .standard) -> ResolvedStudioPalette {
        StudioColorResolver.resolve(skin: look.skin, isDark: dark, accentSource: look.accentSource,
            scope: look.accentScope, artworkMatching: look.artworkMatching, artworkSeed: seed,
            typographyOverride: look.typographyOverride, coverCornerOverride: look.coverCornerOverride,
            chromeStyleOverride: look.chromeStyleOverride, zebraStyle: look.zebraStyle, ratingGlyph: look.ratingGlyph,
            accessibility: flags)
    }

    public static func palette(cosmetics: CosmeticPreferences = CosmeticPreferences(),
                               entitlement: SupporterEntitlement = .free,
                               increaseContrast: Bool = false) -> MobileThemePalette {
        let legacy = MobileStudioSettings.migrated(cosmetics)
        return palette(cosmetics, entitlement, settings: entitlement.isSupporter ? legacy : legacy.free,
                       dark: UITraitCollection.current.userInterfaceStyle == .dark,
                       seed: nil, flags: .init(increaseContrast: increaseContrast))
    }

    static func palette(_ cosmetics: CosmeticPreferences, _ entitlement: SupporterEntitlement,
                        settings: MobileStudioSettings, dark: Bool, seed: ArtworkColorSeed?,
                        flags: StudioAccessibilityFlags) -> MobileThemePalette {
        let look = settings.look
        let scheme: ColorScheme? = look.scheme == .automatic ? nil : look.scheme == .dark ? .dark : .light
        let resolved = resolve(look, dark: scheme.map { $0 == .dark } ?? dark, seed: seed, flags: flags)
        let surfaces = resolved.surfaces
        let roles = resolved.accent
        return MobileThemePalette(
            studio: resolved, look: look, freeTheme: cosmetics.freeTheme,
            supporterTheme: cosmetics.activeSupporterTheme(entitlement: entitlement),
            freeAccent: cosmetics.freeAccent, supporterAccent: cosmetics.activeSupporterAccent(entitlement: entitlement),
            effectiveNowPlayingStyle: settings.listening.mobileStage.legacyStyle,
            effectiveAppIcon: cosmetics.effectiveAppIcon(entitlement: entitlement),
            increaseContrast: flags.increaseContrast, accentTint: roles.foreground.color, buttonTint: roles.fill.color,
            accentColor: roles.foreground.color, accentButtonFill: roles.fill.color, accentSoftFill: roles.softWash.color,
            selectionBackground: surfaces.selection.color, selectionBorder: roles.ring.color, preferredColorScheme: scheme,
            canvasBackground: surfaces.canvas.color, groupedBackground: surfaces.canvas.color, surfaceBackground: surfaces.surface.color,
            primaryInk: surfaces.text.color, secondaryInk: surfaces.detail.color, tertiaryInk: surfaces.detail.color,
            separator: surfaces.hairline.color, criticalColor: criticalColor, cautionColor: cautionColor)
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
            .listItemTint(.fixed(palette.onFill))
            .foregroundStyle(palette.onFill)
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

    @Environment(\.mobileStudio) private var studio
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    public init(cosmetics: CosmeticPreferences, entitlement: SupporterEntitlement) {
        self.cosmetics = cosmetics
        self.entitlement = entitlement
    }

    public func body(content: Content) -> some View {
        let flags = StudioAccessibilityFlags(increaseContrast: contrast == .increased, reduceTransparency: reduceTransparency,
                                             differentiateWithoutColor: differentiate, reduceMotion: reduceMotion)
        let legacy = MobileStudioSettings.migrated(cosmetics)
        let settings = studio.playback == nil ? (entitlement.isSupporter ? legacy : legacy.free) : studio.value
        let resolved = MobileDesignTokens.palette(cosmetics, entitlement, settings: settings,
                                                  dark: scheme == .dark, seed: studio.seed, flags: flags)
        content
            .fontDesign(resolved.design)
            .toolbarBackground(resolved.studio.chromeHeaderBackground.color, for: .navigationBar)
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
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius == 0 ? 0 : palette.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius == 0 ? 0 : palette.radius, style: .continuous)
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
