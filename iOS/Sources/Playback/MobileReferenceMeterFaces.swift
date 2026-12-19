import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// All visible displays subscribe to one analyzer per engine. Reducing display refresh
/// never reduces the sample rate at which the detector measures overloads or held peaks.
struct MobileTelemetryDisplay<Content: View>: View {
    @ObservedObject var controller: MobilePlaybackController
    @ViewBuilder let content: (AudioMeterSnapshot) -> Content
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var frame = AudioMeterSnapshot.silent
    @State private var subscription: (AudioTelemetryDistributor, UUID)?
    @State private var visible = false
    @State private var lastUpdate: TimeInterval = 0

    private struct Source: Equatable {
        let id: ObjectIdentifier
        let reduced: Bool
    }

    private var source: Source? {
        guard visible && controller.isPlaying && phase == .active else { return nil }
        return Source(id: ObjectIdentifier(controller.engine.telemetryTap), reduced: reduced)
    }

    var body: some View {
        content(frame)
            .onAppear { visible = true }
            .onChange(of: source, initial: true) { _, next in
                stop()
                guard let next else { return }
                let distributor = controller.engine.telemetryTap.distributor
                let token = distributor.addObserver { snapshot in
                    let now = ProcessInfo.processInfo.systemUptime
                    if next.reduced && snapshot.isAvailable && now - lastUpdate < 0.25 { return }
                    lastUpdate = now
                    frame = snapshot
                }
                subscription = (distributor, token)
            }
            .onDisappear { visible = false; stop() }
    }

    private func stop() {
        if let (distributor, token) = subscription { distributor.removeObserver(token) }
        subscription = nil
        frame = .silent
        lastUpdate = 0
    }
}

struct MobileReferenceMeterFaces: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MobileMeterFacePicker()
                    MobileMeterPanel(controller: controller, face: studio.value.look.meterFace)
                    Button {
                        controller.engine.telemetryTap.distributor.resetPeaks()
                    } label: {
                        Label("Reset Peaks", systemImage: "arrow.counterclockwise")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    Text("0 VU = −18 dBFS RMS · sine wave, unit sample reference")
                        .font(.footnote)
                    Text("Sample Peak · 1 s hold · 20 dB/s decay · OVER ≥ −0.1 dBFS")
                        .font(.footnote)
                }.frame(maxWidth: 640).padding()
            }
            .navigationTitle("Reference Instruments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        }
    }
}

private struct InstrumentInk: Equatable {
    let background: Color
    let primary: Color
    let danger: Color
    init(_ face: StudioMeterFace, dark: Bool) {
        let negative = face == .blackLaboratory || (face == .standard && dark)
        primary = negative ? .white : .black
        danger = StudioSRGB(hex: negative ? "#FF8968" : "#912517")?.color ?? .red
        switch face {
        case .standard: background = dark ? .black : .white
        case .blackLaboratory: background = StudioSRGB(hex: "#191B1B")?.color ?? .black
        case .precisionIvory: background = StudioSRGB(hex: "#F5F1E7")?.color ?? .white
        case .anodizedSilver: background = StudioSRGB(hex: "#D7D7D2")?.color ?? .gray
        }
    }
}

struct MobileMeterPanel: View {
    @ObservedObject var controller: MobilePlaybackController
    let face: StudioMeterFace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @ScaledMetric(relativeTo: .footnote) private var readoutSize: CGFloat = 14

    var body: some View {
        let ink = InstrumentInk(face, dark: scheme == .dark)
        MobileTelemetryDisplay(controller: controller) { frame in
            VStack(spacing: 14) {
                if !frame.isAvailable {
                    Text(LocalizedStringKey(frame.unavailableReason ?? "Meters unavailable"))
                } else {
                    let layout = type >= .xxLarge
                        ? AnyLayout(VStackLayout(spacing: 12))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                    layout {
                        channel("L", vu: frame.leftVU, rms: frame.leftRMSdBFS,
                                peak: frame.leftSamplePeakDB, held: frame.leftHeldSamplePeakDB,
                                over: frame.leftOverload, ink: ink)
                        channel("R", vu: frame.rightVU, rms: frame.rightRMSdBFS,
                                peak: frame.rightSamplePeakDB, held: frame.rightHeldSamplePeakDB,
                                over: frame.rightOverload, ink: ink)
                    }
                    Text("Sample Peak").font(.headline)
                    VStack(spacing: 6) {
                        HStack {
                            Text("L")
                            PeakStrip(peak: frame.leftSamplePeakDB, held: frame.leftHeldSamplePeakDB, ink: ink)
                        }
                        HStack {
                            Text("R")
                            PeakStrip(peak: frame.rightSamplePeakDB, held: frame.rightHeldSamplePeakDB, ink: ink)
                        }
                        HStack {
                            Text("R").hidden()
                            PeakScale(ink: ink).equatable()
                        }
                    }
                    .font(.caption.monospaced())
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityHidden(true)
                    if !controller.isPlaying { Text("Playback paused").font(.footnote) }
                }
            }
            .padding(12)
            .foregroundStyle(ink.primary)
            .background(ink.background)
            .overlay(Rectangle().strokeBorder(ink.primary.opacity(0.6), lineWidth: 1 / scale))
        }
    }

