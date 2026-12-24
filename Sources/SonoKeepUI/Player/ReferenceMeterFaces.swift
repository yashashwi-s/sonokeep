import SwiftUI
import SonoKeepAudio
import SonoKeepCore

struct ReferenceMeterFaces: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    let frame: AudioTelemetryFrame
    let face: StudioMeterFace
    let compact: Bool

    private struct Channel {
        let label: String
        let vu, rms, peak, held: Float
        let overload: Bool
    }

    private var channels: [Channel] {
        [
            Channel(label: "L", vu: frame.leftVU, rms: frame.leftRMSdBFS, peak: frame.leftSamplePeakDB,
                    held: frame.leftHeldSamplePeakDB, overload: frame.leftOverload),
            Channel(label: "R", vu: frame.rightVU, rms: frame.rightRMSdBFS, peak: frame.rightSamplePeakDB,
                    held: frame.rightHeldSamplePeakDB, overload: frame.rightOverload)
        ]
    }

    private var faceInk: Color {
        switch face {
        case .standard: palette.ink
        case .precisionIvory: Color(red: 0.11, green: 0.12, blue: 0.105)
        case .anodizedSilver: Color(red: 0.10, green: 0.115, blue: 0.13)
        case .blackLaboratory: Color(red: 0.955, green: 0.94, blue: 0.90)
        case .sapphireGlass: Color(red: 0.87, green: 0.96, blue: 1.0)
        case .phosphorScope: Color(red: 0.72, green: 0.96, blue: 0.82)
        case .nagraSilver: Color(red: 0.91, green: 0.92, blue: 0.935)
        }
    }

    private var faceSegmentOff: Color {
        switch face {
        case .standard: palette.hairline
        case .precisionIvory: Color(red: 0.85, green: 0.815, blue: 0.74)
        case .anodizedSilver: Color(red: 0.75, green: 0.775, blue: 0.795)
        case .blackLaboratory: Color(red: 0.16, green: 0.175, blue: 0.19)
        case .sapphireGlass: Color(red: 0.075, green: 0.145, blue: 0.26)
        case .phosphorScope: Color(red: 0.09, green: 0.19, blue: 0.155)
        case .nagraSilver: Color(red: 0.17, green: 0.18, blue: 0.20)
        }
    }

    private var faceSegmentOn: Color {
        switch face {
        case .standard: palette.playerAccent
        case .precisionIvory: Color(red: 0.15, green: 0.36, blue: 0.29)
        case .anodizedSilver: Color(red: 0.14, green: 0.31, blue: 0.42)
        case .blackLaboratory: Color(red: 0.57, green: 0.73, blue: 0.67)
        case .sapphireGlass: Color(red: 0.31, green: 0.72, blue: 1.0)
        case .phosphorScope: Color(red: 0.36, green: 0.90, blue: 0.63)
        case .nagraSilver: Color(red: 0.81, green: 0.825, blue: 0.845)
        }
    }

    private var faceOverload: Color {
        switch face {
        case .standard: palette.criticalTextColor
        case .precisionIvory, .anodizedSilver: Color(red: 0.57, green: 0.145, blue: 0.09)
        case .blackLaboratory: Color(red: 1.0, green: 0.54, blue: 0.41)
        case .sapphireGlass: Color(red: 1.0, green: 0.42, blue: 0.32)
        case .phosphorScope: Color(red: 1.0, green: 0.73, blue: 0.26)
        case .nagraSilver: Color(red: 0.88, green: 0.28, blue: 0.21)
        }
    }

    private var faceEnclosure: Color? {
        switch face {
        case .standard: nil
        case .precisionIvory: Color(red: 0.96, green: 0.935, blue: 0.875)
        case .anodizedSilver: Color(red: 0.885, green: 0.90, blue: 0.91)
        case .blackLaboratory: Color(red: 0.08, green: 0.09, blue: 0.10)
        case .sapphireGlass: Color(red: 0.035, green: 0.043, blue: 0.055)
        case .phosphorScope: Color(red: 0.039, green: 0.059, blue: 0.051)
        case .nagraSilver: Color(red: 0.082, green: 0.090, blue: 0.102)
        }
    }

    var body: some View {
        VStack(spacing: compact ? 6 : 12) {
            if face != .standard && !reduceMotion {
                HStack(spacing: 12) {
                    ForEach(channels, id: \.label) { channel in
                        VStack(spacing: 6) {
                            VUDial(face: face, channel: channel.label).equatable()
                                .overlay { VUNeedle(face: face, level: channel.vu) }
                                .aspectRatio(240.0 / 156, contentMode: .fit)
                                .frame(maxWidth: 240)
                                .accessibilityHidden(true)
                            if !compact {
                                readings(channel)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
            if compact || face == .standard || reduceMotion {
                ForEach(channels, id: \.label) { channel in
                    VStack(spacing: 3) {
                        HStack(spacing: 8) {
                            Text(channel.label).font(.headline)
                            readings(channel)
                        }
                        if face == .standard && !reduceMotion {
                            volumeUnits(channel.vu)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Sample Peak").font(.headline)
                    Spacer()
                    Text("dBFS").font(.caption.monospaced())
                }
                ForEach(channels, id: \.label) { channel in
                    HStack(spacing: 6) {
                        Text(channel.label).font(.caption.monospaced())
                        segments(channel)
                        if channel.overload {
                            // The German and Spanish words are too long; the sign alone does not push the meter around.
                            ViewThatFits(in: .horizontal) {
                                Label("OVER", systemImage: "exclamationmark.triangle.fill").fixedSize()
                                Image(systemName: "exclamationmark.triangle.fill").help("OVER")
                            }
                            .font(.caption2.bold()).foregroundStyle(faceOverload)
                            .frame(width: 52, alignment: .trailing)
                        } else {
                            Text(shownNumber("%5.1f", channel.held)).monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: channel.overload
                        ? String(localized: "\(channel.label) sample peak \(shownNumber("%.1f", channel.peak)) dBFS, held \(shownNumber("%.1f", channel.held)) dBFS, overload")
                        : String(localized: "\(channel.label) sample peak \(shownNumber("%.1f", channel.peak)) dBFS, held \(shownNumber("%.1f", channel.held)) dBFS")))
                }
                PeakScale(ink: faceInk).equatable().padding(.leading, 13).padding(.trailing, 58)
            }
        }
        .padding(faceEnclosure == nil ? 0 : (compact ? 8 : 14))
        .background {
            if let enclosure = faceEnclosure {
                RoundedRectangle(cornerRadius: 6)
                    .fill(enclosure)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(faceInk.opacity(0.18), lineWidth: 1 / scale)
                    )
            }
        }
        .foregroundStyle(faceInk)
    }

    // Standard retains the same calibrated ballistic movement as the printed dials.
    private func volumeUnits(_ level: Float) -> some View {
        Canvas { context, size in
            let width = size.width
            let zero = width * (AudioTelemetryFrame.vuDeflectionAngle(vu: 0) + 50) / 100
            let fill = width * (AudioTelemetryFrame.vuDeflectionAngle(vu: level) + 50) / 100
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.hairline))
            context.fill(Path(CGRect(x: 0, y: 0, width: fill, height: size.height)), with: .color(palette.playerAccent))
            context.fill(Path(CGRect(x: (zero * scale).rounded() / scale, y: 0, width: 1 / scale, height: size.height)),
                         with: .color(palette.ink))
        }.frame(height: 6).accessibilityHidden(true)
    }

    private func readings(_ channel: Channel) -> some View {
        let text = shownNumber("VU %+.1f    RMS %.1f    SP %.1f", channel.vu, channel.rms, channel.peak)
        return Text(verbatim: text)
            .font(.system(size: 14, weight: .medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text(verbatim: String(localized: "\(channel.label) \(shownNumber("%.1f", channel.vu)) VU, RMS \(shownNumber("%.1f", channel.rms)) dBFS, sample peak \(shownNumber("%.1f", channel.peak)) dBFS")))
    }

    private func segments(_ channel: Channel) -> some View {
        Canvas { context, size in
            let pitch = (size.width + 1) / 48
            let fill = Double(channel.peak + 60) * 48 / 60
            for index in 0..<48 {
                let x = (CGFloat(index) * pitch * scale).rounded() / scale
                let end = (CGFloat(index + 1) * pitch * scale).rounded() / scale
                let active = index >= 44 ? faceOverload : faceSegmentOn
                let segment = CGRect(x: x, y: 0, width: max(1 / scale, end - x - 1), height: 12)
                context.fill(Path(segment), with: .color(Double(index) < fill ? active : faceSegmentOff))
            }
            if channel.held > -60 {
                let x = (size.width - 2) * CGFloat(min(1, (channel.held + 60) / 60))
                context.fill(Path(CGRect(x: (x * scale).rounded() / scale, y: 0, width: 2, height: 12)),
                             with: .color(faceInk))
            }
        }
        .frame(height: 12)
    }
}

/// What the dial and its needle share.
private struct VUDialInk {
    let face: StudioMeterFace

    var ink: Color {
        switch face {
        case .blackLaboratory: Color(white: 0.96)
        case .sapphireGlass: Color(red: 0.87, green: 0.96, blue: 1.0)
        case .phosphorScope: Color(red: 0.36, green: 0.90, blue: 0.63)
        case .nagraSilver: Color(red: 0.071, green: 0.078, blue: 0.090)
        case .precisionIvory, .anodizedSilver, .standard: Color(white: 0.09)
        }
    }

    var red: Color {
        switch face {
        case .blackLaboratory: Color(red: 1, green: 0.58, blue: 0.46)
        case .sapphireGlass: Color(red: 1.0, green: 0.42, blue: 0.30)
        case .phosphorScope: Color(red: 1.0, green: 0.73, blue: 0.26)
        case .nagraSilver: Color(red: 0.780, green: 0.220, blue: 0.157)
        case .precisionIvory, .anodizedSilver, .standard: Color(red: 0.51, green: 0.10, blue: 0.04)
        }
    }

    let pivot = CGPoint(x: 120, y: 135)

    func point(_ value: Float, radius: Double) -> CGPoint {
        let radians = AudioTelemetryFrame.vuDeflectionAngle(vu: value) * .pi / 180
        return CGPoint(x: pivot.x + sin(radians) * radius, y: pivot.y - cos(radians) * radius)
    }

    func tick(_ value: Float, from start: Double, to end: Double) -> Path {
        var path = Path()
        path.move(to: point(value, radius: start))
        path.addLine(to: point(value, radius: end))
        return path
    }
}

/// The printed dial: drawn once. Only the needle over it moves with the music.
private struct VUDial: View, Equatable {
    @Environment(\.displayScale) private var displayScale
    let face: StudioMeterFace
    let channel: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.face == rhs.face && lhs.channel == rhs.channel }

    private var paper: Color {
        switch face {
        case .precisionIvory: Color(red: 0.975, green: 0.946, blue: 0.87)
        case .blackLaboratory: Color(white: 0.085)
        case .anodizedSilver: Color(red: 0.835, green: 0.85, blue: 0.86)
        case .sapphireGlass: Color(red: 0.039, green: 0.141, blue: 0.329)
        case .phosphorScope: Color(red: 0.035, green: 0.075, blue: 0.063)
        case .nagraSilver: Color(red: 0.847, green: 0.851, blue: 0.863)
        case .standard: .white
        }
    }

    private var numeralInk: Color {
        switch face {
        case .sapphireGlass: Color(red: 0.34, green: 0.93, blue: 0.62)
        case .phosphorScope: Color(red: 0.46, green: 0.95, blue: 0.70)
        case .nagraSilver: Color(red: 0.078, green: 0.086, blue: 0.094)
        default: VUDialInk(face: face).ink
        }
    }

    var body: some View {
        let shared = VUDialInk(face: face)
        let ink = shared.ink, red = shared.red, pivot = shared.pivot
        Canvas { context, size in
            let scale = max(0.01, size.width / 240)
            let pixel = 1 / (scale * displayScale)
            context.scaleBy(x: scale, y: scale)
            let bounds = CGRect(x: 0, y: 0, width: 240, height: 156)
            let faceRect = Path(roundedRect: bounds, cornerRadius: 4)

            switch face {
            case .sapphireGlass:
                let backlight = Gradient(colors: [
                    Color(red: 0.075, green: 0.267, blue: 0.549),
                    Color(red: 0.039, green: 0.141, blue: 0.329),
                    Color(red: 0.024, green: 0.086, blue: 0.215)
                ])
                context.fill(
                    faceRect,
                    with: .radialGradient(
                        backlight,
                        center: CGPoint(x: 120, y: 124),
                        startRadius: 8,
                        endRadius: 156
                    )
                )
                // Crisp black-glass inner bezel and subtle optical edge sheen
                context.stroke(faceRect, with: .color(Color(red: 0.22, green: 0.47, blue: 0.76).opacity(0.65)), lineWidth: pixel * 1.5)
                var sheen = Path()
                sheen.move(to: CGPoint(x: 8, y: 1.5))
                sheen.addLine(to: CGPoint(x: 232, y: 1.5))
                context.stroke(sheen, with: .color(Color(red: 0.76, green: 0.92, blue: 1.0).opacity(0.32)), lineWidth: pixel)

            case .phosphorScope:
                context.fill(faceRect, with: .color(paper))
                // Etched P31 laboratory graticule grid
                context.drawLayer { layer in
                    layer.clip(to: faceRect)
                    let gridColor = Color(red: 0.090, green: 0.200, blue: 0.165)
                    for col in 1..<8 {
                        let x = CGFloat(col) * 30.0
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: 0))
                        line.addLine(to: CGPoint(x: x, y: 156))
                        layer.stroke(line, with: .color(gridColor), lineWidth: pixel)
                    }
                    for row in 1..<5 {
                        let y = CGFloat(row) * 31.2
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: 240, y: y))
                        layer.stroke(line, with: .color(gridColor), lineWidth: pixel)
                    }
                }
                context.stroke(faceRect, with: .color(Color(red: 0.145, green: 0.34, blue: 0.27)), lineWidth: pixel * 1.5)

            case .nagraSilver:
                // Swiss brushed silver-champagne anodized dial face inside matte black recessed bezel
                let brushedDial = Gradient(colors: [
                    Color(red: 0.847, green: 0.851, blue: 0.863), // #D8D9DC
                    Color(red: 0.816, green: 0.822, blue: 0.835),
                    Color(red: 0.776, green: 0.784, blue: 0.800)  // #C6C8CC
                ])
                context.fill(
                    faceRect,
                    with: .linearGradient(
                        brushedDial,
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 240, y: 156)
                    )
                )
                context.drawLayer { layer in
                    layer.clip(to: faceRect)
                    // Subtle micro-brushed horizontal anodized grain
                    for row in stride(from: 2.0, to: 156.0, by: 3.0) {
                        var grain = Path()
                        grain.move(to: CGPoint(x: 0, y: row))
                        grain.addLine(to: CGPoint(x: 240, y: row))
                        layer.stroke(
                            grain,
                            with: .color(row.truncatingRemainder(dividingBy: 6.0) == 0 ? Color.white.opacity(0.08) : Color.black.opacity(0.035)),
                            lineWidth: pixel
                        )
                    }
                    // Top subtle recessed shadow beneath matte black outer bezel
                    var topShadow = Path()
                    topShadow.move(to: CGPoint(x: 0, y: 1.2))
                    topShadow.addLine(to: CGPoint(x: 240, y: 1.2))
                    layer.stroke(topShadow, with: .color(Color.black.opacity(0.24)), lineWidth: 2.0)
                }
                context.stroke(faceRect, with: .color(Color(red: 0.082, green: 0.090, blue: 0.102)), lineWidth: pixel * 2.0)

            default:
                context.fill(faceRect, with: .color(paper))
                context.stroke(faceRect, with: .color(ink), lineWidth: pixel)
            }

            let zero = AudioTelemetryFrame.vuDeflectionAngle(vu: 0) - 90
            var arc = Path()
            arc.addArc(center: pivot, radius: 104, startAngle: .degrees(-140), endAngle: .degrees(zero), clockwise: false)
            context.stroke(arc, with: .color(ink), lineWidth: face == .sapphireGlass ? 1.15 : 1)
            var hot = Path()
            hot.addArc(center: pivot, radius: 104, startAngle: .degrees(zero), endAngle: .degrees(-40), clockwise: false)
            context.stroke(hot, with: .color(red), lineWidth: 2.5)
            let major = [-20, -10, -5, -3, 0, 1, 2, 3]
            for value in -20...3 {
                let isMajor = major.contains(value)
                guard isMajor || value >= -10 || value.isMultiple(of: 2) else { continue }
                let tickColor = value >= 0 ? red : ink
                let textColor = value >= 0 ? red : numeralInk
                context.stroke(shared.tick(Float(value), from: 104, to: isMajor ? 96 : 100),
                               with: .color(tickColor), lineWidth: isMajor ? 1.25 : pixel)
                if isMajor {
                    let label = Text(verbatim: value > 0 ? "+\(value)" : "\(value)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(textColor)
                    context.draw(label, at: shared.point(Float(value), radius: 116))
                }
            }
            let caption = Text(verbatim: "\(channel)   VU").font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(face == .sapphireGlass ? numeralInk : ink)
            context.draw(caption, at: CGPoint(x: 120, y: 86))
        }
    }
}

