import SonoKeepCore
import SwiftUI
import UIKit

/// Optional Supporter cosmetics and Appearance configuration view.
/// Zero functional features are gated. All 5 Mac accents are included at no cost.
public struct SupporterView: View {
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var supporterManager: SupporterStoreManager
    public var showsDoneButton: Bool

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private let summaryScrollID = "supporter-summary-section"

    public init(
        libraryStore: MobileLibraryStore,
        supporterManager: SupporterStoreManager,
        showsDoneButton: Bool = false
    ) {
        self.libraryStore = libraryStore
        self.supporterManager = supporterManager
        self.showsDoneButton = showsDoneButton
    }

    private var customRowBackground: Color? {
        palette.usesCustomSurface ? palette.surfaceBackground : nil
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            Form {
                supporterSummarySection
                    .id(summaryScrollID)
                    .listRowBackground(customRowBackground)
                freeAccentsSection
                    .listRowBackground(customRowBackground)
                supporterAccentsSection(scrollProxy: scrollProxy)
                    .listRowBackground(customRowBackground)
                freeThemesSection
                    .listRowBackground(customRowBackground)
                supporterThemesSection(scrollProxy: scrollProxy)
                    .listRowBackground(customRowBackground)
                nowPlayingStyleSection(scrollProxy: scrollProxy)
                    .listRowBackground(customRowBackground)
                appIconSection(scrollProxy: scrollProxy)
                    .listRowBackground(customRowBackground)
            }
            .formStyle(.grouped)
            .mobileGroupedListSurface()
            .mobileReadableFormMargins()
        }
        .navigationTitle("Supporter")
        .navigationBarTitleDisplayMode(.inline)
        .supporterAutomaticNavigationBarBackground()
        .mobilePresentationSizingPage()
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            supporterManager.clearTransientMessages()
        }
        .task {
            if supporterManager.product == nil {
                await supporterManager.loadProduct()
            }
        }
        .onChange(of: supporterManager.statusMessage) { _, message in
            if let message, !message.isEmpty {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onChange(of: supporterManager.errorMessage) { _, message in
            if let message, !message.isEmpty {
                UIAccessibility.post(notification: .announcement, argument: message)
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
                        .foregroundStyle(palette.accentColor)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(supporterManager.isSupporter ? "SonoKeep Supporter Active" : "SonoKeep Supporter")
                            .font(.headline)
                            .foregroundStyle(palette.primaryInk)
                        Text(supporterSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryInk)
                    }
                }

                Text("\(AppearanceCopy.includedFeatures) Supporter is a one-time purchase for extra themes, accents, app icons, and Now Playing styles. It includes Family Sharing.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)

            if !supporterManager.isSupporter {
                let isBusy = supporterManager.isPurchasing || supporterManager.isRestoring || supporterManager.isLoadingProduct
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
                        } else if let price = supporterManager.loadedDisplayPrice {
                            Text(price)
                                .fontWeight(.semibold)
                        } else {
                            Text("Unavailable")
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
                .disabled(isBusy || supporterManager.product == nil)
                .mobilePointerHover(.highlight)
                .accessibilityLabel(purchaseAccessibilityLabel)

                if !supporterManager.isLoadingProduct && supporterManager.product == nil {
                    Button {
                        Task {
                            await supporterManager.loadProduct()
                        }
                    } label: {
                        Label("Retry Loading Price", systemImage: "arrow.clockwise")
                    }
                    .disabled(supporterManager.isPurchasing || supporterManager.isRestoring)
                    .mobilePointerHover(.highlight)
                }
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
            .disabled(supporterManager.isPurchasing || supporterManager.isRestoring)
            .mobilePointerHover(.highlight)

            if let status = supporterManager.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)
            }

            if let error = supporterManager.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(palette.criticalColor)
            }
        }
    }

    private var purchaseAccessibilityLabel: String {
        if let price = supporterManager.loadedDisplayPrice {
            return "Become a Supporter for \(price), one-time purchase"
        }
        return "Become a Supporter, one-time purchase"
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
        if let price = supporterManager.loadedDisplayPrice {
            return "\(price) one-time purchase · Family Sharing"
        }
        return "One-time purchase · Family Sharing"
    }

    private var freeAccentsSection: some View {
        Section {
            ForEach(CosmeticPreferences.freeAccents) { accent in
                let isSelected = libraryStore.cosmetics.activeSupporterAccent(entitlement: supporterManager.entitlement) == nil
                    && libraryStore.cosmetics.freeAccent == accent
                Button {
                    var next = libraryStore.cosmetics
                    next.freeAccent = accent
                    next.supporterAccent = nil
                    libraryStore.updateCosmetics(next)
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: 12) {
                        accentSwatch(color: MobileDesignTokens.swatchColor(for: accent), isSystem: accent == .system)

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
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Accent Color")
        } footer: {
            Text(AppearanceCopy.includedAccents)
        }
    }

    private func supporterAccentsSection(scrollProxy: ScrollViewProxy) -> some View {
        Section {
            ForEach(SupporterAccentColor.allCases) { accent in
                let isUnlocked = supporterManager.isSupporter
                let isSelected = isUnlocked && libraryStore.cosmetics.supporterAccent == accent
                Button {
                    if isUnlocked {
                        var next = libraryStore.cosmetics
                        next.supporterAccent = accent
                        libraryStore.updateCosmetics(next)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        scrollToPurchase(scrollProxy: scrollProxy)
                    }
                } label: {
                    HStack(spacing: 12) {
                        accentSwatch(color: MobileDesignTokens.swatchColor(for: accent), isSystem: false)

                        Text(accent.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        if !isUnlocked {
                            MobileCosmeticColors.supporterLockBadge()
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
                .accessibilityLabel("\(accent.displayName) Supporter accent")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Double tap to view Supporter purchase options.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Supporter Accents")
        }
    }

    private var freeThemesSection: some View {
        Section {
            ForEach(SKThemePreset.allCases) { theme in
                let isSelected = libraryStore.cosmetics.activeSupporterTheme(entitlement: supporterManager.entitlement) == nil
                    && libraryStore.cosmetics.freeTheme == theme
                let displayName = MobileDesignTokens.themeDisplayName(for: theme)
                Button {
                    var next = libraryStore.cosmetics
                    next.freeTheme = theme
                    next.supporterTheme = nil
                    libraryStore.updateCosmetics(next)
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack(spacing: 12) {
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
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Theme")
        }
    }

    private func supporterThemesSection(scrollProxy: ScrollViewProxy) -> some View {
        Section {
            ForEach(SupporterThemePreset.allCases) { theme in
                let isUnlocked = supporterManager.isSupporter
                let isSelected = libraryStore.cosmetics.activeSupporterTheme(entitlement: supporterManager.entitlement) == theme
                Button {
                    if isUnlocked {
                        var next = libraryStore.cosmetics
                        next.supporterTheme = theme
                        libraryStore.updateCosmetics(next)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        scrollToPurchase(scrollProxy: scrollProxy)
                    }
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.supporterThemeSwatchPreview(for: theme, accent: palette.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(MobileCosmeticColors.supporterThemeDescription(for: theme))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                        if !isUnlocked {
                            MobileCosmeticColors.supporterLockBadge()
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
                .accessibilityLabel("\(theme.displayName) Supporter theme")
                .accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(isUnlocked ? "Double tap to apply." : "Double tap to view Supporter purchase options.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Supporter Themes")
        }
    }

    private func nowPlayingStyleSection(scrollProxy: ScrollViewProxy) -> some View {
        Section {
            ForEach(NowPlayingStyle.allCases) { style in
                let unlocked = !style.isSupporterOnly || supporterManager.isSupporter
                let isSelected = libraryStore.cosmetics.effectiveNowPlayingStyle(entitlement: supporterManager.entitlement) == style
                Button {
                    if unlocked {
                        var next = libraryStore.cosmetics
                        next.nowPlayingStyle = style
                        libraryStore.updateCosmetics(next)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } else {
                        scrollToPurchase(scrollProxy: scrollProxy)
                    }
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.nowPlayingStylePreview(for: style, accent: palette.accentColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .foregroundStyle(palette.primaryInk)
                            Text(MobileCosmeticColors.nowPlayingStyleDescription(for: style))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                        if !unlocked {
                            MobileCosmeticColors.supporterLockBadge()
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
                .accessibilityValue(isSelected ? "Selected" : (unlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(unlocked ? "Double tap to apply." : "Double tap to view Supporter purchase options.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text("Now Playing Style")
        }
    }

    private func appIconSection(scrollProxy: ScrollViewProxy) -> some View {
        Section {
            ForEach(AlternateAppIcon.allCases) { icon in
                let unlocked = !icon.isSupporterOnly || supporterManager.isSupporter
                let isSelected = libraryStore.cosmetics.effectiveAppIcon(entitlement: supporterManager.entitlement) == icon
                Button {
                    if unlocked {
                        Task {
                            var next = libraryStore.cosmetics
                            let succeeded = await supporterManager.applyAppIcon(icon, updating: &next)
                            if succeeded {
                                libraryStore.updateCosmetics(next)
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } else {
                                MobileHaptics.error(reduceMotion: reduceMotion)
                            }
                        }
                    } else {
                        scrollToPurchase(scrollProxy: scrollProxy)
                    }
                } label: {
                    HStack(spacing: 12) {
                        MobileCosmeticColors.appIconThumbnailPreview(for: icon)

                        Text(icon.displayName)
                            .foregroundStyle(palette.primaryInk)

                        Spacer()

                        if !unlocked {
                            MobileCosmeticColors.supporterLockBadge()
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
                .accessibilityValue(isSelected ? "Selected" : (unlocked ? "Available" : "Included with Supporter"))
                .accessibilityHint(unlocked ? "Double tap to apply." : "Double tap to view Supporter purchase options.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    private func scrollToPurchase(scrollProxy: ScrollViewProxy) {
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        if let animation = MobileDesignTokens.standardAnimation(reduceMotion: reduceMotion) {
            withAnimation(animation) {
                scrollProxy.scrollTo(summaryScrollID, anchor: .top)
            }
        } else {
            scrollProxy.scrollTo(summaryScrollID, anchor: .top)
        }
        UIAccessibility.post(notification: .announcement, argument: "Included with SonoKeep Supporter.")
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
