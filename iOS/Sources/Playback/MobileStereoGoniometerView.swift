import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Shared Face Palette for Analytical Instruments

struct MobileMeterFaceStyle: Equatable {
    let background: Color
    let dialFill: Color
    let dialGradientTop: Color?
    let dialGradientBottom: Color?
    let primaryInk: Color
    let secondaryInk: Color
    let dialInk: Color
    let dialPointerInk: Color
    let graticule: Color
    let trace: Color
    let accent: Color
    let danger: Color
    let border: Color

    init(_ face: StudioMeterFace, dark: Bool) {
        switch face {
        case .standard:
            let neg = dark
            background = neg ? Color(red: 0.08, green: 0.085, blue: 0.09) : Color(red: 0.97, green: 0.97, blue: 0.965)
            dialFill = neg ? Color(red: 0.05, green: 0.055, blue: 0.06) : .white
            dialGradientTop = nil
            dialGradientBottom = nil
            primaryInk = neg ? .white : Color(red: 0.09, green: 0.09, blue: 0.095)
            secondaryInk = neg ? Color(white: 0.72) : Color(white: 0.36)
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = neg ? Color.white.opacity(0.18) : Color.black.opacity(0.16)
            trace = neg ? (StudioSRGB(hex: "#6BD4A2")?.color ?? .green) : (StudioSRGB(hex: "#156A48")?.color ?? .green)
            accent = neg ? (StudioSRGB(hex: "#6BD4A2")?.color ?? .green) : (StudioSRGB(hex: "#156A48")?.color ?? .green)
            danger = StudioSRGB(hex: neg ? "#FF8968" : "#A62817")?.color ?? .red
            border = neg ? Color.white.opacity(0.24) : Color.black.opacity(0.22)

        case .precisionIvory:
            background = StudioSRGB(hex: "#F5F1E7")?.color ?? .white
            dialFill = StudioSRGB(hex: "#F8F3E6")?.color ?? .white
            dialGradientTop = nil
            dialGradientBottom = nil
            primaryInk = StudioSRGB(hex: "#1B1D19")?.color ?? .black
            secondaryInk = StudioSRGB(hex: "#4A4B44")?.color ?? .secondary
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = Color(red: 0.11, green: 0.12, blue: 0.10).opacity(0.18)
            trace = StudioSRGB(hex: "#1E5B45")?.color ?? .green
            accent = StudioSRGB(hex: "#1E5B45")?.color ?? .green
            danger = StudioSRGB(hex: "#912517")?.color ?? .red
            border = Color(red: 0.11, green: 0.12, blue: 0.10).opacity(0.26)

        case .blackLaboratory:
            background = StudioSRGB(hex: "#141617")?.color ?? .black
            dialFill = StudioSRGB(hex: "#0D0F10")?.color ?? .black
            dialGradientTop = nil
            dialGradientBottom = nil
            primaryInk = StudioSRGB(hex: "#F2EFE8")?.color ?? .white
            secondaryInk = StudioSRGB(hex: "#A8ACA8")?.color ?? .gray
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = Color.white.opacity(0.16)
            trace = StudioSRGB(hex: "#84C5A8")?.color ?? .green
            accent = StudioSRGB(hex: "#84C5A8")?.color ?? .green
            danger = StudioSRGB(hex: "#FF8968")?.color ?? .red
            border = Color.white.opacity(0.22)

        case .anodizedSilver:
            background = StudioSRGB(hex: "#D7D7D2")?.color ?? .gray
            dialFill = StudioSRGB(hex: "#E5E6E1")?.color ?? .white
            dialGradientTop = nil
            dialGradientBottom = nil
            primaryInk = StudioSRGB(hex: "#171A1E")?.color ?? .black
            secondaryInk = StudioSRGB(hex: "#3E434A")?.color ?? .secondary
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = Color(red: 0.10, green: 0.12, blue: 0.14).opacity(0.18)
            trace = StudioSRGB(hex: "#1D4D6B")?.color ?? .blue
            accent = StudioSRGB(hex: "#1D4D6B")?.color ?? .blue
            danger = StudioSRGB(hex: "#992616")?.color ?? .red
            border = Color(red: 0.10, green: 0.12, blue: 0.14).opacity(0.28)

        case .sapphireGlass:
            // McIntosh-inspired black glass bezel with deep sapphire backlit dial, cyan ticks,
            // emerald numerals, and amber-red overload indicator.
            background = StudioSRGB(hex: "#090B0E")?.color ?? .black
            dialFill = StudioSRGB(hex: "#0C2B63")?.color ?? .blue
            dialGradientTop = StudioSRGB(hex: "#0A2454")?.color
            dialGradientBottom = StudioSRGB(hex: "#13448C")?.color
            primaryInk = StudioSRGB(hex: "#4CE89C")?.color ?? .green
            secondaryInk = StudioSRGB(hex: "#CBE7FF")?.color ?? .cyan
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = Color(red: 0.80, green: 0.91, blue: 1.0).opacity(0.26)
            trace = StudioSRGB(hex: "#7CE8FF")?.color ?? .cyan
            accent = StudioSRGB(hex: "#4CE89C")?.color ?? .green
            danger = StudioSRGB(hex: "#FF7052")?.color ?? .red
            border = Color(red: 0.56, green: 0.78, blue: 1.0).opacity(0.35)

        case .phosphorScope:
            // Laboratory CRT dark bezel, subtle etched graticule, glowing P31 #5CE6A0 phosphor trace.
            background = StudioSRGB(hex: "#0A0F0D")?.color ?? .black
            dialFill = StudioSRGB(hex: "#070C0A")?.color ?? .black
            dialGradientTop = nil
            dialGradientBottom = nil
            primaryInk = StudioSRGB(hex: "#5CE6A0")?.color ?? .green
            secondaryInk = StudioSRGB(hex: "#9AF2C4")?.color ?? .green
            dialInk = secondaryInk
            dialPointerInk = primaryInk
            graticule = StudioSRGB(hex: "#1B3D31")?.color ?? .green.opacity(0.25)
            trace = StudioSRGB(hex: "#5CE6A0")?.color ?? .green
            accent = StudioSRGB(hex: "#5CE6A0")?.color ?? .green
            danger = StudioSRGB(hex: "#FFB347")?.color ?? .orange
            border = Color(red: 0.36, green: 0.90, blue: 0.63).opacity(0.34)

        case .nagraSilver:
            // Swiss brushed silver anodized dial (#D8D9DC -> #C6C8CC), matte black precision
            // bezel (#15171A), crisp #141618 hairline ticks & numerals, fine vermilion #C73828 overload.
            background = StudioSRGB(hex: "#15171A")?.color ?? .black
            dialFill = StudioSRGB(hex: "#CFD1D5")?.color ?? .gray
            dialGradientTop = StudioSRGB(hex: "#D8D9DC")?.color
            dialGradientBottom = StudioSRGB(hex: "#C6C8CC")?.color
            primaryInk = StudioSRGB(hex: "#F4F5F7")?.color ?? .white
            secondaryInk = StudioSRGB(hex: "#B8BCC2")?.color ?? .gray
            dialInk = StudioSRGB(hex: "#141618")?.color ?? .black
            dialPointerInk = StudioSRGB(hex: "#141618")?.color ?? .black
            graticule = Color(red: 0.08, green: 0.09, blue: 0.10).opacity(0.28)
            trace = StudioSRGB(hex: "#141618")?.color ?? .black
            accent = StudioSRGB(hex: "#141618")?.color ?? .black
            danger = StudioSRGB(hex: "#C73828")?.color ?? .red
            border = Color.white.opacity(0.22)
        }
    }
}

