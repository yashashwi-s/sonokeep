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

    private var pricingSummaryText: String {
        if let price = supporterManager.loadedDisplayPrice, !price.isEmpty {
            return String(localized: "\(price) One-Time · Cosmetics Only · Mac, iPhone & iPad")
        }
        return String(localized: "One-Time Purchase · Cosmetics Only · Mac, iPhone & iPad")
    }

    public var body: some View {
        MobileForm {
            Section {
                StudioPassShowcase()
                    .listRowSeparator(.hidden, edges: .bottom)
                Label(pricingSummaryText, systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Text("Try each look without changing your settings. The App Store shows your local price.")
            }

            Section {
                Text("One-time purchase. No subscription. Unlocks Studio Pass cosmetics across Mac, iPhone, and iPad.")
                if supporterManager.isSupporter {
                    Label("Studio Pass active", systemImage: "checkmark.circle")
                } else if let price = supporterManager.loadedDisplayPrice {
                    Button("Buy Once · \(price)") { Task { await supporterManager.purchase() } }
                        .buttonStyle(.borderedProminent).mobileProminentButtonTint()
                } else if supporterManager.isLoadingProduct {
                    ProgressView("Waiting for the App Store…")
                } else {
                    Button("Retry App Store Connection") { Task { await supporterManager.loadProduct() } }
                }
                Button("Restore Purchases") { Task { await supporterManager.restorePurchases() } }
                if supporterManager.isPurchasing || supporterManager.isRestoring {
                    ProgressView("Waiting for the App Store…")
                }
                if let error = supporterManager.errorMessage { Text(error).foregroundStyle(palette.criticalColor) }
                if let status = supporterManager.statusMessage { Text(status) }
            }
            .disabled(supporterManager.isRestoring || supporterManager.isPurchasing)

            Section("Free forever") {
                Label("Playback, USB-C DAC and DSD-to-PCM", systemImage: "hifispeaker")
                Label("Parametric EQ, 8,850 AutoEQ profiles and Named Practice Loops", systemImage: "slider.horizontal.3")
                Label("OpenSubsonic, Radio and library sync", systemImage: "antenna.radiowaves.left.and.right")
                Label("Home Section Builder, Subtle Tint and iPad 3-column workstation", systemImage: "rectangle.split.3x1")
                Label("Editorial and OLED Pure Black, including OLED widgets", systemImage: "moon.stars")
                Label("Save, duplicate, switch and sync Studio Profiles over local Wi-Fi", systemImage: "wifi")
            }
            Section("Studio Pass cosmetics") {
                Label("Four curated Studio Collections and six additional archival skins", systemImage: "paintpalette")
                Label("Archival Inks, Editorial Wash, typography packs and device fonts", systemImage: "textformat")
                Label("Physical Artwork Frames, Theater & Now Playing stages, widget skins and alternate icons", systemImage: "photo.artframe")
                Text("Use these looks in your synced Studio Profiles. Profile sync and duplication stay free.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let privacyURL = MobileSettingsView.privacyPolicyURL {
                Section {
                    Link(destination: privacyURL) {
                        Label("Privacy Policy", systemImage: "hand.raised").frame(minHeight: 44)
                    }
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Studio Pass")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            supporterManager.clearTransientMessages()
            if !supporterManager.isSupporter {
                await supporterManager.loadProduct()
            }
        }
        .onDisappear {
            supporterManager.clearTransientMessages()
        }
    }
}

private struct StudioPassShowcase: View {
    private static let recipes = StudioCollectionRecipe.allRecipes
    @State private var selectionID: StudioCollectionID = .braunArchive
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var selectedRecipe: StudioCollectionRecipe {
        StudioCollectionRecipe.recipe(for: selectionID)
    }

    private func showcaseSettings(for recipe: StudioCollectionRecipe) -> MobileStudioSettings {
        MobileStudioSettings(
            look: recipe.appliedAppearance(to: .default),
            listening: .default,
            playerSkin: .editorial,
            artworkFrame: recipe.artworkFrame,
            oledPureBlackAccessibility: false
        )
    }

    var body: some View {
        let p = 1.0 / max(1.0, displayScale)
        VStack(spacing: 12) {
            MobileStagePreview(settings: showcaseSettings(for: selectedRecipe), expanded: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 8) {
                ForEach(Self.recipes) { recipe in
                    let selected = selectionID == recipe.collectionID
                    Button {
                        selectionID = recipe.collectionID
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(recipe.catalogueIndex)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.secondaryInk)
                                Spacer(minLength: 4)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(palette.accentColor)
                                }
                            }
                            Text(LocalizedStringKey(recipe.displayName))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            Text(recipe.materialSummary.components(separatedBy: " · ").last ?? "")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    selected ? palette.selectionBorder : palette.separator,
                                    lineWidth: selected ? 2 : max(p, 0.5)
                                )
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(recipe.catalogueIndex) \(recipe.displayName), \(recipe.materialSummary)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
