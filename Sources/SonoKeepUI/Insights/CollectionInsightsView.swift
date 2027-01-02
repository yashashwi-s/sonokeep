import Accessibility
import AppKit
import Charts
import Foundation
import SwiftUI
import SonoKeepCore

// MARK: - Insights Navigation Tab (Opus Spec §1 & §7)

public enum InsightsTab: String, CaseIterable, Sendable, Hashable, Identifiable {
    case overview = "Overview"
    case yearInReview = "Year in Review"

    public var id: String { rawValue }
}

// MARK: - Collection Insights Buckets & Snapshot Models

public struct FormatInsightBucket: Identifiable, Hashable, Sendable {
    public var id: AudioFormat { format }
    public let format: AudioFormat
    public let label: String
    public let trackCount: Int
    public let totalBytes: Int64

    public var gigabytes: Double {
        Double(totalBytes) / 1_073_741_824.0
    }
}

public enum ResolutionBucketKind: String, CaseIterable, Identifiable, Sendable, Hashable {
    /// MP3, AAC and similar files have no bit depth, so they are not counted as CD quality.
    case lossy = "Lossy"
    case cd16_44 = "16/44.1"
    case std16_48 = "16/48"
    case hiRes24_48 = "24/48"
    case hiRes24_96 = "24/96"
    case hiRes24_192Plus = "24/192+"

    public var id: String { rawValue }
    public var displayLabel: String { self == .lossy ? String(localized: "Lossy") : rawValue }

    public var isHiResBucket: Bool {
        switch self {
        case .hiRes24_48, .hiRes24_96, .hiRes24_192Plus: return true
        case .lossy, .cd16_44, .std16_48: return false
        }
    }

    public static func classify(track: Track) -> ResolutionBucketKind {
        guard track.isLosslessSource else { return .lossy }
        if track.format.isDSD || track.sampleRate >= 176_400 {
            return .hiRes24_192Plus
        }
        if track.sampleRate >= 88_200 {
            return .hiRes24_96
        }
        if track.bitDepth >= 24 {
            return .hiRes24_48
        }
        if track.sampleRate >= 48_000 {
            return .std16_48
        }
        return .cd16_44
    }
}

public struct ResolutionInsightBucket: Identifiable, Hashable, Sendable {
    public var id: ResolutionBucketKind { kind }
    public let kind: ResolutionBucketKind
    public let trackCount: Int
}

public enum DynamicRangeBucketKind: String, CaseIterable, Identifiable, Sendable, Hashable {
    case drLow = "DR≤6"
    case drMid = "7-9"
    case drGood = "10-12"
    case drHigh = "13+"

    public var id: String { rawValue }
    public var displayLabel: String { rawValue }

    public var isCaution: Bool {
        self == .drLow
    }

    public static func classify(dr: Int) -> DynamicRangeBucketKind {
        if dr <= 6 { return .drLow }
        if dr <= 9 { return .drMid }
        if dr <= 12 { return .drGood }
        return .drHigh
    }
}

public struct DynamicRangeInsightBucket: Identifiable, Hashable, Sendable {
    public var id: DynamicRangeBucketKind { kind }
    public let kind: DynamicRangeBucketKind
    public let trackCount: Int
}

public enum IntegritySegmentKind: String, CaseIterable, Identifiable, Sendable, Hashable {
    case verifiedHiRes = "Hi-Res"
    case verifiedLossless = "Lossless"
    case lossy = "Lossy"
    case suspect = "Suspect"
    case inconclusive = "No Clear Result"
    case unscanned = "Unscanned"

    public var id: String { rawValue }
    public var displayLabel: String {
        switch self {
        case .verifiedHiRes: return String(localized: "Hi-Res")
        case .verifiedLossless: return String(localized: "Lossless")
        case .lossy: return String(localized: "Lossy")
        case .suspect: return String(localized: "Suspect")
        case .inconclusive: return String(localized: "No Clear Result")
        case .unscanned: return String(localized: "Unscanned")
        }
    }
}

public struct IntegrityInsightSegment: Identifiable, Hashable, Sendable {
    public var id: IntegritySegmentKind { kind }
    public let kind: IntegritySegmentKind
    public let trackCount: Int
    public let percentage: Double
    public let rangeStart: Double
    public let rangeEnd: Double
}

public enum TopArtistSortMode: String, CaseIterable, Identifiable, Sendable, Hashable {
    case byPlays = "By plays"
    case byTracks = "By tracks"

    public var id: String { rawValue }
}

public struct TopArtistInsightBucket: Identifiable, Hashable, Sendable {
    public var id: String { artist.lowercased() }
    public let artist: String
    public let playCount: Int
    public let trackCount: Int
}

public struct CollectionInsightsSnapshot: Sendable, Equatable {
    public let computedAt: Date
    public let totalTrackCount: Int
    public let formatBuckets: [FormatInsightBucket]
    public let resolutionBuckets: [ResolutionInsightBucket]
    public let dynamicRangeBuckets: [DynamicRangeInsightBucket]
    public let measuredDRTrackCount: Int
    public let integritySegments: [IntegrityInsightSegment]
    public let suspectFileCount: Int
    /// Files that have been through the spectral check.
    public var checkedFileCount: Int {
        integritySegments.filter { $0.kind != .unscanned }.reduce(0) { $0 + $1.trackCount }
    }
    public let storageBuckets: [FormatInsightBucket]
    public let totalLibraryBytes: Int64
    public let volumeFreeBytes: Int64?
    public let topArtistsByPlays: [TopArtistInsightBucket]
    public let topArtistsByTracks: [TopArtistInsightBucket]

    public static let empty = CollectionInsightsSnapshot(
        computedAt: Date(),
        totalTrackCount: 0,
        formatBuckets: [],
        resolutionBuckets: ResolutionBucketKind.allCases.map { ResolutionInsightBucket(kind: $0, trackCount: 0) },
        dynamicRangeBuckets: DynamicRangeBucketKind.allCases.map { DynamicRangeInsightBucket(kind: $0, trackCount: 0) },
        measuredDRTrackCount: 0,
        integritySegments: [],
        suspectFileCount: 0,
        storageBuckets: [],
        totalLibraryBytes: 0,
        volumeFreeBytes: nil,
        topArtistsByPlays: [],
        topArtistsByTracks: []
    )
}

// MARK: - Pure Off-Main-Actor Aggregator & FocusFilter Generator

public enum CollectionInsightsAggregator {

