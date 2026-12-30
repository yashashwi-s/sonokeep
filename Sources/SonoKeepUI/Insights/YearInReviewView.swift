import Accessibility
import AppKit
import Charts
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Year in Review Export Configuration (Opus Spec §5)

public enum YearInReviewExportPreset: String, CaseIterable, Identifiable, Sendable, Hashable {
    case story
    case square
    case wide

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .story: return String(localized: "Story 1080x1920")
        case .square: return String(localized: "Square 1080x1080")
        case .wide: return String(localized: "Wide 1920x1080")
        }
    }

    public var shortLabel: String {
        switch self {
        case .story: return String(localized: "Story")
        case .square: return String(localized: "Square")
        case .wide: return String(localized: "Wide")
        }
    }

    public var pixelSize: CGSize {
        switch self {
        case .story: return CGSize(width: 1080, height: 1920)
        case .square: return CGSize(width: 1080, height: 1080)
        case .wide: return CGSize(width: 1920, height: 1080)
        }
    }
}

public enum YearInReviewExportTheme: String, CaseIterable, Identifiable, Sendable, Hashable {
    case paper = "Paper"
    case graphite = "Graphite"
    case mono = "Mono"

    public var id: String { rawValue }

    public var skPalette: SKTokens.Palette {
        switch self {
        case .paper: return SKTokens.palette(for: .braunPaper, increaseContrast: false)
        case .graphite: return SKTokens.palette(for: .braunGraphite, increaseContrast: false)
        case .mono: return SKTokens.palette(for: .studioMono, increaseContrast: false)
        }
    }
}

public enum YearInReviewExportModule: String, CaseIterable, Identifiable, Sendable, Hashable {
    case heroMetrics = "Hero Metrics"
    case topArtists = "Top Artists"
    case topAlbums = "Top Albums"
    case peakHeatmap = "Peak Listening"
    case audioPurity = "Audio Purity"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .heroMetrics: return String(localized: "Hero Metrics")
        case .topArtists: return String(localized: "Top Artists")
        case .topAlbums: return String(localized: "Top Albums")
        case .peakHeatmap: return String(localized: "Peak Listening")
        case .audioPurity: return String(localized: "Audio Purity")
        }
    }

    public static let minimumSelectionCount = 3
    public static let maximumSelectionCount = 5
}

public struct YearInReviewExportConfiguration: Equatable, Sendable {
    public var preset: YearInReviewExportPreset
    public var theme: YearInReviewExportTheme
    public var selectedModules: Set<YearInReviewExportModule>
    public var hideTrackTitles: Bool
    public var bitPerfectPercent: Double?

    public init(
        preset: YearInReviewExportPreset = .square,
        theme: YearInReviewExportTheme = .paper,
        selectedModules: Set<YearInReviewExportModule> = Set(YearInReviewExportModule.allCases),
        hideTrackTitles: Bool = false,
        bitPerfectPercent: Double? = nil
    ) {
        self.preset = preset
        self.theme = theme
        self.selectedModules = Self.clampedModules(selectedModules)
        self.hideTrackTitles = hideTrackTitles
        self.bitPerfectPercent = bitPerfectPercent
    }

    public static func clampedModules(_ modules: Set<YearInReviewExportModule>) -> Set<YearInReviewExportModule> {
        var result = modules
        if result.count < YearInReviewExportModule.minimumSelectionCount {
            for mod in YearInReviewExportModule.allCases where result.count < YearInReviewExportModule.minimumSelectionCount {
                result.insert(mod)
            }
        }
        return result
    }
}

// MARK: - Year in Review Gate Helper

public enum YearInReviewGate {
    public static let unlockMessage = String(localized: "Your Year in Review unlocks after 10 hours of listening.")

    public static func isUnlocked(report: YearInReviewReport) -> Bool {
        report.isUnlocked
    }

    public static func progressFraction(report: YearInReviewReport) -> Double {
        max(0.0, min(1.0, report.totalListeningHours / YearInReviewReport.unlockThresholdHours))
    }
}

// MARK: - Accessibility Descriptor for 7x24 Peak Listening Heatmap

struct PeakHeatmapAXDescriptor: AXChartDescriptorRepresentable {
    let heatmap: [[Int]]
    let peakSummary: String

    private static let dayNames: [String] = {
        let symbols = Calendar.gregorianHere.shortStandaloneWeekdaySymbols
        return Array(symbols[1...] + symbols[..<1])
    }()

    func makeChartDescriptor() -> AXChartDescriptor {
        var points: [AXDataPoint] = []
        var categories: [String] = []
        var maxCount = 1
        for day in 0..<min(7, heatmap.count) {
            for hour in 0..<min(24, heatmap[day].count) {
                let count = heatmap[day][hour]
                if count > maxCount { maxCount = count }
                if count > 0 {
                    let label = String(format: "%@ %02d:00", Self.dayNames[day], hour)
                    categories.append(label)
                    points.append(AXDataPoint(x: label, y: Double(count)))
                }
            }
        }
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: String(localized: "Day and hour"),
            categoryOrder: categories.isEmpty ? [String(localized: "None")] : categories
        )
        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Plays"),
            range: 0...Double(maxCount),
            gridlinePositions: []
        ) { val in
            String(localized: "\(Int(clamped: val.rounded())) plays")
        }
        let series = AXDataSeriesDescriptor(
            name: String(localized: "Peak listening heatmap"),
            isContinuous: false,
            dataPoints: points
        )
        return AXChartDescriptor(
            title: String(localized: "Peak Listening"),
            summary: peakSummary,
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: [series]
        )
    }
}

