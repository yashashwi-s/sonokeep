import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - Preview Snapshot Model (100% Real User Library Data)

public struct StartingViewAlbumPreview: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let trackCount: Int
    public let artworkHash: String?
    public let fallbackFilePath: String?

    public init(
        id: String,
        title: String,
        artist: String,
        year: Int?,
        trackCount: Int,
        artworkHash: String?,
        fallbackFilePath: String?
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.year = year
        self.trackCount = trackCount
        self.artworkHash = artworkHash
        self.fallbackFilePath = fallbackFilePath
    }
}

public struct StartingViewSongPreview: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double
    public let trackNumber: Int?
    public let artworkHash: String?
    public let fallbackFilePath: String?

    public init(
        id: UUID,
        title: String,
        artist: String,
        album: String,
        durationSeconds: Double,
        trackNumber: Int?,
        artworkHash: String?,
        fallbackFilePath: String?
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.trackNumber = trackNumber
        self.artworkHash = artworkHash
        self.fallbackFilePath = fallbackFilePath
    }
}

public struct StartingViewPreviewSnapshot: Equatable, Sendable {
    public let albums: [StartingViewAlbumPreview]
    public let songs: [StartingViewSongPreview]
    public let totalAlbumCount: Int
    public let totalTrackCount: Int

    public init(
        albums: [StartingViewAlbumPreview],
        songs: [StartingViewSongPreview],
        totalAlbumCount: Int,
        totalTrackCount: Int
    ) {
        self.albums = albums
        self.songs = songs
        self.totalAlbumCount = totalAlbumCount
        self.totalTrackCount = totalTrackCount
    }

    /// Builds Albums & Songs previews strictly from the user's real loaded library tracks.
    /// Zero fake stock art, zero synthetic songs, zero placeholder metadata.
    public static func build(
        from tracks: [Track],
        totalTrackCountOverride: Int? = nil,
        maxAlbums: Int = 6,
        maxSongs: Int = 6
    ) -> StartingViewPreviewSnapshot {
        let onlineTracks = tracks.filter { !$0.isOffline }
        let sourceTracks = onlineTracks.isEmpty ? tracks : onlineTracks

        var trackByID: [UUID: Track] = [:]
        trackByID.reserveCapacity(sourceTracks.count)
        for track in sourceTracks {
            trackByID[track.id] = track
        }

        let builtAlbums = LibraryDatabase.buildAlbums(from: sourceTracks)
        // Prioritize real albums that have cover artwork so the user's own covers supply the color.
        let prioritizedAlbums = builtAlbums.sorted { lhs, rhs in
            let lhsHasArt = (lhs.artworkHash?.isEmpty == false)
            let rhsHasArt = (rhs.artworkHash?.isEmpty == false)
            if lhsHasArt != rhsHasArt {
                return lhsHasArt && !rhsHasArt
            }
            if lhs.trackCount != rhs.trackCount {
                return lhs.trackCount > rhs.trackCount
            }
            return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
        }

        let albumPreviews: [StartingViewAlbumPreview] = prioritizedAlbums.prefix(maxAlbums).map { summary in
            let representativeTrack = summary.trackIDs.lazy.compactMap { trackByID[$0] }.first {
                !($0.filePath.isEmpty)
            }
            let displayAlbum = summary.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayArtist = summary.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            return StartingViewAlbumPreview(
                id: summary.id,
                title: displayAlbum.isEmpty ? (representativeTrack?.displayTitle ?? "Untitled") : displayAlbum,
                artist: displayArtist.isEmpty ? (representativeTrack?.artistDisplay ?? "Unknown Artist") : displayArtist,
                year: summary.year,
                trackCount: summary.trackCount,
                artworkHash: summary.artworkHash,
                fallbackFilePath: representativeTrack?.filePath
            )
        }

        let songPreviews: [StartingViewSongPreview] = sourceTracks.prefix(maxSongs).map { track in
            StartingViewSongPreview(
                id: track.id,
                title: track.displayTitle,
                artist: track.artistDisplay,
                album: track.album,
                durationSeconds: track.effectiveDurationSeconds,
                trackNumber: track.trackNumber,
                artworkHash: track.artworkHash,
                fallbackFilePath: track.filePath.isEmpty ? nil : track.filePath
            )
        }

        return StartingViewPreviewSnapshot(
            albums: albumPreviews,
            songs: songPreviews,
            totalAlbumCount: builtAlbums.count,
            totalTrackCount: max(sourceTracks.count, totalTrackCountOverride ?? sourceTracks.count)
        )
    }
}

// MARK: - One-Time Starting View Picker Sheet

