import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

/// Complete persistent draft state owned by `InspectorTagsDraftCoordinator` on `AppState` so unsaved
/// Inspector edits survive tab switches, cross-pane moves, and pane swaps without loss (H4).
internal struct InspectorTagsDraftSnapshot: Equatable {
    struct CustomRowEntry: Equatable {
        var key: String
        var value: String
    }

    var heldTracks: [Track]
    var dirtyFields: Set<String>
    var mixedFields: Set<String>
    var addedMultiValues: [String: [String]]
    var removedMultiValues: [String: [String]]
    var replacedMultiFields: Set<String>
    var title: String
    var album: String
    var trackNumber: String
    var trackTotal: String
    var discNumber: String
    var discTotal: String
    var year: String
    var originalYear: String
    var releaseDate: String
    var grouping: String
    var comment: String
    var recordLabel: String
    var catalogNumber: String
    var bpm: String
    var musicalKey: String
    var isCompilation: Bool
    var isGapless: Bool
    var artists: [String]
    var albumArtists: [String]
    var genres: [String]
    var composers: [String]
    var conductors: [String]
    var performers: [String]
    var moods: [String]
    var work: String
    var movement: String
    var movementNumber: String
    var movementTotal: String
    var orchestra: String
    var sortTitle: String
    var sortArtist: String
    var sortAlbum: String
    var sortAlbumArtist: String
    var sortComposer: String
    var rating: Int
    var isLoved: Bool
    var customRows: [CustomRowEntry]
    var removedCustomKeys: Set<String>

    func buildCommitPayload(tracksByID: [UUID: Track]) -> (tracks: [Track], operationName: String)? {
        let targetTracks = heldTracks.map { tracksByID[$0.id] ?? $0 }
        guard !dirtyFields.isEmpty, !targetTracks.isEmpty else { return nil }
        func multiOp(_ key: String, current: [String]) -> MultiValueOperation {
            if !mixedFields.contains(key) || replacedMultiFields.contains(key) {
                return .replace(current)
            }
            if let removed = removedMultiValues[key], !removed.isEmpty { return .remove(removed) }
            if let added = addedMultiValues[key], !added.isEmpty { return .add(added) }
            return .replace(current)
        }
        var changes = BatchTagChange()
        if dirtyFields.contains("title") { changes.title = title }
        if dirtyFields.contains("album") { changes.album = album }
        if dirtyFields.contains("artists") { changes.artists = multiOp("artists", current: artists) }
        if dirtyFields.contains("albumArtists") { changes.albumArtists = multiOp("albumArtists", current: albumArtists) }
        if dirtyFields.contains("genres") { changes.genres = multiOp("genres", current: genres) }
        if dirtyFields.contains("composers") { changes.composers = multiOp("composers", current: composers) }
        if dirtyFields.contains("conductors") { changes.conductors = multiOp("conductors", current: conductors) }
        if dirtyFields.contains("performers") { changes.performers = multiOp("performers", current: performers) }
        if dirtyFields.contains("moods") { changes.moods = multiOp("moods", current: moods) }
        if dirtyFields.contains("trackNumber"), let n = Int(trackNumber.trimmingCharacters(in: .whitespaces)) { changes.trackNumber = n }
        if dirtyFields.contains("trackTotal"), let n = Int(trackTotal.trimmingCharacters(in: .whitespaces)) { changes.trackTotal = n }
        if dirtyFields.contains("discNumber"), let n = Int(discNumber.trimmingCharacters(in: .whitespaces)) { changes.discNumber = n }
        if dirtyFields.contains("discTotal"), let n = Int(discTotal.trimmingCharacters(in: .whitespaces)) { changes.discTotal = n }
        if dirtyFields.contains("year"), let n = Int(year.trimmingCharacters(in: .whitespaces)) { changes.year = n }
        if dirtyFields.contains("originalYear"), let n = Int(originalYear.trimmingCharacters(in: .whitespaces)) { changes.originalYear = n }
        if dirtyFields.contains("bpm"), let n = Int(bpm.trimmingCharacters(in: .whitespaces)) { changes.bpm = n }
        if dirtyFields.contains("releaseDate") { changes.releaseDate = releaseDate }
        if dirtyFields.contains("grouping") { changes.grouping = grouping }
        if dirtyFields.contains("comment") { changes.comment = comment }
        if dirtyFields.contains("recordLabel") { changes.recordLabel = recordLabel }
        if dirtyFields.contains("catalogNumber") { changes.catalogNumber = catalogNumber }
        if dirtyFields.contains("musicalKey") { changes.musicalKey = musicalKey }
        if dirtyFields.contains("isCompilation") { changes.isCompilation = isCompilation }
        if dirtyFields.contains("isGapless") { changes.isGapless = isGapless }
        if dirtyFields.contains("work") { changes.work = work }
        if dirtyFields.contains("movement") { changes.movement = movement }
        if dirtyFields.contains("movementNumber"), let n = Int(movementNumber.trimmingCharacters(in: .whitespaces)) { changes.movementNumber = n }
        if dirtyFields.contains("movementTotal"), let n = Int(movementTotal.trimmingCharacters(in: .whitespaces)) { changes.movementTotal = n }
        if dirtyFields.contains("orchestra") { changes.orchestra = orchestra }
        if dirtyFields.contains("sortTitle") { changes.sortTitle = sortTitle }
        if dirtyFields.contains("sortArtist") { changes.sortArtist = sortArtist }
        if dirtyFields.contains("sortAlbum") { changes.sortAlbum = sortAlbum }
        if dirtyFields.contains("sortAlbumArtist") { changes.sortAlbumArtist = sortAlbumArtist }
        if dirtyFields.contains("sortComposer") { changes.sortComposer = sortComposer }
        if dirtyFields.contains("rating") { changes.rating = rating }
        for row in customRows where dirtyFields.contains("custom:\(row.key)") {
            let parts = row.value.components(separatedBy: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            changes.customFields[row.key] = .replace(parts)
        }
        for key in removedCustomKeys {
            changes.customFields[key] = .replace([])
        }
        let opName = targetTracks.count == 1
            ? "Inspector Edit (\(targetTracks[0].displayTitle))"
            : "Inspector Batch Edit (\(targetTracks.count) tracks)"
        let (updated, _) = TagWorkbench.batchEdit(tracks: targetTracks, changes: changes, operationName: opName)
        return (updated, opName)
    }

    static func empty(for tracks: [Track]) -> InspectorTagsDraftSnapshot {
        let first = tracks.first
        return InspectorTagsDraftSnapshot(
            heldTracks: tracks,
            dirtyFields: [],
            mixedFields: [],
            addedMultiValues: [:],
            removedMultiValues: [:],
            replacedMultiFields: [],
            title: first?.title ?? "",
            album: first?.album ?? "",
            trackNumber: first?.trackNumber.map(String.init) ?? "",
            trackTotal: first?.trackTotal.map(String.init) ?? "",
            discNumber: first?.discNumber.map(String.init) ?? "",
            discTotal: first?.discTotal.map(String.init) ?? "",
            year: first?.year.map(String.init) ?? "",
            originalYear: first?.originalYear.map(String.init) ?? "",
            releaseDate: first?.releaseDate ?? "",
            grouping: first?.grouping ?? "",
            comment: first?.comment ?? "",
            recordLabel: first?.recordLabel ?? "",
            catalogNumber: first?.catalogNumber ?? "",
            bpm: first?.bpm.map(String.init) ?? "",
            musicalKey: first?.musicalKey ?? "",
            isCompilation: first?.isCompilation ?? false,
            isGapless: first?.isGapless ?? false,
            artists: first?.artists ?? [],
            albumArtists: first?.albumArtists ?? [],
            genres: first?.genres ?? [],
            composers: first?.composers ?? [],
            conductors: first?.conductors ?? [],
            performers: first?.performers ?? [],
            moods: first?.moods ?? [],
            work: first?.work ?? "",
            movement: first?.movement ?? "",
            movementNumber: first?.movementNumber.map(String.init) ?? "",
            movementTotal: first?.movementTotal.map(String.init) ?? "",
            orchestra: first?.orchestra ?? "",
            sortTitle: first?.sortTitle ?? "",
            sortArtist: first?.sortArtist ?? "",
            sortAlbum: first?.sortAlbum ?? "",
            sortAlbumArtist: first?.sortAlbumArtist ?? "",
            sortComposer: first?.sortComposer ?? "",
            rating: first?.rating ?? 0,
            isLoved: first?.isLoved ?? false,
            customRows: [],
            removedCustomKeys: []
        )
    }
}

@MainActor
internal final class InspectorTagsDraftCoordinator: ObservableObject {
    @Published var hasUnsavedChanges: Bool = false
    /// Complete persisted draft snapshot surviving tab switches, cross-pane moves, and pane swaps (H4).
    var savedSnapshot: InspectorTagsDraftSnapshot? = nil
    var applyHandler: ((_ onComplete: (@MainActor (Bool) -> Void)?) async -> TagEditCommitOutcome)?
    var discardHandler: (() -> Void)?
    var buildCommitPayload: (() -> (tracks: [Track], operationName: String)?)?

    @discardableResult
    func apply(onComplete: (@MainActor (Bool) -> Void)? = nil) async -> TagEditCommitOutcome {
        guard let applyHandler else {
            onComplete?(false)
            return .committed(false)
        }
        return await applyHandler { [weak self] ok in
            if ok {
                self?.savedSnapshot = nil
                self?.hasUnsavedChanges = false
            }
            onComplete?(ok)
        }
    }

    func discard() {
        savedSnapshot = nil
        discardHandler?()
        hasUnsavedChanges = false
    }
}

public struct InspectorDrawerView: View {
    private enum PendingUnsavedAction {
        case switchTab(InspectorTab)
        case closeInspector
        case externalTransition(@MainActor () -> Void)
    }

    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    private var tagsDraftCoordinator: InspectorTagsDraftCoordinator { appState.inspectorTagsDraftCoordinator }
    @State private var heldTagTracks: [Track]? = nil
    @State private var lyricsFollowSelection: Bool = false
    @State private var pendingUnsavedAction: PendingUnsavedAction? = nil
    @State private var allowLeaveWithoutPrompt: Bool = false
    @State private var lastObservedInspectorTab: InspectorTab = .tags
    @State private var showEnableTagWriteConfirm: Bool = false

    public init() {}

    private var inspectedTracks: [Track] {
        // Audit #1: Never fall back to currentTrack while the user has rows selected (e.g. while resolving virtualized selection).
        if !appState.selectedTrackIDs.isEmpty {
            return appState.selectedTracks
        }
        if let current = appState.currentTrack {
            return [current]
        }
        return []
    }

    private var isShowingNowPlayingFallback: Bool {
        appState.selectedTrackIDs.isEmpty && appState.currentTrack != nil
    }

    private var primaryTrack: Track? {
        inspectedTracks.first
    }

    private var lyricsTargetTrack: Track? {
        if lyricsFollowSelection {
            return primaryTrack ?? appState.currentTrack
        }
        return appState.currentTrack ?? primaryTrack
    }

    private var headerTracks: [Track] {
        if appState.inspectorTab == .tags, let held = heldTagTracks, !held.isEmpty {
            return held
        }
        if appState.inspectorTab == .lyrics, let target = lyricsTargetTrack {
            return [target]
        }
        return inspectedTracks
    }

    private var isHeaderHoldingEdits: Bool {
        appState.inspectorTab == .tags && (heldTagTracks?.isEmpty == false)
    }

    private var isHeaderShowingNowPlaying: Bool {
        if isHeaderHoldingEdits { return false }
        if appState.inspectorTab == .lyrics && !lyricsFollowSelection && appState.currentTrack != nil {
            return true
        }
        return isShowingNowPlayingFallback
    }

    private var cueOnly: Bool {
        !headerTracks.isEmpty && headerTracks.allSatisfy { $0.cueSheetPath != nil || $0.cueTrackNumber != nil }
    }

    private var hasAnyCueSubtrack: Bool {
        headerTracks.contains(where: { $0.cueSheetPath != nil || $0.cueTrackNumber != nil })
    }

    private var inspectorTabSelection: Binding<InspectorTab> {
        Binding(
            get: { appState.inspectorTab },
            set: { requestedTab in
                guard requestedTab != appState.inspectorTab else { return }
                if appState.inspectorTab == .tags && tagsDraftCoordinator.hasUnsavedChanges && !allowLeaveWithoutPrompt {
                    pendingUnsavedAction = .switchTab(requestedTab)
                } else {
                    appState.inspectorTab = requestedTab
                }
            }
        )
    }