// MARK: - YearInReviewView (Opus Spec §5, 12-Column Braun Editorial Grid)

public struct YearInReviewView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public var reportOverride: YearInReviewReport?
    public var bitPerfectMinutesPercentOverride: Double?

    @State private var selectedYear: Int
    @State private var availableYears: [Int]
    /// Until then, the page may open on the year before.
    @State private var hasChosenYear: Bool
    @State private var report: YearInReviewReport?
    @State private var isLoading: Bool = false
    @State private var showEdition = false
    @State private var showExportSheet: Bool = false
    @State private var loadTask: Task<Void, Never>?

    private let service = YearInReviewService()

    public init(
        initialYear: Int? = nil,
        reportOverride: YearInReviewReport? = nil,
        bitPerfectMinutesPercentOverride: Double? = nil
    ) {
        let currentYear = Calendar.gregorianHere.component(.year, from: Date())
        let chosen = reportOverride?.year ?? initialYear ?? currentYear
        self.reportOverride = reportOverride
        self.bitPerfectMinutesPercentOverride = bitPerfectMinutesPercentOverride
        _selectedYear = State(initialValue: chosen)
        _availableYears = State(initialValue: [chosen])
        _hasChosenYear = State(initialValue: reportOverride != nil || initialYear != nil)
        _report = State(initialValue: reportOverride)
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var bitPerfectPercent: Double? {
        // The library does not record how each play reached the output, so there is no figure for a whole year.
        bitPerfectMinutesPercentOverride.map { max(0, min(100, $0)) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(palette.hairline)

            // Not worked out yet is not the same as nothing heard.
            if report == nil {
                VStack(spacing: SKTokens.space12) {
                    Spacer()
                    ProgressView()
                        .controlSize(.regular)
                    Text("Computing \(String(selectedYear)) report locally…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report {
                if !YearInReviewGate.isUnlocked(report: report) {
                    lockedEmptyState(for: report)
                } else {
                    editorialReportBody(report)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .task(id: "\(selectedYear)-\(appState.libraryDataRevision)") {
            if reportOverride == nil {
                if report?.year != selectedYear {
                    report = nil
                }
                await loadReportAsync(for: selectedYear)
            }
        }
        .sheet(isPresented: $showEdition) {
            ArchiveEditionSheet(review: report).skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showExportSheet) {
            if let report {
                YearInReviewExportSheet(
                    report: report,
                    bitPerfectPercent: bitPerfectPercent
                )
                .skThemedPresentation(appState: appState)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: SKTokens.space16) {
            Menu {
                ForEach(availableYears, id: \.self) { yr in
                    Button(String(yr)) {
                        hasChosenYear = true
                        selectedYear = yr
                    }
                }
            } label: {
                (Text(verbatim: "\(selectedYear) ")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                 + Text(Image(systemName: "chevron.down"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk))
                .monospacedDigit()
                .padding(.horizontal, SKTokens.space12)
                .padding(.vertical, 5)
                .frame(minHeight: 26)
                .background(palette.background)
                    .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .stroke(palette.hairline, lineWidth: hairline)
                    )
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("Select review year, currently \(String(selectedYear))"))

            Spacer()

            Text("Computed on this Mac. Nothing leaves it.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            Button("Archive Edition…") { showEdition = true }
                .controlSize(.small).disabled(isLoading)
            if let report, YearInReviewGate.isUnlocked(report: report) {
                Button("Export Card…") {
                    showExportSheet = true
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .frame(minHeight: 24)
                .help("Export a shareable Year in Review PNG card")
            }
        }
        .padding(.horizontal, SKTokens.space24)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - Locked Empty State (< 10 hours)

    private func lockedEmptyState(for report: YearInReviewReport) -> some View {
        let fraction = YearInReviewGate.progressFraction(report: report)
        return VStack(spacing: SKTokens.space16) {
            Spacer()
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                Text(YearInReviewGate.unlockMessage)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(palette.hairline)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(palette.accent)
                            .frame(width: max(2, geo.size.width * CGFloat(fraction)))
                    }
                }
                .frame(height: 3)
                .accessibilityLabel("Listening progress toward 10 hours")
                .accessibilityValue("\(shownNumber("%.1f", report.totalListeningHours)) of 10 hours")
            }
            .frame(maxWidth: 380)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(SKTokens.space24)
    }

    // MARK: - Unlocked 12-Column Editorial Report (24pt gutter)

    private func editorialReportBody(_ report: YearInReviewReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SKTokens.space24) {
                heroMetricsRow(report)

                hairlineRule

                // 12-column editorial split: Left 6 cols (Top Artists + Top Tracks) | Right 6 cols (Top Albums)
                HStack(alignment: .top, spacing: SKTokens.space24) {
                    VStack(alignment: .leading, spacing: SKTokens.space24) {
                        topArtistsSection(report.topArtists)
                        hairlineRule
                        topTracksSection(report.topTracks)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: SKTokens.space24) {
                        topAlbumsSection(report.topAlbums)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                hairlineRule

                // Peak Listening 7x24 Heatmap + Monthly 12-bar strip
                peakListeningSection(report)
                monthlyStripSection(report)

                hairlineRule

                puritySection(report)

                hairlineRule

                hiddenGemsSection(report.hiddenGems)
            }
            .padding(SKTokens.space24)
            .frame(maxWidth: 1120, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var hairlineRule: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: hairline)
    }

    // MARK: - Hero Metrics Row (No count-up animations!)

    private func heroMetricsRow(_ report: YearInReviewReport) -> some View {
        let hoursStr = formatHoursHero(report.totalListeningHours)
        let playsStr = formatInteger(report.totalPlayCount)
        let playsSub = report.playCountDeltaText.map { "(\($0))" } ?? String(localized: "total plays")
        let albumsStr = formatInteger(report.newAlbumsAddedCount)
        let drStr = report.averageDR14.map { shownNumber("DR %.1f", $0) } ?? "-"

        return HStack(alignment: .top, spacing: SKTokens.space24) {
            heroMetricBlock(value: hoursStr, label: String(localized: "listening time"), highlight: true)
            heroMetricBlock(value: playsStr, label: playsSub, highlight: false)
            heroMetricBlock(value: albumsStr, label: String(localized: "new albums added"), highlight: false)
            heroMetricBlock(value: drStr, label: String(localized: "avg of what you played"), highlight: false)
        }
    }

    private func heroMetricBlock(value: String, label: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space4) {
            Text(value)
                .font(SKTokens.reportHeroFont(compact: textSize == .compact))
                .foregroundStyle(highlight ? palette.accent : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Top 5 Artists, Top 5 Albums (1 Cover Row), Top 10 Tracks

    private func topArtistsSection(_ artists: [YearInReviewArtistItem]) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text("TOP ARTISTS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            if artists.isEmpty {
                Text("No artist plays recorded.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(artists.prefix(5).enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: SKTokens.space12) {
                            Text(String(format: "%02d", idx + 1))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(idx == 0 ? palette.accent : palette.tertiaryInk)
                                .monospacedDigit()
                                .frame(width: 22, alignment: .leading)

                            Text(item.artist)
                                .font(SKTokens.bodyFont(textSize, weight: idx == 0 ? .semibold : .regular))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)

                            Spacer()

                            Text(formatHoursRight(item.listeningHours, plays: item.playCount))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .monospacedDigit()
                        }
                        .padding(.vertical, SKTokens.space8)

                        if idx < min(5, artists.count) - 1 {
                            hairlineRule
                        }
                    }
                }
            }
        }
    }

    private func topAlbumsSection(_ albums: [YearInReviewAlbumItem]) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text("TOP ALBUMS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            if albums.isEmpty {
                Text("No album plays recorded.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                HStack(alignment: .top, spacing: SKTokens.space12) {
                    ForEach(Array(albums.prefix(5))) { album in
                        VStack(alignment: .leading, spacing: SKTokens.space4) {
                            CachedArtworkView(
                                hash: album.artworkHash,
                                size: 88,
                                cornerRadius: SKTokens.artworkRadius
                            )
                            Text(GroupedNames.shown(album.album))
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(GroupedNames.shown(album.albumArtist))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func topTracksSection(_ tracks: [YearInReviewTrackItem]) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text("TOP TRACKS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            if tracks.isEmpty {
                Text("No track plays recorded.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(tracks.prefix(10).enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: SKTokens.space12) {
                            Text(String(format: "%02d", idx + 1))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(idx == 0 ? palette.accent : palette.tertiaryInk)
                                .monospacedDigit()
                                .frame(width: 22, alignment: .leading)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text(item.artist)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Text(countText(item.playCount, "play"))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 6)

                        if idx < min(10, tracks.count) - 1 {
                            hairlineRule
                        }
                    }
                }
            }
        }
    }

    // MARK: - Peak Listening 7x24 Heatmap

    private func peakListeningSection(_ report: YearInReviewReport) -> some View {
        let weekdays = Calendar.gregorianHere.shortStandaloneWeekdaySymbols
        let dayLabels = Array(weekdays[1...] + weekdays[..<1])
        let maxVal = max(1, report.peakListeningHeatmap.flatMap { $0 }.max() ?? 1)

        return VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack(spacing: SKTokens.space12) {
                Text("PEAK LISTENING")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Text("·")
                    .foregroundStyle(palette.tertiaryInk)
                Text(report.peakSummary)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .monospacedDigit()
                Spacer()
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(0..<7, id: \.self) { day in
                    HStack(spacing: 3) {
                        Text(dayLabels[day])
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .frame(width: 30, alignment: .leading)

                        ForEach(0..<24, id: \.self) { hour in
                            let count = (day < report.peakListeningHeatmap.count && hour < report.peakListeningHeatmap[day].count)
                                ? report.peakListeningHeatmap[day][hour]
                                : 0
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(heatmapCellColor(count: count, maxVal: maxVal))
                                .frame(maxWidth: .infinity)
                                .frame(height: 16)
                                .help("\(dayLabels[day]) \(String(format: "%02d:00", hour)): \(countText(count, "play"))")
                        }
                    }
                }

                HStack {
                    Spacer().frame(width: 33)
                    Text("00:00")
                    Spacer()
                    Text("06:00")
                    Spacer()
                    Text("12:00")
                    Spacer()
                    Text("18:00")
                    Spacer()
                    Text("23:00")
                }
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.tertiaryInk)
                .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Peak listening heatmap. \(report.peakSummary)")
            .accessibilityChartDescriptor(
                PeakHeatmapAXDescriptor(heatmap: report.peakListeningHeatmap, peakSummary: report.peakSummary)
            )
        }
    }

    private func heatmapCellColor(count: Int, maxVal: Int) -> Color {
        guard count > 0 else { return palette.surface }
        let ratio = Double(count) / Double(max(1, maxVal))
        if ratio >= 0.85 { return palette.accent }
        if ratio >= 0.65 { return palette.chartStep(0) }
        if ratio >= 0.40 { return palette.chartStep(1) }
        if ratio >= 0.20 { return palette.chartStep(2) }
        return palette.chartStep(3)
    }

    // MARK: - Months 12-Bar Swift Charts Strip

    private func monthlyStripSection(_ report: YearInReviewReport) -> some View {
        let monthLabels = Calendar.gregorianHere.shortStandaloneMonthSymbols
        let counts = report.monthlyPlayCounts.count == 12
            ? report.monthlyPlayCounts
            : Array(repeating: 0, count: 12)
        let peakMonthIdx = counts.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
        let peakMonthVal = counts[peakMonthIdx]

        return VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text("MONTHS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            Chart(0..<12, id: \.self) { idx in
                BarMark(
                    x: .value("Month", monthLabels[idx]),
                    y: .value("Plays", counts[idx])
                )
                .foregroundStyle(idx == peakMonthIdx && peakMonthVal > 0 ? palette.accent : palette.chartStep(1))
                .cornerRadius(SKTokens.artworkRadius)
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel()
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .frame(height: 110)
            .accessibilityChartDescriptor(
                SKBarChartAXDescriptor(
                    title: String(localized: "Monthly listening plays"),
                    summary: peakMonthVal > 0
                        ? String(localized: "Peak month: \(monthLabels[peakMonthIdx]) with \(peakMonthVal) plays.")
                        : String(localized: "No monthly plays recorded."),
                    categoryAxisTitle: String(localized: "Month"),
                    valueAxisTitle: String(localized: "Plays"),
                    valueUnitSuffix: String(localized: " plays"),
                    points: (0..<12).map { (monthLabels[$0], Double(counts[$0])) }
                )
            )
        }
    }

    // MARK: - Purity Strip

    private func puritySection(_ report: YearInReviewReport) -> some View {
        let totalBlocks = 10
        let losslessBlocks = Int((report.purity.losslessPercent / 10.0).rounded())
        let suspectBlocks = report.purity.suspectPercent > 0 ? max(1, Int((report.purity.suspectPercent / 10.0).rounded())) : 0

        return VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text("PURITY")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: SKTokens.space16) {
                HStack(spacing: 4) {
                    ForEach(0..<totalBlocks, id: \.self) { idx in
                        let fillColor: Color = {
                            if idx < losslessBlocks {
                                return palette.accent
                            }
                            if idx >= totalBlocks - suspectBlocks && suspectBlocks > 0 {
                                return SKTokens.cautionColor
                            }
                            return palette.chartStep(4)
                        }()
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(fillColor)
                            .frame(width: 14, height: 14)
                    }
                }
                .accessibilityHidden(true)

                let bpSegment = bitPerfectPercent.map { String(localized: " · \(String(format: "%.0f", $0))% bit-perfect minutes") } ?? ""
                Text(
                    String(localized: "\(String(format: "%.0f", report.purity.losslessPercent))% lossless plays · \(String(format: "%.0f", report.purity.trueHiResPercent))% with hi-res content\(bpSegment) · \(String(format: "%.0f", report.purity.suspectPercent))% suspect files played")
                )
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Hidden Gems

    private func hiddenGemsSection(_ gems: [YearInReviewTrackItem]) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space8) {
                Text("HIDDEN GEMS")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Text("·")
                    .foregroundStyle(palette.tertiaryInk)
                Text("5 tracks replayed most from albums you otherwise rarely play")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }

            if gems.isEmpty {
                Text("Not enough album replay contrast recorded yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(gems.prefix(5).enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: SKTokens.space12) {
                            Text(String(format: "%02d", idx + 1))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .monospacedDigit()
                                .frame(width: 22, alignment: .leading)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text([item.artist, item.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Text(countText(item.playCount, "play"))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 6)

                        if idx < min(5, gems.count) - 1 {
                            hairlineRule
                        }
                    }
                }
            }
        }
    }

    // MARK: - Off-Main-Actor Data Load

    /// In the first weeks of January the new year holds next to nothing, and everybody comes for the one that just ended.
    nonisolated static func reportToOpen(year: Int, mayLookBack: Bool, compute: (Int) -> YearInReviewReport) -> YearInReviewReport {
        let report = compute(year)
        guard mayLookBack, !report.isUnlocked else { return report }
        let before = compute(year - 1)
        return before.isUnlocked ? before : report
    }

    private nonisolated static func verdicts(of tracks: [Track]) -> [UUID: SpectralVerdict] {
        var verdicts: [UUID: SpectralVerdict] = [:]
        verdicts.reserveCapacity(tracks.count)
        for t in tracks {
            if let raw = t.spectralVerdict, let v = SpectralVerdict(rawValue: raw) {
                verdicts[t.id] = v
            }
        }
        return verdicts
    }

    /// The report of `year` with everything heard until now, for a picture that is made without the page.
    @MainActor static func reportNow(of year: Int, in appState: AppState) async -> YearInReviewReport? {
        guard let events = try? await appState.database.fetchPlayHistory(limit: 500_000),
              let tracks = try? await appState.wholeLibraryTracks() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            YearInReviewService().computeReport(
                year: year, playEvents: events, libraryTracks: tracks, verdictsByTrackID: Self.verdicts(of: tracks)
            )
        }.value
    }

    private func loadReportAsync(for year: Int) async {
        isLoading = true
        // Cancelled for another year, this one says nothing about its loading.
        defer { if !Task.isCancelled { isLoading = false } }
        let database = appState.database
        let tracks = appState.allTracks
        let fallbackHistory = appState.playHistory
        let srv = service
        let mayLookBack = !hasChosenYear

        let events = (try? await database.fetchPlayHistory(limit: 500_000)) ?? fallbackHistory
        if Task.isCancelled { return }
        let computed = await Task.detached(priority: .userInitiated) {
            let cal = Calendar.gregorianHere
            var yearsSet = Set<Int>([cal.component(.year, from: Date()), year])
            for ev in events {
                yearsSet.insert(cal.component(.year, from: ev.playedAt))
            }
            let verdicts = Self.verdicts(of: tracks)
            let rep = Self.reportToOpen(year: year, mayLookBack: mayLookBack) {
                srv.computeReport(
                    year: $0,
                    playEvents: events,
                    libraryTracks: tracks,
                    verdictsByTrackID: verdicts,
                    calendar: cal
                )
            }
            return (rep, yearsSet.sorted(by: >))
        }.value

        if Task.isCancelled { return }
        if computed.0.year != selectedYear {
            hasChosenYear = true
            selectedYear = computed.0.year
        }
        self.report = computed.0
        self.availableYears = computed.1
        appState.latestYearInReviewReport = computed.0
    }

    // MARK: - Formatting Helpers

    private func formatHoursHero(_ hours: Double) -> String {
        if hours >= 100 {
            return "\(formatInteger(Int(clamped: hours.rounded()))) h"
        }
        return shownNumber("%.1f h", hours)
    }

    private func formatHoursRight(_ hours: Double, plays: Int) -> String {
        if hours >= 1.0 {
            return shownNumber("%.1f h", hours)
        }
        return countText(plays, "play")
    }

    private func formatInteger(_ value: Int) -> String {
        value.formatted()
    }
}

// MARK: - Fixed-Pixel SwiftUI Card Renderer (ImageRenderer + PNG Metadata)

@MainActor
public enum YearInReviewCardExportRenderer {

    public static func renderCGImage(
        report: YearInReviewReport,
        configuration: YearInReviewExportConfiguration,
        artworkByHash: [String: NSImage] = [:]
    ) -> CGImage? {
        let size = configuration.preset.pixelSize
        let exportColorScheme: ColorScheme = configuration.theme == .graphite ? .dark : .light
        let canvas = YearInReviewExportCardCanvas(
            report: report,
            configuration: configuration,
            artworkByHash: artworkByHash
        )
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, exportColorScheme)
        .preferredColorScheme(exportColorScheme)

        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1.0
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.cgImage
    }

    public static func renderPNGData(
        report: YearInReviewReport,
        configuration: YearInReviewExportConfiguration,
        artworkByHash: [String: NSImage] = [:]
    ) -> Data? {
        guard let cgImage = renderCGImage(
            report: report,
            configuration: configuration,
            artworkByHash: artworkByHash
        ) else {
            return nil
        }

        let summary = buildDescriptionSummary(report: report, hideTrackTitles: configuration.hideTrackTitles)
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let pngDict: [CFString: Any] = [
            kCGImagePropertyPNGDescription: summary,
            kCGImagePropertyPNGSoftware: "SonoKeep"
        ]
        let properties: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: pngDict
        ]
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }

    public static func buildDescriptionSummary(report: YearInReviewReport, hideTrackTitles: Bool) -> String {
        if hideTrackTitles {
            return report.accessibilityTextSummary + String(localized: " Track titles hidden.")
        }
        return report.accessibilityTextSummary
    }
}

