import AppKit
import Observation
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

func musicText(_ key: String, _ fallback: String) -> String {
    NSLocalizedString("waveM." + key, value: fallback, comment: "Music workspace")
}

enum MusicWorkspaceError: LocalizedError {
    case unavailable, busy, incomplete, protectedOutput
    var errorDescription: String? {
        switch self {
        case .unavailable: musicText("unavailable", "This selection is unavailable.")
        case .busy: musicText("bench.bypass", "Another private listening session is running. Stop it and try again.")
        case .incomplete: musicText("map.incomplete", "Resolve the gaps before playing or saving.")
        case .protectedOutput: musicText("output.protected", "This does not work with bit-perfect or DSD output. Turn that off in Audio settings and try again.")
        }
    }
}

extension MusicSurface {
    var musicTitle: String {
        switch self {
        case .map: musicText("map.title", "Sound Map")
        case .bench: musicText("bench.title", "Hold Bench")
        case .lines: musicText("lines.title", "Session Lines")
        case .rehearsal: musicText("deck.title", "Rehearsal")
        }
    }
}

@MainActor @Observable
final class MusicPage {
    let surface: MusicSurface
    var selection: MusicSelection?
    var track: Track?
    var art: NSImage?
    var message: String?
    let drawing = MapDrawing()
    let bench = HoldInstrument()
    let lines = CreditJourney()
    let deck = RehearsalDeck()
    /// The cover in `art`, and whether the one of `track` is still missing because another song was chosen meanwhile.
    private var artHash: String?
    private var awaitsArt = false

    init(_ route: WorkspaceRoute) {
        surface = route.surface
        selection = route.selection
        if let draft = route.draft { drawing.install(draft) }
    }

    func hydrate(_ db: LibraryDatabase) async {
        guard let id = selection?.trackID, track?.id != id || awaitsArt else { return }
        do {
            if track?.id != id {
                guard let item = try await db.fetchTrack(id: id) else { throw MusicWorkspaceError.unavailable }
                guard !Task.isCancelled, selection?.trackID == id else { return }
                awaitsArt = true
                track = item
            }
            if let hash = track?.artworkHash {
                if hash != artHash || art == nil {
                    if let data = try await db.fetchArtwork(hash: hash)?.data,
                       !Task.isCancelled, selection?.trackID == id {
                        let decoded = await Task.detached(priority: .userInitiated) {
                            CoverDataImage.image(data, maxPixels: 2_400)
                        }.value
                        if !Task.isCancelled, selection?.trackID == id {
                            art = decoded
                            artHash = hash
                            awaitsArt = false
                        }
                    } else if !Task.isCancelled, selection?.trackID == id {
                        art = nil
                        awaitsArt = false
                    }
                } else {
                    awaitsArt = false
                }
            } else {
                art = nil
                awaitsArt = false
            }
        } catch {
            if !Task.isCancelled, selection?.trackID == id { message = error.plainText }
        }
    }
}

@MainActor @Observable
final class MusicWorkspace: MusicRouting {
    @ObservationIgnored weak var state: AppState?
    let owner = UUID()
    private let detachedLibraryID = UUID()
    private(set) var stack: [MusicPage] = []
    var page: MusicPage? { stack.last }
    var libraryID: UUID { state?.musicRoot.musicLibraryID ?? detachedLibraryID }
    var lease: PrivateListenCoordinator? { state?.musicRoot.privateListen }
    @ObservationIgnored var preview: Task<Void, Never>? {
        didSet { if isPreviewing != (preview != nil) { isPreviewing = preview != nil } }
    }
    /// What the pages show of `preview`, which they cannot watch.
    private(set) var isPreviewing = false

    init(state: AppState) { self.state = state }

    deinit {
        preview?.cancel()
    }

    func show(_ route: WorkspaceRoute) { show(route, credit: nil, gatefold: false) }

    func show(_ route: WorkspaceRoute, credit: CreditID?, gatefold: Bool) {
        guard let state else { return }
        guard route.selection == nil || route.selection?.libraryID == libraryID else {
            page?.message = MusicWorkspaceError.unavailable.localizedDescription
            return
        }
        stopPreview()
        let next = MusicPage(route)
        next.lines.origin = credit
        next.deck.showSleeve = gatefold
        stack.append(next)
        if stack.count > 16 {
            stack.removeFirst(stack.count - 16)
        }
        state.showsMusicWorkspace = true
    }

    func navigate(_ surface: MusicSurface) {
        guard let state else { return }
        guard surface != page?.surface else { return }
        let currentSelection = page?.selection
        if let existingIndex = stack.lastIndex(where: { $0.surface == surface && $0.selection == currentSelection }) {
            stopPreview()
            let existing = stack.remove(at: existingIndex)
            stack.append(existing)
            state.showsMusicWorkspace = true
            return
        }
        show(.init(surface: surface, selection: currentSelection))
    }

    func select(_ id: UUID) {
        guard state != nil else { return }
        if page?.selection?.trackID != id {
            page?.selection = MusicSelection(libraryID: libraryID, trackID: id)
        }
    }

    func returnToOrigin() {
        stopPreview()
        _ = stack.popLast()
        // Back and Esc on the last page leave the workspace like Done, so the music does not stay slowed down.
        if stack.isEmpty { close() }
    }

