import SonoKeepAudio
import SonoKeepCore
import SwiftUI

/// Wave L2 Braun Dual-Ring Camelot Tuning Dial (`12B` outer major ring / `12A` inner minor ring),
/// tuning-cents reference readout (`A = 438 Hz`), library harmonic counts, and "Plays Well Next".
public struct MobileHarmonicDial: View {
    public let track: Track?
    @ObservedObject private var store: MobileLibraryStore
    private let explicitPlayback: MobilePlaybackController?
    public let embedded: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss

    @State private var currentAnalysis: TrackHarmonicAnalysis?
    @State private var analysesByTrackID: [UUID: TrackHarmonicAnalysis] = [:]
    @State private var selectedFilterKey: HarmonicKey?
    @State private var isAnalyzingTrack: Bool = false
    @State private var isScanningLibrary: Bool = false
    @State private var scanCompleted: Int = 0
    @State private var scanTotal: Int = 0
    @State private var missingCount: Int = 0
    @State private var statusMessage: String?
    @State private var scanTask: Task<Void, Never>?

    public init(
        track: Track?,
        store: MobileLibraryStore,
        playback: MobilePlaybackController? = nil,
        embedded: Bool = false
    ) {
        self.track = track
        self.store = store
        self.explicitPlayback = playback
        self.embedded = embedded
    }

    private var playback: MobilePlaybackController? {
        explicitPlayback ?? studio.playback
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var activeKey: HarmonicKey? {
        if let analyzed = currentAnalysis?.key { return analyzed }
        return track?.musicalKey.flatMap(HarmonicKey.parse)
    }

    private var effectiveFocusKey: HarmonicKey? {
        selectedFilterKey ?? activeKey
    }

    private var keyCounts: [HarmonicKey: Int] {
        var counts: [HarmonicKey: Int] = [:]
        for t in store.tracks {
            if let key = resolvedKey(for: t) {
                counts[key, default: 0] += 1
            }
        }
        return counts
    }

    private var compatibleTracks: [(track: Track, transition: HarmonicTransition)] {
        guard let anchorKey = effectiveFocusKey else { return [] }
        let anchorProfile = HarmonicTrackProfile(
            trackID: track?.id ?? UUID(),
            key: anchorKey,
            keyConfidence: currentAnalysis?.confidence ?? 1.0,
            tuningCents: currentAnalysis?.tuningCents ?? 0,
            bpm: currentAnalysis?.bpm ?? track?.bpm.map(Double.init),
            bpmConfidence: currentAnalysis?.bpmConfidence ?? 1.0
        )
        let compatibleSet = anchorKey.compatibleNeighbors
        let currentID = track?.id

        var matches: [(track: Track, transition: HarmonicTransition)] = []
        for candidate in store.tracks where candidate.id != currentID && !candidate.isOffline {
            guard let candidateKey = resolvedKey(for: candidate),
                  compatibleSet.contains(candidateKey) else { continue }
            let profile = harmonicProfile(for: candidate)
            let transition = HarmonicFlowPlanner.transition(from: anchorProfile, to: profile)
            matches.append((candidate, transition))
        }
        return matches.sorted { lhs, rhs in
            if abs(lhs.transition.score - rhs.transition.score) > 1e-4 {
                return lhs.transition.score > rhs.transition.score
            }
            return lhs.track.displayTitle.localizedCaseInsensitiveCompare(rhs.track.displayTitle) == .orderedAscending
        }
    }

    private var dialAccessibilitySummary: String {
        guard let key = effectiveFocusKey else {
            return "Harmonic dial, no musical key detected yet"
        }
        let confText: String
        if let analysis = currentAnalysis {
            confText = confidenceDescription(analysis.confidence)
        } else {
            confText = "from tag"
        }
        return "Current key \(key.camelotCode), \(key.standardName), confidence \(confText); \(compatibleTracks.count) compatible tracks"
    }

    public var body: some View {
        Group {
            if embedded {
                dialContent
            } else {
                NavigationStack {
                    ScrollView {
                        dialContent
                            .padding(16)
                    }
                    .background(dialSurfacePaper.ignoresSafeArea())
                    .navigationTitle("Harmonic Dial")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                                .frame(minHeight: 44)
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        MobilePreviewBar()
                    }
                }
            }
        }
        .foregroundStyle(dialPrimaryInk)
        .task(id: track?.id) {
            await reloadAnalyses()
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
            isScanningLibrary = false
        }
    }

