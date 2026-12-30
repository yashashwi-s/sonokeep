import SwiftUI
import UIKit
import SonoKeepCore

// MARK: - Shared Listener-Owned Lookbook Artwork Resolver

/// Resolved local album sample used across Living Lookbook cards and Studio Pass showcases
/// so all four collections compare the listener's own music directly (never synthetic clip art).
struct MobileLookbookSample: Equatable {
    let image: UIImage?
    let seed: ArtworkColorSeed?
    let title: String
    let artist: String
    let technicalLine: String
    let sourceKey: String

    static let empty = MobileLookbookSample(
        image: nil,
        seed: nil,
        title: String(localized: "Archival Study"),
        artist: "SonoKeep Reference",
        technicalLine: "FLAC · 24-bit · 96 kHz",
        sourceKey: "empty"
    )

    static func technicalSummary(for track: Track) -> String {
        var parts: [String] = []
        let fmt = track.format.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fmt.isEmpty { parts.append(fmt) }
        if let bitDepth = track.storedBitDepth { parts.append("\(bitDepth)-bit") }
        if track.sampleRate > 0 { parts.append(MobileDesignTokens.formatSampleRate(hz: track.sampleRate)) }
        if let dr = track.dynamicRangeDR, dr > 0 { parts.append("DR\(dr)") }
        return parts.isEmpty ? String(localized: "Lossless Audio") : parts.joined(separator: " · ")
    }

    @MainActor
    static func resolve(
        playback: MobilePlaybackController?,
        library: MobileLibraryStore?
    ) async -> MobileLookbookSample {
        let cache = library?.artworkCache ?? MobileArtworkCache.shared

        // 1. Currently playing album with valid local artwork
        if let track = playback?.currentTrack {
            let liveImg = playback?.currentArtworkImage
            let loadedImg: UIImage?
            if let liveImg {
                loadedImg = liveImg
            } else {
                loadedImg = await cache.loadImage(
                    artworkHash: track.artworkHash,
                    trackFilePath: track.artworkFallbackFilePath,
                    maxPixelSize: 360
                )
            }
            if let img = loadedImg {
                let seed: ArtworkColorSeed?
                if let liveSeed = playback?.artworkSeed {
                    seed = liveSeed
                } else if let cg = img.cgImage {
                    seed = await ArtworkPaletteExtractor.shared.extractPalette(
                        artworkHash: track.artworkHash ?? track.id.uuidString,
                        cgImage: cg,
                        trackTitleHint: track.displayTitle
                    )
                } else {
                    seed = nil
                }
                let albumTitle = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                return MobileLookbookSample(
                    image: img,
                    seed: seed,
                    title: albumTitle.isEmpty ? MobileDesignTokens.trackDisplayTitle(for: track) : albumTitle,
                    artist: MobileDesignTokens.artistDisplayName(for: track),
                    technicalLine: technicalSummary(for: track),
                    sourceKey: "playing:\(track.id.uuidString):\(track.artworkHash ?? "")"
                )
            }
        }

        // 2. Highest-play-count locally available album with artwork, then 3. First available album with artwork
        if let library, !library.groupedAlbums.isEmpty {
            let albumsSnapshot = library.groupedAlbums
            let topCandidates = await Task.detached(priority: .utility) { () -> [GroupedAlbum] in
                guard !Task.isCancelled else { return [] }
                let scored: [(album: GroupedAlbum, plays: Int)] = albumsSnapshot.compactMap { album in
                    let hasArtSource = (album.artworkHash?.isEmpty == false) || (album.tracks.first?.filePath.isEmpty == false)
                    guard hasArtSource else { return nil }
                    let plays = album.tracks.reduce(0) { $0 + $1.playCount }
                    return (album, plays)
                }
                let sorted = scored.sorted { lhs, rhs in
                    if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                    return lhs.album.title.localizedStandardCompare(rhs.album.title) == .orderedAscending
                }
                return Array(sorted.prefix(12).map(\.album))
            }.value

            for album in topCandidates {
                if Task.isCancelled { return .empty }
                if let img = await cache.loadImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.artworkFallbackFilePath,
                    maxPixelSize: 360
                ) {
                    let seed: ArtworkColorSeed?
                    if let cg = img.cgImage {
                        seed = await ArtworkPaletteExtractor.shared.extractPalette(
                            artworkHash: album.artworkHash ?? album.id,
                            cgImage: cg,
                            trackTitleHint: album.title
                        )
                    } else {
                        seed = nil
                    }
                    let tech = album.tracks.first.map(technicalSummary(for:)) ?? (album.isHiRes ? String(localized: "Hi-Res Lossless") : album.isLossless ? String(localized: "Lossless") : String(localized: "Local Library"))
                    return MobileLookbookSample(
                        image: img,
                        seed: seed,
                        title: album.title.shownName,
                        artist: album.albumArtist.shownName,
                        technicalLine: tech,
                        sourceKey: "album:\(album.id):\(album.artworkHash ?? "")"
                    )
                }
            }
        }