// MARK: - Stereo Goniometer & Phase Correlation Panel (100% Free)

public struct MobileStereoGoniometerPanel: View {
    public let frame: AudioTelemetryFrame
    public let face: StudioMeterFace
    public let compact: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var persistenceTrail: [[StereoVectorPoint]] = []

    private static let maxTrailFrames = 4

    public init(
        frame: AudioTelemetryFrame,
        face: StudioMeterFace = .standard,
        compact: Bool = false
    ) {
        self.frame = frame
        self.face = face
        self.compact = compact
    }

    private var style: MobileMeterFaceStyle {
        MobileMeterFaceStyle(face, dark: scheme == .dark)
    }

    private var correlationText: String {
        String(format: "%+.2f", frame.phaseCorrelation)
    }

    private var balanceText: String {
        let b = frame.stereoBalance
        if abs(b) < 0.03 { return "Center" }
        return String(format: "%@ %.0f%%", b < 0 ? "L" : "R", abs(b) * 100)
    }

    private var activeTrail: [[StereoVectorPoint]] {
        if reduceMotion || persistenceTrail.isEmpty {
            return frame.goniometerPoints.isEmpty ? [] : [frame.goniometerPoints]
        }
        return persistenceTrail
    }

    public var body: some View {
        let style = self.style
        let pixel = 1.0 / max(1.0, scale)

        VStack(spacing: compact ? 8 : 12) {
            HStack(spacing: 8) {
                Text("STEREO GONIOMETER")
                    .font(.caption2.weight(.semibold).monospaced())
                    .foregroundStyle(style.secondaryInk)
                Spacer(minLength: 4)
                Text(balanceText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(style.secondaryInk)
            }

            if !frame.isAvailable {
                Text(LocalizedStringKey(frame.unavailableReason ?? "Meters unavailable"))
                    .font(.caption)
                    .foregroundStyle(style.secondaryInk)
                    .frame(maxWidth: .infinity, minHeight: compact ? 96 : 160)
            } else {
                goniometerCanvas(style: style, pixel: pixel)
                    .frame(height: compact ? 136 : 212)
                    .accessibilityHidden(true)

                phaseCorrelationBar(style: style, pixel: pixel)
            }
        }
        .padding(compact ? 10 : 12)
        .foregroundStyle(style.primaryInk)
        .background(style.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(style.border, lineWidth: pixel)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stereo Goniometer and Phase Correlation")
        .accessibilityValue(
            frame.isAvailable
                ? "Phase correlation \(correlationText), balance \(balanceText)"
                : (frame.unavailableReason ?? "Unavailable")
        )
        .accessibilityAddTraits(.updatesFrequently)
        .onChange(of: frame) { _, next in
            guard next.isAvailable else {
                persistenceTrail.removeAll(keepingCapacity: true)
                return
            }
            if reduceMotion {
                persistenceTrail = next.goniometerPoints.isEmpty ? [] : [next.goniometerPoints]
                return
            }
            if !next.goniometerPoints.isEmpty {
                persistenceTrail.append(next.goniometerPoints)
                if persistenceTrail.count > Self.maxTrailFrames {
                    persistenceTrail.removeFirst(persistenceTrail.count - Self.maxTrailFrames)
                }
            } else if !persistenceTrail.isEmpty {
                persistenceTrail.removeFirst()
            }
        }
    }

    private func goniometerCanvas(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        let frames = activeTrail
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
            ctx.stroke(dialPath, with: .color(style.border), lineWidth: pixel)

            let pad: CGFloat = compact ? 16 : 22
            let radius = max(12, min(size.width, size.height) * 0.5 - pad)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

            // Reference rings: 0 dB outer and -6 dB inner
            for factor in [1.0, 0.5] {
                let r = radius * factor
                let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
                ctx.stroke(ring, with: .color(style.graticule), lineWidth: pixel)
            }

            // 45° rotated M/S diamond and axes: M (vertical), S (horizontal), L (-45°), R (+45°)
            var axes = Path()
            axes.move(to: CGPoint(x: center.x, y: center.y - radius))
            axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            axes.move(to: CGPoint(x: center.x - radius, y: center.y))
            axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            let diag = radius * 0.70710678
            axes.move(to: CGPoint(x: center.x - diag, y: center.y - diag))
            axes.addLine(to: CGPoint(x: center.x + diag, y: center.y + diag))
            axes.move(to: CGPoint(x: center.x + diag, y: center.y - diag))
            axes.addLine(to: CGPoint(x: center.x - diag, y: center.y + diag))
            ctx.stroke(axes, with: .color(style.graticule), lineWidth: pixel)

            // Axis labels (M, S, L, R)
            let labelOffset = radius + (compact ? 9 : 11)
            let diagLabel = diag + (compact ? 8 : 10)
            let labels: [(String, CGPoint)] = [
                ("M", CGPoint(x: center.x, y: center.y - labelOffset)),
                ("S", CGPoint(x: center.x + labelOffset, y: center.y)),
                ("L", CGPoint(x: center.x - diagLabel, y: center.y - diagLabel)),
                ("R", CGPoint(x: center.x + diagLabel, y: center.y - diagLabel))
            ]
            for (title, pos) in labels {
                let text = Text(verbatim: title)
                    .font(.system(size: compact ? 9 : 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(style.dialInk)
                ctx.draw(text, at: pos)
            }

            // Goniometer trace (oldest -> newest alpha ramp)
            let total = frames.count
            for (frameIdx, pts) in frames.enumerated() where !pts.isEmpty {
                let ageFraction = total <= 1 ? 1.0 : Double(frameIdx + 1) / Double(total)
                let alpha = 0.20 + 0.80 * ageFraction * ageFraction
                var tracePath = Path()
                for (i, pt) in pts.enumerated() {
                    // Core StereoVectorPoint defines x = (L - R)/√2, so left-only input has x > 0 and plots toward L (-X).
                    let cg = CGPoint(
                        x: center.x - CGFloat(pt.x) * radius,
                        y: center.y - CGFloat(pt.y) * radius
                    )
                    if i == 0 {
                        tracePath.move(to: cg)
                    } else {
                        tracePath.addLine(to: cg)
                    }
                }
                ctx.stroke(
                    tracePath,
                    with: .color(style.trace.opacity(alpha)),
                    style: StrokeStyle(
                        lineWidth: frameIdx == total - 1 ? (compact ? 1.2 : 1.5) : 0.9,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
        }
    }

    private func phaseCorrelationBar(style: MobileMeterFaceStyle, pixel: CGFloat) -> some View {
        let corr = min(1, max(-1, Double(frame.phaseCorrelation)))
        let corrColor = corr < -0.15 ? style.danger : style.accent
        let bal = min(1, max(-1, Double(frame.stereoBalance)))

        return VStack(spacing: 4) {
            HStack {
                Text("PHASE CORR")
                    .font(.caption2.weight(.semibold).monospaced())
                    .foregroundStyle(style.secondaryInk)
                Spacer(minLength: 4)
                Text(correlationText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(corr < -0.15 ? style.danger : style.primaryInk)
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = geo.size.height
                let mid = w * 0.5
                let norm = (corr + 1) * 0.5
                let markerX = min(w - 2, max(2, w * norm))

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(style.dialFill)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(style.border, lineWidth: pixel)

                    // Zero center tick
                    Rectangle()
                        .fill(style.graticule)
                        .frame(width: pixel, height: h)
                        .offset(x: mid)

                    // Fill from 0 toward current correlation
                    let fillStart = min(mid, markerX)
                    let fillWidth = max(2, abs(markerX - mid))
                    Rectangle()
                        .fill(corrColor.opacity(0.65))
                        .frame(width: fillWidth, height: max(2, h - 4))
                        .offset(x: fillStart)

                    // Sharp pointer
                    Rectangle()
                        .fill(style.dialPointerInk)
                        .frame(width: 2, height: h)
                        .offset(x: markerX - 1)
                }
            }
            .frame(height: 12)

            HStack {
                Text("-1")
                Spacer()
                Text("0")
                Spacer()
                Text("+1")
            }
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(style.secondaryInk)

            // Stereo balance strip
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let x = min(w - 3, max(3, w * ((bal + 1) * 0.5)))
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(style.graticule)
                        .frame(height: 2)
                    Rectangle()
                        .fill(style.secondaryInk)
                        .frame(width: 1, height: 6)
                        .offset(x: w * 0.5)
                    Circle()
                        .fill(style.accent)
                        .frame(width: 6, height: 6)
                        .offset(x: x - 3)
                }
                .frame(height: 8)
            }
            .frame(height: 8)
        }
    }
}

// MARK: - Rolling Waterfall Spectrogram Panel (48 Log Bands · 20 Hz – 20 kHz)

public struct MobileWaterfallSpectrogramPanel: View {
    public let history: SpectrogramHistoryBuffer
    public let palette: LiveSpectrogramPalette
    public let hasStudioPass: Bool
    public let compact: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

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

    private var lut: [Color] {
        Self.colorLUT(for: activePalette)
    }

    public var body: some View {
        let resolved = activePalette
        let colors = lut
        let frames = history.orderedFrames
        let maxFrames = history.maxFrames
        let bandCount = history.bandCount
        let isDark = scheme == .dark || resolved != .analyticalMonochrome
        let bg = isDark
            ? (StudioSRGB(hex: "#090B0E")?.color ?? .black)
            : (StudioSRGB(hex: "#141618")?.color ?? .black)
        let ink = StudioSRGB(hex: "#F0EFEA")?.color ?? .white
        let secondaryInk = Color(white: 0.72)
        let pixel = 1.0 / max(1.0, scale)

        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(spacing: 8) {
                Text("WATERFALL SPECTROGRAM · 48 BANDS")
                    .font(.caption2.weight(.semibold).monospaced())
                    .foregroundStyle(ink)
                Spacer(minLength: 4)
                Text(resolved.displayName)
                    .font(.caption2.monospaced())
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                // Logarithmic frequency axis labels aligned to AudioTelemetryTap's exact 28 Hz ... 20 kHz 48-band scale
                GeometryReader { axisGeo in
                    let markers: [(String, Double)] = compact
                        ? [
                            ("20k", 1.0),
                            ("1k", log(1_000.0 / 28.0) / log(20_000.0 / 28.0)),
                            ("28 Hz", 0.0)
                        ]
                        : [
                            ("20k", 1.0),
                            ("5k", log(5_000.0 / 28.0) / log(20_000.0 / 28.0)),
                            ("1k", log(1_000.0 / 28.0) / log(20_000.0 / 28.0)),
                            ("100", log(100.0 / 28.0) / log(20_000.0 / 28.0)),
                            ("28 Hz", 0.0)
                        ]
                    let usableH = max(1, axisGeo.size.height - 10)
                    ZStack(alignment: .topTrailing) {
                        ForEach(markers, id: \.0) { label, frac in
                            let y = 5 + CGFloat(1.0 - frac) * usableH
                            Text(verbatim: label)
                                .position(x: axisGeo.size.width / 2, y: y)
                        }
                    }
                }
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(secondaryInk)
                .frame(width: 34)

                Canvas { ctx, size in
                    let plotRect = CGRect(origin: .zero, size: size)
                    ctx.fill(Path(plotRect), with: .color(colors[0]))

                    let frameCount = frames.count
                    if frameCount > 0 && bandCount > 0 {
                        let cols = max(1, maxFrames)
                        let cellW = size.width / CGFloat(cols)
                        let cellH = size.height / CGFloat(bandCount)
                        let startCol = cols - frameCount

                        for (rowIndex, bands) in frames.enumerated() {
                            let x = CGFloat(startCol + rowIndex) * cellW
                            let limit = min(bandCount, bands.count)
                            for band in 0..<limit {
                                let mag = bands[band]
                                guard mag > 0.01 else { continue }
                                let idx = min(255, max(0, Int((mag * 255).rounded())))
                                let y = size.height - CGFloat(band + 1) * cellH
                                let cell = CGRect(x: x, y: y, width: cellW + 0.3, height: cellH + 0.3)
                                ctx.fill(Path(cell), with: .color(colors[idx]))
                            }
                        }
                    }

                    // Subtle frequency reference hairlines
                    for frac in [0.25, 0.5, 0.75] {
                        let y = size.height * CGFloat(frac)
                        ctx.fill(
                            Path(CGRect(x: 0, y: y, width: size.width, height: pixel)),
                            with: .color(Color.white.opacity(0.10))
                        )
                    }
                    ctx.stroke(Path(plotRect), with: .color(Color.white.opacity(0.20)), lineWidth: pixel)
                }
                .frame(height: compact ? 116 : 188)
                .accessibilityHidden(true)
            }

            HStack(spacing: 8) {
                Text("-72 dBFS")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(secondaryInk)
                LinearGradient(
                    colors: resolved.stops.compactMap { StudioSRGB(hex: $0.hex)?.color },
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 6)
                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                Text("0 dBFS")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(secondaryInk)
            }
        }
        .padding(compact ? 10 : 12)
        .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: pixel)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waterfall Spectrogram")
        .accessibilityValue("\(resolved.displayName), 20 hertz to 20 kilohertz, \(history.count) frames")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private static func colorLUT(for palette: LiveSpectrogramPalette) -> [Color] {
        let stops = palette.stops.compactMap { stop -> (Float, Double, Double, Double)? in
            guard let rgb = StudioSRGB(hex: stop.hex) else { return nil }
            return (stop.position, Double(rgb.r) / 255.0, Double(rgb.g) / 255.0, Double(rgb.b) / 255.0)
        }
        guard !stops.isEmpty else {
            return Array(repeating: Color.black, count: 256)
        }
        return (0..<256).map { i in
            let t = Float(i) / 255.0
            if t <= stops[0].0 {
                return Color(red: stops[0].1, green: stops[0].2, blue: stops[0].3)
            }
            for idx in 1..<stops.count {
                let prev = stops[idx - 1]
                let curr = stops[idx]
                if t <= curr.0 {
                    let span = max(0.0001, curr.0 - prev.0)
                    let f = Double((t - prev.0) / span)
                    return Color(
                        red: prev.1 + (curr.1 - prev.1) * f,
                        green: prev.2 + (curr.2 - prev.2) * f,
                        blue: prev.3 + (curr.3 - prev.3) * f
                    )
                }
            }
            let last = stops[stops.count - 1]
            return Color(red: last.1, green: last.2, blue: last.3)
        }
    }
}

// MARK: - Free Inline Analytical Lab (Now Playing iPhone & iPad)

public enum MobileInlineInstrumentMode: String, CaseIterable, Identifiable {
    case spectrum
    case goniometer
    case waterfall
    case loudness

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spectrum: return "Spectrum"
        case .goniometer: return "Goniometer"
        case .waterfall: return "Waterfall"
        case .loudness: return "Loudness"
        }
    }
}

struct MobileInlineAnalyticalLab: View {
    @ObservedObject var controller: MobilePlaybackController
    let face: StudioMeterFace
    let palette: LiveSpectrogramPalette
    let hasStudioPass: Bool
    var onOpenReferenceLab: (() -> Void)? = nil