private struct VUNeedle: View {
    @Environment(\.displayScale) private var displayScale
    let face: StudioMeterFace
    let level: Float

    private var needleColor: Color {
        switch face {
        case .sapphireGlass:
            level >= 0 ? Color(red: 1.0, green: 0.46, blue: 0.30) : Color(red: 0.95, green: 0.99, blue: 1.0)
        case .phosphorScope:
            level >= 0 ? Color(red: 1.0, green: 0.74, blue: 0.28) : Color(red: 0.42, green: 0.95, blue: 0.68)
        case .nagraSilver:
            Color(red: 0.078, green: 0.086, blue: 0.094)
        default:
            VUDialInk(face: face).ink
        }
    }

    var body: some View {
        let shared = VUDialInk(face: face)
        let ink = shared.ink, red = shared.red
        Canvas { context, size in
            let scale = max(0.01, size.width / 240)
            let pixel = 1 / (scale * displayScale)
            context.scaleBy(x: scale, y: scale)
            if face == .phosphorScope || face == .sapphireGlass {
                context.stroke(shared.tick(level, from: 0, to: 106), with: .color(needleColor.opacity(0.24)), lineWidth: 3.2)
            }
            if face == .nagraSilver {
                // Swiss knife-edge needle with vermilion overload tip (#C73828)
                context.stroke(shared.tick(level, from: 0, to: 82), with: .color(needleColor), lineWidth: 1.35)
                context.stroke(shared.tick(level, from: 80, to: 107), with: .color(red), lineWidth: 1.45)
                context.stroke(shared.tick(level, from: -14, to: 0), with: .color(needleColor), lineWidth: 2.8)
            } else {
                context.stroke(shared.tick(level, from: 0, to: 106), with: .color(needleColor), lineWidth: 1.35)
                context.stroke(shared.tick(level, from: -14, to: 0), with: .color(needleColor), lineWidth: 3)
            }

            let pivotOuter = Path(ellipseIn: CGRect(x: 115, y: 130, width: 10, height: 10))
            if face == .sapphireGlass {
                context.fill(pivotOuter, with: .color(Color(red: 0.04, green: 0.06, blue: 0.09)))
                context.stroke(pivotOuter, with: .color(ink.opacity(0.75)), lineWidth: pixel * 1.2)
                context.fill(Path(ellipseIn: CGRect(x: 118, y: 133, width: 4, height: 4)), with: .color(needleColor))
            } else if face == .phosphorScope {
                context.fill(pivotOuter, with: .color(Color(red: 0.06, green: 0.13, blue: 0.10)))
                context.stroke(pivotOuter, with: .color(ink), lineWidth: pixel * 1.2)
                context.fill(Path(ellipseIn: CGRect(x: 118, y: 133, width: 4, height: 4)), with: .color(needleColor))
            } else if face == .nagraSilver {
                context.fill(pivotOuter, with: .color(Color(red: 0.082, green: 0.090, blue: 0.102)))
                context.stroke(pivotOuter, with: .color(Color.white.opacity(0.35)), lineWidth: pixel)
                context.fill(Path(ellipseIn: CGRect(x: 118, y: 133, width: 4, height: 4)), with: .color(Color(red: 0.80, green: 0.81, blue: 0.83)))
            } else {
                context.fill(pivotOuter, with: .color(ink))
            }
        }
    }
}

private struct PeakScale: View, Equatable {
    let ink: Color
    var body: some View {
        Canvas { context, size in
            let marks = size.width >= 350 ? [-60, -48, -36, -24, -18, -12, -6, -3, 0] : [-60, -36, -18, -6, 0]
            for mark in marks {
                let x = size.width * CGFloat(mark + 60) / 60
                let label = Text(verbatim: String(mark)).font(.system(size: 10).monospacedDigit())
                    .foregroundColor(ink)
                context.draw(label, at: CGPoint(x: x, y: 7),
                             anchor: mark == -60 ? .leading : (mark == 0 ? .trailing : .center))
            }
        }.frame(height: 14).accessibilityHidden(true)
    }
}
