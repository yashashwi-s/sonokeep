import SonoKeepCore
import SwiftUI

public enum MobileCollectionDestination: String, CaseIterable, Hashable, Sendable {
    case focus = "Years & Formats"
    case bookmarks = "Bookmarks"
    case discover = "Sonic Discover"
    case insights = "Insights & Year in Review"
    case masteringAtlas = "Mastering Atlas"
    case heardInFull = "Heard in Full"
    case physicalShelf = "Physical Shelf"

    var title: String { NSLocalizedString(rawValue, comment: "") }

    var icon: String {
        switch self {
        case .focus: "slider.horizontal.3"
        case .bookmarks: "bookmark"
        case .discover: "waveform.path.ecg"
        case .insights: "chart.bar.xaxis"
        case .masteringAtlas: "chart.xyaxis.line"
        case .heardInFull: "record.circle"
        case .physicalShelf: "books.vertical"
        }
    }

    @MainActor @ViewBuilder
    func destination(store: MobileLibraryStore) -> some View {
        switch self {
        case .focus: MobileYearsAndFormatsView(store: store)
        case .bookmarks: MobileBookmarksHubView(store: store)
        case .discover: MobileDiscoverView(store: store)
        case .insights: MobileInsightsAndYearInReviewView(store: store)
        case .masteringAtlas: MobileMasteringAtlasView(store: store)
        case .heardInFull: MobileHeardInFullView(store: store)
        case .physicalShelf: MobilePhysicalShelfView(store: store)
        }
    }
}

