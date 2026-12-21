import Accessibility
import SwiftUI
import SonoKeepCore

// MARK: - Wave L1 Mastering Atlas Card (DR-by-Release-Year Scatter + Per-Year Median & Q1–Q3 IQR Band)

public struct MasteringAtlasCard: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public let overrideSummary: MasteringAtlasSummary?
    public var onSelectAlbum: ((MasteringAtlasAlbumPoint) -> Void)?

    @State private var hoveredPoint: MasteringAtlasAlbumPoint?

    public init(
        overrideSummary: MasteringAtlasSummary? = nil,
        onSelectAlbum: ((MasteringAtlasAlbumPoint) -> Void)? = nil
    ) {
        self.overrideSummary = overrideSummary
        self.onSelectAlbum = onSelectAlbum
    }

    private var summary: MasteringAtlasSummary {
        overrideSummary ?? appState.masteringAtlasSummary
    }

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: appState.studioAppearance.linerTreatment
        )
    }

    private var plottedPoints: [MasteringAtlasAlbumPoint] {
        summary.points.filter { $0.year != nil }
    }

    public var body: some View {
        let px = contrast == .increased ? 1.0 : (1.0 / max(1.0, displayScale))
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            Rectangle()
                .fill(surface.hairline)
                .frame(height: px)

            if plottedPoints.isEmpty {
                emptyState
            } else {
                atlasPlot(px: px)
                    .frame(height: 210)
                    .accessibilityChartDescriptor(atlasAXDescriptor)
                footerLegend
            }
        }
        .padding(16)
        .background(surface.paper)
        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
        .task {
            if overrideSummary == nil {
                await appState.refreshMasteringAtlas()
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MASTERING ATLAS · DYNAMIC RANGE BY RELEASE YEAR")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(surface.secondaryInk)
                    .accessibilityAddTraits(.isHeader)

                let pct = Int((summary.coverageRatio * 100.0).rounded())
                Text("\(summary.measuredAlbumCount) of \(summary.totalAlbumCount) albums measured (\(pct)%) · per-year median & Q1–Q3 interquartile range")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(surface.secondaryInk)
            }

            Spacer()

            if appState.isMeasuringMasteringAtlas {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if let prog = appState.masteringAtlasMeasureProgress {
                        Text("\(prog.completed)/\(prog.total)")
                            .font(.system(size: 11, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(surface.secondaryInk)
                    }
                    Button("Cancel") {
                        appState.cancelMasteringAtlasMeasurement()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if summary.shouldOfferMeasurement {
                let measureLabel = summary.missingTrackCount == 1
                    ? "Measure Missing (1 track)"
                    : "Measure Missing (\(summary.missingTrackCount) tracks)"
                Button {
                    appState.measureMissingMasteringAtlasTracks()
                } label: {
                    Text(measureLabel)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: 1.0 / max(1.0, displayScale)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func atlasPlot(px: CGFloat) -> some View {
        let bands = summary.yearBands
        let span = summary.yearSpan ?? (1970...2025)
        let minYear = Double(span.lowerBound)
        let maxYear = Double(max(span.lowerBound + 1, span.upperBound))
        let drMin: Double = 2
        let drMax: Double = 20

        return GeometryReader { geo in
            let leftPad: CGFloat = 34
            let bottomPad: CGFloat = 20
            let rightPad: CGFloat = 12
            let topPad: CGFloat = 8
            let plotW = max(1, geo.size.width - leftPad - rightPad)
            let plotH = max(1, geo.size.height - topPad - bottomPad)

            let xPos: (Int) -> CGFloat = { year in
                leftPad + CGFloat((Double(year) - minYear) / (maxYear - minYear)) * plotW
            }
            let yPos: (Double) -> CGFloat = { dr in
                let clamped = min(drMax, max(drMin, dr))
                return topPad + CGFloat((drMax - clamped) / (drMax - drMin)) * plotH
            }

            Canvas { context, _ in
                // Horizontal DR grid hairlines
                for dr in [4, 8, 12, 16, 20] {
                    let y = yPos(Double(dr))
                    var hline = Path()
                    hline.move(to: CGPoint(x: leftPad, y: y))
                    hline.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                    context.stroke(hline, with: .color(surface.hairline), lineWidth: px)
                    context.draw(
                        Text(verbatim: "DR\(dr)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: leftPad - 5, y: y),
                        anchor: .trailing
                    )
                }

                // Vertical year ticks
                let yearStep = max(1, Int(((maxYear - minYear) / 6.0).rounded(.up)))
                var yr = span.lowerBound
                while yr <= span.upperBound {
                    let x = xPos(yr)
                    var vline = Path()
                    vline.move(to: CGPoint(x: x, y: topPad))
                    vline.addLine(to: CGPoint(x: x, y: topPad + plotH))
                    context.stroke(vline, with: .color(surface.hairline.opacity(0.6)), lineWidth: px)
                    context.draw(
                        Text(verbatim: "\(yr)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: x, y: topPad + plotH + 11)
                    )
                    yr += yearStep
                }

                // 1. Q1–Q3 interquartile band (piecewise linear, zero smoothing)
                if bands.count >= 2 {
                    var iqr = Path()
                    iqr.move(to: CGPoint(x: xPos(bands[0].year), y: yPos(bands[0].q3DR)))
                    for band in bands.dropFirst() {
                        iqr.addLine(to: CGPoint(x: xPos(band.year), y: yPos(band.q3DR)))
                    }
                    for band in bands.reversed() {
                        iqr.addLine(to: CGPoint(x: xPos(band.year), y: yPos(band.q1DR)))
                    }
                    iqr.closeSubpath()
                    context.fill(iqr, with: .color(surface.tolerance.opacity(0.18)))
                }

                // 2. Album scatter dots (2 pt crisp ink dots)
                for pt in plottedPoints {
                    guard let year = pt.year else { continue }
                    let x = xPos(year)
                    let y = yPos(pt.medianDR)
                    let isSelected = hoveredPoint?.id == pt.id
                    let r: CGFloat = isSelected ? 3.2 : 1.5
                    let dotColor = pt.medianDR <= 6.0 ? surface.editionB : surface.primaryInk
                    context.fill(
                        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                        with: .color(dotColor.opacity(isSelected ? 1.0 : 0.72))
                    )
                }

                // 3. Per-year median hairline (piecewise linear, strictly honest statistics)
                if bands.count >= 2 {
                    var med = Path()
                    med.move(to: CGPoint(x: xPos(bands[0].year), y: yPos(bands[0].medianDR)))
                    for band in bands.dropFirst() {
                        med.addLine(to: CGPoint(x: xPos(band.year), y: yPos(band.medianDR)))
                    }
                    context.stroke(med, with: .color(surface.accent), lineWidth: 1.5)
                } else if let only = bands.first {
                    let x = xPos(only.year)
                    let y = yPos(only.medianDR)
                    context.fill(Path(CGRect(x: x - 5, y: y - 1, width: 10, height: 2)), with: .color(surface.accent))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    hoveredPoint = nearestPoint(to: loc, xPos: xPos, yPos: yPos)
                case .ended:
                    hoveredPoint = nil
                }
            }
            .onTapGesture { loc in
                if let hit = nearestPoint(to: loc, xPos: xPos, yPos: yPos) {
                    if let onSelectAlbum {
                        onSelectAlbum(hit)
                    } else {
                        appState.pendingAlbumSelection = PendingAlbumSelection(album: hit.title, albumArtist: hit.artist)
                        appState.destination = .albums
                    }
                }
            }
        }
    }

    private func nearestPoint(
        to location: CGPoint,
        xPos: (Int) -> CGFloat,
        yPos: (Double) -> CGFloat
    ) -> MasteringAtlasAlbumPoint? {
        var best: MasteringAtlasAlbumPoint?
        var bestDist: CGFloat = 18.0
        for pt in plottedPoints {
            guard let yr = pt.year else { continue }
            let dx = xPos(yr) - location.x
            let dy = yPos(pt.medianDR) - location.y
            let d = hypot(dx, dy)
            if d < bestDist {
                bestDist = d
                best = pt
            }
        }
        return best
    }

    private var footerLegend: some View {
        HStack(spacing: 12) {
            if let hit = hoveredPoint {
                Text("\(hit.artist) — \(hit.title) (\(hit.year.map(String.init) ?? "—")) · Median DR\(Int(hit.medianDR.rounded()))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.primaryInk)
                    .lineLimit(1)
            } else {
                HStack(spacing: 12) {
                    legendSwatch("Album median DR", color: surface.primaryInk)
                    legendSwatch("DR ≤ 6 (compressed)", color: surface.editionB)
                    legendSwatch("Year median", color: surface.accent)
                    legendSwatch("Q1–Q3 IQR", color: surface.tolerance.opacity(0.45))
                }
            }
            Spacer()
            Text("Click any dot to open album")
                .font(.system(size: 10))
                .foregroundStyle(surface.secondaryInk)
        }
    }

    private func legendSwatch(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(color).frame(width: 8, height: 8)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(surface.secondaryInk)
        }
    }

    private var emptyState: some View {
        HStack(spacing: 12) {
            Text("No albums with both a release year and measured DR yet.")
                .font(.system(size: 12))
                .foregroundStyle(surface.secondaryInk)
            Spacer()
            if summary.missingTrackCount > 0 && !appState.isMeasuringMasteringAtlas {
                let emptyMeasureLabel = summary.missingTrackCount == 1
                    ? "Measure Missing (1 track)"
                    : "Measure Missing (\(summary.missingTrackCount) tracks)"
                Button(emptyMeasureLabel) {
                    appState.measureMissingMasteringAtlasTracks()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 20)
    }

    private var atlasAXDescriptor: WaveLNumericChartAXDescriptor {
        let span = summary.yearSpan ?? (1970...2025)
        let medianPts: [(Double, Double, String?)] = summary.yearBands.map { band in
            (Double(band.year), band.medianDR, "\(band.year): median DR \(String(format: "%.1f", band.medianDR)), Q1 \(String(format: "%.1f", band.q1DR)) to Q3 \(String(format: "%.1f", band.q3DR))")
        }
        return WaveLNumericChartAXDescriptor(
            title: "Mastering Atlas Dynamic Range by Year",
            summary: "\(summary.measuredAlbumCount) measured albums spanning \(span.lowerBound) to \(span.upperBound).",
            xTitle: "Release Year",
            xRange: Double(span.lowerBound)...Double(max(span.lowerBound + 1, span.upperBound)),
            xUnit: "",
            yTitle: "Median DR",
            yRange: 0...20,
            yUnit: "DR",
            series: [
                .init(name: "Per-year median DR", isContinuous: true, points: medianPts)
            ]
        )
    }
}
