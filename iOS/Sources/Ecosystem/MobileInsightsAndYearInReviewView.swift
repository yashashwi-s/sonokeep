import CoreTransferable
import SonoKeepCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Holds one history snapshot for both reports. Expensive reductions run on this
/// actor, so changing periods neither blocks the UI nor re-reads the database.
actor MobileListeningHistory {
    private let events: [PlayHistoryEntry]
    private let tracks: [Track]

    init(database: LibraryDatabase, tracks: [Track]) async throws {
        var rows = try await database.fetchPlayHistory(limit: 500_000)
        if rows.count == 500_000 {
            rows.removeAll()
            try Task.checkCancellation()
            rows = try await database.fetchAllPlayHistory()
        }
        self.events = rows
        self.tracks = tracks
    }

    func insights(_ period: InsightsTimePeriod) throws -> CollectionInsightsReport {
        try Task.checkCancellation()
        return CollectionInsightsAggregator.compute(period: period, playEvents: events, libraryTracks: tracks)
    }

    func yearInReview(_ year: Int) throws -> YearInReviewReport {
        try Task.checkCancellation()
        return YearInReviewService().computeReport(year: year, playEvents: events, libraryTracks: tracks)
    }

    /// In the first weeks of January the new year holds next to nothing, and everybody comes for the one that just
    /// ended. The Mac opens on that one too.
    func yearToOpen(_ year: Int) throws -> Int {
        guard try !yearInReview(year).isUnlocked else { return year }
        return try yearInReview(year - 1).isUnlocked ? year - 1 : year
    }
}

