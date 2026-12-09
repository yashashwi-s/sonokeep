import SwiftUI
import UIKit
import SonoKeepCore

/// Native grouped Appearance settings screen for iPhone and iPad.
/// All 5 Mac accents and 4 base themes are permanently free.
/// Optional Supporter cosmetics are cleanly labeled; tapping a locked item opens the optional
/// Supporter sheet without any promotional banners or nagging.
public struct MobileAppearanceSettingsView: View {
    @Binding public var cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let onOpenSupporter: () -> Void
    public let onSelectAppIcon: ((AlternateAppIcon) -> Void)?

    @State private var appIconErrorMessage: String?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        cosmetics: Binding<CosmeticPreferences>,
        entitlement: SupporterEntitlement = .free,
        onOpenSupporter: @escaping () -> Void = {},
        onSelectAppIcon: ((AlternateAppIcon) -> Void)? = nil
    ) {
        self._cosmetics = cosmetics
        self.entitlement = entitlement
        self.onOpenSupporter = onOpenSupporter
        self.onSelectAppIcon = onSelectAppIcon
    }

    public var body: some View {
        Form {
            freeAccentsSection
            supporterAccentsSection
            freeThemesSection
            supporterThemesSection
            nowPlayingStyleSection
            appIconSection
        }
        .formStyle(.grouped)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Free Mac-Matched Accents (All 5 Free)

    private var freeAccentsSection: some View {
        Section {
            ForEach(CosmeticPreferences.freeAccents) { accent in
                let isSelected = cosmetics.activeSupporterAccent(entitlement: entitlement) == nil
                    && cosmetics.freeAccent == accent

                Button {
                    cosmetics.supporterAccent = nil
                    cosmetics.freeAccent = accent
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        accentSwatch(
                            color: MobileDesignTokens.swatchColor(for: accent),
                            isSystem: accent == .system
                        )

                        Text(accent.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(accent.displayName) accent")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Accent Color")
        } footer: {
            Text("All five Mac accent colors are free. Album artwork supplies color in Now Playing and album screens.")
        }
    }

    // MARK: - Supporter Accents (Cosmetic Only)

    private var supporterAccentsSection: some View {
        Section {
            ForEach(SupporterAccentColor.allCases) { accent in
                let isUnlocked = entitlement.isSupporter
                let isSelected = isUnlocked && cosmetics.supporterAccent == accent

                Button {
                    if isUnlocked {
                        cosmetics.supporterAccent = accent
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        onOpenSupporter()
                    }
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        accentSwatch(
                            color: MobileDesignTokens.accentButtonFill(for: accent),
                            isSystem: false
                        )

                        Text(accent.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(accent.displayName) Supporter accent")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Opens optional Supporter details.")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Supporter Accents")
        }
    }

    // MARK: - Free Themes

    private var freeThemesSection: some View {
        Section {
            ForEach(SKThemePreset.allCases) { theme in
                let isSelected = cosmetics.activeSupporterTheme(entitlement: entitlement) == nil
                    && cosmetics.freeTheme == theme

                Button {
                    cosmetics.supporterTheme = nil
                    cosmetics.freeTheme = theme
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(themeSummary(for: theme))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(theme.displayName) theme")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Theme")
        }
    }

    // MARK: - Supporter Themes

    private var supporterThemesSection: some View {
        Section {
            ForEach(SupporterThemePreset.allCases) { theme in
                let isUnlocked = entitlement.isSupporter
                let isSelected = isUnlocked && cosmetics.supporterTheme == theme

                Button {
                    if isUnlocked {
                        cosmetics.supporterTheme = theme
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        onOpenSupporter()
                    }
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Text(theme.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(theme.displayName) Supporter theme")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Opens optional Supporter details.")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Supporter Themes")
        }
    }

    // MARK: - Now Playing Styles

    private var nowPlayingStyleSection: some View {
        Section {
            ForEach(NowPlayingStyle.allCases) { style in
                let isUnlocked = !style.isSupporterOnly || entitlement.isSupporter
                let isSelected = cosmetics.effectiveNowPlayingStyle(entitlement: entitlement) == style

                Button {
                    if isUnlocked {
                        cosmetics.nowPlayingStyle = style
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        onOpenSupporter()
                    }
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(nowPlayingStyleSummary(for: style))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer()

                        if style.isSupporterOnly {
                            supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(style.displayName) Now Playing style")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Supporter"))
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Now Playing Style")
        }
    }

    // MARK: - App Icon

    private var appIconSection: some View {
        Section {
            ForEach(AlternateAppIcon.allCases) { icon in
                let isUnlocked = !icon.isSupporterOnly || entitlement.isSupporter
                let isSelected = cosmetics.effectiveAppIcon(entitlement: entitlement) == icon

                Button {
                    if isUnlocked {
                        applyAppIcon(icon)
                    } else {
                        onOpenSupporter()
                    }
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Image(systemName: appIconSymbol(for: icon))
                            .font(.body)
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 28, height: 28)
                            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: MobileDesignTokens.artworkCompactRadius, style: .continuous))
                            .accessibilityHidden(true)

                        Text(icon.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        if icon.isSupporterOnly {
                            supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(icon.displayName) app icon")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Supporter"))
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }

            if let appIconErrorMessage {
                Text(appIconErrorMessage)
                    .font(.caption)
                    .foregroundStyle(palette.criticalColor)
            }
        } header: {
            Text("App Icon")
        } footer: {
            Text("Optional Supporter unlocks extra visual cosmetics only. Playback, equalizer, and Mac sync are free forever.")
        }
    }

    // MARK: - Helpers

    private func accentSwatch(color: Color, isSystem: Bool) -> some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: 22, height: 22)
                .overlay(
                    Circle()
                        .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                )
            if isSystem {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.caption2)
                    .foregroundStyle(.white)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func supporterAccessory(isUnlocked: Bool, isSelected: Bool) -> some View {
        if isUnlocked {
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.accentColor)
                    .accessibilityHidden(true)
            }
        } else {
            HStack(spacing: MobileDesignTokens.space4) {
                Text("Supporter")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                Image(systemName: "lock")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryInk)
            }
            .accessibilityHidden(true)
        }
    }

    private func applyAppIcon(_ icon: AlternateAppIcon) {
        appIconErrorMessage = nil
        cosmetics.appIcon = icon
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)

        if let onSelectAppIcon {
            onSelectAppIcon(icon)
            return
        }

        guard UIApplication.shared.supportsAlternateIcons else { return }
        UIApplication.shared.setAlternateIconName(icon.iconName) { error in
            if let error {
                Task { @MainActor in
                    appIconErrorMessage = "Could not change app icon: \(error.localizedDescription)"
                    MobileHaptics.error(reduceMotion: reduceMotion)
                }
            }
        }
    }

    private func themeSummary(for theme: SKThemePreset) -> String {
        switch theme {
        case .studio: return "Follows system Light and Dark appearance"
        case .braunPaper: return "Warm light paper surface"
        case .braunGraphite: return "Dark matte graphite surface"
        case .studioMono: return "High-contrast monochrome system appearance"
        }
    }

    private func nowPlayingStyleSummary(for style: NowPlayingStyle) -> String {
        switch style {
        case .standard: return "Balanced square artwork and controls"
        case .vinylDisc: return "Circular disc artwork framing"
        case .technicalConsole: return "Format, sample rate, and ReplayGain telemetry panel"
        case .fullBleedArtwork: return "Expanded artwork layout"
        }
    }

    private func appIconSymbol(for icon: AlternateAppIcon) -> String {
        switch icon {
        case .standard: return "app.fill"
        case .braunDial: return "dial.medium"
        case .reelToReel: return "recordingtape"
        case .monochrome: return "circle.lefthalf.filled"
        case .vermilionSquare: return "square.fill"
        }
    }
}
