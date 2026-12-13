import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

public struct ClassicalBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private struct ComposerEntry: Identifiable, Hashable, Sendable {
        let name: String
        let workCount: Int
        let recordingCount: Int
        let movementCount: Int
        var id: String { name }
    }

    private struct RecordingRowModel: Identifiable, Sendable {
        let summary: ClassicalWorkSummary
        let artworkHash: String?
        let fallbackFilePath: String?
        let isHiRes: Bool
        var id: String { summary.id }
    }

    private struct WorkGroup: Identifiable, Sendable {
        let workName: String
        let recordings: [RecordingRowModel]
        var id: String { workName }
    }

    @State private var composerFilter: String = ""
    @State private var selectedComposer: String?
    @State private var selectedRecordingID: String?

    @State private var allComposers: [ComposerEntry] = []
    @State private var filteredComposers: [ComposerEntry] = []
    @State private var workGroupsByComposer: [String: [WorkGroup]] = [:]
    @State private var activeComposer: String?
    @State private var activeWorkGroups: [WorkGroup] = []
    @State private var activeRecording: RecordingRowModel?
    @State private var activeMovements: [Track] = []
    @State private var indexTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    public var body: some View {
        Group {
            if allComposers.isEmpty {
                emptyClassicalState
            } else {
                HSplitView {
                    // Pane 1: Composers
                    composerListPane
                        .frame(minWidth: 195, idealWidth: 230, maxWidth: 295)

                    // Pane 2: Works & Recordings
                    worksAndRecordingsPane
                        .frame(minWidth: 250, idealWidth: 320, maxWidth: 430)

                    // Pane 3: Movements Detail
                    if let recording = activeRecording {
                        movementsDetailPane(recording: recording)
                            .frame(minWidth: 320, maxWidth: .infinity)
                    } else if filteredComposers.isEmpty && !composerFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 26, weight: .light))
                                .foregroundStyle(palette.tertiaryInk)
                            Text("No Matching Composers")
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                            Button("Clear Filter") {
                                composerFilter = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.background)
                    } else {
                        Text("Select a work recording to inspect movements.")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(palette.background)
                    }
                }
            }
        }
        .onAppear {
            rebuildClassicalIndex()
        }
        .onChange(of: tracksToken) { _ in
            rebuildClassicalIndex()
        }
        .onChange(of: composerFilter) { _ in
            applyComposerFilter()
        }
        .onDisappear {
            indexTask?.cancel()
            indexTask = nil
        }
    }

    // MARK: - Pane 1: Composers

    private var composerListPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityHidden(true)
                TextField("Filter composers…", text: $composerFilter)
                    .textFieldStyle(.plain)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
                if !composerFilter.isEmpty {
                    Button { composerFilter = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear composer filter")
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth()))
            .padding(8)
            .background(palette.background)

            Divider()

            if filteredComposers.isEmpty && !composerFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No Matching Composers")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Button("Clear Filter") {
                        composerFilter = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.surface)
            } else {
                List(filteredComposers, selection: Binding(
                    get: { activeComposer },
                    set: { newVal in
                        selectedComposer = newVal
                        selectedRecordingID = nil
                        refreshActiveComposerAndWork()
                    }
                )) { comp in
                    let isSelected = activeComposer == comp.name
                    let useCustomSelection = !(palette.preset == .studio && palette.accentColor == .system)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(comp.name)
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text("\(comp.workCount) work\(comp.workCount == 1 ? "" : "s") · \(comp.movementCount) \(comp.movementCount == 1 ? "mvt" : "mvts")")
                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(
                        isSelected && useCustomSelection
                            ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground)
                            : nil
                    )
                    .contextMenu {
                        Button("Play Composer") {
                            let tracks = composerTracks(for: comp.name)
                            Task { await appState.playTracks(tracks) }
                        }
                        Button("Play Next") {
                            appState.playNext(composerTracks(for: comp.name))
                        }
                        Button("Add to Queue") {
                            appState.appendToQueue(composerTracks(for: comp.name))
                        }
                    }
                    .tag(comp.name)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(palette.surface)
            }
        }
    }

    private func composerTracks(for composerName: String) -> [Track] {
        let groups = workGroupsByComposer[composerName] ?? []
        var ids: [UUID] = []
        var seen = Set<UUID>()
        for group in groups {
            for rec in group.recordings {
                for tid in rec.summary.trackIDs where seen.insert(tid).inserted {
                    ids.append(tid)
                }
            }
        }
        return ids.compactMap { appState.tracksByID[$0] }
    }

    // MARK: - Pane 2: Works & Recordings

    private var worksAndRecordingsPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Works & Recordings")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text("\(activeWorkGroups.count) work\(activeWorkGroups.count == 1 ? "" : "s")")
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(palette.background)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(activeWorkGroups) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.workName)
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 4)

                            ForEach(group.recordings) { row in
                                recordingRowView(row: row, workName: group.workName)
                            }
                        }
                    }
                }
                .padding(8)
            }
            .background(palette.surface)
        }
    }

    private func recordingRowView(row: RecordingRowModel, workName: String) -> some View {
        let rec = row.summary
        let isSelected = activeRecording?.id == row.id
        let ensembleLine = [rec.conductor, rec.orchestra]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let displayTitle = ensembleLine.isEmpty ? (rec.album.isEmpty ? "Recording" : rec.album) : ensembleLine
        let movementWord = rec.movementCount == 1 ? "mvt" : "mvts"
        let movementWordFull = rec.movementCount == 1 ? "movement" : "movements"
        let rowBg: Color = isSelected ? palette.selectionBackground : palette.background.opacity(0.6)
        let rowBorder: Color = isSelected ? palette.selectionBorder : Color.clear

        return HStack(spacing: 8) {
            CachedArtworkView(
                hash: row.artworkHash,
                fallbackPath: row.fallbackFilePath,
                size: 36,
                cornerRadius: SKTokens.artworkRadius
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text("\(rec.movementCount) \(movementWord) · \(SonoKeepFormatters.duration(rec.totalDurationSeconds))")
                        .monospacedDigit()
                    if row.isHiRes {
                        Text("· Hi-Res")
                    }
                }
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(rowBg, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(rowBorder, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedRecordingID = row.id
            refreshActiveRecording()
            if NSApp.currentEvent?.clickCount == 2 {
                let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
                Task { await appState.playTracks(recTracks) }
            }
        }
        .contextMenu {
            Button("Play Recording") {
                let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
                Task { await appState.playTracks(recTracks) }
            }
            Button("Play Next") {
                let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
                appState.playNext(recTracks)
            }
            Button("Add to Queue") {
                let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
                appState.appendToQueue(recTracks)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(workName), \(rec.conductor) \(rec.orchestra), \(rec.movementCount) \(movementWordFull)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            selectedRecordingID = row.id
            refreshActiveRecording()
        }
        .accessibilityAction(named: "Play Recording") {
            let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
            Task { await appState.playTracks(recTracks) }
        }
        .focusable()
        .onKeyPressIfAvailable(.return) {
            selectedRecordingID = row.id
            refreshActiveRecording()
            let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
            Task { await appState.playTracks(recTracks) }
            return .handled
        }
        .onKeyPressIfAvailable(.space) {
            guard !SKGlobalKeyMonitorPolicy.isEditableTextResponder(NSApp?.keyWindow?.firstResponder) else {
                return .ignored
            }
            selectedRecordingID = row.id
            refreshActiveRecording()
            if let currentID = appState.currentTrack?.id, rec.trackIDs.contains(currentID) {
                appState.togglePlayPause()
            } else {
                let recTracks = rec.trackIDs.compactMap { appState.tracksByID[$0] }
                Task { await appState.playTracks(recTracks) }
            }
            return .handled
        }
    }

    // MARK: - Pane 3: Movements Detail

    private func movementsDetailPane(recording: RecordingRowModel) -> some View {
        let summary = recording.summary

        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                CachedArtworkView(
                    hash: recording.artworkHash,
                    fallbackPath: recording.fallbackFilePath,
                    size: 78,
                    cornerRadius: SKTokens.artworkRadius
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.composer)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                    Text(summary.work)
                        .font(.system(size: max(14, textSize.bodyFontSize + 1), weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)

                    let ensemble = [summary.conductor, summary.orchestra].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !ensemble.isEmpty {
                        Text(ensemble)
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }

                    HStack(spacing: 5) {
                        if !summary.album.isEmpty {
                            Text(summary.album)
                                .lineLimit(1)
                            Text("·")
                        }
                        Text("\(activeMovements.count) \(activeMovements.count == 1 ? "movement" : "movements")").monospacedDigit()
                        Text("·")
                        Text(SonoKeepFormatters.duration(summary.totalDurationSeconds)).monospacedDigit()
                        if recording.isHiRes {
                            Text("·")
                            Text("Hi-Res")
                        }
                    }
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                    HStack(spacing: 6) {
                        Button {
                            Task { await appState.playTracks(activeMovements) }
                        } label: {
                            Label("Play Work", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)

                        Button {
                            appState.playNext(activeMovements)
                        } label: {
                            Label("Play Next", systemImage: "text.insert")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            appState.appendToQueue(activeMovements)
                        } label: {
                            Label("Queue", systemImage: "text.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                }
                Spacer()
            }
            .padding(12)
            .background(palette.background)

            Divider()

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(activeMovements.enumerated()), id: \.element.id) { idx, track in
                        movementRow(track: track, index: idx + 1, workMovements: activeMovements)
                    }
                }
                .padding(8)
            }
            .background(palette.surface)
        }
    }

    private func movementRow(track: Track, index: Int, workMovements: [Track]) -> some View {
        let isPlaying = appState.currentTrack?.id == track.id
        let isSelected = appState.selectedTrackIDs.contains(track.id)
        let mvtNum = track.movementNumber ?? index
        let mvtTitle = (track.movement?.isEmpty == false ? track.movement! : track.displayTitle)
        let rowBg: Color = isSelected ? palette.selectionBackground : Color.clear

        return movementRowContent(track: track, mvtNum: mvtNum, mvtTitle: mvtTitle, isPlaying: isPlaying)
            .opacity(track.isOffline ? 0.45 : 1.0)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(rowBg, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                appState.selectedTrackIDs = [track.id]
                if NSApp.currentEvent?.clickCount == 2 {
                    Task { await appState.playTrack(track, inContext: workMovements) }
                }
            }
            .contextMenu {
                Button("Play from This Movement") {
                    Task { await appState.playTrack(track, inContext: workMovements) }
                }
                Button("Play Next") { appState.playNext([track]) }
                Button("Add to Queue") { appState.appendToQueue([track]) }
                Divider()
                Button("Open in Tag Workbench") {
                    appState.selectedTrackIDs = [track.id]
                    appState.destination = .tagWorkbench
                }
                Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: [track]) }
                    .disabled(track.isOffline)
                Button("Quick Look") { QuickLookPreviewController.shared.showPreviewPanel(for: [track]) }
                    .disabled(track.isOffline)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Movement \(mvtNum): \(mvtTitle), \(SonoKeepFormatters.duration(track.effectiveDurationSeconds))")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                appState.selectedTrackIDs = [track.id]
            }
            .accessibilityAction(named: "Play Movement") {
                Task { await appState.playTrack(track, inContext: workMovements) }
            }
            .focusable()
            .onKeyPressIfAvailable(.return) {
                appState.selectedTrackIDs = [track.id]
                Task { await appState.playTrack(track, inContext: workMovements) }
                return .handled
            }
            .onKeyPressIfAvailable(.space) {
                guard !SKGlobalKeyMonitorPolicy.isEditableTextResponder(NSApp?.keyWindow?.firstResponder) else {
                    return .ignored
                }
                appState.selectedTrackIDs = [track.id]
                if isPlaying {
                    appState.togglePlayPause()
                } else {
                    Task { await appState.playTrack(track, inContext: workMovements) }
                }
                return .handled
            }
    }

    private func movementRowContent(track: Track, mvtNum: Int, mvtTitle: String, isPlaying: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if isPlaying {
                    Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                        .font(.caption)
                        .foregroundStyle(palette.accent)
                } else {
                    Text(SonoKeepFormatters.romanNumeral(mvtNum))
                        .font(.system(size: max(11, textSize.captionFontSize), weight: .medium, design: .serif))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .frame(width: 28, alignment: .trailing)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    if track.isOffline {
                        Image(systemName: "externaldrive.badge.xmark")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Text(mvtTitle)
                        .font(SKTokens.bodyFont(textSize, weight: isPlaying ? .semibold : .regular))
                        .foregroundStyle(isPlaying ? palette.accentText : palette.ink)
                        .lineLimit(2)
                }
                if !track.performerDisplay.isEmpty {
                    Text(track.performerDisplay)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(track.formatBadge)
                .font(SKTokens.captionFont(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)

            Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                .font(SKTokens.bodyFont(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private var emptyClassicalState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.quarternote.3")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(palette.tertiaryInk)
            Text("No Classical Works Tagged")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("Tracks with Composer, Work, Conductor, and Movement tags organize into works here.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 8) {
                Button("Open Tag Workbench") {
                    appState.destination = .tagWorkbench
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if appState.shouldShowEmptyLibrary {
                    Button("Load Sample Library") {
                        Task { await appState.loadDemoLibrary() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
    }

    // MARK: - Cached Index Builder

    private func rebuildClassicalIndex() {
        indexTask?.cancel()
        indexTask = nil

        let baseWorks = appState.classicalWorks
        let displayed = appState.displayedTracks
        let byID = appState.tracksByID

        if displayed.count <= 4_000 {
            let (composers, groupsMap) = Self.buildClassicalIndex(baseWorks: baseWorks, displayedTracks: displayed, tracksByID: byID)
            self.allComposers = composers
            self.workGroupsByComposer = groupsMap
            applyComposerFilter()
            return
        }

        indexTask = Task.detached(priority: .userInitiated) {
            let (composers, groupsMap) = Self.buildClassicalIndex(baseWorks: baseWorks, displayedTracks: displayed, tracksByID: byID)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.allComposers = composers
                self.workGroupsByComposer = groupsMap
                self.applyComposerFilter()
            }
        }
    }

    private nonisolated static func buildClassicalIndex(
        baseWorks: [ClassicalWorkSummary],
        displayedTracks: [Track],
        tracksByID: [UUID: Track]
    ) -> ([ComposerEntry], [String: [WorkGroup]]) {
        var summaries = baseWorks
        var coveredIDs = Set<UUID>()
        for s in summaries {
            for id in s.trackIDs { coveredIDs.insert(id) }
        }

        var untitledByKey: [String: [Track]] = [:]
        for track in displayedTracks where !coveredIDs.contains(track.id) && !track.composers.isEmpty {
            let key = "\(track.composerDisplay.lowercased())|\(track.album.lowercased())|\(track.conductorDisplay.lowercased())"
            untitledByKey[key, default: []].append(track)
        }

        for (_, group) in untitledByKey {
            let ordered = group.sorted { a, b in
                let d1 = a.discNumber ?? 1, d2 = b.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                return (a.trackNumber ?? Int.max) < (b.trackNumber ?? Int.max)
            }
            guard let first = ordered.first else { continue }
            summaries.append(ClassicalWorkSummary(
                composer: first.composerDisplay,
                work: first.album.isEmpty ? "Standalone Pieces" : first.album,
                conductor: first.conductorDisplay,
                orchestra: first.orchestra ?? "",
                album: first.album,
                movementCount: ordered.count,
                totalDurationSeconds: ordered.reduce(0.0) { $0 + $1.effectiveDurationSeconds },
                trackIDs: ordered.map(\.id)
            ))
        }

        summaries.sort { lhs, rhs in
            let c1 = lhs.composer.localizedStandardCompare(rhs.composer)
            if c1 != .orderedSame { return c1 == .orderedAscending }
            let c2 = lhs.work.localizedStandardCompare(rhs.work)
            if c2 != .orderedSame { return c2 == .orderedAscending }
            return lhs.conductor.localizedStandardCompare(rhs.conductor) == .orderedAscending
        }

        let byComposer = Dictionary(grouping: summaries, by: \.composer)
        var composers: [ComposerEntry] = []
        composers.reserveCapacity(byComposer.count)
        var groupsMap: [String: [WorkGroup]] = [:]
        groupsMap.reserveCapacity(byComposer.count)

        for (composerName, recs) in byComposer {
            var uniqueWorks = Set<String>()
            var movementTotal = 0
            var byWork: [String: [RecordingRowModel]] = [:]

            for rec in recs {
                uniqueWorks.insert(rec.work.lowercased())
                movementTotal += rec.movementCount

                var artHash: String?
                var fallbackPath: String?
                var isHiRes = false
                for tid in rec.trackIDs {
                    if let t = tracksByID[tid] {
                        if artHash == nil, let h = t.artworkHash, !h.isEmpty {
                            artHash = h
                            fallbackPath = t.filePath
                        } else if fallbackPath == nil {
                            fallbackPath = t.filePath
                        }
                        if t.computedIsHiRes { isHiRes = true }
                    }
                }
                let model = RecordingRowModel(
                    summary: rec,
                    artworkHash: artHash,
                    fallbackFilePath: fallbackPath,
                    isHiRes: isHiRes
                )
                byWork[rec.work, default: []].append(model)
            }

            composers.append(ComposerEntry(
                name: composerName,
                workCount: uniqueWorks.count,
                recordingCount: recs.count,
                movementCount: movementTotal
            ))

            groupsMap[composerName] = byWork.keys
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { WorkGroup(workName: $0, recordings: byWork[$0] ?? []) }
        }

        composers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (composers, groupsMap)
    }

    private func applyComposerFilter() {
        let needle = composerFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            filteredComposers = allComposers
        } else {
            filteredComposers = allComposers.filter {
                $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        refreshActiveComposerAndWork()
    }

    private func refreshActiveComposerAndWork() {
        let resolvedComposer: String?
        if let sel = selectedComposer, filteredComposers.contains(where: { $0.name == sel }) {
            resolvedComposer = sel
        } else {
            resolvedComposer = filteredComposers.first?.name
        }
        activeComposer = resolvedComposer
        activeWorkGroups = resolvedComposer.flatMap { workGroupsByComposer[$0] } ?? []
        refreshActiveRecording()
    }

    private func refreshActiveRecording() {
        let flat = activeWorkGroups.flatMap(\.recordings)
        let resolved: RecordingRowModel?
        if let selID = selectedRecordingID, let match = flat.first(where: { $0.id == selID }) {
            resolved = match
        } else {
            resolved = flat.first
        }
        activeRecording = resolved
        if let resolved {
            activeMovements = resolved.summary.trackIDs.compactMap { appState.tracksByID[$0] }
        } else {
            activeMovements = []
        }
    }
}
