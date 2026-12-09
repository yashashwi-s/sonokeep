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

    public static func nowPlayingStyleDescription(for style: NowPlayingStyle) -> String {
        switch style {
        case .standard: return "Balanced square artwork and format details"
        case .vinylDisc: return "Centered circular disc artwork layout"
        case .technicalConsole: return "Compact artwork with a structured format readout"
        case .fullBleedArtwork: return "Expanded edge-to-edge album artwork"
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
            Text("Supporter")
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
        let canvas: Color = {
            switch theme {
            case .studio: return Color(uiColor: .systemBackground)
            case .braunPaper: return Color(red: 0.97, green: 0.96, blue: 0.93)
            case .braunGraphite: return Color(red: 0.14, green: 0.15, blue: 0.16)
            case .studioMono: return Color(red: 0.11, green: 0.11, blue: 0.11)
            }
        }()
        let surface: Color = {
            switch theme {
            case .studio: return Color(uiColor: .secondarySystemBackground)
            case .braunPaper: return Color(red: 0.93, green: 0.91, blue: 0.87)
            case .braunGraphite: return Color(red: 0.21, green: 0.22, blue: 0.24)
            case .studioMono: return Color(red: 0.18, green: 0.18, blue: 0.18)
            }
        }()
        themeSwatchTile(canvas: canvas, surface: surface, accent: accent)
    }

    @ViewBuilder
    public static func supporterThemeSwatchPreview(for theme: SupporterThemePreset, accent: Color) -> some View {
        let canvas: Color = {
            switch theme {
            case .midnightOLED: return .black
            case .warmVinyl: return Color(red: 0.14, green: 0.11, blue: 0.09)
            case .nordicFrost: return Color(red: 0.93, green: 0.95, blue: 0.97)
            case .sepiaTape: return Color(red: 0.96, green: 0.93, blue: 0.88)
            }
        }()
        let surface: Color = {
            switch theme {
            case .midnightOLED: return Color(red: 0.09, green: 0.09, blue: 0.10)
            case .warmVinyl: return Color(red: 0.22, green: 0.18, blue: 0.14)
            case .nordicFrost: return Color(red: 0.86, green: 0.90, blue: 0.94)
            case .sepiaTape: return Color(red: 0.91, green: 0.86, blue: 0.79)
            }
        }()
        themeSwatchTile(canvas: canvas, surface: surface, accent: accent)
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
