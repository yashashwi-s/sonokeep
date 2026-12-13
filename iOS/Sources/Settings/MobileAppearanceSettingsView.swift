import SwiftUI
import UIKit
import SonoKeepCore

enum AppearanceCopy {
    static let includedAccents = "The five Mac accent colors are included for everyone."
    static let includedFeatures = "Lossless playback, the equalizer, library tools, and Wi-Fi sync are free."
}

/// Native grouped Appearance settings screen for iPhone and iPad.
/// All 5 Mac accents and 4 base themes are included at no cost.
/// Optional Supporter cosmetics are cleanly labeled; tapping a locked item opens the optional
/// Supporter sheet without any promotional banners or nagging.
public struct MobileAppearanceSettingsView: View {
    @Binding public var cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let onOpenSupporter: () -> Void
    public let onSelectAppIcon: ((AlternateAppIcon) async -> String?)?

    @State private var appIconErrorMessage: String?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        cosmetics: Binding<CosmeticPreferences>,
        entitlement: SupporterEntitlement = .free,
        onOpenSupporter: @escaping () -> Void = {},
        onSelectAppIcon: ((AlternateAppIcon) async -> String?)? = nil
    ) {
        self._cosmetics = cosmetics
        self.entitlement = entitlement
        self.onOpenSupporter = onOpenSupporter
        self.onSelectAppIcon = onSelectAppIcon
    }

    private var customRowBackground: Color? {
        palette.usesCustomSurface ? palette.surfaceBackground : nil
    }

    public var body: some View {
        Form {
            freeAccentsSection
                .listRowBackground(customRowBackground)
            supporterAccentsSection
                .listRowBackground(customRowBackground)
            freeThemesSection
                .listRowBackground(customRowBackground)
            supporterThemesSection
                .listRowBackground(customRowBackground)
            nowPlayingStyleSection
                .listRowBackground(customRowBackground)
            appIconSection
                .listRowBackground(customRowBackground)
        }
        .formStyle(.grouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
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
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(accent.displayName) accent")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        } header: {
            Text("Accent Color")
        } footer: {
            Text(AppearanceCopy.includedAccents)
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
                            color: MobileDesignTokens.swatchColor(for: accent),
                            isSystem: false
                        )

                        Text(accent.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                    }
                    .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(accent.displayName) Supporter accent")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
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
                let displayName = MobileDesignTokens.themeDisplayName(for: theme)

                Button {
                    cosmetics.supporterTheme = nil
                    cosmetics.freeTheme = theme
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        MobileCosmeticColors.themeSwatchPreview(for: theme, accent: palette.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(MobileCosmeticColors.themeDescription(for: theme))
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
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(displayName) theme")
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
                        MobileCosmeticColors.supporterThemeSwatchPreview(for: theme, accent: palette.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(MobileCosmeticColors.supporterThemeDescription(for: theme))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }

                        Spacer()

                        supporterAccessory(isUnlocked: isUnlocked, isSelected: isSelected)
                    }
                    .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(theme.displayName) Supporter theme")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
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
                        MobileCosmeticColors.nowPlayingStylePreview(for: style, accent: palette.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(MobileCosmeticColors.nowPlayingStyleDescription(for: style))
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
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(style.displayName) Now Playing style")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Opens optional Supporter details.")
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
                        MobileCosmeticColors.appIconThumbnailPreview(for: icon)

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
                .mobilePointerHover(.highlight)
                .accessibilityLabel("\(icon.displayName) app icon")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Opens optional Supporter details.")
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
            Text(AppearanceCopy.includedFeatures)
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
            MobileCosmeticColors.supporterLockBadge()
        }
    }

    private func applyAppIcon(_ icon: AlternateAppIcon) {
        appIconErrorMessage = nil

        if let onSelectAppIcon {
            Task {
                if let errorText = await onSelectAppIcon(icon) {
                    appIconErrorMessage = errorText
                    MobileHaptics.error(reduceMotion: reduceMotion)
                } else {
                    cosmetics.appIcon = icon
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                }
            }
            return
        }

        guard UIApplication.shared.supportsAlternateIcons else {
            cosmetics.appIcon = icon
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            return
        }

        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(icon.iconName)
                cosmetics.appIcon = icon
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } catch {
                appIconErrorMessage = UserFacingErrorFormatter.format(
                    error,
                    fallback: "Could not change the app icon on this device."
                )
                MobileHaptics.error(reduceMotion: reduceMotion)
            }
        }
    }
}
