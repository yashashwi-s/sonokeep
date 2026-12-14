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
                Label("Cosmetics Only · All Playback, EQ, Sync & Library Features Free Forever",
                      systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Text("Try a look here without changing your settings. Studio Pass also includes typography, Home shelf styles and alternate app icons.")
            }

            Section {
                Text("One-time purchase. No subscription. Previous Supporter purchases include Studio Pass.")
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

            Section("What syncs") {
                Text("Wi-Fi sync with a paired Mac can share appearance settings such as your skin and accent. Player stages, layouts and app icons stay on this device.")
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
        let stage: StudioMobileStage
        let dark: Bool
        var id: StudioSkinID { skin }
        var colors: ResolvedStudioPalette {
            MobileDesignTokens.resolve(.init(skin: skin, accentSource: .preset(accent)), dark: dark)
        }
    }

    private static let looks: [Look] = [
        Look(skin: .vinyl, accent: .rosewood, stage: .vinylDisc, dark: false),
        Look(skin: .cobalt, accent: .amber, stage: .technicalConsole, dark: true),
        Look(skin: .sage, accent: .sage, stage: .fullBleedArtwork, dark: false)
    ]
    private static let cover = UIImage(data: SampleMusicGenerator.renderCoverArtworkPNG(width: 360, height: 360))
    @State private var selection = StudioPassShowcase.looks[0]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let colors = selection.colors
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                stagePreview(colors)
                    .accessibilityHidden(true)
                Text(SampleMusicGenerator.albumTitle)
                    .font(.headline)
                Text(SampleMusicGenerator.albumArtist)
                    .font(.caption)
                    .foregroundStyle(colors.surfaces.detail.color)
                ProgressView(value: 0.38)
                    .tint(colors.accent.foreground.color)
                    .accessibilityHidden(true)
                    .padding(.horizontal)
                Text("\(selection.accent.displayName) · \(selection.stage.displayName)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(colors.accent.foreground.color)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(colors.surfaces.text.color)
            .background(colors.surfaces.canvas.color, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .combine)

            layout {
                ForEach(Self.looks) { look in
                    let selected = selection.id == look.id
                    let swatch = look.colors
                    Button {
                        selection = look
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
                                .foregroundStyle(swatch.accent.foreground.color)
                            Text(look.skin.shortName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(swatch.surfaces.text.color)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget)
                        .background(swatch.surfaces.canvas.color, in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(swatch.accent.foreground.color, lineWidth: selected ? 2 : 0.5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(look.skin.displayName), \(look.accent.displayName) accent, \(look.stage.displayName) stage")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private func stagePreview(_ colors: ResolvedStudioPalette) -> some View {
        if let cover = Self.cover {
            let art = Image(uiImage: cover).resizable().scaledToFill()
            switch selection.stage {
            case .vinylDisc:
                ZStack {
                    Circle().fill(Color(white: 0.09))
                    ForEach(1...5, id: \.self) { ring in
                        Circle().stroke(Color.white.opacity(0.2), lineWidth: 0.6)
                            .padding(CGFloat(ring) * 5)
                    }
                    art.frame(width: 72, height: 72).clipShape(Circle())
                    Circle().fill(colors.surfaces.canvas.color).frame(width: 10, height: 10)
                }
                .frame(width: 136, height: 136)
            case .technicalConsole:
                HStack {
                    art.frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 8))
                    Text("WAV\n16-bit\n44.1 kHz").font(.caption.monospaced())
                }
                .padding(12)
                .background(colors.surfaces.surface.color, in: RoundedRectangle(cornerRadius: 12))
                .frame(minHeight: 136)
            default:
                Color.clear.frame(height: 136).overlay { art }.clipped()
            }
        }
    }
}