    /// Computes all 6 Collection Insights chart datasets from a track array in a single linear pass.
    public static func compute(
        tracks: [Track],
        volumeFreeBytes: Int64? = nil,
        computedAt: Date = Date()
    ) -> CollectionInsightsSnapshot {
        var formatCounts: [AudioFormat: (count: Int, bytes: Int64)] = [:]
        var resolutionCounts: [ResolutionBucketKind: Int] = [:]
        var drCounts: [DynamicRangeBucketKind: Int] = [:]
        var measuredDRCount = 0
        var integrityCounts: [IntegritySegmentKind: Int] = [:]
        var suspectCount = 0
        var totalBytes: Int64 = 0
        var artistStats: [String: (display: String, plays: Int, tracks: Int)] = [:]
        var cueFiles = Set<String>()

        for track in tracks {
            // The songs of a CUE sheet share one file, and each of them carries the size of the whole.
            let isCounted = track.cueSheetPath != nil && !cueFiles.insert(track.filePath).inserted
            let bytes = isCounted ? 0 : max(0, track.fileSize)
            totalBytes += bytes

            // 1 & 5. Format + Storage
            var fEntry = formatCounts[track.format] ?? (0, 0)
            fEntry.count += 1
            fEntry.bytes += bytes
            formatCounts[track.format] = fEntry

            // 2. Resolution
            let resBucket = ResolutionBucketKind.classify(track: track)
            resolutionCounts[resBucket, default: 0] += 1

            // 3. Dynamic Range
            if let dr = track.dynamicRangeDR, dr > 0 {
                measuredDRCount += 1
                let drBucket = DynamicRangeBucketKind.classify(dr: dr)
                drCounts[drBucket, default: 0] += 1
            }

            // 4. Spectral Integrity
            let verdict = track.spectralVerdict.flatMap(SpectralVerdict.init(rawValue:)) ?? .unscanned
            switch verdict {
            case .verifiedHiRes:
                integrityCounts[.verifiedHiRes, default: 0] += 1
            case .verifiedLossless:
                integrityCounts[.verifiedLossless, default: 0] += 1
            case .lossy:
                integrityCounts[.lossy, default: 0] += 1
            case .upsampled44to48, .fakeHiRes, .fakeLossless:
                integrityCounts[.suspect, default: 0] += 1
                suspectCount += 1
            case .inconclusive:
                integrityCounts[.inconclusive, default: 0] += 1
            case .unscanned:
                integrityCounts[.unscanned, default: 0] += 1
            }

            // 6. Top Artists
            let artistName = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            if !artistName.isEmpty {
                let key = artistName.lowercased()
                var aEntry = artistStats[key] ?? (artistName, 0, 0)
                aEntry.plays += max(0, track.playCount)
                aEntry.tracks += 1
                artistStats[key] = aEntry
            }
        }

        let allFormatBuckets: [FormatInsightBucket] = formatCounts.map { fmt, data in
            FormatInsightBucket(
                format: fmt,
                label: fmt.displayName,
                trackCount: data.count,
                totalBytes: data.bytes
            )
        }

        let formatByCount = allFormatBuckets.sorted { lhs, rhs in
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
            return lhs.label < rhs.label
        }

        let storageByBytes = allFormatBuckets
            .filter { $0.totalBytes > 0 }
            .sorted { lhs, rhs in
                if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
                return lhs.label < rhs.label
            }

        let resolutionBuckets = ResolutionBucketKind.allCases.map { kind in
            ResolutionInsightBucket(kind: kind, trackCount: resolutionCounts[kind] ?? 0)
        }

        let drBuckets = DynamicRangeBucketKind.allCases.map { kind in
            DynamicRangeInsightBucket(kind: kind, trackCount: drCounts[kind] ?? 0)
        }

        let totalTracks = tracks.count
        var cursor = 0.0
        var integritySegments: [IntegrityInsightSegment] = []
        if totalTracks > 0 {
            for kind in IntegritySegmentKind.allCases {
                let count = integrityCounts[kind] ?? 0
                guard count > 0 else { continue }
                let pct = (Double(count) / Double(totalTracks)) * 100.0
                let end = min(100.0, cursor + pct)
                integritySegments.append(
                    IntegrityInsightSegment(
                        kind: kind,
                        trackCount: count,
                        percentage: pct,
                        rangeStart: cursor,
                        rangeEnd: end
                    )
                )
                cursor = end
            }
        }

        let artistBuckets: [TopArtistInsightBucket] = artistStats.values.map {
            TopArtistInsightBucket(artist: $0.display, playCount: $0.plays, trackCount: $0.tracks)
        }

        let topByPlays = Array(
            artistBuckets.sorted { lhs, rhs in
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
                return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending
            }.prefix(10)
        )

        let topByTracks = Array(
            artistBuckets.sorted { lhs, rhs in
                if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending
            }.prefix(10)
        )

        return CollectionInsightsSnapshot(
            computedAt: computedAt,
            totalTrackCount: totalTracks,
            formatBuckets: formatByCount,
            resolutionBuckets: resolutionBuckets,
            dynamicRangeBuckets: drBuckets,
            measuredDRTrackCount: measuredDRCount,
            integritySegments: integritySegments,
            suspectFileCount: suspectCount,
            storageBuckets: storageByBytes,
            totalLibraryBytes: totalBytes,
            volumeFreeBytes: volumeFreeBytes,
            topArtistsByPlays: topByPlays,
            topArtistsByTracks: topByTracks
        )
    }

    // MARK: - Bar-Click FocusFilterState Builders

    public static func focusFilter(forFormat format: AudioFormat) -> (title: String, filter: FocusFilterState) {
        var filter = FocusFilterState()
        filter.formats = [format]
        return (String(localized: "Format: \(format.displayName)"), filter)
    }

    public static func focusFilter(forResolution kind: ResolutionBucketKind) -> (title: String, filter: FocusFilterState) {
        var filter = FocusFilterState()
        if kind == .lossy {
            filter.formats = Set(AudioFormat.allCases.filter { !$0.isLossless })
        } else {
            filter.onlyLossless = true
            filter.onlyHiRes = kind.isHiResBucket
        }
        return (String(localized: "Resolution: \(kind.displayLabel)"), filter)
    }

    public static func searchQuery(forResolution kind: ResolutionBucketKind) -> String {
        switch kind {
        case .lossy:
            return "format:lossy"
        case .cd16_44:
            return "is:lossless samplerate:<48000 bitdepth:<=16"
        case .std16_48:
            return "is:lossless samplerate:48000..88199 bitdepth:<=16"
        case .hiRes24_48:
            return "is:lossless bitdepth:>=24 samplerate:<88200"
        case .hiRes24_96:
            return "is:lossless samplerate:88200..176399"
        case .hiRes24_192Plus:
            return "is:lossless samplerate:>=176400"
        }
    }