// MARK: - Fixed-Pixel Export Card Canvas (Braun Editorial Grid)

struct YearInReviewExportCardCanvas: View {
    let report: YearInReviewReport
    let configuration: YearInReviewExportConfiguration
    let artworkByHash: [String: NSImage]

    private var palette: SKTokens.Palette {
        configuration.theme.skPalette
    }

    private var isWide: Bool {
        configuration.preset == .wide
    }

    private var isStory: Bool {
        configuration.preset == .story
    }

    var body: some View {
        let pad: CGFloat = isStory ? 64 : 56
        VStack(alignment: .leading, spacing: isStory ? 32 : 24) {
            // Header
            VStack(alignment: .leading, spacing: 14) {
                Rectangle()
                    .fill(palette.accent)
                    .frame(width: 48, height: 5)

                HStack(alignment: .firstTextBaseline) {
                    Text("\(String(report.year)) YEAR IN REVIEW")
                        .font(.system(size: isStory ? 42 : 36, weight: .light))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text("SONOKEEP")
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk)
                }

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)
            }

            // Hero metrics module
            if configuration.selectedModules.contains(.heroMetrics) {
                exportHeroMetrics
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            // Middle content grid (adapts to Story / Square / Wide)
            if isStory {
                VStack(alignment: .leading, spacing: 28) {
                    if configuration.selectedModules.contains(.topAlbums) {
                        exportTopAlbums(maxCount: 4, coverSize: 200)
                        Rectangle().fill(palette.hairline).frame(height: 1)
                    }
                    if configuration.selectedModules.contains(.topArtists) {
                        exportTopArtists(maxCount: 5)
                        Rectangle().fill(palette.hairline).frame(height: 1)
                    }
                    if configuration.selectedModules.contains(.peakHeatmap) {
                        exportHeatmap(cellHeight: 20)
                    }
                }
            } else if isWide {
                HStack(alignment: .top, spacing: 40) {
                    if configuration.selectedModules.contains(.topArtists) {
                        exportTopArtists(maxCount: 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        if configuration.selectedModules.contains(.topAlbums) {
                            exportTopAlbums(maxCount: 4, coverSize: 150)
                        }
                        if configuration.selectedModules.contains(.peakHeatmap) {
                            exportHeatmap(cellHeight: 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                // Square 1080x1080
                HStack(alignment: .top, spacing: 32) {
                    if configuration.selectedModules.contains(.topArtists) {
                        exportTopArtists(maxCount: 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        if configuration.selectedModules.contains(.topAlbums) {
                            exportTopAlbums(maxCount: 3, coverSize: 136)
                        }
                        if configuration.selectedModules.contains(.peakHeatmap) {
                            exportHeatmap(cellHeight: 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Spacer(minLength: 0)

            // Purity module
            if configuration.selectedModules.contains(.audioPurity) {
                Rectangle().fill(palette.hairline).frame(height: 1)
                exportPurityStrip
            }

            // Privacy Footer
            HStack {
                Text("Computed on this Mac. Nothing leaves it.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(palette.tertiaryInk)
                Spacer()
                if configuration.hideTrackTitles {
                    Text("TRACK TITLES HIDDEN")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.tertiaryInk)
                }
            }
        }
        .padding(pad)
        .background(palette.background)
    }

    private var exportHeroMetrics: some View {
        let hoursStr = report.totalListeningHours >= 100
            ? "\(Int(report.totalListeningHours.rounded())) h"
            : shownNumber("%.1f h", report.totalListeningHours)
        let drStr = report.averageDR14.map { shownNumber("DR %.1f", $0) } ?? "-"
        let playsSub = report.playCountDeltaText ?? String(localized: "total plays")

        return HStack(alignment: .top, spacing: 24) {
            exportMetric(value: hoursStr, label: String(localized: "listening time"), accent: true)
            exportMetric(value: "\(report.totalPlayCount)", label: playsSub, accent: false)
            exportMetric(value: "\(report.newAlbumsAddedCount)", label: String(localized: "new albums"), accent: false)
            exportMetric(value: drStr, label: String(localized: "avg DR"), accent: false)
        }
    }

    private func exportMetric(value: String, label: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(value)
                .font(.system(size: isStory ? 54 : 46, weight: .light).monospacedDigit())
                .foregroundStyle(accent ? palette.accent : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(palette.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exportTopArtists(maxCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("TOP ARTISTS")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk)

            VStack(spacing: 10) {
                ForEach(Array(report.topArtists.prefix(maxCount).enumerated()), id: \.element.id) { idx, artist in
                    HStack {
                        Text(String(format: "%02d", idx + 1))
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .foregroundStyle(idx == 0 ? palette.accent : palette.tertiaryInk)
                            .frame(width: 30, alignment: .leading)
                        Text(artist.artist)
                            .font(.system(size: 18, weight: idx == 0 ? .semibold : .regular))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Spacer()
                        Text(artist.listeningHours >= 1 ? shownNumber("%.1f h", artist.listeningHours) : countText(artist.playCount, "play"))
                            .font(.system(size: 14, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    if idx < min(maxCount, report.topArtists.count) - 1 {
                        Rectangle().fill(palette.hairline).frame(height: 1)
                    }
                }
            }

            if !configuration.hideTrackTitles && !report.topTracks.isEmpty {
                Spacer().frame(height: 8)
                Text("TOP TRACKS")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk)
                VStack(spacing: 6) {
                    ForEach(Array(report.topTracks.prefix(3).enumerated()), id: \.element.id) { idx, track in
                        HStack {
                            Text(String(format: "%02d", idx + 1))
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.tertiaryInk)
                                .frame(width: 28, alignment: .leading)
                            Text(track.title)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Spacer()
                            Text("\(track.playCount)x")
                                .font(.system(size: 13, weight: .regular, design: .monospaced))
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
            }
        }
    }

    private func exportTopAlbums(maxCount: Int, coverSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("TOP ALBUMS")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk)

            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(report.topAlbums.prefix(maxCount))) { album in
                    VStack(alignment: .leading, spacing: 6) {
                        ZStack {
                            if let hash = album.artworkHash, let nsImg = artworkByHash[hash] {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Rectangle().fill(palette.surface)
                                Text(String(album.album.prefix(2)).uppercased())
                                    .font(.system(size: 26, weight: .light))
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                        .frame(width: coverSize, height: coverSize)
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                .stroke(palette.hairline, lineWidth: 1)
                        )

                        Text(GroupedNames.shown(album.album))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .frame(width: coverSize, alignment: .leading)
                        Text(GroupedNames.shown(album.albumArtist))
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: coverSize, alignment: .leading)
                    }
                }
            }
        }
    }

    private func exportHeatmap(cellHeight: CGFloat) -> some View {
        let maxVal = max(1, report.peakListeningHeatmap.flatMap { $0 }.max() ?? 1)
        let days = YearInReviewReport.weekdayLetters()
        return VStack(alignment: .leading, spacing: 10) {
            Text("PEAK LISTENING · \(report.peakSummary.uppercased())")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk)

            VStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { day in
                    HStack(spacing: 3) {
                        Text(days[day])
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.tertiaryInk)
                            .frame(width: 18, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            let count = (day < report.peakListeningHeatmap.count && hour < report.peakListeningHeatmap[day].count)
                                ? report.peakListeningHeatmap[day][hour]
                                : 0
                            let ratio = Double(count) / Double(maxVal)
                            let fill: Color = count == 0
                                ? palette.surface
                                : (ratio >= 0.85 ? palette.accent : palette.ink.opacity(0.18 + ratio * 0.72))
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(fill)
                                .frame(maxWidth: .infinity)
                                .frame(height: cellHeight)
                        }
                    }
                }
            }
        }
    }

    private var exportPurityStrip: some View {
        let filled = Int((report.purity.losslessPercent / 10.0).rounded())
        let bitPerfectSegment = configuration.bitPerfectPercent.map { String(localized: " · \(String(format: "%.0f", $0))% bit-perfect") } ?? ""
        return HStack(spacing: 16) {
            HStack(spacing: 4) {
                ForEach(0..<10, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(i < filled ? palette.accent : palette.surface)
                        .frame(width: 14, height: 14)
                }
            }
            Text(
                String(localized: "PURITY  \(String(format: "%.0f", report.purity.losslessPercent))% lossless · \(String(format: "%.0f", report.purity.trueHiResPercent))% hi-res content\(bitPerfectSegment) · \(String(format: "%.0f", report.purity.suspectPercent))% suspect")
            )
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .foregroundStyle(palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }
}

// MARK: - NSSharingServicePicker Button Bridge

private struct SharePickerButton: NSViewRepresentable {
    let title: String
    let accessibilityLabelText: String
    let itemsProvider: () -> [Any]

    init(
        title: String,
        accessibilityLabel: String = String(localized: "Share Year in Review card"),
        itemsProvider: @escaping () -> [Any]
    ) {
        self.title = title
        self.accessibilityLabelText = accessibilityLabel
        self.itemsProvider = itemsProvider
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.showPicker(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.setAccessibilityLabel(accessibilityLabelText)
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        nsView.title = title
        nsView.setAccessibilityLabel(accessibilityLabelText)
        context.coordinator.itemsProvider = itemsProvider
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(itemsProvider: itemsProvider)
    }

    final class Coordinator: NSObject {
        var itemsProvider: () -> [Any]

        init(itemsProvider: @escaping () -> [Any]) {
            self.itemsProvider = itemsProvider
        }

        @objc func showPicker(_ sender: NSButton) {
            let items = itemsProvider()
            guard !items.isEmpty else { return }
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

// MARK: - YearInReviewExportSheet (Opus Spec §5)

public struct YearInReviewExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @EnvironmentObject private var appState: AppState

    public let report: YearInReviewReport
    public let bitPerfectPercent: Double?

    @State private var preset: YearInReviewExportPreset = .square
    @State private var theme: YearInReviewExportTheme = .paper
    @State private var selectedModules: Set<YearInReviewExportModule> = Set(YearInReviewExportModule.allCases)
    @State private var hideTrackTitles: Bool = false
    @State private var artworkByHash: [String: NSImage] = [:]
    @State private var statusMessage: String?

    public init(report: YearInReviewReport, bitPerfectPercent: Double? = nil) {
        self.report = report
        self.bitPerfectPercent = bitPerfectPercent
    }

    private var configuration: YearInReviewExportConfiguration {
        YearInReviewExportConfiguration(
            preset: preset,
            theme: theme,
            selectedModules: selectedModules,
            hideTrackTitles: hideTrackTitles,
            bitPerfectPercent: bitPerfectPercent
        )
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export \(String(report.year)) Card")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Rendered locally at \(String(Int(preset.pixelSize.width)))×\(String(Int(preset.pixelSize.height))) px PNG with embedded text summary.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .monospacedDigit()
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(SKTokens.space16)
            .background(palette.surface)

            Divider().overlay(palette.hairline)

            HStack(alignment: .top, spacing: 0) {
                // Left Controls
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("PRESET")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityAddTraits(.isHeader)
                        Picker("Preset", selection: $preset) {
                            ForEach(YearInReviewExportPreset.allCases) { p in
                                Text(p.shortLabel).tag(p)
                            }
                        }
                        .segmentedSwitch()
                        .labelsHidden()
                        .accessibilityLabel("Card aspect ratio preset")
                        Text(preset.displayName)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .monospacedDigit()
                    }

                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("THEME")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityAddTraits(.isHeader)
                        Picker("Theme", selection: $theme) {
                            ForEach(YearInReviewExportTheme.allCases) { t in
                                Text(LocalizedStringKey(t.rawValue)).tag(t)
                            }
                        }
                        .segmentedSwitch()
                        .labelsHidden()
                        .accessibilityLabel("Card color theme")
                    }

                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("MODULES (3-5)")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityAddTraits(.isHeader)

                        ForEach(YearInReviewExportModule.allCases) { mod in
                            let isOn = selectedModules.contains(mod)
                            let cannotDisable = isOn && selectedModules.count <= YearInReviewExportModule.minimumSelectionCount
                            Toggle(mod.displayName, isOn: Binding(
                                get: { selectedModules.contains(mod) },
                                set: { enabled in
                                    if enabled {
                                        selectedModules.insert(mod)
                                    } else if selectedModules.count > YearInReviewExportModule.minimumSelectionCount {
                                        selectedModules.remove(mod)
                                    }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .font(SKTokens.bodyFont(textSize))
                            .disabled(cannotDisable)
                        }
                    }

                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("PRIVACY")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityAddTraits(.isHeader)

                        Toggle("Hide track titles", isOn: $hideTrackTitles)
                            .toggleStyle(.checkbox)
                            .font(SKTokens.bodyFont(textSize))
                    }

                    Spacer()

                    if let statusMessage {
                        Text(statusMessage)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .padding(SKTokens.space16)
                .frame(width: 260, alignment: .topLeading)
                .background(palette.surface)

                Divider().overlay(palette.hairline)

                // Live Preview Pane
                GeometryReader { geo in
                    let target = preset.pixelSize
                    let availW = max(120, geo.size.width - 32)
                    let availH = max(120, geo.size.height - 32)
                    let scale = min(availW / target.width, availH / target.height)
                    ZStack {
                        palette.background
                        YearInReviewExportCardCanvas(
                            report: report,
                            configuration: configuration,
                            artworkByHash: artworkByHash
                        )
                        .environment(\.colorScheme, configuration.theme == .graphite ? .dark : .light)
                        .frame(width: target.width, height: target.height)
                        .scaleEffect(scale)
                        .frame(width: target.width * scale, height: target.height * scale)
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                                .stroke(palette.hairline, lineWidth: hairline)
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider().overlay(palette.hairline)

            // Bottom Action Bar
            HStack(spacing: SKTokens.space12) {
                Button("Copy") {
                    copyCardToPasteboard()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 24)

                SharePickerButton(
                    title: String(localized: "Share"),
                    accessibilityLabel: String(localized: "Share Year in Review card")
                ) {
                    guard let data = YearInReviewCardExportRenderer.renderPNGData(
                        report: report,
                        configuration: configuration,
                        artworkByHash: artworkByHash
                    ), let img = NSImage(data: data) else {
                        return []
                    }
                    return [img]
                }
                .frame(width: 72, height: 24)

                Spacer()

                // One primary button
                Button("Save PNG…") {
                    saveCardToDisk()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .frame(minHeight: 24)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, SKTokens.space16)
            .padding(.vertical, SKTokens.space12)
            .background(palette.surface)
        }
        .frame(width: 780, height: 560)
        .task {
            await preloadTopAlbumArtwork()
        }
    }

    private func preloadTopAlbumArtwork() async {
        var loaded: [String: NSImage] = [:]
        for album in report.topAlbums.prefix(5) {
            guard let hash = album.artworkHash, !hash.isEmpty, loaded[hash] == nil else { continue }
            if let img = await appState.artworkCache.loadThumbnail(
                hash: hash,
                maxPixelSize: 384,
                database: appState.database
            ) {
                loaded[hash] = img
            }
        }
        artworkByHash = loaded
    }

    private func copyCardToPasteboard() {
        guard let pngData = YearInReviewCardExportRenderer.renderPNGData(
            report: report,
            configuration: configuration,
            artworkByHash: artworkByHash
        ) else {
            statusMessage = String(localized: "Could not render card image.")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        statusMessage = String(localized: "Copied PNG to clipboard.")
    }

    private func saveCardToDisk() {
        guard let pngData = YearInReviewCardExportRenderer.renderPNGData(
            report: report,
            configuration: configuration,
            artworkByHash: artworkByHash
        ) else {
            statusMessage = String(localized: "Could not render card image.")
            return
        }
        let filename = "SonoKeep-\(report.year)-\(preset.shortLabel.lowercased()).png"
        guard let destURL = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Save Year in Review Card"),
            defaultFilename: filename,
            allowedContentTypes: [.png]
        ) else {
            return
        }
        do {
            try pngData.write(to: destURL, options: .atomic)
            statusMessage = String(localized: "Saved \(destURL.lastPathComponent).")
        } catch {
            statusMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save Year in Review card."))
        }
    }
}
