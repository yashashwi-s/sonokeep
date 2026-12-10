import SonoKeepCore
import SwiftUI

/// Optional Supporter cosmetics and Appearance configuration view.
/// Zero functional features are gated. All 5 Mac accents are permanently free.
public struct SupporterView: View {
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var supporterManager: SupporterStoreManager
    public var showsDoneButton: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    public init(
        libraryStore: MobileLibraryStore,
        supporterManager: SupporterStoreManager,
        showsDoneButton: Bool = false
    ) {
        self.libraryStore = libraryStore
        self.supporterManager = supporterManager
        self.showsDoneButton = showsDoneButton
    }

    private var effectiveTintColor: Color {
        MobileCosmeticColors.effectiveAccentColor(
            preferences: libraryStore.cosmetics,
            entitlement: supporterManager.entitlement
        )
    }

    public var body: some View {
        Form {
            supporterSummarySection
            freeAccentsSection
            supporterAccentsSection
            themesSection
            appIconSection
            nowPlayingStyleSection
        }
        .tint(effectiveTintColor)
        .navigationTitle("Supporter")
        .navigationBarTitleDisplayMode(.inline)
        .supporterAutomaticNavigationBarBackground()
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .task {
            if supporterManager.product == nil {
                await supporterManager.loadProduct()
            }
        }
    }

    // MARK: - Sections

