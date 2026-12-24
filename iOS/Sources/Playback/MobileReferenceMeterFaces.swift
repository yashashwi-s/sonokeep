import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// All visible displays subscribe to one analyzer per engine. Reducing display refresh
/// never reduces the sample rate at which the detector measures overloads or held peaks.
struct MobileTelemetryDisplay<Content: View>: View {
    @ObservedObject var controller: MobilePlaybackController
    var isCovered: Bool = false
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
        guard visible && !isCovered && controller.isPlaying && phase == .active else { return nil }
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

enum MobileReferenceInstrumentTab: String, CaseIterable, Identifiable {
    case all = "All"
    case vuAndPeak = "VU & Peak"
    case goniometer = "Goniometer"
    case waterfall = "Waterfall"
    case loudness = "Loudness"

    var id: String { rawValue }
}

struct MobileReferenceMeterFaces: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var themePalette
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: MobileReferenceInstrumentTab = .all
    @State private var spectrogramHistory = SpectrogramHistoryBuffer()
    @State private var loudnessHistory = LoudnessHistoryBuffer()
    @AppStorage("mobile.loudness.target.v1") private var loudnessTargetRaw: String = LoudnessTargetReference.replayGain18.rawValue

    private var loudnessTarget: Binding<LoudnessTargetReference> {
        Binding(
            get: { LoudnessTargetReference(rawValue: loudnessTargetRaw) ?? .replayGain18 },
            set: { loudnessTargetRaw = $0.rawValue }
        )
    }

    var body: some View {
        let face = studio.value.look.meterFace
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MusicEntry(surface: .bench, track: controller.currentTrack)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            MobileMeterFacePicker()
                                .padding(.leading, -12) // a menu button brings its own margin
                            Spacer(minLength: 4)
                            MobileInfoPopoverButton(
                                title: String(localized: "Meter Calibration"),
                                message: String(localized: "0 VU = −18 dBFS RMS (sine wave reference). Sample Peak uses 1 s hold, 20 dB/s decay, and OVER ≥ −0.1 dBFS. Goniometer displays a 45° M/S vectorscope with Pearson phase correlation (−1 to +1). Loudness follows ITU-R BS.1770-4 / EBU R128 with 4× oversampled True Peak (dBTP).")
                            )
                        }
                        Text(LocalizedStringKey(face.summary))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Horizontally scrollable pill selector prevents 5-segment clipping at 375 pt & AX Dynamic Type.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(MobileReferenceInstrumentTab.allCases) { tab in
                                let isSelected = selectedTab == tab
                                Button {
                                    selectedTab = tab
                                } label: {
                                    Text(LocalizedStringKey(tab.rawValue))
                                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? themePalette.accentColor : themePalette.primaryInk)
                                        .padding(.horizontal, 14)
                                        .frame(minHeight: 44)
                                        .background(
                                            isSelected ? themePalette.selectionBackground : themePalette.surfaceBackground,
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(
                                                isSelected ? themePalette.selectionBorder : themePalette.separator,
                                                lineWidth: isSelected ? 1.5 : 0.5
                                            )
                                        )
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    // Single shared MobileTelemetryDisplay observer feeds all active reference instruments.
                    MobileTelemetryDisplay(controller: controller) { frame in
                        VStack(alignment: .leading, spacing: 14) {
                            if selectedTab == .all || selectedTab == .vuAndPeak {
                                MobileMeterPanelContent(
                                    frame: frame,
                                    isPlaying: controller.isPlaying,
                                    face: face
                                )
                                Button {
                                    controller.engine.telemetryTap.distributor.resetPeaks()
                                } label: {
                                    Label("Reset Peaks", systemImage: "arrow.counterclockwise")
                                        .frame(minHeight: 44).contentShape(Rectangle())
                                }
                            }
                            if selectedTab == .all || selectedTab == .goniometer {
                                MobileStereoGoniometerPanel(frame: frame, face: face, compact: false)
                            }
                            if selectedTab == .all || selectedTab == .loudness {
                                MobileBroadcastLoudnessPanel(
                                    frame: frame,
                                    history: loudnessHistory,
                                    target: loudnessTarget,
                                    face: face,
                                    onResetIntegrated: {
                                        controller.engine.telemetryTap.resetLoudness()
                                        loudnessHistory.reset()
                                    },
                                    compact: false
                                )
                            }
                            if selectedTab == .all || selectedTab == .waterfall {
                                waterfallPalettePicker
                                MobileWaterfallSpectrogramPanel(
                                    history: spectrogramHistory,
                                    palette: studio.value.spectrogramPalette,
                                    hasStudioPass: studio.owned || studio.isLockedPreview,
                                    compact: false,
                                    sampleRate: frame.sampleRate
                                )
                            }
                        }
                        .onChange(of: frame) { _, next in
                            if next.isAvailable && controller.isPlaying {
                                spectrogramHistory.append(bands: next.spectrum48)
                                loudnessHistory.append(LoudnessTelemetrySample(
                                    momentaryLUFS: next.momentaryLUFS,
                                    shortTermLUFS: next.shortTermLUFS,
                                    truePeakDBTP: max(next.truePeakLeftDBTP, next.truePeakRightDBTP)
                                ))
                            }
                        }
                    }
                }.frame(maxWidth: .infinity).padding()
            }
            .navigationTitle("Reference Instruments")
            .navigationBarTitleDisplayMode(.inline)
            .musicHost()
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        }
        .onChange(of: controller.currentTrack?.id) { _, _ in
            spectrogramHistory.reset()
            loudnessHistory.reset()
        }
    }

    private var waterfallPalettePicker: some View {
        Picker("Spectrogram Palette", selection: studio.spectrogramPaletteChoice()) {
            ForEach(LiveSpectrogramPalette.allCases) { palette in
                mobileChoiceLabel(palette.displayName, paid: palette.isStudioPass, owned: studio.owned)
                    .tag(palette)
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44, alignment: .leading)
    }
}