    private var inspectorTabPicker: some View {
        let isDisabled = inspectedTracks.isEmpty && heldTagTracks == nil
        return HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { tab in
                inspectorTabButton(for: tab)
            }
        }
        .padding(2)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(palette.hairline, lineWidth: 0.75)
        )
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1.0)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func inspectorTabButton(for tab: InspectorTab) -> some View {
        let active = inspectorTabSelection.wrappedValue == tab
        let labelColor: Color = active ? (palette.resolved?.accent.onFill.color ?? .white) : palette.secondaryInk
        let bgColor: Color = active ? palette.buttonFillColor : .clear
        return Button {
            inspectorTabSelection.wrappedValue = tab
        } label: {
            Text(tab.displayName)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(bgColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    public var body: some View {
        VStack(spacing: 0) {
            inspectorTabPicker

            Divider()

            if headerTracks.isEmpty {
                SonoKeepUnavailableView(
                    "No Selection",
                    systemImage: "info.circle",
                    description: Text("Select a track to see its tags and details.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                selectionHeader
                Divider()

                if let primary = primaryTrack {
                    InspectorAlbumNotesSection(track: primary)
                    Divider()
                }

                switch appState.inspectorTab {
                case .tags:
                    InspectorTagsEditorTab(
                        tracks: inspectedTracks,
                        heldTracksForHeader: $heldTagTracks,
                        draftCoordinator: tagsDraftCoordinator
                    )

                case .artwork:
                    if let primary = primaryTrack {
                        InspectorArtworkTab(tracks: inspectedTracks, primaryTrack: primary)
                    }

                case .lyrics:
                    if let target = lyricsTargetTrack {
                        InspectorLyricsTab(track: target, followSelection: $lyricsFollowSelection)
                    }

                case .details:
                    InspectorDetailsAndQualityTab(primaryTrack: primaryTrack)
                }
            }
        }
        .background(palette.background)
        .onAppear {
            lastObservedInspectorTab = appState.inspectorTab
            appState.hasUnsavedInspectorChanges = tagsDraftCoordinator.hasUnsavedChanges
            appState.inspectorUnsavedTransitionHandler = { continuation in
                if appState.inspectorTab == .tags && tagsDraftCoordinator.hasUnsavedChanges && !allowLeaveWithoutPrompt {
                    pendingUnsavedAction = .externalTransition(continuation)
                } else {
                    continuation()
                }
            }
        }
        .onChange(of: tagsDraftCoordinator.hasUnsavedChanges) { _, dirty in
            appState.hasUnsavedInspectorChanges = dirty
        }
        .onChange(of: appState.inspectorTab) { _, newTab in
            let oldTab = lastObservedInspectorTab
            if oldTab == .tags && newTab != .tags && tagsDraftCoordinator.hasUnsavedChanges && !allowLeaveWithoutPrompt {
                lastObservedInspectorTab = .tags
                appState.inspectorTab = .tags
                pendingUnsavedAction = .switchTab(newTab)
            } else {
                lastObservedInspectorTab = newTab
            }
        }
        .onChange(of: appState.showInspector) { _, newShown in
            if !newShown && appState.inspectorTab == .tags && tagsDraftCoordinator.hasUnsavedChanges && !allowLeaveWithoutPrompt {
                appState.showInspector = true
                pendingUnsavedAction = .closeInspector
            }
        }
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            // C4: Library switched across primary/secondary windows — discard stale Inspector tag drafts without popping prompts.
            allowLeaveWithoutPrompt = true
            pendingUnsavedAction = nil
            heldTagTracks = []
            tagsDraftCoordinator.discard()
            appState.hasUnsavedInspectorChanges = false
            Task { @MainActor in
                allowLeaveWithoutPrompt = false
            }
        }
        .onDisappear {
            // Preserve dirty drafts when Inspector remains mounted in another right-panel tab;
            // only clear handler when Inspector is genuinely removed from the arrangement.
            let stillInRightPanel = appState.studioWorkspace.rightPanelSlots.contains { slot in
                slot.tabs.contains { $0.content == .inspector }
            }
            if !stillInRightPanel {
                appState.inspectorUnsavedTransitionHandler = nil
                appState.hasUnsavedInspectorChanges = false
                if !appState.showInspector
                    && appState.inspectorTab == .tags
                    && tagsDraftCoordinator.hasUnsavedChanges
                    && !allowLeaveWithoutPrompt
                    && pendingUnsavedAction == nil
                {
                    handleUnexpectedCloseWithUnsavedEdits()
                }
            }
        }
        .alert(
            "Apply Unsaved Tag Changes?",
            isPresented: Binding(
                get: { pendingUnsavedAction != nil },
                set: { if !$0 { pendingUnsavedAction = nil } }
            )
        ) {
            Button("Apply") {
                let action = pendingUnsavedAction
                pendingUnsavedAction = nil
                Task {
                    // M4: Pass the continuation (tab switch / close) into requestTagEditCommit's completion
                    // so first-edit policy prompts run the continuation after confirmation and preserve edits on cancel.
                    _ = await tagsDraftCoordinator.apply { ok in
                        if ok, let action {
                            performPendingUnsavedAction(action)
                        }
                    }
                }
            }
            Button("Discard", role: .destructive) {
                let action = pendingUnsavedAction
                pendingUnsavedAction = nil
                tagsDraftCoordinator.discard()
                if let action {
                    performPendingUnsavedAction(action)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingUnsavedAction = nil
            }
        } message: {
            Text("You have unsaved tag edits. Apply them before continuing, or discard your changes.")
        }
    }

    private func performPendingUnsavedAction(_ action: PendingUnsavedAction) {
        allowLeaveWithoutPrompt = true
        appState.hasUnsavedInspectorChanges = false
        switch action {
        case .switchTab(let targetTab):
            appState.inspectorTab = targetTab
        case .closeInspector:
            appState.showInspector = false
        case .externalTransition(let continuation):
            continuation()
        }
        Task { @MainActor in
            allowLeaveWithoutPrompt = false
        }
    }

    private func handleUnexpectedCloseWithUnsavedEdits() {
        let payload = tagsDraftCoordinator.buildCommitPayload?()
        let alert = NSAlert()
        alert.messageText = "Apply Unsaved Tag Changes?"
        alert.informativeText = "You have unsaved tag edits. Apply them before closing the inspector, or discard your changes."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            // M4: Do NOT clear hasUnsavedChanges before the user answers the first-edit prompt;
            // if they cancel, keep edits intact and reopen the inspector so no input is lost.
            if let payload {
                Task {
                    _ = await appState.requestTagEditCommit(
                        updatedTracks: payload.tracks,
                        operationName: payload.operationName
                    ) { ok in
                        if ok {
                            tagsDraftCoordinator.hasUnsavedChanges = false
                        } else {
                            appState.showInspector = true
                        }
                    }
                }
            }
        case .alertSecondButtonReturn:
            tagsDraftCoordinator.discard()
        default:
            appState.showInspector = true
        }
    }

    private var selectionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let track = headerTracks.first {
                    CachedArtworkView(
                        hash: track.artworkHash,
                        fallbackPath: track.filePath,
                        size: 36,
                        cornerRadius: 4
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        if isHeaderHoldingEdits {
                            Text("Editing Held")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.accentText)
                                .textCase(.uppercase)
                        } else if isHeaderShowingNowPlaying {
                            Text("Now Playing")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                        }
                        if headerTracks.count == 1 {
                            Text(track.displayTitle)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            Text(track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("\(headerTracks.count) Tracks Selected")
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                            Text("Mixed fields preserved unless edited")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer()
            }

            if !cueOnly && appState.preferences.tagWritePolicy != .canWriteTags {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                        Text("Files won't change")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .help("Library Only mode: edits are saved in SonoKeep's library database and never modify audio files on disk.")

                    Spacer()
                    Button("Allow Writing…") {
                        showEnableTagWriteConfirm = true
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.accentText)
                    .help("Switch to Safe Tag Writing (saves a compact rollback backup before every file edit)")
                }
                .alert("Enable Safe Tag Writing?", isPresented: $showEnableTagWriteConfirm) {
                    Button("Enable Safe Tag Writing") {
                        appState.preferences.tagWritePolicy = .canWriteTags
                        appState.savePreferences()
                    }
                    Button("Keep Library Only", role: .cancel) {}
                } message: {
                    Text("SonoKeep will write tag and artwork edits to your audio files and automatically save an atomic rollback backup before every change. You can switch back to Library Only anytime in Settings.")
                }
            }

            if appState.inspectorTab == .tags && hasAnyCueSubtrack {
                HStack(spacing: 4) {
                    Image(systemName: "opticaldisc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("CUE tracks save to Library only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - 1. Inspector Tags Tab (Single & Safe Multi-Track Batch Editor)

private struct InspectorTagsEditorTab: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    let tracks: [Track]
    @Binding var heldTracksForHeader: [Track]?
    @ObservedObject var draftCoordinator: InspectorTagsDraftCoordinator

    private struct CustomRow: Identifiable, Equatable {
        let id = UUID()
        var key: String
        var value: String
    }

    // Hold currently edited tracks while unsaved edits exist so selection changes or track advances never discard work
    @State private var heldTracks: [Track] = []
    @State private var hasPendingSelectionChange: Bool = false
    @AppStorage("inspector.libraryOnlyCoachMarkDismissed") private var libraryOnlyCoachMarkDismissed: Bool = false
    @State private var showLibraryOnlyCoachMark: Bool = false

    // Track dirty fields so <Multiple Values> fields are NEVER overwritten unless explicitly edited
    @State private var dirtyFields: Set<String> = []
    @State private var mixedFields: Set<String> = []
    @State private var addedMultiValues: [String: [String]] = [:]
    @State private var removedMultiValues: [String: [String]] = [:]
    @State private var replacedMultiFields: Set<String> = []

    // Single-value string fields
    @State private var title: String = ""
    @State private var album: String = ""
    @State private var trackNumber: String = ""
    @State private var trackTotal: String = ""
    @State private var discNumber: String = ""
    @State private var discTotal: String = ""
    @State private var year: String = ""
    @State private var originalYear: String = ""
    @State private var releaseDate: String = ""
    @State private var grouping: String = ""
    @State private var comment: String = ""
    @State private var recordLabel: String = ""
    @State private var catalogNumber: String = ""
    @State private var bpm: String = ""
    @State private var musicalKey: String = ""
    @State private var isCompilation: Bool = false
    @State private var isGapless: Bool = false

    // Multi-value chip arrays
    @State private var artists: [String] = []
    @State private var albumArtists: [String] = []
    @State private var genres: [String] = []
    @State private var composers: [String] = []
    @State private var conductors: [String] = []
    @State private var performers: [String] = []
    @State private var moods: [String] = []

    // Classical fields
    @State private var work: String = ""
    @State private var movement: String = ""
    @State private var movementNumber: String = ""
    @State private var movementTotal: String = ""
    @State private var orchestra: String = ""

    // Sort tags
    @State private var sortTitle: String = ""
    @State private var sortArtist: String = ""
    @State private var sortAlbum: String = ""
    @State private var sortAlbumArtist: String = ""
    @State private var sortComposer: String = ""

    // Rating & Stats
    @State private var rating: Int = 0
    @State private var isLoved: Bool = false

    // Custom key-value fields
    @State private var customRows: [CustomRow] = []
    @State private var removedCustomKeys: Set<String> = []
    @State private var newCustomKey: String = ""
    @State private var newCustomValue: String = ""

    // Disclosure states
    @State private var showClassical: Bool = true
    @State private var showSortTags: Bool = false
    @State private var showCustomFields: Bool = false
    @State private var isApplying: Bool = false

    private struct SelectionDataSignature: Equatable {
        let trackIDs: [UUID]
        let tagDigest: Int
    }

    private var hasUnsavedChanges: Bool {
        !dirtyFields.isEmpty
    }

    private var activeTracks: [Track] {
        heldTracks.isEmpty ? tracks : heldTracks
    }

    /// Combines selected track IDs and a digest of editable tag fields (excluding rating/loved/playCount)
    /// so external inline or Tag Workbench edits refresh the Inspector immediately while rating/love clicks
    /// never disrupt dirty edits.
    private var selectionSignature: SelectionDataSignature {
        var hasher = Hasher()
        for t in tracks {
            hasher.combine(t.id)
            hasher.combine(t.title)
            hasher.combine(t.album)
            hasher.combine(t.artists)
            hasher.combine(t.albumArtists)
            hasher.combine(t.genres)
            hasher.combine(t.trackNumber)
            hasher.combine(t.trackTotal)
            hasher.combine(t.discNumber)
            hasher.combine(t.discTotal)
            hasher.combine(t.year)
            hasher.combine(t.originalYear)
            hasher.combine(t.releaseDate)
            hasher.combine(t.grouping)
            hasher.combine(t.comment)
            hasher.combine(t.recordLabel)
            hasher.combine(t.catalogNumber)
            hasher.combine(t.bpm)
            hasher.combine(t.musicalKey)
            hasher.combine(t.isCompilation)
            hasher.combine(t.isGapless)
            hasher.combine(t.composers)
            hasher.combine(t.conductors)
            hasher.combine(t.performers)
            hasher.combine(t.moods)
            hasher.combine(t.work)
            hasher.combine(t.movement)
            hasher.combine(t.movementNumber)
            hasher.combine(t.movementTotal)
            hasher.combine(t.orchestra)
            hasher.combine(t.sortTitle)
            hasher.combine(t.sortArtist)
            hasher.combine(t.sortAlbum)
            hasher.combine(t.sortAlbumArtist)
            hasher.combine(t.sortComposer)
            hasher.combine(t.customFields)
        }
        return SelectionDataSignature(trackIDs: tracks.map(\.id), tagDigest: hasher.finalize())
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasUnsavedChanges {
                unsavedEditsBanner
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ratingAndStatsBar

                    Divider()

                    VStack(alignment: .leading, spacing: 7) {
                        sectionTitle("Core Metadata")

                        trackedField("Title", key: "title", binding: $title)
                        multiValueEditor(title: "Artists", key: "artists", values: $artists)
                        trackedField("Album", key: "album", binding: $album)
                        multiValueEditor(title: "Album Artists", key: "albumArtists", values: $albumArtists)
                        multiValueEditor(title: "Genres", key: "genres", values: $genres)

                        HStack(spacing: 5) {
                            trackedField("Track #", key: "trackNumber", binding: $trackNumber)
                            trackedField("Of", key: "trackTotal", binding: $trackTotal)
                            trackedField("Disc #", key: "discNumber", binding: $discNumber)
                            trackedField("Of", key: "discTotal", binding: $discTotal)
                        }

                        HStack(spacing: 5) {
                            trackedField("Year", key: "year", binding: $year)
                            trackedField("Orig", key: "originalYear", binding: $originalYear)
                            trackedField("BPM", key: "bpm", binding: $bpm)
                            trackedField("Key", key: "musicalKey", binding: $musicalKey)
                        }

                        trackedField("Release Date", key: "releaseDate", binding: $releaseDate)
                        trackedField("Grouping", key: "grouping", binding: $grouping)
                        trackedField("Record Label", key: "recordLabel", binding: $recordLabel)
                        trackedField("Catalog #", key: "catalogNumber", binding: $catalogNumber)
                        trackedField("Comment", key: "comment", binding: $comment)

                        multiValueEditor(title: "Moods", key: "moods", values: $moods)

                        HStack(spacing: 14) {
                            let compMixed = mixedFields.contains("isCompilation") && !dirtyFields.contains("isCompilation")
                            let gapMixed = mixedFields.contains("isGapless") && !dirtyFields.contains("isGapless")
                            Toggle(compMixed ? "Compilation (Mixed)" : "Compilation", isOn: Binding(
                                get: { isCompilation },
                                set: { isCompilation = $0; dirtyFields.insert("isCompilation") }
                            ))
                            Toggle(gapMixed ? "Gapless (Mixed)" : "Gapless", isOn: Binding(
                                get: { isGapless },
                                set: { isGapless = $0; dirtyFields.insert("isGapless") }
                            ))
                        }
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    }

                    Divider()

                    DisclosureGroup("Classical", isExpanded: $showClassical) {
                        VStack(alignment: .leading, spacing: 7) {
                            multiValueEditor(title: "Composers", key: "composers", values: $composers)
                            trackedField("Work", key: "work", binding: $work)
                            trackedField("Movement", key: "movement", binding: $movement)
                            HStack(spacing: 5) {
                                trackedField("Mvt #", key: "movementNumber", binding: $movementNumber)
                                trackedField("Mvt Total", key: "movementTotal", binding: $movementTotal)
                            }
                            multiValueEditor(title: "Conductors", key: "conductors", values: $conductors)
                            multiValueEditor(title: "Performers", key: "performers", values: $performers)
                            trackedField("Orchestra", key: "orchestra", binding: $orchestra)
                        }
                        .padding(.top, 5)
                    }
                    .font(.caption.weight(.semibold))

                    Divider()

                    DisclosureGroup("Sort Tags", isExpanded: $showSortTags) {
                        VStack(alignment: .leading, spacing: 7) {
                            trackedField("Sort Title", key: "sortTitle", binding: $sortTitle)
                            trackedField("Sort Artist", key: "sortArtist", binding: $sortArtist)
                            trackedField("Sort Album", key: "sortAlbum", binding: $sortAlbum)
                            trackedField("Sort Album Artist", key: "sortAlbumArtist", binding: $sortAlbumArtist)
                            trackedField("Sort Composer", key: "sortComposer", binding: $sortComposer)
                        }
                        .padding(.top, 5)
                    }
                    .font(.caption.weight(.semibold))

                    Divider()

                    DisclosureGroup("Custom Fields (\(customRows.count))", isExpanded: $showCustomFields) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach($customRows) { $row in
                                let customKey = "custom:\(row.key)"
                                let isCustomMixed = mixedFields.contains(customKey) && !dirtyFields.contains(customKey)
                                HStack(spacing: 4) {
                                    Text(row.key)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(palette.secondaryInk)
                                        .frame(width: 84, alignment: .leading)
                                        .lineLimit(1)
                                    TextField(isCustomMixed ? "<Multiple Values>" : "Value", text: Binding(
                                        get: { row.value },
                                        set: {
                                            row.value = $0
                                            dirtyFields.insert(customKey)
                                        }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .accessibilityLabel("Custom field \(row.key)")
                                    .onSubmit { submitEditsIfDirty() }

                                    Button {
                                        let key = row.key
                                        customRows.removeAll { $0.id == row.id }
                                        removedCustomKeys.insert(key)
                                        dirtyFields.insert("custom:\(key)")
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove custom field \(row.key)")
                                }
                            }

                            HStack(spacing: 4) {
                                TextField("KEY", text: $newCustomKey)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(width: 88)
                                    .accessibilityLabel("New custom field key")
                                    .onSubmit { addCustomFieldRow() }
                                TextField("Value (semicolon separated)", text: $newCustomValue)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .accessibilityLabel("New custom field value")
                                    .onSubmit { addCustomFieldRow() }
                                Button {
                                    addCustomFieldRow()
                                } label: {
                                    Image(systemName: "plus.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(palette.accentText)
                                .disabled(newCustomKey.trimmingCharacters(in: .whitespaces).isEmpty)
                                .accessibilityLabel("Add custom field")
                            }
                            .padding(.top, 2)
                        }
                        .padding(.top, 5)
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(10)
            }

            Divider()

            VStack(spacing: 6) {
                if showLibraryOnlyCoachMark && appState.preferences.tagWritePolicy != .canWriteTags {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Saved to Library Only")
                            .font(.caption.weight(.semibold))
                        Text("Your audio files on disk were not modified. Turn on Safe Tag Writing if you also want edits written into your files.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Button("Enable Safe Tag Writing") {
                                appState.preferences.tagWritePolicy = .canWriteTags
                                appState.savePreferences()
                                libraryOnlyCoachMarkDismissed = true
                                showLibraryOnlyCoachMark = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("Got It") {
                                libraryOnlyCoachMarkDismissed = true
                                showLibraryOnlyCoachMark = false
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
                }

                let isWritingToFiles = appState.preferences.tagWritePolicy == .canWriteTags && heldTracks.contains { $0.cueSheetPath == nil && $0.cueTrackNumber == nil }
                let saveDestination = isWritingToFiles ? "Files" : "Library"
                Button {
                    Task { await applyEdits() }
                } label: {
                    if isApplying {
                        Text("Saving to \(saveDestination)")
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(dirtyFields.isEmpty
                             ? "No changes"
                             : (dirtyFields.count == 1 ? "Save 1 Change to \(saveDestination)" : "Save \(dirtyFields.count) Changes to \(saveDestination)"))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(StudioPrimaryButton())
                .controlSize(.small)
                .disabled(dirtyFields.isEmpty || isApplying)

                HStack(spacing: 6) {
                    Button("Tag Workbench") {
                        appState.destination = .tagWorkbench
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)

                    if !dirtyFields.isEmpty {
                        Button("Discard") {
                            discardEditsAndReload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(8)
            .background(palette.surface)
        }
        .onAppear {
            if let persisted = draftCoordinator.savedSnapshot, !persisted.dirtyFields.isEmpty {
                // H4: Restore complete dirty draft seamlessly after cross-pane move or pane swap.
                restore(from: persisted)
                hasPendingSelectionChange = tracks.map(\.id) != persisted.heldTracks.map(\.id)
                heldTracksForHeader = persisted.heldTracks
            } else {
                heldTracks = tracks
                hasPendingSelectionChange = false
                heldTracksForHeader = nil
                loadFromTracks(tracks)
            }
            syncDraftCoordinator()
        }
        .onChange(of: hasUnsavedChanges) { _, unsaved in
            heldTracksForHeader = unsaved ? heldTracks : nil
            draftCoordinator.hasUnsavedChanges = unsaved
            syncDraftCoordinator()
        }
        .onChange(of: dirtyFields) { _, _ in
            syncDraftCoordinator()
        }
        .onChange(of: heldTracks) { _, currentHeld in
            if hasUnsavedChanges {
                heldTracksForHeader = currentHeld
            }
            syncDraftCoordinator()
        }
        .onDisappear {
            if !dirtyFields.isEmpty {
                draftCoordinator.savedSnapshot = captureDraftSnapshot()
            } else {
                draftCoordinator.savedSnapshot = nil
            }
            heldTracksForHeader = nil
        }
        .onChange(of: selectionSignature) { _, _ in
            if hasUnsavedChanges {
                if tracks.map(\.id) != heldTracks.map(\.id) {
                    hasPendingSelectionChange = true
                    heldTracksForHeader = heldTracks
                }
            } else {
                heldTracks = tracks
                hasPendingSelectionChange = false
                heldTracksForHeader = nil
                loadFromTracks(tracks)
            }
        }
        .onChange(of: tracks.first?.rating) { _, newRating in
            if !hasUnsavedChanges, activeTracks.count == 1, !dirtyFields.contains("rating"), let newRating {
                rating = newRating
            }
        }
        .onChange(of: tracks.first?.isLoved) { _, newLoved in
            if !hasUnsavedChanges, activeTracks.count == 1, !dirtyFields.contains("isLoved"), let newLoved {
                isLoved = newLoved
            }
        }
    }

    private var unsavedEditsBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil.circle.fill")
                .font(.caption)
                .foregroundStyle(palette.accentText)
            VStack(alignment: .leading, spacing: 1) {
                Text(hasPendingSelectionChange ? "Unsaved edits held" : "Unsaved edits")
                    .font(.caption.weight(.semibold))
                if hasPendingSelectionChange {
                    let targetLabel = activeTracks.count == 1
                        ? activeTracks[0].displayTitle
                        : "\(activeTracks.count) tracks"
                    Text("Editing \(targetLabel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button("Discard") {
                discardEditsAndReload()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button("Apply") {
                Task { await applyEdits() }
            }
            .buttonStyle(StudioPrimaryButton())
            .tint(palette.buttonTint)
            .controlSize(.mini)
            .disabled(isApplying)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(palette.accent.opacity(0.08))
    }

    private func submitEditsIfDirty() {
        guard hasUnsavedChanges && !isApplying else { return }
        Task { await applyEdits() }
    }

    private func discardEditsAndReload() {
        draftCoordinator.savedSnapshot = nil
        heldTracks = tracks
        hasPendingSelectionChange = false
        loadFromTracks(tracks)
        draftCoordinator.hasUnsavedChanges = false
    }

    private func captureDraftSnapshot() -> InspectorTagsDraftSnapshot {
        InspectorTagsDraftSnapshot(
            heldTracks: heldTracks,
            dirtyFields: dirtyFields,
            mixedFields: mixedFields,
            addedMultiValues: addedMultiValues,
            removedMultiValues: removedMultiValues,
            replacedMultiFields: replacedMultiFields,
            title: title,
            album: album,
            trackNumber: trackNumber,
            trackTotal: trackTotal,
            discNumber: discNumber,
            discTotal: discTotal,
            year: year,
            originalYear: originalYear,
            releaseDate: releaseDate,
            grouping: grouping,
            comment: comment,
            recordLabel: recordLabel,
            catalogNumber: catalogNumber,
            bpm: bpm,
            musicalKey: musicalKey,
            isCompilation: isCompilation,
            isGapless: isGapless,
            artists: artists,
            albumArtists: albumArtists,
            genres: genres,
            composers: composers,
            conductors: conductors,
            performers: performers,
            moods: moods,
            work: work,
            movement: movement,
            movementNumber: movementNumber,
            movementTotal: movementTotal,
            orchestra: orchestra,
            sortTitle: sortTitle,
            sortArtist: sortArtist,
            sortAlbum: sortAlbum,
            sortAlbumArtist: sortAlbumArtist,
            sortComposer: sortComposer,
            rating: rating,
            isLoved: isLoved,
            customRows: customRows.map { .init(key: $0.key, value: $0.value) },
            removedCustomKeys: removedCustomKeys
        )
    }

    private func restore(from s: InspectorTagsDraftSnapshot) {
        heldTracks = s.heldTracks
        dirtyFields = s.dirtyFields
        mixedFields = s.mixedFields
        addedMultiValues = s.addedMultiValues
        removedMultiValues = s.removedMultiValues
        replacedMultiFields = s.replacedMultiFields
        title = s.title
        album = s.album
        trackNumber = s.trackNumber
        trackTotal = s.trackTotal
        discNumber = s.discNumber
        discTotal = s.discTotal
        year = s.year
        originalYear = s.originalYear
        releaseDate = s.releaseDate
        grouping = s.grouping
        comment = s.comment
        recordLabel = s.recordLabel
        catalogNumber = s.catalogNumber
        bpm = s.bpm
        musicalKey = s.musicalKey
        isCompilation = s.isCompilation
        isGapless = s.isGapless
        artists = s.artists
        albumArtists = s.albumArtists
        genres = s.genres
        composers = s.composers
        conductors = s.conductors
        performers = s.performers
        moods = s.moods
        work = s.work
        movement = s.movement
        movementNumber = s.movementNumber
        movementTotal = s.movementTotal
        orchestra = s.orchestra
        sortTitle = s.sortTitle
        sortArtist = s.sortArtist
        sortAlbum = s.sortAlbum
        sortAlbumArtist = s.sortAlbumArtist
        sortComposer = s.sortComposer
        rating = s.rating
        isLoved = s.isLoved
        customRows = s.customRows.map { CustomRow(key: $0.key, value: $0.value) }
        removedCustomKeys = s.removedCustomKeys
    }

    private func syncDraftCoordinator() {
        draftCoordinator.hasUnsavedChanges = hasUnsavedChanges
        draftCoordinator.savedSnapshot = hasUnsavedChanges ? captureDraftSnapshot() : nil
        draftCoordinator.applyHandler = { onComplete in
            await applyEdits(onComplete: onComplete)
        }
        draftCoordinator.discardHandler = {
            discardEditsAndReload()
        }
        draftCoordinator.buildCommitPayload = {
            buildCommitPayload()
        }
    }

    // MARK: - Rating & Play Stats (Monochrome)

    private var ratingAndStatsBar: some View {
        let statsTracks = activeTracks
        let totalPlays = statsTracks.reduce(0) { $0 + $1.playCount }
        let totalSkips = statsTracks.reduce(0) { $0 + $1.skipCount }
        let lastPlayed = statsTracks.compactMap(\.lastPlayed).max()

        let isRatingMixed = mixedFields.contains("rating") && !dirtyFields.contains("rating")
        let isLovedMixed = mixedFields.contains("isLoved") && !dirtyFields.contains("isLoved")
        let allSkipped = !statsTracks.isEmpty && statsTracks.allSatisfy(\.isSkippedInAutomation)
        let anySkipped = statsTracks.contains(where: \.isSkippedInAutomation)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HalfStarRatingControl(
                    rating: rating,
                    isSkippedInAutomation: allSkipped,
                    starSize: 12,
                    isMixed: isRatingMixed
                ) { newRating in
                    rating = newRating
                    if statsTracks.count == 1, let first = statsTracks.first {
                        Task { await appState.setTrackRating(trackID: first.id, rating: newRating) }
                    } else {
                        dirtyFields.insert("rating")
                    }
                }

                if isRatingMixed {
                    Text("(Mixed)")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }

                Spacer()

                HStack(spacing: 4) {
                    if isLovedMixed {
                        Text("(Mixed)")
                            .font(.caption2)
                            .foregroundStyle(palette.tertiaryInk)
                    }
                    Button {
                        let nextLoved = !isLoved
                        isLoved = nextLoved
                        if statsTracks.count == 1, let first = statsTracks.first {
                            Task { await appState.setTrackLoved(trackID: first.id, isLoved: nextLoved) }
                        } else {
                            dirtyFields.insert("isLoved")
                        }
                    } label: {
                        Image(systemName: isLoved ? "heart.fill" : "heart")
                            .font(.caption)
                            .foregroundStyle(isLoved ? palette.accent : palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help(isLoved ? "Loved" : "Mark as Loved")
                    .accessibilityLabel(isLoved ? "Remove Loved status" : "Mark as Loved")
                    .accessibilityValue(isLovedMixed ? "Mixed" : (isLoved ? "Loved" : "Not loved"))
                }
            }

            if !statsTracks.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: Binding(
                        get: { allSkipped },
                        set: { nextSkipped in
                            let ids = statsTracks.map(\.id)
                            Task { await appState.setTracksSkippedInAutomation(trackIDs: ids, isSkipped: nextSkipped) }
                        }
                    )) {
                        HStack(spacing: 5) {
                            Image(systemName: "nosign")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(anySkipped ? palette.criticalTextColor : palette.secondaryInk)
                            Text("Skip in Automation")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.ink)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                    Text("Skipped in Shuffle and Auto-DJ. You can still play this track manually.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                Text("\(totalPlays) plays")
                Text("·")
                Text("\(totalSkips) skips")
                if let last = lastPlayed {
                    Text("·")
                    Text(WorkbenchFormatters.relativeDate(last))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func trackedField(_ label: String, key: String, binding: Binding<String>) -> some View {
        let isMixed = mixedFields.contains(key) && !dirtyFields.contains(key)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if dirtyFields.contains(key) {
                    Circle().fill(palette.accent).frame(width: 5, height: 5)
                }
            }
            TextField(isMixed ? "<Multiple Values>" : "", text: Binding(
                get: { binding.wrappedValue },
                set: { newVal in
                    binding.wrappedValue = newVal
                    dirtyFields.insert(key)
                }
            ))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .onSubmit { submitEditsIfDirty() }
        }
    }

    private func addCustomFieldRow() {
        let cleanKey = newCustomKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return }
        if let idx = customRows.firstIndex(where: { $0.key.caseInsensitiveCompare(cleanKey) == .orderedSame }) {
            customRows[idx].value = newCustomValue
        } else {
            customRows.append(CustomRow(key: cleanKey, value: newCustomValue))
        }
        removedCustomKeys.remove(cleanKey)
        dirtyFields.insert("custom:\(cleanKey)")
        newCustomKey = ""
        newCustomValue = ""
    }

    // MARK: - Load & Mixed-Value Detection

    private func multiValueEditor(title: String, key: String, values: Binding<[String]>) -> some View {
        let isFieldMixed = mixedFields.contains(key)
        let isReplacing = replacedMultiFields.contains(key)
        return MultiValueChipEditor(
            title: title,
            values: values,
            isMixed: isFieldMixed,
            isReplacingAll: isReplacing,
            trackCount: activeTracks.count,
            isDirty: dirtyFields.contains(key),
            onAddValues: { added in
                if isFieldMixed && !isReplacing {
                    var currentAdded = addedMultiValues[key] ?? []
                    var currentRemoved = removedMultiValues[key] ?? []
                    for item in added {
                        currentRemoved.removeAll { $0.caseInsensitiveCompare(item) == .orderedSame }
                        if !currentAdded.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) {
                            currentAdded.append(item)
                        }
                    }
                    addedMultiValues[key] = currentAdded
                    removedMultiValues[key] = currentRemoved
                }
                dirtyFields.insert(key)
            },
            onRemoveValue: { removed in
                if isFieldMixed && !isReplacing {
                    var currentAdded = addedMultiValues[key] ?? []
                    var currentRemoved = removedMultiValues[key] ?? []
                    let wasNewlyAdded = currentAdded.contains { $0.caseInsensitiveCompare(removed) == .orderedSame }
                    currentAdded.removeAll { $0.caseInsensitiveCompare(removed) == .orderedSame }
                    if !wasNewlyAdded && !currentRemoved.contains(where: { $0.caseInsensitiveCompare(removed) == .orderedSame }) {
                        currentRemoved.append(removed)
                    }
                    addedMultiValues[key] = currentAdded
                    removedMultiValues[key] = currentRemoved
                }
                dirtyFields.insert(key)
            },
            onReplaceAll: {
                replacedMultiFields.insert(key)
                addedMultiValues.removeValue(forKey: key)
                removedMultiValues.removeValue(forKey: key)
                dirtyFields.insert(key)
            }
        )
    }

    private func loadFromTracks(_ sourceTracks: [Track]) {
        dirtyFields.removeAll()
        mixedFields.removeAll()
        addedMultiValues.removeAll()
        removedMultiValues.removeAll()
        replacedMultiFields.removeAll()
        removedCustomKeys.removeAll()

        func unifiedString(_ key: String, extractor: (Track) -> String) -> String {
            let vals = Set(sourceTracks.map(extractor))
            if vals.count == 1, let only = vals.first { return only }
            if vals.count > 1 { mixedFields.insert(key) }
            return ""
        }

        func unifiedArray(_ key: String, extractor: (Track) -> [String]) -> [String] {
            let arrays = sourceTracks.map(extractor)
            guard let first = arrays.first else { return [] }
            if arrays.allSatisfy({ $0 == first }) { return first }
            mixedFields.insert(key)
            var common = Set(first)
            for arr in arrays.dropFirst() {
                common.formIntersection(arr)
            }
            return first.filter { common.contains($0) }
        }

        title = unifiedString("title") { $0.title }
        album = unifiedString("album") { $0.album }
        trackNumber = unifiedString("trackNumber") { $0.trackNumber.map(String.init) ?? "" }
        trackTotal = unifiedString("trackTotal") { $0.trackTotal.map(String.init) ?? "" }
        discNumber = unifiedString("discNumber") { $0.discNumber.map(String.init) ?? "" }
        discTotal = unifiedString("discTotal") { $0.discTotal.map(String.init) ?? "" }
        year = unifiedString("year") { $0.year.map(String.init) ?? "" }
        originalYear = unifiedString("originalYear") { $0.originalYear.map(String.init) ?? "" }
        releaseDate = unifiedString("releaseDate") { $0.releaseDate ?? "" }
        grouping = unifiedString("grouping") { $0.grouping ?? "" }
        comment = unifiedString("comment") { $0.comment ?? "" }
        recordLabel = unifiedString("recordLabel") { $0.recordLabel ?? "" }
        catalogNumber = unifiedString("catalogNumber") { $0.catalogNumber ?? "" }
        bpm = unifiedString("bpm") { $0.bpm.map(String.init) ?? "" }
        musicalKey = unifiedString("musicalKey") { $0.musicalKey ?? "" }

        artists = unifiedArray("artists") { $0.artists }
        albumArtists = unifiedArray("albumArtists") { $0.albumArtists }
        genres = unifiedArray("genres") { $0.genres }
        composers = unifiedArray("composers") { $0.composers }
        conductors = unifiedArray("conductors") { $0.conductors }
        performers = unifiedArray("performers") { $0.performers }
        moods = unifiedArray("moods") { $0.moods }

        work = unifiedString("work") { $0.work ?? "" }
        movement = unifiedString("movement") { $0.movement ?? "" }
        movementNumber = unifiedString("movementNumber") { $0.movementNumber.map(String.init) ?? "" }
        movementTotal = unifiedString("movementTotal") { $0.movementTotal.map(String.init) ?? "" }
        orchestra = unifiedString("orchestra") { $0.orchestra ?? "" }

        sortTitle = unifiedString("sortTitle") { $0.sortTitle ?? "" }
        sortArtist = unifiedString("sortArtist") { $0.sortArtist ?? "" }
        sortAlbum = unifiedString("sortAlbum") { $0.sortAlbum ?? "" }
        sortAlbumArtist = unifiedString("sortAlbumArtist") { $0.sortAlbumArtist ?? "" }
        sortComposer = unifiedString("sortComposer") { $0.sortComposer ?? "" }

        let compVals = Set(sourceTracks.map(\.isCompilation))
        if compVals.count > 1 { mixedFields.insert("isCompilation") }
        isCompilation = compVals.count == 1 ? (compVals.first ?? false) : false
        let gapVals = Set(sourceTracks.map(\.isGapless))
        if gapVals.count > 1 { mixedFields.insert("isGapless") }
        isGapless = gapVals.count == 1 ? (gapVals.first ?? false) : false

        let ratings = Set(sourceTracks.map(\.rating))
        if ratings.count > 1 { mixedFields.insert("rating") }
        rating = ratings.count == 1 ? (ratings.first ?? 0) : 0
        let loveds = Set(sourceTracks.map(\.isLoved))
        if loveds.count > 1 { mixedFields.insert("isLoved") }
        isLoved = loveds.count == 1 ? (loveds.first ?? false) : false

        var allKeys = Set<String>()
        for t in sourceTracks { allKeys.formUnion(t.customFields.keys) }
        customRows = allKeys.sorted().map { key in
            let vals = Set(sourceTracks.map { ($0.customFields[key] ?? []).joined(separator: "; ") })
            if vals.count > 1 { mixedFields.insert("custom:\(key)") }
            return CustomRow(key: key, value: vals.count == 1 ? (vals.first ?? "") : "")
        }
    }

    // MARK: - Commit Only Dirty Fields

    private func multiOp(_ key: String, current: [String]) -> MultiValueOperation {
        if !mixedFields.contains(key) || replacedMultiFields.contains(key) {
            return .replace(current)
        }
        if let removed = removedMultiValues[key], !removed.isEmpty {
            return .remove(removed)
        }
        if let added = addedMultiValues[key], !added.isEmpty {
            return .add(added)
        }
        return .replace(current)
    }

    private func buildCommitPayload() -> (tracks: [Track], operationName: String)? {
        let targetTracks = activeTracks.map { appState.tracksByID[$0.id] ?? $0 }
        guard !dirtyFields.isEmpty, !targetTracks.isEmpty else { return nil }

        var changes = BatchTagChange()
        if dirtyFields.contains("title") { changes.title = title }
        if dirtyFields.contains("album") { changes.album = album }
        if dirtyFields.contains("artists") { changes.artists = multiOp("artists", current: artists) }
        if dirtyFields.contains("albumArtists") { changes.albumArtists = multiOp("albumArtists", current: albumArtists) }
        if dirtyFields.contains("genres") { changes.genres = multiOp("genres", current: genres) }
        if dirtyFields.contains("composers") { changes.composers = multiOp("composers", current: composers) }
        if dirtyFields.contains("conductors") { changes.conductors = multiOp("conductors", current: conductors) }
        if dirtyFields.contains("performers") { changes.performers = multiOp("performers", current: performers) }
        if dirtyFields.contains("moods") { changes.moods = multiOp("moods", current: moods) }

        if dirtyFields.contains("trackNumber"), let n = Int(trackNumber.trimmingCharacters(in: .whitespaces)) { changes.trackNumber = n }
        if dirtyFields.contains("trackTotal"), let n = Int(trackTotal.trimmingCharacters(in: .whitespaces)) { changes.trackTotal = n }
        if dirtyFields.contains("discNumber"), let n = Int(discNumber.trimmingCharacters(in: .whitespaces)) { changes.discNumber = n }
        if dirtyFields.contains("discTotal"), let n = Int(discTotal.trimmingCharacters(in: .whitespaces)) { changes.discTotal = n }
        if dirtyFields.contains("year"), let n = Int(year.trimmingCharacters(in: .whitespaces)) { changes.year = n }
        if dirtyFields.contains("originalYear"), let n = Int(originalYear.trimmingCharacters(in: .whitespaces)) { changes.originalYear = n }
        if dirtyFields.contains("bpm"), let n = Int(bpm.trimmingCharacters(in: .whitespaces)) { changes.bpm = n }

        if dirtyFields.contains("releaseDate") { changes.releaseDate = releaseDate }
        if dirtyFields.contains("grouping") { changes.grouping = grouping }
        if dirtyFields.contains("comment") { changes.comment = comment }
        if dirtyFields.contains("recordLabel") { changes.recordLabel = recordLabel }
        if dirtyFields.contains("catalogNumber") { changes.catalogNumber = catalogNumber }
        if dirtyFields.contains("musicalKey") { changes.musicalKey = musicalKey }
        if dirtyFields.contains("isCompilation") { changes.isCompilation = isCompilation }
        if dirtyFields.contains("isGapless") { changes.isGapless = isGapless }

        if dirtyFields.contains("work") { changes.work = work }
        if dirtyFields.contains("movement") { changes.movement = movement }
        if dirtyFields.contains("movementNumber"), let n = Int(movementNumber.trimmingCharacters(in: .whitespaces)) { changes.movementNumber = n }
        if dirtyFields.contains("movementTotal"), let n = Int(movementTotal.trimmingCharacters(in: .whitespaces)) { changes.movementTotal = n }
        if dirtyFields.contains("orchestra") { changes.orchestra = orchestra }

        if dirtyFields.contains("sortTitle") { changes.sortTitle = sortTitle }
        if dirtyFields.contains("sortArtist") { changes.sortArtist = sortArtist }
        if dirtyFields.contains("sortAlbum") { changes.sortAlbum = sortAlbum }
        if dirtyFields.contains("sortAlbumArtist") { changes.sortAlbumArtist = sortAlbumArtist }
        if dirtyFields.contains("sortComposer") { changes.sortComposer = sortComposer }
        if dirtyFields.contains("rating") { changes.rating = rating }

        for row in customRows where dirtyFields.contains("custom:\(row.key)") {
            let parts = row.value.components(separatedBy: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            changes.customFields[row.key] = .replace(parts)
        }
        for key in removedCustomKeys {
            changes.customFields[key] = .replace([])
        }

        let opName = targetTracks.count == 1
            ? "Inspector Edit (\(targetTracks[0].displayTitle))"
            : "Inspector Batch Edit (\(targetTracks.count) tracks)"

        var (updatedTracks, _) = TagWorkbench.batchEdit(tracks: targetTracks, changes: changes, operationName: opName)

        // When a mixed multi-value field has BOTH removals and additions in the same save,
        // `changes` carried `.remove(removed)` first; apply `.add(added)` as the follow-up pass.
        var followUpAdditions = BatchTagChange()
        var hasFollowUpAdditions = false
        for (key, setter) in [
            ("artists", { (c: inout BatchTagChange, vals: [String]) in c.artists = .add(vals) }),
            ("albumArtists", { (c: inout BatchTagChange, vals: [String]) in c.albumArtists = .add(vals) }),
            ("genres", { (c: inout BatchTagChange, vals: [String]) in c.genres = .add(vals) }),
            ("composers", { (c: inout BatchTagChange, vals: [String]) in c.composers = .add(vals) }),
            ("conductors", { (c: inout BatchTagChange, vals: [String]) in c.conductors = .add(vals) }),
            ("performers", { (c: inout BatchTagChange, vals: [String]) in c.performers = .add(vals) }),
            ("moods", { (c: inout BatchTagChange, vals: [String]) in c.moods = .add(vals) })
        ] {
            if dirtyFields.contains(key),
               mixedFields.contains(key),
               !replacedMultiFields.contains(key),
               let removed = removedMultiValues[key], !removed.isEmpty,
               let added = addedMultiValues[key], !added.isEmpty {
                setter(&followUpAdditions, added)
                hasFollowUpAdditions = true
            }
        }
        if hasFollowUpAdditions {
            (updatedTracks, _) = TagWorkbench.batchEdit(tracks: updatedTracks, changes: followUpAdditions, operationName: opName)
        }

        for i in updatedTracks.indices {
            if dirtyFields.contains("trackNumber") && trackNumber.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].trackNumber = nil }
            if dirtyFields.contains("trackTotal") && trackTotal.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].trackTotal = nil }
            if dirtyFields.contains("discNumber") && discNumber.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].discNumber = nil }
            if dirtyFields.contains("discTotal") && discTotal.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].discTotal = nil }
            if dirtyFields.contains("year") && year.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].year = nil }
            if dirtyFields.contains("originalYear") && originalYear.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].originalYear = nil }
            if dirtyFields.contains("bpm") && bpm.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].bpm = nil }
            if dirtyFields.contains("movementNumber") && movementNumber.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].movementNumber = nil }
            if dirtyFields.contains("movementTotal") && movementTotal.trimmingCharacters(in: .whitespaces).isEmpty { updatedTracks[i].movementTotal = nil }
            if dirtyFields.contains("isLoved") { updatedTracks[i].isLoved = isLoved }
        }

        return (updatedTracks, opName)
    }

    @discardableResult
    private func applyEdits(onComplete: (@MainActor (Bool) -> Void)? = nil) async -> TagEditCommitOutcome {
        guard let payload = buildCommitPayload() else {
            onComplete?(false)
            return .committed(false)
        }
        isApplying = true
        defer { isApplying = false }

        return await appState.requestTagEditCommit(
            updatedTracks: payload.tracks,
            operationName: payload.operationName
        ) { ok in
            if ok {
                if appState.preferences.tagWritePolicy != .canWriteTags
                    && !appState.preferences.hasAnsweredFirstTagEditPrompt
                    && !libraryOnlyCoachMarkDismissed
                {
                    showLibraryOnlyCoachMark = true
                }
                dirtyFields.removeAll()
                addedMultiValues.removeAll()
                removedMultiValues.removeAll()
                replacedMultiFields.removeAll()
                removedCustomKeys.removeAll()
                let refreshedIncoming = tracks.map { appState.tracksByID[$0.id] ?? $0 }
                heldTracks = refreshedIncoming
                hasPendingSelectionChange = false
                loadFromTracks(refreshedIncoming)
                draftCoordinator.savedSnapshot = nil
                draftCoordinator.hasUnsavedChanges = false
            }
            onComplete?(ok)
        }
    }
}

// MARK: - Multi-Value Chip Editor (Flat Monochrome)

private struct MultiValueChipEditor: View {
    @Environment(\.skPalette) private var palette
    let title: String
    @Binding var values: [String]
    let isMixed: Bool
    let isReplacingAll: Bool
    let trackCount: Int
    let isDirty: Bool
    let onAddValues: ([String]) -> Void
    let onRemoveValue: (String) -> Void
    let onReplaceAll: () -> Void

    @State private var draftInput: String = ""

    private var parsedDraftParts: [String] {
        draftInput
            .components(separatedBy: CharacterSet(charactersIn: ";·"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                if isDirty {
                    Circle().fill(palette.accent).frame(width: 5, height: 5)
                }
                if isMixed && !isReplacingAll {
                    Text("Shared across \(trackCount) \(trackCount == 1 ? "track" : "tracks")")
                        .font(.caption2.italic())
                        .foregroundStyle(palette.tertiaryInk)
                } else if isMixed && isReplacingAll {
                    Text("Replacing all \(trackCount) tracks")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.cautionTextColor)
                }
            }

            if !values.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(Array(values.enumerated()), id: \.offset) { idx, val in
                        HStack(spacing: 4) {
                            Text(val)
                                .font(.caption2)
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                let removed = values.remove(at: idx)
                                onRemoveValue(removed)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(val) from \(title.lowercased())")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    }
                }
            }

            HStack(spacing: 4) {
                TextField(
                    isMixed && !isReplacingAll ? "Add to all \(trackCount) tracks…" : "Add \(title.lowercased())…",
                    text: $draftInput
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .accessibilityLabel(isMixed && !isReplacingAll ? "Add \(title.lowercased()) to all tracks" : "Add \(title.lowercased())")
                .onSubmit { addDraft() }

                if isMixed && !isReplacingAll {
                    Button("Add to all") {
                        addDraft()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(parsedDraftParts.isEmpty)
                    .help("Add without removing unique \(title.lowercased()) on individual tracks")

                    Button("Replace all") {
                        replaceAllFromDraft()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Replace \(title.lowercased()) across all \(trackCount) selected tracks")
                } else {
                    Button {
                        addDraft()
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(parsedDraftParts.isEmpty)
                    .accessibilityLabel("Add \(title.lowercased())")
                }
            }
        }
    }

    private func addDraft() {
        let parts = parsedDraftParts
        guard !parts.isEmpty else { return }
        var added: [String] = []
        for part in parts {
            if !values.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                values.append(part)
                added.append(part)
            }
        }
        draftInput = ""
        onAddValues(added.isEmpty ? parts : added)
    }

    private func replaceAllFromDraft() {
        let parts = parsedDraftParts
        if !parts.isEmpty {
            values = parts
            draftInput = ""
        }
        onReplaceAll()
    }
}

// MARK: - 2. Inspector Artwork Tab (Multi-Page Booklet Safe + Bulk Resize Fix)

private struct InspectorArtworkTab: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    let tracks: [Track]
    let primaryTrack: Track

    private let supportedKinds: [ArtworkKind] = [.frontCover, .backCover, .booklet, .media]

    @State private var selectedKind: ArtworkKind = .frontCover
    // MODERATE BUG #22 FIX: Store full [EmbeddedArtwork] array & per-kind page index
    // so multi-page .booklet artworks are preserved instead of overwritten in a dictionary!
    @State private var allArtworks: [EmbeddedArtwork] = []
    @State private var pageIndexByKind: [ArtworkKind: Int] = [:]
    @State private var resizeMaxDim: Int = 1000
    @State private var isWorking: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var statusText: String?
    @State private var showRemoveConfirmation: Bool = false
    @State private var showExtractOverwriteConfirmation: Bool = false
    @State private var pendingExtractFilename: String = ""
    @FocusState private var isArtworkCanvasFocused: Bool

    private let safeTagWritingHelp = "Turn on Safe Tag Writing in Settings ▸ General"

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private var matchingArtworkIndices: [Int] {
        allArtworks.indices.filter { allArtworks[$0].kind == selectedKind }
    }

    private var currentPageOffset: Int {
        let count = matchingArtworkIndices.count
        guard count > 0 else { return 0 }
        let stored = pageIndexByKind[selectedKind] ?? 0
        return max(0, min(stored, count - 1))
    }

    private var activeArtworkGlobalIndex: Int? {
        let indices = matchingArtworkIndices
        guard !indices.isEmpty else { return nil }
        return indices[currentPageOffset]
    }

    private var activeArtwork: EmbeddedArtwork? {
        guard let idx = activeArtworkGlobalIndex, allArtworks.indices.contains(idx) else { return nil }
        return allArtworks[idx]
    }

    private var canResizeSelection: Bool {
        if tracks.count > 1 {
            return tracks.contains(where: { $0.hasFrontCover || $0.artworkHash != nil || !$0.isOffline })
        }
        return activeArtwork != nil
    }

    private var hasBookletForAlbum: Bool {
        guard !primaryTrack.filePath.isEmpty else { return false }
        let dir = URL(fileURLWithPath: primaryTrack.filePath).deletingLastPathComponent()
        return DigitalBookletItemLoader.hasBookletContent(in: dir)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if hasBookletForAlbum {
                    HStack {
                        Spacer()
                        Button {
                            _ = appState.openBooklet(for: primaryTrack)
                        } label: {
                            Label("Open Booklet", systemImage: "book")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Open Digital Booklet (⌥⌘B)")
                    }
                }

                StudioSegmentedControl(
                    options: supportedKinds.map { kind in
                        let count = allArtworks.filter { $0.kind == kind }.count
                        return (kind, count > 1 ? "\(kind.shortTabLabel) (\(count))" : kind.shortTabLabel)
                    },
                    selection: $selectedKind
                )
                .accessibilityLabel("Artwork Kind")

                // Artwork Canvas
                ZStack {
                    RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                        .fill(palette.surface)
                        .aspectRatio(1, contentMode: .fit)

                    if let art = activeArtwork, let img = NSImage(data: art.data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                            .padding(4)
                    } else if selectedKind == .frontCover, let hash = primaryTrack.artworkHash, !hash.isEmpty {
                        GeometryReader { geo in
                            CachedArtworkView(
                                hash: hash,
                                fallbackPath: primaryTrack.filePath,
                                size: min(geo.size.width, geo.size.height) - 8,
                                cornerRadius: SKTokens.artworkRadius
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        Text("No \(selectedKind.displayName)")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryInk)
                    }

                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .padding(10)
                            .background(.regularMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                        .strokeBorder(
                            (isDropTargeted || isArtworkCanvasFocused) ? palette.accent : palette.hairline,
                            lineWidth: (isDropTargeted || isArtworkCanvasFocused) ? 1.5 : SKTokens.hairlineWidth()
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                .focusable()
                .focused($isArtworkCanvasFocused)
                .onTapGesture {
                    isArtworkCanvasFocused = true
                }
                .onDrop(of: [.fileURL, .image, .png, .jpeg, .tiff], isTargeted: $isDropTargeted) { providers in
                    guard !isLibraryOnly else {
                        statusText = safeTagWritingHelp
                        return false
                    }
                    return handleArtworkDrop(providers)
                }
                .onPasteCommand(of: [.image, .fileURL, .png, .jpeg, .tiff]) { providers in
                    guard !isLibraryOnly else {
                        statusText = safeTagWritingHelp
                        return
                    }
                    _ = handleArtworkDrop(providers)
                }
                .help(isLibraryOnly ? safeTagWritingHelp : "Click to focus, drop an image file, or press ⌘V to paste artwork")

                // Multi-page navigator (for multi-page .booklet or repeated artwork kinds)
                if matchingArtworkIndices.count > 1 {
                    HStack(spacing: 6) {
                        Button {
                            let prev = max(0, currentPageOffset - 1)
                            pageIndexByKind[selectedKind] = prev
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(currentPageOffset <= 0)
                        .accessibilityLabel("Previous artwork page")

                        Spacer()
                        Text("Page \(currentPageOffset + 1) of \(matchingArtworkIndices.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()

                        Button {
                            let next = min(matchingArtworkIndices.count - 1, currentPageOffset + 1)
                            pageIndexByKind[selectedKind] = next
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(currentPageOffset + 1 >= matchingArtworkIndices.count)
                        .accessibilityLabel("Next artwork page")
                    }
                }

                // Plain Monochrome Resolution & Dimensions Bar
                resolutionMetaBar

                if let statusText {
                    Text(statusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Divider()

                if isLibraryOnly {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "lock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 1)
                        Text("Library Only mode: turn on Safe Tag Writing in Settings ▸ General to edit embedded artwork.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        palette.surface,
                        in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    )
                }

                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(activeArtwork == nil ? "Embed File…" : "Replace File…") {
                            Task { await embedFromFile(appendAsNewPage: false) }
                        }
                        .buttonStyle(StudioPrimaryButton())
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .disabled(isWorking || isLibraryOnly)
                        .help(isLibraryOnly ? safeTagWritingHelp : "Embed or replace artwork image")

                        Button("Paste") {
                            Task { await pasteArtworkFromClipboard() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWorking || isLibraryOnly)
                        .help(isLibraryOnly ? safeTagWritingHelp : "Paste image from Clipboard (⌘V)")

                        if selectedKind == .booklet && !matchingArtworkIndices.isEmpty {
                            Button("+ Page…") {
                                Task { await embedFromFile(appendAsNewPage: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isWorking || isLibraryOnly)
                            .help(isLibraryOnly ? safeTagWritingHelp : "Add a new booklet page")
                        }
                    }

                    Button("Fetch from Cover Art Archive") {
                        if isLibraryOnly || selectedKind == .frontCover {
                            appState.presentInspectorCoverLookup(for: tracks)
                        } else {
                            Task { await fetchFromCoverArtArchive() }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(isWorking)
                    .help(
                        isLibraryOnly
                            ? "Preview and save cover art in SonoKeep only (files stay untouched)"
                            : "Preview and fetch artwork from Cover Art Archive"
                    )

                    Button("Extract to Folder (cover.jpg)") {
                        requestExtractToFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(isWorking || activeArtwork == nil || isLibraryOnly)
                    .help(isLibraryOnly ? safeTagWritingHelp : "Extract artwork to track folder")

                    HStack(spacing: 6) {
                        Picker("Max Size", selection: $resizeMaxDim) {
                            Text("600px").tag(600)
                            Text("1000px").tag(1000)
                            Text("1500px").tag(1500)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 82)
                        .disabled(isLibraryOnly)

                        Button(tracks.count > 1 ? "Bulk Resize (\(tracks.count))" : "Resize") {
                            Task { await resizeArtwork() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .disabled(isWorking || !canResizeSelection || isLibraryOnly)
                        .help(isLibraryOnly ? safeTagWritingHelp : "Resize embedded artwork")
                    }

                    Button(role: .destructive) {
                        showRemoveConfirmation = true
                    } label: {
                        Text(matchingArtworkIndices.count > 1 ? "Remove Page \(currentPageOffset + 1)" : "Remove \(selectedKind.displayName)")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking || isLibraryOnly || (activeArtwork == nil && !(selectedKind == .frontCover && primaryTrack.hasFrontCover)))
                    .help(isLibraryOnly ? safeTagWritingHelp : "Remove embedded artwork")
                }
            }
            .padding(10)
        }
        .confirmationDialog(
            matchingArtworkIndices.count > 1
                ? "Remove \(selectedKind.displayName) Page \(currentPageOffset + 1)?"
                : "Remove \(selectedKind.displayName)?",
            isPresented: $showRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove Artwork", role: .destructive) {
                Task { await removeCurrentArtwork() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                tracks.count > 1
                    ? "This will remove \(selectedKind.displayName.lowercased()) from \(tracks.count) selected tracks."
                    : "This will remove \(selectedKind.displayName.lowercased()) from \"\(primaryTrack.displayTitle)\"."
            )
        }
        .confirmationDialog(
            "Overwrite existing \(pendingExtractFilename)?",
            isPresented: $showExtractOverwriteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Overwrite", role: .destructive) {
                extractToFolder()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A file named \"\(pendingExtractFilename)\" already exists in this album folder.")
        }
        .onAppear { Task { await loadArtworks() } }
        .onChange(of: primaryTrack.id) { _, _ in
            pageIndexByKind.removeAll()
            Task { await loadArtworks() }
        }
        .onChange(of: primaryTrack.artworkHash) { _, _ in Task { await loadArtworks() } }
        .onChange(of: appState.artworkCacheRevision) { _, _ in Task { await loadArtworks() } }
    }

    private var resolutionMetaBar: some View {
        let w = activeArtwork?.width ?? (selectedKind == .frontCover ? primaryTrack.artworkWidth : 0)
        let h = activeArtwork?.height ?? (selectedKind == .frontCover ? primaryTrack.artworkHeight : 0)
        let bytes = activeArtwork.map { Int64($0.data.count) }
        let isLowRes = w > 0 && h > 0 && min(w, h) < appState.preferences.lowResArtworkThresholdPx

        return HStack(spacing: 6) {
            if w > 0 && h > 0 {
                Text("\(w) × \(h) px")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.primary)
                if isLowRes {
                    Text("Low-res")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No dimensions")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let mime = activeArtwork?.mimeType {
                Text(mime.replacingOccurrences(of: "image/", with: "").uppercased())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let bytes {
                Text(WorkbenchFormatters.byteCount(bytes))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadArtworks() async {
        let path = primaryTrack.filePath
        let isOffline = primaryTrack.isOffline
        var extracted: [EmbeddedArtwork] = []

        if !isOffline {
            extracted = await Task.detached(priority: .userInitiated) {
                let url = URL(fileURLWithPath: path)
                let raw = (try? MetadataIO.extractArtworks(from: url)) ?? []
                return raw.map { art in
                    var enriched = art
                    if enriched.width == 0 || enriched.height == 0, let info = ArtworkManager.inspectImage(art.data) {
                        enriched.width = info.width
                        enriched.height = info.height
                        enriched.mimeType = info.mimeType
                    }
                    return enriched
                }
            }.value
        }

        if let hash = primaryTrack.artworkHash, !hash.isEmpty,
           let cached = try? await appState.database.fetchArtwork(hash: hash) {
            let cachedArt = EmbeddedArtwork(
                kind: .frontCover,
                mimeType: cached.mimeType,
                width: cached.width,
                height: cached.height,
                data: cached.data
            )
            if let existingFrontIdx = extracted.firstIndex(where: { $0.kind == .frontCover }) {
                let existingHash = ArtworkManager.inspectImage(extracted[existingFrontIdx].data)?.sha256
                if existingHash != hash {
                    // Prefer library-cached cover override (e.g., applied in read-only mode) over stale disk cover.
                    extracted[existingFrontIdx] = cachedArt
                }
            } else {
                extracted.insert(cachedArt, at: 0)
            }
        }

        allArtworks = extracted
    }

    private func embedFromFile(appendAsNewPage: Bool) async {
        guard let url = NativeFilePanels.chooseFile(
            title: "Choose \(selectedKind.displayName) Image",
            allowedContentTypes: [.jpeg, .png, .webP]
        ) else { return }

        isWorking = true
        statusText = nil
        defer { isWorking = false }

        do {
            let data = try Data(contentsOf: url)
            await embedImageData(data, appendAsNewPage: appendAsNewPage)
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not read image file.")
        }
    }

    private func embedImageData(_ data: Data, appendAsNewPage: Bool) async {
        guard let info = ArtworkManager.inspectImage(data) else {
            statusText = "Unable to decode image."
            return
        }
        let newArt = EmbeddedArtwork(
            kind: selectedKind,
            mimeType: info.mimeType,
            width: info.width,
            height: info.height,
            data: data
        )
        await commitUpdatedArtwork(
            newArt,
            replaceGlobalIndex: appendAsNewPage ? nil : activeArtworkGlobalIndex,
            operationName: appendAsNewPage ? "Add \(selectedKind.displayName) Page" : "Embed \(selectedKind.displayName)"
        )
        if appendAsNewPage {
            pageIndexByKind[selectedKind] = max(0, matchingArtworkIndices.count - 1)
        }
    }

    private func pasteArtworkFromClipboard() async {
        guard !isLibraryOnly else {
            statusText = safeTagWritingHelp
            return
        }
        isWorking = true
        statusText = nil
        defer { isWorking = false }

        let pb = NSPasteboard.general
        if let pngData = pb.data(forType: .png) {
            await embedImageData(pngData, appendAsNewPage: false)
            return
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first,
           let data = try? Data(contentsOf: first),
           ArtworkManager.inspectImage(data) != nil {
            await embedImageData(data, appendAsNewPage: false)
            return
        }
        if let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            await embedImageData(png, appendAsNewPage: false)
            return
        }
        statusText = "Clipboard does not contain an image."
    }

    private func handleArtworkDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let fileURL = url, let raw = try? Data(contentsOf: fileURL) else { return }
                Task { @MainActor in
                    self.isWorking = true
                    defer { self.isWorking = false }
                    await self.embedImageData(raw, appendAsNewPage: false)
                }
            }
            return true
        }

        let imageTypes = [UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier, UTType.image.identifier]
        for typeID in imageTypes where provider.hasItemConformingToTypeIdentifier(typeID) {
            provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
                guard let raw = data else { return }
                let normalized: Data
                if ArtworkManager.inspectImage(raw) != nil {
                    normalized = raw
                } else if let img = NSImage(data: raw),
                          let tiff = img.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) {
                    normalized = png
                } else {
                    return
                }
                Task { @MainActor in
                    self.isWorking = true
                    defer { self.isWorking = false }
                    await self.embedImageData(normalized, appendAsNewPage: false)
                }
            }
            return true
        }
        return false
    }

    private func fetchFromCoverArtArchive() async {
        isWorking = true
        statusText = "Querying Cover Art Archive…"
        defer { isWorking = false }

        do {
            var releaseMBID = primaryTrack.musicBrainzReleaseID
            if releaseMBID == nil || releaseMBID?.isEmpty == true {
                let releases = try await appState.musicBrainzClient.searchReleases(
                    album: primaryTrack.album.isEmpty ? nil : primaryTrack.album,
                    artist: primaryTrack.albumArtistDisplay.isEmpty ? nil : primaryTrack.albumArtistDisplay,
                    limit: 5
                )
                releaseMBID = releases.first?.id
            }
            guard let mbid = releaseMBID, !mbid.isEmpty else {
                statusText = "No matching MusicBrainz release found."
                return
            }

            let manifest = try await appState.coverArtClient.fetchManifest(releaseMBID: mbid)
            let chosenItem = manifest.images(of: selectedKind).first
                ?? (selectedKind == .frontCover ? manifest.frontCover : nil)
                ?? (selectedKind == .backCover ? manifest.backCover : nil)
                ?? manifest.images.first

            guard let item = chosenItem else {
                statusText = "Cover Art Archive has no images for release \(mbid)."
                return
            }

            var downloaded = try await appState.coverArtClient.downloadImage(from: item, preferredSize: .thumbnail1200)
            downloaded.kind = selectedKind
            await commitUpdatedArtwork(
                downloaded,
                replaceGlobalIndex: activeArtworkGlobalIndex,
                operationName: "Fetch Cover Art Archive (\(selectedKind.displayName))"
            )
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not fetch artwork from Cover Art Archive.")
        }
    }

    private func requestExtractToFolder() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = "Turn on Safe Tag Writing in Settings ▸ General."
            statusText = msg
            appState.showToast("Library Only Mode", detail: msg, isError: true)
            return
        }
        let audioURL = URL(fileURLWithPath: primaryTrack.filePath)
        let dir = audioURL.deletingLastPathComponent()
        let stem = selectedKind == .frontCover ? "cover" : selectedKind.rawValue
        let ext: String = {
            let mime = (activeArtwork?.mimeType ?? "image/jpeg").lowercased()
            if mime.contains("png") { return "png" }
            if mime.contains("webp") { return "webp" }
            return "jpg"
        }()
        let targetURL = dir.appendingPathComponent("\(stem).\(ext)")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            pendingExtractFilename = targetURL.lastPathComponent
            showExtractOverwriteConfirmation = true
        } else {
            extractToFolder()
        }
    }

    private func extractToFolder() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = "Turn on Safe Tag Writing in Settings ▸ General."
            statusText = msg
            appState.showToast("Library Only Mode", detail: msg, isError: true)
            return
        }
        let audioURL = URL(fileURLWithPath: primaryTrack.filePath)
        let stem = selectedKind == .frontCover ? "cover" : selectedKind.rawValue
        do {
            let extracted = try ArtworkManager.extractArtworkToFolder(
                from: audioURL,
                preferredKind: selectedKind,
                filenameStem: stem,
                policy: appState.preferences.tagWritePolicy
            )
            statusText = "Extracted \(extracted.lastPathComponent)."
            appState.showToast("Artwork Extracted", detail: extracted.lastPathComponent)
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not extract artwork to folder.")
        }
    }

    // CRITICAL BUG #11 FIX:
    // When multiple tracks are selected, call ArtworkManager.bulkResizeEmbeddedArtwork(...)
    // so each album keeps its own distinct cover art resized cleanly instead of overwriting
    // every track with primaryTrack's artwork!
    private func resizeArtwork() async {
        isWorking = true
        statusText = nil
        defer { isWorking = false }

        if tracks.count > 1 {
            guard appState.preferences.tagWritePolicy == .canWriteTags else {
                statusText = "Turn on Safe Tag Writing in Settings ▸ General."
                return
            }
            let targetTracks = tracks
            let maxDim = resizeMaxDim
            let policy = appState.preferences.tagWritePolicy
            let writer = appState.safeTagWriter

            guard appState.beginWriteOperation() else {
                statusText = "Cannot resize embedded artwork while switching libraries."
                return
            }
            defer { appState.endWriteOperation() }
            let targetDB = appState.database
            let startLibraryGen = appState.activeLibraryGeneration
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ArtworkManager.bulkResizeEmbeddedArtwork(
                        tracks: targetTracks,
                        maxDimension: maxDim,
                        format: .jpeg,
                        quality: 0.88,
                        policy: policy,
                        writer: writer
                    )
                }.value

                let modifiedIDs = Set(result.transaction.snapshots.map(\.trackID))
                let modifiedTracks = result.updatedTracks.filter { modifiedIDs.contains($0.id) }

                if modifiedTracks.isEmpty {
                    statusText = "All selected artworks are already within \(maxDim) px."
                    return
                }

                // Refresh cached artwork entries for resized tracks
                for track in modifiedTracks {
                    if let hash = track.artworkHash, !hash.isEmpty {
                        let filePath = track.filePath
                        if let front = await Task.detached(priority: .utility, operation: {
                            let arts = (try? MetadataIO.extractArtworks(from: URL(fileURLWithPath: filePath))) ?? []
                            return arts.first(where: { $0.kind == .frontCover }) ?? arts.first
                        }).value,
                           let info = ArtworkManager.inspectImage(front.data) {
                            try? await targetDB.saveArtwork(
                                hash: info.sha256,
                                mimeType: info.mimeType,
                                width: info.width,
                                height: info.height,
                                data: front.data
                            )
                            if appState.activeLibraryGeneration == startLibraryGen {
                                appState.artworkCache.store(hash: info.sha256, data: front.data)
                            }
                        }
                    }
                }

                try await targetDB.upsertTracks(modifiedTracks)
                try await targetDB.saveTagTransaction(result.transaction)
                guard appState.activeLibraryGeneration == startLibraryGen else { return }
                appState.tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? appState.tagTransactions
                await appState.reloadTracksFromDatabase()
                await loadArtworks()
                let countWord = modifiedTracks.count == 1 ? "track" : "tracks"
                statusText = "Resized artwork on \(modifiedTracks.count) \(countWord) to ≤\(maxDim) px."
                appState.showToast("Bulk Resize Complete", detail: "Resized \(modifiedTracks.count) \(countWord)")
            } catch {
                statusText = UserFacingErrorFormatter.format(error, fallback: "Could not resize embedded artwork.")
            }
            return
        }

        // Single-track resize: resize only the active artwork page while preserving all others
        guard let art = activeArtwork else { return }
        do {
            let resized = try ArtworkManager.resizeImage(
                art.data,
                maxDimension: resizeMaxDim,
                format: .jpeg,
                quality: 0.88,
                kind: selectedKind,
                description: art.description
            )
            await commitUpdatedArtwork(
                resized,
                replaceGlobalIndex: activeArtworkGlobalIndex,
                operationName: "Resize \(selectedKind.displayName) to \(resizeMaxDim)px"
            )
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not resize embedded artwork.")
        }
    }

    private func removeCurrentArtwork() async {
        isWorking = true
        statusText = nil
        defer { isWorking = false }

        var updatedList = allArtworks
        if let idx = activeArtworkGlobalIndex, updatedList.indices.contains(idx) {
            updatedList.remove(at: idx)
        } else {
            updatedList.removeAll { $0.kind == selectedKind }
        }

        let remainingOfKind = updatedList.filter { $0.kind == selectedKind }
        let newFront = updatedList.first(where: { $0.kind == .frontCover })
        let frontInfo = newFront.flatMap { ArtworkManager.inspectImage($0.data) }

        var updatedTracks: [Track] = []
        var artByTrackID: [UUID: [EmbeddedArtwork]] = [:]

        for orig in tracks {
            var t = orig
            switch selectedKind {
            case .frontCover:
                if let info = frontInfo {
                    t.hasFrontCover = true
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                } else {
                    t.hasFrontCover = false
                    t.artworkHash = nil
                    t.artworkWidth = 0
                    t.artworkHeight = 0
                }
            case .backCover:
                t.hasBackCover = !remainingOfKind.isEmpty
            case .booklet:
                t.hasBooklet = !remainingOfKind.isEmpty
            default:
                break
            }
            updatedTracks.append(t)
            artByTrackID[t.id] = updatedList
        }

        _ = await appState.requestTagEditCommit(
            updatedTracks: updatedTracks,
            operationName: "Remove \(selectedKind.displayName)",
            artworksByTrackID: artByTrackID
        ) { ok in
            guard ok else { return }
            allArtworks = updatedList
            let remainingCount = matchingArtworkIndices.count
            pageIndexByKind[selectedKind] = max(0, min(currentPageOffset, max(0, remainingCount - 1)))
            statusText = "Removed \(selectedKind.displayName)."
        }
    }

    private func commitUpdatedArtwork(
        _ art: EmbeddedArtwork,
        replaceGlobalIndex: Int?,
        operationName: String
    ) async {
        var updatedList = allArtworks
        if let idx = replaceGlobalIndex, updatedList.indices.contains(idx) {
            updatedList[idx] = art
        } else {
            updatedList.append(art)
        }

        let info = ArtworkManager.inspectImage(art.data)

        if art.kind == .frontCover, let info {
            try? await appState.database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: art.data
            )
            appState.artworkCache.store(hash: info.sha256, data: art.data)
        }

        var updatedTracks: [Track] = []
        var artByTrackID: [UUID: [EmbeddedArtwork]] = [:]

        for orig in tracks {
            var t = orig
            switch art.kind {
            case .frontCover:
                if let info {
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                }
                t.hasFrontCover = true
            case .backCover:
                t.hasBackCover = true
            case .booklet:
                t.hasBooklet = true
            default:
                break
            }
            updatedTracks.append(t)
            artByTrackID[t.id] = updatedList
        }

        _ = await appState.requestTagEditCommit(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworksByTrackID: artByTrackID
        ) { ok in
            guard ok else { return }
            allArtworks = updatedList
            statusText = "Updated \(art.kind.displayName) (\(art.width)×\(art.height) px)."
        }
    }
}

private extension ArtworkKind {
    var shortTabLabel: String {
        switch self {
        case .frontCover: return "Front"
        case .backCover: return "Back"
        case .booklet: return "Booklet"
        case .media: return "Media"
        default: return displayName
        }
    }
}

// MARK: - 3. Inspector Lyrics Tab (Zero 5Hz Parent Re-render, Cached LRC Parse)

internal struct InspectorLyricsTab: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    let track: Track
    @Binding var followSelection: Bool
    var liveOnly = false

    private enum LyricsMode: String, CaseIterable, Identifiable {
        case view = "View"
        case edit = "Edit"

        var id: String { rawValue }
    }

    @State private var mode: LyricsMode = .view
    @State private var editSyncedTab: Bool = true
    @State private var syncedLRCText: String = ""
    @State private var plainText: String = ""
    // Cached parsed LRC lines updated ONLY on load or text change, never regex-parsed in body.
    @State private var parsedLines: [SyncedLyricLine] = []
    @State private var isFetching: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusText: String?
    @State private var showSidecarOverwriteConfirmation: Bool = false
    @State private var pendingSidecarFilename: String = ""
    @State private var showEraseLyricsConfirmation: Bool = false
    @State private var showLyricsSyncStudio: Bool = false
    @State private var handledLyricsSyncStudioNonce: UInt64 = 0

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private var hasEditedLyricsContent: Bool {
        !syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var trackHadExistingLyrics: Bool {
        (track.hasLyricsFlag ?? false)
            || !(track.lyricsPlain?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(track.lyricsSyncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var isInspectingPlayingTrack: Bool {
        appState.currentTrack?.id == track.id
    }

    var body: some View {
        VStack(spacing: 0) {
            if !liveOnly {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    StudioSegmentedControl(
                        options: LyricsMode.allCases.map { ($0, $0.rawValue) },
                        selection: $mode
                    )
                    .accessibilityLabel("Lyrics Mode")

                    Button {
                        Task { await fetchFromLRCLIB() }
                    } label: {
                        if isFetching {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("LRCLIB")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isFetching)
                    .help("Fetch lyrics from LRCLIB")

                    Button("Sync…") {
                        showLyricsSyncStudio = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open Interactive .lrc Tap-to-Sync Studio")
                }

                HStack {
                    Toggle("Follow selection", isOn: $followSelection)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            }

            if let statusText {
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 5)
            }

            Divider()

            switch mode {
            case .view:
                if !parsedLines.isEmpty {
                    VStack(spacing: 0) {
                        if isInspectingPlayingTrack {
                            LyricsSyncOffsetNudgeBar()
                            Divider()
                        }
                        SyncedLyricsPlaybackView(
                            progress: appState.playbackProgress,
                            parsedLines: parsedLines,
                            isPlayingThisTrack: isInspectingPlayingTrack,
                            syncOffsetSeconds: appState.lyricsSyncOffsetSeconds,
                            onSelectTimestamp: { ts in
                                let target = max(0.0, ts - appState.lyricsSyncOffsetSeconds)
                                if isInspectingPlayingTrack {
                                    appState.seek(to: target)
                                } else {
                                    Task {
                                        await appState.playTrack(track)
                                        appState.seek(to: target)
                                    }
                                }
                            }
                        )
                    }
                } else if !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ScrollView {
                        Text(plainText)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                } else {
                    VStack(spacing: 6) {
                        Text("No Lyrics")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Click LRCLIB to fetch or switch to Edit.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

            case .edit:
                lyricsEditorView
            }

            Divider()

            HStack(spacing: 6) {
                Button("Save .lrc") {
                    requestSaveSidecarFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .disabled(isLibraryOnly || !hasEditedLyricsContent)
                .help(isLibraryOnly ? "Turn on Safe Tag Writing in Settings ▸ General" : "Save sidecar lyrics file next to the audio file")

                Button {
                    if !hasEditedLyricsContent && trackHadExistingLyrics {
                        showEraseLyricsConfirmation = true
                    } else {
                        Task { await embedLyricsIntoTag() }
                    }
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Embed in Tag")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(StudioPrimaryButton())
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(isSaving || (!hasEditedLyricsContent && !trackHadExistingLyrics))
            }
            .padding(8)
            .background(palette.surface)
        }
        .confirmationDialog(
            "Overwrite existing \(pendingSidecarFilename)?",
            isPresented: $showSidecarOverwriteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Overwrite", role: .destructive) {
                saveSidecarFile()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A sidecar file named \"\(pendingSidecarFilename)\" already exists next to this track.")
        }
        .confirmationDialog(
            "Erase embedded lyrics?",
            isPresented: $showEraseLyricsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Erase Lyrics", role: .destructive) {
                Task { await embedLyricsIntoTag() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both lyrics editors are blank. Continuing will remove the saved lyrics from \"\(track.displayTitle)\".")
        }
        .task(id: track.id) {
            await loadLyricsForTrack()
            if appState.openLyricsSyncStudioNonce != handledLyricsSyncStudioNonce {
                handledLyricsSyncStudioNonce = appState.openLyricsSyncStudioNonce
                showLyricsSyncStudio = true
            }
        }
        .onChange(of: appState.openLyricsSyncStudioNonce) { _, newValue in
            if newValue != handledLyricsSyncStudioNonce {
                handledLyricsSyncStudioNonce = newValue
                showLyricsSyncStudio = true
            }
        }
        .onChange(of: syncedLRCText) { _, newValue in
            parsedLines = LyricsManager.parseLRC(newValue).lines
        }
        .sheet(isPresented: $showLyricsSyncStudio) {
            LyricsSyncStudioSheet(
                track: track,
                initialText: syncedLRCText.isEmpty ? plainText : syncedLRCText
            ) { renderedLRC in
                syncedLRCText = renderedLRC
                parsedLines = LyricsManager.parseLRC(renderedLRC).lines
                statusText = "Saved synced .lrc sidecar"
            }
            .environmentObject(appState)
        }
    }

    private var lyricsEditorView: some View {
        VStack(alignment: .leading, spacing: 6) {
            StudioSegmentedControl(
                options: [(true, "Synced LRC"), (false, "Plain Text")],
                selection: $editSyncedTab
            )
            .accessibilityLabel("Lyrics Format")
            .padding(.horizontal, 10)
            .padding(.top, 6)

            if editSyncedTab {
                HStack(spacing: 4) {
                    Text("Shift:")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                    shiftButton("-0.5s", delta: -0.5)
                    shiftButton("-0.1s", delta: -0.1)
                    shiftButton("+0.1s", delta: 0.1)
                    shiftButton("+0.5s", delta: 0.5)
                    Spacer()
                    Button("→ Plain") {
                        plainText = LyricsManager.stripTimestamps(from: syncedLRCText)
                        editSyncedTab = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)

                TextEditor(text: $syncedLRCText)
                    .font(.system(.caption, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                    .padding(4)
                    .accessibilityLabel("Synced LRC lyrics editor")
            } else {
                TextEditor(text: $plainText)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                    .padding(4)
                    .accessibilityLabel("Plain text lyrics editor")
            }
        }
    }

    private func shiftButton(_ label: String, delta: Double) -> some View {
        Button(label) {
            syncedLRCText = LyricsManager.shiftLRC(syncedLRCText, offsetSeconds: delta)
            statusText = "Shifted by \(label)."
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func loadLyricsForTrack() async {
        statusText = nil
        let targetID = track.id
        let loaded = await appState.loadLyrics(for: track)
        guard track.id == targetID else { return }
        let synced = loaded.syncedLRC ?? ""
        syncedLRCText = synced
        plainText = loaded.plainText ?? ""
        parsedLines = LyricsManager.parseLRC(synced).lines
    }

    private func fetchFromLRCLIB() async {
        isFetching = true
        statusText = "Searching LRCLIB…"
        defer { isFetching = false }

        do {
            if let result = try await appState.lyricsLookupClient.fetchLyrics(for: track) {
                if let synced = result.syncedLRC { syncedLRCText = synced }
                if let plain = result.plainText { plainText = plain }
                statusText = result.syncedLRC != nil ? "Fetched synced LRC." : "Fetched plain lyrics."
            } else {
                statusText = "No lyrics found on LRCLIB."
            }
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not fetch lyrics from LRCLIB.")
        }
    }

    private func requestSaveSidecarFile() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = "Turn on Safe Tag Writing in Settings ▸ General."
            statusText = msg
            appState.showToast("Library Only Mode", detail: msg, isError: true)
            return
        }
        let hasSynced = !syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ext = hasSynced ? "lrc" : "txt"
        let targetURL = URL(fileURLWithPath: track.filePath).deletingPathExtension().appendingPathExtension(ext)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            pendingSidecarFilename = targetURL.lastPathComponent
            showSidecarOverwriteConfirmation = true
        } else {
            saveSidecarFile()
        }
    }

    private func saveSidecarFile() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = "Turn on Safe Tag Writing in Settings ▸ General."
            statusText = msg
            appState.showToast("Library Only Mode", detail: msg, isError: true)
            return
        }
        let data = LyricsData(
            plainText: plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : plainText,
            syncedLRC: syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : syncedLRCText
        )
        do {
            let writtenURL = try LyricsManager.writeSidecarLyrics(
                data,
                for: URL(fileURLWithPath: track.filePath),
                policy: appState.preferences.tagWritePolicy
            )
            statusText = "Saved \(writtenURL.lastPathComponent)."
            appState.showToast("Lyrics Sidecar Saved", detail: writtenURL.lastPathComponent)
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: "Could not save lyrics sidecar file.")
        }
    }

    private func embedLyricsIntoTag() async {
        isSaving = true
        statusText = nil
        defer { isSaving = false }

        var updated = track
        let cleanSynced = syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPlain = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.lyricsSyncedLRC = cleanSynced.isEmpty ? nil : cleanSynced
        updated.lyricsPlain = cleanPlain.isEmpty ? (cleanSynced.isEmpty ? nil : LyricsManager.stripTimestamps(from: cleanSynced)) : cleanPlain
        updated.hasLyricsFlag = (updated.lyricsPlain != nil || updated.lyricsSyncedLRC != nil)

        _ = await appState.requestTagEditCommit(
            updatedTracks: [updated],
            operationName: "Embed Lyrics (\(track.displayTitle))"
        ) { ok in
            guard ok else { return }
            Task {
                try? await appState.database.updateLyrics(
                    trackID: updated.id,
                    plain: updated.lyricsPlain,
                    syncedLRC: updated.lyricsSyncedLRC
                )
            }
            statusText = "Embedded lyrics."
        }
    }
}

/// Compact live in-panel Lyrics sync offset nudge bar (−100 ms, +100 ms, Reset).
internal struct LyricsSyncOffsetNudgeBar: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private var offsetMs: Int {
        Int((appState.lyricsSyncOffsetSeconds * 1000.0).rounded())
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("Sync")
                .font(SKTokens.captionFont(textSize, weight: .medium))
                .foregroundStyle(palette.secondaryInk)

            Button("−100 ms") {
                appState.nudgeLyricsSyncOffset(byMilliseconds: -100)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityLabel("Shift synced lyrics earlier by 100 milliseconds")

            Text(offsetMs == 0 ? "0 ms" : String(format: "%+d ms", offsetMs))
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .foregroundStyle(offsetMs == 0 ? palette.secondaryInk : palette.accentText)
                .frame(minWidth: 50, alignment: .center)

            Button("+100 ms") {
                appState.nudgeLyricsSyncOffset(byMilliseconds: 100)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityLabel("Shift synced lyrics later by 100 milliseconds")

            if offsetMs != 0 {
                Button("Reset") {
                    appState.resetLyricsSyncOffset()
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .foregroundStyle(palette.accentText)
                .accessibilityLabel("Reset lyrics sync offset")
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(palette.surface.opacity(0.65))
    }
}

/// Isolated 5Hz synced-lyrics display subview observing ONLY `PlaybackProgressState`
/// so parent `InspectorDrawerView` and `InspectorLyricsTab` never re-render during playback.
private struct SyncedLyricsPlaybackView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    let parsedLines: [SyncedLyricLine]
    let isPlayingThisTrack: Bool
    var syncOffsetSeconds: Double = 0.0
    let onSelectTimestamp: (Double) -> Void

    private var adjustedTime: Double {
        max(0.0, progress.currentTimeSeconds + syncOffsetSeconds)
    }

    private var activeLineIndex: Int? {
        guard isPlayingThisTrack else { return nil }
        return NowPlayingLyricsEngine.activeLineIndex(in: parsedLines, at: adjustedTime)
    }

    /// Enhanced LRC timing stays available in the free Inspector, including sidecar lyrics.
    private func lyricText(_ line: SyncedLyricLine, active: Bool) -> Text {
        guard active, !line.words.isEmpty else {
            return Text(line.text.isEmpty ? "♪" : line.text)
                .foregroundStyle(active ? palette.ink : palette.secondaryInk)
        }
        let time = adjustedTime
        return line.words.reduce(Text("")) { result, word in
            result + Text(verbatim: word.text)
                .foregroundStyle(word.timestampSeconds <= time ? palette.ink : palette.secondaryInk)
        }
    }

    var body: some View {
        let activeIdx = activeLineIndex
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(parsedLines.enumerated()), id: \.offset) { idx, line in
                        let isActive = activeIdx == idx
                        Button {
                            onSelectTimestamp(line.timestampSeconds)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(WorkbenchFormatters.duration(line.timestampSeconds))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(isActive ? palette.accent : Color.secondary.opacity(0.6))
                                    .frame(width: 34, alignment: .trailing)

                                lyricText(line, active: isActive)
                                    .font(isActive ? .caption.weight(.semibold) : .caption)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(isActive ? palette.accent.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                    }
                }
                .padding(8)
            }
            .onChange(of: activeIdx) { _, newIdx in
                if let newIdx {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }
        }
    }
}

// MARK: - 4. Inspector Details & Quality Tab (Opus Spec §0.3 & §9)

private struct InspectorDetailsAndQualityTab: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let primaryTrack: Track?

    @State private var isComputingHash: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let track = primaryTrack {
                    qualitySectionCard(for: track)
                    PhysicalEditionInspectorSection(track: track)
                    WorkbenchCard(title: "Bookmarks") {
                        BookmarksPopoverView(trackFilter: track, embedded: true)
                            .environmentObject(appState)
                    }
                    technicalSummaryCard(for: track)
                }
            }
            .padding(12)
        }
    }

    private func qualitySectionCard(for track: Track) -> some View {
        let verdict = SpectralVerdict.resolved(from: track.spectralVerdict)
        let cutoffText: String = {
            if let cut = track.effectiveCutoffHz, cut > 0 {
                return String(format: "%.1f kHz", cut / 1000.0)
            }
            return "Not scanned"
        }()
        let isPlayingThisTrack = (appState.currentTrack?.id == track.id && appState.playbackStatus == .playing)
        let signalPathText: String = {
            if isPlayingThisTrack {
                if appState.signalPath.badge == .bitPerfect || appState.signalPath.isExclusiveMode {
                    return "Bit-perfect"
                }
                return "Resampled"
            }
            return track.isLossless ? "Bit-perfect eligible" : "Lossy source"
        }()

        return WorkbenchCard(title: "Quality") {
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    GridRow {
                        Text("Integrity")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 96, alignment: .leading)
                        if verdict == .unscanned {
                            Text("Not scanned")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.ink)
                        } else {
                            SKIntegrityLabel(
                                verdict: verdict,
                                sampleRateHz: Double(track.sampleRate),
                                cutoffHz: track.effectiveCutoffHz
                            )
                        }
                    }
                    techRow("Detected Cutoff", cutoffText)
                    techRow("Dynamic Range", dynamicRangeSummary(for: track))
                    techRow("Signal Path", signalPathText)
                }

                Divider()

                HStack {
                    Button {
                        appState.openSpectrogram(for: track)
                    } label: {
                        Label("Show Spectrogram", systemImage: "waveform.path.ecg")
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Inspect frequency spectrogram (⇧⌘Y)")

                    Spacer()

                    Text("⇧⌘Y")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
            }
        }
    }

    private func technicalSummaryCard(for track: Track) -> some View {
        WorkbenchCard(title: "Technical Info") {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    AudioFormatPill(track: track)
                    if track.isOffline {
                        Text("Offline")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if track.isCorrupt {
                        Text("Corrupt")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.criticalTextColor)
                    }
                    Spacer()
                }

                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    techRow("Codec", track.codecName.isEmpty ? track.format.displayName : track.codecName)
                    techRow("Sample Rate", "\(track.sampleRate) Hz")
                    techRow("Bit Depth", track.isLossless ? "\(track.bitDepth)-bit" : "Lossy")
                    techRow("Channels", "\(track.channels) ch")
                    techRow("Bitrate", track.bitrateKbps > 0 ? "\(track.bitrateKbps) kbps" : "Unknown")
                    techRow("Duration", WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                    techRow("Size", WorkbenchFormatters.byteCount(track.fileSize))
                    techRow("Tags", track.tagTypes.isEmpty ? "None" : track.tagTypes.map(\.rawValue).joined(separator: ", "))
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    techRow(
                        "Track Gain",
                        track.replayGainTrackDb.map { String(format: "%+.2f dB (pk %.4f)", $0, track.replayGainTrackPeak ?? 0) } ?? "Not scanned"
                    )
                    techRow(
                        "Album Gain",
                        track.replayGainAlbumDb.map { String(format: "%+.2f dB (pk %.4f)", $0, track.replayGainAlbumPeak ?? 0) } ?? "Not scanned"
                    )
                }

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("File Path")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: track.filePath)])
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.accentText)
                        .font(.caption2)
                        .disabled(track.isOffline)
                    }
                    Text(track.filePath)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                }

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("SHA-256")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if track.fileHash == nil || track.fileHash?.isEmpty == true {
                            Button {
                                Task { await computeSHA256(for: track) }
                            } label: {
                                if isComputingHash {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("Compute")
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(palette.accentText)
                            .font(.caption2)
                            .disabled(isComputingHash || track.isOffline)
                        }
                    }
                    Text(track.fileHash ?? "Not computed")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }

                if track.musicBrainzRecordingID != nil || track.musicBrainzReleaseID != nil || track.musicBrainzArtistID != nil || track.discogsReleaseID != nil {
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                        if let rec = track.musicBrainzRecordingID { techRow("MB Rec", rec) }
                        if let rel = track.musicBrainzReleaseID { techRow("MB Rel", rel) }
                        if let art = track.musicBrainzArtistID { techRow("MB Artist", art) }
                        if let dg = track.discogsReleaseID { techRow("Discogs", dg) }
                    }
                }

                Divider()

                InspectorRawTagsDisclosureView(track: track)
            }
        }
    }

    private func dynamicRangeSummary(for track: Track) -> String {
        if let dr = track.dynamicRangeDR {
            if let plr = track.peakToLoudnessRatio {
                return String(format: "DR%d (PLR %.1f dB)", dr, plr)
            }
            return "DR\(dr)"
        }
        if let plr = track.peakToLoudnessRatio {
            return String(format: "PLR %.1f dB", plr)
        }
        return "Not scanned"
    }

    private func techRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 96, alignment: .leading)
            Text(value)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func computeSHA256(for track: Track) async {
        isComputingHash = true
        defer { isComputingHash = false }
        let url = URL(fileURLWithPath: track.filePath)
        let hash = await Task.detached(priority: .userInitiated) {
            try? MetadataIO.computeFileSHA256(at: url)
        }.value
        if let hash {
            var updated = track
            updated.fileHash = hash
            try? await appState.database.upsertTrack(updated)
            await appState.reloadTracksFromDatabase()
        }
    }
}

// MARK: - 5. Local Album Notes Section (Zero-Lock-In JSON Journal)

struct InspectorAlbumNotesSection: View {
    var theater = false
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @State private var confirmClear = false
    let track: Track

    private enum NoteField: Hashable {
        case acquired
        case note
    }

    @State private var isExpanded: Bool = false
    @State private var loadedTargetSignature: String = ""
    @State private var loadedAlbumKey: String = ""
    @State private var loadedAlbumTitle: String = ""
    @State private var loadedAlbumArtist: String = ""
    @State private var noteText: String = ""
    @State private var acquiredText: String = ""
    @State private var savedRecord: AlbumNoteRecord? = nil
    @State private var statusHint: String? = nil
    @State private var failedToSave = false
    @State private var isSavingNote = false
    @FocusState private var focusedField: NoteField?

    private var targetSignature: String {
        "\(track.id.uuidString)|\(track.album)|\(track.albumArtistDisplay)|\(track.isCompilation)|\(appState.allTracks.count)"
    }

    private var fallbackAlbumTitle: String {
        let base = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
        return base.isEmpty ? "Unknown Album" : base
    }

    private var fallbackAlbumArtist: String {
        AlbumGrouper.resolvedAlbumArtist(for: track)
    }

    private var displayAlbumTitle: String {
        loadedAlbumTitle.isEmpty ? fallbackAlbumTitle : loadedAlbumTitle
    }

    private var displayAlbumArtist: String {
        loadedAlbumArtist.isEmpty ? fallbackAlbumArtist : loadedAlbumArtist
    }

    private var hasUnsavedChanges: Bool {
        let trimmedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAcquired = acquiredText.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedNote = savedRecord?.note ?? ""
        let savedAcquired = savedRecord?.acquiredNote ?? ""
        return trimmedNote != savedNote || trimmedAcquired != savedAcquired
    }

    private var hasAnyContent: Bool {
        !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !acquiredText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || savedRecord != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 10)

                    Text(theater && !isExpanded && !hasAnyContent ? "Add Album Note" : "Album Notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ink)

                    if !isExpanded {
                        if failedToSave {
                            Text("Save failed")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.criticalTextColor)
                                .lineLimit(1)
                        } else if hasUnsavedChanges {
                            Text("Unsaved")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.accentText)
                                .lineLimit(1)
                        } else if let saved = savedRecord, !saved.isEmpty {
                            Text(saved.note.isEmpty ? saved.acquiredNote : saved.note)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(displayAlbumTitle) · \(displayAlbumArtist)")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Where Acquired")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                        TextField("Record shop, Bandcamp, gift…", text: $acquiredText)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.caption)
                            .focused($focusedField, equals: .acquired)
                            .accessibilityLabel("Where Acquired")
                            .onChange(of: acquiredText) { _, newValue in
                                if newValue.count > LocalAlbumNotesStore.maxAcquiredNoteLength {
                                    acquiredText = String(newValue.prefix(LocalAlbumNotesStore.maxAcquiredNoteLength))
                                }
                            }
                            .onSubmit {
                                commitSave(
                                    key: loadedAlbumKey,
                                    title: displayAlbumTitle,
                                    artist: displayAlbumArtist,
                                    note: noteText,
                                    acquired: acquiredText
                                )
                            }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Personal Notes")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $noteText)
                                .accessibilityLabel("Personal Notes")
                                .font(.caption)
                                .foregroundStyle(palette.ink)
                                .scrollContentBackground(.hidden)
                                .focused($focusedField, equals: .note)
                                .padding(4)
                                .onChange(of: noteText) { _, newValue in
                                    if newValue.count > LocalAlbumNotesStore.maxNoteLength {
                                        noteText = String(newValue.prefix(LocalAlbumNotesStore.maxNoteLength))
                                    }
                                }
                            if noteText.isEmpty {
                                Text("Memories, pressing notes, first listen…")
                                    .font(.caption)
                                    .foregroundStyle(palette.tertiaryInk)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(height: 74)
                        .background(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )
                    }

                    HStack(spacing: 8) {
                        Text(failedToSave ? "Save failed. Draft kept here." : (hasUnsavedChanges ? "Unsaved changes" : (statusHint ?? "Stored on this Mac")))
                            .font(.caption)
                            .foregroundStyle(failedToSave ? palette.criticalTextColor : palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer()

                        if hasAnyContent {
                            Button("Delete Note…", role: .destructive) { confirmClear = true }
                                .controlSize(.small)
                                .disabled(isSavingNote)
                                .confirmationDialog("Delete the note for “\(displayAlbumTitle)”?", isPresented: $confirmClear) {
                                    Button("Delete Note", role: .destructive) {
                                        commitSave(key: loadedAlbumKey, title: displayAlbumTitle, artist: displayAlbumArtist, note: "", acquired: "")
                                    }
                                    Button("Cancel", role: .cancel) {}
                                } message: {
                                    Text("This also removes the acquisition details from this Mac.")
                                }
                        }

                        Button("Save") {
                            commitSave(
                                key: loadedAlbumKey,
                                title: displayAlbumTitle,
                                artist: displayAlbumArtist,
                                note: noteText,
                                acquired: acquiredText
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSavingNote || (!hasUnsavedChanges && !failedToSave))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .disabled(loadedTargetSignature != targetSignature)
        .task(id: targetSignature) {
            let currentSig = targetSignature
            let identity = await resolveCanonicalAlbumIdentity()
            guard !Task.isCancelled, currentSig == targetSignature else { return }

            if !loadedAlbumKey.isEmpty && loadedAlbumKey != identity.key && hasUnsavedChanges {
                await savePreviousDraft()
            }
            let targetKey = identity.key
            let record = await appState.albumNotesStore.note(forKey: targetKey)
            guard !Task.isCancelled, currentSig == targetSignature else { return }
            let draft = appState.unsavedAlbumNotes[targetKey]
            loadedTargetSignature = currentSig
            loadedAlbumKey = targetKey
            loadedAlbumTitle = identity.title
            loadedAlbumArtist = identity.artist
            savedRecord = record
            noteText = String(((draft ?? record)?.note ?? "").prefix(LocalAlbumNotesStore.maxNoteLength))
            acquiredText = String(((draft ?? record)?.acquiredNote ?? "").prefix(LocalAlbumNotesStore.maxAcquiredNoteLength))
            statusHint = nil
            failedToSave = draft != nil
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && newValue == nil && hasUnsavedChanges && !confirmClear && !isSavingNote && loadedTargetSignature == targetSignature {
                commitSave(key: loadedAlbumKey, title: loadedAlbumTitle, artist: loadedAlbumArtist,
                           note: noteText, acquired: acquiredText)
            }
        }
        .onDisappear {
            guard !loadedAlbumKey.isEmpty, hasUnsavedChanges, !confirmClear, !isSavingNote else { return }
            commitSave(key: loadedAlbumKey, title: loadedAlbumTitle, artist: loadedAlbumArtist,
                       note: noteText, acquired: acquiredText)
        }
    }

    private func resolveCanonicalAlbumIdentity() async -> (key: String, title: String, artist: String) {
        let currentTrack = track
        let baseTitle = AlbumGrouper.stripDiscSuffix(from: currentTrack.album).baseTitle
        let fallbackTitle = baseTitle.isEmpty ? "Unknown Album" : baseTitle
        let fallbackArtist = AlbumGrouper.resolvedAlbumArtist(for: currentTrack)
        let fallbackKey = LocalAlbumNotesStore.albumKey(for: currentTrack)

        let allTracksSnapshot = appState.allTracks
        guard !allTracksSnapshot.isEmpty, !baseTitle.isEmpty else {
            return (fallbackKey, fallbackTitle, fallbackArtist)
        }

        let targetAlbumToken = AlbumGrouper.normalizeGroupingToken(fallbackTitle)
        let compute: @Sendable () -> (String, String, String) = {
            let siblings = allTracksSnapshot.filter { candidate in
                let candBase = AlbumGrouper.stripDiscSuffix(from: candidate.album).baseTitle
                return AlbumGrouper.normalizeGroupingToken(candBase) == targetAlbumToken
            }
            if !siblings.isEmpty,
               let grouped = AlbumGrouper.group(tracks: siblings).first(where: { $0.trackIDs.contains(currentTrack.id) }) {
                return (
                    LocalAlbumNotesStore.albumKey(for: grouped),
                    grouped.title,
                    grouped.albumArtist
                )
            }
            return (fallbackKey, fallbackTitle, fallbackArtist)
        }

        if allTracksSnapshot.count <= 4_000 {
            return compute()
        }
        return await Task.detached(priority: .userInitiated) {
            compute()
        }.value
    }

    private func savePreviousDraft() async {
        let clampedNote = String(noteText.prefix(LocalAlbumNotesStore.maxNoteLength))
        let clampedAcquired = String(acquiredText.prefix(LocalAlbumNotesStore.maxAcquiredNoteLength))
        let draft = AlbumNoteRecord(albumKey: loadedAlbumKey, albumTitle: loadedAlbumTitle,
                                    albumArtist: loadedAlbumArtist, note: clampedNote, acquiredNote: clampedAcquired)
        await saveDraft(draft, originalNote: clampedNote, originalAcquired: clampedAcquired)
    }

    private func commitSave(key: String, title: String, artist: String, note: String, acquired: String) {
        guard !key.isEmpty, key == loadedAlbumKey, !isSavingNote else { return }
        let clampedNote = String(note.prefix(LocalAlbumNotesStore.maxNoteLength))
        let clampedAcquired = String(acquired.prefix(LocalAlbumNotesStore.maxAcquiredNoteLength))
        let draft = AlbumNoteRecord(albumKey: key, albumTitle: title, albumArtist: artist, note: clampedNote, acquiredNote: clampedAcquired)
        Task { await saveDraft(draft, originalNote: clampedNote, originalAcquired: clampedAcquired) }
    }

    private func saveDraft(_ draft: AlbumNoteRecord, originalNote: String, originalAcquired: String) async {
        guard !appState.isSwitchingLibrary else { return }
        let key = draft.albumKey
        let capturedDB = appState.database
        let capturedNotesStore = appState.albumNotesStore
        let expectedGen = appState.activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(capturedDB)
        isSavingNote = true
        defer { isSavingNote = false }
        appState.unsavedAlbumNotes[key] = draft
        do {
            let updated = try await capturedNotesStore.save(draft)
            guard !Task.isCancelled,
                  !appState.isSwitchingLibrary,
                  appState.activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(appState.database) == expectedDBID else { return }
            if updated == nil {
                try? await capturedDB.upsertSidecarTombstone(SidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: key,
                    deletedAt: Date(),
                    albumKey: key
                ))
            } else {
                try? await capturedDB.deleteSidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: key
                )
            }
            guard !Task.isCancelled,
                  !appState.isSwitchingLibrary,
                  appState.activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(appState.database) == expectedDBID else { return }
            guard appState.unsavedAlbumNotes[key] == draft else { return }
            appState.unsavedAlbumNotes.removeValue(forKey: key)
            guard key == loadedAlbumKey else { return }
            savedRecord = updated
            failedToSave = false
            // A keystroke arriving during a disk write belongs to the next revision.
            guard noteText == originalNote && acquiredText == originalAcquired else { return }
            noteText = updated?.note ?? ""
            acquiredText = updated?.acquiredNote ?? ""
            statusHint = updated == nil ? "Deleted" : "Saved"
        } catch {
            guard !appState.isSwitchingLibrary,
                  appState.activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(appState.database) == expectedDBID else { return }
            guard appState.unsavedAlbumNotes[key] == draft else { return }
            if key == loadedAlbumKey { failedToSave = true }
            appState.showToast(
                "Couldn’t save the note for “\(draft.albumTitle)”",
                detail: "Your draft is kept in Album Notes until you quit SonoKeep.",
                isError: true, durationSeconds: 8
            )
        }
    }
}