    @AppStorage("mobile.meters.instrumentMode.v1") private var modeRaw: String = MobileInlineInstrumentMode.spectrum.rawValue
    @AppStorage("mobile.loudness.target.v1") private var loudnessTargetRaw: String = LoudnessTargetReference.replayGain18.rawValue
    @State private var history = SpectrogramHistoryBuffer()
    @State private var loudnessHistory = LoudnessHistoryBuffer()
    @Environment(\.mobileThemePalette) private var themePalette

    private var mode: Binding<MobileInlineInstrumentMode> {
        Binding(
            get: { MobileInlineInstrumentMode(rawValue: modeRaw) ?? .spectrum },
            set: { modeRaw = $0.rawValue }
        )
    }

    private var loudnessTarget: Binding<LoudnessTargetReference> {
        Binding(
            get: { LoudnessTargetReference(rawValue: loudnessTargetRaw) ?? .replayGain18 },
            set: { loudnessTargetRaw = $0.rawValue }
        )
    }

    var body: some View {
        let activeMode = mode.wrappedValue
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("Instrument", selection: mode) {
                    ForEach(MobileInlineInstrumentMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 36)

                if let onOpenReferenceLab {
                    Button(action: onOpenReferenceLab) {
                        Image(systemName: "gauge.with.needle")
                            .font(.subheadline)
                            .foregroundStyle(themePalette.secondaryInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Reference Instruments")
                }
            }

            if activeMode == .spectrum {
                MobileSpectrum(levels: true)
            } else {
                MobileTelemetryDisplay(controller: controller) { frame in
                    Group {
                        switch activeMode {
                        case .spectrum:
                            EmptyView()
                        case .goniometer:
                            MobileStereoGoniometerPanel(frame: frame, face: face, compact: true)
                        case .waterfall:
                            MobileWaterfallSpectrogramPanel(
                                history: history,
                                palette: palette,
                                hasStudioPass: hasStudioPass,
                                compact: true
                            )
                        case .loudness:
                            MobileBroadcastLoudnessPanel(
                                frame: frame,
                                history: loudnessHistory,
                                target: loudnessTarget,
                                face: face,
                                onResetIntegrated: {
                                    controller.engine.telemetryTap.resetLoudness()
                                    loudnessHistory.reset()
                                },
                                compact: true
                            )
                        }
                    }
                    .onChange(of: frame) { _, next in
                        if next.isAvailable && controller.isPlaying {
                            history.append(bands: next.spectrum48)
                            loudnessHistory.append(LoudnessTelemetrySample(
                                momentaryLUFS: next.momentaryLUFS,
                                shortTermLUFS: next.shortTermLUFS,
                                truePeakDBTP: max(next.truePeakLeftDBTP, next.truePeakRightDBTP)
                            ))
                        }
                    }
                }
            }
        }
        .onChange(of: controller.currentTrack?.id) { _, _ in
            history.reset()
            loudnessHistory.reset()
        }
    }
}