private struct InstrumentInk: Equatable {
    let background: Color
    let dialFill: Color
    let dialGradientTop: Color?
    let dialGradientBottom: Color?
    let primary: Color
    let tick: Color
    let numeral: Color
    let needle: Color
    let danger: Color
    let border: Color
    /// The warning colour on the frame around the dial. One face has a light dial in a black frame.
    let frameDanger: Color

    init(_ face: StudioMeterFace, dark: Bool) {
        switch face {
        case .standard:
            background = dark ? .black : .white
            dialFill = background
            dialGradientTop = nil
            dialGradientBottom = nil
            primary = dark ? .white : .black
            tick = primary
            numeral = primary
            needle = primary
            danger = StudioSRGB(hex: dark ? "#FF8968" : "#912517")?.color ?? .red
            border = primary.opacity(0.6)

        case .blackLaboratory:
            background = StudioSRGB(hex: "#191B1B")?.color ?? .black
            dialFill = StudioSRGB(hex: "#131515")?.color ?? .black
            dialGradientTop = nil
            dialGradientBottom = nil
            primary = .white
            tick = .white
            numeral = .white
            needle = .white
            danger = StudioSRGB(hex: "#FF8968")?.color ?? .red
            border = Color.white.opacity(0.55)

        case .precisionIvory:
            background = StudioSRGB(hex: "#F5F1E7")?.color ?? .white
            dialFill = StudioSRGB(hex: "#F7F3E7")?.color ?? .white
            dialGradientTop = nil
            dialGradientBottom = nil
            primary = .black
            tick = .black
            numeral = .black
            needle = .black
            danger = StudioSRGB(hex: "#912517")?.color ?? .red
            border = Color.black.opacity(0.55)

        case .anodizedSilver:
            background = StudioSRGB(hex: "#D7D7D2")?.color ?? .gray
            dialFill = StudioSRGB(hex: "#DFE0DA")?.color ?? .gray
            dialGradientTop = nil
            dialGradientBottom = nil
            primary = .black
            tick = .black
            numeral = .black
            needle = .black
            danger = StudioSRGB(hex: "#912517")?.color ?? .red
            border = Color.black.opacity(0.55)

        case .sapphireGlass:
            background = StudioSRGB(hex: "#090B0E")?.color ?? .black
            dialFill = StudioSRGB(hex: "#0C2B63")?.color ?? .blue
            dialGradientTop = StudioSRGB(hex: "#0A2454")?.color
            dialGradientBottom = StudioSRGB(hex: "#13448C")?.color
            primary = StudioSRGB(hex: "#E6F4FF")?.color ?? .white
            tick = StudioSRGB(hex: "#CBE7FF")?.color ?? .cyan
            numeral = StudioSRGB(hex: "#4CE89C")?.color ?? .green
            needle = StudioSRGB(hex: "#E6F4FF")?.color ?? .white
            danger = StudioSRGB(hex: "#FF7052")?.color ?? .red
            border = Color(red: 0.56, green: 0.78, blue: 1.0).opacity(0.45)

        case .phosphorScope:
            background = StudioSRGB(hex: "#0A0F0D")?.color ?? .black
            dialFill = StudioSRGB(hex: "#070C0A")?.color ?? .black
            dialGradientTop = nil
            dialGradientBottom = nil
            primary = StudioSRGB(hex: "#5CE6A0")?.color ?? .green
            tick = StudioSRGB(hex: "#5CE6A0")?.color ?? .green
            numeral = StudioSRGB(hex: "#8CF2BE")?.color ?? .green
            needle = StudioSRGB(hex: "#9AF5C7")?.color ?? .green
            danger = StudioSRGB(hex: "#FFB347")?.color ?? .orange
            border = StudioSRGB(hex: "#17332A")?.color ?? .green.opacity(0.4)

        case .nagraSilver:
            background = StudioSRGB(hex: "#15171A")?.color ?? .black
            dialFill = StudioSRGB(hex: "#CFD1D5")?.color ?? .gray
            dialGradientTop = StudioSRGB(hex: "#D8D9DC")?.color
            dialGradientBottom = StudioSRGB(hex: "#C6C8CC")?.color
            primary = StudioSRGB(hex: "#F4F5F7")?.color ?? .white
            tick = StudioSRGB(hex: "#141618")?.color ?? .black
            numeral = StudioSRGB(hex: "#141618")?.color ?? .black
            needle = StudioSRGB(hex: "#141618")?.color ?? .black
            danger = StudioSRGB(hex: "#982819")?.color ?? .red
            border = Color.white.opacity(0.22)
        }
        frameDanger = face == .nagraSilver ? StudioSRGB(r: 227, g: 96, b: 79).color : danger
    }
}

