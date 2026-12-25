import Accessibility
import SonoKeepAudio
import SonoKeepCore
import SwiftUI

/// Wave L1 "Master Diff" — native iPhone & iPadOS Edition Compare sheet.
///
/// Compares two local editions of the same recording using one canonical `MasterFingerprint`
/// truth: aligned loudness timeline, Braun printed dynamics rulers, loudness-normalized
/// 1/3-octave delta curve, 240-bin amplitude histogram, and aligned K1 spectral waveforms,
/// driven by loudness-matched private audition (`MobileAudioEngine.play(..., privateAudition: true)`).
public struct MobileEditionCompareView: View {
    public let initialTrackA: Track
    public let initialTrackB: Track?
    @ObservedObject private var store: MobileLibraryStore
    private let explicitPlayback: MobilePlaybackController?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss

    @State private var trackA: Track
    @State private var trackB: Track?
    @State private var candidates: [EditionCandidate] = []
    @State private var physicalEditionA: PhysicalEdition?
    @State private var physicalEditionB: PhysicalEdition?

    @State private var fingerprintA: MasterFingerprint?
    @State private var fingerprintB: MasterFingerprint?
    @State private var envelopeA: WaveformEnvelope?
    @State private var envelopeB: WaveformEnvelope?
    @State private var baseAlignment: EditionAlignmentResult?
    @State private var manualNudgeSeconds: Double = 0.0

    @State private var isAnalyzing: Bool = false
    /// How many of the four measurements are finished: loudness and waveform of each edition.
    @State private var finishedMeasurements = 0
    @State private var attempt = 0
    @State private var analysisError: String?

    @State private var rockerPosition: EditionRockerPosition = .a
    @State private var isAuditioning: Bool = false
    @State private var auditionPositionA: Double = 0.0
    @State private var auditionTask: Task<Void, Never>?
    @State private var auditionClockTask: Task<Void, Never>?
    @State private var auditionGeneration: UInt64 = 0
    @State private var auditionToken: UUID? = nil
    @State private var auditionStartWallTime: Date?
    @State private var auditionBasePosA: Double = 0.0
    @GestureState private var isScrubbingWaveform: Bool = false
    @State private var waveformScrubActive: Bool = false

    @State private var histogramLogScale: Bool = false
    @State private var showEditionPicker: Bool = false
    @State private var showABXSheet: Bool = false
    @State private var showCosmeticPicker: Bool = false
    @State private var keyboardBridgeToken = UUID()

    private let fingerprintCache = MasterFingerprintCache()

    public init(
        trackA: Track,
        trackB: Track? = nil,
        store: MobileLibraryStore,
        playback: MobilePlaybackController? = nil
    ) {
        self.initialTrackA = trackA
        self.initialTrackB = trackB
        self.store = store
        self.explicitPlayback = playback
        self._trackA = State(initialValue: trackA)
        self._trackB = State(initialValue: trackB)
    }

    private var playback: MobilePlaybackController? {
        explicitPlayback ?? studio.playback
    }

    private var isDarkPaper: Bool {
        switch studio.value.look.linerTreatment {
        case .carbonPrint: return true
        case .archivePaper, .swissCatalogue: return false
        case .standard: return colorScheme == .dark
        }
    }