public struct MobileLibraryView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)?
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Environment(\.mobileOpenSubsonicStore) private var servers
    @Environment(\.mobileRadioStore) private var radio
    @State private var journalSummary: ListeningJournalSummary?

    public init(
        store: MobileLibraryStore,
        onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)? = nil
    ) {
        self.store = store
        self.onOpenEmptyStateAction = onOpenEmptyStateAction
    }

    public var body: some View {
        MobileList {
            if let errorMessage = store.lastErrorMessage, !errorMessage.isEmpty {
                Section {
                    MobileLibraryErrorBanner(
                        message: errorMessage,
                        onRetry: { Task { await store.reload() } },
                        onDismiss: { store.clearError() }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                ForEach(MobileLibraryCategory.allCases) { category in
                    NavigationLink {
                        MobileLibraryCategoryDestinationView(category: category, store: store)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: category.systemImage)
                                .font(.body)
                                .foregroundStyle(palette.accentColor)
                                .mobileIconColumn(34)
                                .accessibilityHidden(true)

                            Text(category.title)
                                .font(.body)

                            Spacer()

                            let count = store.categoryCount(for: category)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("\(category.title), \(countText(store.categoryCount(for: category), "item"))")
                }
            }

            Section("Explore Your Library") {
                ForEach(MobileCollectionDestination.allCases, id: \.self) { item in
                    NavigationLink {
                        item.destination(store: store)
                    } label: {
                        Label(item.title, systemImage: item.icon)
                    }
                }
            }

            Section("Explore & Streams") {
                NavigationLink {
                    MobileOpenSubsonicView()
                } label: {
                    if let servers {
                        ServerLibraryLabel(servers: servers)
                    } else {
                        ExploreLabel(String(localized: "OpenSubsonic Servers"), icon: "server.rack", detail: "Navidrome, Jellyfin, Gonic")
                    }
                }
                NavigationLink {
                    MobileInternetRadioView()
                } label: {
                    if let radio {
                        RadioLibraryLabel(radio: radio)
                    } else {
                        ExploreLabel(String(localized: "Internet Radio"), icon: "antenna.radiowaves.left.and.right",
                                     detail: String(localized: "Lossless FLAC & Curated Streams"))
                    }
                }
                NavigationLink {
                    MobileListeningJournalView(store: store)
                } label: {
                    let plays = max(store.playHistoryStats.totalPlays, journalSummary?.totalPlays ?? 0)
                    let days = journalSummary?.currentStreakDays ?? 0
                    ExploreLabel(String(localized: "Listening Journal"), icon: "chart.line.uptrend.xyaxis",
                                 detail: plays == 0 ? String(localized: "Everything you play, day by day")
                                     : days < 2 ? countText(plays, "play")
                                     : String(localized: "\(countText(plays, "play")) · \(days)-day streak"))
                }
                .task(id: store.playHistoryStats.totalPlays) {
                    let entries = await store.fetchRecentPlayHistory(limit: 400)
                    guard !Task.isCancelled else { return }
                    let worker = Task.detached(priority: .utility) {
                        ListeningJournalService.summarize(entries)
                    }
                    let computed = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    if !Task.isCancelled { journalSummary = computed }
                }
            }

            if store.hasCompletedInitialLoad && store.isEmpty && !store.isLoading {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No music on this device yet")
                            .font(.headline)
                        Text("Sync from your Mac over Wi-Fi, import local files, or load sample music.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if let onOpenEmptyStateAction {
                            let buttonLayout = dynamicTypeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                : AnyLayout(HStackLayout(spacing: 10))

                            VStack(alignment: .leading, spacing: 10) {
                                buttonLayout {
                                    Button("From Your Mac") {
                                        onOpenEmptyStateAction(.fromMac)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .mobileProminentButtonTint()
                                    .controlSize(.regular)
                                    .mobilePointerHover(.highlight)

                                    Button("From Files") {
                                        onOpenEmptyStateAction(.fromFiles)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                    .mobilePointerHover(.highlight)
                                }

                                Button(wm("flight.title")) {
                                    onOpenEmptyStateAction(.trySampleMusic)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .mobilePointerHover(.highlight)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 6)
                }
            } else {
                let recent = store.recentlyAddedAlbums(limit: 8)
                if !recent.isEmpty {
                    Section("Recently Added") {
                        ForEach(recent) { album in
                            NavigationLink {
                                AlbumDetailView(albumID: album.id, store: store)
                            } label: {
                                HStack(spacing: 12) {
                                    MobileArtworkImage(
                                        artworkHash: album.artworkHash,
                                        trackFilePath: album.artworkFallbackFilePath,
                                        size: 48,
                                        cornerRadius: 6,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 48, height: 48)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.title.shownName)
                                            .font(.body)
                                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                        Text(album.albumArtist.shownName)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                    }
                                }
                            }
                            .mobilePointerHover(.highlight)
                            .songGroupMenu(store: store) { album.tracks }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle("Library")
        .opensSongPages(store: store)
        .refreshable {
            await store.reload()
        }
        .task {
            if !store.hasCompletedInitialLoad && !store.isLoading {
                await store.reload()
            }
        }
    }
}

/// Canonical router mapping any `MobileLibraryCategory` to its destination view.
/// Shared by iPhone `NavigationStack` and iPad `NavigationSplitView` sidebars.
public struct MobileLibraryCategoryDestinationView: View {
    public let category: MobileLibraryCategory
    @ObservedObject private var store: MobileLibraryStore

    public init(category: MobileLibraryCategory, store: MobileLibraryStore) {
        self.category = category
        self.store = store
    }

    public var body: some View {
        switch category {
        case .albums:
            AlbumsGridView(store: store)
        case .artists:
            ArtistsListView(store: store)
        case .songs:
            SongsListView(store: store)
        case .playlists:
            PlaylistsView(store: store)
        case .genres:
            GenresListView(store: store)
        case .composers:
            ComposersListView(store: store)
        case .folders:
            FoldersBrowserView(store: store)
        }
    }
}

// MARK: - Shared Rating Picker Menu (0..5 Stars)

struct MobileStarRatingMenu: View {
    let currentRating: Int
    let onSelectStars: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentStars: Int {
        MobileLibraryFormatting.stars(fromRating: currentRating)
    }

    var body: some View {
        Menu {
            ForEach(1...5, id: \.self) { stars in
                Button {
                    choose(stars)
                } label: {
                    let label = countText(stars, "Star")
                    if currentStars == stars {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
            if currentStars > 0 {
                Divider()
                Button("Clear Rating") {
                    choose(0)
                }
            }
        } label: {
            Label(
                currentStars > 0 ? "Rating (\(currentStars)/5)" : "Rate",
                systemImage: currentStars > 0 ? "star.fill" : "star"
            )
        }
    }

    private func choose(_ stars: Int) {
        onSelectStars(stars)
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion) // most pages show no stars
    }
}

private struct ServerLibraryLabel: View {
    @ObservedObject var servers: MobileOpenSubsonicStore

    var body: some View {
        ExploreLabel(String(localized: "OpenSubsonic Servers"), icon: "server.rack",
                     detail: servers.activeProfile?.name ?? "Navidrome, Jellyfin, Gonic")
    }
}

private struct RadioLibraryLabel: View {
    @ObservedObject var radio: MobileRadioStore

    var body: some View {
        ExploreLabel(String(localized: "Internet Radio"), icon: "antenna.radiowaves.left.and.right",
                     detail: radio.activeStation?.name ?? String(localized: "Lossless FLAC & Curated Streams"))
    }
}

private struct ExploreLabel: View {
    let title: String
    let icon: String
    let detail: String
    @Environment(\.mobileThemePalette) private var palette

    init(_ title: String, icon: String, detail: String) {
        self.title = NSLocalizedString(title, comment: "")
        self.icon = icon
        self.detail = NSLocalizedString(detail, comment: "")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(palette.accentColor).mobileIconColumn(34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}
