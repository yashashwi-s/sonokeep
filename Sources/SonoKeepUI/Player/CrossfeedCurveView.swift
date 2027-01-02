import SwiftUI
import SonoKeepCore

// MARK: - Headphone Crossfeed Bode Magnitude Response Plot (100% Free)

/// Real-time analytical Bode magnitude plot (`20 Hz ... 20 kHz`, `-24 dB ... +6 dB`) visualizing
/// Bauer stereophonic-to-binaural (BS2B) headphone crossfeed ipsilateral (`L→L`) and contralateral
/// (`R→L`) acoustic head-shadow transfer functions. 100% free.
public struct CrossfeedCurveView: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    public let cutoffHz: Double
    public let feedLevelDb: Double
    public let isEnabled: Bool
    public let sampleRate: Double

    public init(
        cutoffHz: Double,
        feedLevelDb: Double,
        isEnabled: Bool,
        sampleRate: Double = CrossfeedFrequencyCurve.defaultSampleRate
    ) {
        self.cutoffHz = cutoffHz
        self.feedLevelDb = feedLevelDb
        self.isEnabled = isEnabled
        self.sampleRate = sampleRate
    }

    private var effectiveActive: Bool {
        isEnabled && cutoffHz.isFinite && cutoffHz > 0
    }

    private var displayFeedDb: Double {
        guard feedLevelDb.isFinite, feedLevelDb != 0 else { return 0.0 }
        return -abs(feedLevelDb)
    }

    private var cutoffLabel: String {
        guard cutoffHz.isFinite, cutoffHz > 0 else { return "—" }
        return "\(Int(clamped: cutoffHz.rounded())) Hz"
    }

    private var feedLabel: String {
        shownNumber("%.1f dB", displayFeedDb).replacingOccurrences(of: "-", with: "−")
    }

    public var body: some View {
        let directColor = effectiveActive ? palette.ink : palette.secondaryInk.opacity(0.55)
        let crossColor = effectiveActive ? palette.playerAccent : palette.secondaryInk.opacity(0.45)

        VStack(alignment: .leading, spacing: 6) {
            // Compact legend & acoustic parameters strip
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Rectangle()
                        .fill(directColor)
                        .frame(width: 12, height: 1.8)
                    Text("Direct L→L")
                        .foregroundStyle(effectiveActive ? palette.ink : palette.secondaryInk)
                }

                HStack(spacing: 5) {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: 3))
                        p.addLine(to: CGPoint(x: 14, y: 3))
                    }
                    .stroke(crossColor, style: StrokeStyle(lineWidth: 1.6, dash: [3.5, 2.5]))
                    .frame(width: 14, height: 6)
                    Text("Crossfeed R→L")
                        .foregroundStyle(effectiveActive ? palette.ink : palette.secondaryInk)
                }

                Spacer(minLength: 4)

                if effectiveActive {
                    Text(verbatim: String(localized: "Cutoff \(cutoffLabel) · Feed \(feedLabel)"))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text("Bypassed")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(palette.secondaryInk)
                        .background(palette.hairline.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                }
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .lineLimit(1)

            // Calibrated log-frequency Bode magnitude Canvas (isolated via Equatable)
            CrossfeedBodeCanvas(
                cutoffHz: cutoffHz,
                feedLevelDb: feedLevelDb,
                effectiveActive: effectiveActive,
                cutoffLabel: cutoffLabel,
                sampleRate: sampleRate,
                palette: palette,
                displayScale: displayScale,
                colorScheme: colorScheme,
                increaseContrast: contrast == .increased
            )
            .equatable()
            .frame(minHeight: 112, idealHeight: 132, maxHeight: 260)
            .opacity(effectiveActive ? 1.0 : 0.65)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Headphone crossfeed Bode frequency response")
        .accessibilityValue(
            effectiveActive
                ? "Active, cutoff \(cutoffLabel), feed level \(feedLabel)"
                : "Bypassed"
        )
    }
}