    public static func focusFilter(forDynamicRange kind: DynamicRangeBucketKind) -> (title: String, filter: FocusFilterState) {
        var filter = FocusFilterState()
        switch kind {
        case .drLow:
            filter.minDR = 0
        case .drMid:
            filter.minDR = 7
        case .drGood:
            filter.minDR = 10
        case .drHigh:
            filter.minDR = 13
        }
        return (String(localized: "Dynamic Range: \(kind.displayLabel)"), filter)
    }

    public static func searchQuery(forDynamicRange kind: DynamicRangeBucketKind) -> String? {
        switch kind {
        case .drLow:
            return "dr:1..6"
        case .drMid:
            return "dr:7..9"
        case .drGood:
            return "dr:10..12"
        case .drHigh:
            return nil
        }
    }

    public static func focusFilter(forIntegrity kind: IntegritySegmentKind) -> (title: String, filter: FocusFilterState) {
        var filter = FocusFilterState()
        switch kind {
        case .verifiedHiRes:
            filter.onlyHiRes = true
            filter.onlyLossless = true
        case .verifiedLossless:
            filter.onlyLossless = true
        case .lossy:
            filter.formats = [.mp3, .aac, .ogg, .opus, .wma]
        case .suspect:
            filter.onlyLossless = true
        case .inconclusive, .unscanned:
            break
        }
        return (String(localized: "Integrity: \(kind.displayLabel)"), filter)
    }

    /// Finds exactly the files counted in one segment. A focus filter only knows the file type, not the scan result.
    public static func searchQuery(forIntegrity kind: IntegritySegmentKind) -> String {
        switch kind {
        case .verifiedHiRes: return "integrity:verifiedhires"
        case .verifiedLossless: return "integrity:verifiedlossless"
        case .lossy: return "integrity:lossy -integrity:suspect"
        case .suspect: return "integrity:suspect"
        case .inconclusive: return "integrity:inconclusive"
        case .unscanned: return "integrity:unscanned"
        }
    }

    public static func focusFilter(forStorageFormat format: AudioFormat) -> (title: String, filter: FocusFilterState) {
        var filter = FocusFilterState()
        filter.formats = [format]
        return (String(localized: "Storage: \(format.displayName)"), filter)
    }

    public static func focusFilter(forArtist artist: String) -> (title: String, filter: FocusFilterState) {
        (String(localized: "Artist: \(artist)"), FocusFilterState())
    }

    /// Queries free disk capacity on the volume hosting the library path.
    public static func queryVolumeFreeBytes(for directoryURL: URL) -> Int64? {
        guard let values = try? directoryURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let available = values.volumeAvailableCapacity {
            return Int64(available)
        }
        return nil
    }
}

// MARK: - Accessibility Chart Descriptor Helper

struct SKBarChartAXDescriptor: AXChartDescriptorRepresentable {
    let title: String
    let summary: String
    let categoryAxisTitle: String
    let valueAxisTitle: String
    let valueUnitSuffix: String
    let points: [(label: String, value: Double)]

    func makeChartDescriptor() -> AXChartDescriptor {
        let categories = points.map(\.label)
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: categoryAxisTitle,
            categoryOrder: categories.isEmpty ? ["None"] : categories
        )
        let maxVal = max(1.0, points.map(\.value).max() ?? 1.0)
        let suffix = valueUnitSuffix
        let yAxis = AXNumericDataAxisDescriptor(
            title: valueAxisTitle,
            range: 0...maxVal,
            gridlinePositions: []
        ) { value in
            if suffix == " GB" {
                return shownNumber("%.1f%@", value, suffix)
            }
            return "\(Int(clamped: value.rounded()))\(suffix)"
        }
        let series = AXDataSeriesDescriptor(
            name: title,
            isContinuous: false,
            dataPoints: points.map { AXDataPoint(x: $0.label, y: $0.value) }
        )
        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: [series]
        )
    }
}

// MARK: - InsightsContainerView (Overview | Year in Review)

public struct InsightsContainerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var selectedTab: InsightsTab
    public var onOpenFocusFilter: ((String, FocusFilterState) -> Void)?
    public var onReviewSuspectFiles: (() -> Void)?
    public var onOpenArtist: ((String) -> Void)?

    public init(
        initialTab: InsightsTab = .overview,
        onOpenFocusFilter: ((String, FocusFilterState) -> Void)? = nil,
        onReviewSuspectFiles: (() -> Void)? = nil,
        onOpenArtist: ((String) -> Void)? = nil
    ) {
        _selectedTab = State(initialValue: initialTab)
        self.onOpenFocusFilter = onOpenFocusFilter
        self.onReviewSuspectFiles = onReviewSuspectFiles
        self.onOpenArtist = onOpenArtist
    }

    private var selectedTabBinding: Binding<InsightsTab> {
        Binding(
            get: {
                if case .insights(let tab) = appState.destination {
                    return tab
                }
                return selectedTab
            },
            set: { newTab in
                selectedTab = newTab
                if appState.destination != .insights(newTab) {
                    appState.destination = .insights(newTab)
                }
            }
        )
    }

    public var body: some View {
        let activeTab = selectedTabBinding.wrappedValue
        VStack(spacing: 0) {
            HStack(spacing: SKTokens.space16) {
                Picker("Insights Section", selection: selectedTabBinding) {
                    ForEach(InsightsTab.allCases) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .segmentsOrMenu()
                .measuredOnce()

                Spacer()
            }
            .padding(.horizontal, SKTokens.space24)
            .padding(.vertical, SKTokens.space12)
            .measuredOnce()
            .background(palette.surface)

            Divider().overlay(palette.hairline)

            switch activeTab {
            case .overview:
                CollectionInsightsView(
                    onOpenFocusFilter: onOpenFocusFilter,
                    onReviewSuspectFiles: onReviewSuspectFiles,
                    onOpenArtist: onOpenArtist
                )
            case .yearInReview:
                YearInReviewView()
            }
        }
        .background(palette.background)
        .onChange(of: appState.destination) { _, newDest in
            if case .insights(let tab) = newDest {
                selectedTab = tab
            }
        }
    }
}

// MARK: - CollectionInsightsView (Opus Spec §7)