    private func channel(_ label: String, vu: Float, rms: Float, peak: Float,
                         held: Float, over: Bool, ink: InstrumentInk) -> some View {
        VStack(spacing: 4) {
            if !reduced {
                VUScale(ink: ink).equatable()
                    .overlay { VUNeedle(vu: vu, ink: ink) }
                    .aspectRatio(240.0 / 156, contentMode: .fit)
                    .accessibilityHidden(true)
            }
            Text(label).font(.headline)
            Text("VU " + reading(vu, floor: -120))
            Text("RMS " + reading(rms, floor: -96))
            Text(String(localized: "Sample Peak") + " " + reading(peak, floor: -60))
            Text(String(localized: "Held") + " " + reading(held, floor: -60))
            Text("dBFS").font(.caption)
            Label("OVER", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.bold()).foregroundStyle(ink.danger)
                .opacity(over ? 1 : 0).accessibilityHidden(!over)
        }
        .font(.system(size: readoutSize).monospacedDigit())
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func reading(_ value: Float, floor: Float) -> String {
        guard controller.isPlaying else { return "—" }
        return value <= floor ? String(format: "≤%.0f", floor) : String(format: "%.1f", value)
    }
}

private enum Dial {
    static let pivot = CGPoint(x: 120, y: 135)
    static func angle(_ vu: Float) -> Double {
        AudioMeterSnapshot.vuDeflectionAngle(vu: vu) * .pi / 180
    }
    static func point(_ angle: Double, radius: Double) -> CGPoint {
        CGPoint(x: 120 + radius * sin(angle), y: 135 - radius * cos(angle))
    }
}

private struct VUScale: View, Equatable {
    let ink: InstrumentInk
    private static let labels = [-20, -10, -5, -3, 0, 1, 2, 3]
    var body: some View {
        Canvas { ctx, size in
            let unit = size.width / 240
            ctx.scaleBy(x: unit, y: unit)
            for red in [false, true] {
                var arc = Path()
                let start = red ? Dial.angle(0) : -50 * Double.pi / 180
                let end = red ? Dial.angle(3) : Dial.angle(0)
                arc.addArc(center: Dial.pivot, radius: 104, startAngle: .radians(start - .pi / 2),
                           endAngle: .radians(end - .pi / 2), clockwise: false)
                ctx.stroke(arc, with: .color(red ? ink.danger : ink.primary), lineWidth: red ? 3 : 1)
            }
            for tick in -20...3 {
                let major = Self.labels.contains(tick)
                let angle = Dial.angle(Float(tick))
                let color = tick >= 0 ? ink.danger : ink.primary
                var mark = Path()
                mark.move(to: Dial.point(angle, radius: 104))
                mark.addLine(to: Dial.point(angle, radius: major ? 96 : 100))
                ctx.stroke(mark, with: .color(color), lineWidth: major ? 1.5 : 0.8)
                if major {
                    let title = tick > 0 ? "+\(tick)" : String(tick)
                    let label = Text(verbatim: title).font(.system(size: 11, weight: .semibold)).foregroundColor(color)
                    ctx.draw(label, at: Dial.point(angle, radius: 118))
                }
            }
            ctx.draw(Text("VU").font(.system(size: 13, weight: .medium)).foregroundColor(ink.primary),
                     at: CGPoint(x: 120, y: 86))
        }
    }
}

private struct VUNeedle: View {
    let vu: Float
    let ink: InstrumentInk
    var body: some View {
        Canvas { ctx, size in
            let unit = size.width / 240
            ctx.scaleBy(x: unit, y: unit)
            let angle = Dial.angle(vu)
            for radius in [108.0, -16] {
                var line = Path()
                line.move(to: Dial.pivot)
                line.addLine(to: Dial.point(angle, radius: radius))
                ctx.stroke(line, with: .color(ink.primary), lineWidth: radius > 0 ? 1.25 : 3)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 115, y: 130, width: 10, height: 10)), with: .color(ink.primary))
        }
    }
}

private struct PeakStrip: View {
    let peak: Float
    let held: Float
    let ink: InstrumentInk
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { ctx, size in
            let step = (size.width + 1) / 48
            let position = Int(ceil((held + 60) * 48 / 60)) - 1
            for i in 0..<48 {
                let x = (CGFloat(i) * step * scale).rounded() / scale
                let end = (CGFloat(i + 1) * step * scale).rounded() / scale
                let threshold = Float(i) * 60 / 48 - 60
                let active = peak > threshold
                let color = threshold >= -6.25 ? ink.danger : ink.primary
                let rect = CGRect(x: x, y: 0, width: max(0, end - x - 1), height: 12)
                ctx.fill(Path(rect), with: .color(color.opacity(active ? 1 : 0.15)))
                if i == position {
                    ctx.stroke(Path(rect.insetBy(dx: 0.5, dy: -2)), with: .color(ink.primary), lineWidth: 1)
                }
            }
        }.frame(height: 12).accessibilityHidden(true)
    }
}

private struct PeakScale: View, Equatable {
    let ink: InstrumentInk
    var body: some View {
        Canvas { ctx, size in
            for tick in [-60, -48, -36, -24, -18, -12, -6, -3, 0] {
                let x = size.width * CGFloat(60 + tick) / 60
                let label = Text(verbatim: String(tick)).font(.system(size: 10, design: .monospaced))
                    .foregroundColor(ink.primary)
                ctx.draw(label, at: CGPoint(x: x, y: tick == -3 ? 18 : 6),
                         anchor: tick == -60 ? .leading : tick == 0 ? .trailing : .center)
            }
        }.frame(height: 26).accessibilityHidden(true)
    }
}
