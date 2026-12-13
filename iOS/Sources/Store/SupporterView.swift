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
        Form {
            Section("Studio Pass") {
                Text("Additional skins, custom accents, player stages and Home layouts.")
                Text("Playback, library tools and sync stay free.")
                Text("Already purchased Supporter? Your purchase includes Studio Pass.")
                    .foregroundStyle(.secondary)
                if supporterManager.isSupporter {
                    Label("Studio Pass active", systemImage: "checkmark.circle")
                } else if let price = supporterManager.loadedDisplayPrice {
                    Button("Buy Once · \(price)") { Task { await supporterManager.purchase() } }
                        .buttonStyle(.borderedProminent).mobileProminentButtonTint()
                } else if supporterManager.isLoadingProduct {
                    ProgressView()
                } else {
                    Button("Retry") { Task { await supporterManager.loadProduct() } }
                }
                Button("Restore Purchases") { Task { await supporterManager.restorePurchases() } }
                if let error = supporterManager.errorMessage { Text(error).foregroundStyle(palette.criticalColor) }
                if let status = supporterManager.statusMessage { Text(status) }
            }
            .disabled(supporterManager.isRestoring || supporterManager.isPurchasing)
        }
        .mobileGroupedListSurface()
        .navigationTitle("Studio Pass")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { if !supporterManager.isSupporter { await supporterManager.loadProduct() } }
        .onChange(of: supporterManager.isSupporter) { _, owned in if owned { dismiss() } }
    }
}
