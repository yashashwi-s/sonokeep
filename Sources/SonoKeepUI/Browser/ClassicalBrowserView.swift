import AppKit
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

public struct ClassicalBrowserView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var pageWidth: CGFloat = 0

    struct ComposerEntry: Identifiable, Hashable, Sendable {
        let name: String
        let workCount: Int
        let recordingCount: Int
        let movementCount: Int
        var id: String { name }
    }

    struct RecordingRowModel: Identifiable, Sendable {
        let summary: ClassicalWorkSummary
        let artworkHash: String?
        let fallbackFilePath: String?
        let isHiRes: Bool
        var id: String { summary.id }
    }

    struct WorkGroup: Identifiable, Sendable {
        let workName: String
        let recordings: [RecordingRowModel]
        var id: String { workName }
    }

    private enum WorkListItem: Identifiable {
        case header(id: String, workName: String, isFirst: Bool)
        case recording(RecordingRowModel, workName: String)

        var id: String {
            switch self {
            case .header(let id, _, _): return id
            case .recording(let row, _): return row.id
            }
        }
    }

    @State private var composerFilter: String = ""
    @State private var selectedComposer: String?
    @State private var selectedRecordingID: String?
    @State private var hasLoadedOnce: Bool = false
    @State private var isLoadingSampleLibrary: Bool = false

    @State private var allComposers: [ComposerEntry] = []
    @State private var filteredComposers: [ComposerEntry] = []
    @State private var workGroupsByComposer: [String: [WorkGroup]] = [:]
    @State private var activeComposer: String?
    @State private var activeWorkGroups: [WorkGroup] = []
    @State private var activeWorkListItems: [WorkListItem] = []
    @State private var activeFlatRecordings: [RecordingRowModel] = []
    @State private var activeRecording: RecordingRowModel?
    @State private var activeMovements: [Track] = []
    @State private var indexTask: Task<Void, Never>?
    @State private var lastBuiltToken: TrackCollectionToken?
    @State private var inFlightToken: TrackCollectionToken?
    @State private var movementsTask: Task<Void, Never>?
    @State private var actionTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    public var body: some View {
        Group {
            if (!hasLoadedOnce || appState.isHydratingLargeLibrary) && allComposers.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Loading classical works…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .shownAfterAMoment()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else if allComposers.isEmpty && appState.hasActiveTrackFilters {
                NothingFoundView().background(palette.background)
            } else if allComposers.isEmpty {
                emptyClassicalState
            } else {
                HSplitView {
                    // Pane 1: Composers
                    composerListPane
                        .modifier(ListPaneWidth(page: pageWidth, ideal: 220, most: 295, share: 0.28))

                    // Pane 2: Works & Recordings
                    worksAndRecordingsPane
                        .frame(minWidth: 190, idealWidth: 280, maxWidth: 420)

                    // Pane 3: Movements Detail
                    if let recording = activeRecording {
                        movementsDetailPane(recording: recording)
                            .frame(minWidth: 260, maxWidth: .infinity)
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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onAppear {
            rebuildClassicalIndex()
        }
        .task {
            if appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0 {
                await appState.ensureAllTracksHydratedIfNeeded()
                guard !Task.isCancelled else { return }
                rebuildClassicalIndex()
            }
        }
        .onChange(of: tracksToken) { _, _ in
            rebuildClassicalIndex()
        }
        .onChange(of: appState.isListReady) { _, _ in
            rebuildClassicalIndex()
        }
        .onChange(of: composerFilter) { _, _ in
            applyComposerFilter()
        }
        .onDisappear {
            if workGroupsByComposer.count > 100 {
                LongLists.letGo(workGroupsByComposer)
            }
            indexTask?.cancel()
            indexTask = nil
            inFlightToken = nil
            movementsTask?.cancel()
            movementsTask = nil
            actionTask?.cancel()
            actionTask = nil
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
                    let useCustomSelection = !(palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(GroupedNames.shown(comp.name))
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text("\(countText(comp.workCount, "work")) · \(countText(comp.movementCount, "mvt"))")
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
                            let ids = composerTrackIDs(for: comp.name)
                            runTracksAction(ids: ids, plays: true) { await appState.playTracks($0) }
                        }
                        Button("Play Next") {
                            let ids = composerTrackIDs(for: comp.name)
                            runTracksAction(ids: ids) { appState.playNext($0) }
                        }
                        Button("Add to Queue") {
                            let ids = composerTrackIDs(for: comp.name)
                            runTracksAction(ids: ids) { appState.appendToQueue($0) }
                        }
                        Divider()
                        AddToPlaylistMenu(newName: comp.name, appState: appState) {
                            await resolveTracks(ids: composerTrackIDs(for: comp.name))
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

    private func composerTrackIDs(for composerName: String) -> [UUID] {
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
        return ids
    }

    private func resolveTracks(ids: [UUID]) async -> [Track] {
        guard !ids.isEmpty else { return [] }
        let cached = ids.compactMap { appState.tracksByID[$0] }
        if cached.count == ids.count { return cached }
        let resolved = await appState.resolveFullTracks(ids: ids)
        return resolved.isEmpty ? cached : resolved
    }

    private func runTracksAction(ids: [UUID], plays: Bool = false, perform: @escaping @MainActor ([Track]) async -> Void) {
        actionTask?.cancel()
        actionTask = Task { @MainActor in
            let tracks = plays ? await appState.songsUnlessStopped { await resolveTracks(ids: ids) } : await resolveTracks(ids: ids)
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            await perform(tracks)
        }
    }

    // MARK: - Pane 2: Works & Recordings

    private var worksAndRecordingsPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Works & Recordings")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(countText(activeWorkGroups.count, "work"))
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(palette.background)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(activeWorkListItems) { item in
                        switch item {
                        case .header(_, let workName, let isFirst):
                            Text(workName)
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 4)
                                .padding(.top, isFirst ? 0 : 6)
                        case .recording(let row, let workName):
                            recordingRowView(row: row, workName: workName)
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
        let displayTitle = ensembleLine.isEmpty ? (rec.album.isEmpty ? String(localized: "Recording") : rec.album) : ensembleLine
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
                    Text("\(countText(rec.movementCount, "mvt")) · \(SonoKeepFormatters.duration(rec.totalDurationSeconds))")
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
                runTracksAction(ids: rec.trackIDs, plays: true) { await appState.playTracks($0) }
            }
        }
        .contextMenu {
            Button("Play Recording") {
                runTracksAction(ids: rec.trackIDs, plays: true) { await appState.playTracks($0) }
            }
            Button("Play Next") {
                runTracksAction(ids: rec.trackIDs) { appState.playNext($0) }
            }
            Button("Add to Queue") {
                runTracksAction(ids: rec.trackIDs) { appState.appendToQueue($0) }
            }
            Divider()
            AddToPlaylistMenu(newName: workName, appState: appState) { await resolveTracks(ids: rec.trackIDs) }
            Divider()
            RevealAlbumButton(appState: appState) { await resolveTracks(ids: rec.trackIDs) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(workName), \(rec.conductor) \(rec.orchestra), \(countText(rec.movementCount, "movement"))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            selectedRecordingID = row.id
            refreshActiveRecording()
        }
        .accessibilityAction(named: "Play Recording") {
            runTracksAction(ids: rec.trackIDs, plays: true) { await appState.playTracks($0) }
        }
        .quietFocusable()
        .onKeyPressIfAvailable(.return) {
            selectedRecordingID = row.id
            refreshActiveRecording()
            runTracksAction(ids: rec.trackIDs, plays: true) { await appState.playTracks($0) }
            return .handled
        }
        .onKeyPressIfAvailable(.space) {
            guard !SKGlobalKeyMonitorPolicy.isEditableTextResponder(NSApp?.keyWindow?.firstResponder) else {
                return .ignored
            }
            selectedRecordingID = row.id
            refreshActiveRecording()
            let isLoaded = appState.currentTrack.map { rec.trackIDs.contains($0.id) } ?? false
            if !(isLoaded && appState.togglesPlayPauseOfLoadedAlbum()) {
                runTracksAction(ids: rec.trackIDs, plays: true) { await appState.playTracks($0) }
            }
            return .handled
        }
    }

    // MARK: - Pane 3: Movements Detail

    private func movementsDetailPane(recording: RecordingRowModel) -> some View {
        let summary = recording.summary

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    CachedArtworkView(
                        hash: recording.artworkHash,
                        fallbackPath: recording.fallbackFilePath,
                        size: 72,
                        cornerRadius: SKTokens.artworkRadius
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(GroupedNames.shown(summary.composer))
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Text(summary.work)
                            .font(.system(size: max(14, textSize.bodyFontSize + 1), weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)

                        let ensemble = [summary.conductor, summary.orchestra].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !ensemble.isEmpty {
                            Text(ensemble)
                                .font(SKTokens.bodyFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }

                        if !summary.album.isEmpty, summary.album != summary.work {
                            Text(summary.album)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        HStack(spacing: 5) {
                            Text(countText(activeMovements.count, "movement")).monospacedDigit()
                            Text("·")
                            Text(SonoKeepFormatters.duration(summary.totalDurationSeconds)).monospacedDigit()
                            if recording.isHiRes {
                                Text("·")
                                Text("Hi-Res")
                            }
                        }
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                // Long words in some languages: then the two queue buttons show their symbols only.
                ViewThatFits(in: .horizontal) {
                    workButtons(summary, wordsForQueue: true).fixedSize()
                    workButtons(summary, wordsForQueue: false)
                }
                .measuredOnce()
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

    private func workButtons(_ summary: ClassicalWorkSummary, wordsForQueue: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                if !activeMovements.isEmpty {
                    actionTask?.cancel()
                    let snapshot = activeMovements
                    actionTask = Task { await appState.playTracks(snapshot) }
                } else {
                    runTracksAction(ids: summary.trackIDs, plays: true) { await appState.playTracks($0) }
                }
            } label: {
                Label("Play Work", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

            Button {
                if !activeMovements.isEmpty {
                    appState.playNext(activeMovements)
                } else {
                    runTracksAction(ids: summary.trackIDs) { appState.playNext($0) }
                }
            } label: {
                queueLabel("Play Next", "text.insert", words: wordsForQueue)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                if !activeMovements.isEmpty {
                    appState.appendToQueue(activeMovements)
                } else {
                    runTracksAction(ids: summary.trackIDs) { appState.appendToQueue($0) }
                }
            } label: {
                queueLabel("Queue", "text.badge.plus", words: wordsForQueue)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder private func queueLabel(_ title: LocalizedStringKey, _ symbol: String, words: Bool) -> some View {
        if words {
            Label(title, systemImage: symbol)
        } else {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).help(Text(title))
        }
    }

    private func movementRow(track: Track, index: Int, workMovements: [Track]) -> some View {
        let isPlaying = appState.currentTrack?.id == track.id
        let isSelected = appState.selectedTrackIDs.contains(track.id)
        let mvtNum = track.movementNumber ?? index
        let mvtTitle = movementName(track.movement?.isEmpty == false ? track.movement! : track.displayTitle, besideNumber: mvtNum)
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
                SongPlacesMenu(track: track, appState: appState, isOnAlbumPage: true)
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
            .quietFocusable()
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

    /// In a narrow column the name of the movement needs the room more than its format.
    private func movementRowContent(track: Track, mvtNum: Int, mvtTitle: String, isPlaying: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            movementRowContent(track: track, mvtNum: mvtNum, mvtTitle: mvtTitle, isPlaying: isPlaying, showsFormat: true)
            movementRowContent(track: track, mvtNum: mvtNum, mvtTitle: mvtTitle, isPlaying: isPlaying, showsFormat: false)
        }
        .measuredOnce()
    }

    private func movementRowContent(track: Track, mvtNum: Int, mvtTitle: String, isPlaying: Bool, showsFormat: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if isPlaying {
                    Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                        .font(.caption)
                        .foregroundStyle(palette.accent)
                } else {
                    Text(romanNumeral(mvtNum))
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
            .frame(minWidth: 0, idealWidth: 180, maxWidth: .infinity, alignment: .leading)

            if showsFormat {
                Text(track.formatBadge)
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .fixedSize()
            }

            Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                .font(SKTokens.bodyFont(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .fixedSize()
                .frame(minWidth: 48, alignment: .trailing)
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
                    Button(isLoadingSampleLibrary ? "Loading Sample Library…" : "Load Sample Library") {
                        guard !isLoadingSampleLibrary else { return }
                        isLoadingSampleLibrary = true
                        actionTask?.cancel()
                        actionTask = Task { @MainActor in
                            defer { isLoadingSampleLibrary = false }
                            await appState.loadDemoLibrary()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isLoadingSampleLibrary || appState.isScanning)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
    }

    // MARK: - Cached Index Builder

    private func rebuildClassicalIndex() {
        // Until the list belongs to this page, it can still be that of a playlist, or empty.
        guard appState.isListReady else { return }

        let token = tracksToken
        if hasLoadedOnce, lastBuiltToken == token { return }
        if indexTask != nil, inFlightToken == token { return }

        indexTask?.cancel()
        indexTask = nil

        let displayed = appState.displayedTracks

        if displayed.count <= 500 {
            let (composers, groupsMap) = Self.buildClassicalIndexFromTracks(displayed)
            let oldGroups = self.workGroupsByComposer
            self.allComposers = composers
            self.workGroupsByComposer = groupsMap
            if oldGroups.count > 100 { LongLists.letGo(oldGroups) }
            self.hasLoadedOnce = true
            self.lastBuiltToken = token
            self.inFlightToken = nil
            applyComposerFilter()
            return
        }

        inFlightToken = token
        indexTask = Task.detached(priority: .userInitiated) {
            let (composers, groupsMap) = Self.buildClassicalIndexFromTracks(displayed)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                let oldGroups = self.workGroupsByComposer
                self.allComposers = composers
                self.workGroupsByComposer = groupsMap
                if oldGroups.count > 100 { LongLists.letGo(oldGroups) }
                self.hasLoadedOnce = true
                self.lastBuiltToken = token
                self.inFlightToken = nil
                self.indexTask = nil
                self.applyComposerFilter()
            }
        }
    }

    internal nonisolated static func buildClassicalIndexFromTracks(
        _ displayedTracks: [Track]
    ) -> ([ComposerEntry], [String: [WorkGroup]]) {
        var classicalTracks: [Track] = []
        for track in displayedTracks {
            let hasWork = !(track.work?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasWork || !track.composers.isEmpty {
                classicalTracks.append(track)
            }
        }
        guard !classicalTracks.isEmpty else { return ([], [:]) }

        var classicalByID: [UUID: Track] = [:]
        classicalByID.reserveCapacity(classicalTracks.count)
        for track in classicalTracks {
            classicalByID[track.id] = track
        }
        let baseWorks = LibraryDatabase.buildClassicalWorks(from: classicalTracks)
        return buildClassicalIndex(
            baseWorks: baseWorks,
            displayedTracks: classicalTracks,
            tracksByID: classicalByID
        )
    }

    private nonisolated static func inAlbumOrder(_ songs: [Track]) -> [Track] {
        songs.sorted { a, b in
            let d1 = a.discNumber ?? 1, d2 = b.discNumber ?? 1
            if d1 != d2 { return d1 < d2 }
            return (a.trackNumber ?? Int.max) < (b.trackNumber ?? Int.max)
        }
    }

    nonisolated static func buildClassicalIndex(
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

        let placeByID = Dictionary(summaries.indices.map { (summaries[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        for (_, group) in untitledByKey {
            let ordered = inAlbumOrder(group)
            guard let first = ordered.first else { continue }
            let recording = ClassicalWorkSummary(
                composer: first.composerDisplay,
                work: first.album.isEmpty ? String(localized: "Standalone Pieces") : first.album,
                conductor: first.conductorDisplay,
                orchestra: first.orchestra ?? "",
                album: first.album,
                movementCount: ordered.count,
                totalDurationSeconds: ordered.reduce(0.0) { $0 + $1.effectiveDurationSeconds },
                trackIDs: ordered.map(\.id)
            )
            // A few songs of the album "Requiem" lack the work "Requiem". A second row of the same name could not be chosen.
            if let place = placeByID[recording.id] {
                summaries[place].movementCount += recording.movementCount
                summaries[place].totalDurationSeconds += recording.totalDurationSeconds
                let songs = (summaries[place].trackIDs + recording.trackIDs).compactMap { tracksByID[$0] }
                if songs.count == summaries[place].movementCount {
                    summaries[place].trackIDs = inAlbumOrder(songs).map(\.id)
                } else {
                    summaries[place].trackIDs += recording.trackIDs
                }
            } else {
                summaries.append(recording)
            }
        }

        summaries.sort(by: LibraryDatabase.isClassicalWorkInOrder)

        // Capital letters do not make another composer or work, as in the counts beside them.
        let byComposer = Dictionary(grouping: summaries) { $0.composer.lowercased() }
        var composers: [ComposerEntry] = []
        composers.reserveCapacity(byComposer.count)
        var groupsMap: [String: [WorkGroup]] = [:]
        groupsMap.reserveCapacity(byComposer.count)

        for recs in byComposer.values {
            let composerName = recs[0].composer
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
                byWork[rec.work.lowercased(), default: []].append(model)
            }

            composers.append(ComposerEntry(
                name: composerName,
                workCount: uniqueWorks.count,
                recordingCount: recs.count,
                movementCount: movementTotal
            ))

            groupsMap[composerName] = byWork.values
                .map { WorkGroup(workName: $0[0].summary.work, recordings: $0) }
                .sorted { $0.workName.localizedStandardCompare($1.workName) == .orderedAscending }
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
        let groups = resolvedComposer.flatMap { workGroupsByComposer[$0] } ?? []
        activeWorkGroups = groups
        var items: [WorkListItem] = []
        var flat: [RecordingRowModel] = []
        for (idx, group) in groups.enumerated() {
            items.append(.header(id: "work-header-\(group.id)", workName: group.workName, isFirst: idx == 0))
            for row in group.recordings {
                items.append(.recording(row, workName: group.workName))
                flat.append(row)
            }
        }
        activeWorkListItems = items
        activeFlatRecordings = flat
        refreshActiveRecording()
    }

    private func refreshActiveRecording() {
        movementsTask?.cancel()
        movementsTask = nil
        let resolved: RecordingRowModel?
        if let selID = selectedRecordingID, let match = activeFlatRecordings.first(where: { $0.id == selID }) {
            resolved = match
        } else {
            resolved = activeFlatRecordings.first
        }
        activeRecording = resolved
        if let resolved {
            let cached = resolved.summary.trackIDs.compactMap { appState.tracksByID[$0] }
            activeMovements = cached
            if cached.count < resolved.summary.trackIDs.count {
                let targetRecID = resolved.id
                let ids = resolved.summary.trackIDs
                movementsTask = Task { @MainActor in
                    let full = await appState.resolveFullTracks(ids: ids)
                    guard !Task.isCancelled, self.activeRecording?.id == targetRecID else { return }
                    if !full.isEmpty {
                        self.activeMovements = full
                    }
                }
            }
        } else {
            activeMovements = []
        }
    }
}
