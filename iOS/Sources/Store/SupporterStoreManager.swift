import Foundation
import SonoKeepCore
import StoreKit
import SwiftUI
import UIKit

// MARK: - Native Adaptive Cosmetic Colors (5 Free Mac Accents + Supporter Extras)

public enum MobileCosmeticColors {
    /// Adaptive WCAG AA accent color for the 5 free Mac-matched accents (delegated to `MobileDesignTokens`).
    public static func color(for accent: SKAccentColor) -> Color {
        MobileDesignTokens.accentColor(for: accent)
    }

    /// Adaptive WCAG AA accent color for optional Supporter cosmetic accents (delegated to `MobileDesignTokens`).
    public static func color(for accent: SupporterAccentColor) -> Color {
        MobileDesignTokens.accentColor(for: accent)
    }

    /// Resolves the effective active SwiftUI accent color given user preferences and Supporter entitlement.
    public static func effectiveAccentColor(
        preferences: CosmeticPreferences,
        entitlement: SupporterEntitlement
    ) -> Color {
        MobileDesignTokens.palette(cosmetics: preferences, entitlement: entitlement).accentColor
    }

    /// Resolves optional preferred color scheme for the active theme preset (nil follows system appearance).
    public static func preferredColorScheme(
        preferences: CosmeticPreferences,
        entitlement: SupporterEntitlement
    ) -> ColorScheme? {
        MobileDesignTokens.palette(cosmetics: preferences, entitlement: entitlement).preferredColorScheme
    }

    public static func themeDescription(for preset: SKThemePreset) -> String {
        switch preset {
        case .studio: return String(localized: "Follows system Light and Dark appearance")
        case .braunPaper: return String(localized: "Warm light surface palette")
        case .braunGraphite: return String(localized: "Low-glare dark graphite palette")
        case .studioMono: return String(localized: "Neutral monochrome chrome")
        }
    }

    public static func supporterThemeDescription(for preset: SupporterThemePreset) -> String {
        switch preset {
        case .midnightOLED: return String(localized: "True black dark mode for OLED screens")
        case .warmVinyl: return String(localized: "Warm low-contrast dark mode")
        case .nordicFrost: return String(localized: "Crisp cool light palette")
        case .sepiaTape: return String(localized: "Soft archival paper light palette")
        }
    }

    public static func nowPlayingStyleDescription(for style: NowPlayingStyle) -> String {
        switch style {
        case .standard: return String(localized: "Balanced square artwork and format details")
        case .vinylDisc: return String(localized: "Centered circular disc artwork layout")
        case .technicalConsole: return String(localized: "Compact artwork with a structured format readout")
        case .fullBleedArtwork: return String(localized: "Expanded edge-to-edge album artwork")
        }
    }

    public static func appIconSymbol(for icon: AlternateAppIcon) -> String {
        switch icon {
        case .standard: return "app"
        case .braunDial: return "dial.medium"
        case .reelToReel: return "recordingtape"
        case .monochrome: return "square.lefthalf.filled"
        case .vermilionSquare: return "square.fill"
        }
    }

    @ViewBuilder
    public static func supporterLockBadge() -> some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.caption2)
            Text("Studio Pass")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color(uiColor: .secondarySystemFill), in: Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder
    public static func themeSwatchPreview(for theme: SKThemePreset, accent: Color) -> some View {
        let previewPalette = MobileDesignTokens.palette(
            cosmetics: CosmeticPreferences(freeTheme: theme)
        )
        themeSwatchTile(
            canvas: previewPalette.canvasBackground,
            surface: previewPalette.surfaceBackground,
            accent: accent
        )
    }

    @ViewBuilder
    public static func supporterThemeSwatchPreview(for theme: SupporterThemePreset, accent: Color) -> some View {
        let previewPalette = MobileDesignTokens.palette(
            cosmetics: CosmeticPreferences(supporterTheme: theme),
            entitlement: SupporterEntitlement(isSupporter: true)
        )
        themeSwatchTile(
            canvas: previewPalette.canvasBackground,
            surface: previewPalette.surfaceBackground,
            accent: accent
        )
    }

    @ViewBuilder
    private static func themeSwatchTile(canvas: Color, surface: Color, accent: Color) -> some View {
        HStack(spacing: 0) {
            canvas
            surface
            accent
        }
        .frame(width: 36, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    @ViewBuilder
    public static func appIconThumbnailPreview(for icon: AlternateAppIcon) -> some View {
        let bg: Color = {
            switch icon {
            case .standard: return Color(uiColor: .systemGray5)
            case .braunDial: return Color(red: 0.94, green: 0.93, blue: 0.90)
            case .reelToReel: return Color(red: 0.16, green: 0.16, blue: 0.18)
            case .monochrome: return Color(red: 0.12, green: 0.12, blue: 0.12)
            case .vermilionSquare: return Color(red: 0.85, green: 0.25, blue: 0.16)
            }
        }()
        let fg: Color = {
            switch icon {
            case .standard: return .primary
            case .braunDial: return Color(red: 0.14, green: 0.14, blue: 0.14)
            case .reelToReel, .monochrome, .vermilionSquare: return .white
            }
        }()
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(bg)
            Image(systemName: appIconSymbol(for: icon))
                .font(.caption.weight(.semibold))
                .foregroundStyle(fg)
        }
        .frame(width: 30, height: 30)
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    @ViewBuilder
    public static func nowPlayingStylePreview(for style: NowPlayingStyle, accent: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
            switch style {
            case .standard:
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 18, height: 14)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(accent.opacity(0.75))
                        .frame(width: 18, height: 2)
                }
            case .vinylDisc:
                Circle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 18, height: 18)
                    .overlay(Circle().fill(Color(uiColor: .systemBackground)).frame(width: 5, height: 5))
            case .technicalConsole:
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 12, height: 10)
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 1).fill(accent.opacity(0.7)).frame(width: 9, height: 4)
                        RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.35)).frame(width: 9, height: 4)
                    }
                }
            case .fullBleedArtwork:
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 24, height: 20)
            }
        }
        .frame(width: 32, height: 26)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }
}

