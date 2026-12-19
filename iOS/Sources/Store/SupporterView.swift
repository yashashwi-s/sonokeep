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

    public var body: some View {
        Form {
            Section {
                StudioPassShowcase()
                Label("$19.99 One-Time · Cosmetics Only · Mac, iPhone & iPad", systemImage: "checkmark.seal.fill")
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
                    ProgressView()
                } else {
                    Button("Retry App Store Connection") { Task { await supporterManager.loadProduct() } }
                }
                Button("Restore Purchases") { Task { await supporterManager.restorePurchases() } }
                if let error = supporterManager.errorMessage { Text(error).foregroundStyle(palette.criticalColor) }
                if let status = supporterManager.statusMessage { Text(status) }
            }
            .disabled(supporterManager.isRestoring || supporterManager.isPurchasing)

            Section("Free forever") {
                Label("Playback, USB-C DAC and DSD-to-PCM", systemImage: "hifispeaker")
                Label("Parametric EQ and 8,850 AutoEQ profiles", systemImage: "slider.horizontal.3")
                Label("OpenSubsonic, Radio, CarPlay and library sync", systemImage: "antenna.radiowaves.left.and.right")
                Label("Home Section Builder and iPad 3-column workstation", systemImage: "rectangle.split.3x1")
                Label("Editorial and OLED Pure Black, including OLED widgets", systemImage: "moon.stars")
                Label("Save, switch and sync Studio Profiles over local Wi-Fi with a paired Mac", systemImage: "wifi")
            }
            Section("Studio Pass cosmetics") {
                Label("Four signature player skins and six additional app skins", systemImage: "paintpalette")
                Label("Typography packs, device fonts, custom accents and artwork atmospheres", systemImage: "textformat")
                Label("Artwork frames, decorative Home shelves, timelines, widget skins and alternate app icons", systemImage: "square.grid.2x2")
                Text("Use these looks in your synced Studio Profiles. Profile sync itself stays free.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Studio Pass")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { await supporterManager.loadProduct() }
        .onChange(of: supporterManager.isSupporter) { _, owned in if owned { dismiss() } }
    }
}

private struct StudioPassShowcase: View {
    private struct Look: Identifiable {
        let skin: StudioSkinID
        let accent: StudioAccentPresetID
        let player: StudioMobilePlayerSkin
        let frame: StudioArtworkFrameStyle
        var id: StudioMobilePlayerSkin { player }

        func settings(oled: Bool) -> MobileStudioSettings {
            MobileStudioSettings(
                look: .init(skin: skin, scheme: player == .daylightPaper ? .light : .dark, accentSource: .preset(accent)),
                listening: .init(mobileStage: player.mappedLegacyStage),
                playerSkin: player, artworkFrame: frame, oledPureBlackAccessibility: oled
            )
        }
    }

    private static let looks = [
        Look(skin: .vinyl, accent: .amber, player: .vinylTurntable, frame: .clean),
        Look(skin: .obsidian, accent: .plum, player: .ultraBlur, frame: .keyline),
        Look(skin: .cobalt, accent: .cobalt, player: .compactStudio, frame: .sleeve),
        Look(skin: .copper, accent: .rosewood, player: .daylightPaper, frame: .floatingPrint)
    ]
    @State private var selection = StudioPassShowcase.looks[0]
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            MobileStagePreview(settings: selection.settings(oled: studio.value.oledPureBlackAccessibility),
                               expanded: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(Self.looks) { look in
                    let selected = selection.id == look.id
                    Button {
                        selection = look
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: selected ? "checkmark.circle.fill" : look.player.systemImage)
                                .foregroundStyle(palette.accentColor)
                            Text(look.player.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? palette.selectionBorder : palette.separator, lineWidth: selected ? 2 : 0.5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