public struct StartingViewPickerSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var selectedChoice: StartingViewChoice = .albums
    @State private var hoveredChoice: StartingViewChoice? = nil
    @State private var virtualizedSampleTracks: [Track] = []

    public init() {}

    private var previewSourceTracks: [Track] {
        if !appState.allTracks.isEmpty {
            return appState.allTracks
        }
        return virtualizedSampleTracks
    }

    private var snapshot: StartingViewPreviewSnapshot {
        let totalCount = appState.libraryStats.totalTracks > 0
            ? appState.libraryStats.totalTracks
            : previewSourceTracks.count
        return StartingViewPreviewSnapshot.build(
            from: previewSourceTracks,
            totalTrackCountOverride: totalCount
        )
    }

    public var body: some View {
        let snap = snapshot
        VStack(spacing: 0) {
            headerSection
            Divider()

            HStack(alignment: .top, spacing: SKTokens.space16) {
                choiceCard(
                    choice: .albums,
                    title: "Albums",
                    systemImage: "square.grid.2x2",
                    countLabel: "\(snap.totalAlbumCount.formatted()) album\(snap.totalAlbumCount == 1 ? "" : "s")",
                    caption: "Browse cover art and play whole records."
                ) {
                    albumsPreview(snap.albums)
                }

                choiceCard(
                    choice: .songs,
                    title: "Songs",
                    systemImage: "list.bullet",
                    countLabel: "\(snap.totalTrackCount.formatted()) song\(snap.totalTrackCount == 1 ? "" : "s")",
                    caption: "Scan, sort, and filter every track in a table."
                ) {
                    songsPreview(snap.songs)
                }
            }
            .padding(SKTokens.space24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(minWidth: 700, idealWidth: 740, minHeight: 470, idealHeight: 500)
        .background(palette.background)
        .onDisappear {
            if !appState.preferences.hasChosenStartingView {
                appState.dismissStartingViewPicker()
            }
        }
        .task(id: appState.allTracks.isEmpty) {
            guard appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 else { return }
            let sampled = (try? await appState.database.fetchAllTracks(sort: appState.sortSpec, limit: 60, offset: 0)) ?? []
            if !Task.isCancelled {
                virtualizedSampleTracks = sampled
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space4) {
            Text("Choose Your Starting View")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("Previewed with your library. Pick how you want to browse.")
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space16)
        .background(palette.background)
    }

    // MARK: - Interactive Choice Card

    private func choiceCard<Preview: View>(
        choice: StartingViewChoice,
        title: String,
        systemImage: String,
        countLabel: String,
        caption: String,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let isSelected = (selectedChoice == choice)
        let isHovered = (hoveredChoice == choice)
        let borderColor: Color = isSelected
            ? palette.accent
            : (isHovered ? palette.ink.opacity(0.28) : palette.hairline)
        let borderWidth: CGFloat = isSelected
            ? 1.5
            : SKTokens.hairlineWidth(increaseContrast: contrast == .increased)

        return VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack(spacing: SKTokens.space8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(countLabel)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(isSelected ? palette.accent : palette.tertiaryInk)
            }

            preview()
                .frame(maxWidth: .infinity, minHeight: 224, maxHeight: 224, alignment: .topLeading)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )

            Text(caption)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(2)
        }
        .padding(SKTokens.space16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(borderColor, lineWidth: borderWidth)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            hoveredChoice = inside ? choice : (hoveredChoice == choice ? nil : hoveredChoice)
        }
        .onTapGesture(count: 2) {
            selectedChoice = choice
            appState.applyStartingViewChoice(choice)
        }
        .onTapGesture(count: 1) {
            selectedChoice = choice
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(countLabel). \(caption)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    // MARK: - Real Library Albums Preview

    private func albumsPreview(_ albums: [StartingViewAlbumPreview]) -> some View {
        let columnCount = albums.count <= 4 ? 2 : 3
        let artSize: CGFloat = albums.count <= 4 ? 76 : 64
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columnCount)

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(albums) { album in
                VStack(alignment: .leading, spacing: 4) {
                    albumCoverTile(album, size: artSize)
                    Text(album.title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(album.artist)
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(SKTokens.space12)
    }

    @ViewBuilder
    private func albumCoverTile(_ album: StartingViewAlbumPreview, size: CGFloat) -> some View {
        if album.artworkHash != nil || album.fallbackFilePath != nil {
            CachedArtworkView(
                hash: album.artworkHash,
                fallbackPath: album.fallbackFilePath,
                size: size,
                cornerRadius: SKTokens.artworkRadius
            )
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 0.5)
            )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .fill(palette.surface)
                Image(systemName: "opticaldisc")
                    .font(.system(size: size * 0.34, weight: .light))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 0.5)
            )
        }
    }

    // MARK: - Real Library Songs Preview

    private func songsPreview(_ songs: [StartingViewSongPreview]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Title")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Artist")
                    .frame(width: 82, alignment: .leading)
                Text("Album")
                    .frame(width: 78, alignment: .leading)
                Text("Time")
                    .frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(palette.secondaryInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(palette.surface)

            Divider()

            VStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    HStack(spacing: 8) {
                        Text(song.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(song.artist)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: 82, alignment: .leading)

                        Text(song.album)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: 78, alignment: .leading)

                        Text(SonoKeepFormatters.duration(song.durationSeconds))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 31)
                    .background(index.isMultiple(of: 2) ? Color.clear : palette.ink.opacity(0.03))
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: SKTokens.space12) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryInk)
                Text("You can switch anytime in the toolbar or sidebar.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryInk)
            }

            Spacer()

            Button("Not Now") {
                appState.dismissStartingViewPicker()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)

            Button(selectedChoice == .albums ? "Start with Albums" : "Start with Songs") {
                appState.applyStartingViewChoice(selectedChoice)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.preset == .studio ? nil : palette.accent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space12)
        .background(palette.background)
    }
}
