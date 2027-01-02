import Accessibility
import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Wave L Print & Instrument Surface Theme (Derived Strictly from WaveKReferencePalette)

public struct WaveLInstrumentSurface: Sendable, Hashable {
    public let paper: Color
    public let panelFill: Color
    public let hairline: Color
    public let primaryInk: Color
    public let secondaryInk: Color
    public let editionA: Color
    public let editionB: Color
    public let cut: Color
    public let boost: Color
    public let tolerance: Color
    public let accent: Color
    public let isDarkSurface: Bool

    public static func resolved(
        isDark: Bool,
        treatment: StudioLinerTreatment = .standard
    ) -> WaveLInstrumentSurface {
        let effectiveDark: Bool
        switch treatment {
        case .carbonPrint:
            effectiveDark = true
        case .archivePaper, .swissCatalogue:
            effectiveDark = false
        case .standard:
            effectiveDark = isDark
        }

        let inks = EditionCompareInks.resolved(isDark: effectiveDark)
        let ref = WaveKReferencePalette.resolved(isDark: effectiveDark)

        let paperColor: Color
        let panelColor: Color
        let hairlineColor: Color
        switch treatment {
        case .standard:
            paperColor = ref.instrumentPaper.color
            panelColor = effectiveDark
                ? Color(red: 0.125, green: 0.133, blue: 0.133)
                : Color(red: 0.925, green: 0.906, blue: 0.867)
            hairlineColor = ref.secondaryInk.color.opacity(effectiveDark ? 0.34 : 0.28)
        case .archivePaper:
            paperColor = Color(red: 0.937, green: 0.902, blue: 0.835) // #EFE6D5
            panelColor = Color(red: 0.890, green: 0.843, blue: 0.761) // #E3D7C2
            hairlineColor = Color(red: 0.780, green: 0.725, blue: 0.631)
        case .carbonPrint:
            paperColor = Color(red: 0.098, green: 0.106, blue: 0.106) // #191B1B
            panelColor = Color(red: 0.133, green: 0.145, blue: 0.145) // #222525
            hairlineColor = Color(red: 0.235, green: 0.255, blue: 0.255)
        case .swissCatalogue:
            paperColor = Color(red: 0.973, green: 0.976, blue: 0.980) // #F8F9FA
            panelColor = Color(red: 0.925, green: 0.937, blue: 0.949) // #ECEFF2
            hairlineColor = Color(red: 0.780, green: 0.804, blue: 0.831)
        }

        return WaveLInstrumentSurface(
            paper: paperColor,
            panelFill: panelColor,
            hairline: hairlineColor,
            primaryInk: inks.editionA.color,
            secondaryInk: inks.secondary.color,
            editionA: inks.editionA.color,
            editionB: inks.editionB.color,
            cut: inks.cut.color,
            boost: inks.boost.color,
            tolerance: inks.toleranceBand.color,
            accent: ref.terracottaLow.color,
            isDarkSurface: effectiveDark
        )
    }
}

extension WaveLInstrumentSurface {
    /// The colours of the chosen theme, unless a liner paper of the Studio Pass is chosen.
    func themed(_ palette: SKTokens.Palette, _ treatment: StudioLinerTreatment) -> WaveLInstrumentSurface {
        guard treatment == .standard else { return self }
        return WaveLInstrumentSurface(
            paper: palette.background, panelFill: palette.surface, hairline: palette.hairline, primaryInk: palette.ink,
            secondaryInk: palette.secondaryInk, editionA: editionA, editionB: editionB, cut: cut, boost: boost, tolerance: tolerance,
            accent: palette.accentText, isDarkSurface: isDarkSurface
        )
    }
}

/// Cosmetic meter face override for Wave L rulers and tuning dials (reuses `StudioMeterFace`, zero paid gating on data).
public struct WaveLMeterFaceFinish: Sendable, Hashable {
    public let faceBackground: Color
    public let bezelStroke: Color
    public let scaleInk: Color
    public let mutedInk: Color
    public let pointerInk: Color

    public static func resolved(
        meterFace: StudioMeterFace,
        surface: WaveLInstrumentSurface
    ) -> WaveLMeterFaceFinish {
        switch meterFace {
        case .standard:
            return WaveLMeterFaceFinish(
                faceBackground: surface.paper,
                bezelStroke: surface.hairline,
                scaleInk: surface.primaryInk,
                mutedInk: surface.secondaryInk,
                pointerInk: surface.accent
            )
        case .precisionIvory:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.961, green: 0.937, blue: 0.875),
                bezelStroke: Color(red: 0.34, green: 0.33, blue: 0.30).opacity(0.45),
                scaleInk: Color(red: 0.125, green: 0.129, blue: 0.122),
                mutedInk: Color(red: 0.345, green: 0.357, blue: 0.333),
                pointerInk: WaveKReferencePalette.light.terracottaLow.color
            )
        case .blackLaboratory:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.085, green: 0.090, blue: 0.095),
                bezelStroke: Color(red: 0.30, green: 0.32, blue: 0.33),
                scaleInk: WaveKReferencePalette.dark.primaryInk.color,
                mutedInk: WaveKReferencePalette.dark.secondaryInk.color,
                pointerInk: WaveKReferencePalette.dark.terracottaLow.color
            )
        case .anodizedSilver:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.878, green: 0.882, blue: 0.875),
                bezelStroke: Color(red: 0.42, green: 0.44, blue: 0.45),
                scaleInk: Color(red: 0.12, green: 0.13, blue: 0.13),
                mutedInk: Color(red: 0.32, green: 0.34, blue: 0.35),
                pointerInk: WaveKReferencePalette.light.oxblood.color
            )
        case .sapphireGlass:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.075, green: 0.098, blue: 0.125),
                bezelStroke: WaveKReferencePalette.dark.prussian.color.opacity(0.55),
                scaleInk: WaveKReferencePalette.dark.prussian.color,
                mutedInk: WaveKReferencePalette.dark.steelReference.color,
                pointerInk: WaveKReferencePalette.dark.terracottaLow.color
            )
        case .phosphorScope:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.070, green: 0.105, blue: 0.088),
                bezelStroke: WaveKReferencePalette.dark.celadonHigh.color.opacity(0.45),
                scaleInk: WaveKReferencePalette.dark.celadonHigh.color,
                mutedInk: WaveKReferencePalette.dark.secondaryInk.color,
                pointerInk: WaveKReferencePalette.dark.terracottaLow.color
            )
        case .nagraSilver:
            return WaveLMeterFaceFinish(
                faceBackground: Color(red: 0.905, green: 0.902, blue: 0.886),
                bezelStroke: Color(red: 0.36, green: 0.37, blue: 0.36),
                scaleInk: Color(red: 0.12, green: 0.12, blue: 0.11),
                mutedInk: Color(red: 0.35, green: 0.36, blue: 0.34),
                pointerInk: WaveKReferencePalette.light.terracottaLow.color
            )
        }
    }
}

