import SwiftUI
import SonoKeepCore

// MARK: - Wave L2 Horizontal Harmonic Flow Strip ("Crate & Flow")

public struct FlowStripView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    /// Optional explicit tracks for previews or snapshot testing; defaults to active queue tracks.
    public let overrideTracks: [Track]?
    public let isSnapshotMode: Bool
    /// For tests: called with the place of every column that is built.
    var columnBuilt: ((Int) -> Void)? = nil

    @State private var shape: HarmonicFlowShape = .arc
    /// The place in the queue of the song before the chosen mark. The part of the queue shown here moves on with the music.
    @State private var selectedPlace: Int? = nil
    @State private var isArrangingFlow: Bool = false

    public init(tracks: [Track]? = nil, isSnapshotMode: Bool = false) {
        self.overrideTracks = tracks
        self.isSnapshotMode = isSnapshotMode
    }

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: appState.studioAppearance.linerTreatment
        )
    }

    /// The part of a queue the strip shows: a few songs back and what comes next. After "play" in All Tracks the queue
    /// is the whole library, and a column for every song would make the window stand still.
    nonisolated static func shownPlaces(count: Int, playing: Int?) -> Range<Int> {
        let size = 100
        guard count > size else { return 0..<count }
        let start = min(max(0, (playing ?? 0) - 5), count - size)
        return start..<(start + size)
    }

    private var shownPlaces: Range<Int> {
        if let overrideTracks { return 0..<overrideTracks.count }
        return Self.shownPlaces(count: appState.queueTrackIDs.count, playing: appState.queuePlayingIndex)
    }

    /// The songs shown and their places in the queue. Songs that are still being read are left out.
    private func shownSongs(in places: Range<Int>) -> [(place: Int, track: Track)] {
        if let overrideTracks { return overrideTracks.enumerated().map { (place: $0.offset, track: $0.element) } }
        let queue = appState.queueTrackIDs
        return places.compactMap { place in appState.queuedTrack(for: queue[place]).map { (place: place, track: $0) } }
    }

    private func profiles(of tracks: [Track]) -> [HarmonicTrackProfile] {
        tracks.map { track in
            let energy = appState.sonicEnergyByTrackID[track.id] ?? 0.5
            if let analysis = appState.harmonicAnalysis(for: track.id) {
                let resolved = AppState.effectiveHarmonics(for: track, analysis: analysis)
                return HarmonicTrackProfile(
                    trackID: track.id,
                    key: resolved.key,
                    keyConfidence: resolved.keyConfidence,
                    tuningCents: analysis.tuningCents,
                    bpm: resolved.bpm,
                    bpmConfidence: resolved.bpmConfidence,
                    energy: energy
                )
            }
            return HarmonicTrackProfile(track: track, energy: energy)
        }
    }

    private func transitions(between p: [HarmonicTrackProfile]) -> [HarmonicTransition] {
        guard p.count >= 2 else { return [] }
        return (1..<p.count).map { idx in
            HarmonicFlowPlanner.transition(from: p[idx - 1], to: p[idx])
        }
    }

    /// Asks for the whole queue, not only for the part that is shown.
    private func writeTags() async {
        let queue = overrideTracks ?? appState.queueTrackIDs.compactMap { appState.queuedTrack(for: $0) }
        await appState.loadHarmonicAnalyses(for: queue.map(\.id))
        _ = await appState.requestWriteHarmonicTags(for: queue)
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        let places = shownPlaces
        let songs = shownSongs(in: places)
        let tracks = songs.map(\.track)
        let profs = profiles(of: tracks)
        let transitions = self.transitions(between: profs)
        let hasAnalysis = tracks.contains { appState.harmonicAnalysis(for: $0.id) != nil }
        let canFindMore = !isSnapshotMode && overrideTracks == nil && zip(tracks, profs).contains { track, profile in
            (profile.key == nil || profile.bpm == nil) && !track.isOffline && !track.isCorrupt && appState.harmonicAnalysis(for: track.id) == nil
        }

        VStack(alignment: .leading, spacing: 8) {
            // Controls row
            HStack(spacing: 8) {
                Text("HARMONIC FLOW")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(0.7)
                    .foregroundStyle(surface.secondaryInk)
                    .accessibilityAddTraits(.isHeader)

                // Braun hairline 3-step Flow Shape selector (pure SwiftUI, crisp in live & ImageRenderer)
                HStack(spacing: 0) {
                    ForEach(HarmonicFlowShape.allCases) { item in
                        let isSelected = shape == item
                        Button {
                            shape = item
                        } label: {
                            Text(item.displayName)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .monospaced))
                                .foregroundStyle(isSelected ? surface.paper : surface.primaryInk)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(isSelected ? surface.primaryInk : Color.clear)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Harmonic flow energy contour")

                Spacer(minLength: 4)

                Button {
                    guard !isArrangingFlow else { return }
                    isArrangingFlow = true
                    let selectedShape = shape
                    Task { @MainActor in
                        defer { isArrangingFlow = false }
                        _ = await appState.arrangeQueueByHarmonicFlowAsync(shape: selectedShape)
                    }
                } label: {
                    Text(isArrangingFlow ? "Arranging…" : "Arrange Queue by Flow")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(surface.paper)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(surface.accent.opacity((tracks.count < 2 || isArrangingFlow) ? 0.45 : 1.0))
                }
                .buttonStyle(.plain)
                .disabled(tracks.count < 2 || isArrangingFlow)
                .help("Reorder queue for smooth key, BPM, and energy transitions (Undoable)")

                Button {
                    Task { await writeTags() }
                } label: {
                    Text("Write Key/BPM to Tags…")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(!hasAnalysis ? surface.secondaryInk.opacity(0.6) : surface.primaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
                }
                .buttonStyle(.plain)
                .disabled(!hasAnalysis)
                .help("Opt-in tag write through Safe Tag Writing policy; SonoKeep never writes tags automatically")
            }

            if tracks.isEmpty {
                Text("Queue two or more tracks to view harmonic transitions and arrange by flow.")
                    .font(.system(size: 11))
                    .foregroundStyle(surface.secondaryInk)
                    .padding(.vertical, 6)
            } else {
                // Horizontal flow columns + energy contour line
                if isSnapshotMode {
                    flowColumnsContent(songs: songs, profs: profs, transitions: transitions, px: px)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        flowColumnsContent(songs: songs, profs: profs, transitions: transitions, px: px)
                    }
                }

                if overrideTracks == nil, places.count < appState.queueTrackIDs.count {
                    Text("Songs \((places.lowerBound + 1).formatted())–\(places.upperBound.formatted()) of \(appState.queueTrackIDs.count.formatted())")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                }

                // Active / summary transition reason readout
                if let selectedPlace, let selectedIdx = songs.firstIndex(where: { $0.place == selectedPlace }), transitions.indices.contains(selectedIdx) {
                    let tr = transitions[selectedIdx]
                    Text(Self.isKnown(tr) ? "\(tr.grade.glyph) \(tr.reason)" : tr.reason)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(color(for: tr.grade))
                } else if !transitions.isEmpty {
                    let known = transitions.filter(Self.isKnown)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if known.isEmpty {
                            Text("Key and tempo of these songs are not known yet.")
                        } else {
                            let smooth = known.filter { $0.grade == .smooth }.count
                            let workable = known.filter { $0.grade == .workable }.count
                            let clash = known.filter { $0.grade == .clash }.count
                            Text("\(smooth) ✓ smooth · \(workable) ~ workable · \(clash) ✕ clash · click any mark for reason")
                        }
                        if appState.isAnalyzingHarmonicLibrary {
                            Text("Finding keys and tempos…")
                        } else if canFindMore {
                            Button("Find Keys and Tempos") { appState.analyzeMissingHarmonicTracks(ids: appState.queueTrackIDs) }
                                .buttonStyle(.plain)
                                .foregroundStyle(surface.accent)
                                .help("Listens to the songs in the queue. Your files stay untouched.")
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.secondaryInk)
                }
            }
        }
        .padding(10)
        .background(surface.paper)
        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
        .task(id: isSnapshotMode ? [] : tracks.map(\.id)) {
            guard !isSnapshotMode else { return }
            let ids = tracks.map(\.id)
            await appState.loadHarmonicAnalyses(for: ids)
            await appState.hydrateSonicEnergiesIfNeeded(for: ids)
        }
    }

    /// False when neither key nor tempo of the two songs can be compared: then nobody knows how well they go together.
    nonisolated static func isKnown(_ transition: HarmonicTransition) -> Bool {
        transition.keyCompatibility != nil || transition.tempoDeviation != nil
    }

    private func flowColumnsContent(
        songs: [(place: Int, track: Track)],
        profs: [HarmonicTrackProfile],
        transitions: [HarmonicTransition],
        px: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let colWidth: CGFloat = 108
            let gapWidth: CGFloat = 20
            let totalW = CGFloat(songs.count) * colWidth + CGFloat(max(0, songs.count - 1)) * gapWidth

            Canvas { context, size in
                guard profs.count >= 2 else { return }
                var path = Path()
                for (i, prof) in profs.enumerated() {
                    let x = CGFloat(i) * (colWidth + gapWidth) + colWidth * 0.5
                    let y = size.height - 4 - CGFloat(prof.energy) * (size.height - 8)
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    let dot = CGRect(x: x - 2, y: y - 2, width: 4, height: 4)
                    context.fill(Path(ellipseIn: dot), with: .color(surface.primaryInk))
                }
                context.stroke(path, with: .color(surface.accent), lineWidth: 1.25)
            }
            .frame(width: max(colWidth, totalW), height: 22)
            .accessibilityHidden(true)

            let columns = ForEach(Array(songs.enumerated()), id: \.element.place) { idx, song in
                HStack(alignment: .center, spacing: 0) {
                    flowColumn(track: song.track, profile: profs[idx], index: song.place, width: colWidth, px: px)

                    if idx < transitions.count {
                        transitionMark(transitions[idx], place: song.place, width: gapWidth)
                    }
                }
                .onAppear { columnBuilt?(song.place) }
            }
            if isSnapshotMode {
                HStack(alignment: .center, spacing: 0) { columns }
            } else {
                // Only the columns in sight. A hundred of them with their marks are several hundred views, and the page waited for all.
                LazyHStack(alignment: .center, spacing: 0) { columns }
                    .frame(width: max(colWidth, totalW), alignment: .leading)
                    // A lazy row takes all the height it is offered, and the list below lost it.
                    .heightOfItsOwn()
            }
        }
        .padding(.vertical, 2)
    }

    private func flowColumn(track: Track, profile: HarmonicTrackProfile, index: Int, width: CGFloat, px: CGFloat) -> some View {
        let isCurrent = appState.queuePlayingIndex == index
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(profile.key?.camelotCode ?? "—")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(isCurrent ? surface.accent : surface.primaryInk)
                Spacer(minLength: 2)
                Text(profile.bpm.map { "\(Int(clamped: $0.rounded()))" } ?? "—")
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.secondaryInk)
            }
            // Every column is equally high, also with signs from a taller font, so the strip does not grow while it is scrolled.
            Text(verbatim: "M")
                .font(.system(size: 10, weight: isCurrent ? .semibold : .regular))
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    Text(track.displayTitle)
                        .font(.system(size: 10, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(surface.primaryInk)
                        .lineLimit(1)
                }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(width: width, alignment: .leading)
        .background(isCurrent ? surface.panelFill : surface.paper)
        .overlay(Rectangle().strokeBorder(isCurrent ? surface.accent : surface.hairline, lineWidth: isCurrent ? 1.0 : px))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.displayTitle), key \(profile.key?.standardName ?? String(localized: "unknown")), \(profile.bpm.map { "\(Int(clamped: $0.rounded())) BPM" } ?? String(localized: "BPM unknown"))")
    }

    private func transitionMark(_ transition: HarmonicTransition, place: Int, width: CGFloat) -> some View {
        let isSelected = selectedPlace == place
        return Button {
            selectedPlace = (isSelected ? nil : place)
        } label: {
            Text(Self.isKnown(transition) ? transition.grade.glyph : "·")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(Self.isKnown(transition) ? color(for: transition.grade) : surface.secondaryInk)
                .frame(width: width, height: 32)
                .background(isSelected ? surface.panelFill : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(transition.reason)
        .accessibilityLabel("Transition \(transition.grade.displayName): \(transition.reason)")
    }

    private func color(for grade: HarmonicTransitionGrade) -> Color {
        switch grade {
        case .smooth: return surface.boost
        case .workable: return surface.secondaryInk
        case .clash: return surface.editionB
        }
    }
}
