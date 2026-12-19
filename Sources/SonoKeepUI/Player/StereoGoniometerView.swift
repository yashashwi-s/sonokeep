import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Stereo Goniometer & Phase Correlation Laboratory Panel

/// Calibrated 45° M/S stereo vectorscope with 4-frame persistence trail, phase correlation meter (-1..+1),
/// and L/R stereo balance indicator. 100% free in Standard finish; supports all Studio Meter Faces.
public struct StereoGoniometerPanel: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    public let frame: AudioTelemetryFrame
    public let face: StudioMeterFace
    public let compact: Bool

    @State private var trail: [[StereoVectorPoint]] = []

    public init(
        frame: AudioTelemetryFrame,
        face: StudioMeterFace = .standard,
        compact: Bool = false
    ) {
        self.frame = frame
        self.face = face
        self.compact = compact
    }

    private struct ScopeTheme {
        let enclosure: Color?
        let screen: Color
        let screenBottom: Color?
        let screenCenterGlow: Color?
        let ink: Color
        let mutedInk: Color
        let screenInk: Color
        let screenMutedInk: Color
        let graticule: Color
        let trace: Color
        let positive: Color
        let negative: Color
        let trackOff: Color
        let hairline: Color
        let subtleBeamHalo: Bool
    }

    private var theme: ScopeTheme {
        switch face {
        case .standard:
            return ScopeTheme(
                enclosure: nil,
                screen: palette.surface,
                screenBottom: nil,
                screenCenterGlow: nil,
                ink: palette.ink,
                mutedInk: palette.secondaryInk,
                screenInk: palette.ink,
                screenMutedInk: palette.secondaryInk,
                graticule: palette.hairline,
                trace: palette.playerAccent,
                positive: palette.playerAccent,
                negative: palette.criticalTextColor,
                trackOff: palette.hairline,
                hairline: palette.hairline,
                subtleBeamHalo: false
            )
        case .precisionIvory:
            return ScopeTheme(
                enclosure: Color(red: 0.96, green: 0.935, blue: 0.875),
                screen: Color(red: 0.975, green: 0.946, blue: 0.87),
                screenBottom: nil,
                screenCenterGlow: nil,
                ink: Color(red: 0.11, green: 0.12, blue: 0.105),
                mutedInk: Color(red: 0.34, green: 0.33, blue: 0.29),
                screenInk: Color(red: 0.11, green: 0.12, blue: 0.105),
                screenMutedInk: Color(red: 0.34, green: 0.33, blue: 0.29),
                graticule: Color(red: 0.11, green: 0.12, blue: 0.105).opacity(0.24),
                trace: Color(red: 0.12, green: 0.33, blue: 0.26),
                positive: Color(red: 0.15, green: 0.36, blue: 0.29),
                negative: Color(red: 0.57, green: 0.145, blue: 0.09),
                trackOff: Color(red: 0.85, green: 0.815, blue: 0.74),
                hairline: Color(red: 0.11, green: 0.12, blue: 0.105).opacity(0.22),
                subtleBeamHalo: false
            )
        case .anodizedSilver:
            return ScopeTheme(
                enclosure: Color(red: 0.885, green: 0.90, blue: 0.91),
                screen: Color(red: 0.835, green: 0.85, blue: 0.865),
                screenBottom: nil,
                screenCenterGlow: nil,
                ink: Color(red: 0.10, green: 0.115, blue: 0.13),
                mutedInk: Color(red: 0.30, green: 0.33, blue: 0.36),
                screenInk: Color(red: 0.10, green: 0.115, blue: 0.13),
                screenMutedInk: Color(red: 0.30, green: 0.33, blue: 0.36),
                graticule: Color(red: 0.10, green: 0.115, blue: 0.13).opacity(0.24),
                trace: Color(red: 0.11, green: 0.28, blue: 0.40),
                positive: Color(red: 0.14, green: 0.31, blue: 0.42),
                negative: Color(red: 0.57, green: 0.145, blue: 0.09),
                trackOff: Color(red: 0.74, green: 0.765, blue: 0.79),
                hairline: Color(red: 0.10, green: 0.115, blue: 0.13).opacity(0.22),
                subtleBeamHalo: false
            )
        case .blackLaboratory:
            return ScopeTheme(
                enclosure: Color(red: 0.08, green: 0.09, blue: 0.10),
                screen: Color(red: 0.055, green: 0.062, blue: 0.070),
                screenBottom: nil,
                screenCenterGlow: nil,
                ink: Color(red: 0.955, green: 0.94, blue: 0.90),
                mutedInk: Color(red: 0.67, green: 0.66, blue: 0.63),
                screenInk: Color(red: 0.955, green: 0.94, blue: 0.90),
                screenMutedInk: Color(red: 0.67, green: 0.66, blue: 0.63),
                graticule: Color(red: 0.955, green: 0.94, blue: 0.90).opacity(0.18),
                trace: Color(red: 0.57, green: 0.78, blue: 0.71),
                positive: Color(red: 0.57, green: 0.73, blue: 0.67),
                negative: Color(red: 1.0, green: 0.54, blue: 0.41),
                trackOff: Color(red: 0.16, green: 0.175, blue: 0.19),
                hairline: Color(red: 0.955, green: 0.94, blue: 0.90).opacity(0.18),
                subtleBeamHalo: false
            )
        case .sapphireGlass:
            return ScopeTheme(
                enclosure: Color(red: 0.035, green: 0.043, blue: 0.055),
                screen: Color(red: 0.039, green: 0.141, blue: 0.329),
                screenBottom: nil,
                screenCenterGlow: Color(red: 0.075, green: 0.267, blue: 0.549),
                ink: Color(red: 0.87, green: 0.96, blue: 1.0),
                mutedInk: Color(red: 0.58, green: 0.79, blue: 0.95),
                screenInk: Color(red: 0.87, green: 0.96, blue: 1.0),
                screenMutedInk: Color(red: 0.58, green: 0.79, blue: 0.95),
                graticule: Color(red: 0.64, green: 0.87, blue: 1.0).opacity(0.28),
                trace: Color(red: 0.42, green: 0.95, blue: 0.76),
                positive: Color(red: 0.34, green: 0.93, blue: 0.62),
                negative: Color(red: 1.0, green: 0.44, blue: 0.32),
                trackOff: Color(red: 0.075, green: 0.145, blue: 0.26),
                hairline: Color(red: 0.36, green: 0.64, blue: 0.92).opacity(0.45),
                subtleBeamHalo: true
            )
        case .phosphorScope:
            return ScopeTheme(
                enclosure: Color(red: 0.039, green: 0.059, blue: 0.051),
                screen: Color(red: 0.035, green: 0.075, blue: 0.063),
                screenBottom: nil,
                screenCenterGlow: Color(red: 0.055, green: 0.125, blue: 0.100),
                ink: Color(red: 0.72, green: 0.96, blue: 0.82),
                mutedInk: Color(red: 0.42, green: 0.74, blue: 0.58),
                screenInk: Color(red: 0.72, green: 0.96, blue: 0.82),
                screenMutedInk: Color(red: 0.42, green: 0.74, blue: 0.58),
                graticule: Color(red: 0.145, green: 0.33, blue: 0.26),
                trace: Color(red: 0.36, green: 0.90, blue: 0.63),
                positive: Color(red: 0.36, green: 0.90, blue: 0.63),
                negative: Color(red: 1.0, green: 0.73, blue: 0.26),
                trackOff: Color(red: 0.09, green: 0.19, blue: 0.155),
                hairline: Color(red: 0.16, green: 0.36, blue: 0.29),
                subtleBeamHalo: true
            )
        case .nagraSilver:
            // Matte black bezel (#15171A) with silver-white exterior ink + brushed silver dial (#D8D9DC -> #C6C8CC) with dark #121417 ink
            return ScopeTheme(
                enclosure: Color(red: 0.082, green: 0.090, blue: 0.102),
                screen: Color(red: 0.847, green: 0.851, blue: 0.863),
                screenBottom: Color(red: 0.776, green: 0.784, blue: 0.800),
                screenCenterGlow: nil,
                ink: Color(red: 0.91, green: 0.92, blue: 0.935),
                mutedInk: Color(red: 0.66, green: 0.68, blue: 0.71),
                screenInk: Color(red: 0.071, green: 0.078, blue: 0.090),
                screenMutedInk: Color(red: 0.24, green: 0.26, blue: 0.29),
                graticule: Color(red: 0.078, green: 0.086, blue: 0.094).opacity(0.28),
                trace: Color(red: 0.780, green: 0.220, blue: 0.157),
                positive: Color(red: 0.81, green: 0.825, blue: 0.845),
                negative: Color(red: 0.88, green: 0.28, blue: 0.21),
                trackOff: Color(red: 0.17, green: 0.18, blue: 0.20),
                hairline: Color(red: 0.91, green: 0.92, blue: 0.935).opacity(0.18),
                subtleBeamHalo: false
            )
        }
    }

    private var activeTrail: [[StereoVectorPoint]] {
        if !trail.isEmpty { return trail }
        return frame.goniometerPoints.isEmpty ? [] : [frame.goniometerPoints]
    }

    private var correlationText: String {
        let c = frame.phaseCorrelation
        if abs(c) < 0.005 { return " 0.00" }
        return String(format: "%+.2f", c)
    }

    private var balanceText: String {
        let b = frame.stereoBalance
        if abs(b) < 0.02 { return "C" }
        let pct = Int((abs(b) * 100).rounded())
        return b < 0 ? "L \(pct)%" : "R \(pct)%"
    }

    public var body: some View {
        let t = theme
        let px = 1.0 / max(1.0, displayScale)

        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Text("GONIOMETER · 45° M/S")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.ink)
                Spacer(minLength: 4)
                Text(face == .standard ? "VECTORSCOPE" : face.displayName.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
            }

            scopeCanvas(theme: t, px: px)
                .aspectRatio(1.0, contentMode: .fit)
                .frame(maxWidth: .infinity, minHeight: compact ? 148 : 210, maxHeight: compact ? 220 : 340)
                .accessibilityHidden(true)

            phaseCorrelationBar(theme: t, px: px)
            stereoBalanceBar(theme: t, px: px)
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
        .onChange(of: frame, initial: true) { _, next in
            updateTrail(with: next)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Stereo goniometer, phase correlation \(correlationText.trimmingCharacters(in: .whitespaces)), stereo balance \(balanceText)"))
    }

    private func updateTrail(with next: AudioTelemetryFrame) {
        guard next.isAvailable, !next.goniometerPoints.isEmpty else {
            if !trail.isEmpty { trail.removeAll() }
            return
        }
        if reduceMotion {
            trail = [next.goniometerPoints]
        } else {
            var updated = trail
            updated.append(next.goniometerPoints)
            if updated.count > 4 {
                updated.removeFirst(updated.count - 4)
            }
            trail = updated
        }
    }

    private func scopeCanvas(theme t: ScopeTheme, px: CGFloat) -> some View {
        let framesToRender = activeTrail
        return Canvas { context, size in
            guard size.width > 16, size.height > 16 else { return }
            let bounds = CGRect(origin: .zero, size: size)
            let panelPath = Path(roundedRect: bounds, cornerRadius: 5)

            if let glow = t.screenCenterGlow {
                context.fill(
                    panelPath,
                    with: .radialGradient(
                        Gradient(colors: [glow, t.screen]),
                        center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                        startRadius: 4,
                        endRadius: min(size.width, size.height) * 0.62
                    )
                )
            } else if let bottom = t.screenBottom {
                context.fill(
                    panelPath,
                    with: .linearGradient(
                        Gradient(colors: [t.screen, bottom]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: size.width, y: size.height)
                    )
                )
            } else {
                context.fill(panelPath, with: .color(t.screen))
            }

            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let margin: CGFloat = compact ? 18 : 24
            let radius = max(24, min(size.width, size.height) * 0.5 - margin)

            // Subtle phosphor-style reticle grid behind circular graticule
            if face == .phosphorScope {
                context.drawLayer { layer in
                    layer.clip(to: panelPath)
                    let step = radius * 0.25
                    for i in -4...4 {
                        let offset = CGFloat(i) * step
                        var vLine = Path()
                        vLine.move(to: CGPoint(x: center.x + offset, y: 0))
                        vLine.addLine(to: CGPoint(x: center.x + offset, y: size.height))
                        layer.stroke(vLine, with: .color(t.graticule.opacity(0.45)), lineWidth: px)

                        var hLine = Path()
                        hLine.move(to: CGPoint(x: 0, y: center.y + offset))
                        hLine.addLine(to: CGPoint(x: size.width, y: center.y + offset))
                        layer.stroke(hLine, with: .color(t.graticule.opacity(0.45)), lineWidth: px)
                    }
                }
            }

            // Outer 0 dB circle & inner -6 dB reference ring
            let outerCircle = Path(ellipseIn: CGRect(
                x: center.x - radius, y: center.y - radius,
                width: radius * 2, height: radius * 2
            ))
            context.stroke(outerCircle, with: .color(t.graticule), lineWidth: px * 1.2)

            let innerR = radius * 0.5
            let innerCircle = Path(ellipseIn: CGRect(
                x: center.x - innerR, y: center.y - innerR,
                width: innerR * 2, height: innerR * 2
            ))
            context.stroke(
                innerCircle,
                with: .color(t.graticule),
                style: StrokeStyle(lineWidth: px, dash: [3, 3])
            )

            // Calibrated M/S diamond inscribed inside 0 dB circle
            var diamond = Path()
            diamond.move(to: CGPoint(x: center.x, y: center.y - radius))
            diamond.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            diamond.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            diamond.addLine(to: CGPoint(x: center.x - radius, y: center.y))
            diamond.closeSubpath()
            context.stroke(diamond, with: .color(t.graticule.opacity(0.85)), lineWidth: px)

            // Vertical M (+0°) and horizontal S (±90°) axes
            var msAxes = Path()
            msAxes.move(to: CGPoint(x: center.x, y: center.y - radius))
            msAxes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            msAxes.move(to: CGPoint(x: center.x - radius, y: center.y))
            msAxes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            context.stroke(msAxes, with: .color(t.graticule), lineWidth: px)

            // 45° L (-45°) and R (+45°) axes
            let diag = radius * 0.70710678
            var lrAxes = Path()
            lrAxes.move(to: CGPoint(x: center.x - diag, y: center.y - diag))
            lrAxes.addLine(to: CGPoint(x: center.x + diag, y: center.y + diag))
            lrAxes.move(to: CGPoint(x: center.x + diag, y: center.y - diag))
            lrAxes.addLine(to: CGPoint(x: center.x - diag, y: center.y + diag))
            context.stroke(lrAxes, with: .color(t.graticule), lineWidth: px * 1.15)

            // Graticule labels: M, L, R, +S, -S, -6 dB, 0 dB
            let axisFont = Font.system(size: compact ? 8.5 : 9.5, weight: .semibold, design: .monospaced)
            let ringFont = Font.system(size: compact ? 7.5 : 8.5, weight: .regular, design: .monospaced)
            let labelOffset: CGFloat = compact ? 10 : 12

            context.draw(
                Text("M").font(axisFont).foregroundColor(t.screenMutedInk),
                at: CGPoint(x: center.x, y: center.y - radius - labelOffset)
            )
            context.draw(
                Text("L").font(axisFont).foregroundColor(t.screenInk),
                at: CGPoint(x: center.x - diag - labelOffset * 0.8, y: center.y - diag - labelOffset * 0.8)
            )
            context.draw(
                Text("R").font(axisFont).foregroundColor(t.screenInk),
                at: CGPoint(x: center.x + diag + labelOffset * 0.8, y: center.y - diag - labelOffset * 0.8)
            )
            context.draw(
                Text("+S").font(axisFont).foregroundColor(t.screenMutedInk),
                at: CGPoint(x: center.x + radius + labelOffset, y: center.y)
            )
            context.draw(
                Text("−S").font(axisFont).foregroundColor(t.screenMutedInk),
                at: CGPoint(x: center.x - radius - labelOffset, y: center.y)
            )
            if !compact {
                context.draw(
                    Text("−6 dB").font(ringFont).foregroundColor(t.screenMutedInk.opacity(0.85)),
                    at: CGPoint(x: center.x + 18, y: center.y - innerR + 7)
                )
                context.draw(
                    Text("0 dB").font(ringFont).foregroundColor(t.screenMutedInk.opacity(0.85)),
                    at: CGPoint(x: center.x + 16, y: center.y - radius + 7)
                )
            }

            // 4-frame persistence stereo Lissajous trace
            // StereoVectorPoint: x = (L - R)/√2, y = (L + R)/√2
            // Plotting (cx - x*r, cy - y*r) places L at -45° (top-left), R at +45° (top-right), M at +0° (top).
            let count = framesToRender.count
            let alphaCurve: [Double] = [0.18, 0.34, 0.58, 1.0]

            context.drawLayer { layer in
                layer.clip(to: panelPath)
                for (index, points) in framesToRender.enumerated() {
                    guard !points.isEmpty else { continue }
                    let isNewest = index == count - 1
                    let ageSlot = max(0, 4 - (count - index))
                    let alpha = isNewest ? 1.0 : alphaCurve[min(ageSlot, alphaCurve.count - 1)]

                    var tracePath = Path()
                    for (ptIndex, pt) in points.enumerated() {
                        let pxPos = center.x - CGFloat(pt.x) * radius
                        let pyPos = center.y - CGFloat(pt.y) * radius
                        let cgPt = CGPoint(x: pxPos, y: pyPos)
                        if ptIndex == 0 {
                            tracePath.move(to: cgPt)
                        } else {
                            tracePath.addLine(to: cgPt)
                        }
                    }

                    if t.subtleBeamHalo && isNewest {
                        layer.stroke(
                            tracePath,
                            with: .color(t.trace.opacity(0.22)),
                            style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
                        )
                    }

                    layer.stroke(
                        tracePath,
                        with: .color(t.trace.opacity(alpha)),
                        style: StrokeStyle(
                            lineWidth: isNewest ? 1.3 : 0.95,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )

                    if isNewest {
                        let dotRadius: CGFloat = 1.0
                        for pt in points {
                            let pxPos = center.x - CGFloat(pt.x) * radius
                            let pyPos = center.y - CGFloat(pt.y) * radius
                            let dot = Path(ellipseIn: CGRect(
                                x: pxPos - dotRadius,
                                y: pyPos - dotRadius,
                                width: dotRadius * 2,
                                height: dotRadius * 2
                            ))
                            layer.fill(dot, with: .color(t.trace.opacity(0.92)))
                        }
                    }
                }
            }

            // Crisp perimeter hairline
            context.stroke(panelPath, with: .color(t.hairline), lineWidth: px)
        }
    }

    private func phaseCorrelationBar(theme t: ScopeTheme, px: CGFloat) -> some View {
        let corr = Double(min(1, max(-1, frame.phaseCorrelation)))
        let fillColor = corr < 0 ? t.negative : t.positive
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("PHASE CORRELATION")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
                Spacer()
                Text(verbatim: correlationText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(corr < -0.15 ? t.negative : t.ink)
            }
            Canvas { context, size in
                let mid = size.width * 0.5
                let barRect = CGRect(x: 0, y: 2, width: size.width, height: 6)
                context.fill(Path(roundedRect: barRect, cornerRadius: 2), with: .color(t.trackOff))

                // Fill from 0 toward correlation value
                let pos = CGFloat((corr + 1.0) * 0.5) * size.width
                let fillX = min(mid, pos)
                let fillW = max(1, abs(pos - mid))
                context.fill(
                    Path(CGRect(x: fillX, y: 2, width: fillW, height: 6)),
                    with: .color(fillColor)
                )

                // Zero reference center hairline
                context.fill(
                    Path(CGRect(x: (mid * displayScale).rounded() / displayScale, y: 0, width: px, height: 10)),
                    with: .color(t.ink.opacity(0.65))
                )

                // Calibrated pointer needle
                let pointerX = min(max(1, pos), size.width - 2)
                context.fill(
                    Path(CGRect(x: pointerX - 1, y: 0, width: 2, height: 10)),
                    with: .color(t.ink)
                )
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            HStack {
                Text("−1").foregroundStyle(t.negative)
                Spacer()
                Text("0").foregroundStyle(t.mutedInk)
                Spacer()
                Text("+1").foregroundStyle(t.positive)
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .accessibilityHidden(true)
        }
    }

    private func stereoBalanceBar(theme t: ScopeTheme, px: CGFloat) -> some View {
        let bal = Double(min(1, max(-1, frame.stereoBalance)))
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("L / R BALANCE")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.mutedInk)
                Spacer()
                Text(verbatim: balanceText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(t.ink)
            }
            Canvas { context, size in
                let mid = size.width * 0.5
                let cy = size.height * 0.5
                context.fill(
                    Path(CGRect(x: 0, y: cy - px * 0.5, width: size.width, height: px)),
                    with: .color(t.trackOff)
                )
                // Center tick
                context.fill(
                    Path(CGRect(x: (mid * displayScale).rounded() / displayScale, y: 1, width: px, height: size.height - 2)),
                    with: .color(t.mutedInk)
                )
                let markerX = CGFloat((bal + 1.0) * 0.5) * size.width
                let clampedX = min(max(3, markerX), size.width - 3)
                context.fill(
                    Path(ellipseIn: CGRect(x: clampedX - 3, y: cy - 3, width: 6, height: 6)),
                    with: .color(t.trace)
                )
            }
            .frame(height: 10)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Rolling Waterfall Spectrogram Panel

/// Time-scrolling 48-band logarithmic waterfall spectrogram with calibrated frequency & dB legends.
/// `.analyticalMonochrome` is 100% free; paid Studio Pass palettes automatically fall back when unentitled.
public struct WaterfallSpectrogramPanel: View {
    @Environment(\.skPalette) private var skPalette
    @Environment(\.displayScale) private var displayScale

    public let history: SpectrogramHistoryBuffer
    public let palette: LiveSpectrogramPalette
    public let hasStudioPass: Bool
    public let compact: Bool

    public init(
        history: SpectrogramHistoryBuffer,
        palette: LiveSpectrogramPalette = .analyticalMonochrome,
        hasStudioPass: Bool = false,
        compact: Bool = false
    ) {
        self.history = history
        self.palette = palette
        self.hasStudioPass = hasStudioPass
        self.compact = compact
    }

    private var activePalette: LiveSpectrogramPalette {
        palette.resolved(hasStudioPass: hasStudioPass)
    }

    /// Logarithmic frequency axis ticks matching `AudioTelemetryTap`'s exact 48-band range (`28 Hz ... 20 kHz`).
    private static let frequencyMarkers: [(label: String, fraction: Double)] = [
        ("20 kHz", 1.0),
        ("5 kHz", log(5_000.0 / 28.0) / log(20_000.0 / 28.0)),
        ("1 kHz", log(1_000.0 / 28.0) / log(20_000.0 / 28.0)),
        ("100 Hz", log(100.0 / 28.0) / log(20_000.0 / 28.0)),
        ("28 Hz", 0.0)
    ]

    private static func buildLookupTable(for palette: LiveSpectrogramPalette) -> [Color] {
        let stops: [(pos: Double, r: Double, g: Double, b: Double)] = palette.stops.compactMap { stop in
            guard let rgb = StudioSRGB(hex: stop.hex) else { return nil }
            return (Double(stop.position), rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        }.sorted { $0.pos < $1.pos }

        guard !stops.isEmpty else {
            return (0..<256).map { i in Color(white: Double(i) / 255.0) }
        }

        return (0..<256).map { idx in
            let t = Double(idx) / 255.0
            if t <= stops[0].pos {
                let s = stops[0]
                return Color(red: s.r, green: s.g, blue: s.b)
            }
            if t >= stops[stops.count - 1].pos {
                let s = stops[stops.count - 1]
                return Color(red: s.r, green: s.g, blue: s.b)
            }
            for i in 0..<(stops.count - 1) {
                let a = stops[i]
                let b = stops[i + 1]
                if t >= a.pos && t <= b.pos {
                    let span = max(0.0001, b.pos - a.pos)
                    let f = (t - a.pos) / span
                    return Color(
                        red: a.r + (b.r - a.r) * f,
                        green: a.g + (b.g - a.g) * f,
                        blue: a.b + (b.b - a.b) * f
                    )
                }
            }
            let last = stops[stops.count - 1]
            return Color(red: last.r, green: last.g, blue: last.b)
        }
    }

    public var body: some View {
        let resolved = activePalette
        let lut = Self.buildLookupTable(for: resolved)
        let floorColor = lut.first ?? Color(red: 0.043, green: 0.043, blue: 0.047)
        let px = 1.0 / max(1.0, displayScale)
        let frames = history.orderedFrames

        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(spacing: 8) {
                Text("SPECTROGRAM · WATERFALL")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(skPalette.ink)
                Spacer(minLength: 4)
                Text(verbatim: resolved.displayName.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(skPalette.secondaryInk)
            }

            HStack(alignment: .top, spacing: 6) {
                // Left log-frequency gutter aligned to exact vertical log band positions
                Canvas { context, size in
                    let font = Font.system(size: compact ? 8.5 : 9.5, weight: .medium, design: .monospaced)
                    for marker in Self.frequencyMarkers {
                        let rawY = size.height * CGFloat(1.0 - marker.fraction)
                        let clampedY = min(max(6, rawY), size.height - 6)
                        let label = Text(verbatim: marker.label)
                            .font(font)
                            .foregroundColor(skPalette.secondaryInk)
                        context.draw(label, at: CGPoint(x: size.width - 2, y: clampedY), anchor: .trailing)
                    }
                }
                .frame(width: compact ? 38 : 44)
                .frame(minHeight: compact ? 116 : 168, maxHeight: compact ? 172 : 280)
                .accessibilityHidden(true)

                // Horizontal time-scrolling waterfall (oldest left -> newest right; 20 Hz bottom -> 20 kHz top)
                Canvas { context, size in
                    guard size.width > 8, size.height > 8 else { return }
                    let rect = CGRect(origin: .zero, size: size)
                    let clipPath = Path(roundedRect: rect, cornerRadius: 4)
                    context.fill(clipPath, with: .color(floorColor))

                    let maxCols = max(1, history.maxFrames)
                    let bands = max(1, history.bandCount)
                    let colWidth = size.width / CGFloat(maxCols)
                    let bandHeight = size.height / CGFloat(bands)
                    let startCol = max(0, maxCols - frames.count)

                    context.drawLayer { layer in
                        layer.clip(to: clipPath)

                        for (frameOffset, row) in frames.enumerated() {
                            let colIndex = startCol + frameOffset
                            let x0 = (CGFloat(colIndex) * colWidth).rounded(.down)
                            let x1 = (CGFloat(colIndex + 1) * colWidth).rounded(.up)
                            let w = max(1, x1 - x0)

                            let bandLimit = min(row.count, bands)
                            for b in 0..<bandLimit {
                                let magnitude = row[b]
                                guard magnitude > 0.004 else { continue }
                                let lutIdx = min(255, max(0, Int((magnitude * 255.0).rounded())))
                                let yBottom = size.height - CGFloat(b) * bandHeight
                                let yTop = size.height - CGFloat(b + 1) * bandHeight
                                let cell = CGRect(
                                    x: x0,
                                    y: yTop.rounded(.down),
                                    width: w,
                                    height: max(1, (yBottom - yTop).rounded(.up))
                                )
                                layer.fill(Path(cell), with: .color(lut[lutIdx]))
                            }
                        }

                        // Calibrated subtle reference rules at 100 Hz, 1 kHz, 5 kHz
                        for marker in Self.frequencyMarkers where marker.fraction > 0.05 && marker.fraction < 0.95 {
                            let y = ((size.height * CGFloat(1.0 - marker.fraction)) * displayScale).rounded() / displayScale
                            layer.fill(
                                Path(CGRect(x: 0, y: y, width: size.width, height: px)),
                                with: .color(Color.white.opacity(0.11))
                            )
                        }

                        // Subtle vertical time divisions
                        let strideCols = max(8, maxCols / 4)
                        var col = strideCols
                        while col < maxCols {
                            let x = ((CGFloat(col) * colWidth) * displayScale).rounded() / displayScale
                            layer.fill(
                                Path(CGRect(x: x, y: 0, width: px, height: size.height)),
                                with: .color(Color.white.opacity(0.08))
                            )
                            col += strideCols
                        }
                    }

                    context.stroke(clipPath, with: .color(skPalette.hairline), lineWidth: px)
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 116 : 168, maxHeight: compact ? 172 : 280)
                .accessibilityHidden(true)
            }

            // Bottom time direction & calibrated dBFS color-scale legend
            HStack(spacing: 10) {
                Text("OLDER")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(skPalette.secondaryInk)
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Text("−72")
                    LinearGradient(
                        stops: resolved.stops.compactMap { stop in
                            guard let rgb = StudioSRGB(hex: stop.hex) else { return nil }
                            return Gradient.Stop(color: rgb.color, location: CGFloat(stop.position))
                        },
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: compact ? 68 : 104, height: 6)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(skPalette.hairline, lineWidth: px)
                    )
                    Text("0 dBFS")
                }
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(skPalette.secondaryInk)
                Spacer(minLength: 4)
                Text("NOW")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(skPalette.ink)
            }
            .padding(.leading, compact ? 44 : 50)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Waterfall spectrogram, \(frames.count) frames, \(resolved.displayName) palette, 20 hertz to 20 kilohertz"))
    }
}