    private var inks: EditionCompareInks {
        EditionCompareInks.resolved(isDark: isDarkPaper)
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: isDarkPaper)
    }

    private var paperColor: Color {
        switch studio.value.look.linerTreatment {
        case .standard:
            return inks.paper.color
        case .archivePaper:
            return (StudioSRGB(hex: "#EFE6D5") ?? inks.paper).color
        case .carbonPrint:
            return (StudioSRGB(hex: "#191B1B") ?? inks.paper).color
        case .swissCatalogue:
            return (StudioSRGB(hex: "#F8F9FA") ?? inks.paper).color
        }
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var effectiveAlignment: EditionAlignmentResult? {
        guard let base = baseAlignment else { return nil }
        let nudgedOffset = base.offsetSeconds + manualNudgeSeconds
        return EditionAlignmentResult(
            offsetSeconds: nudgedOffset,
            speedDriftPPM: base.speedDriftPPM,
            confidence: base.confidence,
            isReliable: base.isReliable || abs(manualNudgeSeconds) > 1e-6
        )
    }

    private var diff: EditionDiff? {
        guard let fpA = fingerprintA, let fpB = fingerprintB else { return nil }
        return EditionDiff.compute(editionA: fpA, editionB: fpB, alignment: effectiveAlignment)
    }

    private var sharedDurationSeconds: Double {
        let durA = fingerprintA?.durationSeconds ?? trackA.effectiveDurationSeconds
        let durB = fingerprintB?.durationSeconds ?? trackB?.effectiveDurationSeconds ?? durA
        return max(1.0, min(durA > 0 ? durA : durB, durB > 0 ? durB : durA))
    }

    private var pairTaskKey: String {
        "\(trackA.id.uuidString)|\(trackB?.id.uuidString ?? "none")|\(attempt)"
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                contentArea
                if horizontalSizeClass != .regular, trackB != nil, diff != nil {
                    phoneBottomRockerDock
                }
                MobilePreviewBar()
            }
            .background(paperColor.ignoresSafeArea())
            .foregroundStyle(inks.editionA.color)
            .navigationTitle("Edition Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showEditionPicker = true
                    } label: {
                        Label("Edition B", systemImage: "arrow.left.arrow.right")
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 4) {
                        Button {
                            showCosmeticPicker = true
                        } label: {
                            Image(systemName: "swatchpalette")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Paper and Instrument Finish")

                        Button("Done") {
                            teardownAuditionSession()
                            dismiss()
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
            .sheet(isPresented: $showEditionPicker) {
                editionPickerSheet
            }
            .sheet(isPresented: $showABXSheet) {
                if let trackB {
                    MobileABXView(
                        trackA: trackA,
                        trackB: trackB,
                        loudnessMatchOverrideDb: diff?.loudnessMatchGainDbForB,
                        alignmentOffsetSeconds: effectiveAlignment?.offsetSeconds ?? 0.0,
                        alignmentDriftPPM: effectiveAlignment?.speedDriftPPM ?? 0.0,
                        store: store,
                        playback: playback
                    )
                }
            }
            .sheet(isPresented: $showCosmeticPicker) {
                cosmeticFinishSheet
            }
            .task {
                await loadCandidatesAndDefaultPartner()
            }
            .task(id: pairTaskKey) {
                await analyzeCurrentPair()
            }
            .onAppear {
                updateKeyboardCompareBridge()
            }
            .onChange(of: diff != nil) { _, _ in
                updateKeyboardCompareBridge()
            }
            .onChange(of: isScrubbingWaveform) { _, active in
                waveformScrubActive = active
                if !active && isAuditioning {
                    auditionBasePosA = auditionPositionA
                    auditionStartWallTime = Date()
                }
            }
            .onDisappear {
                MobileEditionCompareKeyboardBridge.shared.unregister(token: keyboardBridgeToken)
                teardownAuditionSession()
            }
            .focusedValue(
                \.editionCompareActions,
                diff != nil ? MobileEditionCompareKeyboardActions(
                    onSelectA: { selectRocker(.a) },
                    onSelectB: { selectRocker(.b) },
                    onToggleAB: { selectRocker(rockerPosition.toggled) }
                ) : nil
            )
        }
    }

    // MARK: - Main Content

    @ViewBuilder
    private var contentArea: some View {
        if trackB == nil {
            noPartnerSelectedState
        } else if isAnalyzing && diff == nil {
            analyzingState
        } else if let error = analysisError, diff == nil {
            errorState(error)
        } else if let fpA = fingerprintA, let fpB = fingerprintB, let currentDiff = diff, let resolvedB = trackB {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let auditionProblem = analysisError {
                        Label(auditionProblem, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(inks.cut.color)
                    }

                    editionHeaderStrip(trackB: resolvedB, fpA: fpA, fpB: fpB, diff: currentDiff)

                    if horizontalSizeClass == .regular {
                        iPadRockerBar(diff: currentDiff)
                    }

                    verdictStrip(diff: currentDiff)
                    alignmentStrip(alignment: effectiveAlignment)

                    if horizontalSizeClass == .regular {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 18) {
                                dynamicsRulerPanel(fpA: fpA, fpB: fpB, diff: currentDiff)
                                amplitudeHistogramPanel(fpA: fpA, fpB: fpB)
                            }
                            .frame(maxWidth: .infinity)

                            VStack(alignment: .leading, spacing: 18) {
                                loudnessTimelinePanel(fpA: fpA, fpB: fpB, diff: currentDiff)
                                thirdOctaveDeltaPanel(diff: currentDiff)
                                spectralWaveformPanel(fpA: fpA, fpB: fpB)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        loudnessTimelinePanel(fpA: fpA, fpB: fpB, diff: currentDiff)
                        dynamicsRulerPanel(fpA: fpA, fpB: fpB, diff: currentDiff)
                        thirdOctaveDeltaPanel(diff: currentDiff)
                        amplitudeHistogramPanel(fpA: fpA, fpB: fpB)
                        spectralWaveformPanel(fpA: fpA, fpB: fpB)
                    }

                    abxActionRow
                }
                .padding(.horizontal, horizontalSizeClass == .regular ? 24 : 16)
                .padding(.vertical, 16)
            }
        } else {
            analyzingState
        }
    }

    // MARK: - Editorial Header & Catalogue Lines

    private func editionHeaderStrip(
        trackB: Track,
        fpA: MasterFingerprint,
        fpB: MasterFingerprint,
        diff: EditionDiff
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(EditionTitleNormalizer.strippedTitle(trackA.displayTitle))
                .font(.system(.title2, design: .serif, weight: .semibold))
                .foregroundStyle(inks.editionA.color)

            HStack(alignment: .top, spacing: 12) {
                editionColumnHeader(
                    badge: "A",
                    track: trackA,
                    physical: physicalEditionA,
                    fingerprint: fpA,
                    stroke: inks.editionA.color,
                    dashed: false
                )
                Rectangle()
                    .fill(inks.toleranceBand.color.opacity(0.35))
                    .frame(width: hairline)
                editionColumnHeader(
                    badge: "B",
                    track: trackB,
                    physical: physicalEditionB,
                    fingerprint: fpB,
                    stroke: inks.editionB.color,
                    dashed: differentiateWithoutColor
                )
            }
            .padding(12)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(inks.toleranceBand.color.opacity(0.4), lineWidth: hairline)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel(EditionCompareLayout.accessibilitySummary(diff: diff, editionA: fpA, editionB: fpB))
        }
    }

    private func editionColumnHeader(
        badge: String,
        track: Track,
        physical: PhysicalEdition?,
        fingerprint: MasterFingerprint,
        stroke: Color,
        dashed: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(badge)
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .foregroundStyle(paperColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(stroke, in: RoundedRectangle(cornerRadius: 2))

                if dashed {
                    Rectangle()
                        .stroke(stroke, style: StrokeStyle(lineWidth: 1.5, dash: [4, 2]))
                        .frame(width: 22, height: 1.5)
                } else {
                    Rectangle()
                        .fill(stroke)
                        .frame(width: 22, height: 1.5)
                }

                Spacer(minLength: 0)

                Text(shownNumber("%.1f LUFS", fingerprint.integratedLUFS))
                    .font(.system(.caption, design: .monospaced, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(stroke)
            }

            Text(catalogueLine(for: track, physical: physical))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(inks.secondary.color)
                .lineLimit(2)

            Text(track.album.isEmpty ? track.displayTitle : track.album)
                .font(.caption.weight(.medium))
                .foregroundStyle(inks.editionA.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func catalogueLine(for track: Track, physical: PhysicalEdition?) -> String {
        if let physical {
            return physical.catalogueLine
        }
        var parts: [String] = []
        if let year = track.originalYear ?? track.year, year > 0 { parts.append(String(year)) }
        if let label = track.recordLabel, !label.isEmpty { parts.append(label) }
        if let cat = track.catalogNumber, !cat.isEmpty { parts.append(cat) }
        parts.append(track.formatBadge)
        return parts.joined(separator: " · ")
    }

    // MARK: - Verdicts & Alignment Strip

    @ViewBuilder
    private func verdictStrip(diff: EditionDiff) -> some View {
        if !diff.verdicts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(diff.verdicts, id: \.self) { verdict in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(verdictAccent(for: verdict.kind))
                            .frame(width: 6, height: 6)
                        Text(verdict.text)
                            .font(.system(.footnote, design: .monospaced, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(inks.editionA.color)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline)
            )
        }
    }

    private func verdictAccent(for kind: EditionVerdictKind) -> Color {
        switch kind {
        case .sameMasterDifferentEncoding: return inks.boost.color
        case .remaster: return inks.editionB.color
        case .clipped: return inks.cut.color
        case .speedOrSubBassShift: return palette.prussian.color
        case .alignmentUncertain: return inks.secondary.color
        }
    }

    private func alignmentStrip(alignment: EditionAlignmentResult?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(EditionCompareLayout.alignmentReadout(alignment))
                    .font(.system(.caption, design: .monospaced, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(alignment?.isReliable == true ? inks.editionA.color : inks.cut.color)
                if abs(manualNudgeSeconds) > 1e-6 {
                    Text(String(localized: "Manual nudge \(String(format: "%+.0f", manualNudgeSeconds * 1000.0)) ms"))
                        .font(.system(.caption2, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(inks.secondary.color)
                }
            }

            Spacer(minLength: 4)

            Button {
                nudgeAlignment(bySeconds: -0.010)
            } label: {
                Text("−10 ms")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .frame(minWidth: 48, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline))
            .accessibilityLabel("Nudge alignment minus 10 milliseconds")

            Button {
                nudgeAlignment(bySeconds: 0.010)
            } label: {
                Text("+10 ms")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .frame(minWidth: 48, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline))
            .accessibilityLabel("Nudge alignment plus 10 milliseconds")

            if abs(manualNudgeSeconds) > 1e-6 {
                Button {
                    manualNudgeSeconds = 0
                    MobileHaptics.selectionConfirmed()
                    if isAuditioning { triggerAuditionSwitch(to: rockerPosition) }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset alignment nudge")
            }
        }
    }

    // MARK: - Panel 1: Loudness Timeline

    private func loudnessTimelinePanel(
        fpA: MasterFingerprint,
        fpB: MasterFingerprint,
        diff: EditionDiff
    ) -> some View {
        let span = sharedDurationSeconds
        let inkA = inks.editionA.color
        let inkB = inks.editionB.color
        let tol = inks.toleranceBand.color
        let dashed = differentiateWithoutColor
        let align = effectiveAlignment
        let playXFraction = max(0, min(1, auditionPositionA / span))

        return panelCard(
            title: String(localized: "LOUDNESS TIMELINE"),
            trailing: "\(EditionVerdictFormat.signed(diff.deltaIntegratedLU)) LU"
        ) {
            Canvas { ctx, size in
                let w = Double(size.width)
                let h = Double(size.height)
                guard w > 4, h > 4 else { return }

                // Reference LUFS gridlines (-36, -24, -12, 0)
                for lufs in [-36.0, -24.0, -12.0] {
                    let y = (0.0 - lufs) / 40.0 * h
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: w, y: y))
                    ctx.stroke(line, with: .color(tol.opacity(0.25)), lineWidth: hairline)
                }

                let ptsA = EditionCompareLayout.timelinePoints(
                    lufs: fpA.shortTermLUFSTimeline,
                    timeSpanSeconds: span,
                    plotWidth: w,
                    plotHeight: h,
                    alignmentForB: nil
                )
                let ptsB = EditionCompareLayout.timelinePoints(
                    lufs: fpB.shortTermLUFSTimeline,
                    timeSpanSeconds: span,
                    plotWidth: w,
                    plotHeight: h,
                    alignmentForB: align
                )

                // Subtle hatched vertical gap between aligned A & B traces
                let count = min(ptsA.count, ptsB.count)
                if count > 1 {
                    for i in stride(from: 0, to: count, by: max(1, count / 48)) {
                        let a = ptsA[i]
                        let b = ptsB[i]
                        var hatch = Path()
                        hatch.move(to: CGPoint(x: a.x, y: a.y))
                        hatch.addLine(to: CGPoint(x: a.x, y: b.y))
                        ctx.stroke(hatch, with: .color(inkB.opacity(0.22)), lineWidth: hairline)
                    }
                }

                // Integrated loudness margin ticks
                let yIntA = (0.0 - min(0, max(-40, fpA.integratedLUFS))) / 40.0 * h
                let yIntB = (0.0 - min(0, max(-40, fpB.integratedLUFS))) / 40.0 * h
                var tickA = Path()
                tickA.move(to: CGPoint(x: 0, y: yIntA))
                tickA.addLine(to: CGPoint(x: 10, y: yIntA))
                ctx.stroke(tickA, with: .color(inkA), lineWidth: 2)

                var tickB = Path()
                tickB.move(to: CGPoint(x: w - 10, y: yIntB))
                tickB.addLine(to: CGPoint(x: w, y: yIntB))
                ctx.stroke(tickB, with: .color(inkB), lineWidth: 2)

                if ptsA.count > 1 {
                    var pathA = Path()
                    pathA.move(to: CGPoint(x: ptsA[0].x, y: ptsA[0].y))
                    for pt in ptsA.dropFirst() { pathA.addLine(to: CGPoint(x: pt.x, y: pt.y)) }
                    ctx.stroke(pathA, with: .color(inkA), lineWidth: 1.5)
                }

                if ptsB.count > 1 {
                    var pathB = Path()
                    pathB.move(to: CGPoint(x: ptsB[0].x, y: ptsB[0].y))
                    for pt in ptsB.dropFirst() { pathB.addLine(to: CGPoint(x: pt.x, y: pt.y)) }
                    let style = dashed
                        ? StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                        : StrokeStyle(lineWidth: 1.5)
                    ctx.stroke(pathB, with: .color(inkB), style: style)
                }

                // Shared audition playhead
                let px = playXFraction * w
                var playhead = Path()
                playhead.move(to: CGPoint(x: px, y: 0))
                playhead.addLine(to: CGPoint(x: px, y: h))
                ctx.stroke(playhead, with: .color(palette.terracottaLow.color), lineWidth: 1.2)
            }
            .frame(height: 112)
            .accessibilityChartDescriptor(LoudnessTimelineChartDescriptor(fpA: fpA, fpB: fpB, diff: diff))
            .accessibilityLabel("Loudness timeline, \(EditionCompareLayout.accessibilitySummary(diff: diff, editionA: fpA, editionB: fpB))")

            HStack {
                Text("−40 LUFS")
                Spacer()
                Text("A: \(shownNumber("%.1f", fpA.integratedLUFS)) · B: \(shownNumber("%.1f", fpB.integratedLUFS)) LUFS")
                Spacer()
                Text("0 LUFS")
            }
            .font(.system(.caption2, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(inks.secondary.color)
        }
    }

    // MARK: - Panel 2: Dynamics Ruler

    private func dynamicsRulerPanel(
        fpA: MasterFingerprint,
        fpB: MasterFingerprint,
        diff: EditionDiff
    ) -> some View {
        let meterTint = meterFaceAccent(studio.value.look.meterFace)

        return panelCard(
            title: String(localized: "DYNAMICS RULER"),
            trailing: "DR \(Int(clamped: fpA.dynamicRangeDR.rounded())) → \(Int(clamped: fpB.dynamicRangeDR.rounded()))"
        ) {
            VStack(spacing: 12) {
                ForEach(EditionDynamicsMetric.allCases, id: \.self) { metric in
                    let valA = metric.value(in: fpA)
                    let valB = metric.value(in: fpB)
                    let delta = valB - valA
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(metric.label)
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(meterTint)
                            Spacer()
                            Text(shownNumber("A %.1f  B %.1f  Δ %@%@",
                                        valA,
                                        valB,
                                        EditionVerdictFormat.signed(delta),
                                        metric.unit.isEmpty ? "" : " \(metric.unit)"))
                                .font(.system(.caption2, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(inks.secondary.color)
                        }

                        GeometryReader { geo in
                            let width = Double(geo.size.width)
                            let ticks = EditionCompareLayout.rulerTicks(for: metric, width: width)
                            let xA = EditionCompareLayout.rulerX(value: valA, metric: metric, width: width)
                            let xB = EditionCompareLayout.rulerX(value: valB, metric: metric, width: width)

                            Canvas { ctx, size in
                                let midY = size.height * 0.5
                                var rule = Path()
                                rule.move(to: CGPoint(x: 0, y: midY))
                                rule.addLine(to: CGPoint(x: size.width, y: midY))
                                ctx.stroke(rule, with: .color(inks.toleranceBand.color.opacity(0.6)), lineWidth: hairline)

                                for tick in ticks {
                                    let tickH: CGFloat = tick.isMajor ? 6 : 3
                                    var tPath = Path()
                                    tPath.move(to: CGPoint(x: tick.x, y: midY - tickH * 0.5))
                                    tPath.addLine(to: CGPoint(x: tick.x, y: midY + tickH * 0.5))
                                    ctx.stroke(tPath, with: .color(inks.toleranceBand.color.opacity(tick.isMajor ? 0.7 : 0.35)), lineWidth: hairline)
                                }

                                // Span bar connecting A and B
                                var spanBar = Path()
                                spanBar.move(to: CGPoint(x: xA, y: midY))
                                spanBar.addLine(to: CGPoint(x: xB, y: midY))
                                ctx.stroke(spanBar, with: .color(inks.editionB.color.opacity(0.5)), lineWidth: 2.0)

                                // Edition A triangle above rule
                                var markerA = Path()
                                markerA.move(to: CGPoint(x: xA, y: midY - 2))
                                markerA.addLine(to: CGPoint(x: xA - 4.5, y: midY - 10))
                                markerA.addLine(to: CGPoint(x: xA + 4.5, y: midY - 10))
                                markerA.closeSubpath()
                                ctx.fill(markerA, with: .color(inks.editionA.color))

                                // Edition B diamond/triangle below rule (hollow outline when differentiateWithoutColor)
                                var markerB = Path()
                                markerB.move(to: CGPoint(x: xB, y: midY + 2))
                                markerB.addLine(to: CGPoint(x: xB - 4.5, y: midY + 10))
                                markerB.addLine(to: CGPoint(x: xB + 4.5, y: midY + 10))
                                markerB.closeSubpath()
                                if differentiateWithoutColor {
                                    ctx.stroke(markerB, with: .color(inks.editionB.color), lineWidth: 1.5)
                                } else {
                                    ctx.fill(markerB, with: .color(inks.editionB.color))
                                }
                            }
                        }
                        .frame(height: 26)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(metric.label): Edition A \(shownNumber("%.1f", valA)), Edition B \(shownNumber("%.1f", valB)) \(metric.unit)")
                }
            }
        }
    }

    // MARK: - Panel 3: 1/3-Octave Delta Curve

    private func thirdOctaveDeltaPanel(diff: EditionDiff) -> some View {
        let rangeDB = EditionCompareLayout.fittedDeltaRangeDB(for: diff.normalizedThirdOctaveDeltaDB)
        let tiltText = String(localized: "Tilt \(EditionVerdictFormat.signed(diff.spectralTiltDBPerOctave, decimals: 2)) dB/oct")

        return panelCard(title: String(localized: "1/3-OCTAVE DELTA (B − A)"), trailing: tiltText) {
            VStack(spacing: 6) {
                Canvas { ctx, size in
                    let w = Double(size.width)
                    let h = Double(size.height)
                    guard w > 4, h > 4 else { return }

                    // ±0.5 dB below-audibility tolerance band
                    let tol = EditionCompareLayout.toleranceBand(plotHeight: h, rangeDB: rangeDB)
                    let bandRect = CGRect(x: 0, y: tol.minY, width: w, height: max(1, tol.maxY - tol.minY))
                    ctx.fill(Path(bandRect), with: .color(inks.toleranceBand.color.opacity(0.16)))

                    // Frequency gridlines
                    let freqTicks = EditionCompareLayout.frequencyTicks(plotWidth: w, minLabelSpacing: 40)
                    for tick in freqTicks {
                        let tx = tick.normalizedX * w
                        var vLine = Path()
                        vLine.move(to: CGPoint(x: tx, y: 0))
                        vLine.addLine(to: CGPoint(x: tx, y: h))
                        ctx.stroke(vLine, with: .color(inks.toleranceBand.color.opacity(0.22)), lineWidth: hairline)
                    }

                    // 0 dB hairline
                    let zeroY = EditionCompareLayout.zeroLineY(plotHeight: h, rangeDB: rangeDB)
                    var zeroLine = Path()
                    zeroLine.move(to: CGPoint(x: 0, y: zeroY))
                    zeroLine.addLine(to: CGPoint(x: w, y: zeroY))
                    ctx.stroke(zeroLine, with: .color(inks.toleranceBand.color.opacity(0.75)), lineWidth: hairline)

                    // Colored segments & stems
                    let curve = EditionCompareLayout.deltaCurve(
                        deltasDB: diff.normalizedThirdOctaveDeltaDB,
                        plotWidth: w,
                        plotHeight: h,
                        rangeDB: rangeDB
                    )
                    for pt in curve {
                        let color = inks.ink(for: pt.role).color
                        var stem = Path()
                        stem.move(to: CGPoint(x: pt.x, y: zeroY))
                        stem.addLine(to: CGPoint(x: pt.x, y: pt.y))
                        ctx.stroke(stem, with: .color(color.opacity(0.35)), lineWidth: 2.0)
                    }
                    if curve.count > 1 {
                        for idx in 1..<curve.count {
                            let prev = curve[idx - 1]
                            let cur = curve[idx]
                            var seg = Path()
                            seg.move(to: CGPoint(x: prev.x, y: prev.y))
                            seg.addLine(to: CGPoint(x: cur.x, y: cur.y))
                            let strokeColor = inks.ink(for: cur.role).color
                            let style: StrokeStyle = (differentiateWithoutColor && cur.role == .cut)
                                ? StrokeStyle(lineWidth: 1.8, dash: [4, 2])
                                : StrokeStyle(lineWidth: 1.8)
                            ctx.stroke(seg, with: .color(strokeColor), style: style)
                        }
                    }
                }
                .frame(height: 120)
                .accessibilityChartDescriptor(ThirdOctaveDeltaChartDescriptor(diff: diff))
                .accessibilityLabel("Loudness-normalized one-third octave spectral delta from 20 hertz to 20 kilohertz, \(tiltText)")

                HStack {
                    Text("20 Hz")
                    Spacer()
                    Text("100")
                    Spacer()
                    Text("1 kHz (±\(Int(rangeDB)) dB)")
                    Spacer()
                    Text("10k")
                    Spacer()
                    Text("20k")
                }
                .font(.system(.caption2, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(inks.secondary.color)
            }
        }
    }

    // MARK: - Panel 4: Amplitude Histogram

    private func amplitudeHistogramPanel(
        fpA: MasterFingerprint,
        fpB: MasterFingerprint
    ) -> some View {
        let clippedLabel = String(localized: "Clips A:\(fpA.clippedRunCount) · B:\(fpB.clippedRunCount)")

        return panelCard(title: String(localized: "AMPLITUDE HISTOGRAM (−24…0 dBFS)"), trailing: clippedLabel) {
            VStack(spacing: 8) {
                Canvas { ctx, size in
                    let w = Double(size.width)
                    let h = Double(size.height)
                    guard w > 4, h > 4 else { return }

                    let barsA = EditionCompareLayout.histogramBars(
                        bins: fpA.amplitudeHistogramBins,
                        plotWidth: w,
                        plotHeight: h,
                        logarithmic: histogramLogScale
                    )
                    let barsB = EditionCompareLayout.histogramBars(
                        bins: fpB.amplitudeHistogramBins,
                        plotWidth: w,
                        plotHeight: h,
                        logarithmic: histogramLogScale
                    )

                    // Edition B bars filled (ceiling bins highlighted in oxblood/terracotta)
                    for bar in barsB where bar.height > 0.25 {
                        let rect = CGRect(x: bar.x, y: h - bar.height, width: max(1, bar.width), height: bar.height)
                        let color = bar.isCeiling ? inks.cut.color : inks.editionB.color.opacity(0.45)
                        ctx.fill(Path(rect), with: .color(color))
                    }

                    // Edition A envelope outline
                    if !barsA.isEmpty {
                        var outline = Path()
                        outline.move(to: CGPoint(x: barsA[0].x, y: h - barsA[0].height))
                        for bar in barsA.dropFirst() {
                            outline.addLine(to: CGPoint(x: bar.x, y: h - bar.height))
                        }
                        ctx.stroke(outline, with: .color(inks.editionA.color), lineWidth: 1.25)
                    }

                    // Baseline hairline
                    var base = Path()
                    base.move(to: CGPoint(x: 0, y: h - hairline * 0.5))
                    base.addLine(to: CGPoint(x: w, y: h - hairline * 0.5))
                    ctx.stroke(base, with: .color(inks.toleranceBand.color.opacity(0.6)), lineWidth: hairline)
                }
                .frame(height: 88)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    String(localized: "Amplitude histogram. Edition A ceiling mass \(shownNumber("%.1f", fpA.ceilingConcentration() * 100.0)) percent, \(fpA.clippedRunCount) clipped runs. Edition B ceiling mass \(shownNumber("%.1f", fpB.ceilingConcentration() * 100.0)) percent, \(fpB.clippedRunCount) clipped runs.")
                )

                HStack {
                    Text("−24 dBFS")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(inks.secondary.color)
                    Spacer()
                    Button {
                        histogramLogScale.toggle()
                        MobileHaptics.selectionConfirmed()
                    } label: {
                        Text(histogramLogScale ? "Log Scale" : "Linear Scale")
                            .font(.system(.caption2, design: .monospaced, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline))
                    Spacer()
                    Text("0 dBFS")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(inks.cut.color)
                }
            }
        }
    }

    // MARK: - Panel 5: Aligned K1 Spectral Waveform

    /// Attenuates ONLY the louder edition (`<= 0 dB`) so dynamic masters are never boosted into a limiter.
    private func auditionTrimDb(for position: EditionRockerPosition, diff: EditionDiff?) -> Double {
        let rawGainForB = diff?.loudnessMatchGainDbForB ?? 0.0
        guard rawGainForB.isFinite else { return 0.0 }
        switch position {
        case .a:
            return rawGainForB > 0 ? -rawGainForB : 0.0
        case .b:
            return rawGainForB < 0 ? rawGainForB : 0.0
        }
    }

    private func loudnessTrimBadgeText(for diff: EditionDiff?) -> String {
        let trimA = auditionTrimDb(for: .a, diff: diff)
        let trimB = auditionTrimDb(for: .b, diff: diff)
        if trimA < -0.05 {
            return String(format: "A %@ dB", EditionVerdictFormat.signed(trimA))
        }
        if trimB < -0.05 {
            return String(format: "B %@ dB", EditionVerdictFormat.signed(trimB))
        }
        return shownNumber("%.1f dB", 0.0)
    }

    private func spectralWaveformPanel(
        fpA: MasterFingerprint,
        fpB: MasterFingerprint
    ) -> some View {
        let span = sharedDurationSeconds
        let durA = max(1.0, envelopeA?.durationSeconds ?? fpA.durationSeconds)
        let durB = max(1.0, envelopeB?.durationSeconds ?? fpB.durationSeconds)
        let fractionA = max(0, min(1, auditionPositionA / durA))
        let posB = effectiveAlignment?.mappedPositionInB(fromA: auditionPositionA) ?? auditionPositionA
        let fractionB = max(0, min(1, posB / durB))

        return panelCard(
            title: String(localized: "ALIGNED WAVEFORMS"),
            trailing: HeardInFullIndexEntry.formatDuration(auditionPositionA)
        ) {
            GeometryReader { geo in
                let labelGutter: CGFloat = 24
                let stripWidth = max(1.0, geo.size.width - labelGutter)
                VStack(spacing: 8) {
                    spectralStripRow(label: "A", envelope: envelopeA, playheadFraction: fractionA, offsetSeconds: 0)
                    spectralStripRow(
                        label: "B",
                        envelope: envelopeB,
                        playheadFraction: fractionB,
                        offsetSeconds: effectiveAlignment?.offsetSeconds ?? 0
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isScrubbingWaveform) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            let localX = Double(value.location.x - labelGutter)
                            let frac = max(0, min(1, localX / Double(stripWidth)))
                            auditionPositionA = frac * span
                        }
                        .onEnded { _ in
                            if isAuditioning {
                                triggerAuditionSwitch(to: rockerPosition)
                            }
                        }
                )
            }
            .frame(height: 96)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Aligned waveforms of editions A and B at \(HeardInFullIndexEntry.formatDuration(auditionPositionA))")
            .accessibilityAdjustableAction { direction in
                auditionPositionA = max(0, min(span, auditionPositionA + (direction == .increment ? 5 : -5)))
                if isAuditioning { triggerAuditionSwitch(to: rockerPosition) }
            }
        }
    }

    private func spectralStripRow(
        label: String,
        envelope: WaveformEnvelope?,
        playheadFraction: Double,
        offsetSeconds: Double
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(label == "A" ? inks.editionA.color : inks.editionB.color)
                .frame(width: 16)

            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                guard w > 4, h > 4 else { return }

                // Centerline hairline
                var mid = Path()
                mid.move(to: CGPoint(x: 0, y: h * 0.5))
                mid.addLine(to: CGPoint(x: w, y: h * 0.5))
                ctx.stroke(mid, with: .color(inks.toleranceBand.color.opacity(0.3)), lineWidth: hairline)

                var shiftX: CGFloat = 0
                if let envelope, !envelope.peaks.isEmpty {
                    let colCount = max(24, min(220, Int(w / 2.0)))
                    let cols = SpectralWaveformLayout.columns(
                        peaks: envelope.peaks,
                        rms: envelope.rms,
                        spectralBins: envelope.spectralBins,
                        targetColumns: colCount
                    )
                    let step = w / CGFloat(max(1, cols.count))
                    let shiftFraction = envelope.durationSeconds > 0 ? (-offsetSeconds / envelope.durationSeconds) : 0
                    shiftX = CGFloat(shiftFraction) * w

                    for (idx, col) in cols.enumerated() {
                        let x = CGFloat(idx) * step + shiftX
                        guard x >= -step, x <= w + step else { continue }
                        let halfPeak = max(1.0, CGFloat(col.peak) * (h * 0.46))
                        let ink = SpectralWaveformLayout.inkColor(
                            for: col.bin,
                            isDark: isDarkPaper,
                            presentation: .referenceSpectral
                        ).color
                        let barRect = CGRect(
                            x: x,
                            y: h * 0.5 - halfPeak,
                            width: max(1.0, step * 0.72),
                            height: halfPeak * 2.0
                        )
                        ctx.fill(Path(barRect), with: .color(ink.opacity(0.86)))
                    }
                }

                // Apply the same horizontal alignment shiftX to Row B's playhead so it sits on the exact aligned transient.
                let px = max(0, min(w, CGFloat(max(0, min(1, playheadFraction))) * w + shiftX))
                var play = Path()
                play.move(to: CGPoint(x: px, y: 0))
                play.addLine(to: CGPoint(x: px, y: h))
                ctx.stroke(play, with: .color(palette.terracottaLow.color), lineWidth: 1.5)
            }
            .frame(height: 44)
        }
    }

    // MARK: - Braun A | B Rocker Controls

    private var phoneBottomRockerDock: some View {
        let trimLabel = loudnessTrimBadgeText(for: diff)
        return VStack(spacing: 6) {
            Rectangle()
                .fill(inks.toleranceBand.color.opacity(0.45))
                .frame(height: hairline)

            // The wide rocker is too wide for 320 points, and large text needs its own line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    dockPlayButton
                    braunRocker(metrics: .phone)
                    dockReadout(trimLabel)
                }
                HStack(spacing: 12) {
                    dockPlayButton
                    braunRocker(metrics: .pad)
                    dockReadout(trimLabel)
                }
                VStack(spacing: 6) {
                    HStack(spacing: 12) {
                        dockPlayButton
                        braunRocker(metrics: .phone)
                    }
                    dockReadout(trimLabel)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(paperColor)
    }

    private var dockPlayButton: some View {
        Button {
            toggleAudition()
        } label: {
            Image(systemName: isAuditioning ? "stop.fill" : "play.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(inks.editionA.color)
                .frame(width: 48, height: 48)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(inks.toleranceBand.color.opacity(0.5), lineWidth: hairline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isAuditioning ? "Stop Audition" : "Audition Loudness-Matched")
    }

    private func dockReadout(_ trimLabel: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(HeardInFullIndexEntry.formatDuration(auditionPositionA))
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .monospacedDigit()
            Text(trimLabel)
                .font(.system(.caption2, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(inks.secondary.color)
        }
        .lineLimit(1)
        .frame(minWidth: 68, alignment: .trailing)
    }

    private func iPadRockerBar(diff: EditionDiff) -> some View {
        let trimLabel = loudnessTrimBadgeText(for: diff)
        return HStack(spacing: 14) {
            Button {
                toggleAudition()
            } label: {
                Label(isAuditioning ? "Stop" : "Audition", systemImage: isAuditioning ? "stop.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(inks.toleranceBand.color.opacity(0.55), lineWidth: hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            braunRocker(metrics: .pad)

            VStack(alignment: .leading, spacing: 2) {
                Text("Loudness-Matched Audition (\(trimLabel) attenuation)")
                    .font(.system(.caption, design: .monospaced, weight: .medium))
                    .monospacedDigit()
                Text("Shortcuts: A · B · Tab")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(inks.secondary.color)
            }

            Spacer()

            Text(HeardInFullIndexEntry.formatDuration(auditionPositionA))
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .monospacedDigit()
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline))
    }

    private func braunRocker(metrics: EditionRockerMetrics) -> some View {
        let thumbX = metrics.thumbOriginX(for: rockerPosition)
        let animation: Animation? = reduceMotion
            ? nil
            : .spring(response: metrics.springResponse, dampingFraction: metrics.springDampingFraction)

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: metrics.cornerRadius)
                .fill(inks.toleranceBand.color.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.cornerRadius)
                        .stroke(inks.toleranceBand.color.opacity(0.65), lineWidth: hairline)
                )

            RoundedRectangle(cornerRadius: max(2, metrics.cornerRadius - 2))
                .fill(rockerPosition == .a ? inks.editionA.color : inks.editionB.color)
                .frame(width: metrics.thumbWidth, height: metrics.thumbHeight)
                .offset(x: thumbX)
                .animation(animation, value: rockerPosition)

            HStack(spacing: 0) {
                Button {
                    selectRocker(.a)
                } label: {
                    Text("A")
                        .font(.system(.headline, design: .monospaced, weight: .bold))
                        .foregroundStyle(rockerPosition == .a ? paperColor : inks.editionA.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Audition Edition A")
                .accessibilityAddTraits(rockerPosition == .a ? [.isSelected] : [])

                Button {
                    selectRocker(.b)
                } label: {
                    Text("B")
                        .font(.system(.headline, design: .monospaced, weight: .bold))
                        .foregroundStyle(rockerPosition == .b ? paperColor : inks.editionB.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Audition Edition B")
                .accessibilityAddTraits(rockerPosition == .b ? [.isSelected] : [])
            }
        }
        .frame(width: metrics.width, height: max(metrics.minimumHitTarget, metrics.height))
    }

    private var abxActionRow: some View {
        HStack {
            Button {
                stopAudition()
                showABXSheet = true
            } label: {
                Label("Blind-Test These Editions", systemImage: "ear.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(inks.editionA.color.opacity(0.65), lineWidth: hairline)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(trackB == nil)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Panel Wrapper & States

    private func panelCard<Content: View>(
        title: String,
        trailing: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(inks.secondary.color)
                Spacer()
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(inks.editionA.color)
            }
            Rectangle()
                .fill(inks.toleranceBand.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(12)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(inks.toleranceBand.color.opacity(0.45), lineWidth: hairline)
        )
    }

    private var noPartnerSelectedState: some View {
        VStack(spacing: 14) {
            Text("Select a Second Edition")
                .font(.system(.title3, design: .serif, weight: .semibold))
            Text("Choose another edition or mastering of “\(trackA.displayTitle)” from your library to compare loudness, dynamics, spectrum, and waveform alignment.")
                .font(.subheadline)
                .foregroundStyle(inks.secondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                showEditionPicker = true
            } label: {
                Text("Choose Edition B")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(inks.editionA.color, lineWidth: hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var analyzingState: some View {
        VStack(spacing: 12) {
            ProgressView(value: Double(finishedMeasurements), total: 4)
                .frame(maxWidth: 220)
            Text("Measuring both songs: \(finishedMeasurements) of 4 steps done")
                .font(.footnote)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .foregroundStyle(inks.secondary.color)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text("Couldn’t Compare Editions")
                .font(.system(.title3, design: .serif, weight: .semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(inks.secondary.color)
                .multilineTextAlignment(.center)
            Button {
                attempt += 1
            } label: {
                Text("Try Again")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(inks.editionA.color, lineWidth: hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sheets

    private var editionPickerSheet: some View {
        MobileSongPickerSheet(
            title: "Choose Edition B",
            tracks: store.tracks,
            tracksVersion: store.searchIndexVersion,
            suggestions: candidates.map { .init(track: $0.track, note: $0.confidence.displayName) },
            excludedTrackID: trackA.id,
            onSelect: { selected in
                trackB = selected
                showEditionPicker = false
            },
            onCancel: {
                showEditionPicker = false
            }
        )
    }

    private var cosmeticFinishSheet: some View {
        NavigationStack {
            MobileForm {
                Section("Sheet Paper Finish") {
                    Picker("Paper Finish", selection: studio.listeningChoice(\.linerTreatment)) {
                        ForEach(StudioLinerTreatment.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.inline)
                }

                Section("Instrument Meter Face") {
                    Picker("Meter Face", selection: studio.listeningChoice(\.meterFace)) {
                        ForEach(StudioMeterFace.allCases) { face in
                            Text(face.displayName).tag(face)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Sheet Finish")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showCosmeticPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Analysis & Private Audition

    private func loadCandidatesAndDefaultPartner() async {
        let library = store.tracks
        let referenceTrack = trackA
        let matched = await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [EditionCandidate]() }
            return EditionMatcher.findCandidates(for: referenceTrack, in: library)
        }.value
        guard !Task.isCancelled else { return }
        candidates = matched
        if trackB == nil, let first = matched.first {
            trackB = first.track
        }
    }

    private func analyzeCurrentPair() async {
        stopAudition()
        manualNudgeSeconds = 0
        analysisError = nil
        fingerprintA = nil
        fingerprintB = nil
        envelopeA = nil
        envelopeB = nil
        baseAlignment = nil

        guard let resolvedB = trackB else { return }

        // Load linked L4 Physical Editions for catalogue headers
        let keyA = AlbumGrouper.canonicalAlbumKey(for: trackA)
        let keyB = AlbumGrouper.canonicalAlbumKey(for: resolvedB)
        physicalEditionA = (try? await store.database.fetchPhysicalEditions(albumKey: keyA))?.first
        physicalEditionB = (try? await store.database.fetchPhysicalEditions(albumKey: keyB))?.first

        guard !Task.isCancelled else { return }
        isAnalyzing = true
        finishedMeasurements = 0
        // When the pair changes, the next comparison is already running when this one ends.
        defer { if !Task.isCancelled { isAnalyzing = false } }

        do {
            let analyzer = MasterFingerprintAnalyzer()
            let waveAnalyzer = WaveformAnalyzer()
            let cache = fingerprintCache
            let songA = trackA
            async let fpATask = counted { try await analyzer.analyze(track: songA, cache: cache) }
            async let fpBTask = counted { try await analyzer.analyze(track: resolvedB, cache: cache) }
            async let envATask = counted { try await waveAnalyzer.analyzeSpectral(for: songA, bins: 512) }
            async let envBTask = counted { try await waveAnalyzer.analyzeSpectral(for: resolvedB, bins: 512) }

            let (fpA, fpB) = try await (fpATask, fpBTask)
            let envA = try? await envATask
            let envB = try? await envBTask
            guard !Task.isCancelled else { return }

            let aligned = await Task.detached(priority: .userInitiated) {
                EditionAligner.align(fingerprintA: fpA, fingerprintB: fpB)
            }.value
            guard !Task.isCancelled else { return }
            self.fingerprintA = fpA
            self.fingerprintB = fpB
            self.envelopeA = envA
            self.envelopeB = envB
            self.baseAlignment = aligned
        } catch {
            guard !Task.isCancelled else { return }
            analysisError = UserFacingErrorFormatter.format(error, fallback: String(localized: "One of the songs couldn’t be read."))
        }
    }

    /// Adds one step to the progress bar when a measurement is done.
    @MainActor
    private func counted<T: Sendable>(_ measure: @Sendable () async throws -> T) async throws -> T {
        let result = try await measure()
        if !Task.isCancelled { finishedMeasurements += 1 }
        return result
    }

    private func updateKeyboardCompareBridge() {
        if diff != nil {
            MobileEditionCompareKeyboardBridge.shared.register(
                token: keyboardBridgeToken,
                actions: MobileEditionCompareKeyboardActions(
                    onSelectA: { selectRocker(.a) },
                    onSelectB: { selectRocker(.b) },
                    onToggleAB: { selectRocker(rockerPosition.toggled) }
                )
            )
        } else {
            MobileEditionCompareKeyboardBridge.shared.unregister(token: keyboardBridgeToken)
        }
    }

    private func selectRocker(_ next: EditionRockerPosition) {
        guard rockerPosition != next else { return }
        if isAuditioning, let start = auditionStartWallTime {
            auditionPositionA = min(sharedDurationSeconds, max(0, auditionBasePosA + Date().timeIntervalSince(start)))
        }
        rockerPosition = next
        MobileHaptics.selectionConfirmed()
        if isAuditioning {
            triggerAuditionSwitch(to: next)
        }
    }

    private func nudgeAlignment(bySeconds delta: Double) {
        manualNudgeSeconds = max(-5.0, min(5.0, manualNudgeSeconds + delta))
        MobileHaptics.selectionConfirmed()
        if isAuditioning {
            triggerAuditionSwitch(to: rockerPosition)
        }
    }

    private func toggleAudition() {
        if isAuditioning {
            stopAudition()
        } else {
            isAuditioning = true
            triggerAuditionSwitch(to: rockerPosition)
        }
    }

    private func triggerAuditionSwitch(to position: EditionRockerPosition) {
        guard let playback, let resolvedB = trackB else {
            isAuditioning = false
            return
        }
        analysisError = nil
        if auditionToken == nil {
            auditionToken = playback.beginPrivateAudition()
        }
        let engine = playback.engine
        auditionGeneration &+= 1
        let generation = auditionGeneration
        auditionTask?.cancel()
        auditionClockTask?.cancel()
        auditionClockTask = nil
        auditionStartWallTime = nil

        let startA = max(0, min(sharedDurationSeconds - 0.1, auditionPositionA))
        let targetTrack = position == .a ? trackA : resolvedB
        let startSeconds: Double
        if position == .a {
            startSeconds = startA
        } else {
            startSeconds = max(0.0, effectiveAlignment?.mappedPositionInB(fromA: startA) ?? startA)
        }
        // Attenuate ONLY the louder edition so dynamic masters are never boosted into the limiter.
        let trimDb = auditionTrimDb(for: position, diff: diff)

        auditionTask = Task { @MainActor in
            do {
                try await engine.play(
                    track: targetTrack,
                    nextTrack: nil,
                    startAtSeconds: startSeconds,
                    startPaused: false,
                    privateAudition: true,
                    auditionGainTrimDb: trimDb
                )
                guard !Task.isCancelled, auditionGeneration == generation, isAuditioning else { return }
                guard engine.status == .playing else {
                    stopAudition()
                    analysisError = String(localized: "Audio playback could not start.")
                    return
                }
                auditionBasePosA = startA
                auditionStartWallTime = Date()
                startAuditionClock(generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, auditionGeneration == generation else { return }
                self.isAuditioning = false
                self.analysisError = UserFacingErrorFormatter.format(error, fallback: String(localized: "One of the songs couldn’t be read."))
            }
        }
    }

    enum AuditionStep { case run, hold, stop }

    /// What the playhead does while the player is in this state. A call only holds the song, and it goes on afterwards.
    /// Unplugged headphones or the end of the file end it.
    nonisolated static func auditionStep(status: PlaybackStatus, isInterrupted: Bool) -> AuditionStep {
        switch status {
        case .playing: return .run
        case .loading: return .hold
        case .paused: return isInterrupted ? .hold : .stop
        case .stopped: return .stop
        }
    }

    private func startAuditionClock(generation: UInt64) {
        auditionClockTask?.cancel()
        auditionClockTask = Task { @MainActor in
            while !Task.isCancelled && isAuditioning && auditionGeneration == generation {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, isAuditioning, auditionGeneration == generation else { break }
                guard !waveformScrubActive, let start = auditionStartWallTime else { continue }
                guard let engine = playback?.engine else { break }
                let step = Self.auditionStep(status: engine.status, isInterrupted: engine.isInterrupted)
                if step == .stop {
                    stopAudition()
                    break
                }
                if step == .hold {
                    auditionBasePosA = auditionPositionA
                    auditionStartWallTime = Date()
                    continue
                }
                let nextPos = auditionBasePosA + Date().timeIntervalSince(start)
                if nextPos >= sharedDurationSeconds {
                    auditionPositionA = 0
                    stopAudition()
                    break
                }
                auditionPositionA = nextPos
            }
        }
    }

    private func stopAudition() {
        auditionGeneration &+= 1
        auditionTask?.cancel()
        auditionTask = nil
        auditionClockTask?.cancel()
        auditionClockTask = nil
        if isAuditioning {
            playback?.stopPrivateAuditionAudio()
        }
        isAuditioning = false
        auditionStartWallTime = nil
    }

    private func teardownAuditionSession() {
        stopAudition()
        if let token = auditionToken {
            auditionToken = nil
            playback?.scheduleEndPrivateAudition(token: token)
        }
    }

    private func meterFaceAccent(_ face: StudioMeterFace) -> Color {
        switch face {
        case .standard, .precisionIvory, .anodizedSilver, .nagraSilver:
            return inks.editionA.color
        case .blackLaboratory:
            return palette.terracottaLow.color
        case .sapphireGlass:
            return palette.prussian.color
        case .phosphorScope:
            return palette.celadonHigh.color
        }
    }
}

// MARK: - VoiceOver Audio Graphs (AXChartDescriptorRepresentable)

private struct LoudnessTimelineChartDescriptor: AXChartDescriptorRepresentable {
    let fpA: MasterFingerprint
    let fpB: MasterFingerprint
    let diff: EditionDiff

    func makeChartDescriptor() -> AXChartDescriptor {
        let count = max(1, max(fpA.shortTermLUFSTimeline.count, fpB.shortTermLUFSTimeline.count))
        let xAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Time"),
            range: 0...Double(count),
            gridlinePositions: []
        ) { String(localized: "\(Int($0)) seconds") }

        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Short-Term Loudness"),
            range: -40...0,
            gridlinePositions: []
        ) { shownNumber("%.1f LUFS", $0) }

        let seriesA = AXDataSeriesDescriptor(
            name: String(localized: "Edition A"),
            isContinuous: true,
            dataPoints: fpA.shortTermLUFSTimeline.enumerated().map {
                AXDataPoint(x: Double($0.offset), y: Double($0.element))
            }
        )
        let seriesB = AXDataSeriesDescriptor(
            name: String(localized: "Edition B"),
            isContinuous: true,
            dataPoints: fpB.shortTermLUFSTimeline.enumerated().map {
                AXDataPoint(x: Double($0.offset), y: Double($0.element))
            }
        )

        return AXChartDescriptor(
            title: String(localized: "Loudness Timeline"),
            summary: EditionCompareLayout.accessibilitySummary(diff: diff, editionA: fpA, editionB: fpB),
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: [seriesA, seriesB]
        )
    }
}

private struct ThirdOctaveDeltaChartDescriptor: AXChartDescriptorRepresentable {
    let diff: EditionDiff

    func makeChartDescriptor() -> AXChartDescriptor {
        let xAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Frequency"),
            range: 20...20_000,
            gridlinePositions: []
        ) { value in
            value >= 1_000 ? shownNumber("%.1f kHz", value / 1_000.0) : "\(Int(value)) Hz"
        }

        let range = EditionCompareLayout.fittedDeltaRangeDB(for: diff.normalizedThirdOctaveDeltaDB)
        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Level Delta"),
            range: -range...range,
            gridlinePositions: []
        ) { shownNumber("%+.1f dB", $0) }

        let points = diff.normalizedThirdOctaveDeltaDB.prefix(ThirdOctaveBands.count).enumerated().map { idx, delta in
            AXDataPoint(
                x: ThirdOctaveBands.centerFrequenciesHz[idx],
                y: delta,
                label: "\(ThirdOctaveBands.labels[idx]) Hz"
            )
        }
        let series = AXDataSeriesDescriptor(name: String(localized: "Edition B minus A"), isContinuous: true, dataPoints: points)

        return AXChartDescriptor(
            title: String(localized: "One-Third Octave Spectral Delta"),
            summary: String(localized: "Spectral tilt \(shownNumber("%+.2f", diff.spectralTiltDBPerOctave)) dB per octave"),
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: [series]
        )
    }
}