// MARK: - Numeric / Multi-Series Audio Graph Descriptor

public struct WaveLNumericChartAXDescriptor: AXChartDescriptorRepresentable {
    public struct Series: Sendable {
        public let name: String
        public let isContinuous: Bool
        public let points: [(x: Double, y: Double, label: String?)]

        public init(name: String, isContinuous: Bool, points: [(x: Double, y: Double, label: String?)]) {
            self.name = name
            self.isContinuous = isContinuous
            self.points = points
        }
    }

    public let title: String
    public let summary: String
    public let xTitle: String
    public let xRange: ClosedRange<Double>
    public let xUnit: String
    public let yTitle: String
    public let yRange: ClosedRange<Double>
    public let yUnit: String
    public let series: [Series]

    public init(
        title: String,
        summary: String,
        xTitle: String,
        xRange: ClosedRange<Double>,
        xUnit: String,
        yTitle: String,
        yRange: ClosedRange<Double>,
        yUnit: String,
        series: [Series]
    ) {
        self.title = title
        self.summary = summary
        self.xTitle = xTitle
        self.xRange = xRange
        self.xUnit = xUnit
        self.yTitle = yTitle
        self.yRange = yRange
        self.yUnit = yUnit
        self.series = series
    }

    public func makeChartDescriptor() -> AXChartDescriptor {
        let xU = xUnit
        let yU = yUnit
        let safeX = xRange.lowerBound < xRange.upperBound ? xRange : (xRange.lowerBound...(xRange.lowerBound + 1))
        let safeY = yRange.lowerBound < yRange.upperBound ? yRange : (yRange.lowerBound...(yRange.lowerBound + 1))

        let xAxis = AXNumericDataAxisDescriptor(
            title: xTitle,
            range: safeX,
            gridlinePositions: []
        ) { value in
            if xU == "Hz" {
                return value >= 1000 ? shownNumber("%.1f kHz", value / 1000.0) : String(format: "%.0f Hz", value)
            }
            if xU.isEmpty {
                return String(format: "%.0f", value)
            }
            return shownNumber("%.1f %@", value, xU)
        }
        let yAxis = AXNumericDataAxisDescriptor(
            title: yTitle,
            range: safeY,
            gridlinePositions: []
        ) { value in
            shownNumber("%.1f %@", value, yU)
        }
        let axSeries: [AXDataSeriesDescriptor] = series.map { s in
            AXDataSeriesDescriptor(
                name: s.name,
                isContinuous: s.isContinuous,
                dataPoints: s.points.map { pt in
                    AXDataPoint(x: pt.x, y: pt.y, label: pt.label)
                }
            )
        }
        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: axSeries
        )
    }
}

// MARK: - Swiss Panel Frame

struct EditionComparePanelCard<Trailing: View, Content: View>: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    let indexTag: String
    let title: String
    let surface: WaveLInstrumentSurface
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(
        indexTag: String,
        title: String,
        surface: WaveLInstrumentSurface,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.indexTag = indexTag
        self.title = title
        self.surface = surface
        self.trailing = trailing
        self.content = content
    }

    private var strokeWidth: CGFloat {
        contrast == .increased ? 1.0 : (1.0 / max(1.0, displayScale))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(indexTag)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(surface.accent)
                    .monospacedDigit()
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(surface.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing()
            }
            Rectangle()
                .fill(surface.hairline)
                .frame(height: strokeWidth)
            content()
        }
        .padding(12)
        .background(surface.paper)
        .overlay(
            Rectangle()
                .strokeBorder(surface.hairline, lineWidth: strokeWidth)
        )
    }
}

// MARK: - Braun Two-Position A | B Rocker Switch

public struct EditionRockerControl: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public let position: EditionRockerPosition
    public let isSwitching: Bool
    public let surface: WaveLInstrumentSurface
    public let onSelect: (EditionRockerPosition) -> Void

    private let metrics = EditionRockerMetrics.mac

    public init(
        position: EditionRockerPosition,
        isSwitching: Bool,
        surface: WaveLInstrumentSurface,
        onSelect: @escaping (EditionRockerPosition) -> Void
    ) {
        self.position = position
        self.isSwitching = isSwitching
        self.surface = surface
        self.onSelect = onSelect
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        let springAnim: Animation? = reduceMotion
            ? nil
            : .spring(response: metrics.springResponse, dampingFraction: metrics.springDampingFraction)

        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                // Machined recessed housing
                RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                    .fill(surface.panelFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                            .strokeBorder(surface.hairline, lineWidth: max(px, 0.75))
                    )

                // Moving detent thumb
                RoundedRectangle(cornerRadius: max(2, metrics.cornerRadius - 1), style: .continuous)
                    .fill(position == .a ? surface.editionA : surface.editionB)
                    .frame(width: metrics.thumbWidth, height: metrics.thumbHeight)
                    .offset(x: metrics.thumbOriginX(for: position))
                    .animation(springAnim, value: position)

                // Crisp printed A | B labels (pure visual halves; outer gesture owns hit-testing to avoid double-firing)
                HStack(spacing: 0) {
                    rockerHalf(.a)
                    rockerHalf(.b)
                }
            }
            .frame(width: metrics.width, height: metrics.height)
            .opacity(isSwitching ? 0.72 : 1.0)
            .contentShape(Rectangle())
            .allowsHitTesting(!isSwitching)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        guard !isSwitching else { return }
                        let chosen = metrics.position(forTouchX: value.location.x)
                        onSelect(chosen)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Audition Edition Rocker")
            .accessibilityValue(isSwitching ? "Switching to Edition \(position.label)" : "Edition \(position.label)")
            .accessibilityHint("Toggle between loudness-matched Edition A and Edition B")
            .accessibilityAdjustableAction { direction in
                guard !isSwitching else { return }
                switch direction {
                case .increment: onSelect(.b)
                case .decrement: onSelect(.a)
                @unknown default: onSelect(position.toggled)
                }
            }

            if isSwitching {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Switching…")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                }
            }
        }
    }

    private func rockerHalf(_ slot: EditionRockerPosition) -> some View {
        let isActive = position == slot
        let label = differentiateWithoutColor && slot == .b ? "B·" : slot.label
        return Text(label)
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(isActive ? surface.paper : surface.primaryInk)
            .frame(width: metrics.width / 2, height: metrics.height)
            .allowsHitTesting(false)
    }
}

