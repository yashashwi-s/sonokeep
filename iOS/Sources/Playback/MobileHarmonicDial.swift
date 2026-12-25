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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var analysesByTrackID: [UUID: TrackHarmonicAnalysis] = [:]
    @State private var analysesRevision: UInt64 = 0
    @State private var cachedKeyCounts: [HarmonicKey: Int] = [:]
    @State private var cachedCompatibleTracks: [(track: Track, transition: HarmonicTransition)] = []
    @State private var recomputeTask: Task<Void, Never>?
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

    /// Always read for the song on screen: a scan or a measurement can outlast the song it began with.
    private var currentAnalysis: TrackHarmonicAnalysis? {
        track.flatMap { analysesByTrackID[$0.id] }
    }

    private var activeKey: HarmonicKey? {
        guard let track else { return currentAnalysis?.key }
        return EffectiveHarmonics(track: track, analysis: currentAnalysis).key
    }

    private var isKeyFromTag: Bool {
        track.map { EffectiveHarmonics(track: $0, analysis: currentAnalysis).isKeyFromTag } ?? false
    }

    private var effectiveFocusKey: HarmonicKey? {
        selectedFilterKey ?? activeKey
    }

    private struct RecomputeTrigger: Equatable {
        let trackID: UUID?
        let focusKey: HarmonicKey?
        let analysesRevision: UInt64
        let trackCount: Int
        let hasCurrentAnalysis: Bool
    }

    private var recomputeTrigger: RecomputeTrigger {
        RecomputeTrigger(
            trackID: track?.id,
            focusKey: effectiveFocusKey,
            analysesRevision: analysesRevision,
            trackCount: store.tracks.count,
            hasCurrentAnalysis: currentAnalysis != nil
        )
    }

    private var dialAccessibilitySummary: String {
        guard let key = effectiveFocusKey else {
            return String(localized: "Harmonic dial, no musical key detected yet")
        }
        let confText: String
        if let analysis = currentAnalysis, !isKeyFromTag {
            confText = confidenceDescription(analysis.confidence)
        } else {
            confText = String(localized: "from tag")
        }
        return String(localized: "Current key \(key.camelotCode), \(key.standardName), confidence \(confText); \(cachedCompatibleTracks.count) compatible tracks")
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
        .onChange(of: recomputeTrigger, initial: true) { _, _ in
            scheduleOffMainRecompute()
        }
        .onChange(of: scenePhase) { _, next in
            // Control Center or a call banner only makes the page inactive; the scan goes on.
            if next == .background && isScanningLibrary {
                scanTask?.cancel()
                scanTask = nil
                isScanningLibrary = false
                statusMessage = String(localized: "Paused while in background.")
            }
        }
        .onDisappear {
            recomputeTask?.cancel()
            recomputeTask = nil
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
                if isScanningLibrary {
                    ProgressView(value: Double(min(scanCompleted, scanTotal)), total: Double(max(1, scanTotal)))
                        .tint(dialPrimaryInk)
                }

                meterFacePickerRow
            }

            playsWellNextSection
        }
    }

    // MARK: - Dual-Ring Braun Camelot Tuning Dial

    private var dialPlate: some View {
        let counts = cachedKeyCounts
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
                                : (isCompatible ? dialPrimaryInk : dialSecondaryInk)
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
                    SpatialTapGesture()
                        .onEnded { value in
                            let dx = value.location.x - center.x
                            let dy = value.location.y - center.y
                            let dist = hypot(dx, dy)
                            guard dist >= innerR && dist <= outerR + 12 else {
                                if dist < innerR {
                                    selectedFilterKey = nil
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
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
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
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
                    Text(focus?.shortName ?? String(localized: "Unset"))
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
        .accessibilityAdjustableAction { direction in
            let keys = (1...12).flatMap {
                [HarmonicKey(camelotNumber: $0, isMajor: false), HarmonicKey(camelotNumber: $0, isMajor: true)]
            }
            let step = direction == .increment ? 1 : keys.count - 1
            let start = effectiveFocusKey.flatMap { keys.firstIndex(of: $0) } ?? 0
            selectedFilterKey = keys[(start + step) % keys.count]
        }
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
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }

            HStack(spacing: 12) {
                if let analysis = currentAnalysis {
                    Text(String(format: "A = %.0f Hz", analysis.referencePitchHz))
                    if let bpm = track.map({ EffectiveHarmonics(track: $0, analysis: analysis).bpm }) ?? analysis.bpm {
                        Text("\(Int(clamped: bpm.rounded())) BPM")
                    }
                    if isKeyFromTag {
                        Text("Tag metadata")
                    } else {
                        Text("Conf. \(confidenceDescription(analysis.confidence))")
                        if analysis.confidence < 0.45, let runnerUp = analysis.secondKey {
                            Text("or \(runnerUp.camelotCode)")
                                .foregroundStyle(palette.terracottaLow.color)
                        }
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
                    .contentShape(Rectangle())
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
                    statusMessage = String(localized: "Stopped before the end.")
                } label: {
                    Text("Stop (\(scanCompleted)/\(scanTotal))")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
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
                        .contentShape(Rectangle())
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
        let allMatches = cachedCompatibleTracks
        let matches = Array(allMatches.prefix(embedded ? 8 : 25))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PLAYS WELL NEXT")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(dialSecondaryInk)
                Spacer()
                Text("\(allMatches.count)")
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
                                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                            } label: {
                                Image(systemName: "text.insert")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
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

    private func scheduleOffMainRecompute() {
        recomputeTask?.cancel()
        let tracks = store.tracks
        let analyses = analysesByTrackID
        let anchorKey = effectiveFocusKey
        let currentTrack = track
        let currentAnal = currentAnalysis

        recomputeTask = Task.detached(priority: .userInitiated) {
            var counts: [HarmonicKey: Int] = [:]
            for t in tracks {
                if Task.isCancelled { return }
                if let key = EffectiveHarmonics(track: t, analysis: analyses[t.id]).key {
                    counts[key, default: 0] += 1
                }
            }

            var matches: [(track: Track, transition: HarmonicTransition)] = []
            if let anchorKey {
                let anchor = currentTrack.map { EffectiveHarmonics(track: $0, analysis: currentAnal) }
                let anchorProfile = HarmonicTrackProfile(
                    trackID: currentTrack?.id ?? UUID(),
                    key: anchorKey,
                    keyConfidence: anchor?.keyConfidence ?? 1.0,
                    tuningCents: currentAnal?.tuningCents ?? 0,
                    bpm: anchor?.bpm,
                    bpmConfidence: anchor?.bpmConfidence ?? 1.0
                )
                let compatibleSet = anchorKey.compatibleNeighbors
                let currentID = currentTrack?.id
                for candidate in tracks where candidate.id != currentID && !candidate.isOffline {
                    if Task.isCancelled { return }
                    let profile = HarmonicTrackProfile(track: candidate, analysis: analyses[candidate.id])
                    guard let candidateKey = profile.key, compatibleSet.contains(candidateKey) else { continue }
                    let transition = HarmonicFlowPlanner.transition(from: anchorProfile, to: profile)
                    matches.append((candidate, transition))
                }
                matches.sort { lhs, rhs in
                    if abs(lhs.transition.score - rhs.transition.score) > 1e-4 {
                        return lhs.transition.score > rhs.transition.score
                    }
                    return lhs.track.displayTitle.localizedCaseInsensitiveCompare(rhs.track.displayTitle) == .orderedAscending
                }
            }

            guard !Task.isCancelled else { return }
            let finalCounts = counts
            let finalMatches = matches
            await MainActor.run {
                self.cachedKeyCounts = finalCounts
                self.cachedCompatibleTracks = finalMatches
            }
        }
    }

    private func reloadAnalyses() async {
        let ids = store.tracks.map(\.id)
        if let map = try? await store.database.fetchHarmonicAnalyses(trackIDs: ids) {
            analysesByTrackID = map
            analysesRevision &+= 1
        }
        if let track, analysesByTrackID[track.id] == nil,
           let measured = try? await store.database.fetchHarmonicAnalysis(trackID: track.id) {
            analysesByTrackID[track.id] = measured
            analysesRevision &+= 1
        }
        await updateMissingCount()
    }

    /// The songs that "Analyze Library" can do something about. DSD songs can't be analyzed here.
    nonisolated static func songsToAnalyze(in tracks: [Track], known: [UUID: TrackHarmonicAnalysis]) -> [Track] {
        tracks.filter { track in
            guard !track.isOffline, !track.isCorrupt, !track.format.isDSD else { return false }
            guard let analysis = known[track.id] else { return true }
            return analysis.analyzerVersion < TrackHarmonicAnalysis.currentAnalyzerVersion
        }
    }

    private func updateMissingCount() async {
        let tracks = store.tracks
        let known = analysesByTrackID
        let count = await Task.detached(priority: .userInitiated) {
            Self.songsToAnalyze(in: tracks, known: known).count
        }.value
        guard !Task.isCancelled else { return }
        missingCount = count
    }

    private func analyzeSingleTrack(_ target: Track) async {
        isAnalyzingTrack = true
        statusMessage = nil
        defer { isAnalyzingTrack = false }
        do {
            let result = try await HarmonicKeyAnalyzer().analyze(track: target)
            try await store.database.upsertHarmonicAnalysis(result)
            analysesByTrackID[target.id] = result
            analysesRevision &+= 1
            await updateMissingCount()
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } catch {
            statusMessage = error.plainText
        }
    }

    private func startLibraryHarmonicScan() {
        scanTask?.cancel()
        statusMessage = nil

        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            statusMessage = String(localized: "Paused in Low Power Mode.")
            return
        }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            statusMessage = String(localized: "Paused to keep your device cool.")
            return
        }

        let candidates = Self.songsToAnalyze(in: store.tracks, known: analysesByTrackID)
        guard !candidates.isEmpty else { return }

        isScanningLibrary = true
        scanCompleted = 0
        scanTotal = candidates.count
        let db = store.database

        scanTask = Task(priority: .background) {
            let analyzer = HarmonicKeyAnalyzer()
            var done = 0
            var measured = 0
            var pausedByDevice = false
            var pendingBatch: [UUID: TrackHarmonicAnalysis] = [:]
            var lastFlushTime = ContinuousClock.now

            func flushBatchIfNeeded(force: Bool) async {
                let elapsed = lastFlushTime.duration(to: .now)
                let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
                guard force || pendingBatch.count >= 10 || elapsedSec >= 0.6 else { return }
                let batch = pendingBatch
                pendingBatch.removeAll(keepingCapacity: true)
                lastFlushTime = .now
                let doneSnapshot = done
                await MainActor.run {
                    if !batch.isEmpty {
                        self.analysesByTrackID.merge(batch) { _, newer in newer }
                        self.analysesRevision &+= 1
                    }
                    self.scanCompleted = doneSnapshot
                }
            }

            for item in candidates {
                guard !Task.isCancelled else { break }
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    await flushBatchIfNeeded(force: true)
                    await MainActor.run {
                        self.statusMessage = String(localized: "Paused automatically in Low Power Mode.")
                        self.isScanningLibrary = false
                    }
                    pausedByDevice = true
                    break
                }
                let state = ProcessInfo.processInfo.thermalState
                if state == .serious || state == .critical {
                    await flushBatchIfNeeded(force: true)
                    await MainActor.run {
                        self.statusMessage = String(localized: "Paused automatically due to device thermal state.")
                        self.isScanningLibrary = false
                    }
                    pausedByDevice = true
                    break
                }
                if let result = try? await analyzer.analyze(track: item) {
                    try? await db.upsertHarmonicAnalysis(result)
                    pendingBatch[item.id] = result
                    measured += 1
                }
                done += 1
                await flushBatchIfNeeded(force: false)
            }
            await flushBatchIfNeeded(force: true)
            // A cancelled scan must not touch the state of the scan that may have replaced it.
            guard !Task.isCancelled else { return }
            await reloadAnalyses()
            let summary = pausedByDevice ? nil : String(localized: "\(measured) of \(candidates.count) songs")
            await MainActor.run {
                self.isScanningLibrary = false
                if let summary { self.statusMessage = String(localized: "Finished: \(summary)") }
            }
        }
    }

    private func confidenceDescription(_ confidence: Double) -> String {
        if confidence >= 0.65 { return String(localized: "high") }
        if confidence >= 0.35 { return String(localized: "medium") }
        return String(localized: "low")
    }

    private func gradeColor(_ grade: HarmonicTransitionGrade) -> Color {
        switch grade {
        case .smooth: return palette.celadonHigh.color
        case .workable: return palette.terracottaLow.color
        case .clash: return palette.oxblood.color
        }
    }
}