    private var supporterSummarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: supporterManager.isSupporter ? "checkmark.seal.fill" : "paintpalette")
                        .font(.title2)
                        .foregroundStyle(MobileCosmeticColors.effectiveAccentColor(
                            preferences: libraryStore.cosmetics,
                            entitlement: supporterManager.entitlement
                        ))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(supporterManager.isSupporter ? "SonoKeep Supporter Active" : "SonoKeep Supporter")
                            .font(.headline)
                        Text(supporterSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Every playback, lossless, equalizer, library, and Wi-Fi sync feature is free. Supporter is an optional one-time purchase with Family Sharing that unlocks extra themes, accents, alternate app icons, and Now Playing styles.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)

            if !supporterManager.isSupporter {
                Button {
                    Task {
                        await supporterManager.purchase()
                    }
                } label: {
                    HStack {
                        Text("Become a Supporter")
                        Spacer()
                        if supporterManager.isPurchasing || supporterManager.isLoadingProduct {
                            ProgressView()
                        } else {
                            Text(supporterManager.displayPrice)
                                .fontWeight(.semibold)
                        }
                    }
                }
                .disabled(supporterManager.isPurchasing)
                .accessibilityLabel("Become a Supporter for \(supporterManager.displayPrice), one-time purchase")
            }

            Button {
                Task {
                    await supporterManager.restorePurchases()
                }
            } label: {
                HStack {
                    Text("Restore Purchases")
                    Spacer()
                    if supporterManager.isRestoring {
                        ProgressView()
                    }
                }
            }
            .disabled(supporterManager.isRestoring)

            if let status = supporterManager.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let error = supporterManager.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private var supporterSubtitle: String {
        if supporterManager.isSupporter {
            if supporterManager.entitlement.isFamilyShared {
                return "Unlocked via Family Sharing"
            }
            if let date = supporterManager.entitlement.purchasedAt {
                return "Unlocked on \(date.formatted(date: .abbreviated, time: .omitted))"
            }
            return "All appearance options unlocked"
        }
        return "\(supporterManager.displayPrice) one-time purchase · Family Sharing"
    }

    private var freeAccentsSection: some View {
        Section {
            ForEach(CosmeticPreferences.freeAccents) { accent in
                let isSelected = libraryStore.cosmetics.supporterAccent == nil
                    && libraryStore.cosmetics.freeAccent == accent
                Button {
                    var next = libraryStore.cosmetics
                    next.freeAccent = accent
                    next.supporterAccent = nil
                    libraryStore.updateCosmetics(next)
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(MobileCosmeticColors.color(for: accent))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                            )
                            .accessibilityHidden(true)

                        Text(accent.displayName)
                            .foregroundStyle(.primary)

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(accent.displayName) accent")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Accents")
        } footer: {
            Text("The five Mac accent colors are always included at no cost.")
        }
    }

    private var supporterAccentsSection: some View {
        Section {
            ForEach(SupporterAccentColor.allCases) { accent in
                let isSelected = supporterManager.isSupporter
                    && libraryStore.cosmetics.supporterAccent == accent
                Button {
                    guard supporterManager.isSupporter else { return }
                    var next = libraryStore.cosmetics
                    next.supporterAccent = accent
                    libraryStore.updateCosmetics(next)
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(MobileCosmeticColors.color(for: accent))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                            )
                            .accessibilityHidden(true)

                        Text(accent.displayName)
                            .foregroundStyle(.primary)

                        Spacer()

                        if !supporterManager.isSupporter {
                            MobileCosmeticColors.supporterLockBadge()
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(supporterManager.isSupporter ? "\(accent.displayName) accent" : "\(accent.displayName) accent, Supporter")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Supporter Accents")
        }
    }

    private var themesSection: some View {
        Section {
            ForEach(SKThemePreset.allCases) { theme in
                let isSelected = libraryStore.cosmetics.activeSupporterTheme(entitlement: supporterManager.entitlement) == nil
                    && libraryStore.cosmetics.freeTheme == theme
                Button {
                    var next = libraryStore.cosmetics
                    next.freeTheme = theme
                    next.supporterTheme = nil
                    libraryStore.updateCosmetics(next)
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.themeSwatchPreview(for: theme, accent: effectiveTintColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme == .braunGraphite ? "Graphite Dark" : theme.displayName)
                                .foregroundStyle(.primary)
                            Text(MobileCosmeticColors.themeDescription(for: theme))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            ForEach(SupporterThemePreset.allCases) { theme in
                let isSelected = libraryStore.cosmetics.activeSupporterTheme(entitlement: supporterManager.entitlement) == theme
                Button {
                    guard supporterManager.isSupporter else { return }
                    var next = libraryStore.cosmetics
                    next.supporterTheme = theme
                    libraryStore.updateCosmetics(next)
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.supporterThemeSwatchPreview(for: theme, accent: effectiveTintColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.displayName)
                                .foregroundStyle(.primary)
                            Text(MobileCosmeticColors.supporterThemeDescription(for: theme))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !supporterManager.isSupporter {
                            MobileCosmeticColors.supporterLockBadge()
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Themes")
        }
    }

    private var appIconSection: some View {
        Section {
            ForEach(AlternateAppIcon.allCases) { icon in
                let unlocked = !icon.isSupporterOnly || supporterManager.isSupporter
                let isSelected = libraryStore.cosmetics.effectiveAppIcon(entitlement: supporterManager.entitlement) == icon
                Button {
                    guard unlocked else { return }
                    Task {
                        var next = libraryStore.cosmetics
                        _ = await supporterManager.applyAppIcon(icon, updating: &next)
                        libraryStore.updateCosmetics(next)
                    }
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.appIconThumbnailPreview(for: icon)

                        Text(icon.displayName)
                            .foregroundStyle(.primary)

                        Spacer()

                        if !unlocked {
                            MobileCosmeticColors.supporterLockBadge()
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("App Icon")
        }
    }

    private var nowPlayingStyleSection: some View {
        Section {
            ForEach(NowPlayingStyle.allCases) { style in
                let unlocked = !style.isSupporterOnly || supporterManager.isSupporter
                let isSelected = libraryStore.cosmetics.effectiveNowPlayingStyle(entitlement: supporterManager.entitlement) == style
                Button {
                    guard unlocked else { return }
                    var next = libraryStore.cosmetics
                    next.nowPlayingStyle = style
                    libraryStore.updateCosmetics(next)
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.nowPlayingStylePreview(for: style, accent: effectiveTintColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .foregroundStyle(.primary)
                            Text(MobileCosmeticColors.nowPlayingStyleDescription(for: style))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !unlocked {
                            MobileCosmeticColors.supporterLockBadge()
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(effectiveTintColor)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Now Playing Style")
        }
    }
}

private extension View {
    @ViewBuilder
    func supporterAutomaticNavigationBarBackground() -> some View {
        if #available(iOS 18.0, *) {
            self.toolbarBackgroundVisibility(.automatic, for: .navigationBar)
        } else {
            self.toolbarBackground(.automatic, for: .navigationBar)
        }
    }
}