struct MobileMeterPanel: View {
    @ObservedObject var controller: MobilePlaybackController
    let face: StudioMeterFace
    var isCovered: Bool = false

    var body: some View {
        MobileTelemetryDisplay(controller: controller, isCovered: isCovered) { frame in
            MobileMeterPanelContent(frame: frame, isPlaying: controller.isPlaying, face: face)
        }
    }
}

struct MobileMeterPanelContent: View {
    let frame: AudioMeterSnapshot
    let isPlaying: Bool
    let face: StudioMeterFace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @ScaledMetric(relativeTo: .footnote) private var readoutSize: CGFloat = 14

    var body: some View {
        let ink = InstrumentInk(face, dark: scheme == .dark)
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
                if !isPlaying { Text("Playback paused").font(.footnote) }
            }
        }
        .padding(12)
        .foregroundStyle(ink.primary)
        .background(ink.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(ink.border, lineWidth: 1 / scale))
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
                .font(.footnote.bold()).foregroundStyle(ink.frameDanger)
                .opacity(over ? 1 : 0).accessibilityHidden(!over)
        }
        .font(.system(size: readoutSize).monospacedDigit())
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func reading(_ value: Float, floor: Float) -> String {
        guard isPlaying else { return "—" }
        return value <= floor ? String(format: "≤%.0f", floor) : shownNumber("%.1f", value)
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
            let faceRect = Path(roundedRect: CGRect(x: 2, y: 2, width: 236, height: 152), cornerRadius: 4)
            if let top = ink.dialGradientTop, let bottom = ink.dialGradientBottom {
                ctx.fill(
                    faceRect,
                    with: .linearGradient(
                        Gradient(colors: [top, bottom]),
                        startPoint: CGPoint(x: 120, y: 2),
                        endPoint: CGPoint(x: 120, y: 154)
                    )
                )
                ctx.stroke(faceRect, with: .color(ink.border), lineWidth: 1)
            } else if ink.dialFill != ink.background {
                ctx.fill(faceRect, with: .color(ink.dialFill))
                ctx.stroke(faceRect, with: .color(ink.border), lineWidth: 1)
                // Etched CRT graticule hairlines for dark laboratory / phosphor scope dials
                var grid = Path()
                for x in stride(from: 40.0, through: 200.0, by: 40.0) {
                    grid.move(to: CGPoint(x: x, y: 4))
                    grid.addLine(to: CGPoint(x: x, y: 152))
                }
                for y in [40.0, 80.0, 120.0] {
                    grid.move(to: CGPoint(x: 4, y: y))
                    grid.addLine(to: CGPoint(x: 236, y: y))
                }
                ctx.stroke(grid, with: .color(ink.border.opacity(0.65)), lineWidth: 0.6)
            }
            for red in [false, true] {
                var arc = Path()
                let start = red ? Dial.angle(0) : -50 * Double.pi / 180
                let end = red ? Dial.angle(3) : Dial.angle(0)
                arc.addArc(center: Dial.pivot, radius: 104, startAngle: .radians(start - .pi / 2),
                           endAngle: .radians(end - .pi / 2), clockwise: false)
                ctx.stroke(arc, with: .color(red ? ink.danger : ink.tick), lineWidth: red ? 3 : 1)
            }
            for tick in -20...3 {
                let major = Self.labels.contains(tick)
                let angle = Dial.angle(Float(tick))
                let tickColor = tick >= 0 ? ink.danger : ink.tick
                let numColor = tick >= 0 ? ink.danger : ink.numeral
                var mark = Path()
                mark.move(to: Dial.point(angle, radius: 104))
                mark.addLine(to: Dial.point(angle, radius: major ? 96 : 100))
                ctx.stroke(mark, with: .color(tickColor), lineWidth: major ? 1.5 : 0.8)
                if major {
                    let title = tick > 0 ? "+\(tick)" : String(tick)
                    let label = Text(verbatim: title).font(.system(size: 11, weight: .semibold)).foregroundColor(numColor)
                    ctx.draw(label, at: Dial.point(angle, radius: 118))
                }
            }
            ctx.draw(Text("VU").font(.system(size: 13, weight: .medium)).foregroundColor(ink.numeral),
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
            let color = vu >= 0 ? ink.danger : ink.needle
            for radius in [108.0, -16] {
                var line = Path()
                line.move(to: Dial.pivot)
                line.addLine(to: Dial.point(angle, radius: radius))
                ctx.stroke(line, with: .color(color), lineWidth: radius > 0 ? 1.25 : 3)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 115, y: 130, width: 10, height: 10)), with: .color(ink.needle))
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
            let position = max(0, min(48, Int(clamped: ceil((held + 60) * 48 / 60)))) - 1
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
