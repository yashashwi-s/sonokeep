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
        totalAlbumCountOverride: Int? = nil,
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
                title: displayAlbum.isEmpty ? (representativeTrack?.displayTitle ?? String(localized: "Untitled")) : GroupedNames.shown(displayAlbum),
                artist: displayArtist.isEmpty ? (representativeTrack?.artistDisplay ?? String(localized: "Unknown Artist")) : GroupedNames.shown(displayArtist),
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
            totalAlbumCount: max(builtAlbums.count, totalAlbumCountOverride ?? 0),
            totalTrackCount: max(sourceTracks.count, totalTrackCountOverride ?? sourceTracks.count)
        )
    }

    /// M6: Allows at most one follow-up snapshot refresh if the initial snapshot captured fewer than 4 albums
    /// while more tracks arrived during an active scan; never refreshes on hover or subsequent scan ticks.
    public static func shouldRefreshSnapshot(
        current: StartingViewPreviewSnapshot?,
        incomingTrackCount: Int,
        hasRefreshedOnce: Bool
    ) -> Bool {
        guard incomingTrackCount > 0 else { return false }
        guard let current else { return true }
        guard !hasRefreshedOnce else { return false }
        return current.albums.count < 4 && incomingTrackCount > current.totalTrackCount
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
    @State private var capturedSnapshot: StartingViewPreviewSnapshot? = nil
    @State private var hasRefreshedInitialSnapshot: Bool = false
    @State private var snapshotBuildTask: Task<Void, Never>? = nil
    @FocusState private var focusedChoice: StartingViewChoice?

    public init() {}

    private var emptySnapshot: StartingViewPreviewSnapshot {
        StartingViewPreviewSnapshot(albums: [], songs: [], totalAlbumCount: 0, totalTrackCount: 0)
    }

    private var previewHeight: CGFloat {
        switch textSize {
        case .compact: return 216
        case .standard: return 228
        case .large: return 256
        case .extraLarge: return 284
        }
    }

    private func captureSnapshot(from tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        let totalCount = appState.libraryStats.totalTracks > 0
            ? appState.libraryStats.totalTracks
            : tracks.count
        // The songs of a large library are only a sample here, and so are their albums.
        let albumCount = totalCount > tracks.count ? appState.libraryStats.totalAlbums : nil
        let hadInitial = (capturedSnapshot != nil)
        snapshotBuildTask?.cancel()
        snapshotBuildTask = nil

        if tracks.count <= 2_000 {
            capturedSnapshot = StartingViewPreviewSnapshot.build(
                from: tracks,
                totalTrackCountOverride: totalCount,
                totalAlbumCountOverride: albumCount
            )
            if hadInitial {
                hasRefreshedInitialSnapshot = true
            }
            return
        }

        let tracksCopy = tracks
        snapshotBuildTask = Task {
            let built = await Task.detached(priority: .userInitiated) {
                StartingViewPreviewSnapshot.build(
                    from: tracksCopy,
                    totalTrackCountOverride: totalCount,
                    totalAlbumCountOverride: albumCount
                )
            }.value
            guard !Task.isCancelled else { return }
            capturedSnapshot = built
            if hadInitial {
                hasRefreshedInitialSnapshot = true
            }
        }
    }

    public var body: some View {
        let snap = capturedSnapshot ?? emptySnapshot
        VStack(spacing: 0) {
            headerSection
            Divider()

            HStack(alignment: .top, spacing: SKTokens.space16) {
                choiceCard(
                    choice: .albums,
                    title: String(localized: "Albums"),
                    systemImage: "square.grid.2x2",
                    countLabel: countText(snap.totalAlbumCount, "album"),
                    caption: String(localized: "Browse cover art and play whole records.")
                ) {
                    albumsPreview(snap.albums)
                }

                choiceCard(
                    choice: .songs,
                    title: String(localized: "Songs"),
                    systemImage: "list.bullet",
                    countLabel: countText(snap.totalTrackCount, "song"),
                    caption: String(localized: "Scan, sort, and filter every track in a table.")
                ) {
                    songsPreview(snap.songs)
                }
            }
            .padding(SKTokens.space24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(minWidth: 700, idealWidth: 740, minHeight: previewHeight + 250, idealHeight: previewHeight + 280)
        .background(palette.background)
        .onDisappear {
            snapshotBuildTask?.cancel()
            snapshotBuildTask = nil
        }
        .onKeyPressIfAvailable(.leftArrow) {
            selectedChoice = .albums
            focusedChoice = .albums
            return .handled
        }
        .onKeyPressIfAvailable(.rightArrow) {
            selectedChoice = .songs
            focusedChoice = .songs
            return .handled
        }
        .onAppear {
            focusedChoice = selectedChoice
            if capturedSnapshot == nil && !appState.allTracks.isEmpty {
                captureSnapshot(from: appState.allTracks)
            }
        }
        .onChange(of: appState.allTracks.count) { _, newCount in
            if StartingViewPreviewSnapshot.shouldRefreshSnapshot(
                current: capturedSnapshot,
                incomingTrackCount: newCount,
                hasRefreshedOnce: hasRefreshedInitialSnapshot
            ) {
                captureSnapshot(from: appState.allTracks)
            }
        }
        .task(id: appState.allTracks.isEmpty) {
            guard appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 else { return }
            guard capturedSnapshot == nil else { return }
            let sampled = (try? await appState.database.fetchAllTracks(sort: appState.sortSpec, limit: 60, offset: 0)) ?? []
            if !Task.isCancelled && !sampled.isEmpty {
                captureSnapshot(from: sampled)
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space4) {
            Text("Choose Your Starting View")
                .font(.system(size: textSize.bodyFontSize + 3, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("Previewed with your library. Pick how you want to browse.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space16)
        .background(palette.background)
    }

    // MARK: - Interactive Choice Card (Flat Native Card + Artwork)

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
        let hairline = SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
        let borderColor: Color = isSelected
            ? palette.accent
            : (isHovered ? palette.ink.opacity(0.28) : palette.hairline)
        let borderWidth: CGFloat = isSelected ? 1.5 : hairline

        return Button {
            selectedChoice = choice
            focusedChoice = choice
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: SKTokens.space8) {
                    Image(systemName: systemImage)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                    Text(title)
                        .font(.system(size: textSize.bodyFontSize + 1, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(countLabel)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: textSize.bodyFontSize + 2, weight: .regular))
                        .foregroundStyle(isSelected ? palette.accent : palette.tertiaryInk)
                }
                .padding(.horizontal, SKTokens.space16)
                .padding(.vertical, SKTokens.space12)

                Divider()

                preview()
                    .frame(maxWidth: .infinity, minHeight: previewHeight, maxHeight: previewHeight, alignment: .topLeading)
                    .clipped()
                    .background(palette.background.opacity(0.55))

                Divider()

                Text(caption)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(2)
                    .padding(.horizontal, SKTokens.space16)
                    .padding(.vertical, SKTokens.space12)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: borderWidth)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedChoice, equals: choice)
        .onHover { inside in
            hoveredChoice = inside ? choice : (hoveredChoice == choice ? nil : hoveredChoice)
        }
        .accessibilityLabel("\(title), \(countLabel). \(caption)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(album.artist)
                        .font(.system(size: max(10, textSize.captionFontSize - 1)))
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
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .fill(palette.surface)
                Image(systemName: "opticaldisc")
                    .font(.system(size: size * 0.34, weight: .light))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .frame(width: size, height: size)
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
                    .fixedSize()
                    .frame(width: 36, alignment: .trailing)
            }
            .font(.system(size: max(10, textSize.captionFontSize - 1), weight: .semibold))
            .foregroundStyle(palette.secondaryInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.surface)

            Divider()

            VStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    HStack(spacing: 8) {
                        Text(song.title)
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(song.artist)
                            .font(.system(size: max(10, textSize.captionFontSize - 0.5)))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: 82, alignment: .leading)

                        Text(song.album)
                            .font(.system(size: max(10, textSize.captionFontSize - 0.5)))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: 78, alignment: .leading)

                        Text(SonoKeepFormatters.duration(song.durationSeconds))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minWidth: 36, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: max(28, textSize.bodyFontSize + 18))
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
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                Text("You can switch anytime in the toolbar or sidebar.")
                    .font(SKTokens.captionFont(textSize))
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
            .tint(palette.buttonTint)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space12)
        .background(palette.background)
    }
}
