import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Broadcast Loudness & True Peak Lab (100% Free — ITU-R BS.1770-4 / EBU R128)

/// Calibrated ITU-R BS.1770-4 / EBU R128 loudness panel with rolling Momentary/Short-Term history,
/// True Peak (`dBTP`) overload indicator, target reference selector, and integrated reset.
public struct MobileBroadcastLoudnessPanel: View {
    public let frame: AudioTelemetryFrame
    public let history: LoudnessHistoryBuffer
    @Binding public var target: LoudnessTargetReference
    public let face: StudioMeterFace
    public let onResetIntegrated: (() -> Void)?
    public let compact: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var valueMetricSize: CGFloat = 14

    private static let minHistoryLUFS: Double = -48.0
    private static let maxHistoryLUFS: Double = 0.0
    private static let truePeakWarningThresholdDBTP: Float = -1.0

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

    private var style: MobileMeterFaceStyle {
        MobileMeterFaceStyle(face, dark: scheme == .dark)
    }

    private var peakOverload: Bool {
        frame.truePeakLeftDBTP >= Self.truePeakWarningThresholdDBTP
            || frame.truePeakRightDBTP >= Self.truePeakWarningThresholdDBTP
    }

    private var maxTruePeakDBTP: Float {
        max(frame.truePeakLeftDBTP, frame.truePeakRightDBTP)
    }

