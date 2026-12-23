import SwiftUI
import SonoKeepCore

// MARK: - Headphone Crossfeed Bode Magnitude Plot (100% Free — 20 Hz to 20 kHz)

/// Analytical 20 Hz – 20 kHz Bode magnitude response curve for BS2B headphone crossfeed
/// showing Direct (`L→L`, solid) and Crossfeed (`R→L`, dashed) paths plus cutoff frequency marker.
public struct MobileCrossfeedCurveView: View {
    public let cutoffHz: Double
    public let feedLevelDb: Double
    public let isEnabled: Bool
    public let sampleRate: Double

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var cachedPoints: [CrossfeedFrequencyPoint] = []

    private struct CurveKey: Equatable {
        let active: Bool
        let cutoffHz: Double
        let feedLevelDb: Double
        let sampleRate: Double
    }

    private static let minDB: Double = -24.0
    private static let maxDB: Double = 3.0
    private static let frequencyGridTicks: [Double] = [20, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000]
    private static let labeledFrequencies: [(Double, String)] = [
        (20, "20"),
        (100, "100"),
        (1_000, "1k"),
        (10_000, "10k"),
        (20_000, "20k")
    ]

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

    private var active: Bool {
        isEnabled && cutoffHz.isFinite && cutoffHz > 0 && feedLevelDb.isFinite
    }

    private var curveKey: CurveKey {
        CurveKey(
            active: active,
            cutoffHz: active ? cutoffHz : 0,
            feedLevelDb: active ? feedLevelDb : 0,
            sampleRate: sampleRate
        )
    }

    public var body: some View {
        let points = cachedPoints
        let pixel = 1.0 / max(1.0, scale)
        let isDark = scheme == .dark
        let cardBG = isDark ? Color(white: 0.10) : Color(white: 0.96)
        let plotBG = isDark ? Color(white: 0.06) : .white
        let primaryInk = isDark ? Color.white : Color(white: 0.10)
        let secondaryInk = isDark ? Color(white: 0.70) : Color(white: 0.38)
        let gridInk = isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        let directColor = Color.accentColor
        let crossColor = isDark ? Color(red: 0.95, green: 0.62, blue: 0.25) : Color(red: 0.78, green: 0.36, blue: 0.08)

        VStack(alignment: .leading, spacing: 8) {
            let readoutText = active ? String(format: "%.0f Hz · %.1f dB", cutoffHz, feedLevelDb) : String(localized: "Bypassed")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    legendItems(directColor: directColor, crossColor: crossColor)
                    Spacer(minLength: 4)
                    Text(readoutText)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(active ? primaryInk : secondaryInk)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    legendItems(directColor: directColor, crossColor: crossColor)
                    Text(readoutText)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(active ? primaryInk : secondaryInk)
                }
            }
            .font(.caption2.monospaced())
            .foregroundStyle(secondaryInk)

