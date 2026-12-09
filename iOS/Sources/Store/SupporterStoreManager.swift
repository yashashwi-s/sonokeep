import Foundation
import SonoKeepCore
import StoreKit
import SwiftUI
import UIKit

// MARK: - Native Adaptive Cosmetic Colors (5 Free Mac Accents + Supporter Extras)

public enum MobileCosmeticColors {
    /// Adaptive WCAG AA accent color for the 5 permanently free Mac-matched accents.
    public static func color(for accent: SKAccentColor) -> Color {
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

    /// Adaptive WCAG AA accent color for optional Supporter cosmetic accents.
    public static func color(for accent: SupporterAccentColor) -> Color {
        switch accent {
        case .amber:
            return adaptiveColor(light: (156, 94, 12), dark: (235, 174, 64))
        case .cobalt:
            return adaptiveColor(light: (30, 78, 168), dark: (110, 162, 245))
        case .rosewood:
            return adaptiveColor(light: (152, 52, 74), dark: (230, 126, 148))
        case .sage:
            return adaptiveColor(light: (66, 108, 78), dark: (138, 188, 152))
        case .copper:
            return adaptiveColor(light: (158, 76, 40), dark: (228, 144, 104))
        case .plum:
            return adaptiveColor(light: (116, 56, 134), dark: (196, 138, 214))
        }
    }

    /// Resolves the effective active SwiftUI accent tint given user preferences and Supporter entitlement.
    public static func effectiveAccentColor(
        preferences: CosmeticPreferences,
        entitlement: SupporterEntitlement
    ) -> Color {
        if let supporterAccent = preferences.activeSupporterAccent(entitlement: entitlement) {
            return color(for: supporterAccent)
        }
        return color(for: preferences.freeAccent)
    }

    /// Resolves optional preferred color scheme for the active theme preset (nil follows system appearance).
    public static func preferredColorScheme(
        preferences: CosmeticPreferences,
        entitlement: SupporterEntitlement
    ) -> ColorScheme? {
        if let supporterTheme = preferences.activeSupporterTheme(entitlement: entitlement) {
            switch supporterTheme {
            case .midnightOLED: return .dark
            case .warmVinyl: return .dark
            case .nordicFrost: return .light
            case .sepiaTape: return .light
            }
        }
        switch preferences.freeTheme {
        case .studio, .studioMono: return nil
        case .braunPaper: return .light
        case .braunGraphite: return .dark
        }
    }

    public static func themeDescription(for preset: SKThemePreset) -> String {
        switch preset {
        case .studio: return "Follows system Light and Dark appearance"
        case .braunPaper: return "Warm light surface palette"
        case .braunGraphite: return "Low-glare dark graphite palette"
        case .studioMono: return "Neutral monochrome chrome"
        }
    }

    public static func supporterThemeDescription(for preset: SupporterThemePreset) -> String {
        switch preset {
        case .midnightOLED: return "True black dark mode for OLED screens"
        case .warmVinyl: return "Warm low-contrast dark mode"
        case .nordicFrost: return "Crisp cool light palette"
        case .sepiaTape: return "Soft archival paper light palette"
        }
    }

    private static func adaptiveColor(
        light: (Int, Int, Int),
        dark: (Int, Int, Int)
    ) -> Color {
        let lightUI = UIColor(
            red: CGFloat(light.0) / 255.0,
            green: CGFloat(light.1) / 255.0,
            blue: CGFloat(light.2) / 255.0,
            alpha: 1.0
        )
        let darkUI = UIColor(
            red: CGFloat(dark.0) / 255.0,
            green: CGFloat(dark.1) / 255.0,
            blue: CGFloat(dark.2) / 255.0,
            alpha: 1.0
        )
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkUI : lightUI
        })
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

    public var displayPrice: String {
        product?.displayPrice ?? "$14.99"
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
                await self?.loadProduct()
            }
        }
    }

    deinit {
        transactionUpdatesTask?.cancel()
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
        } catch {
            errorMessage = "Could not load App Store product details."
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
        guard !isPurchasing else { return }
        if product == nil {
            await loadProduct()
        }
        guard let product else {
            errorMessage = "Supporter purchase is currently unavailable. Check your App Store connection and try again."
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
                    statusMessage = "Thank you for supporting SonoKeep. Extra appearance options are now unlocked."
                case .unverified:
                    errorMessage = "Purchase could not be verified with the App Store."
                }
            case .userCancelled:
                statusMessage = nil
            case .pending:
                statusMessage = "Purchase is pending approval."
            @unknown default:
                break
            }
        } catch {
            errorMessage = "Purchase could not be completed. \(error.localizedDescription)"
        }
    }

    public func restorePurchases() async {
        guard !isRestoring else { return }
        isRestoring = true
        errorMessage = nil
        statusMessage = nil
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
            await refreshEntitlement()
            if entitlement.isSupporter {
                statusMessage = "Supporter purchase restored."
            } else {
                statusMessage = "No previous Supporter purchase was found for this Apple Account."
            }
        } catch {
            errorMessage = "Could not restore purchases. \(error.localizedDescription)"
        }
    }

    // MARK: - Cosmetic Application Helpers

    /// Applies an alternate home-screen app icon via `UIApplication.shared.setAlternateIconName`.
    /// Default icon is always free; alternate icons require Supporter entitlement.
    @discardableResult
    public func applyAppIcon(
        _ icon: AlternateAppIcon,
        updating preferences: inout CosmeticPreferences
    ) async -> Bool {
        if icon.isSupporterOnly && !entitlement.isSupporter {
            statusMessage = "Alternate app icons are included with Supporter."
            return false
        }

        preferences.appIcon = icon
        activeAppIcon = icon

        guard UIApplication.shared.supportsAlternateIcons else {
            return true
        }

        do {
            try await UIApplication.shared.setAlternateIconName(icon.iconName)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Could not change app icon on this device."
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
        entitlement = next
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