    public var body: some View {
        let style = self.style
        let pixel = 1.0 / max(1.0, scale)

        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            headerRow(style: style)

            if !frame.isAvailable {
                Text(LocalizedStringKey(frame.unavailableReason ?? "Meters unavailable"))
                    .font(.caption)
                    .foregroundStyle(style.secondaryInk)
                    .frame(maxWidth: .infinity, minHeight: compact ? 88 : 140)
            } else {
                metricsGrid(style: style, pixel: pixel)

                historyCanvas(style: style, pixel: pixel)
                    .frame(height: compact ? 92 : 152)
                    .accessibilityHidden(true)

                if !compact {
                    truePeakBarStrip(style: style, pixel: pixel)
                }

                controlsRow(style: style, pixel: pixel)
            }
        }
        .padding(compact ? 10 : 12)
        .foregroundStyle(style.primaryInk)
        .background(style.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(style.border, lineWidth: pixel)
        )
        .accessibilityElement(children: .contain)
    }

    private func headerRow(style: MobileMeterFaceStyle) -> some View {
        HStack(spacing: 8) {
            Text("LOUDNESS · BS.1770-4")
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(style.secondaryInk)
            Spacer(minLength: 4)
            if peakOverload {
                Label(
                    shownNumber("TP %+.1f", maxTruePeakDBTP),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(style.frameDanger)
                .accessibilityLabel("True peak overload \(formatDBTP(maxTruePeakDBTP)) dBTP")
            } else {
                Text(target.displayName)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }
        }
    }

    private func metricsGrid(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        let twoColumn = typeSize >= .xLarge || compact
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 6),
            count: twoColumn ? 2 : 4
        )

        return VStack(spacing: compact ? 6 : 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                metricCell(
                    label: "M",
                    value: formatLUFS(frame.momentaryLUFS),
                    unit: "LUFS",
                    alert: frame.momentaryLUFS > target.targetLUFS + 3,
                    style: style,
                    pixel: pixel
                )
                metricCell(
                    label: "S",
                    value: formatLUFS(frame.shortTermLUFS),
                    unit: "LUFS",
                    alert: frame.shortTermLUFS > target.targetLUFS + 2,
                    style: style,
                    pixel: pixel
                )
                metricCell(
                    label: "I",
                    value: formatLUFS(frame.integratedLUFS),
                    unit: "LUFS",
                    alert: false,
                    style: style,
                    pixel: pixel
                )
                metricCell(
                    label: String(localized: "LRA"),
                    value: formatLRA(frame.loudnessRangeLU),
                    unit: "LU",
                    alert: false,
                    style: style,
                    pixel: pixel
                )
            }

            HStack(spacing: 10) {
                truePeakBadge(channel: "TP L", value: frame.truePeakLeftDBTP, style: style)
                truePeakBadge(channel: "TP R", value: frame.truePeakRightDBTP, style: style)
                Spacer(minLength: 4)
                if frame.integratedLUFS > -70 {
                    let delta = frame.integratedLUFS - target.targetLUFS
                    Text(shownNumber("Δ %+.1f LU", delta))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(abs(delta) <= 1.0 ? style.frameAccent : style.secondaryInk)
                }
            }
            // On a small iPhone the three values shrink together instead of jumping between one line and two.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loudness telemetry")
        .accessibilityValue(
            "Momentary \(formatLUFS(frame.momentaryLUFS)), Short-term \(formatLUFS(frame.shortTermLUFS)), Integrated \(formatLUFS(frame.integratedLUFS)) LUFS, Loudness range \(formatLRA(frame.loudnessRangeLU)) LU, True peak left \(formatDBTP(frame.truePeakLeftDBTP)), right \(formatDBTP(frame.truePeakRightDBTP)) dBTP"
        )
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func metricCell(
        label: String,
        value: String,
        unit: String,
        alert: Bool,
        style: MobileMeterFaceStyle,
        pixel: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(label)
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(style.secondaryInk)
                Spacer(minLength: 0)
                Text(unit)
                    .font(.caption2.weight(.medium).monospaced())
                    .foregroundStyle(style.secondaryInk)
            }
            Text(value)
                .font(.system(size: min(compact ? 20 : 24, max(compact ? 13 : 15, valueMetricSize)), weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(alert ? style.frameDanger : style.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, compact ? 4 : 6)
        .background(style.primaryInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(style.border.opacity(0.6), lineWidth: pixel)
        )
    }

    private func truePeakBadge(channel: String, value: Float, style: MobileMeterFaceStyle) -> some View {
        let over = value >= Self.truePeakWarningThresholdDBTP
        return HStack(spacing: 4) {
            Text(channel)
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(style.secondaryInk)
            Text(formatDBTP(value) + " dBTP")
                .font(.caption2.weight(over ? .bold : .semibold).monospacedDigit())
                .foregroundStyle(over ? style.frameDanger : style.primaryInk)
        }
    }

    private func historyCanvas(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        let samples = history.orderedSamples
        let maxFrames = max(1, history.maxFrames)
        let targetLUFS = Double(target.targetLUFS)

        return Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let dialRect = rect.insetBy(dx: 1, dy: 1)
            let dialPath = Path(roundedRect: dialRect, cornerRadius: 4)

            if let top = style.dialGradientTop, let bottom = style.dialGradientBottom {
                ctx.fill(
                    dialPath,
                    with: .linearGradient(
                        Gradient(colors: [top, bottom]),
                        startPoint: CGPoint(x: dialRect.midX, y: dialRect.minY),
                        endPoint: CGPoint(x: dialRect.midX, y: dialRect.maxY)
                    )
                )
            } else {
                ctx.fill(dialPath, with: .color(style.dialFill))
            }

            let leftInset: CGFloat = 30
            let rightInset: CGFloat = 6
            let topInset: CGFloat = 6
            let bottomInset: CGFloat = 6
            let plotRect = CGRect(
                x: dialRect.minX + leftInset,
                y: dialRect.minY + topInset,
                width: max(8, dialRect.width - leftInset - rightInset),
                height: max(8, dialRect.height - topInset - bottomInset)
            )

            func yForLUFS(_ lufs: Double) -> CGFloat {
                let clamped = min(Self.maxHistoryLUFS, max(Self.minHistoryLUFS, lufs))
                let norm = (clamped - Self.minHistoryLUFS) / (Self.maxHistoryLUFS - Self.minHistoryLUFS)
                return plotRect.maxY - CGFloat(norm) * plotRect.height
            }

            // Horizontal dB/LUFS gridlines & labels
            let gridLevels: [Double] = compact ? [-12, -24, -36] : [-6, -14, -23, -36]
            for level in gridLevels {
                let y = yForLUFS(level)
                var gridLine = Path()
                gridLine.move(to: CGPoint(x: plotRect.minX, y: y))
                gridLine.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                ctx.stroke(gridLine, with: .color(style.graticule), lineWidth: pixel)

                let label = Text(verbatim: String(format: "%.0f", level))
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundColor(style.dialInk)
                ctx.draw(label, at: CGPoint(x: plotRect.minX - 4, y: y), anchor: .trailing)
            }

            // Dashed target reference line
            let targetY = yForLUFS(targetLUFS)
            var targetLine = Path()
            targetLine.move(to: CGPoint(x: plotRect.minX, y: targetY))
            targetLine.addLine(to: CGPoint(x: plotRect.maxX, y: targetY))
            ctx.stroke(
                targetLine,
                with: .color(style.danger.opacity(0.85)),
                style: StrokeStyle(lineWidth: 1.1, dash: [4, 3])
            )

            // Momentary LUFS vertical bars + Short-Term LUFS polyline (oldest left, newest right)
            if !samples.isEmpty {
                let colWidth = plotRect.width / CGFloat(maxFrames)
                let startCol = maxFrames - samples.count
                var shortTermPath = Path()
                var started = false

                for (index, sample) in samples.enumerated() {
                    let colX = plotRect.minX + CGFloat(startCol + index) * colWidth
                    let mVal = Double(sample.momentaryLUFS)
                    if mVal > Self.minHistoryLUFS {
                        let mY = yForLUFS(mVal)
                        let barRect = CGRect(
                            x: colX + 0.5,
                            y: mY,
                            width: max(1.0, colWidth - 1.0),
                            height: max(1.0, plotRect.maxY - mY)
                        )
                        let overTarget = mVal > targetLUFS
                        let barColor = overTarget ? style.danger.opacity(0.35) : style.trace.opacity(0.28)
                        ctx.fill(Path(barRect), with: .color(barColor))
                    }

                    let sVal = Double(sample.shortTermLUFS)
                    let sY = yForLUFS(sVal)
                    let pt = CGPoint(x: colX + colWidth * 0.5, y: sY)
                    if !started {
                        shortTermPath.move(to: pt)
                        started = true
                    } else {
                        shortTermPath.addLine(to: pt)
                    }
                }

                if started {
                    ctx.stroke(
                        shortTermPath,
                        with: .color(style.trace),
                        style: StrokeStyle(lineWidth: compact ? 1.5 : 1.8, lineCap: .round, lineJoin: .round)
                    )
                }
            }

            ctx.stroke(dialPath, with: .color(style.border), lineWidth: pixel)
        }
    }

    private func truePeakBarStrip(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        VStack(spacing: 4) {
            truePeakChannelRow(label: String(localized: "L dBTP"), peak: frame.truePeakLeftDBTP, style: style, pixel: pixel)
            truePeakChannelRow(label: String(localized: "R dBTP"), peak: frame.truePeakRightDBTP, style: style, pixel: pixel)
        }
        .accessibilityHidden(true)
    }

    private func truePeakChannelRow(
        label: String,
        peak: Float,
        style: MobileMeterFaceStyle,
        pixel: CGFloat
    ) -> some View {
        let clamped = min(3.0, max(-60.0, Double(peak)))
        let norm = (clamped + 60.0) / 63.0
        let over = peak >= Self.truePeakWarningThresholdDBTP

        return HStack(spacing: 8) {
            Text(label)
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(style.secondaryInk)
                .frame(minWidth: 48, alignment: .leading)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let fillW = max(0, min(w, w * norm))
                let thresholdX = w * ((Double(Self.truePeakWarningThresholdDBTP) + 60.0) / 63.0)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(style.dialFill)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(over ? style.danger : style.accent)
                        .frame(width: fillW)
                    Rectangle()
                        .fill(style.danger.opacity(0.65))
                        .frame(width: max(1, pixel), height: geo.size.height)
                        .offset(x: thresholdX)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(style.border, lineWidth: pixel)
                }
            }
            .frame(height: 8)

            Text(formatDBTP(peak))
                .font(.caption2.weight(.semibold).monospaced())
                .monospacedDigit()
                .foregroundStyle(over ? style.frameDanger : style.primaryInk)
                .frame(minWidth: 46, alignment: .trailing)
        }
    }

    private func controlsRow(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Menu {
                Picker("Loudness Target", selection: $target) {
                    ForEach(LoudnessTargetReference.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "scope")
                        .font(.caption)
                    Text(target.displayName)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(style.primaryInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(style.border.opacity(0.6), lineWidth: pixel)
                )
                .contentShape(Rectangle())
            }
            .foregroundStyle(style.primaryInk)
            .accessibilityLabel("Loudness Target")
            .accessibilityValue(target.displayName)

            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 4)
            }

            if let onResetIntegrated {
                Button(action: onResetIntegrated) {
                    Label("Reset I", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(style.primaryInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(style.border.opacity(0.6), lineWidth: pixel)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(style.primaryInk)
                .accessibilityLabel("Reset Integrated Loudness")
                .accessibilityHint("Clears integrated LUFS, loudness range, and true peak history")
            }
        }
    }

    private func formatLUFS(_ value: Float) -> String {
        guard value.isFinite else { return "—" }
        return value <= -70 ? "≤-70" : shownNumber("%.1f", value)
    }

    private func formatLRA(_ value: Float) -> String {
        guard value.isFinite else { return "0.0" }
        return shownNumber("%.1f", max(0, value))
    }

    private func formatDBTP(_ value: Float) -> String {
        guard value.isFinite else { return "—" }
        return value <= -96 ? "≤-96" : shownNumber("%+.1f", value)
    }
}
