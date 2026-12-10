import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

@MainActor
internal final class InspectorTagsDraftCoordinator: ObservableObject {
    @Published var hasUnsavedChanges: Bool = false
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
                self?.hasUnsavedChanges = false
            }
            onComplete?(ok)
        }
    }

    func discard() {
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
    @StateObject private var tagsDraftCoordinator = InspectorTagsDraftCoordinator()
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

    public var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: inspectorTabSelection) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.displayName).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .disabled(inspectedTracks.isEmpty && heldTagTracks == nil)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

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
        .onDisappear {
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

            if appState.preferences.tagWritePolicy != .canWriteTags {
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
                    Text("CUE track: edits are saved to the library only.")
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
                        MultiValueChipEditor(
                            title: "Artists",
                            values: $artists,
                            isMixed: mixedFields.contains("artists") && !dirtyFields.contains("artists"),
                            onEdit: { dirtyFields.insert("artists") }
                        )
                        trackedField("Album", key: "album", binding: $album)
                        MultiValueChipEditor(
                            title: "Album Artists",
                            values: $albumArtists,
                            isMixed: mixedFields.contains("albumArtists") && !dirtyFields.contains("albumArtists"),
                            onEdit: { dirtyFields.insert("albumArtists") }
                        )
                        MultiValueChipEditor(
                            title: "Genres",
                            values: $genres,
                            isMixed: mixedFields.contains("genres") && !dirtyFields.contains("genres"),
                            onEdit: { dirtyFields.insert("genres") }
                        )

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

                        MultiValueChipEditor(
                            title: "Moods",
                            values: $moods,
                            isMixed: mixedFields.contains("moods") && !dirtyFields.contains("moods"),
                            onEdit: { dirtyFields.insert("moods") }
                        )

                        HStack(spacing: 14) {
                            Toggle("Compilation", isOn: Binding(
                                get: { isCompilation },
                                set: { isCompilation = $0; dirtyFields.insert("isCompilation") }
                            ))
                            Toggle("Gapless", isOn: Binding(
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
                            MultiValueChipEditor(
                                title: "Composers",
                                values: $composers,
                                isMixed: mixedFields.contains("composers") && !dirtyFields.contains("composers"),
                                onEdit: { dirtyFields.insert("composers") }
                            )
                            trackedField("Work", key: "work", binding: $work)
                            trackedField("Movement", key: "movement", binding: $movement)
                            HStack(spacing: 5) {
                                trackedField("Mvt #", key: "movementNumber", binding: $movementNumber)
                                trackedField("Mvt Total", key: "movementTotal", binding: $movementTotal)
                            }
                            MultiValueChipEditor(
                                title: "Conductors",
                                values: $conductors,
                                isMixed: mixedFields.contains("conductors") && !dirtyFields.contains("conductors"),
                                onEdit: { dirtyFields.insert("conductors") }
                            )
                            MultiValueChipEditor(
                                title: "Performers",
                                values: $performers,
                                isMixed: mixedFields.contains("performers") && !dirtyFields.contains("performers"),
                                onEdit: { dirtyFields.insert("performers") }
                            )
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
                                HStack(spacing: 4) {
                                    Text(row.key)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 84, alignment: .leading)
                                        .lineLimit(1)
                                    TextField("Value", text: Binding(
                                        get: { row.value },
                                        set: {
                                            row.value = $0
                                            dirtyFields.insert("custom:\(row.key)")
                                        }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit { submitEditsIfDirty() }

                                    Button {
                                        let key = row.key
                                        customRows.removeAll { $0.id == row.id }
                                        removedCustomKeys.insert(key)
                                        dirtyFields.insert("custom:\(key)")
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            HStack(spacing: 4) {
                                TextField("KEY", text: $newCustomKey)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(width: 88)
                                    .onSubmit { addCustomFieldRow() }
                                TextField("Value (semicolon separated)", text: $newCustomValue)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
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
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                }

                let isWritingToFiles = appState.preferences.tagWritePolicy == .canWriteTags
                let saveDestination = isWritingToFiles ? "Files" : "Library"
                Button {
                    Task { await applyEdits() }
                } label: {
                    if isApplying {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(dirtyFields.isEmpty
                             ? "Save to \(saveDestination)"
                             : (dirtyFields.count == 1 ? "Save 1 Change to \(saveDestination)" : "Save \(dirtyFields.count) Changes to \(saveDestination)"))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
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
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .onAppear {
            heldTracks = tracks
            hasPendingSelectionChange = false
            heldTracksForHeader = nil
            loadFromTracks(tracks)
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
            .buttonStyle(.borderedProminent)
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
        heldTracks = tracks
        hasPendingSelectionChange = false
        loadFromTracks(tracks)
        draftCoordinator.hasUnsavedChanges = false
    }

    private func syncDraftCoordinator() {
        draftCoordinator.hasUnsavedChanges = hasUnsavedChanges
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

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        let threshold = star * 20
                        let filled = rating >= threshold
                        let half = !filled && rating >= threshold - 10
                        Button {
                            let newRating = (rating == threshold) ? 0 : threshold
                            rating = newRating
                            if statsTracks.count == 1, let first = statsTracks.first {
                                Task { await appState.setTrackRating(trackID: first.id, rating: newRating) }
                            } else {
                                dirtyFields.insert("rating")
                            }
                        } label: {
                            Image(systemName: filled ? "star.fill" : (half ? "star.leadinghalf.filled" : "star"))
                                .font(.caption)
                                .foregroundStyle(filled || half ? palette.accent : Color.secondary.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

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
                        .foregroundStyle(isLoved ? palette.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isLoved ? "Loved" : "Mark as Loved")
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

    private func loadFromTracks(_ sourceTracks: [Track]) {
        dirtyFields.removeAll()
        mixedFields.removeAll()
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
        isCompilation = compVals.count == 1 ? (compVals.first ?? false) : false
        let gapVals = Set(sourceTracks.map(\.isGapless))
        isGapless = gapVals.count == 1 ? (gapVals.first ?? false) : false

        let ratings = Set(sourceTracks.map(\.rating))
        rating = ratings.count == 1 ? (ratings.first ?? 0) : (sourceTracks.first?.rating ?? 0)
        let loveds = Set(sourceTracks.map(\.isLoved))
        isLoved = loveds.count == 1 ? (loveds.first ?? false) : false

        var allKeys = Set<String>()
        for t in sourceTracks { allKeys.formUnion(t.customFields.keys) }
        customRows = allKeys.sorted().map { key in
            let vals = Set(sourceTracks.map { ($0.customFields[key] ?? []).joined(separator: "; ") })
            return CustomRow(key: key, value: vals.count == 1 ? (vals.first ?? "") : "")
        }
    }

    // MARK: - Commit Only Dirty Fields

    private func buildCommitPayload() -> (tracks: [Track], operationName: String)? {
        let targetTracks = activeTracks.map { appState.tracksByID[$0.id] ?? $0 }
        guard !dirtyFields.isEmpty, !targetTracks.isEmpty else { return nil }

        var changes = BatchTagChange()
        if dirtyFields.contains("title") { changes.title = title }
        if dirtyFields.contains("album") { changes.album = album }
        if dirtyFields.contains("artists") { changes.artists = .replace(artists) }
        if dirtyFields.contains("albumArtists") { changes.albumArtists = .replace(albumArtists) }
        if dirtyFields.contains("genres") { changes.genres = .replace(genres) }
        if dirtyFields.contains("composers") { changes.composers = .replace(composers) }
        if dirtyFields.contains("conductors") { changes.conductors = .replace(conductors) }
        if dirtyFields.contains("performers") { changes.performers = .replace(performers) }
        if dirtyFields.contains("moods") { changes.moods = .replace(moods) }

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
                removedCustomKeys.removeAll()
                let refreshedIncoming = tracks.map { appState.tracksByID[$0.id] ?? $0 }
                heldTracks = refreshedIncoming
                hasPendingSelectionChange = false
                loadFromTracks(refreshedIncoming)
                draftCoordinator.hasUnsavedChanges = false
            }
            onComplete?(ok)
        }
    }
}

// MARK: - Multi-Value Chip Editor (Flat Monochrome)

private struct MultiValueChipEditor: View {
    let title: String
    @Binding var values: [String]
    let isMixed: Bool
    let onEdit: () -> Void

    @State private var draftInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isMixed {
                    Text("<Multiple Values>")
                        .font(.caption2.italic())
                        .foregroundStyle(.tertiary)
                }
            }

            if !values.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(Array(values.enumerated()), id: \.offset) { idx, val in
                        HStack(spacing: 4) {
                            Text(val)
                                .font(.caption2)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                values.remove(at: idx)
                                onEdit()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
            }

            HStack(spacing: 4) {
                TextField(isMixed ? "Replace…" : "Add \(title.lowercased())…", text: $draftInput)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit { addDraft() }
                Button {
                    addDraft()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func addDraft() {
        let parts = draftInput
            .components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        for part in parts {
            if !values.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                values.append(part)
            }
        }
        draftInput = ""
        onEdit()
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

                Picker("Artwork Kind", selection: $selectedKind) {
                    ForEach(supportedKinds, id: \.self) { kind in
                        let count = allArtworks.filter { $0.kind == kind }.count
                        Text(count > 1 ? "\(kind.shortTabLabel) (\(count))" : kind.shortTabLabel).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                // Artwork Canvas
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .aspectRatio(1, contentMode: .fit)

                    if let art = activeArtwork, let img = NSImage(data: art.data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(4)
                    } else if selectedKind == .frontCover, let hash = primaryTrack.artworkHash, !hash.isEmpty {
                        GeometryReader { geo in
                            CachedArtworkView(
                                hash: hash,
                                fallbackPath: primaryTrack.filePath,
                                size: min(geo.size.width, geo.size.height) - 8,
                                cornerRadius: 4
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        Text("No \(selectedKind.displayName)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .padding(10)
                            .background(.regularMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            (isDropTargeted || isArtworkCanvasFocused) ? palette.accent : Color(nsColor: .separatorColor),
                            lineWidth: (isDropTargeted || isArtworkCanvasFocused) ? 1.5 : 0.5
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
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

                        Spacer()
                        Text("Page \(currentPageOffset + 1) of \(matchingArtworkIndices.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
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
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                }

                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(activeArtwork == nil ? "Embed File…" : "Replace File…") {
                            Task { await embedFromFile(appendAsNewPage: false) }
                        }
                        .buttonStyle(.borderedProminent)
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
                        extractToFolder()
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
            statusText = "Failed to read image: \(error.localizedDescription)"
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
            statusText = "Cover Art Archive error: \(error.localizedDescription)"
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
            statusText = "Extract failed: \(error.localizedDescription)"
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
                            try? await appState.database.saveArtwork(
                                hash: info.sha256,
                                mimeType: info.mimeType,
                                width: info.width,
                                height: info.height,
                                data: front.data
                            )
                            appState.artworkCache.store(hash: info.sha256, data: front.data)
                        }
                    }
                }

                try await appState.database.upsertTracks(modifiedTracks)
                try await appState.database.saveTagTransaction(result.transaction)
                appState.tagTransactions = (try? await appState.database.fetchTagTransactions(limit: 100)) ?? appState.tagTransactions
                await appState.reloadTracksFromDatabase()
                await loadArtworks()
                let countWord = modifiedTracks.count == 1 ? "track" : "tracks"
                statusText = "Resized artwork on \(modifiedTracks.count) \(countWord) to ≤\(maxDim) px."
                appState.showToast("Bulk Resize Complete", detail: "Resized \(modifiedTracks.count) \(countWord)")
            } catch {
                statusText = "Bulk resize failed: \(error.localizedDescription)"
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
            statusText = "Resize failed: \(error.localizedDescription)"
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
    let track: Track
    @Binding var followSelection: Bool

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

    private var isInspectingPlayingTrack: Bool {
        appState.currentTrack?.id == track.id
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Picker("Lyrics Mode", selection: $mode) {
                        ForEach(LyricsMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)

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
                    SyncedLyricsPlaybackView(
                        progress: appState.playbackProgress,
                        parsedLines: parsedLines,
                        isPlayingThisTrack: isInspectingPlayingTrack,
                        onSelectTimestamp: { ts in
                            if isInspectingPlayingTrack {
                                appState.seek(to: ts)
                            } else {
                                Task {
                                    await appState.playTrack(track)
                                    appState.seek(to: ts)
                                }
                            }
                        }
                    )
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
                    saveSidecarFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .disabled(syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { await embedLyricsIntoTag() }
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Embed in Tag")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSaving)
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .task(id: track.id) {
            await loadLyricsForTrack()
        }
        .onChange(of: syncedLRCText) { _, newValue in
            parsedLines = LyricsManager.parseLRC(newValue).lines
        }
    }

    private var lyricsEditorView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Format", selection: $editSyncedTab) {
                Text("Synced LRC").tag(true)
                Text("Plain Text").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.top, 6)

            if editSyncedTab {
                HStack(spacing: 4) {
                    Text("Shift:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                    .padding(4)
            } else {
                TextEditor(text: $plainText)
                    .font(.callout)
                    .padding(4)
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
            statusText = "LRCLIB error: \(error.localizedDescription)"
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
            statusText = "Sidecar save failed: \(error.localizedDescription)"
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

/// Isolated 5Hz synced-lyrics display subview observing ONLY `PlaybackProgressState`
/// so parent `InspectorDrawerView` and `InspectorLyricsTab` never re-render during playback.
private struct SyncedLyricsPlaybackView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    let parsedLines: [SyncedLyricLine]
    let isPlayingThisTrack: Bool
    let onSelectTimestamp: (Double) -> Void

    private var activeLineIndex: Int? {
        guard isPlayingThisTrack, !parsedLines.isEmpty else { return nil }
        let now = progress.currentTimeSeconds + 0.15
        // Binary search for last line with timestampSeconds <= now
        var lo = 0
        var hi = parsedLines.count - 1
        var best: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            if parsedLines[mid].timestampSeconds <= now {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return best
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

                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(isActive ? .caption.weight(.semibold) : .caption)
                                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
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
    @State private var showRawFrames: Bool = false
    @State private var rawFrames: [RawTagFrame] = []
    @State private var rawFramesLoadedTrackID: UUID? = nil
    @State private var isLoadingRawFrames: Bool = false
    @State private var rawFramesError: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let track = primaryTrack {
                    qualitySectionCard(for: track)
                    technicalSummaryCard(for: track)
                }
            }
            .padding(12)
        }
        .onAppear {
            if showRawFrames, let track = primaryTrack, rawFramesLoadedTrackID != track.id {
                Task { await loadRawFrames(for: track) }
            }
        }
        .onChange(of: showRawFrames) { _, expanded in
            if expanded, let track = primaryTrack, rawFramesLoadedTrackID != track.id {
                Task { await loadRawFrames(for: track) }
            }
        }
        .onChange(of: primaryTrack?.id) { _, _ in
            rawFrames = []
            rawFramesLoadedTrackID = nil
            rawFramesError = nil
            if showRawFrames, let track = primaryTrack {
                Task { await loadRawFrames(for: track) }
            }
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
                            .foregroundStyle(.red)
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

                DisclosureGroup("Extended Raw Tags", isExpanded: $showRawFrames) {
                    VStack(alignment: .leading, spacing: 5) {
                        if track.isOffline {
                            Text("Track is offline.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        } else if isLoadingRawFrames {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Inspecting raw frames…")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        } else if let rawFramesError {
                            Text(rawFramesError)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else if rawFrames.isEmpty {
                            Text("No raw tag frames found.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        } else {
                            Text("\(rawFrames.count) raw \(rawFrames.count == 1 ? "frame" : "frames")")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)

                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(rawFrames.enumerated()), id: \.offset) { _, frame in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(frame.container.rawValue)
                                                .foregroundStyle(.tertiary)
                                            Text(frame.frameID)
                                                .fontWeight(.semibold)
                                                .foregroundStyle(.primary)
                                            if !frame.description.isEmpty {
                                                Text(frame.description)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text("\(frame.byteSize) bytes")
                                                .foregroundStyle(.tertiary)
                                                .monospacedDigit()
                                        }
                                        .font(.system(.caption2, design: .monospaced))

                                        Text(frame.value.isEmpty ? "None" : frame.value)
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .lineLimit(3)
                                    }
                                    .padding(.vertical, 3)
                                    Divider()
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption2.weight(.semibold))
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

    private func loadRawFrames(for track: Track) async {
        guard !track.isOffline else {
            rawFrames = []
            rawFramesLoadedTrackID = track.id
            rawFramesError = nil
            return
        }
        let targetID = track.id
        let url = URL(fileURLWithPath: track.filePath)
        isLoadingRawFrames = true
        rawFramesError = nil
        defer {
            if primaryTrack?.id == targetID {
                isLoadingRawFrames = false
            }
        }

        do {
            let frames = try await Task.detached(priority: .userInitiated) {
                try MetadataIO.inspectRawFrames(at: url)
            }.value
            guard primaryTrack?.id == targetID else { return }
            rawFrames = frames
            rawFramesLoadedTrackID = targetID
        } catch {
            guard primaryTrack?.id == targetID else { return }
            rawFrames = []
            rawFramesLoadedTrackID = targetID
            rawFramesError = error.localizedDescription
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

private struct InspectorAlbumNotesSection: View {
    @Environment(\.skPalette) private var palette
    let track: Track

    private enum NoteField: Hashable {
        case acquired
        case note
    }

    @State private var isExpanded: Bool = false
    @State private var loadedAlbumKey: String = ""
    @State private var loadedAlbumTitle: String = ""
    @State private var loadedAlbumArtist: String = ""
    @State private var noteText: String = ""
    @State private var acquiredText: String = ""
    @State private var savedRecord: AlbumNoteRecord? = nil
    @State private var statusHint: String? = nil
    @FocusState private var focusedField: NoteField?

    private var albumKey: String {
        LocalAlbumNotesStore.albumKey(for: track)
    }

    private var albumTitle: String {
        let base = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
        return base.isEmpty ? "Unknown Album" : base
    }

    private var albumArtist: String {
        AlbumGrouper.resolvedAlbumArtist(for: track)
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
                        .foregroundStyle(.secondary)
                        .frame(width: 10)

                    Text("Album Notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    if !isExpanded, let saved = savedRecord, !saved.isEmpty {
                        Text(saved.note.isEmpty ? saved.acquiredNote : saved.note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(albumTitle) · \(albumArtist)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Where acquired")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("Record shop, Bandcamp, gift…", text: $acquiredText)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.caption)
                            .focused($focusedField, equals: .acquired)
                            .onSubmit {
                                commitSave(
                                    key: albumKey,
                                    title: albumTitle,
                                    artist: albumArtist,
                                    note: noteText,
                                    acquired: acquiredText
                                )
                            }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Personal notes")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $noteText)
                                .font(.caption)
                                .scrollContentBackground(.hidden)
                                .focused($focusedField, equals: .note)
                                .padding(4)
                            if noteText.isEmpty {
                                Text("Memories, pressing notes, first listen…")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(height: 74)
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        )
                    }

                    HStack(spacing: 8) {
                        Text(statusHint ?? "Saved locally to album-notes.json")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)

                        Spacer()

                        if hasAnyContent {
                            Button("Clear") {
                                noteText = ""
                                acquiredText = ""
                                commitSave(
                                    key: albumKey,
                                    title: albumTitle,
                                    artist: albumArtist,
                                    note: "",
                                    acquired: ""
                                )
                            }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }

                        Button("Save") {
                            commitSave(
                                key: albumKey,
                                title: albumTitle,
                                artist: albumArtist,
                                note: noteText,
                                acquired: acquiredText
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!hasUnsavedChanges)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .task(id: albumKey) {
            if !loadedAlbumKey.isEmpty && loadedAlbumKey != albumKey && hasUnsavedChanges {
                let prevKey = loadedAlbumKey
                let prevTitle = loadedAlbumTitle
                let prevArtist = loadedAlbumArtist
                let prevNote = noteText
                let prevAcquired = acquiredText
                _ = try? await LocalAlbumNotesStore.shared.save(
                    albumKey: prevKey,
                    albumTitle: prevTitle,
                    albumArtist: prevArtist,
                    note: prevNote,
                    acquiredNote: prevAcquired
                )
            }

            let targetKey = albumKey
            let record = await LocalAlbumNotesStore.shared.note(forKey: targetKey)
            guard targetKey == albumKey else { return }
            loadedAlbumKey = targetKey
            loadedAlbumTitle = albumTitle
            loadedAlbumArtist = albumArtist
            savedRecord = record
            noteText = record?.note ?? ""
            acquiredText = record?.acquiredNote ?? ""
            statusHint = nil
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && newValue == nil && hasUnsavedChanges {
                commitSave(
                    key: albumKey,
                    title: albumTitle,
                    artist: albumArtist,
                    note: noteText,
                    acquired: acquiredText
                )
            }
        }
        .onDisappear {
            if !loadedAlbumKey.isEmpty && hasUnsavedChanges {
                let key = loadedAlbumKey
                let title = loadedAlbumTitle
                let artist = loadedAlbumArtist
                let note = noteText
                let acquired = acquiredText
                Task {
                    _ = try? await LocalAlbumNotesStore.shared.save(
                        albumKey: key,
                        albumTitle: title,
                        albumArtist: artist,
                        note: note,
                        acquiredNote: acquired
                    )
                }
            }
        }
    }

    private func commitSave(
        key: String,
        title: String,
        artist: String,
        note: String,
        acquired: String
    ) {
        Task {
            do {
                let updated = try await LocalAlbumNotesStore.shared.save(
                    albumKey: key,
                    albumTitle: title,
                    albumArtist: artist,
                    note: note,
                    acquiredNote: acquired
                )
                guard key == albumKey else { return }
                savedRecord = updated
                noteText = updated?.note ?? ""
                acquiredText = updated?.acquiredNote ?? ""
                statusHint = updated == nil ? "Cleared" : "Saved"
            } catch {
                statusHint = "Could not save note"
            }
        }
    }
}
