import SwiftUI
import SonoKeepCore
import SonoKeepAudio

func wm(_ key: String) -> String {
    NSLocalizedString("waveM." + key, comment: "")
}

enum MobileMusicError: LocalizedError {
    case busy, unavailable, invalid
    var errorDescription: String? {
        switch self {
        case .busy: return wm("busy")
        case .unavailable: return wm("unavailable")
        case .invalid: return wm("invalid")
        }
    }
}

extension MusicSurface {
    var mobileTitle: String {
        switch self {
        case .map: return wm("map.title")
        case .bench: return wm("bench.title")
        case .lines: return wm("lines.title")
        case .rehearsal: return wm("deck.title")
        }
    }
}

@MainActor
final class MobileMusicWorkspace: ObservableObject, MusicRouting {
    let store: MobileLibraryStore
    let player: MobilePlaybackController
    let flight: MobileListeningFlightCoordinator
    @Published var path: [WorkspaceRoute] = []
    @Published var root: WorkspaceRoute?
    @Published var error: String?
    @Published var selection: MusicSelection?
    var credit: CreditID?
    private var lease: MobilePrivateListenCoordinator.Lease?
    private var auditionRevision = 0
    private var revision: UInt64 = 0

    init(store: MobileLibraryStore, player: MobilePlaybackController, importer: MobileImportManager) {
        self.store = store
        self.player = player
        self.flight = MobileListeningFlightCoordinator(player: player, importer: importer)
        player.engine.benchProbe.setLibraryID(store.musicLibraryID)
    }

    func select(_ id: UUID, range: Range<Double>? = nil) {
        let same = selection?.trackID == id
        selection = MusicSelection(libraryID: store.musicLibraryID, trackID: id,
                                   mediaRange: range ?? (same ? selection?.mediaRange : nil),
                                   editionID: same ? selection?.editionID : nil)
    }

    func open(_ surface: MusicSurface, track: Track? = nil, credit: CreditID? = nil, draft: RouteDraft? = nil) {
        self.credit = credit
        if let track = track ?? (surface == .bench || root == nil ? player.currentTrack : nil) {
            select(track.id)
        } else if selection == nil, let first = store.tracks.first { select(first.id) }
        revision &+= 1
        show(WorkspaceRoute(surface: surface, selection: selection, draft: draft, revision: revision))
    }

    func show(_ route: WorkspaceRoute) {
        guard route.selection == nil || route.selection?.libraryID == store.musicLibraryID else { return }
        stopListening()
        selection = route.selection ?? selection
        if root == nil { root = route } else { path.append(route) }
    }

    /// The page on top.
    var shownSurface: MusicSurface? { (path.last ?? root)?.surface }

    func returnToOrigin() {
        stopListening()
        if !path.isEmpty {
            path.removeLast()
            selection = path.last?.selection ?? root?.selection
        } else { root = nil }
    }

    func close() {
        stopListening()
        root = nil
        path = []
        error = nil
    }

    func stopListening() {
        auditionRevision += 1
        if let lease { player.privateListen.release(lease) }
        lease = nil
    }

    func audition(_ selection: MusicSelection) async throws {
        try await audition(selection, onLoss: {})
    }

    func audition(_ selection: MusicSelection, onLoss: @escaping () -> Void) async throws {
        guard selection.libraryID == store.musicLibraryID,
              let track = store.track(by: selection.trackID), track.canListenLocally else {
            throw MobileMusicError.unavailable
        }
        let duration = track.effectiveDurationSeconds
        let start = max(0, min(selection.mediaRange?.lowerBound ?? duration * 0.25, max(0, duration - 0.25)))
        let end = min(duration, start + 6, selection.mediaRange?.upperBound ?? duration)
        guard end > start else { throw MobileMusicError.invalid }
        try await listen(seconds: end - start, onLoss: onLoss) {
            try await self.player.engine.preview(track: track, range: start..<end)
        }
    }