private struct CrossfeedBodeCanvas: View, Equatable {
    let cutoffHz: Double
    let feedLevelDb: Double
    let effectiveActive: Bool
    let cutoffLabel: String
    let sampleRate: Double
    let palette: SKTokens.Palette
    let displayScale: CGFloat
    let colorScheme: ColorScheme
    let increaseContrast: Bool

    private static let minFreq: Double = CrossfeedFrequencyCurve.minFrequencyHz
    private static let maxFreq: Double = CrossfeedFrequencyCurve.maxFrequencyHz
    private static let minDb: Double = -24.0
    private static let maxDb: Double = 6.0

    private static let freqTicks: [(freq: Double, label: String)] = [
        (20, "20"),
        (100, "100"),
        (500, "500"),
        (1_000, "1k"),
        (5_000, "5k"),
        (20_000, "20k")
    ]
    private static let dbTicks: [Double] = [6, 0, -6, -12, -18, -24]

    var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        let hairlineWidth = max(px, SKTokens.hairlineWidth(increaseContrast: increaseContrast))
        let points = CrossfeedFrequencyCurve.compute(
            cutoffHz: cutoffHz,
            feedLevelDb: feedLevelDb,
            pointCount: 64,
            sampleRate: sampleRate
        )
        let directColor = effectiveActive ? palette.ink : palette.secondaryInk.opacity(0.55)
        let crossColor = effectiveActive ? palette.playerAccent : palette.secondaryInk.opacity(0.45)

        Canvas { context, size in
            guard size.width > 40, size.height > 36 else { return }

            let insetLeft: CGFloat = 28
            let insetRight: CGFloat = 10
            let insetTop: CGFloat = 10
            let insetBottom: CGFloat = 18
            let plot = CGRect(
                x: insetLeft,
                y: insetTop,
                width: max(12, size.width - insetLeft - insetRight),
                height: max(12, size.height - insetTop - insetBottom)
            )

            let bgPath = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: SKTokens.controlRadius)
            context.fill(bgPath, with: .color(palette.surface))

            let logMin = log10(Self.minFreq)
            let logMax = log10(Self.maxFreq)
            let logSpan = logMax - logMin

            func xForFreq(_ hz: Double) -> CGFloat {
                let clamped = max(Self.minFreq, min(Self.maxFreq, hz))
                let t = (log10(clamped) - logMin) / logSpan
                return plot.minX + CGFloat(t) * plot.width
            }

            func yForDb(_ db: Double) -> CGFloat {
                let t = (db - Self.minDb) / (Self.maxDb - Self.minDb)
                return plot.maxY - CGFloat(t) * plot.height
            }

            let tickFont = Font.system(size: 8.5, weight: .medium, design: .monospaced)

            // Horizontal dB grid hairlines (+6 to -24 dB, emphasized 0 dB reference)
            for db in Self.dbTicks {
                let y = (yForDb(db) * displayScale).rounded() / displayScale
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                let isZero = abs(db) < 0.01
                context.stroke(
                    line,
                    with: .color(palette.ink.opacity(isZero ? 0.30 : 0.09)),
                    lineWidth: isZero ? max(0.85, px) : px
                )

                let label = db == 0 ? "0" : String(format: "%+.0f", db).replacingOccurrences(of: "-", with: "−")
                context.draw(
                    Text(verbatim: label).font(tickFont).monospacedDigit().foregroundColor(palette.secondaryInk),
                    at: CGPoint(x: insetLeft - 5, y: y),
                    anchor: .trailing
                )
            }

            // Vertical log-frequency grid hairlines
            for (freq, label) in Self.freqTicks {
                let x = (xForFreq(freq) * displayScale).rounded() / displayScale
                var line = Path()
                line.move(to: CGPoint(x: x, y: plot.minY))
                line.addLine(to: CGPoint(x: x, y: plot.maxY))
                context.stroke(line, with: .color(palette.ink.opacity(0.08)), lineWidth: px)

                let anchor: UnitPoint = freq == Self.minFreq ? .leading : (freq == Self.maxFreq ? .trailing : .center)
                context.draw(
                    Text(verbatim: label).font(tickFont).monospacedDigit().foregroundColor(palette.secondaryInk),
                    at: CGPoint(x: x, y: plot.maxY + 9),
                    anchor: anchor
                )
            }