public struct MobileInsightsAndYearInReviewView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Mode { case insights, review }
    private enum Selection: Equatable {
        case insights(ObjectIdentifier, InsightsTimePeriod)
        case review(ObjectIdentifier, Int)
    }
    @State private var mode = Mode.insights
    @State private var tilesWidth: CGFloat = 340
    @State private var period = InsightsTimePeriod.allTime
    @State private var year = Calendar.gregorianHere.component(.year, from: Date())
    @State private var hasChosenYear = false
    @State private var history: MobileListeningHistory?
    @State private var insights: CollectionInsightsReport?
    @State private var review: YearInReviewReport?
    @State private var loadError: String?
    @State private var hasPlays = false
    @State private var retry = 0
    @State private var showingEdition = false
    @State private var heardInFullYearCount = 0
    @State private var heardInFullTotalCount = 0

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var selection: Selection? {
        guard let history, hasPlays else { return nil }
        let source = ObjectIdentifier(history)
        return mode == .insights ? .insights(source, period) : .review(source, year)
    }

    public var body: some View {
        MobileList {
            Section {
                Picker("Report", selection: $mode) {
                    Text("Insights").tag(Mode.insights)
                    Text("Year in Review").tag(Mode.review)
                }
                .mobileSegments()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if let loadError {
                Section {
                    Text(loadError)
                    Button("Try Again") { retry += 1 }
                }
            } else if let insights {
                if !hasPlays {
                    ContentUnavailableView {
                        MobileEmptyTitle("No Completed Plays", systemImage: "headphones")
                    } description: {
                        Text("Play music on your Mac, iPhone or iPad and it is counted here. Your listening history stays on your devices.")
                    }
                } else if mode == .insights {
                    insightsContent(insights)
                } else {
                    reviewContent(years: insights.availableYears)
                }
            } else {
                ProgressView("Reading local listening history…")
            }
        }
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Insights & Year in Review")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingEdition = true } label: {
                    Label("Archive Edition", systemImage: "square.and.arrow.up").frame(minWidth: 44, minHeight: 44)
                }
                .disabled(store.groupedAlbums.isEmpty)
            }
        }
        .sheet(isPresented: $showingEdition) {
            MobileArchiveEditionSheet(albums: store.groupedAlbums, store: store, initialSelection: reviewSelection)
                .mobileSheetTheme()
        }
        .task(id: [store.searchIndexVersion, retry]) { await load() }
        .task(id: selection) { await updateReport() }
        .task(id: year) {
            let fetched = (try? await store.database.fetchHeardInFullCount(year: year)) ?? 0
            guard !Task.isCancelled else { return }
            heardInFullYearCount = fetched
        }
        .refreshable { await load() }
    }

    private var reviewSelection: [String]? {
        guard mode == .review, let review, review.year == year else { return nil }
        return review.topAlbums.compactMap { ranked in
            ranked.trackIDs.lazy.compactMap { store.album(containing: $0)?.id }.first
        }
    }

    private func load() async {
        loadError = nil
        let revision = store.searchIndexVersion
        do {
            let source = try await MobileListeningHistory(database: store.database, tracks: store.tracks)
            let allTimeReport = try await source.insights(.allTime)
            let askedPeriod = period
            let askedYear = year
            let resolvedPeriod: InsightsTimePeriod
            if case let .customYear(y) = period, !allTimeReport.availableYears.contains(y) {
                resolvedPeriod = .allTime
            } else {
                resolvedPeriod = period
            }
            let activeReport = resolvedPeriod == .allTime
                ? allTimeReport
                : try await source.insights(resolvedPeriod)
            let resolvedYear: Int
            if !allTimeReport.availableYears.contains(askedYear) {
                resolvedYear = allTimeReport.availableYears.first ?? askedYear
            } else if history == nil, !hasChosenYear {
                resolvedYear = try await source.yearToOpen(askedYear)
            } else {
                resolvedYear = askedYear
            }
            let totalFull = (try? await store.database.fetchHeardInFullCount(year: nil)) ?? 0
            let yearFull = (try? await store.database.fetchHeardInFullCount(year: resolvedYear)) ?? 0
            guard !Task.isCancelled, store.searchIndexVersion == revision else { return }
            history = source
            hasPlays = allTimeReport.totalPlays > 0
            // Both can be changed while a long history is read again. The new choice stays, and `updateReport` works it out.
            if period == askedPeriod { period = resolvedPeriod }
            if year == askedYear {
                year = resolvedYear
                heardInFullYearCount = yearFull
            }
            insights = activeReport
            review = nil
            heardInFullTotalCount = totalFull
        } catch {
            if !Task.isCancelled { loadError = String(localized: "Couldn’t read local history. \(error.plainText)") }
        }
    }

    private func updateReport() async {
        guard let history, let selection else { return }
        do {
            switch selection {
            case let .insights(_, period):
                guard insights?.period != period else { return }
                let report = try await history.insights(period)
                guard !Task.isCancelled, self.history === history, self.selection == selection else { return }
                insights = report
            case let .review(_, year):
                guard review?.year != year else { return }
                let report = try await history.yearInReview(year)
                let yearFull = (try? await store.database.fetchHeardInFullCount(year: year)) ?? 0
                guard !Task.isCancelled, self.history === history, self.selection == selection else { return }
                review = report
                heardInFullYearCount = yearFull
            }
        } catch {
            if !Task.isCancelled { loadError = error.plainText }
        }
    }

    @ViewBuilder private func insightsContent(_ report: CollectionInsightsReport) -> some View {
        Picker("Listening period", selection: $period) {
            Text("Last 30 Days").tag(InsightsTimePeriod.last30Days)
            Text("This Year").tag(InsightsTimePeriod.thisYear)
            Text("Last Year").tag(InsightsTimePeriod.lastYear)
            Text("All Time").tag(InsightsTimePeriod.allTime)
            ForEach(report.availableYears, id: \.self) { y in
                Text(String(y)).tag(InsightsTimePeriod.customYear(y))
            }
        }
        if report.period != period {
            ProgressView("Updating insights…")
        } else if report.totalPlays == 0 {
            Text("No completed plays in this period. Try another date range.").foregroundStyle(.secondary)
        } else {
            stats(4) {
                stat("Listening Hours", hoursLabel(report.totalListeningHours))
                stat("Completed Plays", report.totalPlays.formatted())
                stat("Unique Artists", report.uniqueArtistsCount.formatted())
                stat("Unique Albums", report.uniqueAlbumsCount.formatted())
            }
            purity(report.purity, dr: report.averageDR14)
            Section("Mastering & Archival Index") {
                NavigationLink {
                    MobileMasteringAtlasView(store: store)
                } label: {
                    Label("Mastering Atlas", systemImage: "chart.xyaxis.line")
                }
                NavigationLink {
                    MobileHeardInFullView(store: store)
                } label: {
                    LabeledContent {
                        Text("\(heardInFullTotalCount)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("Heard in Full Index", systemImage: "record.circle")
                    }
                }
            }
            DisclosureGroup("Listening summary") { Text(report.accessibilitySummary) }
            rankings(artists: report.topArtists, albums: report.topAlbums, tracks: report.topTracks)
        }
    }

    @ViewBuilder private func reviewContent(years: [Int]) -> some View {
        Picker("Year", selection: Binding(get: { year }, set: { year = $0; hasChosenYear = true })) {
            ForEach(years, id: \.self) { y in Text(String(y)).tag(y) }
        }
        if let review, review.year == year {
            stats(5) {
                stat("Listening Hours", hoursLabel(review.totalListeningHours))
                stat("Completed Plays", review.totalPlayCount.formatted())
                stat("Plays vs. \(String(year - 1))", delta(review))
                stat("New Albums", review.newAlbumsAddedCount.formatted())
                stat("Heard in Full", heardInFullYearCount.formatted())
            }
            if review.totalPlayCount == 0 {
                Text("No completed plays in \(String(year)). Choose another year to revisit your listening.")
                    .foregroundStyle(.secondary)
            } else {
                Section("Listening by month") {
                    activity(review.monthlyPlayCounts)
                    LabeledContent("Peak Listening Time", value: review.peakTime ?? "—")
                    LabeledContent("Longest Streak", value: countText(review.longestStreakDays, "day"))
                }
                purity(review.purity, dr: review.averageDR14)
                ReviewCard(report: review, store: store).id(review)
                rankings(artists: review.topArtists, albums: review.topAlbums, tracks: review.topTracks)
                Section("Hidden Gems") {
                    if review.hiddenGems.isEmpty {
                        Text("No standout tracks from rarely played albums yet.").foregroundStyle(.secondary)
                    } else {
                        trackRows(review.hiddenGems)
                    }
                }
                DisclosureGroup("Year summary") { Text(review.accessibilityTextSummary) }
            }
        } else {
            ProgressView("Looking back at \(String(year))…")
        }
    }

    private func delta(_ report: YearInReviewReport) -> String {
        guard let percent = report.playCountDeltaPercent else { return String(localized: "No prior plays") }
        return (percent > 0 ? "+" : "") + number(percent) + "%"
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func hoursLabel(_ hours: Double) -> String {
        hours > 0 && hours < 0.1 ? "<\(number(0.1))" : number(hours)
    }

    /// As many tiles side by side as fit, but never one left alone in the last row when two rows of two work.
    private func stats<Content: View>(_ count: Int, @ViewBuilder content: () -> Content) -> some View {
        let fitting = max(1, Int((tilesWidth + 10) / (typeSize.isAccessibilitySize ? 230 : 140)))
        let columns = count == 4 && fitting == 3 ? 2 : min(count, fitting)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) { content() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tilesWidth = $0 }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }

    private func stat(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(palette.secondaryInk)
            Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(palette.primaryInk)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(12)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func activity(_ counts: [Int]) -> some View {
        let maximum = max(1, counts.max() ?? 1)
        let calendar = Calendar.gregorianHere
        return VStack(alignment: .leading, spacing: 10) {
            Text("Completed plays · peak \(maximum.formatted())").font(.subheadline)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(counts.indices, id: \.self) { index in
                    let count = counts[index]
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(count == 0 ? palette.separator : palette.accentColor)
                            .frame(height: max(2, 112 * CGFloat(count) / CGFloat(maximum)))
                        Text(calendar.veryShortMonthSymbols[index])
                            .font(.caption2).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(calendar.monthSymbols[index])
                    .accessibilityValue("\(count) completed plays")
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: counts)
        }
        .padding(.vertical, 8)
    }

    private func purity(_ breakdown: AudioPurityBreakdown, dr: Double?) -> some View {
        Section {
            if breakdown.totalMatchedPlays == 0 {
                Text("Audio details are unavailable for these plays.").foregroundStyle(.secondary)
            } else {
                purityBar("Lossless", percent: breakdown.losslessPercent)
                purityBar("Hi-Res", percent: breakdown.trueHiResPercent)
                if let dr { LabeledContent("Average DR14", value: number(dr)) }
                DisclosureGroup("Formats") {
                    ForEach(breakdown.formatShares) { share in
                        LabeledContent(share.format.displayName, value: "\(number(share.sharePercent))%")
                    }
                }
            }
        } header: {
            Text("Audio Purity")
        } footer: {
            Text("Based on \(countText(breakdown.totalMatchedPlays, "play")) matched to songs in this library.")
        }
    }

    private func purityBar(_ title: LocalizedStringKey, percent: Double) -> some View {
        VStack(spacing: 6) {
            LabeledContent(title, value: "\(number(percent))%")
            ProgressView(value: percent, total: 100).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func rankings(artists: [YearInReviewArtistItem], albums: [YearInReviewAlbumItem],
                                       tracks: [YearInReviewTrackItem]) -> some View {
        Section("Top Artists") {
            ForEach(artists) { artist in
                let key = AlbumGrouper.normalizeGroupingToken(artist.artist)
                let songs = store.artist(byNormalizedKey: key)?.tracks ?? []
                ranking(artist.artist, subtitle: nil, artwork: artist.artworkHash, count: artist.playCount,
                        hours: artist.listeningHours, songs: songs)
            }
        }
        if !albums.isEmpty {
            Section("Top Albums") {
                ForEach(albums) { album in
                    let release = album.trackIDs.lazy.compactMap { store.album(containing: $0) }.first
                    ranking(album.album, subtitle: album.albumArtist, artwork: album.artworkHash,
                            count: album.playCount, hours: album.listeningHours, songs: release?.tracks ?? [])
                }
            }
        }
        Section("Top Tracks") { trackRows(tracks) }
    }

    private func trackRows(_ rows: [YearInReviewTrackItem]) -> some View {
        ForEach(rows) { item in
            ranking(item.title, subtitle: item.artist, artwork: item.artworkHash,
                    count: item.playCount, hours: item.listeningHours, songs: store.track(by: item.trackID).map { [$0] } ?? [])
        }
    }

    private func ranking(_ title: String, subtitle: String?, artwork: String?,
                         count: Int, hours: Double, songs: [Track]) -> some View {
        let playable = songs.filter { !$0.isOffline && !$0.isCorrupt }
        let coverPath = playable.first(where: { $0.artworkHash == artwork })?.artworkFallbackFilePath
        return Menu {
            Button("Play", systemImage: "play.fill") { store.play(tracks: playable) }
            Button("Play Next", systemImage: "text.insert") { store.playNext(playable) }
            Button("Add to Queue", systemImage: "text.append") { store.addToQueue(playable) }
        } label: {
            HStack(spacing: 12) {
                MobileArtworkImage(artworkHash: artwork, trackFilePath: coverPath,
                                   size: 48, cache: store.artworkCache)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium))
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Color.secondary) }
                    Text("\(countText(count, "play")) · \(hoursLabel(hours)) hours")
                        .font(.caption.monospacedDigit())
                    if playable.isEmpty { Text("Unavailable on this device").font(.caption) }
                }
                Spacer(minLength: 0)
                if !playable.isEmpty { Image(systemName: "ellipsis.circle").foregroundStyle(palette.accentColor) }
            }
            .foregroundStyle(palette.primaryInk)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .disabled(playable.isEmpty)
    }
}

