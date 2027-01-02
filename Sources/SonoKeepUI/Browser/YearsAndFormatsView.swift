import SwiftUI
import SonoKeepCore

// MARK: - YearsAndDecadesView

public struct YearsAndDecadesView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private struct DecadeBucket: Identifiable, Hashable, Sendable {
        let decade: Int? // nil = Unknown
        let label: String
        let trackCount: Int
        var id: String { label }
    }

    private struct YearBucket: Identifiable, Hashable, Sendable {
        let year: Int
        let trackCount: Int
        var id: Int { year }
    }

    private struct FilterKey: Equatable {
        let token: TrackCollectionToken
        let selectedDecade: Int?
        let showUnknownOnly: Bool
        let selectedYear: Int?
    }

    @State private var selectedDecade: Int? = nil
    @State private var showUnknownOnly: Bool = false
    @State private var selectedYear: Int? = nil

    @State private var decadeBuckets: [DecadeBucket] = []
    @State private var allYearCounts: [Int: Int] = [:]
    @State private var yearBuckets: [YearBucket] = []
    @State private var maxYearCount: Int = 1
    @State private var filteredTracks: [Track] = []
    @State private var filteredTracksRevision: Int = 0
    @State private var isFiltering: Bool = false
    @State private var histogramTask: Task<Void, Never>?
    @State private var filterTask: Task<Void, Never>?
    @State private var playTask: Task<Void, Never>?

    public init() {}

    private var hasYearFilter: Bool {
        selectedDecade != nil || showUnknownOnly || selectedYear != nil
    }

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    private var filterKey: FilterKey {
        FilterKey(
            token: tracksToken,
            selectedDecade: selectedDecade,
            showUnknownOnly: showUnknownOnly,
            selectedYear: selectedYear
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                // Decade Selector Row + Play Action
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            filterButton(
                                label: String(localized: "All Years"),
                                count: appState.effectiveDisplayedTrackCount,
                                isSelected: !hasYearFilter
                            ) {
                                selectedDecade = nil
                                showUnknownOnly = false
                                selectedYear = nil
                            }

                            ForEach(decadeBuckets) { bucket in
                                let isSelected: Bool = {
                                    if bucket.decade == nil { return showUnknownOnly }
                                    return selectedDecade == bucket.decade && !showUnknownOnly
                                }()
                                filterButton(label: bucket.label, count: bucket.trackCount, isSelected: isSelected) {
                                    selectedYear = nil
                                    if let d = bucket.decade {
                                        showUnknownOnly = false
                                        selectedDecade = (selectedDecade == d) ? nil : d
                                    } else {
                                        selectedDecade = nil
                                        showUnknownOnly.toggle()
                                    }
                                }
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    let playCount = hasYearFilter ? filteredTracks.count : appState.effectiveDisplayedTrackCount
                    Button {
                        playTask?.cancel()
                        playTask = Task {
                            if !hasYearFilter {
                                let source = appState.displayedTracks
                                if source.isEmpty && appState.isVirtualizedLibraryMode {
                                    let sort = appState.virtualizedActiveSortSpec
                                    let query = appState.searchQuery
                                    let sourceID = appState.virtualizedActiveSourceID
                                    if let page = try? await appState.virtualizedTrackStore.prefetchPage(
                                        pageIndex: 0,
                                        sort: sort,
                                        query: query,
                                        sourceID: sourceID,
                                        virtualTags: appState.virtualTags
                                    ), let first = page.first, !Task.isCancelled {
                                        await appState.playTrackFromVirtualizedTable(id: first.id, sort: sort, query: query, sourceID: sourceID)
                                    }
                                } else {
                                    await appState.playTracks(source)
                                }
                            } else {
                                await appState.playTracks(filteredTracks)
                            }
                        }
                    } label: {
                        Label("Play (\(playCount))", systemImage: "play.fill")
                    }
                    .buttonStyle(StudioPrimaryButton())
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(playCount == 0)
                }
                .measuredOnce()

                // Interactive Year Distribution Histogram (isolated hover state prevents TrackTableView body invalidations)
                if !showUnknownOnly && !yearBuckets.isEmpty {
                    YearHistogramChartView(
                        chartHeading: chartHeading,
                        yearBuckets: yearBuckets.map { ($0.year, $0.trackCount) },
                        allYearCounts: allYearCounts,
                        maxYearCount: maxYearCount,
                        selectedYear: $selectedYear
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.background)
            .heightOfItsOwn()

            Divider()
            TrackTableView(
                tracks: hasYearFilter ? filteredTracks : nil,
                customTracksRevision: hasYearFilter ? filteredTracksRevision : nil
            )
            .overlay {
                if appState.searchHidesAllSongs {
                    NothingFoundView().background(palette.background)
                } else if !isFiltering && !appState.isHydratingLargeLibrary && hasYearFilter && filteredTracks.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text("No Matching Tracks")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Button("Clear Filter") {
                            selectedDecade = nil
                            showUnknownOnly = false
                            selectedYear = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                }
            }
        }
        .onAppear {
            rebuildHistograms()
            rebuildFilteredTracks()
        }
        .task {
            if appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 {
                await appState.ensureAllTracksHydratedIfNeeded()
                guard !Task.isCancelled else { return }
                rebuildHistograms()
                rebuildFilteredTracks()
            }
        }
        .onChange(of: tracksToken) { _, _ in
            rebuildHistograms()
        }
        .onChange(of: selectedDecade) { _, _ in
            rebuildVisibleYears()
        }
        .onChange(of: filterKey) { _, _ in
            rebuildFilteredTracks()
        }
        .onDisappear {
            LongLists.letGo(filteredTracks)
            histogramTask?.cancel()
            filterTask?.cancel()
            playTask?.cancel()
        }
    }

    private var chartHeading: String {
        if let dec = selectedDecade {
            return String(localized: "Tracks by Year · \(String(dec))s")
        }
        return String(localized: "Tracks by Year")
    }

    private func filterButton(label: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let selectedFg = palette.ink
        let selectedBg = palette.chosenFill
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                    .font(SKTokens.captionFont(textSize, weight: isSelected ? .medium : .regular))
                Text("\(count)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(isSelected ? selectedFg.opacity(0.82) : palette.secondaryInk)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isSelected ? selectedBg : palette.surface,
                in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
            )
            .foregroundStyle(isSelected ? selectedFg : palette.ink)
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .strokeBorder(isSelected ? Color.clear : palette.hairline, lineWidth: SKTokens.hairlineWidth())
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(countText(count, "track"))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Cached Single-Pass Computations

    private func rebuildHistograms() {
        histogramTask?.cancel()
        histogramTask = nil

        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            let (decades, yearCounts) = Self.computeYearHistograms(tracks)
            self.decadeBuckets = decades
            self.allYearCounts = yearCounts
            rebuildVisibleYears()
            return
        }

        histogramTask = Task.detached(priority: .userInitiated) {
            let (decades, yearCounts) = Self.computeYearHistograms(tracks)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.decadeBuckets = decades
                self.allYearCounts = yearCounts
                self.rebuildVisibleYears()
            }
        }
    }

    private nonisolated static func computeYearHistograms(_ tracks: [Track]) -> ([DecadeBucket], [Int: Int]) {
        var decadeCounts: [Int: Int] = [:]
        var yearCounts: [Int: Int] = [:]
        var unknownCount = 0

        for track in tracks {
            if let y = track.year, y > 0 {
                let d = (y / 10) * 10
                decadeCounts[d, default: 0] += 1
                yearCounts[y, default: 0] += 1
            } else {
                unknownCount += 1
            }
        }

        var decades = decadeCounts.keys.sorted().map { d in
            DecadeBucket(decade: d, label: decadeText(d), trackCount: decadeCounts[d] ?? 0)
        }
        if unknownCount > 0 {
            decades.append(DecadeBucket(decade: nil, label: String(localized: "Unknown"), trackCount: unknownCount))
        }
        return (decades, yearCounts)
    }

    private func rebuildVisibleYears() {
        let dec = selectedDecade
        var buckets: [YearBucket] = []
        var peak = 1
        for y in allYearCounts.keys.sorted() {
            if let dec, (y / 10) * 10 != dec { continue }
            let c = allYearCounts[y] ?? 0
            if c > peak { peak = c }
            buckets.append(YearBucket(year: y, trackCount: c))
        }
        self.yearBuckets = buckets
        self.maxYearCount = peak
    }

    private func rebuildFilteredTracks() {
        filterTask?.cancel()
        filterTask = nil

        let tracks = appState.displayedTracks
        let unknownOnly = showUnknownOnly
        let selYear = selectedYear
        let selDecade = selectedDecade

        if !unknownOnly && selYear == nil && selDecade == nil {
            if !filteredTracks.isEmpty {
                LongLists.letGo(filteredTracks)
                filteredTracks = []
                filteredTracksRevision &+= 1
            }
            isFiltering = false
            return
        }

        if tracks.count <= 4_000 {
            filteredTracks = Self.applyYearFilter(tracks, showUnknownOnly: unknownOnly, selectedYear: selYear, selectedDecade: selDecade)
            filteredTracksRevision &+= 1
            isFiltering = false
            return
        }

        isFiltering = true
        filterTask = Task.detached(priority: .userInitiated) {
            let result = Self.applyYearFilter(tracks, showUnknownOnly: unknownOnly, selectedYear: selYear, selectedDecade: selDecade)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                LongLists.letGo(filteredTracks)
                filteredTracks = result
                filteredTracksRevision &+= 1
                isFiltering = false
            }
        }
    }

    private nonisolated static func applyYearFilter(
        _ tracks: [Track],
        showUnknownOnly: Bool,
        selectedYear: Int?,
        selectedDecade: Int?
    ) -> [Track] {
        tracks.filter { track in
            if showUnknownOnly {
                return track.year == nil || (track.year ?? 0) <= 0
            }
            if let year = selectedYear {
                return track.year == year
            }
            if let dec = selectedDecade {
                guard let y = track.year, y > 0 else { return false }
                return (y / 10) * 10 == dec
            }
            return true
        }
    }
}