    func listen(seconds: Double, onLoss: @escaping () -> Void = {}, play: () async throws -> Void) async throws {
        stopListening()
        let request = auditionRevision
        let token = try await player.privateListen.acquire(onLoss: onLoss)
        guard request == auditionRevision else { player.privateListen.release(token); return }
        lease = token
        do {
            try await play()
            player.privateListen.expire(token, after: seconds)
        } catch {
            player.privateListen.release(token)
            if request == auditionRevision { throw error }
        }
    }

    /// The song at hand. One that is only paused goes on where it stands, and its queue stays.
    func playSelection() async {
        guard let id = selection?.trackID, let track = store.track(by: id) else { return }
        if player.currentTrack?.id == id {
            player.resumePlayback()
            return
        }
        await player.play(tracks: [track], startingAt: 0)
        if let problem = player.lastPlaybackError { error = problem }
    }

    /// The songs of a list that `commit` accepts, in the same order.
    func playable(_ ids: [UUID]) async -> [UUID] {
        let rows = ids.compactMap { store.track(by: $0) }
        return await Task.detached(priority: .userInitiated) { Self.playable(rows) }.value
    }

    nonisolated static func playable(_ rows: [Track]) -> [UUID] {
        rows.filter { !$0.isSkippedInAutomation && $0.canListenLocally }.map(\.id)
    }

    func commit(_ draft: RouteDraft, action: RouteCommit) async throws {
        stopListening()
        await player.privateListen.waitForRestoration()
        let rows = try await store.database.fetchTracks(ids: Array(Set(draft.orderedIDs)), includeBlobs: false)
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = draft.orderedIDs.compactMap { byID[$0] }
        guard !ordered.isEmpty, ordered.count == draft.orderedIDs.count,
              ordered.allSatisfy({ $0.canListenLocally && !$0.isSkippedInAutomation }) else {
            throw MobileMusicError.unavailable
        }
        switch action {
        case .play: await player.play(tracks: ordered, startingAt: 0)
        case .append:
            player.enqueueLast(ordered)
            MobileHaptics.queueAdded()
        case .savePlaylist(let name):
            _ = try await store.createManualPlaylist(name: name, trackIDs: draft.orderedIDs)
            MobileHaptics.selectionConfirmed()
        }
    }

    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch is CancellationError { }
            catch { self.error = error.plainText }
        }
    }
}

extension Track {
    var canListenLocally: Bool {
        guard !isOffline, !isCorrupt, filePath.hasPrefix("/"), !filePath.hasPrefix("//") else { return false }
        let url = URL(fileURLWithPath: filePath)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .volumeIsLocalKey]),
              values.isRegularFile == true, values.isUbiquitousItem != true, values.volumeIsLocal != false else { return false }
        return FileManager.default.isReadableFile(atPath: filePath)
    }
}

private struct MusicWorkspaceKey: EnvironmentKey {
    static let defaultValue: MobileMusicWorkspace? = nil
}
private struct ShowsMusicKey: EnvironmentKey {
    static let defaultValue = false
}
private struct PresentMusicKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}
extension EnvironmentValues {
    var musicWorkspace: MobileMusicWorkspace? {
        get { self[MusicWorkspaceKey.self] }
        set { self[MusicWorkspaceKey.self] = newValue }
    }
    /// True for a view under the pages that `musicHost()` opens over it.
    var showsMusicWorkspace: Bool {
        get { self[ShowsMusicKey.self] }
        set { self[ShowsMusicKey.self] = newValue }
    }
    var presentMusicWorkspace: () -> Void {
        get { self[PresentMusicKey.self] }
        set { self[PresentMusicKey.self] = newValue }
    }
}

struct MusicEntry: View {
    @Environment(\.musicWorkspace) private var workspace
    @Environment(\.presentMusicWorkspace) private var present
    let surface: MusicSurface
    var track: Track? = nil
    var credit: CreditID? = nil
    var title: String? = nil
    /// Set for a row in a list, which gets this icon and an arrow like the other rows that open something.
    var rowIcon: String? = nil