private struct ReviewPNG: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (card: ReviewPNG) in card.data }
            .suggestedFileName("SonoKeep Year in Review.png")
    }
}

private struct ReviewCard: View {
    let report: YearInReviewReport
    let store: MobileLibraryStore
    @State private var options = YearInReviewCardOptions(hideTrackTitles: true)
    @State private var rendered: RenderedCard?
    @State private var failed = false
    @State private var renderer = LocalCardRenderer()

    var body: some View {
        Section {
            Picker("Theme", selection: $options.theme) {
                Text("Paper").tag(YearInReviewCardTheme.braunPaper)
                Text("Graphite").tag(YearInReviewCardTheme.braunGraphite)
                Text("Monochrome").tag(YearInReviewCardTheme.studioMono)
            }
            Picker("Size", selection: $options.preset) {
                Text("Square").tag(YearInReviewCardPreset.square1200x1200)
                Text("Story").tag(YearInReviewCardPreset.story1080x1920)
                Text("Wide").tag(YearInReviewCardPreset.wide1600x900)
            }
            .pickerStyle(.segmented)
            Toggle("Hide Track Titles", isOn: $options.hideTrackTitles)

            VStack(spacing: 12) {
                // Never offer a stale PNG while a new privacy setting or size renders.
                if let rendered, rendered.options == options {
                    let image = Image(uiImage: rendered.image)
                    image.resizable().scaledToFit().frame(maxHeight: 420)
                        .accessibilityLabel(report.accessibilityTextSummary)
                    ShareLink(item: ReviewPNG(data: rendered.data),
                              preview: SharePreview("SonoKeep \(String(report.year))", image: image)) {
                        Label("Share Card", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                } else if failed {
                    Text("Couldn’t create a card. Try another size or theme.")
                } else {
                    ProgressView("Rendering on this device…")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .task(id: options) {
                guard rendered?.options != options else { return }
                failed = false
                let requested = options
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                var paths = [String: String]()
                for album in report.topAlbums.prefix(4) {
                    guard let hash = album.artworkHash else { continue }
                    paths[hash] = album.trackIDs.lazy.compactMap { store.track(by: $0) }
                        .first(where: { $0.artworkHash == hash })?.filePath
                }
                let card = await renderer.render(report, options: requested, cache: store.artworkCache, paths: paths)
                guard !Task.isCancelled, requested == options else { return }
                rendered = card
                failed = card == nil
            }
        } header: {
            Text("Share your year")
        } footer: {
            Text("Created on this device. Artist names and album covers remain visible when track titles are hidden.")
        }
    }
}

private struct RenderedCard: Sendable {
    let options: YearInReviewCardOptions
    let data: Data
    let image: UIImage
}

private actor LocalCardRenderer {
    func render(_ report: YearInReviewReport, options: YearInReviewCardOptions,
                cache: MobileArtworkCache, paths: [String: String]) async -> RenderedCard? {
        var artwork = [String: Data]()
        for album in report.topAlbums.prefix(4) {
            if Task.isCancelled { return nil }
            guard let hash = album.artworkHash, !hash.isEmpty, artwork[hash] == nil else { continue }
            artwork[hash] = await cache.loadOriginalData(artworkHash: hash, trackFilePath: paths[hash])
        }
        guard !Task.isCancelled, let data = YearInReviewCardRenderer.renderPNGData(
            report: report, options: options, artworkDataByHash: artwork
        ), let image = UIImage(data: data) else { return nil }
        return RenderedCard(options: options, data: data, image: image)
    }
}