    private var dialContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            dialPlate

            technicalReadoutStrip

            if !embedded {
                analysisActionRow

                meterFacePickerRow
            }

            playsWellNextSection
        }
    }

    // MARK: - Dual-Ring Braun Camelot Tuning Dial

    private var dialPlate: some View {
        let counts = keyCounts
        let maxCount = max(1, counts.values.max() ?? 1)
        let focus = effectiveFocusKey
        let compatible = focus?.compatibleNeighbors ?? []
        let pointerAngle = pointerAngleDegrees(for: focus)

        return GeometryReader { geo in
            let side = min(geo.size.width, embedded ? 256 : 310)
            let center = CGPoint(x: geo.size.width * 0.5, y: side * 0.5)
            let outerR = side * 0.42
            let midR = side * 0.30
            let innerR = side * 0.17
            let tickOuterMax = side * 0.485

            ZStack {
                Canvas { ctx, _ in
                    // Concentric dial rings
                    for r in [outerR, midR, innerR] {
                        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(dialSecondaryInk.opacity(0.45)), lineWidth: hairline)
                    }

                    // 12 Camelot positions (12 at top, 1..11 clockwise)
                    for number in 1...12 {
                        let startDeg = sectorStartAngle(for: number)
                        let endDeg = startDeg + 30.0
                        let midRad = (startDeg + 15.0) * .pi / 180.0

                        // Major (B, outer ring) & Minor (A, inner ring)
                        for isMajor in [true, false] {
                            let key = HarmonicKey(camelotNumber: number, isMajor: isMajor)
                            let rOut = isMajor ? outerR : midR
                            let rIn = isMajor ? midR : innerR
                            let sector = annularSectorPath(
                                center: center,
                                innerRadius: rIn,
                                outerRadius: rOut,
                                startDegrees: startDeg,
                                endDegrees: endDeg
                            )

                            let isExact = (key == focus)
                            let isCompatible = compatible.contains(key)

                            if isExact {
                                ctx.fill(sector, with: .color(palette.terracottaLow.color))
                            } else if isCompatible {
                                let fillAlpha: Double = differentiateWithoutColor ? 0.34 : 0.24
                                ctx.fill(sector, with: .color(palette.celadonHigh.color.opacity(fillAlpha)))
                            }
                            // Clashes remain hollow outlines only (zero fill)
                            let strokeColor = isCompatible ? dialPrimaryInk.opacity(0.75) : dialSecondaryInk.opacity(0.35)
                            ctx.stroke(sector, with: .color(strokeColor), lineWidth: isExact ? 1.2 : hairline)

                            // Sector label (tabular Camelot code)
                            let labelR = (rIn + rOut) * 0.5
                            let lx = center.x + CGFloat(cos(midRad)) * labelR
                            let ly = center.y + CGFloat(sin(midRad)) * labelR
                            let textColor: Color = isExact
                                ? dialSurfacePaper
                                : (isCompatible ? dialPrimaryInk : dialSecondaryInk.opacity(0.72))
                            let label = Text(key.camelotCode)
                                .font(.system(size: isMajor ? 10.5 : 9.5, weight: isExact ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(textColor)
                            ctx.draw(label, at: CGPoint(x: lx, y: ly), anchor: .center)
                        }

                        // Radial library-count tick outside outer ring
                        let sectorTotal = (counts[HarmonicKey(camelotNumber: number, isMajor: true)] ?? 0)
                            + (counts[HarmonicKey(camelotNumber: number, isMajor: false)] ?? 0)
                        if sectorTotal > 0 {
                            let frac = min(1.0, Double(sectorTotal) / Double(maxCount))
                            let len = (tickOuterMax - outerR - 3) * CGFloat(max(0.2, frac))
                            let x0 = center.x + CGFloat(cos(midRad)) * (outerR + 3)
                            let y0 = center.y + CGFloat(sin(midRad)) * (outerR + 3)
                            let x1 = center.x + CGFloat(cos(midRad)) * (outerR + 3 + len)
                            let y1 = center.y + CGFloat(sin(midRad)) * (outerR + 3 + len)
                            var tick = Path()
                            tick.move(to: CGPoint(x: x0, y: y0))
                            tick.addLine(to: CGPoint(x: x1, y: y1))
                            ctx.stroke(tick, with: .color(dialPrimaryInk.opacity(0.7)), lineWidth: 2.0)
                        }
                    }
                }
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            let dx = value.location.x - center.x
                            let dy = value.location.y - center.y
                            let dist = hypot(dx, dy)
                            guard dist >= innerR && dist <= outerR + 12 else {
                                if dist < innerR {
                                    selectedFilterKey = nil
                                    MobileHaptics.selectionConfirmed()
                                }
                                return
                            }
                            let isMajor = dist >= midR
                            var deg = atan2(dy, dx) * 180.0 / .pi + 90.0
                            if deg < 0 { deg += 360.0 }
                            let rawSlot = Int(((deg + 15.0).truncatingRemainder(dividingBy: 360.0)) / 30.0)
                            let number = rawSlot == 0 ? 12 : rawSlot
                            let tapped = HarmonicKey(camelotNumber: number, isMajor: isMajor)
                            selectedFilterKey = (selectedFilterKey == tapped) ? nil : tapped
                            MobileHaptics.selectionConfirmed()
                        }
                )

                // Terracotta tuning pointer tick at the center hub bezel (never obscures sector text)
                if focus != nil {
                    let bezelTipOffset = innerR * 0.96
                    Capsule()
                        .fill(palette.terracottaLow.color)
                        .frame(width: 3.0, height: 8.0)
                        .offset(y: -bezelTipOffset)
                        .rotationEffect(.degrees(pointerAngle))
                        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 1.0), value: pointerAngle)
                        .position(center)
                        .allowsHitTesting(false)
                }

                // Center readout hub
                VStack(spacing: 1) {
                    Text(focus?.camelotCode ?? "—")
                        .font(.system(embedded ? .headline : .title3, design: .monospaced, weight: .bold))
                        .monospacedDigit()
                    Text(focus?.shortName ?? "Unset")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(dialSecondaryInk)
                }
                .frame(width: innerR * 1.85, height: innerR * 1.85)
                .background(dialSurfacePaper, in: Circle())
                .overlay(Circle().stroke(dialSecondaryInk.opacity(0.45), lineWidth: hairline))
                .position(center)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
            .frame(height: side)
        }
        .frame(height: embedded ? 256 : 310)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dialAccessibilitySummary)
    }

    // MARK: - Technical Readout & Actions

    private var technicalReadoutStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let key = effectiveFocusKey {
                    Text("\(key.camelotCode) · \(key.standardName)")
                        .font(.system(.headline, design: .serif, weight: .semibold))
                } else {
                    Text("Key Not Measured")
                        .font(.system(.headline, design: .serif, weight: .semibold))
                }
                Spacer()
                if selectedFilterKey != nil {
                    Button("Reset") {
                        selectedFilterKey = nil
                    }
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .frame(minHeight: 36)
                }
            }

            HStack(spacing: 12) {
                if let analysis = currentAnalysis {
                    Text(String(format: "A = %.0f Hz", analysis.referencePitchHz))
                    if let bpm = analysis.bpm {
                        Text("\(Int(bpm.rounded())) BPM")
                    }
                    Text("Conf. \(confidenceDescription(analysis.confidence))")
                    if analysis.confidence < 0.45, let runnerUp = analysis.secondKey {
                        Text("or \(runnerUp.camelotCode)")
                            .foregroundStyle(palette.terracottaLow.color)
                    }
                } else if let track {
                    if let bpm = track.bpm, bpm > 0 {
                        Text("\(bpm) BPM")
                    }
                    Text(track.musicalKey != nil ? "Tag metadata" : "Not analyzed yet")
                }
            }
            .font(.system(.caption, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(dialSecondaryInk)

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(palette.terracottaLow.color)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(dialSecondaryInk.opacity(0.4), lineWidth: hairline)
        )
    }

    private var analysisActionRow: some View {
        HStack(spacing: 10) {
            if let track, !track.format.isDSD {
                Button {
                    Task { await analyzeSingleTrack(track) }
                } label: {
                    HStack(spacing: 6) {
                        if isAnalyzingTrack { ProgressView().controlSize(.small) }
                        Text(currentAnalysis == nil ? "Analyze Track" : "Re-Analyze")
                    }
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(dialPrimaryInk.opacity(0.6), lineWidth: hairline))
                }
                .buttonStyle(.plain)
                .disabled(isAnalyzingTrack)
            }

            if isScanningLibrary {
                Button {
                    scanTask?.cancel()
                    scanTask = nil
                    isScanningLibrary = false
                } label: {
                    Text("Stop (\(scanCompleted)/\(scanTotal))")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.oxblood.color, lineWidth: hairline))
                }
                .buttonStyle(.plain)
            } else if missingCount > 0 {
                Button {
                    startLibraryHarmonicScan()
                } label: {
                    Text("Analyze Library (\(missingCount))")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(dialSecondaryInk.opacity(0.6), lineWidth: hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var meterFacePickerRow: some View {
        HStack {
            Text("Dial Face")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(dialSecondaryInk)
            Spacer()
            Picker("Dial Face", selection: studio.listeningChoice(\.meterFace)) {
                ForEach(StudioMeterFace.allCases) { face in
                    Text(face.displayName).tag(face)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
        }
    }

    // MARK: - Plays Well Next

    private var playsWellNextSection: some View {
        let matches = Array(compatibleTracks.prefix(embedded ? 8 : 25))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PLAYS WELL NEXT")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(dialSecondaryInk)
                Spacer()
                Text("\(compatibleTracks.count)")
                    .font(.system(.caption2, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(dialSecondaryInk)
            }

            if matches.isEmpty {
                Text("Analyze tracks or pick a sector on the dial to see harmonically compatible songs from your library.")
                    .font(.caption)
                    .foregroundStyle(dialSecondaryInk)
                    .padding(.vertical, 6)
            } else {
                ForEach(matches, id: \.track.id) { item in
                    HStack(spacing: 10) {
                        Text(item.transition.grade.glyph)
                            .font(.system(.subheadline, design: .monospaced, weight: .bold))
                            .foregroundStyle(gradeColor(item.transition.grade))
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.track.displayTitle)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text("\(item.track.artistDisplay) · \(item.transition.reason)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(dialSecondaryInk)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        if let playback {
                            Button {
                                playback.enqueueNext([item.track])
                                MobileHaptics.queueAdded()
                            } label: {
                                Image(systemName: "text.insert")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(item.track.displayTitle) next")
                        }
                    }
                    .frame(minHeight: 44)

                    Rectangle()
                        .fill(dialSecondaryInk.opacity(0.25))
                        .frame(height: hairline)
                }
            }
        }
    }

    // MARK: - Meter Face Palette Mapping

    private var dialSurfacePaper: Color {
        switch studio.value.look.meterFace {
        case .standard: return palette.instrumentPaper.color
        case .precisionIvory: return (StudioSRGB(hex: "#F4EFE1") ?? palette.instrumentPaper).color
        case .blackLaboratory, .sapphireGlass, .phosphorScope: return (StudioSRGB(hex: "#16181A") ?? palette.instrumentPaper).color
        case .anodizedSilver, .nagraSilver: return (StudioSRGB(hex: "#E6E8EA") ?? palette.instrumentPaper).color
        }
    }

    private var dialPrimaryInk: Color {
        switch studio.value.look.meterFace {
        case .standard: return palette.primaryInk.color
        case .precisionIvory, .anodizedSilver, .nagraSilver: return (StudioSRGB(hex: "#1C1E1C") ?? palette.primaryInk).color
        case .blackLaboratory: return (StudioSRGB(hex: "#F3EFE6") ?? palette.primaryInk).color
        case .sapphireGlass: return (StudioSRGB(hex: "#B8D7F2") ?? palette.primaryInk).color
        case .phosphorScope: return (StudioSRGB(hex: "#9CE0B4") ?? palette.primaryInk).color
        }
    }

    private var dialSecondaryInk: Color {
        switch studio.value.look.meterFace {
        case .standard: return palette.secondaryInk.color
        case .precisionIvory, .anodizedSilver, .nagraSilver: return (StudioSRGB(hex: "#585B55") ?? palette.secondaryInk).color
        case .blackLaboratory, .sapphireGlass, .phosphorScope: return (StudioSRGB(hex: "#9DA4A8") ?? palette.secondaryInk).color
        }
    }

    // MARK: - Geometry & Data Helpers

    private func sectorStartAngle(for camelotNumber: Int) -> Double {
        let clockSlot = camelotNumber % 12 // 12 -> 0 (top), 1 -> 1 (30 deg clockwise)
        return Double(clockSlot) * 30.0 - 105.0
    }

    private func pointerAngleDegrees(for key: HarmonicKey?) -> Double {
        guard let key else { return 0 }
        return Double(key.camelotNumber % 12) * 30.0
    }

    private func annularSectorPath(
        center: CGPoint,
        innerRadius: CGFloat,
        outerRadius: CGFloat,
        startDegrees: Double,
        endDegrees: Double
    ) -> Path {
        var path = Path()
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .degrees(startDegrees),
            endAngle: .degrees(endDegrees),
            clockwise: false
        )
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: .degrees(endDegrees),
            endAngle: .degrees(startDegrees),
            clockwise: true
        )
        path.closeSubpath()
        return path
    }

    private func resolvedKey(for t: Track) -> HarmonicKey? {
        if let analyzed = analysesByTrackID[t.id]?.key {
            return analyzed
        }
        return t.musicalKey.flatMap(HarmonicKey.parse)
    }

    private func harmonicProfile(for t: Track) -> HarmonicTrackProfile {
        if let analysis = analysesByTrackID[t.id] {
            return HarmonicTrackProfile(analysis: analysis)
        }
        return HarmonicTrackProfile(track: t)
    }

    private func confidenceDescription(_ confidence: Double) -> String {
        if confidence >= 0.65 { return "high" }
        if confidence >= 0.35 { return "medium" }
        return "low"
    }

    private func gradeColor(_ grade: HarmonicTransitionGrade) -> Color {
        switch grade {
        case .smooth: return palette.celadonHigh.color
        case .workable: return palette.terracottaLow.color
        case .clash: return palette.oxblood.color
        }
    }

    private func reloadAnalyses() async {
        let ids = store.tracks.map(\.id)
        if let map = try? await store.database.fetchHarmonicAnalyses(trackIDs: ids) {
            analysesByTrackID = map
        }
        if let track {
            if let cached = analysesByTrackID[track.id] {
                currentAnalysis = cached
            } else {
                currentAnalysis = try? await store.database.fetchHarmonicAnalysis(trackID: track.id)
            }
        } else {
            currentAnalysis = nil
        }
        missingCount = (try? await store.database.countTracksMissingHarmonicAnalysis()) ?? 0
    }

    private func analyzeSingleTrack(_ target: Track) async {
        isAnalyzingTrack = true
        statusMessage = nil
        defer { isAnalyzingTrack = false }
        do {
            let result = try await HarmonicKeyAnalyzer().analyze(track: target)
            try await store.database.upsertHarmonicAnalysis(result)
            analysesByTrackID[target.id] = result
            if track?.id == target.id {
                currentAnalysis = result
            }
            missingCount = (try? await store.database.countTracksMissingHarmonicAnalysis()) ?? 0
            MobileHaptics.selectionConfirmed()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func startLibraryHarmonicScan() {
        scanTask?.cancel()
        statusMessage = nil

        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            statusMessage = "Paused in Low Power Mode."
            return
        }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            statusMessage = "Paused to keep your device cool."
            return
        }

        let candidates = store.tracks.filter { !$0.isOffline && !$0.format.isDSD && analysesByTrackID[$0.id] == nil }
        guard !candidates.isEmpty else { return }

        isScanningLibrary = true
        scanCompleted = 0
        scanTotal = candidates.count
        let db = store.database

        scanTask = Task(priority: .background) {
            let analyzer = HarmonicKeyAnalyzer()
            var done = 0
            for item in candidates {
                guard !Task.isCancelled else { break }
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    await MainActor.run {
                        self.statusMessage = "Paused automatically in Low Power Mode."
                        self.isScanningLibrary = false
                    }
                    break
                }
                let state = ProcessInfo.processInfo.thermalState
                if state == .serious || state == .critical {
                    await MainActor.run {
                        self.statusMessage = "Paused automatically due to device thermal state."
                        self.isScanningLibrary = false
                    }
                    break
                }
                if let result = try? await analyzer.analyze(track: item) {
                    try? await db.upsertHarmonicAnalysis(result)
                    await MainActor.run {
                        self.analysesByTrackID[item.id] = result
                        if self.track?.id == item.id {
                            self.currentAnalysis = result
                        }
                    }
                }
                done += 1
                let countSnapshot = done
                await MainActor.run {
                    self.scanCompleted = countSnapshot
                }
            }
            await reloadAnalyses()
            await MainActor.run {
                self.isScanningLibrary = false
            }
        }
    }
}