// MARK: - Panel 1: Loudness Timeline (1 Hz Short-Term LUFS + Hatched Gap + Integrated Ticks)

public struct LoudnessTimelinePanel: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public let fingerprintA: MasterFingerprint
    public let fingerprintB: MasterFingerprint
    public let alignment: EditionAlignmentResult?
    public let diff: EditionDiff
    public let surface: WaveLInstrumentSurface

    public init(
        fingerprintA: MasterFingerprint,
        fingerprintB: MasterFingerprint,
        alignment: EditionAlignmentResult?,
        diff: EditionDiff,
        surface: WaveLInstrumentSurface
    ) {
        self.fingerprintA = fingerprintA
        self.fingerprintB = fingerprintB
        self.alignment = alignment
        self.diff = diff
        self.surface = surface
    }

    private var timeSpan: Double {
        max(1.0, max(fingerprintA.durationSeconds, fingerprintB.durationSeconds))
    }

    public var body: some View {
        EditionComparePanelCard(
            indexTag: "01",
            title: String(localized: "Loudness Timeline (3 s LUFS)"),
            surface: surface,
            trailing: {
                HStack(spacing: 8) {
                    legendChip(label: "A \(shownNumber("%.1f", fingerprintA.integratedLUFS))", color: surface.editionA, dashed: false)
                    legendChip(label: String(localized: "B \(shownNumber("%.1f", fingerprintB.integratedLUFS)) LUFS"), color: surface.editionB, dashed: differentiateWithoutColor)
                    Text("Δ \(EditionVerdictFormat.signed(diff.deltaIntegratedLU)) LU")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.accent)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        ) {
            let px = 1.0 / max(1.0, displayScale)
            Canvas { context, size in
                let rightAxisW: CGFloat = 42
                let bottomAxisH: CGFloat = 16
                let plotW = max(1, size.width - rightAxisW)
                let plotH = max(1, size.height - bottomAxisH)

                let range = EditionCompareLayout.timelineLUFSRange
                let gridLevels: [Double] = [-36, -24, -14, -6]
                for lvl in gridLevels {
                    let y = CGFloat((range.upperBound - lvl) / (range.upperBound - range.lowerBound)) * plotH
                    var gridLine = Path()
                    gridLine.move(to: CGPoint(x: 0, y: y))
                    gridLine.addLine(to: CGPoint(x: plotW, y: y))
                    context.stroke(gridLine, with: .color(surface.hairline), lineWidth: px)
                    context.draw(
                        Text(verbatim: "\(Int(lvl))")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: plotW + 6, y: y),
                        anchor: .leading
                    )
                }

                let ptsA = EditionCompareLayout.timelinePoints(
                    lufs: fingerprintA.shortTermLUFSTimeline,
                    timeSpanSeconds: timeSpan,
                    plotWidth: Double(plotW),
                    plotHeight: Double(plotH),
                    alignmentForB: nil
                )
                let ptsB = EditionCompareLayout.timelinePoints(
                    lufs: fingerprintB.shortTermLUFSTimeline,
                    timeSpanSeconds: timeSpan,
                    plotWidth: Double(plotW),
                    plotHeight: Double(plotH),
                    alignmentForB: alignment
                )

                // Crisp hatched gap between A and B (zero gradients)
                if ptsA.count >= 2 && ptsB.count >= 2 {
                    var gapPolygon = Path()
                    gapPolygon.move(to: CGPoint(x: ptsA[0].x, y: ptsA[0].y))
                    for p in ptsA.dropFirst() { gapPolygon.addLine(to: CGPoint(x: p.x, y: p.y)) }
                    for p in ptsB.reversed() { gapPolygon.addLine(to: CGPoint(x: p.x, y: p.y)) }
                    gapPolygon.closeSubpath()

                    context.drawLayer { layer in
                        layer.clip(to: gapPolygon)
                        var hatch = Path()
                        let step: CGFloat = 5
                        var x: CGFloat = -plotH
                        while x < plotW + plotH {
                            hatch.move(to: CGPoint(x: x, y: plotH))
                            hatch.addLine(to: CGPoint(x: x + plotH, y: 0))
                            x += step
                        }
                        layer.stroke(hatch, with: .color(surface.tolerance.opacity(0.28)), lineWidth: px)
                    }
                }

                // Edition A hairline (solid)
                if ptsA.count >= 2 {
                    var pathA = Path()
                    pathA.move(to: CGPoint(x: ptsA[0].x, y: ptsA[0].y))
                    for p in ptsA.dropFirst() { pathA.addLine(to: CGPoint(x: p.x, y: p.y)) }
                    context.stroke(pathA, with: .color(surface.editionA), style: StrokeStyle(lineWidth: 1.25))
                }

                // Edition B hairline (solid, or dashed when Differentiate Without Color is enabled)
                if ptsB.count >= 2 {
                    var pathB = Path()
                    pathB.move(to: CGPoint(x: ptsB[0].x, y: ptsB[0].y))
                    for p in ptsB.dropFirst() { pathB.addLine(to: CGPoint(x: p.x, y: p.y)) }
                    let styleB = differentiateWithoutColor
                        ? StrokeStyle(lineWidth: 1.35, dash: [5, 3])
                        : StrokeStyle(lineWidth: 1.25)
                    context.stroke(pathB, with: .color(surface.editionB), style: styleB)
                }

                // Integrated LUFS reference ticks on the right gutter
                let yIntA = CGFloat((range.upperBound - min(range.upperBound, max(range.lowerBound, fingerprintA.integratedLUFS))) / (range.upperBound - range.lowerBound)) * plotH
                let yIntB = CGFloat((range.upperBound - min(range.upperBound, max(range.lowerBound, fingerprintB.integratedLUFS))) / (range.upperBound - range.lowerBound)) * plotH
                context.fill(Path(CGRect(x: plotW - 6, y: yIntA - 1, width: 8, height: 2)), with: .color(surface.editionA))
                context.fill(Path(CGRect(x: plotW - 6, y: yIntB - 1, width: 8, height: 2)), with: .color(surface.editionB))

                // Bottom time axis ticks
                for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    let x = CGFloat(frac) * plotW
                    let label = WaveformSeekbarView.formatTimestamp(timeSpan * frac)
                    let anchor: UnitPoint = frac == 0 ? .leading : (frac == 1 ? .trailing : .center)
                    context.draw(
                        Text(verbatim: label)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: x, y: plotH + 9),
                        anchor: anchor
                    )
                }
            }
            .frame(height: 124)
            .accessibilityChartDescriptor(timelineAXDescriptor)
        }
    }

    private func legendChip(label: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Canvas { ctx, sz in
                var p = Path()
                p.move(to: CGPoint(x: 0, y: sz.height / 2))
                p.addLine(to: CGPoint(x: sz.width, y: sz.height / 2))
                ctx.stroke(p, with: .color(color), style: dashed ? StrokeStyle(lineWidth: 1.5, dash: [3, 2]) : StrokeStyle(lineWidth: 1.5))
            }
            .frame(width: 14, height: 8)
            Text(label)
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(surface.primaryInk)
        }
    }

    private var timelineAXDescriptor: WaveLNumericChartAXDescriptor {
        let stepA = max(1, fingerprintA.shortTermLUFSTimeline.count / 24)
        let ptsA: [(Double, Double, String?)] = stride(from: 0, to: fingerprintA.shortTermLUFSTimeline.count, by: stepA).map { idx in
            (Double(idx), Double(fingerprintA.shortTermLUFSTimeline[idx]), nil)
        }
        let stepB = max(1, fingerprintB.shortTermLUFSTimeline.count / 24)
        let ptsB: [(Double, Double, String?)] = stride(from: 0, to: fingerprintB.shortTermLUFSTimeline.count, by: stepB).map { idx in
            (Double(idx), Double(fingerprintB.shortTermLUFSTimeline[idx]), nil)
        }
        return WaveLNumericChartAXDescriptor(
            title: String(localized: "Loudness Timeline"),
            summary: EditionCompareLayout.accessibilitySummary(diff: diff, editionA: fingerprintA, editionB: fingerprintB),
            xTitle: String(localized: "Time"),
            xRange: 0...timeSpan,
            xUnit: "s",
            yTitle: String(localized: "Short-Term Loudness"),
            yRange: EditionCompareLayout.timelineLUFSRange,
            yUnit: "LUFS",
            series: [
                .init(name: String(localized: "Edition A"), isContinuous: true, points: ptsA),
                .init(name: String(localized: "Edition B"), isContinuous: true, points: ptsB)
            ]
        )
    }
}