            // Curves, blend zone, and vertical cutoff hairline
            context.drawLayer { layer in
                layer.clip(to: Path(plot))

                var directPath = Path()
                var crossPath = Path()
                var blendZone = Path()

                var directPts: [CGPoint] = []
                var crossPts: [CGPoint] = []
                directPts.reserveCapacity(points.count)
                crossPts.reserveCapacity(points.count)

                for pt in points {
                    let x = xForFreq(pt.frequencyHz)
                    let yDirect = yForDb(pt.ipsilateralDB)
                    let yCross = yForDb(pt.contralateralDB)
                    directPts.append(CGPoint(x: x, y: yDirect))
                    crossPts.append(CGPoint(x: x, y: yCross))
                }

                if !directPts.isEmpty {
                    directPath.move(to: directPts[0])
                    for pt in directPts.dropFirst() { directPath.addLine(to: pt) }
                }

                if !crossPts.isEmpty {
                    crossPath.move(to: crossPts[0])
                    for pt in crossPts.dropFirst() { crossPath.addLine(to: pt) }
                }

                // Subtle shaded interaural blend zone between Direct (L->L) and Crossfeed (R->L)
                if effectiveActive, cutoffHz > 0, !directPts.isEmpty, directPts.count == crossPts.count {
                    blendZone.move(to: directPts[0])
                    for pt in directPts.dropFirst() { blendZone.addLine(to: pt) }
                    for pt in crossPts.reversed() { blendZone.addLine(to: pt) }
                    blendZone.closeSubpath()
                    layer.fill(
                        blendZone,
                        with: .linearGradient(
                            Gradient(colors: [
                                palette.playerAccent.opacity(0.16),
                                palette.playerAccent.opacity(0.04)
                            ]),
                            startPoint: CGPoint(x: plot.minX, y: plot.midY),
                            endPoint: CGPoint(x: plot.maxX, y: plot.midY)
                        )
                    )
                }

                // Vertical cutoff hairline & numeric callout
                if cutoffHz >= Self.minFreq && cutoffHz <= Self.maxFreq {
                    let cutX = (xForFreq(cutoffHz) * displayScale).rounded() / displayScale
                    var cutLine = Path()
                    cutLine.move(to: CGPoint(x: cutX, y: plot.minY))
                    cutLine.addLine(to: CGPoint(x: cutX, y: plot.maxY))
                    layer.stroke(
                        cutLine,
                        with: .color(effectiveActive ? palette.playerAccent.opacity(0.60) : palette.secondaryInk.opacity(0.30)),
                        style: StrokeStyle(lineWidth: max(0.9, px), dash: [2.5, 2.5])
                    )

                    let badgeW: CGFloat = 46
                    let badgeH: CGFloat = 14
                    let badgeX = min(plot.maxX - badgeW - 3, max(plot.minX + 3, cutX + 4))
                    let badgeRect = CGRect(x: badgeX, y: plot.minY + 3, width: badgeW, height: badgeH)
                    layer.fill(
                        Path(roundedRect: badgeRect, cornerRadius: 2.5),
                        with: .color(effectiveActive ? palette.playerAccent.opacity(0.92) : palette.hairline)
                    )
                    layer.draw(
                        Text(verbatim: cutoffLabel)
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(effectiveActive ? (colorScheme == .dark ? Color(red: 0.07, green: 0.09, blue: 0.08) : .white) : palette.secondaryInk),
                        at: CGPoint(x: badgeRect.midX, y: badgeRect.midY)
                    )
                }

                // Crossfeed R->L dashed contralateral curve (only when cutoff is valid)
                if cutoffHz > 0 {
                    layer.stroke(
                        crossPath,
                        with: .color(crossColor),
                        style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round, dash: [5, 3])
                    )
                }

                // Direct L->L solid ipsilateral curve
                layer.stroke(
                    directPath,
                    with: .color(directColor),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
            }

            context.stroke(bgPath, with: .color(palette.hairline), lineWidth: hairlineWidth)
        }
    }
}