// MARK: - StoreKit 2 Supporter Store Manager

@MainActor
public final class SupporterStoreManager: ObservableObject {
    private static let cachedEntitlementDefaultsKey = "audio.sonokeep.mobile.supporterEntitlement.v1"

    @Published public private(set) var product: Product?
    @Published public private(set) var entitlement: SupporterEntitlement
    @Published public private(set) var isLoadingProduct: Bool = false
    @Published public private(set) var isPurchasing: Bool = false
    @Published public private(set) var isRestoring: Bool = false
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var activeAppIcon: AlternateAppIcon

    private let userDefaults: UserDefaults
    private var transactionUpdatesTask: Task<Void, Never>?

    public var loadedDisplayPrice: String? {
        product?.displayPrice
    }

    public var displayPrice: String {
        product?.displayPrice ?? ""
    }

    public func clearTransientMessages() {
        statusMessage = nil
        errorMessage = nil
    }

    public var isSupporter: Bool {
        entitlement.isSupporter
    }

    public init(
        userDefaults: UserDefaults? = nil,
        initialEntitlement: SupporterEntitlement? = nil,
        startStoreKitListeners: Bool = true
    ) {
        let defaults = userDefaults ?? UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard
        self.userDefaults = defaults
        if let initialEntitlement {
            self.entitlement = initialEntitlement
        } else if let data = defaults.data(forKey: Self.cachedEntitlementDefaultsKey),
                  let decoded = try? JSONDecoder().decode(SupporterEntitlement.self, from: data) {
            self.entitlement = decoded
        } else {
            self.entitlement = .free
        }

        let currentIconName = UIApplication.shared.alternateIconName
        self.activeAppIcon = AlternateAppIcon.allCases.first { $0.iconName == currentIconName } ?? .standard

        if startStoreKitListeners {
            startListeningForTransactions()
            Task { [weak self] in
                await self?.refreshEntitlement()
            }
        }
    }

    deinit {
        transactionUpdatesTask?.cancel()
    }

    /// For a start before the first unlock of the device, when nothing saved could be read.
    func readSavedAgain() {
        if let data = userDefaults.data(forKey: Self.cachedEntitlementDefaultsKey),
           let saved = try? JSONDecoder().decode(SupporterEntitlement.self, from: data) {
            entitlement = saved
        }
        // Without the listener this is a test, which has no App Store to ask.
        guard transactionUpdatesTask != nil else { return }
        Task { [weak self] in await self?.refreshEntitlement() }
    }

    // MARK: - StoreKit 2 Operations

