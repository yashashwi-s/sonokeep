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
        }
    }

    private var faceSegmentOff: Color {
        switch face {
        case .standard: palette.hairline
        case .precisionIvory: Color(red: 0.85, green: 0.815, blue: 0.74)
        case .anodizedSilver: Color(red: 0.75, green: 0.775, blue: 0.795)
        case .blackLaboratory: Color(red: 0.16, green: 0.175, blue: 0.19)
        }
    }

    private var faceSegmentOn: Color {
        switch face {
        case .standard: palette.playerAccent
        case .precisionIvory: Color(red: 0.15, green: 0.36, blue: 0.29)
        case .anodizedSilver: Color(red: 0.14, green: 0.31, blue: 0.42)
        case .blackLaboratory: Color(red: 0.57, green: 0.73, blue: 0.67)
        }
    }

    private var faceOverload: Color {
        switch face {
        case .standard: palette.criticalTextColor
        case .precisionIvory, .anodizedSilver: Color(red: 0.57, green: 0.145, blue: 0.09)
        case .blackLaboratory: Color(red: 1.0, green: 0.54, blue: 0.41)
        }
    }

    private var faceEnclosure: Color? {
        switch face {
        case .standard: nil
        case .precisionIvory: Color(red: 0.96, green: 0.935, blue: 0.875)
        case .anodizedSilver: Color(red: 0.885, green: 0.90, blue: 0.91)
        case .blackLaboratory: Color(red: 0.08, green: 0.09, blue: 0.10)
        }
    }

    var body: some View {
        VStack(spacing: compact ? 6 : 12) {
            if face != .standard && !reduceMotion {
                HStack(spacing: 12) {
                    ForEach(channels, id: \.label) { channel in
                        VStack(spacing: 6) {
                            VUDial(face: face, level: channel.vu, channel: channel.label)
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
                            Label("OVER", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.bold()).foregroundStyle(faceOverload)
                                .frame(width: 52)
                        } else {
                            Text(String(format: "%5.1f", channel.held)).monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: String(format: "%@ sample peak %.1f dBFS, held %.1f dBFS%@",
                        channel.label, channel.peak, channel.held, channel.overload ? ", overload" : "")))
                }
                peakScale.padding(.leading, 13).padding(.trailing, 58)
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
        let text = String(format: "VU %+.1f    RMS %.1f    SP %.1f", channel.vu, channel.rms, channel.peak)
        return Text(verbatim: text)
            .font(.system(size: 14, weight: .medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text(verbatim: String(format: "%@ %.1f VU, RMS %.1f dBFS, sample peak %.1f dBFS",
                                                       channel.label, channel.vu, channel.rms, channel.peak)))
    }

    private var peakScale: some View {
        Canvas { context, size in
            let marks = size.width >= 350 ? [-60, -48, -36, -24, -18, -12, -6, -3, 0] : [-60, -36, -18, -6, 0]
            for mark in marks {
                let x = size.width * CGFloat(mark + 60) / 60
                let label = Text(verbatim: String(mark)).font(.system(size: 10).monospacedDigit())
                    .foregroundColor(faceInk)
                context.draw(label, at: CGPoint(x: x, y: 7),
                             anchor: mark == -60 ? .leading : (mark == 0 ? .trailing : .center))
            }
        }.frame(height: 14).accessibilityHidden(true)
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

private struct VUDial: View {
    @Environment(\.displayScale) private var displayScale
    let face: StudioMeterFace
    let level: Float
    let channel: String

    private var paper: Color {
        switch face {
        case .precisionIvory: Color(red: 0.975, green: 0.946, blue: 0.87)
        case .blackLaboratory: Color(white: 0.085)
        case .anodizedSilver: Color(red: 0.835, green: 0.85, blue: 0.86)
        case .standard: .white
        }
    }
    private var ink: Color { face == .blackLaboratory ? Color(white: 0.96) : Color(white: 0.09) }
    private var red: Color {
        face == .blackLaboratory ? Color(red: 1, green: 0.58, blue: 0.46) : Color(red: 0.51, green: 0.10, blue: 0.04)
    }
    private let pivot = CGPoint(x: 120, y: 135)

    private func point(_ value: Float, radius: Double) -> CGPoint {
        let radians = AudioTelemetryFrame.vuDeflectionAngle(vu: value) * .pi / 180
        return CGPoint(x: pivot.x + sin(radians) * radius, y: pivot.y - cos(radians) * radius)
    }

    private func tick(_ value: Float, from start: Double, to end: Double) -> Path {
        var path = Path()
        path.move(to: point(value, radius: start))
        path.addLine(to: point(value, radius: end))
        return path
    }

    var body: some View {
        Canvas { context, size in
            let scale = max(0.01, size.width / 240)
            let pixel = 1 / (scale * displayScale)
            context.scaleBy(x: scale, y: scale)
            let faceRect = Path(roundedRect: CGRect(x: 0, y: 0, width: 240, height: 156), cornerRadius: 4)
            context.fill(faceRect, with: .color(paper))
            context.stroke(faceRect, with: .color(ink), lineWidth: pixel)
            let zero = AudioTelemetryFrame.vuDeflectionAngle(vu: 0) - 90
            var arc = Path()
            arc.addArc(center: pivot, radius: 104, startAngle: .degrees(-140), endAngle: .degrees(zero), clockwise: false)
            context.stroke(arc, with: .color(ink), lineWidth: 1)
            var hot = Path()
            hot.addArc(center: pivot, radius: 104, startAngle: .degrees(zero), endAngle: .degrees(-40), clockwise: false)
            context.stroke(hot, with: .color(red), lineWidth: 2.5)
            let major = [-20, -10, -5, -3, 0, 1, 2, 3]
            for value in -20...3 {
                let isMajor = major.contains(value)
                guard isMajor || value >= -10 || value.isMultiple(of: 2) else { continue }
                let color = value >= 0 ? red : ink
                context.stroke(tick(Float(value), from: 104, to: isMajor ? 96 : 100),
                               with: .color(color), lineWidth: isMajor ? 1.25 : pixel)
                if isMajor {
                    let label = Text(verbatim: value > 0 ? "+\(value)" : "\(value)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(color)
                    context.draw(label, at: point(Float(value), radius: 116))
                }
            }
            let caption = Text(verbatim: "\(channel)   VU").font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(ink)
            context.draw(caption, at: CGPoint(x: 120, y: 86))
            context.stroke(tick(level, from: 0, to: 106), with: .color(ink), lineWidth: 1.25)
            context.stroke(tick(level, from: -14, to: 0), with: .color(ink), lineWidth: 3)
            context.fill(Path(ellipseIn: CGRect(x: 115, y: 130, width: 10, height: 10)), with: .color(ink))
        }
    }
}