private struct YearHistogramChartView: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let chartHeading: String
    let yearBuckets: [(year: Int, trackCount: Int)]
    let allYearCounts: [Int: Int]
    let maxYearCount: Int
    @Binding var selectedYear: Int?

    @State private var hoveredYear: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(chartHeading)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                if let hovered = hoveredYear, let count = allYearCounts[hovered] {
                    Text("\(String(hovered)): \(countText(count, "track"))")
                        .font(SKTokens.captionFont(textSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.ink)
                } else if let selY = selectedYear {
                    Button("Clear \(String(selY))") {
                        selectedYear = nil
                    }
                    .buttonStyle(.borderless)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.accentText)
                }
            }

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(yearBuckets, id: \.year) { bucket in
                        let ratio = CGFloat(bucket.trackCount) / CGFloat(max(1, maxYearCount))
                        let barHeight = max(6, ratio * 72)
                        let isSelected = selectedYear == bucket.year
                        let isHovered = hoveredYear == bucket.year

                        Button {
                            selectedYear = (selectedYear == bucket.year) ? nil : bucket.year
                        } label: {
                            VStack(spacing: 3) {
                                Text("\(bucket.trackCount)")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(isSelected || isHovered ? palette.ink : palette.secondaryInk)

                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? palette.accent
                                            : (isHovered ? palette.ink.opacity(0.45) : palette.ink.opacity(0.22))
                                    )
                                    .frame(width: 22, height: barHeight)

                                Text(String(bucket.year))
                                    .font(SKTokens.monoCaption(textSize, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? palette.accentText : palette.secondaryInk)
                            }
                            .frame(width: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredYear = hovering ? bucket.year : (hoveredYear == bucket.year ? nil : hoveredYear)
                        }
                        .accessibilityLabel("\(String(bucket.year)): \(countText(bucket.trackCount, "track"))")
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: 112)
        }
        .padding(10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
    }
}

