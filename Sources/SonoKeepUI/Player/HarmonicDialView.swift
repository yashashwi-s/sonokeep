import SwiftUI
import SonoKeepCore

// MARK: - Wave L2 Braun Dual-Ring Camelot Tuning Dial ("Crate & Flow")

public struct HarmonicDialView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Optional explicit overrides for standalone rendering, inspection, or snapshot testing.
    public let overrideTrack: Track?
    public let overrideAnalysis: TrackHarmonicAnalysis?
    public let overrideDistribution: [HarmonicKey: Int]?
    public let overrideMeterFace: StudioMeterFace?
    public let compact: Bool

    @State private var isAnalyzingCurrent: Bool = false
    /// How many songs of the library are in each key. Drawing the dial asks for it 48 times.
    @State private var libraryCounts: [HarmonicKey: Int] = [:]
    @State private var compatibleQueueCount = 0

    public init(
        track: Track? = nil,
        analysis: TrackHarmonicAnalysis? = nil,
        distribution: [HarmonicKey: Int]? = nil,
        meterFace: StudioMeterFace? = nil,
        compact: Bool = false
    ) {
        self.overrideTrack = track
        self.overrideAnalysis = analysis
        self.overrideDistribution = distribution
        self.overrideMeterFace = meterFace
        self.compact = compact
    }

    private var activeTrack: Track? {
        overrideTrack ?? appState.currentTrack ?? appState.selectedTracks.first
    }

    private var activeAnalysis: TrackHarmonicAnalysis? {
        if let overrideAnalysis { return overrideAnalysis }
        guard let track = activeTrack else { return nil }
        return appState.harmonicAnalysis(for: track.id)
    }

    private var activeHarmonics: EffectiveHarmonics? {
        activeTrack.map { AppState.effectiveHarmonics(for: $0, analysis: activeAnalysis) }
    }

    private var activeKey: HarmonicKey? {
        activeHarmonics?.key ?? activeAnalysis?.key
    }

    private var activeBPM: Double? {
        activeHarmonics?.bpm ?? activeAnalysis?.bpm
    }

    private var isKeyFromTag: Bool {
        activeHarmonics?.isKeyFromTag == true
    }

    private var distribution: [HarmonicKey: Int] {
        overrideDistribution ?? libraryCounts
    }

    private struct LibraryCountsKey: Equatable {
        let revision: Int
        let songs: Int
        let measured: Int
    }

    private var libraryCountsKey: LibraryCountsKey {
        LibraryCountsKey(revision: appState.libraryDataRevision, songs: appState.allTracks.count, measured: appState.harmonicAnalysesByTrackID.count)
    }

    private struct QueueCountKey: Equatable {
        let key: HarmonicKey?
        let queue: [UUID]
        let library: LibraryCountsKey
    }

    /// The queue can be the whole library, so it is counted away from the main thread.
    private func countCompatibleInQueue() async -> Int {
        guard let activeKey else { return 0 }
        let neighbors = activeKey.compatibleNeighbors
        let queue = appState.queueTrackIDs, analyses = appState.harmonicAnalysesByTrackID
        let library = appState.tracksByID, queued = appState.queueTracksByID
        return await Task.detached(priority: .utility) {
            queue.reduce(0) { count, id in
                guard let track = library[id] ?? queued[id],
                      let key = AppState.effectiveHarmonics(for: track, analysis: analyses[id]).key,
                      neighbors.contains(key) else { return count }
                return count + 1
            }
        }.value
    }

    private var meterFace: StudioMeterFace {
        overrideMeterFace ?? appState.studioAppearance.meterFace
    }

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: appState.studioAppearance.linerTreatment
        ).themed(palette, appState.studioAppearance.linerTreatment)
    }

    private var face: WaveLMeterFaceFinish {
        WaveLMeterFaceFinish.resolved(meterFace: meterFace, surface: surface)
    }

    private var pointerAngleRadians: Double {
        guard let key = activeKey else { return -Double.pi / 2.0 }
        return Self.angleRadians(forCamelotNumber: key.camelotNumber)
    }

    /// 12 sits at 12 o'clock (−π/2); 1..11 advance clockwise every 30°.
    public static func angleRadians(forCamelotNumber number: Int) -> Double {
        let idx = number % 12
        return -Double.pi / 2.0 + Double(idx) * (Double.pi / 6.0)
    }

    private var confidenceWord: String {
        guard let conf = activeAnalysis?.confidence, !isKeyFromTag else { return String(localized: "from tag") }
        if conf >= 0.65 { return String(localized: "high") }
        if conf >= 0.35 { return String(localized: "medium") }
        return String(localized: "low")
    }

    private var combinedAccessibilityLabel: String {
        guard let key = activeKey else {
            return String(localized: "Harmonic Dial. No musical key detected yet.")
        }
        let bpmText = activeBPM.map { String(format: ", %.0f BPM", $0) } ?? ""
        let tuningText = activeAnalysis.map { String(localized: ", reference pitch A equals \(shownNumber("%.1f", $0.referencePitchHz)) hertz") } ?? ""
        return String(localized: "Current key \(key.camelotCode), \(key.standardName), confidence \(confidenceWord)\(bpmText)\(tuningText); \(compatibleQueueCount) compatible tracks in queue.")
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        let dialSize: CGFloat = compact ? 188 : 244

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("HARMONIC DIAL · CAMELOT TUNING")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.7)
                    .foregroundStyle(face.mutedInk)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                if let analysis = activeAnalysis {
                    Text(shownNumber("A = %.1f Hz", analysis.referencePitchHz))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(abs(analysis.tuningCents) >= 10 ? face.pointerInk : face.mutedInk)
                }
            }

            HStack(alignment: .center, spacing: 14) {
                dialCanvas(px: px)
                    .frame(width: dialSize, height: dialSize)
                    .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 1.0), value: activeKey)

                VStack(alignment: .leading, spacing: 6) {
                    if let key = activeKey {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(key.camelotCode)
                                .font(.system(size: compact ? 22 : 28, weight: .bold, design: .monospaced))
                                .foregroundStyle(face.scaleInk)
                            Text(key.openKeyCode)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(face.mutedInk)
                        }
                        Text(key.standardName)
                            .font(.system(size: 14, weight: .medium, design: .serif))
                            .foregroundStyle(face.scaleInk)
                    } else {
                        Text("—")
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .foregroundStyle(face.mutedInk)
                        Text("Key unmeasured")
                            .font(.system(size: 12))
                            .foregroundStyle(face.mutedInk)
                    }

                    if let bpm = activeBPM {
                        Text(String(format: "%.0f BPM", bpm))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(face.scaleInk)
                            .help("Songs faster than 160 BPM are usually measured at half their tempo.")
                    }

                    if let analysis = activeAnalysis {
                        let confPct = Int((analysis.confidence * 100.0).rounded())
                        Text(isKeyFromTag ? "From the file's tag" : "Confidence: \(confidenceWord) (\(confPct)%)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(analysis.confidence < 0.35 && !isKeyFromTag ? face.pointerInk : face.mutedInk)
                            .help(isKeyFromTag
                                ? String(localized: "The measurement was unsure (\(confPct)%), so the key saved in the file is shown.")
                                : String(localized: "How clearly this key stood out from the others."))

                        if let second = analysis.secondKey, !isKeyFromTag {
                            Text("Runner-up: \(second.camelotCode) · \(second.shortName)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(face.mutedInk)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        legendDot(filled: true, text: String(localized: "Compatible"))
                        legendDot(filled: false, text: String(localized: "Clash"))
                    }

                    if let track = activeTrack, overrideAnalysis == nil {
                        HStack(spacing: 6) {
                            Button(activeAnalysis == nil ? "Analyze Key" : "Re-Analyze") {
                                isAnalyzingCurrent = true
                                Task {
                                    let result = await appState.analyzeHarmonicTrack(track, force: activeAnalysis != nil)
                                    isAnalyzingCurrent = false
                                    if result == nil {
                                        appState.showToast(
                                            String(localized: "Could Not Analyze"),
                                            detail: String(localized: "\(track.displayTitle) could not be read."),
                                            isError: true
                                        )
                                    } else if result?.key == nil {
                                        appState.showToast(String(localized: "No Clear Key"), detail: String(localized: "\(track.displayTitle) has no key that could be recognized."))
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(isAnalyzingCurrent)
                            .opacity(isAnalyzingCurrent ? 0 : 1)
                            .overlay {
                                if isAnalyzingCurrent {
                                    ProgressView().controlSize(.mini)
                                }
                            }

                            if !compact {
                                Button(appState.isAnalyzingHarmonicLibrary ? String(localized: "harmonic.scanning", defaultValue: "Scanning…") : String(localized: "Scan Library")) {
                                    appState.analyzeMissingHarmonicTracks()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(appState.isAnalyzingHarmonicLibrary || appState.allTracks.isEmpty)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(face.faceBackground)
        .overlay(Rectangle().strokeBorder(face.bezelStroke, lineWidth: px))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(combinedAccessibilityLabel)
        .task(id: libraryCountsKey) {
            guard overrideDistribution == nil else { return }
            let counts = await appState.libraryHarmonicKeyCounts()
            if !Task.isCancelled { libraryCounts = counts }
        }
        .task(id: QueueCountKey(key: activeKey, queue: appState.queueTrackIDs, library: libraryCountsKey)) {
            let count = await countCompatibleInQueue()
            if !Task.isCancelled { compatibleQueueCount = count }
        }
        .task(id: activeTrack?.id) {
            guard overrideAnalysis == nil, let trackID = activeTrack?.id else { return }
            await appState.loadHarmonicAnalyses(for: [trackID])
        }
    }

    private func legendDot(filled: Bool, text: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(filled ? face.scaleInk : Color.clear)
                .overlay(Circle().strokeBorder(face.scaleInk, lineWidth: 1))
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(face.mutedInk)
        }
    }

    private func dialCanvas(px: CGFloat) -> some View {
        let neighbors = activeKey?.compatibleNeighbors ?? []
        let distribution = self.distribution
        let maxCombinedCount = max(
            1,
            (1...12).map { num in
                let maj = HarmonicKey(camelotNumber: num, isMajor: true)
                let min = HarmonicKey(camelotNumber: num, isMajor: false)
                return (distribution[maj] ?? 0) + (distribution[min] ?? 0)
            }.max() ?? 1
        )
        let pointerRad = pointerAngleRadians

        return Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let tickOuterR = side * 0.485
            let outerR = side * 0.41
            let midR = side * 0.285
            let innerR = side * 0.165
            let step = Double.pi / 6.0 // 30°

            // Concentric machined hairlines
            for r in [outerR, midR, innerR] {
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(face.scaleInk.opacity(0.45)), lineWidth: px)
            }

            // 12 radial dividers & 24 segments (outer = B major, inner = A minor)
            for num in 1...12 {
                let centerAngle = Self.angleRadians(forCamelotNumber: num)
                let startAngle = centerAngle - step * 0.5
                let endAngle = centerAngle + step * 0.5

                // Radial library distribution tick outside the ring (sum of major + minor for that wheel position)
                let majorKey = HarmonicKey(camelotNumber: num, isMajor: true)
                let minorKey = HarmonicKey(camelotNumber: num, isMajor: false)
                let combinedCount = (distribution[majorKey] ?? 0) + (distribution[minorKey] ?? 0)
                if combinedCount > 0 {
                    let frac = min(1.0, Double(combinedCount) / Double(maxCombinedCount))
                    let tickLen = max(3.0, (tickOuterR - outerR - 2) * CGFloat(frac))
                    let cosA = CGFloat(cos(centerAngle))
                    let sinA = CGFloat(sin(centerAngle))
                    var tick = Path()
                    tick.move(to: CGPoint(x: center.x + cosA * (outerR + 2), y: center.y + sinA * (outerR + 2)))
                    tick.addLine(to: CGPoint(x: center.x + cosA * (outerR + 2 + tickLen), y: center.y + sinA * (outerR + 2 + tickLen)))
                    context.stroke(tick, with: .color(face.scaleInk.opacity(0.75)), lineWidth: 1.5)
                }

                // Draw outer major segment (B) and inner minor segment (A)
                drawSegment(
                    &context,
                    center: center,
                    innerR: midR,
                    outerR: outerR,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    key: majorKey,
                    isActive: activeKey == majorKey,
                    isCompatible: neighbors.contains(majorKey),
                    px: px
                )
                drawSegment(
                    &context,
                    center: center,
                    innerR: innerR,
                    outerR: midR,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    key: minorKey,
                    isActive: activeKey == minorKey,
                    isCompatible: neighbors.contains(minorKey),
                    px: px
                )
            }

            // Terracotta Braun pointer needle inside the center well pointing cleanly at the active sector (zero text overlap)
            if activeKey != nil {
                let tipR = max(8.0, innerR - 2.0)
                let cosP = CGFloat(cos(pointerRad))
                let sinP = CGFloat(sin(pointerRad))
                var needle = Path()
                needle.move(to: center)
                needle.addLine(to: CGPoint(x: center.x + cosP * tipR, y: center.y + sinP * tipR))
                context.stroke(needle, with: .color(face.pointerInk), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

                // Crisp radial pointer triangle at the inner bezel edge
                let baseR = max(6.0, tipR - 5.5)
                let perpX = -sinP * 2.6
                let perpY = cosP * 2.6
                var arrow = Path()
                arrow.move(to: CGPoint(x: center.x + cosP * (tipR + 1.0), y: center.y + sinP * (tipR + 1.0)))
                arrow.addLine(to: CGPoint(x: center.x + cosP * baseR + perpX, y: center.y + sinP * baseR + perpY))
                arrow.addLine(to: CGPoint(x: center.x + cosP * baseR - perpX, y: center.y + sinP * baseR - perpY))
                arrow.closeSubpath()
                context.fill(arrow, with: .color(face.pointerInk))
            }

            // Center machined cap
            let hubR: CGFloat = 5.5
            let hubRect = CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2)
            context.fill(Path(ellipseIn: hubRect), with: .color(face.pointerInk))
            context.stroke(Path(ellipseIn: hubRect), with: .color(face.faceBackground), lineWidth: 1.0)
        }
    }

    private func drawSegment(
        _ context: inout GraphicsContext,
        center: CGPoint,
        innerR: CGFloat,
        outerR: CGFloat,
        startAngle: Double,
        endAngle: Double,
        key: HarmonicKey,
        isActive: Bool,
        isCompatible: Bool,
        px: CGFloat
    ) {
        var arc = Path()
        arc.addArc(center: center, radius: outerR, startAngle: .radians(startAngle), endAngle: .radians(endAngle), clockwise: false)
        arc.addArc(center: center, radius: innerR, startAngle: .radians(endAngle), endAngle: .radians(startAngle), clockwise: true)
        arc.closeSubpath()

        // Shape/fill encodes compatibility (solid ink fill for compatible neighbors, hollow outline for clashes)
        if isActive {
            context.fill(arc, with: .color(face.pointerInk))
        } else if isCompatible {
            context.fill(arc, with: .color(face.scaleInk.opacity(0.84)))
        }
        context.stroke(arc, with: .color(face.scaleInk.opacity(0.45)), lineWidth: px)

        let midAngle = (startAngle + endAngle) * 0.5
        let labelR = (innerR + outerR) * 0.5
        let labelPos = CGPoint(x: center.x + CGFloat(cos(midAngle)) * labelR, y: center.y + CGFloat(sin(midAngle)) * labelR)
        let textColor: Color = (isActive || isCompatible) ? face.faceBackground : face.mutedInk
        context.draw(
            Text(verbatim: key.camelotCode)
                .font(.system(size: compact ? 7.5 : 9.0, weight: isActive ? .bold : .semibold, design: .monospaced))
                .foregroundColor(textColor),
            at: labelPos
        )
    }
}
