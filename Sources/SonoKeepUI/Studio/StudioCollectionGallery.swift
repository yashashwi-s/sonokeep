import AppKit
import SwiftUI
import SonoKeepCore

/// Horizontal Living Lookbook rail presenting all 4 curated Studio Collections
/// using the listener's real local album artwork for direct side-by-side comparison.
public struct StudioCollectionGallery: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    @State private var sampleTrack: Track?
    @State private var sampleImage: NSImage?
    @State private var sampleSeed: ArtworkColorSeed?

    public init() {}

    private var sourceTriggerKey: String {
        "\(state.currentTrack?.id.uuidString ?? "none")-\(state.currentTrack?.artworkHash ?? "")-\(state.libraryDataRevision)-\(state.artworkCacheRevision)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Collections")
                    .font(.headline)
                Spacer()
                if !state.hasStudioPassEntitlement {
                    Text("Studio Pass · Live Preview")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(StudioCollectionRecipe.allRecipes) { recipe in
                        collectionCard(recipe)
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }
        }
        .task(id: sourceTriggerKey) {
            await resolveLookbookArtwork()
        }
    }

    private func collectionCard(_ recipe: StudioCollectionRecipe) -> some View {
        let isDark = recipe.scheme == .dark
        let resolved = StudioColorResolver.resolve(
            skin: recipe.skin,
            isDark: isDark,
            accentSource: .preset(recipe.accent),
            artworkMatching: recipe.artworkMatching,
            artworkSeed: sampleSeed,
            typographyOverride: recipe.typography,
            themeOverrides: recipe.themeOverrides
        )
        let isSelected = recipe.matches(
            appearance: state.studioAppearance,
            frame: state.studioArtworkFrame
        )
        let px = CGFloat(1.0 / max(1.0, displayScale))
        let surfaceBg = recipe.artworkMatching == .fullAtmosphere
            ? resolved.transportBackground.color
            : resolved.surfaces.canvas.color
        let titleFont: Font = {
            switch recipe.typography {
            case .editorialSerif: return .system(size: 12.5, weight: .semibold, design: .serif)
            case .technicalMono: return .system(size: 12, weight: .semibold, design: .default)
            case .rounded: return .system(size: 12.5, weight: .semibold, design: .rounded)
            case .system: return .system(size: 12.5, weight: .semibold, design: .default)
            }
        }()

        let trackTitle = sampleTrack?.displayTitle ?? "Archival Study"
        let trackArtist = (sampleTrack?.artistDisplay.isEmpty == false) ? (sampleTrack?.artistDisplay ?? "SonoKeep") : "SonoKeep"
        let technicalLine: String = {
            if let track = sampleTrack {
                let fmt = track.format.displayName
                if track.sampleRate > 0 {
                    let khz = Double(track.sampleRate) / 1000.0
                    let rateStr = khz.truncatingRemainder(dividingBy: 1) == 0
                        ? "\(Int(khz))k"
                        : String(format: "%.1fk", khz)
                    return track.storedBitDepth.map { "\(fmt) · \($0)/\(rateStr)" } ?? "\(fmt) · \(rateStr)"
                }
                return fmt
            }
            return "FLAC · 24/96k"
        }()

        return Button {
            state.applyCollection(recipe.collectionID)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Text(recipe.catalogueIndex)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(resolved.surfaces.detail.color)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(resolved.accent.foreground.color)
                            .accessibilityHidden(true)
                    }
                }

                HStack(alignment: .center, spacing: 11) {
                    StudioFramedArtwork(
                        style: recipe.artworkFrame,
                        size: 104,
                        cleanCornerRadius: CGFloat(resolved.coverCorner.radiusPoints),
                        artworkPrimaryColor: sampleSeed?.primary,
                        accentColor: resolved.accent.fill
                    ) {
                        if let sampleImage {
                            Image(nsImage: sampleImage)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fill)
                        } else {
                            StudioGeometricSleeveFallback(
                                recipe: recipe,
                                size: 104,
                                catalogueCode: "SK / 01"
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(trackTitle)
                            .font(titleFont)
                            .foregroundStyle(resolved.surfaces.text.color)
                            .lineLimit(2)
                        Text(trackArtist)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(resolved.accent.foreground.color)
                            .lineLimit(1)
                        Text(technicalLine)
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(resolved.surfaces.detail.color)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Rectangle()
                    .fill(resolved.surfaces.hairline.color)
                    .frame(height: px)

                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(recipe.displayName))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(resolved.surfaces.text.color)
                        .lineLimit(1)
                    Text(recipe.materialSummary)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(resolved.surfaces.detail.color)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(width: 248, alignment: .leading)
            .frame(minHeight: 164, alignment: .topLeading)
            .background(surfaceBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isSelected ? palette.selectionBorder : resolved.surfaces.hairline.color,
                        lineWidth: isSelected ? 2 : max(px, 0.75)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(recipe.displayName) — \(recipe.tagline)")
        .accessibilityLabel("\(recipe.catalogueIndex) \(recipe.displayName), \(recipe.materialSummary)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Resolves listener-owned local artwork once asynchronously:
    /// 1. Currently playing album with valid local artwork
    /// 2. Highest-play-count locally available album with artwork
    /// 3. First available artwork from loaded library
    /// 4. Deterministic geometric sleeve fallback
    private func resolveLookbookArtwork() async {
        var candidates: [Track] = []
        if let current = state.currentTrack, !current.isOffline,
           let hash = current.artworkHash, !hash.isEmpty {
            candidates.append(current)
        }

        if !state.allTracks.isEmpty {
            let localWithArt = state.allTracks.filter {
                !$0.isOffline && ($0.artworkHash?.isEmpty == false)
            }
            if let mostPlayed = localWithArt
                .filter({ $0.playCount > 0 })
                .max(by: { $0.playCount < $1.playCount }) {
                if !candidates.contains(where: { $0.id == mostPlayed.id }) {
                    candidates.append(mostPlayed)
                }
            }
            if let first = localWithArt.first,
               !candidates.contains(where: { $0.id == first.id }) {
                candidates.append(first)
            }
        } else {
            let topPlayed = (try? await state.database.fetchAllTracks(
                sort: TrackSortSpec(field: "playCount", ascending: false),
                limit: 32
            )) ?? []
            if let hit = topPlayed.first(where: { !$0.isOffline && ($0.artworkHash?.isEmpty == false) }),
               !candidates.contains(where: { $0.id == hit.id }) {
                candidates.append(hit)
            }
            if candidates.isEmpty {
                let recent = (try? await state.database.fetchAllTracks(
                    sort: TrackSortSpec(field: "dateAdded", ascending: false),
                    limit: 32
                )) ?? []
                if let hit = recent.first(where: { !$0.isOffline && ($0.artworkHash?.isEmpty == false) }) {
                    candidates.append(hit)
                }
            }
        }

        for candidate in candidates {
            guard !Task.isCancelled, let hash = candidate.artworkHash, !hash.isEmpty else { continue }
            if let loaded = await state.artworkCache.loadThumbnail(
                hash: hash,
                maxPixelSize: 384,
                database: state.database,
                fallbackFilePath: candidate.filePath,
                cacheRawData: true
            ) {
                guard !Task.isCancelled else { return }
                sampleTrack = candidate
                sampleImage = loaded
                if candidate.id == state.currentTrack?.id, let existingSeed = state.activeArtworkSeed {
                    sampleSeed = existingSeed
                } else if let raw = state.artworkCache.cachedRawData(hash: hash) {
                    let extracted = await ArtworkPaletteExtractor.shared.extractPalette(
                        artworkHash: hash,
                        imageData: raw,
                        trackTitleHint: candidate.displayTitle
                    )
                    if !Task.isCancelled {
                        sampleSeed = extracted
                    }
                }
                return
            }
        }

        if !Task.isCancelled {
            sampleTrack = state.currentTrack
            sampleImage = nil
            sampleSeed = nil
        }
    }
}
