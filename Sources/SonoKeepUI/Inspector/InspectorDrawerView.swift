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
            // Added and taken away again. `current` holds only what the songs share, so change nothing.
            return .add([])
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
        if dirtyFields.contains("trackNumber") {
            let typed = Self.numberAndTotal(trackNumber)
            if let n = typed.number { changes.trackNumber = n }
            if let n = typed.total, !dirtyFields.contains("trackTotal") { changes.trackTotal = n }
        }
        if dirtyFields.contains("trackTotal"), let n = Int(trackTotal.trimmingCharacters(in: .whitespaces)) { changes.trackTotal = n }
        if dirtyFields.contains("discNumber") {
            let typed = Self.numberAndTotal(discNumber)
            if let n = typed.number { changes.discNumber = n }
            if let n = typed.total, !dirtyFields.contains("discTotal") { changes.discTotal = n }
        }
        if dirtyFields.contains("discTotal"), let n = Int(discTotal.trimmingCharacters(in: .whitespaces)) { changes.discTotal = n }
        if dirtyFields.contains("year"), let n = Int(year.trimmingCharacters(in: .whitespaces).prefix(4)) { changes.year = n }
        if dirtyFields.contains("originalYear"), let n = Int(originalYear.trimmingCharacters(in: .whitespaces).prefix(4)) { changes.originalYear = n }
        // Tempo programs write "120.5". Only whole numbers are kept, but the edit must not get lost without a word.
        if dirtyFields.contains("bpm"),
           let n = Self.tempo(bpm) {
            changes.bpm = n
        }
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
            ? String(localized: "Inspector Edit (\(targetTracks[0].displayTitle))")
            : String(localized: "Inspector Batch Edit (\(targetTracks.count) tracks)")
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

    /// "3/12" is track 3 of 12.
    private static func numberAndTotal(_ text: String) -> (number: Int?, total: Int?) {
        let parts = text.split(separator: "/", maxSplits: 1).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        return (parts.first ?? nil, parts.count > 1 ? parts[1] : nil)
    }

    private static func tempo(_ text: String) -> Int? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")).flatMap { Int(exactly: $0.rounded()) }
    }

    /// The name of the first number field whose text is no number. It cannot be saved, and saving the rest would look as if it were.
    var fieldWithoutValidNumber: String? {
        func number(_ text: String) -> Int? { Int(text.trimmingCharacters(in: .whitespaces)) }
        func yearNumber(_ text: String) -> Int? { Int(text.trimmingCharacters(in: .whitespaces).prefix(4)) }
        let fields: [(key: String, name: String, text: String, value: Int?)] = [
            ("trackNumber", String(localized: "Track #"), trackNumber, Self.numberAndTotal(trackNumber).number),
            ("trackTotal", String(localized: "Track #"), trackTotal, number(trackTotal)),
            ("discNumber", String(localized: "Disc #"), discNumber, Self.numberAndTotal(discNumber).number),
            ("discTotal", String(localized: "Disc #"), discTotal, number(discTotal)),
            ("year", String(localized: "Year"), year, yearNumber(year)),
            ("originalYear", String(localized: "Orig"), originalYear, yearNumber(originalYear)),
            ("bpm", "BPM", bpm, Self.tempo(bpm)),
            ("movementNumber", String(localized: "Mvt #"), movementNumber, number(movementNumber)),
            ("movementTotal", String(localized: "Mvt Total"), movementTotal, number(movementTotal))
        ]
        return fields.first {
            dirtyFields.contains($0.key) && $0.value == nil && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty
        }?.name
    }

    func onlySongs(in rows: [UUID: Track]) -> InspectorTagsDraftSnapshot {
        var draft = self
        draft.heldTracks.removeAll { rows[$0.id] == nil }
        return draft
    }

    /// What the user typed on field `key`, to see whether it changed.
    private func entry(_ key: String) -> [String] {
        switch key {
        case "title": return [title]
        case "album": return [album]
        case "trackNumber": return [trackNumber]
        case "trackTotal": return [trackTotal]
        case "discNumber": return [discNumber]
        case "discTotal": return [discTotal]
        case "year": return [year]
        case "originalYear": return [originalYear]
        case "releaseDate": return [releaseDate]
        case "grouping": return [grouping]
        case "comment": return [comment]
        case "recordLabel": return [recordLabel]
        case "catalogNumber": return [catalogNumber]
        case "bpm": return [bpm]
        case "musicalKey": return [musicalKey]
        case "isCompilation": return [String(isCompilation)]
        case "isGapless": return [String(isGapless)]
        case "artists": return artists
        case "albumArtists": return albumArtists
        case "genres": return genres
        case "composers": return composers
        case "conductors": return conductors
        case "performers": return performers
        case "moods": return moods
        case "work": return [work]
        case "movement": return [movement]
        case "movementNumber": return [movementNumber]
        case "movementTotal": return [movementTotal]
        case "orchestra": return [orchestra]
        case "sortTitle": return [sortTitle]
        case "sortArtist": return [sortArtist]
        case "sortAlbum": return [sortAlbum]
        case "sortAlbumArtist": return [sortAlbumArtist]
        case "sortComposer": return [sortComposer]
        case "rating": return [String(rating)]
        case "isLoved": return [String(isLoved)]
        default: return customRows.filter { "custom:\($0.key)" == key }.map(\.value)
        }
    }

    /// What was typed after `saved` was taken, or nil when there is nothing more to save.
    func editsMade(since saved: InspectorTagsDraftSnapshot) -> InspectorTagsDraftSnapshot? {
        guard !dirtyFields.isEmpty else { return nil }
        // Discarded meanwhile, and other songs are edited now.
        guard heldTracks.map(\.id) == saved.heldTracks.map(\.id) else { return self }
        let changed = dirtyFields.filter { key in
            !saved.dirtyFields.contains(key) || entry(key) != saved.entry(key)
                || addedMultiValues[key] != saved.addedMultiValues[key]
                || removedMultiValues[key] != saved.removedMultiValues[key]
                || replacedMultiFields.contains(key) != saved.replacedMultiFields.contains(key)
        }
        guard !changed.isEmpty else { return nil }
        var rest = self
        rest.dirtyFields = changed
        rest.addedMultiValues = addedMultiValues.filter { changed.contains($0.key) }
        rest.removedMultiValues = removedMultiValues.filter { changed.contains($0.key) }
        rest.replacedMultiFields = replacedMultiFields.intersection(changed)
        rest.removedCustomKeys = removedCustomKeys.filter { changed.contains("custom:\($0)") }
        // Songs that differed have what was saved in common now. A list that was only added to can still differ.
        for key in saved.dirtyFields.subtracting(changed)
        where saved.addedMultiValues[key] == nil && saved.removedMultiValues[key] == nil {
            rest.mixedFields.remove(key)
        }
        return rest
    }

    /// The name under which a typed custom field is kept: an existing row keeps its spelling, because only a field
    /// marked under exactly that name is saved.
    static func customKey(for typed: String, among keys: [String]) -> String {
        keys.first { $0.caseInsensitiveCompare(typed) == .orderedSame } ?? typed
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
    /// The edits as they are now; nil when there is nothing to save.
    var currentDraft: (() -> InspectorTagsDraftSnapshot?)?

    @discardableResult
    func apply(onComplete: (@MainActor (Bool) -> Void)? = nil) async -> TagEditCommitOutcome {
        guard let applyHandler else {
            onComplete?(false)
            return .committed(false)
        }
        // The handler says itself what is left unsaved: more can have been typed while the files were written.
        return await applyHandler(onComplete)
    }

    func discard() {
        savedSnapshot = nil
        discardHandler?()
        hasUnsavedChanges = false
    }

    func detachHandlers() {
        applyHandler = nil
        discardHandler = nil
        buildCommitPayload = nil
        currentDraft = nil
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
    /// Song whose lyrics have unsaved edits. The Lyrics tab stays on it until they are saved or discarded.
    @State private var heldLyricsTrack: Track? = nil
    @State private var pendingUnsavedAction: PendingUnsavedAction? = nil
    @State private var allowLeaveWithoutPrompt: Bool = false
    @State private var lastObservedInspectorTab: InspectorTab = .tags
    @State private var showEnableTagWriteConfirm: Bool = false
    @StateObject private var cueFacts = CueFactsCache()

    public init() {}

    private var inspectedTracks: [Track] { Self.inspectedTracks(in: appState) }

    /// The songs the inspector shows now. A running task keeps the view value it started with, so it asks here.
    static func inspectedTracks(in appState: AppState) -> [Track] {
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

    private func resolvedLyricsTarget(from tracks: [Track]) -> Track? {
        if let heldLyricsTrack {
            return heldLyricsTrack
        }
        if lyricsFollowSelection {
            return tracks.first ?? appState.currentTrack
        }
        return appState.currentTrack ?? tracks.first
    }

    private func resolvedHeaderTracks(from tracks: [Track], lyricsTarget: Track?) -> [Track] {
        if appState.inspectorTab == .tags, let held = heldTagTracks, !held.isEmpty {
            return held
        }
        if appState.inspectorTab == .lyrics, let target = lyricsTarget {
            return [target]
        }
        return tracks
    }

    private var isHeaderHoldingEdits: Bool {
        switch appState.inspectorTab {
        case .tags: return heldTagTracks?.isEmpty == false
        case .lyrics: return heldLyricsTrack != nil
        default: return false
        }
    }

    private var isHeaderShowingNowPlaying: Bool {
        if isHeaderHoldingEdits { return false }
        if appState.inspectorTab == .lyrics && !lyricsFollowSelection && appState.currentTrack != nil {
            return true
        }
        return isShowingNowPlayingFallback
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

    private func inspectorTabPicker(isDisabled: Bool) -> some View {
        HStack(spacing: 2) {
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
        .measuredOnce()
    }

    private func inspectorTabButton(for tab: InspectorTab) -> some View {
        let active = inspectorTabSelection.wrappedValue == tab
        let labelColor: Color = active ? palette.ink : palette.secondaryInk
        let bgColor: Color = active ? palette.chosenFill : .clear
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
        let tracks = inspectedTracks
        let primary = tracks.first
        let lyricsTarget = resolvedLyricsTarget(from: tracks)
        let header = resolvedHeaderTracks(from: tracks, lyricsTarget: lyricsTarget)
        let tabsDisabled = tracks.isEmpty && (heldTagTracks?.isEmpty ?? true)
        let headerCueToken = TrackCollectionToken(tracks: header, revisionHint: appState.libraryDataRevision)
        let tagsSelectionToken = TrackCollectionToken(tracks: tracks, revisionHint: appState.libraryDataRevision)

        VStack(spacing: 0) {
            inspectorTabPicker(isDisabled: tabsDisabled)

            Divider()

            if header.isEmpty {
                SonoKeepUnavailableView(
                    String(localized: "No Selection"),
                    systemImage: "info.circle",
                    description: Text("Select a track to see its tags and details.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                selectionHeader(for: header)
                Divider()

                if let headerPrimary = header.first {
                    InspectorAlbumNotesSection(track: headerPrimary)
                    Divider()
                }

                switch appState.inspectorTab {
                case .tags:
                    InspectorTagsEditorTab(
                        selectionToken: tagsSelectionToken,
                        isInitiallyLong: SelectionValuesReader.isLong(tracks),
                        heldTracksForHeader: $heldTagTracks,
                        draftCoordinator: tagsDraftCoordinator
                    )

                case .artwork:
                    if let primary {
                        InspectorArtworkTab(tracks: tracks, primaryTrack: primary)
                    }

                case .lyrics:
                    if let target = lyricsTarget {
                        InspectorLyricsTab(
                            track: target,
                            followSelection: $lyricsFollowSelection,
                            heldTrack: $heldLyricsTrack
                        )
                    }

                case .details:
                    InspectorDetailsAndQualityTab(primaryTrack: primary)
                }
            }
        }
        .background(palette.background)
        .onAppear {
            lastObservedInspectorTab = appState.inspectorTab
            if let draft = appState.inspectorLyricsDraft,
               draft.libraryGeneration == appState.activeLibraryGeneration {
                heldLyricsTrack = draft.track
            }
            appState.hasUnsavedInspectorChanges = tagsDraftCoordinator.hasUnsavedChanges
            let pendingActionBinding = $pendingUnsavedAction
            let allowLeaveBinding = $allowLeaveWithoutPrompt
            appState.inspectorUnsavedTransitionHandler = { [weak appState, weak coordinator = tagsDraftCoordinator] continuation in
                if let appState,
                   let coordinator,
                   appState.inspectorTab == .tags,
                   coordinator.hasUnsavedChanges,
                   !allowLeaveBinding.wrappedValue
                {
                    pendingActionBinding.wrappedValue = .externalTransition(continuation)
                } else {
                    continuation()
                }
            }
        }
        .onChange(of: headerCueToken, initial: true) { _, _ in
            cueFacts.refreshIfLong(tracks: header, revision: appState.libraryDataRevision)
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
            heldTagTracks = nil
            heldLyricsTrack = nil
            appState.inspectorLyricsDraft = nil
            tagsDraftCoordinator.discard()
            appState.hasUnsavedInspectorChanges = false
            Task { @MainActor in
                allowLeaveWithoutPrompt = false
            }
        }
        .onDisappear {
            cueFacts.stop()
            if let oldHeld = heldTagTracks {
                heldTagTracks = nil
                LongLists.letGo(oldHeld)
            }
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
                tagsDraftCoordinator.detachHandlers()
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
        let draft = tagsDraftCoordinator.currentDraft?() ?? tagsDraftCoordinator.savedSnapshot
        let alert = NSAlert()
        alert.messageText = String(localized: "Apply Unsaved Tag Changes?")
        alert.informativeText = String(localized: "You have unsaved tag edits. Apply them before closing the inspector, or discard your changes.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Apply"))
        alert.addButton(withTitle: String(localized: "Discard"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            // M4: Do NOT clear hasUnsavedChanges before the user answers the first-edit prompt;
            // if they cancel, keep edits intact and reopen the inspector so no input is lost.
            if let draft {
                if let field = draft.fieldWithoutValidNumber {
                    appState.showToast(
                        String(localized: "Save Failed"), detail: String(localized: "Enter a valid number for \(field)."), isError: true
                    )
                    appState.showInspector = true
                    return
                }
                Task {
                    guard let payload = await appState.commitPayload(of: draft) else {
                        appState.showSongIsGone(draft.heldTracks.first)
                        return
                    }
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

    private func selectionHeader(for headerTracks: [Track]) -> some View {
        let facts = cueFacts.facts(for: headerTracks, revision: appState.libraryDataRevision)
        let hasAnyCueSubtrack = facts.hasAny
        let cueOnly = facts.isOnly
        return VStack(alignment: .leading, spacing: 6) {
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
                            Text(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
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
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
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
                    .foregroundStyle(palette.ink)
                    .help("Switch to Safe Tag Writing (saves a snapshot before every file change)")
                }
                .alert("Enable Safe Tag Writing?", isPresented: $showEnableTagWriteConfirm) {
                    Button("Enable Safe Tag Writing") {
                        appState.preferences.tagWritePolicy = .canWriteTags
                        appState.savePreferences()
                    }
                    Button("Keep Library Only", role: .cancel) {}
                } message: {
                    Text("SonoKeep will write tag and artwork edits to your audio files and save a snapshot before every change. You can switch back to Library Only anytime in Settings.")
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
        .measuredOnce()
    }
}

// MARK: - 1. Inspector Tags Tab (Single & Safe Multi-Track Batch Editor)

/// Play totals for the selected songs. Counted again only when the selection or the library changes.
@MainActor
private final class SelectionStatsCache {
    private var token: TrackCollectionToken?
    private var cached = SelectionStats()

    /// `latest` are the lists that may hold a newer copy of a song.
    func stats(for newToken: TrackCollectionToken, of selection: [Track], latest: () -> [[UUID: Track]]) -> SelectionStats {
        guard newToken != token else { return cached }
        var stats = SelectionStats()
        var skippedTracks = 0
        let lists = latest()
        func add(_ track: Track) {
            stats.plays += track.playCount
            stats.skips += track.skipCount
            if let played = track.lastPlayed { stats.lastPlayed = max(stats.lastPlayed ?? played, played) }
            if track.isSkippedInAutomation { skippedTracks += 1 }
        }
        for index in selection.indices {
            let id = selection[index].id
            if let newer = lists.lazy.compactMap({ $0[id] }).first { add(newer) } else { add(selection[index]) }
        }
        stats.anySkipped = skippedTracks > 0
        stats.allSkipped = !selection.isEmpty && skippedTracks == selection.count
        token = newToken
        cached = stats
        return stats
    }
}

/// Whether songs of a CUE sheet are selected. Counted again only when the selection or the library changes.
/// Short selections are checked immediately; very long selections run off the main thread so opening the inspector never stalls.
@MainActor
internal final class CueFactsCache: ObservableObject {
    private var syncToken: TrackCollectionToken?
    private var syncFacts = SelectionCueFacts()
    private var asyncToken: TrackCollectionToken?
    private var asyncFacts = SelectionCueFacts()
    @Published private(set) var asyncUpdateNonce: Int = 0
    private var work: Task<Void, Never>?

    func facts(for tracks: [Track], revision: Int) -> SelectionCueFacts {
        guard !tracks.isEmpty else { return SelectionCueFacts() }
        let newToken = TrackCollectionToken(tracks: tracks, revisionHint: revision)
        if !SelectionValuesReader.isLong(tracks) {
            if syncToken == newToken { return syncFacts }
            let computed = Self.compute(tracks) ?? SelectionCueFacts()
            syncToken = newToken
            syncFacts = computed
            return computed
        }
        return asyncToken == newToken ? asyncFacts : SelectionCueFacts()
    }

    func refreshIfLong(tracks: [Track], revision: Int) {
        work?.cancel()
        work = nil
        guard SelectionValuesReader.isLong(tracks) else { return }
        let newToken = TrackCollectionToken(tracks: tracks, revisionHint: revision)
        guard asyncToken != newToken else { return }
        work = Task { [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                Self.compute(tracks, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled, let self, let computed else { return }
            self.asyncToken = newToken
            self.asyncFacts = computed
            self.work = nil
            if computed != SelectionCueFacts() {
                self.asyncUpdateNonce &+= 1
            }
        }
    }

    func stop() {
        work?.cancel()
        work = nil
    }

    nonisolated static func compute(_ tracks: [Track], isCancelled: () -> Bool = { false }) -> SelectionCueFacts? {
        guard !tracks.isEmpty else { return SelectionCueFacts() }
        return tracks.withUnsafeBufferPointer { buffer -> SelectionCueFacts? in
            guard let base = buffer.baseAddress else { return SelectionCueFacts() }
            var hasAny = false
            var hasNonCue = false
            for i in 0..<buffer.count {
                if (i & 0x3FF) == 0, isCancelled() { return nil }
                let p = base + i
                if p.pointee.cueSheetPath != nil || p.pointee.cueTrackNumber != nil {
                    hasAny = true
                } else {
                    hasNonCue = true
                }
                if hasAny && hasNonCue { break }
            }
            return SelectionCueFacts(hasAny: hasAny, isOnly: hasAny && !hasNonCue)
        }
    }
}

private struct InspectorTagsEditorTab: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    let selectionToken: TrackCollectionToken
    @Binding var heldTracksForHeader: [Track]?
    @ObservedObject var draftCoordinator: InspectorTagsDraftCoordinator

    private var tracks: [Track] { InspectorDrawerView.inspectedTracks(in: appState) }

    @MainActor
    init(
        selectionToken: TrackCollectionToken,
        isInitiallyLong: Bool,
        heldTracksForHeader: Binding<[Track]?>,
        draftCoordinator: InspectorTagsDraftCoordinator
    ) {
        self.selectionToken = selectionToken
        self._heldTracksForHeader = heldTracksForHeader
        self._draftCoordinator = ObservedObject(wrappedValue: draftCoordinator)
        let hasSavedDraft = !(draftCoordinator.savedSnapshot?.dirtyFields.isEmpty ?? true)
        self._awaitsValues = State(initialValue: !hasSavedDraft && isInitiallyLong)
    }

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

    @State private var lastTagSignature: SelectionDataSignature?
    @State private var statsCache = SelectionStatsCache()
    @State private var valuesReader = SelectionValuesReader()
    /// Play totals of a very long selection; a shorter one is counted by `statsCache`.
    @State private var longSelectionStats = SelectionStats()
    @State private var longCueFacts = SelectionCueFacts()
    /// Other songs are selected and their values are still being read. The fields are empty and locked until then.
    @State private var awaitsValues: Bool
    @State private var showsReading = false
    /// Goes up when other songs are loaded, so half-typed text never carries over to them.
    @State private var loadedSelectionCount = 0

    private struct SelectionDataSignature: Equatable {
        let trackIDs: [UUID]
        let tagDigest: Int
    }

    private var hasUnsavedChanges: Bool {
        !dirtyFields.isEmpty
    }

    private var activeTracks: [Track] {
        (hasUnsavedChanges && !heldTracks.isEmpty) ? heldTracks : tracks
    }

    /// Combines selected track IDs and a digest of editable tag fields (excluding rating/loved/playCount)
    /// so external inline or Tag Workbench edits refresh the Inspector immediately while rating/love clicks
    /// never disrupt dirty edits.
    private var selectionSignature: SelectionDataSignature {
        // Thousands of songs: any change of the library counts, reading all their tags takes longer than loading them again.
        if SelectionValuesReader.isLong(tracks) {
            return SelectionDataSignature(trackIDs: [], tagDigest: selectionToken.hashValue)
        }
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
                LazyVStack(alignment: .leading, spacing: 7) {
                    ratingAndStatsBar

                    Divider()
                        .padding(.vertical, 3)

                    coreMetadataTopRows
                    coreMetadataLowerRows

                    Divider()
                        .padding(.vertical, 3)

                    classicalSection

                    Divider()
                        .padding(.vertical, 3)

                    sortTagsSection

                    Divider()
                        .padding(.vertical, 3)

                    customFieldsSection
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .disabled(awaitsValues)
            }
            .overlay(alignment: .top) { readingNote }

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

                let hasNonCueTrack = SelectionValuesReader.isLong(heldTracks)
                    ? !longCueFacts.isOnly
                    : SharedTrackValues.contains(in: heldTracks) { $0.pointee.cueSheetPath == nil && $0.pointee.cueTrackNumber == nil }
                let isWritingToFiles = appState.preferences.tagWritePolicy == .canWriteTags && hasNonCueTrack
                Button {
                    Task { await applyEdits() }
                } label: {
                    if isApplying {
                        Text(isWritingToFiles ? "Saving to Files" : "Saving to Library")
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(dirtyFields.isEmpty
                             ? "No changes"
                             : dirtyFields.count == 1
                             ? (isWritingToFiles ? "Save 1 Change to Files" : "Save 1 Change to Library")
                             : (isWritingToFiles ? "Save \(dirtyFields.count) Changes to Files" : "Save \(dirtyFields.count) Changes to Library"))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(StudioPrimaryButton())
                .controlSize(.small)
                .disabled(dirtyFields.isEmpty || isApplying)

                HStack(spacing: 6) {
                    Button("Tag Workbench") {
                        appState.navigate(to: .tagWorkbench)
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
            .measuredOnce()
        }
        .onAppear {
            if let persisted = draftCoordinator.savedSnapshot, !persisted.dirtyFields.isEmpty {
                // H4: Restore complete dirty draft seamlessly after cross-pane move or pane swap.
                restore(from: persisted)
                hasPendingSelectionChange = !SharedTrackValues.areSameSongs(tracks, persisted.heldTracks)
                heldTracksForHeader = persisted.heldTracks
            } else {
                hasPendingSelectionChange = false
                heldTracksForHeader = nil
                load(tracks)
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
        .onChange(of: TrackCollectionToken(tracks: heldTracks)) { _, _ in
            if hasUnsavedChanges {
                heldTracksForHeader = heldTracks
            }
            syncDraftCoordinator()
        }
        .onDisappear {
            if !dirtyFields.isEmpty {
                draftCoordinator.savedSnapshot = captureDraftSnapshot()
            } else {
                draftCoordinator.savedSnapshot = nil
                draftCoordinator.detachHandlers()
                let oldHeld = heldTracks
                heldTracks = []
                LongLists.letGo(oldHeld)
            }
            if let oldHeader = heldTracksForHeader {
                heldTracksForHeader = nil
                LongLists.letGo(oldHeader)
            }
            valuesReader.stop()
        }
        .task(id: awaitsValues) {
            showsReading = false
            guard awaitsValues else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsReading = true }
        }
        .onChange(of: selectionToken) { _, _ in
            syncRatingAndLove()
            let signature = selectionSignature
            guard signature != lastTagSignature else { return }
            lastTagSignature = signature
            if hasUnsavedChanges {
                if !SharedTrackValues.areSameSongs(tracks, heldTracks) {
                    hasPendingSelectionChange = true
                    heldTracksForHeader = heldTracks
                }
            } else {
                hasPendingSelectionChange = false
                heldTracksForHeader = nil
                load(tracks)
            }
        }
    }

    @ViewBuilder
    private var coreMetadataTopRows: some View {
        sectionTitle(String(localized: "Core Metadata"))

        trackedField(String(localized: "Title"), key: "title", binding: $title)
        multiValueEditor(title: String(localized: "Artists"), key: "artists", values: $artists)
        trackedField(String(localized: "Album"), key: "album", binding: $album)
        multiValueEditor(title: String(localized: "Album Artists"), key: "albumArtists", values: $albumArtists)
        multiValueEditor(title: String(localized: "Genres"), key: "genres", values: $genres)

        HStack(spacing: 5) {
            trackedField(String(localized: "Track #"), key: "trackNumber", binding: $trackNumber)
            trackedField(String(localized: "Of"), key: "trackTotal", binding: $trackTotal)
            trackedField(String(localized: "Disc #"), key: "discNumber", binding: $discNumber)
            trackedField(String(localized: "Of"), key: "discTotal", binding: $discTotal)
        }

        HStack(spacing: 5) {
            trackedField(String(localized: "Year"), key: "year", binding: $year)
            trackedField(String(localized: "Orig"), key: "originalYear", binding: $originalYear)
            trackedField("BPM", key: "bpm", binding: $bpm)
            trackedField(String(localized: "Key"), key: "musicalKey", binding: $musicalKey)
        }
    }

    @ViewBuilder
    private var coreMetadataLowerRows: some View {
        trackedField(String(localized: "Release Date"), key: "releaseDate", binding: $releaseDate)
        trackedField(String(localized: "Grouping"), key: "grouping", binding: $grouping)
        trackedField(String(localized: "Record Label"), key: "recordLabel", binding: $recordLabel)
        trackedField(String(localized: "Catalog #"), key: "catalogNumber", binding: $catalogNumber)
        trackedField(String(localized: "Comment"), key: "comment", binding: $comment)

        multiValueEditor(title: String(localized: "Moods"), key: "moods", values: $moods)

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
        .accentCheckbox()
        .font(.caption)
    }

    private var classicalSection: some View {
        DisclosureGroup("Classical", isExpanded: $showClassical) {
            VStack(alignment: .leading, spacing: 7) {
                multiValueEditor(title: String(localized: "Composers"), key: "composers", values: $composers)
                trackedField(String(localized: "Work"), key: "work", binding: $work)
                trackedField(String(localized: "Movement"), key: "movement", binding: $movement)
                HStack(spacing: 5) {
                    trackedField(String(localized: "Mvt #"), key: "movementNumber", binding: $movementNumber)
                    trackedField(String(localized: "Mvt Total"), key: "movementTotal", binding: $movementTotal)
                }
                multiValueEditor(title: String(localized: "Conductors"), key: "conductors", values: $conductors)
                multiValueEditor(title: String(localized: "Performers"), key: "performers", values: $performers)
                trackedField(String(localized: "Orchestra"), key: "orchestra", binding: $orchestra)
            }
            .padding(.top, 5)
        }
        .font(.caption.weight(.semibold))
    }

    private var sortTagsSection: some View {
        DisclosureGroup("Sort Tags", isExpanded: $showSortTags) {
            VStack(alignment: .leading, spacing: 7) {
                trackedField(String(localized: "Sort Title"), key: "sortTitle", binding: $sortTitle)
                trackedField(String(localized: "Sort Artist"), key: "sortArtist", binding: $sortArtist)
                trackedField(String(localized: "Sort Album"), key: "sortAlbum", binding: $sortAlbum)
                trackedField(String(localized: "Sort Album Artist"), key: "sortAlbumArtist", binding: $sortAlbumArtist)
                trackedField(String(localized: "Sort Composer"), key: "sortComposer", binding: $sortComposer)
            }
            .padding(.top, 5)
        }
        .font(.caption.weight(.semibold))
    }

    private var customFieldsSection: some View {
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

    @ViewBuilder
    private var readingNote: some View {
        if awaitsValues && showsReading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading…")
                    .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .padding(.top, 8)
        }
    }

    private func syncRatingAndLove() {
        var shown = tracks
        if hasUnsavedChanges {
            // The held songs can be rated in the list or the player meanwhile.
            shown = SelectionValuesReader.isLong(heldTracks)
                ? [] : heldTracks.compactMap { appState.tracksByID[$0.id] ?? appState.resolvedTrackCache[$0.id] }
            guard shown.count == heldTracks.count else { return }
        }
        // A very long selection is read again as a whole, away from the main thread.
        guard !shown.isEmpty, !SelectionValuesReader.isLong(shown) else { return }
        if !dirtyFields.contains("rating") {
            let ratings = Set(shown.map(\.rating))
            if ratings.count == 1, let only = ratings.first {
                rating = only
                mixedFields.remove("rating")
            } else {
                rating = 0
                mixedFields.insert("rating")
            }
        }
        if !dirtyFields.contains("isLoved") {
            let loveds = Set(shown.map(\.isLoved))
            if loveds.count == 1, let only = loveds.first {
                isLoved = only
                mixedFields.remove("isLoved")
            } else {
                isLoved = false
                mixedFields.insert("isLoved")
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
                        : countText(activeTracks.count, "track")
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
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.accent.opacity(0.08))
    }

    private func submitEditsIfDirty() {
        guard hasUnsavedChanges && !isApplying && !awaitsValues else { return }
        Task { await applyEdits() }
    }

    private func discardEditsAndReload() {
        draftCoordinator.savedSnapshot = nil
        hasPendingSelectionChange = false
        // What was typed must not stay in the fields while the saved values are read.
        load(InspectorDrawerView.inspectedTracks(in: appState), clearsFields: true)
        draftCoordinator.hasUnsavedChanges = false
    }

    private func captureDraftSnapshot() -> InspectorTagsDraftSnapshot {
        InspectorTagsDraftSnapshot(
            heldTracks: activeTracks,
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
        let previousHeld = heldTracks
        heldTracks = s.heldTracks
        if !LongLists.isSame(previousHeld, s.heldTracks) {
            LongLists.letGo(previousHeld)
        }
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
        awaitsValues = false
        if SelectionValuesReader.isLong(s.heldTracks) {
            valuesReader.read(s.heldTracks) {
                longSelectionStats = $0.stats
                longCueFacts = $0.cueFacts
            }
        }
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
        draftCoordinator.currentDraft = {
            awaitsValues || dirtyFields.isEmpty ? nil : captureDraftSnapshot()
        }
    }

    // MARK: - Rating & Play Stats (Monochrome)

    private var ratingAndStatsBar: some View {
        let active = activeTracks
        let singleTrackID = active.count == 1 ? active[0].id : nil
        let stats = SelectionValuesReader.isLong(active)
            ? longSelectionStats
            : statsCache.stats(
                for: TrackCollectionToken(tracks: active, revisionHint: appState.libraryDataRevision),
                of: active
            ) {
                [appState.tracksByID, appState.resolvedTrackCache]
            }

        let isRatingMixed = mixedFields.contains("rating") && !dirtyFields.contains("rating")
        let isLovedMixed = mixedFields.contains("isLoved") && !dirtyFields.contains("isLoved")
        let allSkipped = stats.allSkipped
        let anySkipped = stats.anySkipped
        let isSkippedMixed = anySkipped && !allSkipped

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HalfStarRatingControl(
                    rating: rating,
                    isSkippedInAutomation: allSkipped,
                    starSize: 12,
                    isMixed: isRatingMixed
                ) { newRating in
                    rating = newRating
                    if let singleTrackID {
                        Task { await appState.setTrackRating(trackID: singleTrackID, rating: newRating) }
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
                        if let singleTrackID {
                            Task { await appState.setTrackLoved(trackID: singleTrackID, isLoved: nextLoved) }
                        } else {
                            dirtyFields.insert("isLoved")
                        }
                    } label: {
                        Image(systemName: isLoved ? "heart.fill" : "heart")
                            .font(.caption)
                            .foregroundStyle(isLoved ? palette.accent : palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help(isLoved ? Track.lovedWord : String(localized: "Mark as Loved"))
                    .accessibilityLabel(isLoved ? "Remove Loved status" : "Mark as Loved")
                    .accessibilityValue(isLovedMixed ? String(localized: "Mixed") : Track.lovedWord(isLoved))
                }
            }

            if !active.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    AccentToggle(isOn: Binding(
                        get: { allSkipped },
                        set: { nextSkipped in
                            let ids = active.map(\.id)
                            Task { await appState.setTracksSkippedInAutomation(trackIDs: ids, isSkipped: nextSkipped) }
                        }
                    )) {
                        HStack(spacing: 5) {
                            Text("Skip in Automation")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.ink)
                            if isSkippedMixed {
                                Text("(Mixed)")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    }
                    .accentCheckbox()
                    .controlSize(.small)
                    .accessibilityValue(isSkippedMixed ? "Mixed" : (allSkipped ? "On" : "Off"))

                    Text("Skipped in Shuffle and Auto-DJ. You can still play this track manually.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                Text("\(stats.plays) plays")
                Text("·")
                Text("\(stats.skips) skips")
                if let last = stats.lastPlayed {
                    Text("·")
                    Text(WorkbenchFormatters.relativeDate(last))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .opacity(awaitsValues ? 0 : 1)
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
        let key = InspectorTagsDraftSnapshot.customKey(for: cleanKey, among: customRows.map(\.key))
        if let idx = customRows.firstIndex(where: { $0.key == key }) {
            customRows[idx].value = newCustomValue
        } else {
            customRows.append(CustomRow(key: key, value: newCustomValue))
        }
        removedCustomKeys.remove(key)
        dirtyFields.insert("custom:\(key)")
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
            selectionCount: loadedSelectionCount,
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

    /// Shows the tags of `newTracks`. The values of a very long selection come a moment later; when other songs were
    /// shown before, the fields are empty and locked until then, so nothing can be saved over tags nobody has seen.
    private func load(_ newTracks: [Track], clearsFields: Bool = false) {
        let previousHeld = heldTracks
        let areOtherSongs = !SharedTrackValues.areSameSongs(newTracks, previousHeld)
        heldTracks = newTracks
        if !LongLists.isSame(previousHeld, newTracks) {
            LongLists.letGo(previousHeld)
        }
        if areOtherSongs {
            loadedSelectionCount += 1
            newCustomKey = ""
            newCustomValue = ""
        }
        let isLong = SelectionValuesReader.isLong(newTracks)
        let isLocked = isLong && (areOtherSongs || clearsFields || awaitsValues)
        if isLocked {
            show(SelectionTagValues())
            awaitsValues = true
        }
        valuesReader.read(newTracks) { values in
            // The same songs again, because the library changed: an edit that began meanwhile keeps its fields.
            if isLong, !isLocked, hasUnsavedChanges { return }
            show(values)
            awaitsValues = false
        }
    }

    private func show(_ values: SelectionTagValues) {
        dirtyFields.removeAll()
        addedMultiValues.removeAll()
        removedMultiValues.removeAll()
        replacedMultiFields.removeAll()
        removedCustomKeys.removeAll()
        mixedFields = values.mixed

        func text(_ key: String) -> String { values.texts[key] ?? "" }
        func list(_ key: String) -> [String] { values.lists[key] ?? [] }

        title = text("title")
        album = text("album")
        trackNumber = text("trackNumber")
        trackTotal = text("trackTotal")
        discNumber = text("discNumber")
        discTotal = text("discTotal")
        year = text("year")
        originalYear = text("originalYear")
        releaseDate = text("releaseDate")
        grouping = text("grouping")
        comment = text("comment")
        recordLabel = text("recordLabel")
        catalogNumber = text("catalogNumber")
        bpm = text("bpm")
        musicalKey = text("musicalKey")

        artists = list("artists")
        albumArtists = list("albumArtists")
        genres = list("genres")
        composers = list("composers")
        conductors = list("conductors")
        performers = list("performers")
        moods = list("moods")

        work = text("work")
        movement = text("movement")
        movementNumber = text("movementNumber")
        movementTotal = text("movementTotal")
        orchestra = text("orchestra")

        sortTitle = text("sortTitle")
        sortArtist = text("sortArtist")
        sortAlbum = text("sortAlbum")
        sortAlbumArtist = text("sortAlbumArtist")
        sortComposer = text("sortComposer")

        isCompilation = values.isCompilation
        isGapless = values.isGapless
        rating = values.rating
        isLoved = values.isLoved
        longSelectionStats = values.stats
        longCueFacts = values.cueFacts
        customRows = values.customFields.map { CustomRow(key: $0.key, value: $0.value) }
    }

    // MARK: - Commit Only Dirty Fields (Single Shared Payload Builder)

    private func buildCommitPayload() -> (tracks: [Track], operationName: String)? {
        guard !awaitsValues else { return nil }
        var latestByID = appState.tracksByID
        for track in activeTracks {
            if latestByID[track.id] == nil, let cached = appState.resolvedTrackCache[track.id] {
                latestByID[track.id] = cached
            }
        }
        return captureDraftSnapshot().buildCommitPayload(tracksByID: latestByID)
    }

    @discardableResult
    private func applyEdits(onComplete: (@MainActor (Bool) -> Void)? = nil) async -> TagEditCommitOutcome {
        guard !awaitsValues, !dirtyFields.isEmpty else {
            onComplete?(false)
            return .committed(false)
        }
        let saving = captureDraftSnapshot()
        if let field = saving.fieldWithoutValidNumber {
            // The old number used to come back under the message that everything was saved.
            appState.showToast(
                String(localized: "Save Failed"), detail: String(localized: "Enter a valid number for \(field)."), isError: true
            )
            onComplete?(false)
            return .committed(false)
        }
        isApplying = true
        defer { isApplying = false }
        guard let payload = await appState.commitPayload(of: saving) else {
            appState.showSongIsGone(saving.heldTracks.first)
            onComplete?(false)
            return .committed(false)
        }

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
                let latest: ([Track]) -> [Track] = { songs in
                    songs.map { appState.tracksByID[$0.id] ?? appState.resolvedTrackCache[$0.id] ?? $0 }
                }
                // Writing takes a while. Other songs can be selected by now, and more can have been typed.
                let selected = InspectorDrawerView.inspectedTracks(in: appState)
                if var rest = captureDraftSnapshot().editsMade(since: saving) {
                    rest.heldTracks = latest(rest.heldTracks)
                    restore(from: rest)
                    hasPendingSelectionChange = !SharedTrackValues.areSameSongs(selected, rest.heldTracks)
                    draftCoordinator.savedSnapshot = rest
                    draftCoordinator.hasUnsavedChanges = true
                } else {
                    dirtyFields.removeAll()
                    hasPendingSelectionChange = false
                    load(latest(selected))
                    draftCoordinator.savedSnapshot = nil
                    draftCoordinator.hasUnsavedChanges = false
                }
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
    let selectionCount: Int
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
                    Text("Shared across \(countText(trackCount, "track"))")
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
                            .accessibilityLabel("Remove \(val) from \(midSentence(title))")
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

            if isMixed && !isReplacingAll {
                VStack(alignment: .leading, spacing: 4) {
                    TextField(
                        "Add to all \(trackCount) tracks…",
                        text: $draftInput
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .accessibilityLabel("Add \(midSentence(title)) to all tracks")
                    .onSubmit { addDraft() }

                    HStack(spacing: 4) {
                        Button("Add to all") {
                            addDraft()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(parsedDraftParts.isEmpty)
                        .help("Add without removing unique \(midSentence(title)) on individual tracks")

                        Button("Replace all") {
                            replaceAllFromDraft()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Replace \(midSentence(title)) across all \(trackCount) selected tracks")
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: 4) {
                    TextField(
                        "Add \(midSentence(title))…",
                        text: $draftInput
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .accessibilityLabel("Add \(midSentence(title))")
                    .onSubmit { addDraft() }

                    Button {
                        addDraft()
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(parsedDraftParts.isEmpty)
                    .accessibilityLabel("Add \(midSentence(title))")
                }
            }
        }
        .onChange(of: selectionCount) { _, _ in draftInput = "" }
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
    /// The track on screen now. A running task keeps the view value it started with, so late results
    /// are checked against this instead of `primaryTrack`.
    @State private var artworkTrackID: UUID?
    /// The track `allArtworks` was read from, or nil while its pictures are still loading.
    @State private var loadedArtworkTrackID: UUID?
    @State private var pageIndexByKind: [ArtworkKind: Int] = [:]
    @State private var decodedArtworkImage: NSImage? = nil
    @State private var hasBookletForAlbum: Bool = false
    @State private var resizeMaxDim: Int = 1000
    @State private var isWorking: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var statusText: String?
    @State private var showRemoveConfirmation: Bool = false
    @State private var showExtractOverwriteConfirmation: Bool = false
    @State private var pendingExtractFilename: String = ""
    @FocusState private var isArtworkCanvasFocused: Bool

    private let safeTagWritingHelp = String(localized: "Turn on Safe Tag Writing in Settings ▸ General")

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

    private var extractedFilename: String {
        let stem = selectedKind == .frontCover ? "cover" : selectedKind.rawValue
        let mime = (activeArtwork?.mimeType ?? "image/jpeg").lowercased()
        let ext: String
        if mime.contains("png") {
            ext = "png"
        } else if mime.contains("webp") {
            ext = "webp"
        } else if mime.contains("gif") {
            ext = "gif"
        } else {
            ext = "jpg"
        }
        return "\(stem).\(ext)"
    }

    private var activeArtworkDecodeKey: String {
        guard let art = activeArtwork else {
            return "none|\(selectedKind.rawValue)|\(currentPageOffset)"
        }
        let prefixHex = art.data.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(primaryTrack.id.uuidString)|\(selectedKind.rawValue)|\(currentPageOffset)|\(art.data.count)|\(prefixHex)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if hasBookletForAlbum {
                    HStack {
                        Spacer()
                        Button {
                            appState.openBooklet(for: primaryTrack)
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

                    if let img = decodedArtworkImage {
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
                .quietFocusable()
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
                .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Click to focus, drop an image file, or press ⌘V to paste artwork"))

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
                        .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Embed or replace artwork image"))

                        Button("Paste") {
                            Task { await pasteArtworkFromClipboard() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWorking || isLibraryOnly)
                        .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Paste image from Clipboard (⌘V)"))

                        if selectedKind == .booklet && !matchingArtworkIndices.isEmpty {
                            Button("+ Page…") {
                                Task { await embedFromFile(appendAsNewPage: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isWorking || isLibraryOnly)
                            .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Add a new booklet page"))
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

                    Button("Extract to Folder (\(extractedFilename))") {
                        requestExtractToFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(isWorking || activeArtwork == nil || isLibraryOnly)
                    .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Extract artwork to track folder"))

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
                        .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Resize embedded artwork"))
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
                    .help(isLibraryOnly ? safeTagWritingHelp : String(localized: "Remove embedded artwork"))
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
                    ? "This will remove \(midSentence(selectedKind.displayName)) from \(tracks.count) selected tracks."
                    : "This will remove \(midSentence(selectedKind.displayName)) from \"\(primaryTrack.displayTitle)\"."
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
        .onChange(of: primaryTrack.id) { _, _ in
            pageIndexByKind.removeAll()
            allArtworks = []
            loadedArtworkTrackID = nil
            decodedArtworkImage = nil
            statusText = nil // it spoke of the song before
        }
        .task(id: "\(primaryTrack.id.uuidString)|\(primaryTrack.artworkHash ?? "")|\(appState.artworkCacheRevision)") {
            artworkTrackID = primaryTrack.id
            await loadArtworks(for: primaryTrack)
        }
        .task(id: activeArtworkDecodeKey) {
            guard let data = activeArtwork?.data else {
                decodedArtworkImage = nil
                return
            }
            let image = await Task.detached(priority: .userInitiated) {
                CoverDataImage.image(data, maxPixels: 1_600)
            }.value
            guard !Task.isCancelled else { return }
            decodedArtworkImage = image
        }
        .task(id: primaryTrack.filePath) {
            let path = primaryTrack.filePath
            guard !path.isEmpty else {
                hasBookletForAlbum = false
                return
            }
            let exists = await Task.detached(priority: .utility) {
                let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
                return await FileReading.run { DigitalBookletItemLoader.hasBookletContent(in: dir) }
            }.value
            guard !Task.isCancelled else { return }
            hasBookletForAlbum = exists
        }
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

    private func loadArtworks(for targetTrack: Track) async {
        let targetID = targetTrack.id
        let targetHash = targetTrack.artworkHash
        let path = targetTrack.filePath
        let isOffline = targetTrack.isOffline
        var extracted: [EmbeddedArtwork] = []

        if !isOffline {
            extracted = await Task.detached(priority: .userInitiated) {
                let url = URL(fileURLWithPath: path)
                let raw = await FileReading.run { (try? MetadataIO.extractArtworks(from: url)) ?? [] }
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

        guard !Task.isCancelled, artworkTrackID == targetID else { return }

        if let hash = targetHash, !hash.isEmpty,
           let cached = try? await appState.database.fetchArtwork(hash: hash) {
            guard !Task.isCancelled, artworkTrackID == targetID else { return }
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

        guard !Task.isCancelled, artworkTrackID == targetID else { return }
        allArtworks = extracted
        loadedArtworkTrackID = targetID
    }

    private func embedFromFile(appendAsNewPage: Bool) async {
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Choose \(selectedKind.displayName) Image"),
            allowedContentTypes: [.jpeg, .png, .webP]
        ) else { return }

        isWorking = true
        statusText = nil
        defer { isWorking = false }

        do {
            let data = try Data(contentsOf: url)
            await embedImageData(data, appendAsNewPage: appendAsNewPage)
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not read image file."))
        }
    }

    private func embedImageData(_ data: Data, appendAsNewPage: Bool, kind: ArtworkKind? = nil) async {
        guard let info = ArtworkManager.inspectImage(data) else {
            statusText = String(localized: "Unable to decode image.")
            return
        }
        let kind = kind ?? selectedKind
        let newArt = EmbeddedArtwork(
            kind: kind,
            mimeType: info.mimeType,
            width: info.width,
            height: info.height,
            data: data
        )
        let page = appendAsNewPage ? nil : replacementPage(for: kind)
        await commitArtworkEdit(
            page.map { EmbeddedArtworkEdit.replace(newArt, page: $0) } ?? .add(newArt),
            operationName: appendAsNewPage ? String(localized: "Add \(kind.displayName) Page") : String(localized: "Embed \(kind.displayName)"),
            showingPage: appendAsNewPage ? pictureCount(of: kind) : nil
        )
    }

    private func pictureCount(of kind: ArtworkKind) -> Int {
        allArtworks.filter { $0.kind == kind }.count
    }

    /// The page on screen, which a new picture replaces. Nil until this track's pictures have been
    /// read: no page was on screen then, so a new picture is added next to what the file holds.
    private func replacementPage(for kind: ArtworkKind) -> Int? {
        guard loadedArtworkTrackID == primaryTrack.id else { return kind == .frontCover ? 0 : nil }
        return max(0, min(pageIndexByKind[kind] ?? 0, pictureCount(of: kind) - 1))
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
        statusText = String(localized: "Clipboard does not contain an image.")
    }

    private func handleArtworkDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        let kind = selectedKind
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
                    await self.embedImageData(raw, appendAsNewPage: false, kind: kind)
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
                    await self.embedImageData(normalized, appendAsNewPage: false, kind: kind)
                }
            }
            return true
        }
        return false
    }

    private func fetchFromCoverArtArchive() async {
        // The tab and page can change while the download runs; keep what was on screen at the click.
        let kind = selectedKind
        let page = replacementPage(for: kind)
        isWorking = true
        statusText = String(localized: "Querying Cover Art Archive…")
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
                statusText = String(localized: "No matching MusicBrainz release found.")
                return
            }

            let manifest = try await appState.coverArtClient.fetchManifest(releaseMBID: mbid)
            let chosenItem: CoverArtItem?
            switch kind {
            case .frontCover:
                chosenItem = manifest.images(of: .frontCover).first ?? manifest.frontCover ?? manifest.images.first
            case .backCover:
                chosenItem = manifest.images(of: .backCover).first ?? manifest.backCover
            default:
                chosenItem = manifest.images(of: kind).first
            }

            guard let item = chosenItem else {
                statusText = String(localized: "Cover Art Archive has no \(midSentence(kind.displayName)) image for release \(mbid).")
                return
            }

            var downloaded = try await appState.coverArtClient.downloadImage(from: item, preferredSize: .thumbnail1200)
            downloaded.kind = kind
            await commitArtworkEdit(
                page.map { EmbeddedArtworkEdit.replace(downloaded, page: $0) } ?? .add(downloaded),
                operationName: String(localized: "Fetch Cover Art Archive (\(kind.displayName))")
            )
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not fetch artwork from Cover Art Archive."))
        }
    }

    private func requestExtractToFolder() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")
            statusText = msg
            appState.showToast(String(localized: "Library Only Mode"), detail: msg, isError: true)
            return
        }
        let audioURL = URL(fileURLWithPath: primaryTrack.filePath)
        let dir = audioURL.deletingLastPathComponent()
        let targetURL = dir.appendingPathComponent(extractedFilename)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            pendingExtractFilename = targetURL.lastPathComponent
            showExtractOverwriteConfirmation = true
        } else {
            extractToFolder()
        }
    }

    private func extractToFolder() {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")
            statusText = msg
            appState.showToast(String(localized: "Library Only Mode"), detail: msg, isError: true)
            return
        }
        // The picture on screen: another page of the booklet or a cover that only the library has is not the first one in the file.
        guard let shown = activeArtwork else { return }
        let audioURL = URL(fileURLWithPath: primaryTrack.filePath)
        let stem = selectedKind == .frontCover ? "cover" : selectedKind.rawValue
        do {
            let extracted = try ArtworkManager.saveArtworkToFolder(
                shown,
                beside: audioURL,
                filenameStem: stem,
                policy: appState.preferences.tagWritePolicy
            )
            statusText = String(localized: "Extracted \(extracted.lastPathComponent).")
            appState.showToast(String(localized: "Artwork Extracted"), detail: extracted.lastPathComponent, file: extracted)
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not extract artwork to folder."))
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
                statusText = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")
                return
            }
            let targetTracks = tracks
            let maxDim = resizeMaxDim
            let policy = appState.preferences.tagWritePolicy
            let writer = appState.safeTagWriter

            guard appState.beginWriteOperation() else {
                statusText = String(localized: "Cannot resize embedded artwork while switching libraries.")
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

                let modifiedTracks = try await appState.saveResizedCovers(result.updatedTracks, as: result.transaction)
                if modifiedTracks.isEmpty {
                    statusText = String(localized: "All selected artworks are already within \(maxDim) px.")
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

                guard appState.activeLibraryGeneration == startLibraryGen else { return }
                appState.tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? appState.tagTransactions
                await appState.reloadTracksFromDatabase()
                // Use the resized track's new hash; the old one would bring back the pre-resize cover.
                await loadArtworks(for: modifiedTracks.first { $0.id == primaryTrack.id } ?? primaryTrack)
                let resized = countText(modifiedTracks.count, "track")
                statusText = String(localized: "Resized artwork on \(resized) to ≤\(maxDim) px.")
                appState.showToast(String(localized: "Bulk Resize Complete"), detail: String(localized: "Resized \(resized)"))
            } catch {
                statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not resize embedded artwork."))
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
            await commitArtworkEdit(
                .replace(resized, page: currentPageOffset),
                operationName: String(localized: "Resize \(selectedKind.displayName) to \(String(resizeMaxDim))px")
            )
        } catch {
            statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not resize embedded artwork."))
        }
    }

    private func removeCurrentArtwork() async {
        isWorking = true
        statusText = nil
        defer { isWorking = false }

        await commitArtworkEdit(
            .remove(selectedKind, page: activeArtwork == nil ? nil : currentPageOffset),
            operationName: String(localized: "Remove \(selectedKind.displayName)")
        )
    }

    /// Makes one change to the pictures of every selected track. The commit applies it to each file's
    /// own pictures, so tracks from other albums keep theirs.
    private func commitArtworkEdit(
        _ edit: EmbeddedArtworkEdit,
        operationName: String,
        showingPage: Int? = nil
    ) async {
        let kind = edit.kind
        let info = edit.picture.flatMap { ArtworkManager.inspectImage($0.data) }

        if kind == .frontCover, let art = edit.picture, let info {
            try? await appState.database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: art.data
            )
            appState.artworkCache.store(hash: info.sha256, data: art.data)
        }

        // Files that get written take these details from their own pictures during the commit.
        // Setting them here covers tracks whose edit stays in the library.
        let remains = edit.picture != nil || pictureCount(of: kind) > 1
        let updatedTracks = tracks.map { original in
            var t = original
            switch kind {
            case .frontCover:
                if let info {
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                    t.hasFrontCover = true
                } else if !remains {
                    t.artworkHash = nil
                    t.artworkWidth = 0
                    t.artworkHeight = 0
                    t.hasFrontCover = false
                }
            case .backCover:
                t.hasBackCover = remains
            case .booklet:
                t.hasBooklet = remains
            default:
                break
            }
            return t
        }

        _ = await appState.requestTagEditCommit(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworkEdits: Dictionary(updatedTracks.map { ($0.id, edit) }, uniquingKeysWith: { first, _ in first })
        ) { ok in
            // The selection may have moved on while the files were written.
            guard ok, artworkTrackID == primaryTrack.id else { return }
            if let art = edit.picture {
                statusText = String(localized: "Updated \(kind.displayName) (\(art.width)×\(art.height) px).")
            } else {
                statusText = String(localized: "Removed \(kind.displayName).")
            }
            Task {
                await loadArtworks(for: appState.tracksByID[primaryTrack.id] ?? primaryTrack)
                if let showingPage, artworkTrackID == primaryTrack.id {
                    pageIndexByKind[kind] = showingPage
                }
            }
        }
    }
}

private extension ArtworkKind {
    var shortTabLabel: String {
        switch self {
        case .frontCover: return String(localized: "Front")
        case .backCover: return String(localized: "cover.back", defaultValue: "Back")
        case .booklet: return String(localized: "Booklet")
        case .media: return String(localized: "Media")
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
    /// Set while this song has unsaved edits, so the tab stays on it when playback or selection moves on.
    var heldTrack: Binding<Track?> = .constant(nil)

    private enum LyricsMode: String, CaseIterable, Identifiable {
        case view = "View"
        case edit = "Edit"

        var id: String { rawValue }
    }

    @State private var mode: LyricsMode = .view
    @State private var editSyncedTab: Bool = true
    @State private var session = LyricsEditorSession()
    @State private var lookupTask: Task<Void, Never>?
    // Cached parsed LRC lines updated ONLY on load or text change, never regex-parsed in body.
    @State private var parsedLines: [SyncedLyricLine] = []
    @State private var isFetching: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusText: String?
    @State private var showSidecarOverwriteConfirmation: Bool = false
    /// The song and text a sidecar overwrite was asked for, so confirming later still saves those.
    @State private var pendingSidecar: (track: Track, lyrics: LyricsData, filename: String)?
    @State private var showEraseLyricsConfirmation: Bool = false
    @State private var pendingEraseTrack: Track?
    @State private var syncStudioTarget: LyricsSyncStudioTarget?

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private var hasEditedLyricsContent: Bool {
        session.hasContent
    }

    private var hasUnsavedEdits: Bool {
        heldTrack.wrappedValue != nil && syncStudioTarget == nil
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
                        options: LyricsMode.allCases.map { ($0, NSLocalizedString($0.rawValue, comment: "")) },
                        selection: $mode
                    )
                    .accessibilityLabel("Lyrics Mode")

                    Button {
                        lookupTask = Task { await fetchFromLRCLIB() }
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
                        openSyncStudio()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open Interactive .lrc Tap-to-Sync Studio")
                }

                HStack {
                    Toggle("Follow selection", isOn: $followSelection)
                        .accentCheckbox()
                        .controlSize(.small)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    // Always laid out so the row never changes size.
                    Button("Discard Edits") {
                        discardEdits()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(palette.accentText)
                    .opacity(hasUnsavedEdits ? 1 : 0)
                    .disabled(!hasUnsavedEdits)
                    .accessibilityHidden(!hasUnsavedEdits)
                    .help("Go back to the saved lyrics")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            }

            if let statusText {
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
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
                } else if let plain = session.lyrics.plainText {
                    ScrollView {
                        Text(plain)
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

            if !liveOnly {
                Divider()

                HStack(spacing: 6) {
                    Button("Save .lrc") {
                        requestSaveSidecarFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(isLibraryOnly || !hasEditedLyricsContent || !Self.canHaveOwnFile(track))
                    .help(
                        isLibraryOnly ? "Turn on Safe Tag Writing in Settings ▸ General"
                            : Self.canHaveOwnFile(track) ? "Save sidecar lyrics file next to the audio file" : "CUE tracks save to Library only"
                    )

                    Button {
                        guard session.isReady else { return }
                        if !hasEditedLyricsContent && trackHadExistingLyrics {
                            pendingEraseTrack = track
                            showEraseLyricsConfirmation = true
                        } else {
                            let target = track
                            let lyrics = session.lyrics
                            Task { await embedLyrics(lyrics, into: target) }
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
        }
        .confirmationDialog(
            "Overwrite existing \(pendingSidecar?.filename ?? "lyrics file")?",
            isPresented: $showSidecarOverwriteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Overwrite", role: .destructive) {
                if let pendingSidecar {
                    saveSidecarFile(pendingSidecar.lyrics, for: pendingSidecar.track)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A sidecar file named \"\(pendingSidecar?.filename ?? "")\" already exists next to \"\(pendingSidecar?.track.displayTitle ?? "")\".")
        }
        .confirmationDialog(
            "Erase embedded lyrics?",
            isPresented: $showEraseLyricsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Erase Lyrics", role: .destructive) {
                if let target = pendingEraseTrack {
                    Task { await embedLyrics(LyricsData(), into: target) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both lyrics editors are blank. Continuing will remove the saved lyrics from \"\((pendingEraseTrack ?? track).displayTitle)\".")
        }
        .onChange(of: track.id, initial: true) { _, newID in
            session.show(newID)
            lookupTask?.cancel()
            lookupTask = nil
            isFetching = false
            statusText = nil
        }
        .task(id: track.id) {
            await loadLyricsForTrack()
            guard !Task.isCancelled else { return }
            openSyncStudioIfRequested()
        }
        .onChange(of: appState.openLyricsSyncStudioNonce) { _, _ in
            openSyncStudioIfRequested()
        }
        .onChange(of: appState.libraryDataRevision) { _, _ in
            Task { await reloadChangedLyrics() }
        }
        .onChange(of: session.syncedLRC) { _, newValue in
            parsedLines = LyricsManager.parseLRC(newValue).lines
        }
        .sheet(item: $syncStudioTarget, onDismiss: releaseHoldIfNothingUnsaved) { target in
            LyricsSyncStudioSheet(
                track: target.track,
                initialText: target.initialText
            ) { renderedLRC in
                guard session.isReady, session.trackID == target.track.id else { return }
                session.syncedLRC = renderedLRC
                keepDraftOrMarkSaved()
                statusText = appState.preferences.tagWritePolicy == .canWriteTags
                    ? String(localized: "Saved synced .lrc sidecar") : String(localized: "Saved Synced Lyrics")
                Task {
                    let saved = await appState.loadLyrics(for: target.track)
                    if session.applyPlainText(savedByStudio: saved, for: target.track.id) { keepDraftOrMarkSaved() }
                }
            }
            .environmentObject(appState)
            .skThemedPresentation(appState: appState)
        }
    }

    private var lyricsEditorView: some View {
        VStack(alignment: .leading, spacing: 6) {
            StudioSegmentedControl(
                options: [(true, String(localized: "Synced LRC")), (false, String(localized: "Plain Text"))],
                selection: $editSyncedTab
            )
            .accessibilityLabel("Lyrics Format")
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if editSyncedTab {
                ViewThatFits(in: .horizontal) {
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
                            session.plainText = LyricsManager.stripTimestamps(from: session.syncedLRC)
                            keepDraft()
                            editSyncedTab = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text("Shift:")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                            Spacer()
                            Button("→ Plain") {
                                session.plainText = LyricsManager.stripTimestamps(from: session.syncedLRC)
                            keepDraft()
                                editSyncedTab = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        HStack(spacing: 4) {
                            shiftButton("-0.5s", delta: -0.5)
                            shiftButton("-0.1s", delta: -0.1)
                            shiftButton("+0.1s", delta: 0.1)
                            shiftButton("+0.5s", delta: 0.5)
                        }
                    }
                }
                .padding(.horizontal, 12)

                TextEditor(text: editing($session.syncedLRC))
                    .font(.system(.caption, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                    .padding(4)
                    .accessibilityLabel("Synced LRC lyrics editor")
                    .disabled(!session.isReady)
            } else {
                TextEditor(text: editing($session.plainText))
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                    .padding(4)
                    .accessibilityLabel("Plain text lyrics editor")
                    .disabled(!session.isReady)
            }
        }
    }

    private func shiftButton(_ label: String, delta: Double) -> some View {
        Button(label) {
            session.syncedLRC = LyricsManager.shiftLRC(session.syncedLRC, offsetSeconds: delta)
            keepDraft()
            statusText = String(localized: "Shifted by \(label).")
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(!session.isReady || session.syncedLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: Unsaved edits

    /// Text binding for the editors. Only typing goes through it, so loaded text never counts as an edit.
    private func editing(_ text: Binding<String>) -> Binding<String> {
        Binding(
            get: { text.wrappedValue },
            set: { newValue in
                guard newValue != text.wrappedValue else { return }
                text.wrappedValue = newValue
                keepDraft()
            }
        )
    }

    /// Holds this song and keeps its text until the lyrics are saved or discarded.
    private func keepDraft() {
        guard !liveOnly, session.isReady else { return }
        let target = heldTrack.wrappedValue ?? track
        if heldTrack.wrappedValue == nil {
            heldTrack.wrappedValue = target
        }
        appState.inspectorLyricsDraft = InspectorLyricsDraft(
            track: target,
            syncedLRC: session.syncedLRC,
            plainText: session.plainText,
            libraryGeneration: appState.activeLibraryGeneration
        )
    }

    /// After the Sync Studio saved: text typed before that is still not saved.
    private func keepDraftOrMarkSaved() {
        if appState.inspectorLyricsDraft != nil { keepDraft() } else { session.markSaved() }
    }

    private func clearDraft(for trackID: UUID) {
        guard !liveOnly, appState.inspectorLyricsDraft?.track.id == trackID else { return }
        appState.inspectorLyricsDraft = nil
        heldTrack.wrappedValue = nil
    }

    private func discardEdits() {
        appState.inspectorLyricsDraft = nil
        heldTrack.wrappedValue = nil
        session.invalidateText()
        Task { await loadLyricsForTrack() }
    }

    /// Opens the studio once per request, after the song's lyrics have loaded.
    private func openSyncStudioIfRequested() {
        guard session.isReady,
              appState.handledLyricsSyncStudioNonce != appState.openLyricsSyncStudioNonce else { return }
        appState.handledLyricsSyncStudioNonce = appState.openLyricsSyncStudioNonce
        openSyncStudio()
    }

    private func openSyncStudio() {
        guard session.isReady, syncStudioTarget == nil else { return }
        if !liveOnly, heldTrack.wrappedValue == nil {
            // Keeps this tab, and with it the sheet, in place when the song ends.
            heldTrack.wrappedValue = track
        }
        syncStudioTarget = LyricsSyncStudioTarget(
            track: track,
            initialText: session.syncedLRC.isEmpty ? session.plainText : session.syncedLRC
        )
    }

    private func releaseHoldIfNothingUnsaved() {
        guard !liveOnly, appState.inspectorLyricsDraft == nil else { return }
        heldTrack.wrappedValue = nil
    }

    private func loadLyricsForTrack() async {
        let targetID = track.id
        if !liveOnly,
           let draft = appState.inspectorLyricsDraft,
           draft.track.id == targetID,
           draft.libraryGeneration == appState.activeLibraryGeneration {
            if session.textTrackID != targetID {
                session.restore(draft)
                mode = .edit
            }
            return
        }
        let loaded = await appState.loadLyrics(for: track)
        guard !Task.isCancelled, session.applyLoaded(loaded, for: targetID) else { return }
        parsedLines = LyricsManager.parseLRC(session.syncedLRC).lines
    }

    /// Undo, a sync or another window changed the library: the old words must not stay here and be saved over the new ones.
    private func reloadChangedLyrics() async {
        guard let targetID = session.trackID, targetID == track.id, session.isReady, !isSaving, syncStudioTarget == nil else { return }
        let revision = appState.libraryDataRevision
        let loaded = await appState.loadLyrics(for: track)
        guard revision == appState.libraryDataRevision, !isSaving, syncStudioTarget == nil else { return }
        session.applyChangeInLibrary(loaded, for: targetID)
    }

    private func fetchFromLRCLIB() async {
        let targetID = track.id
        guard session.isReady, session.trackID == targetID else { return }
        isFetching = true
        statusText = String(localized: "Searching LRCLIB…")

        do {
            let result = try await appState.lyricsLookupClient.fetchLyrics(for: track)
            guard !Task.isCancelled, session.trackID == targetID else { return }
            if let result {
                let hadSynced = !session.syncedLRC.isEmpty
                session.applyLookup(result, for: targetID)
                if heldTrack.wrappedValue != nil {
                    keepDraft()
                }
                if result.syncedLRC != nil {
                    statusText = String(localized: "Fetched synced LRC.")
                } else {
                    statusText = hadSynced ? String(localized: "Fetched plain lyrics. Kept your synced lyrics.") : String(localized: "Fetched plain lyrics.")
                }
            } else {
                statusText = String(localized: "No lyrics found on LRCLIB.")
            }
        } catch {
            guard !Task.isCancelled, session.trackID == targetID else { return }
            statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not fetch lyrics from LRCLIB."))
        }
        isFetching = false
    }

    /// The songs of a CUE album share one file, so words beside it would show with every other song too. "Embed in Tag" keeps
    /// them in the library.
    static func canHaveOwnFile(_ track: Track) -> Bool { track.cueSheetPath == nil && track.cueTrackNumber == nil }

    private func requestSaveSidecarFile() {
        guard session.isReady, Self.canHaveOwnFile(track) else { return }
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")
            statusText = msg
            appState.showToast(String(localized: "Library Only Mode"), detail: msg, isError: true)
            return
        }
        let lyrics = session.lyrics
        let ext = lyrics.syncedLRC != nil ? "lrc" : "txt"
        let targetURL = URL(fileURLWithPath: track.filePath).deletingPathExtension().appendingPathExtension(ext)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            pendingSidecar = (track, lyrics, targetURL.lastPathComponent)
            showSidecarOverwriteConfirmation = true
        } else {
            saveSidecarFile(lyrics, for: track)
        }
    }

    private func saveSidecarFile(_ lyrics: LyricsData, for target: Track) {
        guard appState.preferences.tagWritePolicy == .canWriteTags else {
            let msg = String(localized: "Turn on Safe Tag Writing in Settings ▸ General.")
            statusText = msg
            appState.showToast(String(localized: "Library Only Mode"), detail: msg, isError: true)
            return
        }
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let (writtenURL, isInLibrary) = try await appState.saveSidecarAndLibraryLyrics(
                    lyrics, for: target, replacingPlainText: true
                )
                guard isInLibrary else {
                    // Without the draft the corrected text would be gone: the page shows what the library has.
                    if session.trackID == target.id { statusText = String(localized: "Save Failed") }
                    return
                }
                if session.trackID == target.id {
                    statusText = String(localized: "Saved \(writtenURL.lastPathComponent).")
                }
                appState.showToast(String(localized: "Lyrics Sidecar Saved"), detail: writtenURL.lastPathComponent, file: writtenURL)
                if session.trackID != target.id || session.lyrics == lyrics {
                    if session.trackID == target.id { session.markSaved() }
                    clearDraft(for: target.id)
                }
            } catch {
                if session.trackID == target.id {
                    statusText = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save lyrics sidecar file."))
                }
            }
        }
    }

    private func embedLyrics(_ lyrics: LyricsData, into target: Track) async {
        isSaving = true
        statusText = nil
        defer { isSaving = false }

        // A held song can have been played or rated since editing began, so start from its latest copy.
        // It can also have been removed from the library. Saving it would bring it back, without its playlists.
        guard let row = await appState.rowToEdit(target) else {
            appState.showSongIsGone(target)
            return
        }
        var updated = row
        let cleanSynced = lyrics.syncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanPlain = lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        updated.lyricsSyncedLRC = cleanSynced.isEmpty ? nil : cleanSynced
        updated.lyricsPlain = cleanPlain.isEmpty ? (cleanSynced.isEmpty ? nil : LyricsManager.stripTimestamps(from: cleanSynced)) : cleanPlain
        updated.hasLyricsFlag = (updated.lyricsPlain != nil || updated.lyricsSyncedLRC != nil)
        let saved = updated

        _ = await appState.requestTagEditCommit(
            updatedTracks: [saved],
            operationName: String(localized: "Embed Lyrics (\(target.displayTitle))")
        ) { ok in
            guard ok else { return }
            Task {
                try? await appState.database.updateLyrics(
                    trackID: saved.id,
                    plain: saved.lyricsPlain,
                    syncedLRC: saved.lyricsSyncedLRC
                )
            }
            if session.trackID == saved.id {
                statusText = String(localized: "Embedded lyrics.")
            }
            // Keep holding if more was typed while the save ran.
            if session.trackID != saved.id || session.lyrics == lyrics {
                if session.trackID == saved.id { session.markSaved() }
                clearDraft(for: saved.id)
            }
        }
    }
}

/// Compact live in-panel Lyrics sync offset nudge bar (−100 ms, +100 ms, Reset).
internal struct LyricsSyncOffsetNudgeBar: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private var offsetMs: Int {
        Int(clamped: (appState.lyricsSyncOffsetSeconds * 1000.0).rounded())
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
            .accessibilityLabel("Shift synced lyrics later by 100 milliseconds")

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
            .accessibilityLabel("Shift synced lyrics earlier by 100 milliseconds")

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
        .padding(.horizontal, 12)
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
                                    .fixedSize()
                                    .frame(minWidth: 34, alignment: .trailing)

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

struct InspectorDetailsAndQualityTab: View {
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
                    WorkbenchCard(title: String(localized: "Bookmarks")) {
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
                return shownNumber("%.1f kHz", cut / 1000.0)
            }
            return String(localized: "Not scanned")
        }()
        let isPlayingThisTrack = (appState.currentTrack?.id == track.id && appState.playbackStatus == .playing)
        let signalPathText: String = {
            if isPlayingThisTrack {
                switch appState.signalPath.badge {
                case .bitPerfect:
                    return appState.signalPath.isDoPActive ? String(localized: "Bit-perfect (DoP)") : String(localized: "Bit-perfect")
                case .lossless:
                    return String(localized: "Lossless")
                case .enhanced:
                    return String(localized: "Processed")
                case .resampled:
                    return String(localized: "Resampled")
                case .lossy:
                    return String(localized: "Lossy")
                case .unconfirmed:
                    return String(localized: "Not confirmed")
                }
            }
            return track.isLosslessSource ? String(localized: "Lossless source") : String(localized: "Lossy source")
        }()

        return WorkbenchCard(title: String(localized: "Quality")) {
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
                    techRow(String(localized: "Detected Cutoff"), cutoffText)
                    techRow(String(localized: "Dynamic Range"), dynamicRangeSummary(for: track))
                    techRow(String(localized: "Signal Path"), signalPathText)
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
        WorkbenchCard(title: String(localized: "Technical Info")) {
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
                    techRow(String(localized: "Codec"), track.codecName.isEmpty ? track.format.displayName : track.codecName)
                    techRow(String(localized: "Sample Rate"), String(localized: "\(track.sampleRate) Hz"))
                    techRow(String(localized: "Bit Depth"), track.isLossless ? String(localized: "\(track.bitDepth)-bit") : String(localized: "Lossy"))
                    techRow(String(localized: "Channels"), String(localized: "\(track.channels) ch"))
                    techRow(String(localized: "Bitrate"), track.bitrateKbps > 0 ? String(localized: "\(track.bitrateKbps) kbps") : String(localized: "Unknown"))
                    techRow(String(localized: "Duration"), WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                    techRow(String(localized: "Size"), WorkbenchFormatters.byteCount(track.fileSize))
                    techRow(String(localized: "Tags"), track.tagTypes.isEmpty ? String(localized: "None") : track.tagTypes.map(\.rawValue).joined(separator: ", "))
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    techRow(
                        String(localized: "Track Gain"),
                        Self.gainText(track.replayGainTrackDb, peak: track.replayGainTrackPeak)
                    )
                    techRow(
                        String(localized: "Album Gain"),
                        Self.gainText(track.replayGainAlbumDb, peak: track.replayGainAlbumPeak)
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
                    Text(track.fileHash ?? String(localized: "Not computed"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }

                if track.musicBrainzRecordingID != nil || track.musicBrainzReleaseID != nil || track.musicBrainzArtistID != nil || track.discogsReleaseID != nil {
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                        if let rec = track.musicBrainzRecordingID { techRow(String(localized: "MB Rec"), rec) }
                        if let rel = track.musicBrainzReleaseID { techRow(String(localized: "MB Rel"), rel) }
                        if let art = track.musicBrainzArtistID { techRow(String(localized: "MB Artist"), art) }
                        if let dg = track.discogsReleaseID { techRow(String(localized: "Discogs"), dg) }
                    }
                }

                Divider()

                InspectorRawTagsDisclosureView(track: track)
            }
        }
    }

    /// Many files hold a gain without a peak. "pk 0.0000" would say that the song is silent.
    static func gainText(_ gain: Double?, peak: Double?) -> String {
        guard let gain else { return String(localized: "Not scanned") }
        guard let peak else { return shownNumber("%+.2f dB", gain) }
        return shownNumber("%+.2f dB (pk %.4f)", gain, peak)
    }

    private func dynamicRangeSummary(for track: Track) -> String {
        if let dr = track.dynamicRangeDR {
            if let plr = track.peakToLoudnessRatio {
                return shownNumber("DR%d (PLR %.1f dB)", dr, plr)
            }
            return String(localized: "DR\(dr)")
        }
        if let plr = track.peakToLoudnessRatio {
            return shownNumber("PLR %.1f dB", plr)
        }
        return String(localized: "Not scanned")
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
            // Hashing a big file takes a while, so only the hash is written to the row as it is now.
            guard var current = try? await appState.database.fetchTracks(ids: [track.id]).first else { return }
            current.fileHash = hash
            try? await appState.database.updateContentIdentifiers(of: [current])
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
    @State private var identityCache: (revision: Int, entries: [String: AlbumIdentity]) = (-1, [:])
    @FocusState private var focusedField: NoteField?

    private struct AlbumIdentity: Sendable {
        let key: String
        let title: String
        let artist: String
    }

    private var targetSignature: String {
        "\(track.id.uuidString)|\(track.album)|\(track.albumArtistDisplay)|\(track.isCompilation)|\(appState.allTracks.count)"
    }

    private var fallbackAlbumTitle: String {
        let base = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
        return base.isEmpty ? String(localized: "Unknown Album") : base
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
                    Text("\(GroupedNames.shown(displayAlbumTitle)) · \(GroupedNames.shown(displayAlbumArtist))")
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
                        Text(failedToSave ? String(localized: "Save failed. Draft kept here.") : (hasUnsavedChanges ? String(localized: "Unsaved changes") : (statusHint ?? String(localized: "Stored on this Mac"))))
                            .font(.caption)
                            .foregroundStyle(failedToSave ? palette.criticalTextColor : palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer()

                        if hasAnyContent {
                            Button("Delete Note…", role: .destructive) { confirmClear = true }
                                .controlSize(.small)
                                .disabled(isSavingNote)
                                .confirmationDialog("Delete the note for “\(GroupedNames.shown(displayAlbumTitle))”?", isPresented: $confirmClear) {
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

    private func resolveCanonicalAlbumIdentity() async -> AlbumIdentity {
        let currentTrack = track
        let baseTitle = AlbumGrouper.stripDiscSuffix(from: currentTrack.album).baseTitle
        let fallbackTitle = baseTitle.isEmpty ? String(localized: "Unknown Album") : baseTitle
        let fallbackArtist = AlbumGrouper.resolvedAlbumArtist(for: currentTrack)
        let fallbackKey = LocalAlbumNotesStore.albumKey(for: currentTrack)

        let fallback = AlbumIdentity(key: fallbackKey, title: fallbackTitle, artist: fallbackArtist)

        guard !baseTitle.isEmpty else { return fallback }

        // Every track of an album shares one answer until the library changes.
        let revision = appState.libraryDataRevision
        let cacheKey = "\(fallbackKey)|\(currentTrack.albumArtists.isEmpty)|\(appState.allTracks.count)"
        if identityCache.revision == revision, let cached = identityCache.entries[cacheKey] { return cached }

        let targetAlbumToken = AlbumGrouper.normalizeGroupingToken(fallbackTitle)
        var allTracksSnapshot = appState.allTracks
        if allTracksSnapshot.isEmpty {
            // A large library is not in memory. Its answer has to be the same, or the note is not found again later.
            allTracksSnapshot = await appState.songsOfAlbums(named: baseTitle)
        }
        guard !allTracksSnapshot.isEmpty, !Task.isCancelled else { return fallback }
        let scan = Task.detached(priority: .userInitiated) { () -> AlbumIdentity in
            // Album names repeat for every track, so each distinct one is normalised once.
            var matchesTarget: [String: Bool] = [:]
            var siblings: [Track] = []
            for candidate in allTracksSnapshot {
                if Task.isCancelled { return fallback }
                let matches: Bool
                if let known = matchesTarget[candidate.album] {
                    matches = known
                } else {
                    let candBase = AlbumGrouper.stripDiscSuffix(from: candidate.album).baseTitle
                    matches = AlbumGrouper.normalizeGroupingToken(candBase) == targetAlbumToken
                    matchesTarget[candidate.album] = matches
                }
                if matches { siblings.append(candidate) }
            }
            if !siblings.isEmpty,
               let grouped = AlbumGrouper.group(tracks: siblings).first(where: { $0.trackIDs.contains(currentTrack.id) }) {
                return AlbumIdentity(
                    key: LocalAlbumNotesStore.albumKey(for: grouped),
                    title: grouped.title,
                    artist: grouped.albumArtist
                )
            }
            return fallback
        }
        let identity = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        guard !Task.isCancelled else { return identity }
        if identityCache.revision != revision || identityCache.entries.count >= 512 { identityCache = (revision, [:]) }
        identityCache.entries[cacheKey] = identity
        return identity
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
            let previousDate = await capturedNotesStore.note(forKey: key)?.updatedAt
            let updated = try await capturedNotesStore.save(
                albumKey: key, albumTitle: draft.albumTitle, albumArtist: draft.albumArtist,
                note: draft.note, acquiredNote: draft.acquiredNote,
                updatedAt: (try? await capturedDB.editTime(
                    afterDeletionOf: key, entityKind: SidecarMergeEngine.EntityKind.albumNote, date: draft.updatedAt
                )) ?? draft.updatedAt
            )
            guard !Task.isCancelled,
                  !appState.isSwitchingLibrary,
                  appState.activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(appState.database) == expectedDBID else { return }
            if updated == nil {
                try? await capturedDB.upsertSidecarTombstone(SidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: key,
                    deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: previousDate),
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
            statusHint = updated == nil ? String(localized: "Deleted") : String(localized: "Saved")
        } catch {
            guard !appState.isSwitchingLibrary,
                  appState.activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(appState.database) == expectedDBID else { return }
            guard appState.unsavedAlbumNotes[key] == draft else { return }
            if key == loadedAlbumKey { failedToSave = true }
            appState.showToast(
                String(localized: "Couldn’t save the note for “\(draft.albumTitle)”"),
                detail: String(localized: "Your draft is kept in Album Notes until you quit SonoKeep."),
                isError: true, durationSeconds: 8
            )
        }
    }
}