// MARK: - FormatsAndHiResView

public struct FormatsAndHiResView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    internal enum QualityTier: String, CaseIterable, Identifiable, Sendable {
        case all = "All"
        case hiRes = "Hi-Res"
        case lossless = "CD Lossless"
        case lossy = "Lossy"
        case dsd = "DSD"
        var id: String { rawValue }
        var title: String { NSLocalizedString(rawValue, comment: "") }
    }

    internal enum SampleRateBucket: String, CaseIterable, Identifiable, Sendable {
        case sr44 = "44.1 kHz"
        case sr48 = "48 kHz"
        case sr88 = "88.2 kHz"
        case sr96 = "96 kHz"
        case sr176 = "176.4 kHz"
        case sr192 = "192 kHz+"
        case dsd = "DSD"
        var id: String { rawValue }

        nonisolated static func bucket(for track: Track) -> SampleRateBucket? {
            if track.format.isDSD { return .dsd }
            switch track.sampleRate {
            case 44100: return .sr44
            case 48000: return .sr48
            case 88200: return .sr88
            case 96000: return .sr96
            case 176400: return .sr176
            case let sr where sr >= 192000: return .sr192
            default: return nil
            }
        }
    }

    internal enum BitDepthBucket: String, CaseIterable, Identifiable, Sendable {
        case bit1 = "1-bit (DSD)"
        case bit16 = "16-bit"
        case bit24 = "24-bit"
        case bit32 = "32-bit"
        var id: String { rawValue }

        nonisolated static func bucket(for track: Track) -> BitDepthBucket? {
            if track.format.isDSD || track.bitDepth == 1 { return .bit1 }
            switch track.storedBitDepth ?? 0 {
            case 16: return .bit16
            case 24: return .bit24
            case 32...: return .bit32
            default: return nil
            }
        }
    }

    internal enum BitrateTier: String, CaseIterable, Identifiable, Sendable {
        case low = "< 192 kbps"
        case medium = "192–255 kbps"
        case high = "≥ 256 kbps"
        case lossless = "Lossless"
        var id: String { rawValue }
        var title: String { NSLocalizedString(rawValue, comment: "") }

        nonisolated static func bucket(for track: Track) -> BitrateTier? {
            if track.isLosslessSource {
                return .lossless
            }
            if track.bitrateKbps > 0 && track.bitrateKbps < 192 { return .low }
            if track.bitrateKbps >= 192 && track.bitrateKbps < 256 { return .medium }
            if track.bitrateKbps >= 256 { return .high }
            return nil
        }
    }

    internal struct FormatHistograms: Equatable, Sendable {
        var total: Int = 0
        var hiRes: Int = 0
        var cdLossless: Int = 0
        var lossy: Int = 0
        var dsd: Int = 0
        var formats: [AudioFormat: Int] = [:]
        var sampleRates: [SampleRateBucket: Int] = [:]
        var bitDepths: [BitDepthBucket: Int] = [:]
        var bitrates: [BitrateTier: Int] = [:]

        func count(for tier: QualityTier) -> Int {
            switch tier {
            case .all: return total
            case .hiRes: return hiRes
            case .lossless: return cdLossless
            case .lossy: return lossy
            case .dsd: return dsd
            }
        }
    }

    private struct FilterKey: Equatable {
        let token: TrackCollectionToken
        let qualityTier: QualityTier
        let formats: Set<AudioFormat>
        let sampleRates: Set<SampleRateBucket>
        let bitDepths: Set<BitDepthBucket>
        let bitrateTiers: Set<BitrateTier>
    }

    internal static let formatsToShow: [AudioFormat] = [
        .flac, .alac, .wav, .aiff, .mp3, .aac, .ogg, .opus, .wavpack, .ape, .wma, .dsf, .dff
    ]

    @State private var qualityTier: QualityTier = .all
    @State private var selectedFormats: Set<AudioFormat> = []
    @State private var selectedSampleRates: Set<SampleRateBucket> = []
    @State private var selectedBitDepths: Set<BitDepthBucket> = []
    @State private var selectedBitrateTiers: Set<BitrateTier> = []

    @State private var filteredTracks: [Track] = []
    @State private var filteredTracksRevision: Int = 0
    @State private var isFiltering: Bool = false
    @State private var filterTask: Task<Void, Never>?
    @State private var playTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    private var filterKey: FilterKey {
        FilterKey(
            token: tracksToken,
            qualityTier: qualityTier,
            formats: selectedFormats,
            sampleRates: selectedSampleRates,
            bitDepths: selectedBitDepths,
            bitrateTiers: selectedBitrateTiers
        )
    }

    private var hasActiveFilters: Bool {
        qualityTier != .all ||
        !selectedFormats.isEmpty ||
        !selectedSampleRates.isEmpty ||
        !selectedBitDepths.isEmpty ||
        !selectedBitrateTiers.isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            FormatsFilterHeaderView(
                tracksToken: tracksToken,
                hasActiveFilters: hasActiveFilters,
                filteredTracksCount: filteredTracks.count,
                qualityTier: $qualityTier,
                selectedFormats: $selectedFormats,
                selectedSampleRates: $selectedSampleRates,
                selectedBitDepths: $selectedBitDepths,
                selectedBitrateTiers: $selectedBitrateTiers,
                onReset: resetFilters,
                onStartHiResAutoDJ: {
                    Task { await appState.startAutoDJ(seed: .hiResDiscovery) }
                },
                onPlay: playActiveTracks
            )

            Divider()
            TrackTableView(
                tracks: hasActiveFilters ? filteredTracks : nil,
                customTracksRevision: hasActiveFilters ? filteredTracksRevision : nil
            )
            .overlay {
                if appState.searchHidesAllSongs {
                    NothingFoundView().background(palette.background)
                } else if !isFiltering && !appState.isHydratingLargeLibrary && hasActiveFilters && filteredTracks.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text("No Matching Tracks")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Button("Reset Filters") {
                            resetFilters()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
                }
            }
        }
        .onAppear {
            rebuildFilteredTracks()
        }
        .task {
            if appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 {
                await appState.ensureAllTracksHydratedIfNeeded()
                guard !Task.isCancelled else { return }
                rebuildFilteredTracks()
            }
        }
        .onChange(of: filterKey) { _, _ in
            rebuildFilteredTracks()
        }
        .onDisappear {
            LongLists.letGo(filteredTracks)
            filterTask?.cancel()
            playTask?.cancel()
        }
    }

    private func playActiveTracks() {
        playTask?.cancel()
        playTask = Task {
            if !hasActiveFilters {
                let source = appState.displayedTracks
                if source.isEmpty && appState.isVirtualizedLibraryMode {
                    let sort = appState.virtualizedActiveSortSpec
                    let query = appState.searchQuery
                    let sourceID = appState.virtualizedActiveSourceID
                    if let page = try? await appState.virtualizedTrackStore.prefetchPage(
                        pageIndex: 0,
                        sort: sort,
                        query: query,
                        sourceID: sourceID,
                        virtualTags: appState.virtualTags
                    ), let first = page.first, !Task.isCancelled {
                        await appState.playTrackFromVirtualizedTable(id: first.id, sort: sort, query: query, sourceID: sourceID)
                    }
                } else {
                    await appState.playTracks(source)
                }
            } else {
                await appState.playTracks(filteredTracks)
            }
        }
    }

    // MARK: - Single-Pass Histogram & Filter Computations

    internal nonisolated static func computeHistograms(_ tracks: [Track]) -> FormatHistograms {
        var h = FormatHistograms()
        h.total = tracks.count

        for track in tracks {
            let isLossless = track.isLossless || track.format.isLossless
            let isHiRes = track.computedIsHiRes
            if isHiRes { h.hiRes += 1 }
            if isLossless && !isHiRes { h.cdLossless += 1 }
            if !isLossless { h.lossy += 1 }
            if track.format.isDSD { h.dsd += 1 }

            h.formats[track.format, default: 0] += 1
            if let sr = SampleRateBucket.bucket(for: track) {
                h.sampleRates[sr, default: 0] += 1
            }
            if let bd = BitDepthBucket.bucket(for: track) {
                h.bitDepths[bd, default: 0] += 1
            }
            if let br = BitrateTier.bucket(for: track) {
                h.bitrates[br, default: 0] += 1
            }
        }
        return h
    }

    private func rebuildFilteredTracks() {
        filterTask?.cancel()
        filterTask = nil

        let tracks = appState.displayedTracks
        if !hasActiveFilters {
            if !filteredTracks.isEmpty {
                LongLists.letGo(filteredTracks)
                filteredTracks = []
                filteredTracksRevision &+= 1
            }
            isFiltering = false
            return
        }

        let tier = qualityTier
        let formats = selectedFormats
        let sampleRates = selectedSampleRates
        let bitDepths = selectedBitDepths
        let bitrates = selectedBitrateTiers

        if tracks.count <= 4_000 {
            filteredTracks = Self.applyFilters(
                tracks,
                qualityTier: tier,
                formats: formats,
                sampleRates: sampleRates,
                bitDepths: bitDepths,
                bitrates: bitrates
            )
            filteredTracksRevision &+= 1
            isFiltering = false
            return
        }

        isFiltering = true
        filterTask = Task.detached(priority: .userInitiated) {
            let result = Self.applyFilters(
                tracks,
                qualityTier: tier,
                formats: formats,
                sampleRates: sampleRates,
                bitDepths: bitDepths,
                bitrates: bitrates
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                LongLists.letGo(filteredTracks)
                filteredTracks = result
                filteredTracksRevision &+= 1
                isFiltering = false
            }
        }
    }

    internal nonisolated static func applyFilters(
        _ tracks: [Track],
        qualityTier: QualityTier,
        formats: Set<AudioFormat>,
        sampleRates: Set<SampleRateBucket>,
        bitDepths: Set<BitDepthBucket>,
        bitrates: Set<BitrateTier>
    ) -> [Track] {
        tracks.filter { track in
            switch qualityTier {
            case .all: break
            case .hiRes: if !track.computedIsHiRes { return false }
            case .lossless: if !(track.isLossless || track.format.isLossless) || track.computedIsHiRes { return false }
            case .lossy: if track.isLossless || track.format.isLossless { return false }
            case .dsd: if !track.format.isDSD { return false }
            }

            if !formats.isEmpty && !formats.contains(track.format) {
                return false
            }
            if !sampleRates.isEmpty {
                guard let b = SampleRateBucket.bucket(for: track), sampleRates.contains(b) else { return false }
            }
            if !bitDepths.isEmpty {
                guard let b = BitDepthBucket.bucket(for: track), bitDepths.contains(b) else { return false }
            }
            if !bitrates.isEmpty {
                guard let b = BitrateTier.bucket(for: track), bitrates.contains(b) else { return false }
            }
            return true
        }
    }

    private func resetFilters() {
        qualityTier = .all
        selectedFormats.removeAll()
        selectedSampleRates.removeAll()
        selectedBitDepths.removeAll()
        selectedBitrateTiers.removeAll()
    }
}

