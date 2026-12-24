import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Broadcast Loudness Laboratory Panel (100% Free EBU R128 / ITU-R BS.1770-4)

/// Calibrated ITU-R BS.1770-4 / EBU R128 broadcast loudness monitor with Momentary (400 ms),
/// Short-Term (3 s), Integrated loudness, Loudness Range (LRA), 4× True Peak L/R (`dBTP`),
/// rolling `-48...0 LUFS` loudness history trace, target reference selector, and reset control.
/// 100% free in Standard finish; honors all Studio Meter Faces including `.nagraSilver`.
public struct BroadcastLoudnessPanel: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    public let frame: AudioTelemetryFrame
    public let history: LoudnessHistoryBuffer
    @Binding public var target: LoudnessTargetReference
    public let face: StudioMeterFace
    public let onResetIntegrated: (() -> Void)?
    public let compact: Bool

    public init(
        frame: AudioTelemetryFrame,
        history: LoudnessHistoryBuffer,
        target: Binding<LoudnessTargetReference>,
        face: StudioMeterFace = .standard,
        onResetIntegrated: (() -> Void)? = nil,
        compact: Bool = false
    ) {
        self.frame = frame
        self.history = history
        self._target = target
        self.face = face
        self.onResetIntegrated = onResetIntegrated
        self.compact = compact
    }

    fileprivate struct LoudnessTheme: Equatable {
        let enclosure: Color?
        let plateTop: Color
        let plateBottom: Color
        let ink: Color
        let mutedInk: Color
        let plateInk: Color
        let plateMutedInk: Color
        let hairline: Color
        let gridLine: Color
        let momentaryBar: Color
        let momentaryHot: Color
        let shortTermCurve: Color
        let targetLine: Color
        let warningAmber: Color
        let criticalRed: Color
        let cellSurface: Color
        let trackOff: Color
    }

    private var theme: LoudnessTheme {
        switch face {
        case .standard:
            return LoudnessTheme(
                enclosure: nil,
                plateTop: palette.surface,
                plateBottom: palette.surface,
                ink: palette.ink,
                mutedInk: palette.secondaryInk,
                plateInk: palette.ink,
                plateMutedInk: palette.secondaryInk,
                hairline: palette.hairline,
                gridLine: palette.ink.opacity(0.10),
                momentaryBar: palette.playerAccent.opacity(0.32),
                momentaryHot: Color(red: 0.84, green: 0.34, blue: 0.22).opacity(0.42),
                shortTermCurve: palette.playerAccent,
                targetLine: Color(red: 0.85, green: 0.52, blue: 0.16),
                warningAmber: Color(red: 0.85, green: 0.56, blue: 0.14),
                criticalRed: palette.criticalTextColor,
                cellSurface: palette.surface,
                trackOff: palette.hairline
            )
        case .precisionIvory:
            return LoudnessTheme(
                enclosure: Color(red: 0.96, green: 0.935, blue: 0.875),
                plateTop: Color(red: 0.975, green: 0.946, blue: 0.87),
                plateBottom: Color(red: 0.945, green: 0.915, blue: 0.84),
                ink: Color(red: 0.11, green: 0.12, blue: 0.105),
                mutedInk: Color(red: 0.34, green: 0.33, blue: 0.29),
                plateInk: Color(red: 0.11, green: 0.12, blue: 0.105),
                plateMutedInk: Color(red: 0.34, green: 0.33, blue: 0.29),
                hairline: Color(red: 0.11, green: 0.12, blue: 0.105).opacity(0.20),
                gridLine: Color(red: 0.11, green: 0.12, blue: 0.105).opacity(0.14),
                momentaryBar: Color(red: 0.15, green: 0.36, blue: 0.29).opacity(0.28),
                momentaryHot: Color(red: 0.65, green: 0.20, blue: 0.12).opacity(0.34),
                shortTermCurve: Color(red: 0.12, green: 0.33, blue: 0.26),
                targetLine: Color(red: 0.65, green: 0.20, blue: 0.12),
                warningAmber: Color(red: 0.64, green: 0.40, blue: 0.08),
                criticalRed: Color(red: 0.60, green: 0.14, blue: 0.09),
                cellSurface: Color(red: 0.935, green: 0.905, blue: 0.835),
                trackOff: Color(red: 0.85, green: 0.815, blue: 0.74)
            )
        case .anodizedSilver:
            return LoudnessTheme(
                enclosure: Color(red: 0.885, green: 0.90, blue: 0.91),
                plateTop: Color(red: 0.855, green: 0.870, blue: 0.885),
                plateBottom: Color(red: 0.815, green: 0.835, blue: 0.850),
                ink: Color(red: 0.10, green: 0.115, blue: 0.13),
                mutedInk: Color(red: 0.30, green: 0.33, blue: 0.36),
                plateInk: Color(red: 0.10, green: 0.115, blue: 0.13),
                plateMutedInk: Color(red: 0.30, green: 0.33, blue: 0.36),
                hairline: Color(red: 0.10, green: 0.115, blue: 0.13).opacity(0.20),
                gridLine: Color(red: 0.10, green: 0.115, blue: 0.13).opacity(0.14),
                momentaryBar: Color(red: 0.14, green: 0.31, blue: 0.42).opacity(0.28),
                momentaryHot: Color(red: 0.66, green: 0.19, blue: 0.12).opacity(0.35),
                shortTermCurve: Color(red: 0.11, green: 0.28, blue: 0.40),
                targetLine: Color(red: 0.66, green: 0.19, blue: 0.12),
                warningAmber: Color(red: 0.62, green: 0.38, blue: 0.07),
                criticalRed: Color(red: 0.60, green: 0.14, blue: 0.09),
                cellSurface: Color(red: 0.84, green: 0.86, blue: 0.875),
                trackOff: Color(red: 0.74, green: 0.765, blue: 0.79)
            )
        case .blackLaboratory:
            return LoudnessTheme(
                enclosure: Color(red: 0.08, green: 0.09, blue: 0.10),
                plateTop: Color(red: 0.055, green: 0.062, blue: 0.070),
                plateBottom: Color(red: 0.048, green: 0.054, blue: 0.062),
                ink: Color(red: 0.955, green: 0.94, blue: 0.90),
                mutedInk: Color(red: 0.67, green: 0.66, blue: 0.63),
                plateInk: Color(red: 0.955, green: 0.94, blue: 0.90),
                plateMutedInk: Color(red: 0.67, green: 0.66, blue: 0.63),
                hairline: Color(red: 0.955, green: 0.94, blue: 0.90).opacity(0.16),
                gridLine: Color(red: 0.955, green: 0.94, blue: 0.90).opacity(0.10),
                momentaryBar: Color(red: 0.57, green: 0.78, blue: 0.71).opacity(0.30),
                momentaryHot: Color(red: 1.0, green: 0.54, blue: 0.41).opacity(0.38),
                shortTermCurve: Color(red: 0.63, green: 0.84, blue: 0.77),
                targetLine: Color(red: 0.95, green: 0.72, blue: 0.34),
                warningAmber: Color(red: 0.96, green: 0.74, blue: 0.30),
                criticalRed: Color(red: 1.0, green: 0.50, blue: 0.38),
                cellSurface: Color(red: 0.115, green: 0.125, blue: 0.138),
                trackOff: Color(red: 0.16, green: 0.175, blue: 0.19)
            )
        case .sapphireGlass:
            return LoudnessTheme(
                enclosure: Color(red: 0.035, green: 0.043, blue: 0.055),
                plateTop: Color(red: 0.045, green: 0.155, blue: 0.355),
                plateBottom: Color(red: 0.028, green: 0.095, blue: 0.235),
                ink: Color(red: 0.87, green: 0.96, blue: 1.0),
                mutedInk: Color(red: 0.58, green: 0.79, blue: 0.95),
                plateInk: Color(red: 0.87, green: 0.96, blue: 1.0),
                plateMutedInk: Color(red: 0.62, green: 0.84, blue: 0.98),
                hairline: Color(red: 0.36, green: 0.64, blue: 0.92).opacity(0.42),
                gridLine: Color(red: 0.64, green: 0.87, blue: 1.0).opacity(0.18),
                momentaryBar: Color(red: 0.34, green: 0.93, blue: 0.62).opacity(0.30),
                momentaryHot: Color(red: 1.0, green: 0.46, blue: 0.32).opacity(0.40),
                shortTermCurve: Color(red: 0.46, green: 0.97, blue: 0.78),
                targetLine: Color(red: 1.0, green: 0.76, blue: 0.34),
                warningAmber: Color(red: 1.0, green: 0.78, blue: 0.34),
                criticalRed: Color(red: 1.0, green: 0.44, blue: 0.32),
                cellSurface: Color(red: 0.055, green: 0.095, blue: 0.175),
                trackOff: Color(red: 0.075, green: 0.145, blue: 0.26)
            )
        case .phosphorScope:
            return LoudnessTheme(
                enclosure: Color(red: 0.039, green: 0.059, blue: 0.051),
                plateTop: Color(red: 0.040, green: 0.088, blue: 0.072),
                plateBottom: Color(red: 0.030, green: 0.062, blue: 0.052),
                ink: Color(red: 0.72, green: 0.96, blue: 0.82),
                mutedInk: Color(red: 0.42, green: 0.74, blue: 0.58),
                plateInk: Color(red: 0.72, green: 0.96, blue: 0.82),
                plateMutedInk: Color(red: 0.48, green: 0.78, blue: 0.62),
                hairline: Color(red: 0.16, green: 0.36, blue: 0.29),
                gridLine: Color(red: 0.145, green: 0.33, blue: 0.26).opacity(0.70),
                momentaryBar: Color(red: 0.36, green: 0.90, blue: 0.63).opacity(0.30),
                momentaryHot: Color(red: 1.0, green: 0.73, blue: 0.26).opacity(0.42),
                shortTermCurve: Color(red: 0.46, green: 0.96, blue: 0.70),
                targetLine: Color(red: 1.0, green: 0.73, blue: 0.26),
                warningAmber: Color(red: 1.0, green: 0.73, blue: 0.26),
                criticalRed: Color(red: 1.0, green: 0.46, blue: 0.30),
                cellSurface: Color(red: 0.055, green: 0.115, blue: 0.092),
                trackOff: Color(red: 0.09, green: 0.19, blue: 0.155)
            )
        case .nagraSilver:
            // Matte black Swiss chassis (#15171A) + finely brushed silver chart dial (#D8D9DC -> #C6C8CC) + vermilion (#C73828)
            return LoudnessTheme(
                enclosure: Color(red: 0.082, green: 0.090, blue: 0.102),
                plateTop: Color(red: 0.847, green: 0.851, blue: 0.863),
                plateBottom: Color(red: 0.776, green: 0.784, blue: 0.800),
                ink: Color(red: 0.91, green: 0.92, blue: 0.935),
                mutedInk: Color(red: 0.66, green: 0.68, blue: 0.71),
                plateInk: Color(red: 0.071, green: 0.078, blue: 0.090),
                plateMutedInk: Color(red: 0.24, green: 0.26, blue: 0.29),
                hairline: Color(red: 0.91, green: 0.92, blue: 0.935).opacity(0.18),
                gridLine: Color(red: 0.078, green: 0.086, blue: 0.094).opacity(0.18),
                momentaryBar: Color(red: 0.12, green: 0.14, blue: 0.16).opacity(0.26),
                momentaryHot: Color(red: 0.780, green: 0.220, blue: 0.157).opacity(0.36),
                shortTermCurve: Color(red: 0.078, green: 0.086, blue: 0.094),
                targetLine: Color(red: 0.780, green: 0.220, blue: 0.157),
                warningAmber: Color(red: 0.95, green: 0.70, blue: 0.26),
                criticalRed: Color(red: 0.88, green: 0.28, blue: 0.21),
                cellSurface: Color(red: 0.125, green: 0.135, blue: 0.152),
                trackOff: Color(red: 0.18, green: 0.19, blue: 0.21)
            )
        }
    }

    private static let minLUFS = LoudnessPaper.minLUFS

    private func formatLUFS(_ value: Float) -> String {
        guard value.isFinite, value > -69.5 else { return "—.—" }
        return shownNumber("%+.1f", value).replacingOccurrences(of: "-", with: "−")
    }

    private func formatLRA(_ value: Float) -> String {
        guard value.isFinite, value >= 0.05 else { return "0.0" }
        return shownNumber("%.1f", value)
    }

    private func formatDBTP(_ value: Float) -> String {
        guard value.isFinite, value > -95.0 else { return "—.—" }
        return shownNumber("%+.1f", value).replacingOccurrences(of: "-", with: "−")
    }

    private var shortTargetCode: String {
        switch target {
        case .replayGain18: return "−18 RG"
        case .streaming14: return "−14 STR"
        case .ebuR128: return "−23 R128"
        case .appleSoundCheck16: return "−16 SC"
        }
    }

    private var integratedDeltaText: String? {
        guard frame.integratedLUFS.isFinite, frame.integratedLUFS > -69.5 else { return nil }
        let delta = frame.integratedLUFS - target.targetLUFS
        return shownNumber("%+.1f LU", delta).replacingOccurrences(of: "-", with: "−")
    }

    public var body: some View {
        let t = theme
        let px = 1.0 / max(1.0, displayScale)

        VStack(alignment: .leading, spacing: compact ? 8 : 11) {
            // Header: standard title + target selector + reset integrated button
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("BROADCAST LOUDNESS · EBU R128")
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(t.ink)
                    if !compact {
                        Text("ITU-R BS.1770-4 · K-WEIGHTED · 4× TRUE PEAK")
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(t.mutedInk)
                    }
                }

                Spacer(minLength: 4)

                Picker("Loudness Target", selection: $target) {
                    ForEach(LoudnessTargetReference.allCases) { ref in
                        Text(LocalizedStringKey(ref.displayName)).tag(ref)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: compact ? 150 : 185)
                .accessibilityLabel("Loudness target reference")

                if let onResetIntegrated {
                    Button {
                        onResetIntegrated()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .semibold))
                            if !compact {
                                Text("Reset I")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .foregroundStyle(t.ink)
                        .background(t.cellSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(t.hairline, lineWidth: px)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Reset Integrated Loudness, LRA, True Peak, and history trace")
                    .accessibilityLabel("Reset integrated loudness")
                }
            }

            // 4-cell Swiss numeric instrument grid (M · S · I · LRA)
            let columns = Array(
                repeating: GridItem(.flexible(minimum: 68), spacing: compact ? 6 : 8),
                count: compact ? 2 : 4
            )
            LazyVGrid(columns: columns, spacing: compact ? 6 : 8) {
                readoutCell(
                    code: "M · 400 ms",
                    value: formatLUFS(frame.momentaryLUFS),
                    unit: "LUFS",
                    footnote: nil,
                    highlight: frame.momentaryLUFS > target.targetLUFS + 3.0 ? t.warningAmber : nil,
                    theme: t,
                    px: px
                )
                .help("Loudness right now, averaged over 0.4 seconds. LUFS measures how loud something sounds: closer to 0 is louder.")
                readoutCell(
                    code: "S · 3 s",
                    value: formatLUFS(frame.shortTermLUFS),
                    unit: "LUFS",
                    footnote: nil,
                    highlight: nil,
                    theme: t,
                    px: px
                )
                .help("Loudness of the last 3 seconds.")
                readoutCell(
                    code: "I · INT",
                    value: formatLUFS(frame.integratedLUFS),
                    unit: "LUFS",
                    footnote: integratedDeltaText,
                    highlight: nil,
                    theme: t,
                    px: px
                )
                .help("Loudness of the whole track so far. The small number is the distance from the target you chose.")
                readoutCell(
                    code: "LRA",
                    value: formatLRA(frame.loudnessRangeLU),
                    unit: "LU",
                    footnote: nil,
                    highlight: nil,
                    theme: t,
                    px: px
                )
                .help("Loudness range: the gap between the quiet and loud parts so far. Bigger means more contrast.")
            }

            // Loudness History Trace Canvas (-48 to 0 LUFS)
            loudnessHistoryCanvas(theme: t, px: px)
                .frame(height: compact ? 112 : 162)
                .accessibilityHidden(true)

            // True Peak L / R dBTP precision strip
            truePeakStrip(theme: t, px: px)
                .help("The highest point the sound reaches once your DAC plays it, in dBTP. Above 0 it can distort.")
        }
        .padding(t.enclosure == nil ? 0 : (compact ? 10 : 14))
        .background {
            if let enclosure = t.enclosure {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(enclosure)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(t.hairline, lineWidth: px)
                    )
            }
        }
        .foregroundStyle(t.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: accessibilitySummary))
    }

    private var accessibilitySummary: String {
        String(localized: "Broadcast loudness monitor, target \(target.displayName), momentary \(formatLUFS(frame.momentaryLUFS)) LUFS, short-term \(formatLUFS(frame.shortTermLUFS)) LUFS, integrated \(formatLUFS(frame.integratedLUFS)) LUFS, loudness range \(formatLRA(frame.loudnessRangeLU)) LU, true peak left \(formatDBTP(frame.truePeakLeftDBTP)) dBTP, right \(formatDBTP(frame.truePeakRightDBTP)) dBTP")
    }

    private func readoutCell(
        code: String,
        value: String,
        unit: String,
        footnote: String?,
        highlight: Color?,
        theme t: LoudnessTheme,
        px: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(code)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
                Spacer(minLength: 2)
                if let footnote {
                    Text(verbatim: footnote)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(face == .nagraSilver ? Color(red: 0.96, green: 0.44, blue: 0.36) : t.targetLine)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: value)
                    .font(.system(size: compact ? 16 : 19, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(highlight ?? t.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(unit)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
            }
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(t.cellSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(t.hairline, lineWidth: px)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(code) \(value) \(unit)"))
    }

    private func loudnessHistoryCanvas(theme t: LoudnessTheme, px: CGFloat) -> some View {
        let samples = history.orderedSamples
        let maxFrames = max(1, history.maxFrames)
        let targetVal = target.targetLUFS
        let targetTag = shortTargetCode

        let paper = LoudnessPaper(t: t, black: face == .nagraSilver, compact: compact, px: px, displayScale: displayScale)
        return paper.equatable().overlay { Canvas { context, size in
            guard size.width > 36, size.height > 28 else { return }

            let plot = LoudnessPaper.plot(size)
            func yForLUFS(_ lufs: Float) -> CGFloat { LoudnessPaper.y(lufs, in: plot) }

            // Plot Momentary bars + Short-Term polyline inside plot clip
            context.drawLayer { layer in
                layer.clip(to: Path(plot))

                let colStep = plot.width / CGFloat(maxFrames)
                let barWidth = max(1.0, colStep * 0.72)
                let startCol = max(0, maxFrames - samples.count)

                var shortTermPath = Path()
                var startedShortTerm = false
                var newestShortTermPt: CGPoint?

                for (idx, sample) in samples.enumerated() {
                    let col = startCol + idx
                    let centerX = plot.minX + (CGFloat(col) + 0.5) * colStep

                    if sample.momentaryLUFS > Self.minLUFS {
                        let yTop = yForLUFS(sample.momentaryLUFS)
                        let barRect = CGRect(
                            x: centerX - barWidth * 0.5,
                            y: yTop,
                            width: barWidth,
                            height: max(1, plot.maxY - yTop)
                        )
                        let isHot = sample.momentaryLUFS > targetVal + 2.0
                        layer.fill(Path(barRect), with: .color(isHot ? t.momentaryHot : t.momentaryBar))
                    }

                    if sample.shortTermLUFS > Self.minLUFS {
                        let pt = CGPoint(x: centerX, y: yForLUFS(sample.shortTermLUFS))
                        if !startedShortTerm {
                            shortTermPath.move(to: pt)
                            startedShortTerm = true
                        } else {
                            shortTermPath.addLine(to: pt)
                        }
                        newestShortTermPt = pt
                    }
                }

                if startedShortTerm {
                    layer.stroke(
                        shortTermPath,
                        with: .color(t.shortTermCurve),
                        style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
                    )
                    if let pt = newestShortTermPt {
                        let dot = Path(ellipseIn: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5))
                        layer.fill(dot, with: .color(t.shortTermCurve))
                    }
                }

                // Dashed target reference line
                let targetY = (yForLUFS(targetVal) * displayScale).rounded() / displayScale
                var targetLine = Path()
                targetLine.move(to: CGPoint(x: plot.minX, y: targetY))
                targetLine.addLine(to: CGPoint(x: plot.maxX, y: targetY))
                layer.stroke(
                    targetLine,
                    with: .color(t.targetLine),
                    style: StrokeStyle(lineWidth: max(1.0, px * 1.4), dash: [4, 3])
                )

                // Calibrated inline target pill at right edge
                let tagW: CGFloat = 52
                let tagH: CGFloat = 13
                let tagY = min(max(plot.minY + 2, targetY - tagH - 2), plot.maxY - tagH - 2)
                let tagRect = CGRect(x: plot.maxX - tagW - 3, y: tagY, width: tagW, height: tagH)
                layer.fill(Path(roundedRect: tagRect, cornerRadius: 2.5), with: .color(t.targetLine))
                layer.draw(
                    Text(verbatim: targetTag)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.white),
                    at: CGPoint(x: tagRect.midX, y: tagRect.midY)
                )
            }
        } }
    }

    private func truePeakStrip(theme t: LoudnessTheme, px: CGFloat) -> some View {
        let maxPeak = max(frame.truePeakLeftDBTP, frame.truePeakRightDBTP)
        let isCritical = maxPeak >= -0.3
        let isWarning = maxPeak >= -1.0

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("TRUE PEAK · 4× OVERSAMPLED")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.mutedInk)

                if isWarning {
                    Text(isCritical ? "OVER −0.3 dBTP" : "≥ −1.0 dBTP")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(.white)
                        .background(isCritical ? t.criticalRed : t.warningAmber, in: RoundedRectangle(cornerRadius: 2.5))
                }

                Spacer(minLength: 4)
                Text("dBTP")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
            }

            HStack(spacing: 12) {
                truePeakChannelRow(label: "L", valueDBTP: frame.truePeakLeftDBTP, theme: t, px: px)
                truePeakChannelRow(label: "R", valueDBTP: frame.truePeakRightDBTP, theme: t, px: px)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(t.cellSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(isWarning ? (isCritical ? t.criticalRed.opacity(0.65) : t.warningAmber.opacity(0.65)) : t.hairline, lineWidth: px)
        )
    }

    private func truePeakChannelRow(
        label: String,
        valueDBTP: Float,
        theme t: LoudnessTheme,
        px: CGFloat
    ) -> some View {
        let isCritical = valueDBTP >= -0.3
        let isWarning = valueDBTP >= -1.0
        let tint: Color = isCritical ? t.criticalRed : (isWarning ? t.warningAmber : t.ink)
        let barTint: Color = isCritical ? t.criticalRed : (isWarning ? t.warningAmber : (face == .nagraSilver ? Color(red: 0.81, green: 0.825, blue: 0.845) : t.shortTermCurve))

        return HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(t.mutedInk)
                .frame(width: 11, alignment: .leading)

            Canvas { context, size in
                let barRect = CGRect(x: 0, y: 2, width: size.width, height: 6)
                context.fill(Path(roundedRect: barRect, cornerRadius: 1.5), with: .color(t.trackOff))

                // Map -48...0 dBTP linearly across bar width
                let clamped = max(-48.0, min(0.0, Double(valueDBTP)))
                let frac = (clamped + 48.0) / 48.0
                if valueDBTP > -95.0 && frac > 0 {
                    context.fill(
                        Path(roundedRect: CGRect(x: 0, y: 2, width: size.width * CGFloat(frac), height: 6), cornerRadius: 1.5),
                        with: .color(barTint)
                    )
                }

                // Calibrated -1.0 dBTP broadcast ceiling hairline
                let ceilingX = size.width * CGFloat(47.0 / 48.0)
                context.fill(
                    Path(CGRect(x: (ceilingX * displayScale).rounded() / displayScale, y: 0, width: px, height: 10)),
                    with: .color(t.warningAmber.opacity(0.85))
                )
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            Text(verbatim: formatDBTP(valueDBTP))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(tint)
                .frame(width: 44, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: isWarning ? String(localized: "True peak \(label) \(formatDBTP(valueDBTP)) dBTP, warning") : String(localized: "True peak \(label) \(formatDBTP(valueDBTP)) dBTP")))
    }
}