// MARK: - Panel 2: Dynamics Ruler (DR, PLR, LRA, TP on Braun Printed Scales)

public struct DynamicsRulerPanel: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public let fingerprintA: MasterFingerprint
    public let fingerprintB: MasterFingerprint
    public let diff: EditionDiff
    public let surface: WaveLInstrumentSurface
    public let meterFace: StudioMeterFace

    public init(
        fingerprintA: MasterFingerprint,
        fingerprintB: MasterFingerprint,
        diff: EditionDiff,
        surface: WaveLInstrumentSurface,
        meterFace: StudioMeterFace = .standard
    ) {
        self.fingerprintA = fingerprintA
        self.fingerprintB = fingerprintB
        self.diff = diff
        self.surface = surface
        self.meterFace = meterFace
    }

    public var body: some View {
        let face = WaveLMeterFaceFinish.resolved(meterFace: meterFace, surface: surface)
        let px = 1.0 / max(1.0, displayScale)
        EditionComparePanelCard(
            indexTag: "02",
            title: String(localized: "Dynamics Ruler (BS.1770-4 / TT DR14)"),
            surface: surface,
            trailing: {
                Text("A ▼ above · B ▲ below")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(surface.secondaryInk)
                    .fixedSize(horizontal: true, vertical: false)
            }
        ) {
            VStack(spacing: 10) {
                ForEach(EditionDynamicsMetric.allCases, id: \.self) { metric in
                    rulerRow(metric: metric, face: face, px: px)
                }
            }
            .padding(8)
            .background(face.faceBackground)
            .overlay(Rectangle().strokeBorder(face.bezelStroke, lineWidth: px))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Dynamics Ruler")
            .accessibilityValue(EditionCompareLayout.accessibilitySummary(diff: diff, editionA: fingerprintA, editionB: fingerprintB))
        }
    }

    private func rulerRow(metric: EditionDynamicsMetric, face: WaveLMeterFaceFinish, px: CGFloat) -> some View {
        let valA = metric.value(in: fingerprintA)
        let valB = metric.value(in: fingerprintB)
        let delta = valB - valA
        let unitSuffix = metric.unit.isEmpty ? "" : " \(metric.unit)"

        return HStack(spacing: 10) {
            Text(metric.label)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(face.scaleInk)
                .frame(width: 34, alignment: .leading)

            Canvas { context, size in
                let w = Double(size.width)
                let midY = size.height * 0.5
                let ticks = EditionCompareLayout.rulerTicks(for: metric, width: w)

                // Horizontal ruler spine
                var spine = Path()
                spine.move(to: CGPoint(x: 0, y: midY))
                spine.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(spine, with: .color(face.scaleInk.opacity(0.6)), lineWidth: px)

                // Printed minor/major ticks
                for tick in ticks {
                    let tx = CGFloat(tick.x)
                    let h: CGFloat = tick.isMajor ? 7 : 3.5
                    var tPath = Path()
                    tPath.move(to: CGPoint(x: tx, y: midY - h * 0.5))
                    tPath.addLine(to: CGPoint(x: tx, y: midY + h * 0.5))
                    context.stroke(tPath, with: .color(face.scaleInk.opacity(tick.isMajor ? 0.75 : 0.35)), lineWidth: px)
                    if let lbl = tick.label {
                        context.draw(
                            Text(verbatim: lbl)
                                .font(.system(size: 8, design: .monospaced))
                                .foregroundColor(face.mutedInk),
                            at: CGPoint(x: tx, y: size.height - 4)
                        )
                    }
                }

                // Edition A marker (above rule: downward triangle)
                let xA = CGFloat(EditionCompareLayout.rulerX(value: valA, metric: metric, width: w))
                var markerA = Path()
                markerA.move(to: CGPoint(x: xA, y: midY - 2))
                markerA.addLine(to: CGPoint(x: xA - 4.5, y: midY - 9))
                markerA.addLine(to: CGPoint(x: xA + 4.5, y: midY - 9))
                markerA.closeSubpath()
                context.fill(markerA, with: .color(face.scaleInk))

                // Edition B marker (below rule: upward triangle; outlined under Differentiate Without Color)
                let xB = CGFloat(EditionCompareLayout.rulerX(value: valB, metric: metric, width: w))
                var markerB = Path()
                markerB.move(to: CGPoint(x: xB, y: midY + 2))
                markerB.addLine(to: CGPoint(x: xB - 4.5, y: midY + 9))
                markerB.addLine(to: CGPoint(x: xB + 4.5, y: midY + 9))
                markerB.closeSubpath()
                if differentiateWithoutColor {
                    context.stroke(markerB, with: .color(surface.editionB), lineWidth: 1.5)
                } else {
                    context.fill(markerB, with: .color(surface.editionB))
                }
            }
            .frame(height: 32)

            VStack(alignment: .trailing, spacing: 1) {
                Text(shownNumber("%.1f → %.1f%@", valA, valB, unitSuffix))
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(face.scaleInk)
                Text("Δ \(EditionVerdictFormat.signed(delta))\(unitSuffix)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(abs(delta) >= 1.0 ? face.pointerInk : face.mutedInk)
            }
            .frame(width: 112, alignment: .trailing)
        }
    }
}