    public func loadProduct() async {
        guard !isLoadingProduct else { return }
        isLoadingProduct = true
        errorMessage = nil
        defer { isLoadingProduct = false }

        do {
            let products = try await Product.products(for: [SupporterProduct.productID])
            product = products.first(where: { $0.id == SupporterProduct.productID })
            if product == nil {
                errorMessage = String(localized: "Studio Pass details are currently unavailable. Check your App Store connection and try again.")
            }
        } catch {
            errorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not load App Store product details.")
            )
        }
    }

    public func refreshEntitlement() async {
        var resolved = SupporterEntitlement.free

        for await verification in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = verification else { continue }
            guard transaction.productID == SupporterProduct.productID else { continue }
            guard transaction.revocationDate == nil else { continue }

            resolved = SupporterEntitlement(
                isSupporter: true,
                purchasedAt: transaction.purchaseDate,
                transactionID: String(transaction.id),
                isFamilyShared: transaction.ownershipType == .familyShared
            )
            break
        }

        applyEntitlement(resolved)
    }

    public func purchase() async {
        guard !isPurchasing && !isRestoring else { return }
        guard let product else {
            errorMessage = String(localized: "Studio Pass purchase is currently unavailable. Check your App Store connection and try again.")
            return
        }

        isPurchasing = true
        errorMessage = nil
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    let updated = SupporterEntitlement(
                        isSupporter: true,
                        purchasedAt: transaction.purchaseDate,
                        transactionID: String(transaction.id),
                        isFamilyShared: transaction.ownershipType == .familyShared
                    )
                    applyEntitlement(updated)
                    statusMessage = String(localized: "Thank you for supporting SonoKeep. Extra appearance options are now unlocked.")
                case .unverified:
                    errorMessage = String(localized: "Purchase could not be verified with the App Store.")
                }
            case .userCancelled:
                statusMessage = nil
            case .pending:
                statusMessage = String(localized: "Purchase is pending approval.")
            @unknown default:
                break
            }
        } catch StoreKitError.userCancelled {
            // Closing the App Store's own sheet is not a problem.
        } catch {
            errorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Purchase could not be completed. Please try again.")
            )
        }
    }

    public func restorePurchases() async {
        guard !isRestoring && !isPurchasing else { return }
        isRestoring = true
        errorMessage = nil
        statusMessage = nil
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
            await refreshEntitlement()
            if entitlement.isSupporter {
                statusMessage = String(localized: "Studio Pass purchase restored.")
            } else {
                statusMessage = String(localized: "No previous Studio Pass purchase was found for this Apple Account.")
            }
        } catch StoreKitError.userCancelled {
            // The sign-in to the App Store was closed.
        } catch {
            errorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not restore purchases. Please try again.")
            )
        }
    }

    // MARK: - Cosmetic Application Helpers

    /// Applies an alternate home-screen app icon via `UIApplication.shared.setAlternateIconName`.
    /// Default icon is always free; alternate icons require Supporter entitlement.
    /// Mutates `preferences.appIcon` and `activeAppIcon` only after the system call succeeds.
    @discardableResult
    public func applyAppIcon(
        _ icon: AlternateAppIcon,
        updating preferences: inout CosmeticPreferences
    ) async -> Bool {
        if icon.isSupporterOnly && !entitlement.isSupporter {
            statusMessage = String(localized: "Alternate app icons are included with Studio Pass.")
            return false
        }

        guard UIApplication.shared.supportsAlternateIcons else {
            statusMessage = nil
            errorMessage = String(localized: "Alternate icons unavailable on this device")
            return false
        }

        do {
            try await UIApplication.shared.setAlternateIconName(icon.iconName)
            preferences.appIcon = icon
            activeAppIcon = icon
            errorMessage = nil
            return true
        } catch {
            errorMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not change the app icon on this device.")
            )
            return false
        }
    }

    /// Structural guarantee mirrored from `CosmeticPreferences`: zero functional features are ever gated.
    public func isFunctionalFeatureUnlocked(_ feature: MobileFunctionalFeature) -> Bool {
        CosmeticPreferences.isFeatureFree(feature)
    }

    /// Unit-testing hook to exercise entitlement state transitions without live App Store credentials.
    public func setEntitlementForTesting(_ next: SupporterEntitlement) {
        applyEntitlement(next)
    }

    private func applyEntitlement(_ next: SupporterEntitlement) {
        // An approved purchase arrives later. "Pending approval" must not stay beside "active".
        if next.isSupporter, !entitlement.isSupporter { statusMessage = nil }
        entitlement = next
        if next.isSupporter {
            errorMessage = nil
        }
        if let data = try? JSONEncoder().encode(next) {
            userDefaults.set(data, forKey: Self.cachedEntitlementDefaultsKey)
        }
    }

    private func startListeningForTransactions() {
        transactionUpdatesTask?.cancel()
        transactionUpdatesTask = Task.detached(priority: .utility) { [weak self] in
            for await verification in StoreKit.Transaction.updates {
                guard case .verified(let transaction) = verification else { continue }
                if transaction.productID == SupporterProduct.productID {
                    await transaction.finish()
                    await self?.refreshEntitlement()
                }
            }
        }
    }
}