public struct CollectionInsightsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public var onOpenFocusFilter: ((String, FocusFilterState) -> Void)?
    public var onReviewSuspectFiles: (() -> Void)?
    public var onOpenArtist: ((String) -> Void)?

    @State private var showEdition = false
    @State private var snapshot: CollectionInsightsSnapshot = .empty
    @State private var isComputing: Bool = false
    @State private var hasComputed: Bool = false
    @State private var artistSortMode: TopArtistSortMode = .byPlays
    @State private var computeTask: Task<Void, Never>?

    public init(
        onOpenFocusFilter: ((String, FocusFilterState) -> Void)? = nil,
        onReviewSuspectFiles: (() -> Void)? = nil,
        onOpenArtist: ((String) -> Void)? = nil
    ) {
        self.onOpenFocusFilter = onOpenFocusFilter
        self.onReviewSuspectFiles = onReviewSuspectFiles
        self.onOpenArtist = onOpenArtist
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(palette.hairline)

            if !hasComputed {
                VStack(spacing: SKTokens.space12) {
                    Spacer()
                    ProgressView()
                        .controlSize(.regular)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.totalTrackCount == 0 && !isComputing {
                VStack(spacing: SKTokens.space12) {
                    Spacer()
                    Text("Add tracks to your library to inspect collection metrics.")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let hasMeasuredDR = snapshot.measuredDRTrackCount > 0
                let integrityTurn = hasMeasuredDR ? 3 : 2
                let storageTurn = hasMeasuredDR ? 4 : 3
                let artistsTurn = hasMeasuredDR ? 5 : 4
                let atlasTurn = hasMeasuredDR ? 6 : 5
                let heardTurn = hasMeasuredDR ? 7 : 6

                ScrollView {
                    VStack(alignment: .leading, spacing: SKTokens.space16) {
                        EvenColumns(spacing: SKTokens.space16) {
                            formatCard
                            resolutionCard(chartTurn: 1)
                        }

                        EvenColumns(spacing: SKTokens.space16) {
                            dynamicRangeCard(chartTurn: 2)
                            spectralIntegrityCard(chartTurn: integrityTurn)
                        }

                        EvenColumns(spacing: SKTokens.space16) {
                            storageCard(chartTurn: storageTurn)
                            topArtistsCard(chartTurn: artistsTurn)
                        }

                        LaterSection(turn: atlasTurn) { MasteringAtlasCard() }
                        LaterSection(turn: heardTurn) { HeardInFullIndexView() }
                    }
                    .padding(SKTokens.space24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .sheet(isPresented: $showEdition) {
            ArchiveEditionSheet().skThemedPresentation(appState: appState)
        }
        .onAppear {
            triggerRecompute(refreshSubcards: false)
        }
        .onDisappear {
            computeTask?.cancel()
        }
        .onChange(of: appState.allTracks.count) { _, _ in
            triggerRecompute(refreshSubcards: true)
        }
        .onChange(of: appState.isScanning) { _, isScanning in
            if !isScanning { triggerRecompute(refreshSubcards: true) }
        }
        .onChange(of: appState.isMeasuringMasteringAtlas) { _, isMeasuring in
            if !isMeasuring { triggerRecompute(refreshSubcards: true) }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SKTokens.space12) {
                headerWords.fixedSize()
                Spacer(minLength: 0)
                headerButtons(ageFirst: true).fixedSize()
            }
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                headerWords
                headerButtons(ageFirst: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space12)
        .measuredOnce()
        .background(palette.surface)
    }

    private var headerWords: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Collection Insights")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("\(countText(snapshot.totalTrackCount, "track")) · click any bar or choose Filter to open a filtered tab")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .monospacedDigit()
        }
    }

    /// The age counts up every second, so it stands where nothing moves when it gets longer.
    private func headerButtons(ageFirst: Bool) -> some View {
        HStack(spacing: SKTokens.space12) {
            if ageFirst {
                computingSpinner
                age.frame(minWidth: 170, alignment: .trailing)
            }
            Button("Archive Edition…") { showEdition = true }.controlSize(.small).fixedSize()
            Button("Recompute") {
                triggerRecompute()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(minHeight: 24)
            .fixedSize()
            .disabled(isComputing)
            if !ageFirst {
                age
                computingSpinner
            }
        }
    }

    @ViewBuilder private var computingSpinner: some View {
        if isComputing {
            ProgressView()
                .controlSize(.small)
        }
    }

    private var age: some View {
        let old = snapshot.computedAt.addingTimeInterval(5)
        return TimelineView(.explicit([snapshot.computedAt, old])) { time in
            if time.date < old {
                Text("Updated just now")
            } else {
                HStack(spacing: 3) {
                    Text("Updated")
                    Text(snapshot.computedAt, style: .relative)
                    Text("ago")
                }
            }
        }
        .font(SKTokens.monoCaption(textSize))
        .foregroundStyle(palette.tertiaryInk)
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Card 1: Format

    private var formatCard: some View {
        let items = Array(snapshot.formatBuckets.prefix(8))
        let formatCount = snapshot.formatBuckets.count
        return insightCard(
            title: String(localized: "Format"),
            subtitle: String(localized: "\(countText(formatCount, "format")) in library"),
            trailing: {
                if !items.isEmpty {
                    Menu {
                        ForEach(items) { bucket in
                            Button("\(bucket.label) (\(bucket.trackCount))") {
                                let target = CollectionInsightsAggregator.focusFilter(forFormat: bucket.format)
                                dispatchFocusFilter(title: target.title, filter: target.filter)
                            }
                        }
                    } label: {
                        Text("Filter").foregroundStyle(palette.accentText)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Filter library by audio format")
                }
            }
        ) {
            FormatInsightChartView(
                items: items,
                palette: palette,
                textSize: textSize
            ) { format in
                let target = CollectionInsightsAggregator.focusFilter(forFormat: format)
                dispatchFocusFilter(title: target.title, filter: target.filter)
            }
            .equatable()
        }
    }

    // MARK: - Card 2: Resolution

    private func resolutionCard(chartTurn: Int) -> some View {
        let items = snapshot.resolutionBuckets
        let nonZeroItems = items.filter { $0.trackCount > 0 }
        return insightCard(
            title: String(localized: "sound.resolution", defaultValue: "Resolution"),
            subtitle: String(localized: "Bit depth and sample rate"),
            trailing: {
                if !nonZeroItems.isEmpty {
                    Menu {
                        ForEach(nonZeroItems) { bucket in
                            Button("\(bucket.kind.displayLabel) (\(bucket.trackCount))") {
                                openResolutionDrillDown(bucket.kind)
                            }
                        }
                    } label: {
                        Text("Filter").foregroundStyle(palette.accentText)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Filter library by resolution")
                }
            }
        ) {
            LaterSection(turn: chartTurn, fills: true) {
                ResolutionInsightChartView(
                    items: items,
                    palette: palette,
                    textSize: textSize
                ) { kind in
                    openResolutionDrillDown(kind)
                }
                .equatable()
            }
            .frame(height: 220)
        }
    }

    // MARK: - Card 3: Dynamic Range

    private func dynamicRangeCard(chartTurn: Int) -> some View {
        let items = snapshot.dynamicRangeBuckets
        let nonZeroItems = items.filter { $0.trackCount > 0 }
        return insightCard(
            title: String(localized: "Dynamic Range"),
            subtitle: snapshot.measuredDRTrackCount == 0
                ? String(localized: "Not measured yet")
                : String(localized: "\(countText(snapshot.measuredDRTrackCount, "track")) measured"),
            trailing: {
                if !nonZeroItems.isEmpty {
                    Menu {
                        ForEach(nonZeroItems) { bucket in
                            Button("\(bucket.kind.displayLabel) (\(bucket.trackCount))") {
                                openDynamicRangeDrillDown(bucket.kind)
                            }
                        }
                    } label: {
                        Text("Filter").foregroundStyle(palette.accentText)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Filter library by dynamic range")
                }
            }
        ) {
            if snapshot.measuredDRTrackCount == 0 {
                dynamicRangeEmptyState
            } else {
                LaterSection(turn: chartTurn, fills: true) {
                    DynamicRangeInsightChartView(
                        items: items,
                        measuredDRTrackCount: snapshot.measuredDRTrackCount,
                        palette: palette,
                        textSize: textSize
                    ) { kind in
                        openDynamicRangeDrillDown(kind)
                    }
                    .equatable()
                }
                .frame(height: 220)
            }
        }
    }

    @ViewBuilder
    private var dynamicRangeEmptyState: some View {
        VStack(spacing: SKTokens.space8) {
            Text("Dynamic range is the gap between the loudest and the average parts of a recording. Low numbers mean heavily compressed music.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if appState.isMeasuringMasteringAtlas {
                HStack(spacing: SKTokens.space8) {
                    ProgressView().controlSize(.small)
                    if let progress = appState.masteringAtlasMeasureProgress {
                        Text("\(progress.completed) of \(progress.total)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .monospacedDigit()
                    }
                    Button("Cancel") { appState.cancelMasteringAtlasMeasurement() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            } else {
                Button("Measure \(countText(snapshot.totalTrackCount, "Track"))") {
                    appState.measureMissingMasteringAtlasTracks()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reads each file to find its dynamic range. Your files and playback volume stay the same.")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    // MARK: - Card 4: Spectral Integrity (100% stacked horizontal bar + Review N suspect files)

    private func spectralIntegrityCard(chartTurn: Int) -> some View {
        let segments = snapshot.integritySegments
        let suspectCount = snapshot.suspectFileCount
        let checkedCount = snapshot.checkedFileCount
        return insightCard(
            title: String(localized: "Spectral Integrity"),
            subtitle: suspectCount > 0
                ? String(localized: "\(countText(suspectCount, "suspect file")) detected")
                : (checkedCount > 0 ? String(localized: "0 suspect files in \(checkedCount) checked") : String(localized: "Not checked yet")),
            subtitleIcon: suspectCount > 0 ? "exclamationmark.triangle" : (checkedCount > 0 ? "checkmark" : nil),
            subtitleIconColor: suspectCount > 0 ? palette.cautionTextColor : palette.tertiaryInk,
            trailing: {
                if !segments.isEmpty {
                    Menu {
                        ForEach(segments) { seg in
                            Button("\(seg.kind.displayLabel) (\(seg.trackCount))") {
                                openIntegrityDrillDown(seg.kind)
                            }
                        }
                    } label: {
                        Text("Filter").foregroundStyle(palette.accentText)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Filter library by spectral integrity")
                }
            }
        ) {
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                LaterSection(turn: chartTurn, fills: true) {
                    SpectralIntegrityChartView(
                        segments: segments,
                        totalTrackCount: snapshot.totalTrackCount,
                        suspectCount: suspectCount,
                        palette: palette
                    ) { kind in
                        openIntegrityDrillDown(kind)
                    }
                    .equatable()
                }
                .frame(height: 36)

                // Clickable counts breakdown
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    ForEach(segments) { seg in
                        Button {
                            openIntegrityDrillDown(seg.kind)
                        } label: {
                            HStack(spacing: SKTokens.space8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(SpectralIntegrityChartView.color(for: seg.kind, palette: palette))
                                    .frame(width: 10, height: 10)
                                    .accessibilityHidden(true)
                                if seg.kind == .suspect {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.caption2)
                                        .foregroundStyle(palette.cautionTextColor)
                                }
                                Text(seg.kind.displayLabel)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(seg.kind == .suspect ? palette.cautionTextColor : palette.ink)
                                Spacer()
                                Text(String(format: "%d (%.0f%%)", seg.trackCount, seg.percentage))
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .monospacedDigit()
                            }
                            .frame(minHeight: 20)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 0)

                let unscannedCount = segments.first(where: { $0.kind == .unscanned })?.trackCount ?? 0
                HStack(spacing: SKTokens.space12) {
                    if suspectCount > 0 {
                        Button {
                            openIntegrityDrillDown(.suspect)
                        } label: {
                            HStack(spacing: SKTokens.space4) {
                                Text("Review \(countText(suspectCount, "suspect file"))")
                                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                                Image(systemName: "arrow.right")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(palette.cautionTextColor)
                            .frame(minHeight: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Review \(countText(suspectCount, "suspect file"))")
                    }
                    Spacer()
                    if unscannedCount > 0 {
                        Button(appState.isScanning ? "Scanning…" : "Scan \(unscannedCount) Unscanned") {
                            Task { await appState.scanLibraryIntegrity() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(appState.isScanning)
                    }
                }
            }
            .frame(height: 220, alignment: .topLeading)
        }
    }

    // MARK: - Card 5: Storage

    private func storageCard(chartTurn: Int) -> some View {
        let items = Array(snapshot.storageBuckets.prefix(6))
        let totalText = WorkbenchFormatters.byteCount(snapshot.totalLibraryBytes)
        let freeText = snapshot.volumeFreeBytes.map { String(localized: " · \(WorkbenchFormatters.byteCount($0)) free") } ?? ""
        let reservedHeight = max(220, max(56, CGFloat(max(1, items.count)) * 34 + 16))
        return insightCard(
            title: String(localized: "Storage"),
            subtitle: String(localized: "\(totalText) total\(freeText)"),
            trailing: {
                if !items.isEmpty {
                    Menu {
                        ForEach(items) { bucket in
                            Button(shownNumber("%@ (%.1f GB)", bucket.label, bucket.gigabytes)) {
                                let target = CollectionInsightsAggregator.focusFilter(forStorageFormat: bucket.format)
                                dispatchFocusFilter(title: target.title, filter: target.filter)
                            }
                        }
                    } label: {
                        Text("Filter").foregroundStyle(palette.accentText)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Filter library by storage format")
                }
            }
        ) {
            LaterSection(turn: chartTurn, fills: true) {
                StorageInsightChartView(
                    items: items,
                    totalText: totalText,
                    freeText: freeText,
                    palette: palette,
                    textSize: textSize
                ) { format in
                    let target = CollectionInsightsAggregator.focusFilter(forStorageFormat: format)
                    dispatchFocusFilter(title: target.title, filter: target.filter)
                }
                .equatable()
            }
            .frame(height: reservedHeight, alignment: .top)
        }
    }

    // MARK: - Card 6: Top Artists (By plays / By tracks toggle, top 10)

    private func topArtistsCard(chartTurn: Int) -> some View {
        let items = artistSortMode == .byPlays ? snapshot.topArtistsByPlays : snapshot.topArtistsByTracks
        let reservedHeight = max(220, max(120, CGFloat(max(1, items.count)) * 28 + 16))
        return insightCard(
            title: String(localized: "Top Artists"),
            subtitle: String(localized: "Top \(items.count) in library"),
            trailing: {
                HStack(spacing: SKTokens.space8) {
                    if !items.isEmpty {
                        Menu {
                            ForEach(items) { bucket in
                                let value = artistSortMode == .byPlays ? bucket.playCount : bucket.trackCount
                                Button("\(bucket.artist) (\(value))") {
                                    openArtistDrillDown(bucket.artist)
                                }
                            }
                        } label: {
                            Text("Filter").foregroundStyle(palette.accentText)
                        }
                        .menuStyle(.button).buttonStyle(.plain)
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel("Open top artist in library")
                    }

                    Picker("Sort", selection: $artistSortMode) {
                        ForEach(TopArtistSortMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                        }
                    }
                    .segmentsOrMenu()
                    .measuredOnce()
                    .accessibilityLabel("Sort top artists")
                }
            }
        ) {
            LaterSection(turn: chartTurn, fills: true) {
                TopArtistsInsightChartView(
                    items: items,
                    sortMode: artistSortMode,
                    palette: palette,
                    textSize: textSize
                ) { artistName in
                    openArtistDrillDown(artistName)
                }
                .equatable()
            }
            .frame(height: reservedHeight, alignment: .top)
        }
    }

    // MARK: - Shared Hairline Card Wrapper

    private func insightCard<Content: View>(
        title: String,
        subtitle: String,
        subtitleIcon: String? = nil,
        subtitleIconColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        insightCard(
            title: title,
            subtitle: subtitle,
            subtitleIcon: subtitleIcon,
            subtitleIconColor: subtitleIconColor,
            trailing: { EmptyView() },
            content: content
        )
    }

    private func insightCard<Trailing: View, Content: View>(
        title: String,
        subtitle: String,
        subtitleIcon: String? = nil,
        subtitleIconColor: Color? = nil,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack(alignment: .top, spacing: SKTokens.space8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.uppercased())
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 4) {
                        if let subtitleIcon {
                            Image(systemName: subtitleIcon)
                                .font(.caption2)
                                .foregroundStyle(subtitleIconColor ?? palette.tertiaryInk)
                        }
                        Text(subtitle)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .monospacedDigit()
                    }
                }
                Spacer()
                trailing()
            }

            content()
        }
        .padding(SKTokens.space16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(palette.hairline, lineWidth: hairline)
        )
    }

    // MARK: - Actions & Off-Main-Actor Compute

    private func openResolutionDrillDown(_ kind: ResolutionBucketKind) {
        let query = CollectionInsightsAggregator.searchQuery(forResolution: kind)
        openSearchFilter(title: String(localized: "Resolution: \(kind.displayLabel)"), query: query)
    }

    private func openDynamicRangeDrillDown(_ kind: DynamicRangeBucketKind) {
        if let query = CollectionInsightsAggregator.searchQuery(forDynamicRange: kind) {
            openSearchFilter(title: String(localized: "Dynamic Range: \(kind.displayLabel)"), query: query)
        } else {
            let target = CollectionInsightsAggregator.focusFilter(forDynamicRange: kind)
            dispatchFocusFilter(title: target.title, filter: target.filter)
        }
    }

    private func openIntegrityDrillDown(_ kind: IntegritySegmentKind) {
        let query = CollectionInsightsAggregator.searchQuery(forIntegrity: kind)
        if kind == .suspect {
            if let onReviewSuspectFiles {
                onReviewSuspectFiles()
            } else {
                openSearchFilter(title: String(localized: "Suspect Files"), query: query)
            }
        } else {
            openSearchFilter(title: String(localized: "Integrity: \(kind.displayLabel)"), query: query)
        }
    }

    private func openArtistDrillDown(_ artistName: String) {
        if let onOpenArtist {
            onOpenArtist(artistName)
        } else {
            let target = CollectionInsightsAggregator.focusFilter(forArtist: artistName)
            dispatchFocusFilter(title: target.title, filter: target.filter)
        }
    }

    private func openSearchFilter(title: String, query: String) {
        appState.openNewTab(destination: .allTracks, title: title)
        appState.searchQuery = query
    }

    private func dispatchFocusFilter(title: String, filter: FocusFilterState) {
        if let onOpenFocusFilter {
            onOpenFocusFilter(title, filter)
        } else {
            appState.openNewTab(destination: .allTracks, title: title)
            appState.focusFilter = filter
            appState.showFocusBar = filter.isActive
        }
    }

    private func triggerRecompute(refreshSubcards: Bool = true) {
        computeTask?.cancel()
        isComputing = true
        let tracks = appState.allTracks
        let volumeURL: URL = appState.sources.first.map { URL(fileURLWithPath: $0.rootPath) } ?? appState.appDataDirectory
        let state = appState

        computeTask = Task.detached(priority: .userInitiated) {
            let freeBytes = CollectionInsightsAggregator.queryVolumeFreeBytes(for: volumeURL)
            let computed = CollectionInsightsAggregator.compute(
                tracks: tracks,
                volumeFreeBytes: freeBytes,
                computedAt: Date()
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.snapshot = computed
                self.hasComputed = true
                self.isComputing = false
            }
            if refreshSubcards {
                await state.refreshMasteringAtlas()
                await state.refreshHeardInFullSessions()
            }
        }
    }
}

// MARK: - Equatable Chart Subviews (Isolate Swift Charts from unrelated AppState publishes)

private struct FormatInsightChartView: View, Equatable {
    let items: [FormatInsightBucket]
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectFormat: (AudioFormat) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items && lhs.palette == rhs.palette && lhs.textSize == rhs.textSize
    }

    var body: some View {
        let maxVal = max(1.0, Double(items.map(\.trackCount).max() ?? 1))
        Chart(Array(items.enumerated()), id: \.element.id) { index, bucket in
            BarMark(
                x: .value("Tracks", bucket.trackCount),
                y: .value("Format", bucket.label),
                height: .fixed(22)
            )
            .foregroundStyle(index == 0 ? palette.accent : palette.chartStep(min(4, index)))
            .cornerRadius(SKTokens.artworkRadius)
            .annotation(position: .trailing, alignment: .leading, spacing: 4) {
                Text("\(bucket.trackCount)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
            }
        }
        .chartXScale(domain: 0...(maxVal * 1.18))
        .chartYScale(range: .plotDimension(padding: 8))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(preset: .extended, position: .leading, values: items.map(\.label)) { _ in
                AxisValueLabel(collisionResolution: .disabled)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let yPos = location.y - origin.y
                        if let label: String = proxy.value(atY: yPos),
                           let match = items.first(where: { $0.label == label }) {
                            onSelectFormat(match.format)
                        }
                    }
            }
        }
        .frame(height: max(56, CGFloat(max(1, items.count)) * 34 + 16))
        .frame(minHeight: 220, alignment: .top)
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: String(localized: "Format distribution"),
                summary: items.first.map { String(localized: "Top format: \($0.label) with \(countText($0.trackCount, "track")).") } ?? String(localized: "No tracks."),
                categoryAxisTitle: String(localized: "Format"),
                valueAxisTitle: String(localized: "Tracks"),
                valueUnitSuffix: String(localized: " tracks"),
                points: items.map { ($0.label, Double($0.trackCount)) }
            )
        )
    }
}

private struct ResolutionInsightChartView: View, Equatable {
    let items: [ResolutionInsightBucket]
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectResolution: (ResolutionBucketKind) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items && lhs.palette == rhs.palette && lhs.textSize == rhs.textSize
    }

    var body: some View {
        let peakBucket = items.max(by: { $0.trackCount < $1.trackCount })
        Chart(Array(items.enumerated()), id: \.element.id) { index, bucket in
            let isPeak = bucket.kind == peakBucket?.kind && bucket.trackCount > 0
            BarMark(
                x: .value("Resolution", bucket.kind.displayLabel),
                y: .value("Tracks", bucket.trackCount),
                width: .fixed(28)
            )
            .foregroundStyle(isPeak ? palette.accent : palette.chartStep(min(4, index)))
            .cornerRadius(SKTokens.artworkRadius)
            .annotation(position: .top, alignment: .center, spacing: 4) {
                if bucket.trackCount > 0 {
                    Text("\(bucket.trackCount)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .monospacedDigit()
                }
            }
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let xPos = location.x - origin.x
                        if let label: String = proxy.value(atX: xPos),
                           let kind = ResolutionBucketKind.allCases.first(where: { $0.displayLabel == label }) {
                            onSelectResolution(kind)
                        }
                    }
            }
        }
        .frame(height: 220)
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: String(localized: "Resolution breakdown"),
                summary: peakBucket.map { String(localized: "Most common resolution: \($0.kind.displayLabel) with \(countText($0.trackCount, "track")).") } ?? String(localized: "No tracks."),
                categoryAxisTitle: String(localized: "sound.resolution", defaultValue: "Resolution"),
                valueAxisTitle: String(localized: "Tracks"),
                valueUnitSuffix: String(localized: " tracks"),
                points: items.map { ($0.kind.displayLabel, Double($0.trackCount)) }
            )
        )
    }
}

private struct DynamicRangeInsightChartView: View, Equatable {
    let items: [DynamicRangeInsightBucket]
    let measuredDRTrackCount: Int
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectDR: (DynamicRangeBucketKind) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items
            && lhs.measuredDRTrackCount == rhs.measuredDRTrackCount
            && lhs.palette == rhs.palette
            && lhs.textSize == rhs.textSize
    }

    var body: some View {
        Chart(Array(items.enumerated()), id: \.element.id) { index, bucket in
            BarMark(
                x: .value("DR Bucket", bucket.kind.displayLabel),
                y: .value("Tracks", bucket.trackCount),
                width: .fixed(28)
            )
            .foregroundStyle(
                bucket.kind.isCaution
                    ? SKTokens.cautionColor
                    : (bucket.kind == .drHigh ? palette.chartStep(0) : palette.chartStep(min(4, index + 1)))
            )
            .cornerRadius(SKTokens.artworkRadius)
            .annotation(position: .top, alignment: .center, spacing: 4) {
                if bucket.trackCount > 0 {
                    HStack(spacing: 2) {
                        if bucket.kind.isCaution {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.caption2)
                        }
                        Text("\(bucket.trackCount)")
                    }
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(bucket.kind.isCaution ? palette.cautionTextColor : palette.secondaryInk)
                    .monospacedDigit()
                }
            }
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let xPos = location.x - origin.x
                        if let label: String = proxy.value(atX: xPos),
                           let kind = DynamicRangeBucketKind(rawValue: label) {
                            onSelectDR(kind)
                        }
                    }
            }
        }
        .frame(height: 220)
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: String(localized: "Dynamic Range histogram"),
                summary: String(localized: "Dynamic range distribution across \(measuredDRTrackCount) measured tracks."),
                categoryAxisTitle: String(localized: "DR Bucket"),
                valueAxisTitle: String(localized: "Tracks"),
                valueUnitSuffix: String(localized: " tracks"),
                points: items.map { ($0.kind.displayLabel, Double($0.trackCount)) }
            )
        )
    }
}

private struct SpectralIntegrityChartView: View, Equatable {
    let segments: [IntegrityInsightSegment]
    let totalTrackCount: Int
    let suspectCount: Int
    let palette: SKTokens.Palette
    let onSelectKind: (IntegritySegmentKind) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.segments == rhs.segments
            && lhs.totalTrackCount == rhs.totalTrackCount
            && lhs.suspectCount == rhs.suspectCount
            && lhs.palette == rhs.palette
    }

    static func color(for kind: IntegritySegmentKind, palette: SKTokens.Palette) -> Color {
        switch kind {
        case .verifiedHiRes: return palette.chartStep(0)
        case .verifiedLossless: return palette.chartStep(1)
        case .lossy: return palette.chartStep(3)
        case .suspect: return SKTokens.cautionColor
        case .inconclusive: return palette.chartStep(2)
        case .unscanned: return palette.chartStep(4)
        }
    }

    var body: some View {
        Chart(segments) { seg in
            BarMark(
                xStart: .value("Start", seg.rangeStart),
                xEnd: .value("End", seg.rangeEnd),
                y: .value("Category", "Integrity")
            )
            .foregroundStyle(Self.color(for: seg.kind, palette: palette))
        }
        .chartXScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let xPos = location.x - origin.x
                        if let pct: Double = proxy.value(atX: xPos),
                           let hit = segments.first(where: { pct >= $0.rangeStart && pct <= $0.rangeEnd }) {
                            onSelectKind(hit.kind)
                        }
                    }
            }
        }
        .frame(height: 36)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: String(localized: "Spectral integrity breakdown"),
                summary: String(localized: "\(countText(suspectCount, "suspect file")) out of \(totalTrackCount) tracks."),
                categoryAxisTitle: String(localized: "Verdict"),
                valueAxisTitle: String(localized: "Tracks"),
                valueUnitSuffix: String(localized: " tracks"),
                points: segments.map { ($0.kind.displayLabel, Double($0.trackCount)) }
            )
        )
    }
}