    var body: some View {
        if let workspace {
            Button {
                workspace.open(surface, track: track, credit: credit)
                present()
            } label: {
                if let rowIcon {
                    HStack {
                        Label(title ?? surface.mobileTitle, systemImage: rowIcon)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.primary)
                    .contentShape(Rectangle())
                } else {
                    Text(title ?? surface.mobileTitle).frame(minWidth: 44, minHeight: 44, alignment: .leading)
                }
            }
        }
    }
}

private struct MusicHost: ViewModifier {
    @Environment(\.musicWorkspace) private var workspace
    @State private var presented = false
    @State private var place = SheetPlace()
    func body(content: Content) -> some View {
        content.environment(\.presentMusicWorkspace, { presented = true })
            .environment(\.showsMusicWorkspace, presented)
            .focusedSceneValue(\.musicCommand, { surface in
                // Its key pressed twice must not put the same page on top of itself, and behind another open sheet,
                // such as the tag editor, it would only come up once that one is closed.
                // A page inside the window can have a host of its own, so the open tool is asked, not this host.
                guard let workspace else { return }
                let isOpen = workspace.root != nil
                guard isOpen ? workspace.shownSurface != surface : !place.hasPageOnTop else { return }
                workspace.open(surface)
                if !isOpen { presented = true }
            })
            .background { SheetPlaceReader(place: place).accessibilityHidden(true) }
            .sheet(isPresented: $presented, onDismiss: { workspace?.close() }) {
                if let workspace {
                    MusicNavigation(workspace: workspace)
                        .mobileSheetTheme()
                        .mobilePresentationSizingPage()
                }
            }
    }
}

extension View {
    func musicHost() -> some View { modifier(MusicHost()) }
}

struct MusicNavigation: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.mobileThemePalette) private var theme

    var body: some View {
        NavigationStack(path: $workspace.path) {
            Group { if let root = workspace.root { destination(root) } }
                .navigationDestination(for: WorkspaceRoute.self) { destination($0) }
        }
        .onChange(of: workspace.root) { _, value in if value == nil { dismiss() } }
        .onChange(of: workspace.path) { old, path in
            if path.count < old.count {
                workspace.stopListening()
                workspace.selection = path.last?.selection ?? workspace.root?.selection
            }
        }
        .onChange(of: phase) { _, value in if value != .active { workspace.stopListening() } }
        .alert(wm("error"), isPresented: Binding(get: { workspace.error != nil },
                                                 set: { if !$0 { workspace.error = nil } })) {
            Button(wm("done")) { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    private func destination(_ route: WorkspaceRoute) -> some View {
        let ink = theme.instrument
        return VStack(alignment: .leading, spacing: 8) {
            if let selection = workspace.selection, let track = workspace.store.track(by: selection.trackID) {
                Text(track.displayTitle).font(.headline)
                if let range = selection.mediaRange {
                    Text(shownNumber("%.3f – %.3f s", range.lowerBound, range.upperBound))
                        .font(.callout.monospacedDigit())
                }
            }
            Divider()
            switch route.surface {
            case .map: MobileSoundMap(workspace: workspace, draft: route.draft)
            case .bench: MobileHoldBench(workspace: workspace)
            case .lines: MobileSessionLines(workspace: workspace)
            case .rehearsal: MobileGatefold(workspace: workspace)
            }
        }
        .padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(ink.primaryInk.color).background(ink.instrumentPaper.color)
        .tint(ink.terracottaLow.color)
        .navigationTitle(route.surface.mobileTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    ForEach(MusicSurface.allCases.filter { $0 != route.surface }, id: \.self) { surface in
                        Button(surface.mobileTitle) { workspace.open(surface) }
                    }
                } label: { Image(systemName: "book.pages").accessibilityLabel(wm("instruments")) }
            }
            ToolbarItem(placement: .confirmationAction) { Button(wm("done")) { dismiss() } }
        }
    }
}
