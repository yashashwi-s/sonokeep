import Accessibility
import SonoKeepAudio
import SonoKeepCore
import SwiftUI

/// Wave L1 Mastering Atlas — library-wide DR-by-Year scatter plot with per-year median & IQR band
/// plus thermally respectful background measurement of unmeasured tracks.
public struct MobileMasteringAtlasView: View {
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openMobileImportHub) private var openImportHub
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    @State private var summary: MasteringAtlasSummary = .empty
    @State private var isLoading: Bool = true
    @State private var selectedPoint: MasteringAtlasAlbumPoint?
    /// The library album behind the selected dot.
    @State private var selectedAlbumID: String?

    @State private var isScanning: Bool = false
    @State private var scanCompleted: Int = 0
    @State private var scanTotal: Int = 0
    @State private var scanPauseReason: String?
    /// What the last measuring did. The box with its progress is gone once every song is measured.
    @State private var scanResult: String?
    @State private var scanTask: Task<Void, Never>?
    @State private var scanID = UUID()
    /// Measured since this screen opened. The song list only learns about them at the end.
    @State private var measuredIDs: Set<UUID> = []
    @State private var goesOnWhenBack = false

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var plottedPoints: [MasteringAtlasAlbumPoint] {
        summary.points.filter { $0.year != nil }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBlock

                if summary.missingTrackCount > 0 || isScanning {
                    measurementBanner
                }

                if isLoading && summary.points.isEmpty {
                    ProgressView("Loading Mastering Atlas…")
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if plottedPoints.isEmpty {
                    emptyPlotCard
                } else {
                    scatterPlotCard
                }

                if let selected = selectedPoint {
                    selectedAlbumCard(selected)
                }

                if !summary.points.isEmpty {
                    unplottedOrTopList
                }
            }
            .padding(16)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Mastering Atlas")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.searchIndexVersion) {
            await loadSummary()
        }
        .task(id: selectedPoint?.albumKey) {
            await findSelectedAlbum()
        }
        .onAppear {
            guard goesOnWhenBack else { return }
            goesOnWhenBack = false
            startBackgroundMeasurement()
        }
        .onDisappear {
            goesOnWhenBack = isScanning
            scanTask?.cancel()
            scanTask = nil
            isScanning = false
        }
    }

    // MARK: - Header & Measurement Controls

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("\(summary.measuredAlbumCount) of \(summary.totalAlbumCount) albums measured")
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk.color)
                if let medianDR = MasteringAtlasBuilder.median(summary.points.map(\.medianDR)) {
                    Text(String(localized: "· Median DR \(shownNumber("%.1f", medianDR))"))
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.terracottaLow.color)
                }
            }
            if let scanResult {
                Text(scanResult)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            }
        }
    }

    static func resultText(measured: Int, failed: Int) -> String? {
        guard measured + failed > 0 else { return nil }
        let songs = countText(measured, "song")
        guard failed > 0 else { return String(localized: "Measured: \(songs).") }
        return String(localized: "Measured: \(songs). Not possible: \(countText(failed, "song")).")
    }

    private var measurementBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            let row = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            row {
                VStack(alignment: .leading, spacing: 3) {
                    if isScanning {
                        Text("Measuring dynamic range (\(scanCompleted) / \(scanTotal))")
                            .font(.system(.subheadline, design: .monospaced, weight: .medium))
                            .monospacedDigit()
                    } else {
                        Text("\(countText(summary.missingTrackCount, "song")) not measured yet")
                            .font(.subheadline.weight(.medium))
                    }
                    if let reason = scanPauseReason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(palette.terracottaLow.color)
                    } else {
                        Text("Measured on this device. Pauses in Low Power Mode and when the device gets warm.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isScanning {
                    Button {
                        scanTask?.cancel()
                        scanTask = nil
                        isScanning = false
                    } label: {
                        Text("Stop")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.oxblood.color, lineWidth: hairline))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        startBackgroundMeasurement()
                    } label: {
                        Text("Measure Missing (\(summary.missingTrackCount))")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .monospacedDigit()
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color, lineWidth: hairline))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if isScanning, scanTotal > 0 {
                ProgressView(value: Double(scanCompleted), total: Double(scanTotal))
                    .tint(palette.celadonHigh.color)
            }
        }
        .padding(12)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }

    // MARK: - DR-by-Year Scatter Plot

    private var scatterPlotCard: some View {
        let span = summary.yearSpan ?? (1970...Calendar.gregorianHere.component(.year, from: Date()))
        let minYear = span.lowerBound
        let maxYear = max(minYear + 1, span.upperBound)
        let points = plottedPoints
        let bands = summary.yearBands

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("DYNAMIC RANGE BY YEAR (DR14)")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(verbatim: "\(minYear)–\(span.upperBound)")
                    .font(.system(.caption2, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk.color)
            }

            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)

            GeometryReader { geo in
                let size = geo.size
                let padL: CGFloat = 28
                let padR: CGFloat = 12
                let padT: CGFloat = 10
                let padB: CGFloat = 22
                let plotW = max(1, size.width - padL - padR)
                let plotH = max(1, size.height - padT - padB)

                let xForYear: (Int) -> CGFloat = { year in
                    let t = Double(year - minYear) / Double(maxYear - minYear)
                    return padL + CGFloat(min(1, max(0, t))) * plotW
                }
                let yForDR: (Double) -> CGFloat = { dr in
                    let clamped = min(20.0, max(0.0, dr))
                    return padT + CGFloat((20.0 - clamped) / 20.0) * plotH
                }

                Canvas { ctx, _ in
                    // Horizontal DR gridlines (5, 10, 15, 20)
                    for dr in [5.0, 10.0, 15.0, 20.0] {
                        let y = yForDR(dr)
                        var grid = Path()
                        grid.move(to: CGPoint(x: padL, y: y))
                        grid.addLine(to: CGPoint(x: padL + plotW, y: y))
                        ctx.stroke(grid, with: .color(palette.steelReference.color.opacity(0.25)), lineWidth: hairline)

                        let label = Text("\(Int(dr))")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                        ctx.draw(label, at: CGPoint(x: 12, y: y), anchor: .center)
                    }

                    // Interquartile range shaded band (Q1..Q3)
                    if bands.count >= 2 {
                        var iqr = Path()
                        iqr.move(to: CGPoint(x: xForYear(bands[0].year), y: yForDR(bands[0].q3DR)))
                        for band in bands.dropFirst() {
                            iqr.addLine(to: CGPoint(x: xForYear(band.year), y: yForDR(band.q3DR)))
                        }
                        for band in bands.reversed() {
                            iqr.addLine(to: CGPoint(x: xForYear(band.year), y: yForDR(band.q1DR)))
                        }
                        iqr.closeSubpath()
                        ctx.fill(iqr, with: .color(palette.steelReference.color.opacity(0.16)))

                        // Median hairline
                        var medianLine = Path()
                        medianLine.move(to: CGPoint(x: xForYear(bands[0].year), y: yForDR(bands[0].medianDR)))
                        for band in bands.dropFirst() {
                            medianLine.addLine(to: CGPoint(x: xForYear(band.year), y: yForDR(band.medianDR)))
                        }
                        let style = differentiateWithoutColor
                            ? StrokeStyle(lineWidth: 1.5, dash: [4, 2])
                            : StrokeStyle(lineWidth: 1.5)
                        ctx.stroke(medianLine, with: .color(palette.terracottaLow.color), style: style)
                    } else if let only = bands.first {
                        let x = xForYear(only.year)
                        var whisker = Path()
                        whisker.move(to: CGPoint(x: x, y: yForDR(only.q1DR)))
                        whisker.addLine(to: CGPoint(x: x, y: yForDR(only.q3DR)))
                        ctx.stroke(whisker, with: .color(palette.terracottaLow.color), lineWidth: 2)
                    }

                    // Album dots (2pt ink dots; selected dot ringed)
                    for point in points {
                        guard let year = point.year else { continue }
                        let cx = xForYear(year)
                        let cy = yForDR(point.medianDR)
                        let isSelected = selectedPoint?.albumKey == point.albumKey
                        let radius: CGFloat = isSelected ? 4.5 : 2.5
                        let dotRect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                        ctx.fill(Path(ellipseIn: dotRect), with: .color(isSelected ? palette.oxblood.color : palette.primaryInk.color))
                        if isSelected {
                            let ringRect = CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16)
                            ctx.stroke(Path(ellipseIn: ringRect), with: .color(palette.oxblood.color), lineWidth: 1.2)
                        }
                    }

                    // Year axis ticks
                    let yearTickLabels = Array(Set([minYear, (minYear + span.upperBound) / 2, span.upperBound])).sorted()
                    for yr in yearTickLabels {
                        let label = Text(String(yr))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                        ctx.draw(label, at: CGPoint(x: xForYear(yr), y: padT + plotH + 12), anchor: .center)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            let tap = value.location
                            var best: (point: MasteringAtlasAlbumPoint, dist: CGFloat)?
                            for pt in points {
                                guard let yr = pt.year else { continue }
                                let dx = xForYear(yr) - tap.x
                                let dy = yForDR(pt.medianDR) - tap.y
                                let dist = hypot(dx, dy)
                                if dist <= 32, (best == nil || dist < best!.dist) {
                                    best = (pt, dist)
                                }
                            }
                            if let found = best?.point {
                                selectedPoint = found
                                MobileHaptics.selectionConfirmed()
                            }
                        }
                )
            }
            .frame(height: 240)
            .accessibilityChartDescriptor(MasteringAtlasChartDescriptor(summary: summary))
            .accessibilityLabel("Mastering Atlas scatter plot, \(summary.measuredAlbumCount) measured albums")

            Text("Each dot is an album. The higher it is, the greater the difference between its quiet and loud passages. Tap a dot to see which album it is.")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }

    private func selectedAlbumCard(_ point: MasteringAtlasAlbumPoint) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(point.title)
                        .font(.system(.headline, design: .serif, weight: .semibold))
                    Text(point.artist)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk.color)
                }
                Spacer()
                Text(shownNumber("DR %.1f", point.medianDR))
                    .font(.system(.headline, design: .monospaced, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(palette.terracottaLow.color)
            }

            HStack(spacing: 12) {
                if let yr = point.year {
                    Text(String(yr))
                }
                if let lufs = point.medianLUFS {
                    Text(shownNumber("%.1f LUFS", lufs))
                }
                Text(countText(point.trackCount, "track"))
            }
            .font(.system(.caption, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryInk.color)

            if let selectedAlbumID {
                NavigationLink {
                    AlbumDetailView(albumID: selectedAlbumID, store: store)
                } label: {
                    Label("Open Album", systemImage: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color, lineWidth: hairline))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.oxblood.color.opacity(0.6), lineWidth: hairline)
        )
    }

    private var unplottedOrTopList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MEASURED ALBUMS")
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.secondaryInk.color)

            ForEach(summary.points.prefix(60)) { point in
                Button {
                    selectedPoint = point
                    MobileHaptics.selectionConfirmed()
                } label: {
                    HStack(spacing: 10) {
                        Text(point.year.map(String.init) ?? "—")
                            .font(.system(.caption, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk.color)
                            .frame(width: 40, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(point.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(point.artist)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk.color)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        Text(shownNumber("DR %.1f", point.medianDR))
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .monospacedDigit()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(palette.steelReference.color.opacity(0.25))
                    .frame(height: hairline)
            }

            if summary.points.count > 60 {
                Text("Showing 60 of \(summary.points.count) measured albums. Tap any dot on the plot above to inspect others.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                    .padding(.top, 4)
            }
        }
    }

    private var emptyPlotCard: some View {
        VStack(spacing: 10) {
            if summary.points.isEmpty && summary.missingTrackCount == 0 {
                emptyPlotText("Your library is empty", "Import songs or sync from your Mac to explore your library.")
                if let openImportHub {
                    Button("Add Music") { openImportHub() }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()
                }
            } else if summary.points.isEmpty {
                emptyPlotText(
                    "No Measured Albums Yet",
                    "Tap Measure Missing above to measure the dynamic range (DR) of your songs and see it by release year."
                )
            } else {
                emptyPlotText("No Release Years", "The chart needs the year of an album. Your measured albums have none in their tags.")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }

    @ViewBuilder
    private func emptyPlotText(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(.title3, design: .serif, weight: .semibold))
            .multilineTextAlignment(.center)
        Text(detail)
            .font(.subheadline)
            .foregroundStyle(palette.secondaryInk.color)
            .multilineTextAlignment(.center)
    }

    // MARK: - Data & Background Measurement

    /// Compares the names of every album, so it runs away from the main thread.
    private func findSelectedAlbum() async {
        selectedAlbumID = nil
        guard let point = selectedPoint else { return }
        let albums = store.groupedAlbums
        let found = await Task.detached(priority: .userInitiated) { () -> String? in
            albums.first { album in
                if let first = album.tracks.first, AlbumGrouper.canonicalAlbumKey(for: first) == point.albumKey {
                    return true
                }
                return album.title.caseInsensitiveCompare(point.title) == .orderedSame
                    && album.albumArtist.caseInsensitiveCompare(point.artist) == .orderedSame
            }?.id
        }.value
        guard !Task.isCancelled else { return }
        selectedAlbumID = found
    }

    private func loadSummary() async {
        isLoading = true
        defer { isLoading = false }
        if let fetched = try? await store.database.fetchMasteringAtlasSummary(), !Task.isCancelled {
            summary = fetched
        }
    }

    private func startBackgroundMeasurement() {
        scanTask?.cancel()
        scanPauseReason = nil
        scanResult = nil

        let allTracks = store.tracks
        let alreadyMeasured = measuredIDs
        let db = store.database
        let cache = MasterFingerprintCache()
        let id = UUID()
        scanID = id
        scanTask = Task(priority: .background) {
            defer {
                Task { @MainActor in
                    // A stopped scan finishes its song first; by then another scan may be running.
                    if self.scanID == id {
                        self.isScanning = false
                        self.scanTask = nil
                    }
                }
            }

            let pending = await Task.detached(priority: .userInitiated) {
                allTracks.filter {
                    !alreadyMeasured.contains($0.id) && !$0.isOffline && !$0.isCorrupt && !$0.format.isDSD && ($0.dynamicRangeDR ?? 0) <= 0
                }
            }.value
            guard !Task.isCancelled, self.scanID == id else { return }

            guard !pending.isEmpty else {
                scanPauseReason = String(localized: "No local decodable PCM tracks remain to measure (offline, corrupt, or DSD tracks are skipped).")
                return
            }

            if ProcessInfo.processInfo.isLowPowerModeEnabled {
                scanPauseReason = String(localized: "Paused in Low Power Mode. Turn off Low Power Mode to measure missing albums.")
                return
            }
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal == .serious || thermal == .critical {
                scanPauseReason = String(localized: "Paused to keep your device cool. Try again once temperatures drop.")
                return
            }

            isScanning = true
            scanCompleted = 0
            scanTotal = pending.count

            let analyzer = MasterFingerprintAnalyzer()
            var completed = 0
            var leftInCloud = 0
            var failed = 0
            var chartedAt = Date()
            for track in pending {
                await MobileBackgroundWork.waitUntilForeground()
                guard !Task.isCancelled else { return }

                // Respect Low Power Mode & thermal headroom between files
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    await MainActor.run {
                        self.scanPauseReason = String(localized: "Paused automatically in Low Power Mode.")
                    }
                    break
                }
                let state = ProcessInfo.processInfo.thermalState
                if state == .serious || state == .critical {
                    await MainActor.run {
                        self.scanPauseReason = String(localized: "Paused automatically due to device thermal state.")
                    }
                    break
                }

                // Reading a song that iOS moved back to iCloud would download it, also over mobile data.
                let isInCloud = MobileImportManager.isOnlyInCloud(URL(fileURLWithPath: track.filePath))
                if isInCloud {
                    leftInCloud += 1
                } else if let fp = try? await analyzer.analyze(track: track, cache: cache),
                   fp.dynamicRangeDR > 0 {
                    guard !Task.isCancelled else { return }
                    let range = max(1, Int(clamped: fp.dynamicRangeDR.rounded()))
                    let ratio = fp.peakToLoudnessRatioDB
                    // A song deleted while it was measured stays deleted.
                    _ = try? await db.changeMobileTracks([track.id]) { song in
                        song.dynamicRangeDR = range
                        song.peakToLoudnessRatio = ratio
                        return true
                    }
                } else {
                    failed += 1
                }

                completed += 1
                let countSnapshot = completed
                await MainActor.run {
                    if !isInCloud { self.measuredIDs.insert(track.id) }
                    if self.scanID == id { self.scanCompleted = countSnapshot }
                }
                // Reading the whole chart again takes a while in a big library.
                if !Task.isCancelled, Date().timeIntervalSince(chartedAt) > 10 {
                    chartedAt = Date()
                    await loadSummary()
                }
            }

            guard !Task.isCancelled else { return }
            if leftInCloud > 0, scanPauseReason == nil {
                scanPauseReason = String(localized: "Skipped because they are still in iCloud: \(countText(leftInCloud, "song"))")
            }
            scanResult = Self.resultText(measured: completed - leftInCloud - failed, failed: failed)
            await loadSummary()
            guard !Task.isCancelled else { return }
            await store.reload()
        }
    }
}

private struct MasteringAtlasChartDescriptor: AXChartDescriptorRepresentable {
    let summary: MasteringAtlasSummary

    func makeChartDescriptor() -> AXChartDescriptor {
        let span = summary.yearSpan ?? (1970...2026)
        let xAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Release Year"),
            range: Double(span.lowerBound)...Double(max(span.lowerBound + 1, span.upperBound)),
            gridlinePositions: []
        ) { "\(Int($0))" }

        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Median Dynamic Range"),
            range: 0...20,
            gridlinePositions: []
        ) { shownNumber("DR %.1f", $0) }

        let medianPoints = summary.yearBands.map { band in
            AXDataPoint(
                x: Double(band.year),
                y: band.medianDR,
                label: String(localized: "\(String(band.year)), \(countText(band.albumCount, "album"))")
            )
        }
        let series = AXDataSeriesDescriptor(name: String(localized: "Median DR by Year"), isContinuous: true, dataPoints: medianPoints)

        return AXChartDescriptor(
            title: String(localized: "Mastering Atlas"),
            summary: String(localized: "\(summary.measuredAlbumCount) of \(summary.totalAlbumCount) albums measured."),
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: [series]
        )
    }
}