private struct StorageInsightChartView: View, Equatable {
    let items: [FormatInsightBucket]
    let totalText: String
    let freeText: String
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectFormat: (AudioFormat) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items
            && lhs.totalText == rhs.totalText
            && lhs.freeText == rhs.freeText
            && lhs.palette == rhs.palette
            && lhs.textSize == rhs.textSize
    }

    var body: some View {
        let maxGB = max(0.1, items.map(\.gigabytes).max() ?? 0.1)
        Chart(Array(items.enumerated()), id: \.element.id) { index, bucket in
            BarMark(
                x: .value("GB", bucket.gigabytes),
                y: .value("Format", bucket.label),
                height: .fixed(22)
            )
            .foregroundStyle(index == 0 ? palette.accent : palette.chartStep(min(4, index)))
            .cornerRadius(SKTokens.artworkRadius)
            .annotation(position: .trailing, alignment: .leading, spacing: 4) {
                Text(shownNumber("%.1f GB", bucket.gigabytes))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
            }
        }
        .chartXScale(domain: 0...(maxGB * 1.18))
        .chartYScale(range: .plotDimension(padding: 8))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(preset: .extended, position: .leading, values: items.map(\.label)) { _ in
                AxisValueLabel(collisionResolution: .disabled)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let yPos = location.y - origin.y
                        if let label: String = proxy.value(atY: yPos),
                           let match = items.first(where: { $0.label == label }) {
                            onSelectFormat(match.format)
                        }
                    }
            }
        }
        .frame(height: max(56, CGFloat(max(1, items.count)) * 34 + 16))
        .frame(minHeight: 220, alignment: .top)
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: String(localized: "Storage by format"),
                summary: String(localized: "Total library size \(totalText)\(freeText)."),
                categoryAxisTitle: String(localized: "Format"),
                valueAxisTitle: String(localized: "Size (GB)"),
                valueUnitSuffix: " GB",
                points: items.map { ($0.label, $0.gigabytes) }
            )
        )
    }
}