/// The chart behind the history: plate, grid, scale and legend. Drawn once, not 30 times a second with the music.
private struct LoudnessPaper: View, Equatable {
    let t: BroadcastLoudnessPanel.LoudnessTheme
    let black: Bool
    let compact: Bool
    let px: CGFloat
    let displayScale: CGFloat

    static let minLUFS: Float = -48.0
    static let maxLUFS: Float = 0.0
    private static let gridLevels: [Float] = [0, -6, -14, -18, -23, -36, -48]

    static func plot(_ size: CGSize) -> CGRect {
        CGRect(x: 28, y: 8, width: max(12, size.width - 28 - 8), height: max(12, size.height - 8 - 16))
    }

    static func y(_ lufs: Float, in plot: CGRect) -> CGFloat {
        plot.maxY - CGFloat((max(minLUFS, min(maxLUFS, lufs)) - minLUFS) / (maxLUFS - minLUFS)) * plot.height
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 36, size.height > 28 else { return }
            let plot = Self.plot(size)

            let outerRect = CGRect(origin: .zero, size: size)
            let outerPath = Path(roundedRect: outerRect, cornerRadius: 4)
            context.fill(
                outerPath,
                with: .linearGradient(
                    Gradient(colors: [t.plateTop, t.plateBottom]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)
                )
            )

            // Horizontal LUFS grid hairlines & left numeric gutter
            let scaleFont = Font.system(size: 8.5, weight: .medium, design: .monospaced)
            for db in Self.gridLevels {
                let rawY = Self.y(db, in: plot)
                let y = (rawY * displayScale).rounded() / displayScale
                var hLine = Path()
                hLine.move(to: CGPoint(x: plot.minX, y: y))
                hLine.addLine(to: CGPoint(x: plot.maxX, y: y))
                let isZero = db == 0
                context.stroke(hLine, with: .color(isZero ? t.plateInk.opacity(0.28) : t.gridLine), lineWidth: px)

                // Avoid crowding -18 and -14 on compact heights
                if compact && (db == -18 || db == -36) { continue }
                let labelStr = db == 0 ? "0" : "\(Int(db))"
                context.draw(
                    Text(verbatim: labelStr).font(scaleFont).monospacedDigit().foregroundColor(t.plateMutedInk),
                    at: CGPoint(x: plot.minX - 4, y: y),
                    anchor: .trailing
                )
            }

            // Subtle vertical time divisions
            for div in 1..<4 {
                let rawX = plot.minX + plot.width * CGFloat(div) / 4.0
                let x = (rawX * displayScale).rounded() / displayScale
                var vLine = Path()
                vLine.move(to: CGPoint(x: x, y: plot.minY))
                vLine.addLine(to: CGPoint(x: x, y: plot.maxY))
                context.stroke(vLine, with: .color(t.gridLine.opacity(0.65)), lineWidth: px)
            }

            // Bottom axis legend: OLDER · M BARS / S LINE · NOW
            let axisFont = Font.system(size: 8.5, weight: .medium, design: .monospaced)
            context.draw(
                Text("OLDER").font(axisFont).foregroundColor(t.plateMutedInk),
                at: CGPoint(x: plot.minX, y: plot.maxY + 8),
                anchor: .leading
            )
            context.draw(
                Text("M BARS · S TRACE (LUFS)").font(axisFont).foregroundColor(t.plateMutedInk),
                at: CGPoint(x: plot.midX, y: plot.maxY + 8),
                anchor: .center
            )
            context.draw(
                Text("NOW").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).foregroundColor(t.plateInk),
                at: CGPoint(x: plot.maxX, y: plot.maxY + 8),
                anchor: .trailing
            )

            context.stroke(outerPath, with: .color(black ? Color(red: 0.082, green: 0.090, blue: 0.102) : t.hairline), lineWidth: px)
        }
    }
}