        // 4. Empty-library deterministic Swiss geometric sleeve fallback
        return .empty
    }
}

// MARK: - MobileCollectionGallery (Living Lookbook Rail)

/// Responsive horizontal rail of all 4 curated Wave G4 Studio Collections rendered with the listener's
/// own local album artwork (or deterministic Swiss geometric sleeve fallback when the library is empty).
public struct MobileCollectionGallery: View {
    public let onSelectCollection: ((StudioCollectionID) -> Void)?

    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    @State private var measuredWidth: CGFloat = 390
    @State private var sample: MobileLookbookSample = .empty

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    public init(onSelectCollection: ((StudioCollectionID) -> Void)? = nil) {
        self.onSelectCollection = onSelectCollection
    }

    private var activePlayback: MobilePlaybackController? {
        playback ?? studio.playback
    }

    private var artworkResolutionID: String {
        let playingID = activePlayback?.currentTrack?.id.uuidString ?? "none"
        let playingArt = activePlayback?.currentTrack?.artworkHash ?? ""
        let libraryVer = library?.searchIndexVersion ?? 0
        return "\(playingID)|\(playingArt)|\(libraryVer)"
    }

    private var cardWidth: CGFloat {
        let cap: CGFloat = isPad ? 288 : 280
        let maxFitting = max(220, measuredWidth - 32)
        return min(cap, maxFitting)
    }

    private var artworkSlot: CGFloat {
        isPad ? 120 : 112
    }