    func close() {
        stopPreview()
        if let state {
            let engine = state.playbackEngine
            if engine.armedPracticeLoop != nil || engine.armedTrainingPlan != nil || !engine.effectivePracticeRatios.isUnity || engine.practiceDrive != .unity {
                Task { @MainActor in
                    await engine.restorePracticePlayback()
                }
            }
            state.showsMusicWorkspace = false
        }
        stack.removeAll()
    }

    func stopPreview() {
        preview?.cancel()
        preview = nil
        lease?.stop(owner: owner)
    }

    func audition(_ selection: MusicSelection) async throws {
        guard let db = state?.database,
              selection.libraryID == libraryID,
              let item = try await db.fetchTrack(id: selection.trackID),
              selection.libraryID == libraryID, !item.isOffline, !item.isCorrupt else {
            throw MusicWorkspaceError.unavailable
        }
        try Task.checkCancellation()
        let duration = item.effectiveDurationSeconds
        let start = selection.mediaRange?.lowerBound ?? duration * 0.25
        let end = min(duration, start + 6, selection.mediaRange?.upperBound ?? duration)
        guard start >= 0, start < end else { throw MusicWorkspaceError.unavailable }
        guard let root = state?.musicRoot, let lease else {
            throw MusicWorkspaceError.unavailable
        }
        try await lease.replay(state: root, owner: owner, duration: end - start) { [weak self] in
            guard let engine = self?.state?.playbackEngine else {
                throw MusicWorkspaceError.unavailable
            }
            try await engine.preview(track: item, range: start..<end)
        }
        try await Task.sleep(for: .seconds(end - start))
    }

    func commit(_ draft: RouteDraft, action: RouteCommit) async throws {
        let origin = page
        guard let root = state?.musicRoot else { throw MusicWorkspaceError.unavailable }
        let library = libraryID
        guard !root.isSwitchingLibrary, !draft.orderedIDs.isEmpty else { throw MusicWorkspaceError.unavailable }
        if let origin, origin.surface == .map {
            guard origin.drawing.canCommit, draft == origin.drawing.draft else { throw MusicWorkspaceError.incomplete }
        }
        let rows = try await root.database.fetchTracks(ids: draft.orderedIDs, includeBlobs: true)
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tracks = try draft.orderedIDs.map { id -> Track in
            guard let track = byID[id], !track.isOffline, !track.isCorrupt, !track.isSkippedInAutomation else {
                throw MusicWorkspaceError.unavailable
            }
            return track
        }
        try Task.checkCancellation()
        guard self.state != nil, library == libraryID, !root.isSwitchingLibrary, page === origin,
              origin?.surface != .map || (origin?.drawing.draft == draft && origin?.drawing.canCommit == true)
        else { throw CancellationError() }
        switch action {
        case .play:
            root.privateListen.stop(resume: false)
            await root.playTracks(tracks, startAt: 0)
        case .append:
            root.appendToQueue(tracks)
        case .savePlaylist(let name):
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw MusicWorkspaceError.incomplete }
            try await root.createManualPlaylistChecked(name: title, trackIDs: draft.orderedIDs)
        }
    }
}

struct MusicWorkspaceView: View {
    let workspace: MusicWorkspace
    @Environment(\.colorScheme) var scheme
    @Environment(\.skPalette) private var theme
    var palette: WaveKReferencePalette { .resolved(isDark: scheme == .dark).themed(theme.resolved) }

    var body: some View {
        if let page = workspace.page {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    Button(action: workspace.returnToOrigin) {
                        Label(musicText("back", "Back"), systemImage: "chevron.left")
                    }
                    ForEach(MusicSurface.allCases, id: \.self) { surface in
                        Button(surface.musicTitle) { workspace.navigate(surface) }
                            .buttonStyle(.plain)
                            .fontWeight(page.surface == surface ? .bold : .regular)
                            .padding(.vertical, 8)
                            .overlay(alignment: .bottom) {
                                if page.surface == surface { palette.terracottaLow.color.frame(height: 2) }
                            }
                    }
                    Spacer()
                    Button(musicText("done", "Done")) { workspace.close() }
                }
                .frame(height: 36)
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text(page.track?.displayTitle ?? page.surface.musicTitle)
                        .font(.system(size: 28, weight: .semibold)).lineLimit(1)
                    Text(page.track?.artistDisplay ?? "").lineLimit(1)
                    Spacer()
                    if let range = page.selection?.mediaRange {
                        Text(shownNumber("%.3f – %.3f s", range.lowerBound, range.upperBound)).monospacedDigit()
                    }
                }
                if let message = page.message {
                    Button(message) { page.message = nil }.foregroundStyle(palette.oxblood.color).buttonStyle(.plain)
                }
                Group {
                    switch page.surface {
                    case .map: SoundMapView(workspace: workspace, page: page, ink: palette)
                    case .bench: HoldBenchView(workspace: workspace, page: page, ink: palette)
                    case .lines: SessionLinesView(workspace: workspace, page: page, ink: palette)
                    case .rehearsal: RehearsalView(workspace: workspace, page: page, ink: palette)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(ObjectIdentifier(page))
                .task(id: page.selection?.trackID) {
                    if let db = workspace.state?.database {
                        await page.hydrate(db)
                    }
                }
            }
            .padding(24)
            .font(.system(size: 13))
            .foregroundStyle(palette.primaryInk.color)
            .tint(palette.primaryInk.color)
            .background(palette.instrumentPaper.color)
            .onDisappear { workspace.stopPreview() }
        }
    }
}