// MARK: - Panel 3: 1/3-Octave Loudness-Normalized Spectral Delta Curve

public struct ThirdOctaveDeltaPanel: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public let diff: EditionDiff
    public let surface: WaveLInstrumentSurface

    public init(diff: EditionDiff, surface: WaveLInstrumentSurface) {
        self.diff = diff
        self.surface = surface
    }

    private var rangeDB: Double {
        EditionCompareLayout.fittedDeltaRangeDB(for: diff.normalizedThirdOctaveDeltaDB)
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        EditionComparePanelCard(
            indexTag: "03",
            title: String(localized: "1/3-Octave Delta (Normalized B − A)"),
            surface: surface,
            trailing: {
                HStack(spacing: 10) {
                    Text("±0.5 dB")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                    Text("Tilt \(EditionVerdictFormat.signed(diff.spectralTiltDBPerOctave, decimals: 2)) dB/oct")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        ) {
            Canvas { context, size in
                let leftAxisW: CGFloat = 34
                let bottomAxisH: CGFloat = 18
                let plotW = max(1, size.width - leftAxisW)
                let plotH = max(1, size.height - bottomAxisH)

                let range = rangeDB
                let zeroY = CGFloat(EditionCompareLayout.zeroLineY(plotHeight: Double(plotH), rangeDB: range))
                let tolBand = EditionCompareLayout.toleranceBand(plotHeight: Double(plotH), rangeDB: range)

                // Shaded ±0.5 dB below-audibility band
                let bandRect = CGRect(
                    x: leftAxisW,
                    y: CGFloat(tolBand.minY),
                    width: plotW,
                    height: max(1, CGFloat(tolBand.maxY - tolBand.minY))
                )
                context.fill(Path(bandRect), with: .color(surface.tolerance.opacity(0.18)))

                // Horizontal dB hairlines
                let dbSteps: [Double] = [-range, -range / 2.0, 0.0, range / 2.0, range]
                for db in dbSteps {
                    let y = CGFloat(EditionCompareLayout.normalizedY(forDeltaDB: db, rangeDB: range)) * plotH
                    var line = Path()
                    line.move(to: CGPoint(x: leftAxisW, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    let strokeColor = db == 0 ? surface.primaryInk.opacity(0.55) : surface.hairline
                    context.stroke(line, with: .color(strokeColor), lineWidth: db == 0 ? max(px, 0.75) : px)
                    let dec = abs(db.truncatingRemainder(dividingBy: 1.0)) < 1e-6 ? 0 : 1
                    context.draw(
                        Text(verbatim: db == 0 ? "0" : EditionVerdictFormat.signed(db, decimals: dec))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: leftAxisW - 5, y: y),
                        anchor: .trailing
                    )
                }

                // Log-frequency vertical ticks shared with EQPlotGeometry
                let freqTicks = EditionCompareLayout.frequencyTicks(plotWidth: Double(plotW), minLabelSpacing: 36)
                for tick in freqTicks {
                    let x = leftAxisW + CGFloat(tick.normalizedX) * plotW
                    var vline = Path()
                    vline.move(to: CGPoint(x: x, y: 0))
                    vline.addLine(to: CGPoint(x: x, y: plotH))
                    context.stroke(vline, with: .color(surface.hairline.opacity(0.7)), lineWidth: px)
                    context.draw(
                        Text(verbatim: tick.label)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(surface.secondaryInk),
                        at: CGPoint(x: x, y: plotH + 10)
                    )
                }

                // Mapped 31-band curve & stem markers
                let points = EditionCompareLayout.deltaCurve(
                    deltasDB: diff.normalizedThirdOctaveDeltaDB,
                    plotWidth: Double(plotW),
                    plotHeight: Double(plotH),
                    rangeDB: range
                )

                for pt in points {
                    let x = leftAxisW + CGFloat(pt.x)
                    let y = CGFloat(pt.y)
                    let stemColor: Color
                    switch pt.role {
                    case .boost: stemColor = surface.boost
                    case .cut: stemColor = surface.cut
                    case .withinTolerance: stemColor = surface.tolerance
                    }
                    var stem = Path()
                    stem.move(to: CGPoint(x: x, y: zeroY))
                    stem.addLine(to: CGPoint(x: x, y: y))
                    let stemStyle = (differentiateWithoutColor && pt.role == .cut)
                        ? StrokeStyle(lineWidth: 2.0, dash: [3, 2])
                        : StrokeStyle(lineWidth: 2.0)
                    context.stroke(stem, with: .color(stemColor.opacity(0.75)), style: stemStyle)

                    let dotRect = CGRect(x: x - 2.2, y: y - 2.2, width: 4.4, height: 4.4)
                    if differentiateWithoutColor && pt.role == .cut {
                        context.stroke(Path(ellipseIn: dotRect), with: .color(stemColor), lineWidth: 1.2)
                    } else {
                        context.fill(Path(ellipseIn: dotRect), with: .color(stemColor))
                    }
                }

                if points.count >= 2 {
                    var curve = Path()
                    curve.move(to: CGPoint(x: leftAxisW + CGFloat(points[0].x), y: CGFloat(points[0].y)))
                    for pt in points.dropFirst() {
                        curve.addLine(to: CGPoint(x: leftAxisW + CGFloat(pt.x), y: CGFloat(pt.y)))
                    }
                    context.stroke(curve, with: .color(surface.primaryInk), lineWidth: 1.1)
                }
            }
            .frame(height: 148)
            .accessibilityChartDescriptor(deltaAXDescriptor)
        }
    }

    private var deltaAXDescriptor: WaveLNumericChartAXDescriptor {
        let pts: [(Double, Double, String?)] = diff.normalizedThirdOctaveDeltaDB.prefix(ThirdOctaveBands.count).enumerated().map { idx, db in
            (ThirdOctaveBands.centerFrequenciesHz[idx], db, "\(ThirdOctaveBands.labels[idx]) Hz")
        }
        return WaveLNumericChartAXDescriptor(
            title: String(localized: "One-third octave spectral delta"),
            summary: String(localized: "Loudness-normalized difference B minus A across 31 ISO bands; spectral tilt \(EditionVerdictFormat.signed(diff.spectralTiltDBPerOctave, decimals: 2)) dB per octave."),
            xTitle: String(localized: "Frequency"),
            xRange: 20...20_000,
            xUnit: "Hz",
            yTitle: String(localized: "Delta"),
            yRange: (-rangeDB)...rangeDB,
            yUnit: "dB",
            series: [
                .init(name: "B minus A normalized", isContinuous: true, points: pts)
            ]
        )
    }
}

// MARK: - Panel 4: Sample Amplitude Histogram (−24...0 dBFS Brickwall Evidence)

public struct AmplitudeHistogramPanel: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public let fingerprintA: MasterFingerprint
    public let fingerprintB: MasterFingerprint
    public let surface: WaveLInstrumentSurface

    @State private var logarithmicScale: Bool = true

    public init(
        fingerprintA: MasterFingerprint,
        fingerprintB: MasterFingerprint,
        surface: WaveLInstrumentSurface
    ) {
        self.fingerprintA = fingerprintA
        self.fingerprintB = fingerprintB
        self.surface = surface
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        let ceilA = fingerprintA.ceilingConcentration() * 100.0
        let ceilB = fingerprintB.ceilingConcentration() * 100.0

        EditionComparePanelCard(
            indexTag: "04",
            title: String(localized: "Amplitude Histogram (−24…0 dBFS)"),
            surface: surface,
            trailing: {
                HStack(spacing: 8) {
                    Text("Top 0.5 dB: A \(shownNumber("%.1f%%", ceilA)) · B \(shownNumber("%.1f%%", ceilB))")
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(ceilB > max(5.0, ceilA * 2.0) ? surface.editionB : surface.secondaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                    Button(logarithmicScale ? "Log" : "Linear") {
                        logarithmicScale.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Canvas { context, size in
                    let bottomH: CGFloat = 16
                    let plotH = max(1, size.height - bottomH)
                    let plotW = max(1, size.width)

                    // Highlight top 0.5 dB ceiling region (5 bins of 240)
                    let ceilingFrac = CGFloat(0.5 / 24.0)
                    let ceilX = plotW * (1.0 - ceilingFrac)
                    context.fill(
                        Path(CGRect(x: ceilX, y: 0, width: plotW - ceilX, height: plotH)),
                        with: .color(surface.editionB.opacity(0.14))
                    )

                    // dBFS vertical grid lines
                    for db in [-24, -18, -12, -6, 0] {
                        let frac = CGFloat(Double(db + 24) / 24.0)
                        let x = frac * plotW
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: 0))
                        line.addLine(to: CGPoint(x: x, y: plotH))
                        context.stroke(line, with: .color(surface.hairline), lineWidth: px)
                        let anchor: UnitPoint = db == -24 ? .leading : (db == 0 ? .trailing : .center)
                        context.draw(
                            Text(verbatim: "\(db) dB")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(surface.secondaryInk),
                            at: CGPoint(x: x, y: plotH + 9),
                            anchor: anchor
                        )
                    }

                    let barsA = EditionCompareLayout.histogramBars(
                        bins: fingerprintA.amplitudeHistogramBins,
                        plotWidth: Double(plotW),
                        plotHeight: Double(plotH - 4),
                        logarithmic: logarithmicScale
                    )
                    let barsB = EditionCompareLayout.histogramBars(
                        bins: fingerprintB.amplitudeHistogramBins,
                        plotWidth: Double(plotW),
                        plotHeight: Double(plotH - 4),
                        logarithmic: logarithmicScale
                    )

                    // Edition A stepped outline + subtle fill
                    if !barsA.isEmpty {
                        var polyA = Path()
                        polyA.move(to: CGPoint(x: 0, y: plotH))
                        for bar in barsA {
                            polyA.addLine(to: CGPoint(x: CGFloat(bar.x), y: plotH - CGFloat(bar.height)))
                        }
                        polyA.addLine(to: CGPoint(x: plotW, y: plotH))
                        polyA.closeSubpath()
                        context.fill(polyA, with: .color(surface.editionA.opacity(0.16)))

                        var strokeA = Path()
                        strokeA.move(to: CGPoint(x: CGFloat(barsA[0].x), y: plotH - CGFloat(barsA[0].height)))
                        for bar in barsA.dropFirst() {
                            strokeA.addLine(to: CGPoint(x: CGFloat(bar.x), y: plotH - CGFloat(bar.height)))
                        }
                        context.stroke(strokeA, with: .color(surface.editionA), lineWidth: 1.2)
                    }

                    // Edition B stepped outline (ceiling bars emphasized in oxblood; dashed under Differentiate Without Color)
                    if !barsB.isEmpty {
                        for bar in barsB where bar.isCeiling && bar.height > 0.5 {
                            context.fill(
                                Path(CGRect(x: CGFloat(bar.x), y: plotH - CGFloat(bar.height), width: max(1, CGFloat(bar.width)), height: CGFloat(bar.height))),
                                with: .color(surface.editionB.opacity(0.65))
                            )
                        }
                        var strokeB = Path()
                        strokeB.move(to: CGPoint(x: CGFloat(barsB[0].x), y: plotH - CGFloat(barsB[0].height)))
                        for bar in barsB.dropFirst() {
                            strokeB.addLine(to: CGPoint(x: CGFloat(bar.x), y: plotH - CGFloat(bar.height)))
                        }
                        let styleB = differentiateWithoutColor
                            ? StrokeStyle(lineWidth: 1.35, dash: [4, 2.5])
                            : StrokeStyle(lineWidth: 1.25)
                        context.stroke(strokeB, with: .color(surface.editionB), style: styleB)
                    }
                }
                .frame(height: 112)
                .accessibilityChartDescriptor(histogramAXDescriptor)

                HStack(spacing: 12) {
                    Text("Clipped runs (≥3 samples at 0 dBFS): A \(EditionVerdictFormat.grouped(fingerprintA.clippedRunCount)) · B \(EditionVerdictFormat.grouped(fingerprintB.clippedRunCount))")
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(fingerprintB.clippedRunCount >= EditionDiff.clippedRunReportThreshold ? surface.editionB : surface.secondaryInk)
                    Spacer()
                    Text("Correlation: A \(shownNumber("%+.2f", fingerprintA.stereoCorrelation)) · B \(shownNumber("%+.2f", fingerprintB.stereoCorrelation))")
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.secondaryInk)
                }
            }
        }
    }

    private var histogramAXDescriptor: WaveLNumericChartAXDescriptor {
        func sampled(_ bins: [Float]) -> [(Double, Double, String?)] {
            stride(from: 0, to: bins.count, by: 10).map { i in
                let db = MasterFingerprint.histogramBinLowerEdgeDBFS(index: i)
                return (db, Double(bins[i]) * 100.0, nil)
            }
        }
        return WaveLNumericChartAXDescriptor(
            title: String(localized: "Sample Amplitude Histogram"),
            summary: String(localized: "Edition A clipped runs \(fingerprintA.clippedRunCount), Edition B clipped runs \(fingerprintB.clippedRunCount)."),
            xTitle: String(localized: "Level"),
            xRange: -24...0,
            xUnit: "dBFS",
            yTitle: String(localized: "Density"),
            yRange: 0...100,
            yUnit: "%",
            series: [
                .init(name: String(localized: "Edition A"), isContinuous: true, points: sampled(fingerprintA.amplitudeHistogramBins)),
                .init(name: String(localized: "Edition B"), isContinuous: true, points: sampled(fingerprintB.amplitudeHistogramBins))
            ]
        )
    }
}

// MARK: - Panel 5: Aligned K1 Spectral Waveform Strips with Shared Scrub Loupe

public struct AlignedSpectralComparePanel: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    public let fingerprintA: MasterFingerprint
    public let fingerprintB: MasterFingerprint
    public let waveformA: WaveformEnvelope?
    public let waveformB: WaveformEnvelope?
    public let alignment: EditionAlignmentResult?
    public let surface: WaveLInstrumentSurface
    public let onScrubToTimeA: (Double) -> Void

    @State private var scrubFractionA: Double = 0.25
    @State private var isHovering: Bool = false
    @State private var stripWidth: CGFloat = 480
    @State private var cachedColsA: [SpectralWaveformColumn] = []
    @State private var cachedColsB: [SpectralWaveformColumn] = []
    @State private var cachedHasRMSA: Bool = false
    @State private var cachedHasRMSB: Bool = false

    public init(
        fingerprintA: MasterFingerprint,
        fingerprintB: MasterFingerprint,
        waveformA: WaveformEnvelope?,
        waveformB: WaveformEnvelope?,
        alignment: EditionAlignmentResult?,
        surface: WaveLInstrumentSurface,
        onScrubToTimeA: @escaping (Double) -> Void = { _ in }
    ) {
        self.fingerprintA = fingerprintA
        self.fingerprintB = fingerprintB
        self.waveformA = waveformA
        self.waveformB = waveformB
        self.alignment = alignment
        self.surface = surface
        self.onScrubToTimeA = onScrubToTimeA
    }

    private var durationA: Double { max(0.1, fingerprintA.durationSeconds) }
    private var durationB: Double { max(0.1, fingerprintB.durationSeconds) }

    private var timeA: Double { scrubFractionA * durationA }
    private var timeB: Double {
        let mapped = alignment?.mappedPositionInB(fromA: timeA) ?? timeA
        return min(durationB, max(0, mapped))
    }
    private var scrubFractionB: Double {
        min(1.0, max(0.0, timeB / durationB))
    }

    private func resolvedPeaks(waveform: WaveformEnvelope?, fingerprint: MasterFingerprint) -> [Float] {
        if let peaks = waveform?.peaks, !peaks.isEmpty { return peaks }
        let env = fingerprint.alignmentEnvelope100Hz
        guard !env.isEmpty else { return [] }
        let maxVal = env.max() ?? 1.0
        let inv = maxVal > 1e-6 ? (1.0 / maxVal) : 1.0
        return env.map { min(1.0, max(0.0, $0 * inv)) }
    }

    private var binCacheKey: String {
        let wBucket = Int((max(120, stripWidth) / 8.0).rounded())
        let fpAKey = "\(Int((fingerprintA.integratedLUFS * 100).rounded()))_\(Int((fingerprintA.samplePeakDBFS * 100).rounded()))"
        let fpBKey = "\(Int((fingerprintB.integratedLUFS * 100).rounded()))_\(Int((fingerprintB.samplePeakDBFS * 100).rounded()))"
        return "\(wBucket)|\(Int(displayScale * 10))|\(waveformA?.peaks.count ?? 0)|\(waveformB?.peaks.count ?? 0)|\(fingerprintA.alignmentEnvelope100Hz.count)|\(fingerprintB.alignmentEnvelope100Hz.count)|\(fpAKey)|\(fpBKey)"
    }

    private func recomputeCachedColumns(width: CGFloat, printStyle: SpectralWaveformPrint) {
        let peaksA = resolvedPeaks(waveform: waveformA, fingerprint: fingerprintA)
        let peaksB = resolvedPeaks(waveform: waveformB, fingerprint: fingerprintB)
        let plotW = max(120, width - 22)
        let colCount = max(32, Int(plotW / max(1.5, printStyle.pitch)))
        cachedColsA = SpectralWaveformLayout.columns(
            peaks: peaksA,
            rms: waveformA?.rms ?? [],
            spectralBins: waveformA?.spectralBins,
            targetColumns: colCount
        )
        cachedColsB = SpectralWaveformLayout.columns(
            peaks: peaksB,
            rms: waveformB?.rms ?? [],
            spectralBins: waveformB?.spectralBins,
            targetColumns: colCount
        )
        cachedHasRMSA = (waveformA?.rms.count == peaksA.count)
        cachedHasRMSB = (waveformB?.rms.count == peaksB.count)
    }

    public var body: some View {
        let printStyle = SpectralWaveformPrint(
            scale: displayScale,
            dark: surface.isDarkSurface,
            presentation: .referenceSpectral,
            archivalPreset: nil
        )

        EditionComparePanelCard(
            indexTag: "05",
            title: String(localized: "Aligned Waveforms"),
            surface: surface,
            trailing: {
                Text("A \(WaveformSeekbarView.formatTimestamp(timeA))  ↔  B \(WaveformSeekbarView.formatTimestamp(timeB))")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.primaryInk)
            }
        ) {
            GeometryReader { geo in
                let labelGutter: CGFloat = 22
                let waveformWidth = max(1, geo.size.width - labelGutter)

                VStack(spacing: 6) {
                    stripRow(
                        label: "A",
                        ink: surface.editionA,
                        columns: cachedColsA,
                        progress: scrubFractionA,
                        isHovering: isHovering,
                        hasRMS: cachedHasRMSA,
                        printStyle: printStyle
                    )
                    stripRow(
                        label: "B",
                        ink: surface.editionB,
                        columns: cachedColsB,
                        progress: scrubFractionB,
                        isHovering: isHovering,
                        hasRMS: cachedHasRMSB,
                        printStyle: printStyle
                    )
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        isHovering = true
                        let relX = loc.x - labelGutter
                        scrubFractionA = min(1.0, max(0.0, Double(relX / waveformWidth)))
                    case .ended:
                        isHovering = false
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let relX = value.location.x - labelGutter
                            scrubFractionA = min(1.0, max(0.0, Double(relX / waveformWidth)))
                        }
                        .onEnded { value in
                            let relX = value.location.x - labelGutter
                            scrubFractionA = min(1.0, max(0.0, Double(relX / waveformWidth)))
                            onScrubToTimeA(timeA)
                        }
                )
            }
            .frame(height: 82)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                if w > 0, abs(w - stripWidth) >= 4 {
                    stripWidth = w
                }
            }
            .task(id: binCacheKey) {
                recomputeCachedColumns(width: stripWidth, printStyle: printStyle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Aligned Spectral Waveform Strips")
            .accessibilityValue("Edition A at \(WaveformSeekbarView.formatTimestamp(timeA)), Edition B at \(WaveformSeekbarView.formatTimestamp(timeB))")
            .accessibilityAdjustableAction { direction in
                let step = 0.05
                scrubFractionA = min(1.0, max(0.0, scrubFractionA + (direction == .increment ? step : -step)))
                onScrubToTimeA(timeA)
            }
        }
    }

    private func stripRow(
        label: String,
        ink: Color,
        columns: [SpectralWaveformColumn],
        progress: Double,
        isHovering: Bool,
        hasRMS: Bool,
        printStyle: SpectralWaveformPrint
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(ink)
                .frame(width: 14, alignment: .leading)

            ZStack(alignment: .leading) {
                StaticSpectralStripCanvas(
                    columns: columns,
                    hasRMS: hasRMS,
                    hairline: surface.hairline,
                    printStyle: printStyle
                )
                GeometryReader { proxy in
                    let x = max(0, min(proxy.size.width, CGFloat(progress) * proxy.size.width))
                    Rectangle()
                        .fill(isHovering ? surface.accent : ink.opacity(0.85))
                        .frame(width: isHovering ? 1.5 : 1.0, height: proxy.size.height)
                        .offset(x: x)
                }
                .allowsHitTesting(false)
            }
            .frame(height: 34)
            .background(surface.panelFill.opacity(0.45))
        }
    }
}

private struct StaticSpectralStripCanvas: View {
    let columns: [SpectralWaveformColumn]
    let hasRMS: Bool
    let hairline: Color
    let printStyle: SpectralWaveformPrint

    var body: some View {
        Canvas { context, size in
            if columns.isEmpty {
                var mid = Path()
                mid.move(to: CGPoint(x: 0, y: size.height * 0.5))
                mid.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
                context.stroke(mid, with: .color(hairline), lineWidth: 1)
            } else {
                printStyle.draw(columns, in: &context, size: size, progress: 0.0, measuredRMS: hasRMS)
            }
        }
    }
}