/// Isolated filter bar for `FormatsAndHiResView` so histogram updates never invalidate `TrackTableView`,
/// each row is measured once per width, and rows 2–4 build one frame after the top bar without vertical shift.
private struct FormatsFilterHeaderView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let tracksToken: TrackCollectionToken
    let hasActiveFilters: Bool
    let filteredTracksCount: Int
    @Binding var qualityTier: FormatsAndHiResView.QualityTier
    @Binding var selectedFormats: Set<AudioFormat>
    @Binding var selectedSampleRates: Set<FormatsAndHiResView.SampleRateBucket>
    @Binding var selectedBitDepths: Set<FormatsAndHiResView.BitDepthBucket>
    @Binding var selectedBitrateTiers: Set<FormatsAndHiResView.BitrateTier>
    let onReset: () -> Void
    let onStartHiResAutoDJ: () -> Void
    let onPlay: () -> Void

    @State private var histograms = FormatsAndHiResView.FormatHistograms()
    @State private var histogramTask: Task<Void, Never>?
    @State private var lastBuiltToken: TrackCollectionToken?
    @State private var inFlightToken: TrackCollectionToken?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Quality Tiers + Actions
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(FormatsAndHiResView.QualityTier.allCases) { tier in
                            filterToggle(
                                title: tier.title,
                                count: tier == .all && appState.isVirtualizedLibraryMode && histograms.total == 0
                                    ? appState.effectiveDisplayedTrackCount
                                    : histograms.count(for: tier),
                                isSelected: qualityTier == tier
                            ) {
                                qualityTier = tier
                            }
                        }
                    }
                }

                if hasActiveFilters {
                    Button("Reset", action: onReset)
                        .buttonStyle(.borderless)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.accentText)
                }

                Button(action: onStartHiResAutoDJ) {
                    Label("Hi-Res Auto-DJ", systemImage: "waveform.path")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                let playCount = hasActiveFilters ? filteredTracksCount : appState.effectiveDisplayedTrackCount
                Button(action: onPlay) {
                    Label("Play (\(playCount))", systemImage: "play.fill")
                }
                .buttonStyle(StudioPrimaryButton())
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(playCount == 0)
            }
            .measuredOnce()

            // Row 2: Audio Formats
            stagedFilterRow(turn: 1) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        rowLabel(String(localized: "Format"))
                        ForEach(FormatsAndHiResView.formatsToShow, id: \.self) { fmt in
                            let count = histograms.formats[fmt, default: 0]
                            let isSelected = selectedFormats.contains(fmt)
                            filterToggle(
                                title: fmt.displayName,
                                count: count,
                                isSelected: isSelected,
                                dimmed: count == 0 && !isSelected
                            ) {
                                toggleSet(&selectedFormats, fmt)
                            }
                        }
                    }
                }
                .measuredOnce()
            }

            // Row 3: Sample Rates
            stagedFilterRow(turn: 2) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        rowLabel(String(localized: "Sample Rate"))
                        ForEach(FormatsAndHiResView.SampleRateBucket.allCases) { bucket in
                            let count = histograms.sampleRates[bucket, default: 0]
                            let isSelected = selectedSampleRates.contains(bucket)
                            filterToggle(
                                title: bucket.rawValue,
                                count: count,
                                isSelected: isSelected,
                                dimmed: count == 0 && !isSelected
                            ) {
                                toggleSet(&selectedSampleRates, bucket)
                            }
                        }
                    }
                }
                .measuredOnce()
            }

            // Row 4: Bit Depth & Bitrate
            stagedFilterRow(turn: 2) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            rowLabel(String(localized: "Bit Depth"))
                            ForEach(FormatsAndHiResView.BitDepthBucket.allCases) { bd in
                                let count = histograms.bitDepths[bd, default: 0]
                                let isSelected = selectedBitDepths.contains(bd)
                                filterToggle(
                                    title: bd.rawValue,
                                    count: count,
                                    isSelected: isSelected,
                                    dimmed: count == 0 && !isSelected
                                ) {
                                    toggleSet(&selectedBitDepths, bd)
                                }
                            }
                        }

                        Divider().frame(height: 14)

                        HStack(spacing: 4) {
                            Text("Bitrate")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.secondaryInk)
                            ForEach(FormatsAndHiResView.BitrateTier.allCases) { tier in
                                let count = histograms.bitrates[tier, default: 0]
                                let isSelected = selectedBitrateTiers.contains(tier)
                                filterToggle(
                                    title: tier.title,
                                    count: count,
                                    isSelected: isSelected,
                                    dimmed: count == 0 && !isSelected
                                ) {
                                    toggleSet(&selectedBitrateTiers, tier)
                                }
                            }
                        }
                    }
                }
                .measuredOnce()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.background)
        .heightOfItsOwn()
        .onAppear {
            rebuildHistograms()
        }
        .onChange(of: tracksToken) { _, _ in
            rebuildHistograms()
        }
        .onDisappear {
            histogramTask?.cancel()
            histogramTask = nil
            inFlightToken = nil
        }
    }

    private var pillRowHeightProbe: some View {
        HStack(spacing: 4) {
            Text(verbatim: "M")
                .font(SKTokens.captionFont(textSize, weight: .medium))
            Text(verbatim: "0")
                .font(SKTokens.monoCaption(textSize))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .hidden()
        .accessibilityHidden(true)
    }

    private func stagedFilterRow<Content: View>(turn: Int, @ViewBuilder content: @escaping () -> Content) -> some View {
        pillRowHeightProbe
            .heightOfItsOwn()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                LaterSection(turn: turn) {
                    content()
                }
            }
    }

    private func rowLabel(_ title: String) -> some View {
        Text(title)
            .font(SKTokens.captionFont(textSize, weight: .medium))
            .foregroundStyle(palette.secondaryInk)
            .frame(width: 72, alignment: .leading)
    }

    private func filterToggle(
        title: String,
        count: Int,
        isSelected: Bool,
        dimmed: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let selectedFg = palette.ink
        let selectedBg = palette.chosenFill
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(SKTokens.captionFont(textSize, weight: isSelected ? .medium : .regular))
                Text("\(count)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(isSelected ? selectedFg.opacity(0.82) : palette.secondaryInk)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                isSelected ? selectedBg : palette.surface,
                in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
            )
            .foregroundStyle(isSelected ? selectedFg : palette.ink)
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .strokeBorder(isSelected ? Color.clear : palette.hairline, lineWidth: SKTokens.hairlineWidth())
            )
            .opacity(dimmed ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(countText(count, "track"))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggleSet<T: Hashable>(_ set: inout Set<T>, _ element: T) {
        if set.contains(element) {
            set.remove(element)
        } else {
            set.insert(element)
        }
    }

    private func rebuildHistograms() {
        let token = tracksToken
        if lastBuiltToken == token { return }
        if histogramTask != nil, inFlightToken == token { return }

        histogramTask?.cancel()
        histogramTask = nil

        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            let computed = FormatsAndHiResView.computeHistograms(tracks)
            if histograms != computed {
                histograms = computed
            }
            lastBuiltToken = token
            inFlightToken = nil
            return
        }

        inFlightToken = token
        histogramTask = Task.detached(priority: .userInitiated) {
            let computed = FormatsAndHiResView.computeHistograms(tracks)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if histograms != computed {
                    histograms = computed
                }
                lastBuiltToken = token
                inFlightToken = nil
                histogramTask = nil
            }
        }
    }
}