    private var cardSpacing: CGFloat {
        isPad ? 16 : 12
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: cardSpacing) {
                ForEach(StudioCollectionRecipe.allRecipes) { recipe in
                    collectionCard(recipe)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.width > 100, abs(measuredWidth - geo.size.width) > 1 {
                            measuredWidth = geo.size.width
                        }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        if newWidth > 100, abs(measuredWidth - newWidth) > 1 {
                            measuredWidth = newWidth
                        }
                    }
            }
        )
        .task(id: artworkResolutionID) {
            let resolved = await MobileLookbookSample.resolve(playback: activePlayback, library: library)
            if !Task.isCancelled {
                sample = resolved
            }
        }
    }

    private func collectionCard(_ recipe: StudioCollectionRecipe) -> some View {
        let name = NSLocalizedString(recipe.displayName, comment: "Studio Collection")
        let materials = NSLocalizedString(recipe.materialSummary, comment: "Collection materials")
        let isSelected = recipe.matches(
            appearance: studio.value.look,
            frame: studio.value.artworkFrame
        )
        let isDark = recipe.scheme == .dark
        let resolvedPalette = StudioColorResolver.resolve(
            skin: recipe.skin,
            isDark: isDark,
            accentSource: .preset(recipe.accent),
            scope: .controlsAndSelections,
            artworkMatching: recipe.artworkMatching,
            artworkSeed: sample.seed,
            typographyOverride: recipe.typography,
            accessibility: palette.studio.accessibility,
            themeOverrides: recipe.themeOverrides
        )

        let cardCanvas: Color = {
            if recipe.artworkMatching != .off && !palette.studio.accessibility.reduceTransparency && !palette.studio.accessibility.increaseContrast {
                return resolvedPalette.transportBackground.color
            }
            return resolvedPalette.surfaces.canvas.color
        }()
        let textInk = resolvedPalette.surfaces.text.color
        let detailInk = resolvedPalette.surfaces.detail.color
        let accentInk = resolvedPalette.accent.foreground.color
        let accentFill = resolvedPalette.accent.fill
        let ruleColor = resolvedPalette.surfaces.hairline.color
        let selectionRing = resolvedPalette.accent.ring.color
        let p = 1.0 / max(1.0, displayScale)

        let titleFont: Font = {
            switch recipe.typography {
            case .editorialSerif: return .system(.subheadline, design: .serif, weight: .semibold)
            case .technicalMono:  return .system(.footnote, design: .default, weight: .semibold)
            case .rounded:        return .system(.subheadline, design: .rounded, weight: .semibold)
            case .system:         return .system(.subheadline, design: .default, weight: .semibold)
            }
        }()

        let miniatureLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        return Button {
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            if let onSelectCollection {
                onSelectCollection(recipe.collectionID)
            } else {
                studio.applyCollection(recipe.collectionID)
            }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                // Header strip: catalogue index + selection / preview state
                HStack(spacing: 6) {
                    Text(recipe.catalogueIndex)
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .foregroundStyle(detailInk)
                        .monospacedDigit()

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accentInk)
                            .accessibilityHidden(true)
                    } else if !studio.owned && recipe.isStudioPass {
                        Text("Preview")
                            .font(.system(.caption2, design: .monospaced, weight: .medium))
                            .foregroundStyle(detailInk)
                    }
                }

                // Miniature listening surface: real framed cover beside miniature title, artist & spec
                miniatureLayout {
                    MobileFramedArtwork(
                        style: recipe.artworkFrame,
                        slotSize: artworkSlot,
                        cleanCornerRadius: CGFloat(resolvedPalette.coverCorner.radiusPoints),
                        artworkPrimary: sample.seed?.primary,
                        accentColor: accentFill,
                        isDarkOverride: isDark,
                        inkOverride: resolvedPalette.surfaces.text
                    ) {
                        if let img = sample.image {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                        } else {
                            MobileGeometricSleeveFallback(
                                canvas: resolvedPalette.surfaces.canvas.color,
                                surface: resolvedPalette.surfaces.surface.color,
                                ink: textInk,
                                detail: detailInk,
                                accent: accentFill.color,
                                hairline: ruleColor,
                                catalogueCode: "SK / \(recipe.catalogueIndex.prefix(2))",
                                typography: recipe.typography
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(sample.title)
                            .font(titleFont)
                            .tracking(recipe.collectionID == .braunArchive ? -0.35 : 0)
                            .foregroundStyle(textInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)

                        Text(sample.artist)
                            .font(.caption)
                            .foregroundStyle(detailInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: 2)
                        }

                        Text(sample.technicalLine)
                            .font(.system(.caption2, design: .monospaced, weight: .medium))
                            .foregroundStyle(accentInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Bottom rule followed by collection name and material summary
                Rectangle()
                    .fill(ruleColor)
                    .frame(height: max(p, 0.5))

                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(recipe.displayName))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(textInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    Text(LocalizedStringKey(recipe.materialSummary))
                        .font(.caption)
                        .foregroundStyle(detailInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .padding(16)
            .frame(width: cardWidth, alignment: .leading)
            .frame(minHeight: 184, alignment: .topLeading)
            .background(cardCanvas, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        isSelected ? selectionRing : ruleColor,
                        lineWidth: isSelected ? 2 : max(p, 0.5)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(recipe.catalogueIndex) \(name), \(materials)")
        .accessibilityValue(isSelected ? Text("Selected") : (!studio.owned && recipe.isStudioPass ? Text("Studio Pass Preview") : Text("")))
        .accessibilityHint("Auditions the \(name) collection")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