private struct TopArtistsInsightChartView: View, Equatable {
    let items: [TopArtistInsightBucket]
    let sortMode: TopArtistSortMode
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onSelectArtist: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items
            && lhs.sortMode == rhs.sortMode
            && lhs.palette == rhs.palette
            && lhs.textSize == rhs.textSize
    }

    var body: some View {
        let maxVal = max(1.0, Double(items.map { sortMode == .byPlays ? $0.playCount : $0.trackCount }.max() ?? 1))
        Chart(Array(items.enumerated()), id: \.element.id) { index, bucket in
            let value = sortMode == .byPlays ? bucket.playCount : bucket.trackCount
            BarMark(
                x: .value(sortMode == .byPlays ? "Plays" : "Tracks", value),
                y: .value("Artist", bucket.artist),
                height: .fixed(20)
            )
            .foregroundStyle(index == 0 ? palette.accent : palette.chartStep(min(4, index / 2 + 1)))
            .cornerRadius(SKTokens.artworkRadius)
            .annotation(position: .trailing, alignment: .leading, spacing: 4) {
                Text("\(value)")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
            }
        }
        .chartXScale(domain: 0...(maxVal * 1.18))
        .chartYScale(range: .plotDimension(padding: 6))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(preset: .extended, position: .leading, values: items.map(\.artist)) { _ in
                AxisValueLabel(collisionResolution: .disabled)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.ink)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let origin = geo[plotFrame].origin
                        let yPos = location.y - origin.y
                        if let artistName: String = proxy.value(atY: yPos) {
                            onSelectArtist(artistName)
                        }
                    }
            }
        }
        .frame(height: max(120, CGFloat(max(1, items.count)) * 28 + 16))
        .frame(minHeight: 220, alignment: .top)
        .accessibilityChartDescriptor(
            SKBarChartAXDescriptor(
                title: sortMode == .byPlays ? String(localized: "Top artists by plays") : String(localized: "Top artists by tracks"),
                summary: items.first.map { String(localized: "Top artist: \($0.artist).") } ?? String(localized: "No artists."),
                categoryAxisTitle: String(localized: "Artist"),
                valueAxisTitle: sortMode == .byPlays ? String(localized: "Plays") : String(localized: "Tracks"),
                valueUnitSuffix: sortMode == .byPlays ? String(localized: " plays") : String(localized: " tracks"),
                points: items.map { ($0.artist, Double(sortMode == .byPlays ? $0.playCount : $0.trackCount)) }
            )
        )
    }
}