            ZStack {
                Canvas { ctx, size in
                    let plotRect = CGRect(
                        x: 28,
                        y: 8,
                        width: max(12, size.width - 36),
                        height: max(12, size.height - 24)
                    )
                    let bgPath = Path(roundedRect: plotRect, cornerRadius: 4)
                    ctx.fill(bgPath, with: .color(plotBG))

                    let logMin = log10(CrossfeedFrequencyCurve.minFrequencyHz)
                    let logMax = log10(CrossfeedFrequencyCurve.maxFrequencyHz)

                    func xForFreq(_ hz: Double) -> CGFloat {
                        let clamped = min(CrossfeedFrequencyCurve.maxFrequencyHz, max(CrossfeedFrequencyCurve.minFrequencyHz, hz))
                        let norm = (log10(clamped) - logMin) / (logMax - logMin)
                        return plotRect.minX + CGFloat(norm) * plotRect.width
                    }

                    func yForDB(_ db: Double) -> CGFloat {
                        let norm = (db - Self.minDB) / (Self.maxDB - Self.minDB)
                        return plotRect.maxY - CGFloat(norm) * plotRect.height
                    }

                    // Horizontal magnitude gridlines
                    for db in [0.0, -6.0, -12.0, -18.0, -24.0] {
                        let y = yForDB(db)
                        var hLine = Path()
                        hLine.move(to: CGPoint(x: plotRect.minX, y: y))
                        hLine.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                        ctx.stroke(
                            hLine,
                            with: .color(db == 0 ? gridInk.opacity(1.6) : gridInk),
                            lineWidth: pixel
                        )
                        let label = Text(verbatim: String(format: "%.0f", db))
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundColor(secondaryInk)
                        ctx.draw(label, at: CGPoint(x: plotRect.minX - 4, y: y), anchor: .trailing)
                    }

                    // Vertical log frequency gridlines
                    for hz in Self.frequencyGridTicks {
                        let x = xForFreq(hz)
                        var vLine = Path()
                        vLine.move(to: CGPoint(x: x, y: plotRect.minY))
                        vLine.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                        ctx.stroke(vLine, with: .color(gridInk), lineWidth: pixel)
                    }

                    for (hz, title) in Self.labeledFrequencies {
                        let x = xForFreq(hz)
                        let anchor: UnitPoint = hz <= 20 ? .leading : (hz >= 20_000 ? .trailing : .center)
                        let label = Text(verbatim: title)
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundColor(secondaryInk)
                        ctx.draw(label, at: CGPoint(x: x, y: plotRect.maxY + 8), anchor: anchor)
                    }

                    // Cutoff frequency hairline
                    if active {
                        let fcX = xForFreq(cutoffHz)
                        var cutoffLine = Path()
                        cutoffLine.move(to: CGPoint(x: fcX, y: plotRect.minY))
                        cutoffLine.addLine(to: CGPoint(x: fcX, y: plotRect.maxY))
                        ctx.stroke(
                            cutoffLine,
                            with: .color(crossColor.opacity(0.55)),
                            style: StrokeStyle(lineWidth: 1, dash: [2, 2])
                        )
                        let fcLabel = Text(verbatim: "fc \(Int(cutoffHz))Hz")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(crossColor)
                        ctx.draw(fcLabel, at: CGPoint(x: min(plotRect.maxX - 4, fcX + 4), y: plotRect.minY + 8), anchor: .leading)
                    }

                    // Curves
                    if !points.isEmpty {
                        var ipsiPath = Path()
                        var contraPath = Path()
                        var blendFill = Path()

                        for (idx, pt) in points.enumerated() {
                            let x = xForFreq(pt.frequencyHz)
                            let ipsiY = yForDB(pt.ipsilateralDB)
                            let contraY = yForDB(pt.contralateralDB)

                            if idx == 0 {
                                ipsiPath.move(to: CGPoint(x: x, y: ipsiY))
                                contraPath.move(to: CGPoint(x: x, y: contraY))
                                if active {
                                    blendFill.move(to: CGPoint(x: x, y: plotRect.maxY))
                                    blendFill.addLine(to: CGPoint(x: x, y: contraY))
                                }
                            } else {
                                ipsiPath.addLine(to: CGPoint(x: x, y: ipsiY))
                                contraPath.addLine(to: CGPoint(x: x, y: contraY))
                                if active {
                                    blendFill.addLine(to: CGPoint(x: x, y: contraY))
                                }
                            }
                        }

                        ctx.drawLayer { layer in
                            layer.clip(to: Path(plotRect))
                            if active, let last = points.last {
                                blendFill.addLine(to: CGPoint(x: xForFreq(last.frequencyHz), y: plotRect.maxY))
                                blendFill.closeSubpath()
                                layer.fill(blendFill, with: .color(crossColor.opacity(0.14)))
                                layer.stroke(
                                    contraPath,
                                    with: .color(crossColor),
                                    style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round, dash: [5, 3])
                                )
                            }

                            layer.stroke(
                                ipsiPath,
                                with: .color(active ? directColor : secondaryInk.opacity(0.45)),
                                style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }

                    ctx.stroke(bgPath, with: .color(gridInk.opacity(1.8)), lineWidth: pixel)
                }
                .frame(height: 124)
                .accessibilityHidden(true)

                if !active {
                    Text("Bypassed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
        }
        .padding(10)
        .background(cardBG, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(gridInk, lineWidth: pixel)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Crossfeed Frequency Response")
        .accessibilityValue(
            active
                ? String(localized: "Active, cutoff \(String(format: "%.0f", cutoffHz)) hertz, feed level \(String(format: "%.1f", feedLevelDb)) decibels")
                : String(localized: "Bypassed")
        )
        .onChange(of: curveKey, initial: true) { _, next in
            cachedPoints = CrossfeedFrequencyCurve.compute(
                cutoffHz: next.cutoffHz,
                feedLevelDb: next.feedLevelDb,
                pointCount: 64,
                sampleRate: next.sampleRate
            )
        }
    }

    private func legendItems(directColor: Color, crossColor: Color) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(directColor)
                    .frame(width: 14, height: 2)
                Text("Direct L→L").fixedSize()
            }
            HStack(spacing: 5) {
                Rectangle()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    .foregroundStyle(crossColor)
                    .frame(width: 14, height: 2)
                Text("Cross R→L").fixedSize()
            }
        }
    }
}
