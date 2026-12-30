import Foundation
import SwiftUI
import SonoKeepCore

public struct SmartPlaylistEditorSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    private let existing: SmartPlaylist?

    private struct DraftSnapshot: Equatable {
        let name: String
        let folderID: UUID?
        let rootGroup: SmartRuleGroup
        let sortBy: SmartSortField
        let sortAscending: Bool
        let limitEnabled: Bool
        let limitAmount: Int
        let limitUnit: SmartLimitUnit
        let wholeAlbumsMode: Bool
        let excludeOffline: Bool
    }

    private let initialSnapshot: DraftSnapshot

    @State private var name: String
    @State private var folderID: UUID?
    @State private var rootGroup: SmartRuleGroup
    @State private var sortBy: SmartSortField
    @State private var sortAscending: Bool
    @State private var limitEnabled: Bool
    @State private var limitAmount: Int
    @State private var limitUnit: SmartLimitUnit
    @State private var wholeAlbumsMode: Bool
    @State private var excludeOffline: Bool
    /// What is typed in the limit field. A field for numbers would keep it to itself until Return, and Save would miss it.
    @State private var limitText: String
    /// One id for the whole time the sheet is open, so that saving twice does not make two playlists.
    @State private var draftID: UUID
    @State private var isSaving: Bool = false
    @State private var showDiscardConfirmation: Bool = false

    // Debounced live preview state (never evaluates 200k tracks synchronously in body)
    @State private var previewMatches: [Track] = []
    @State private var previewTotalCount: Int = 0
    @State private var previewTotalDuration: Double = 0
    @State private var isEvaluating: Bool = false
    @State private var evaluationTask: Task<Void, Never>?
    @State private var cachedCustomKeys: [String] = []
    /// The whole library, read once when it is too large to be kept in `AppState.allTracks`.
    @State private var largeLibraryTracks: [Track] = []

    private struct EvaluationKey: Equatable {
        let rootGroup: SmartRuleGroup
        let sortBy: SmartSortField
        let sortAscending: Bool
        let limitEnabled: Bool
        let limitAmount: Int
        let limitUnit: SmartLimitUnit
        let wholeAlbumsMode: Bool
        let excludeOffline: Bool
        let trackCount: Int
    }

    public init(existing: SmartPlaylist? = nil) {
        self.existing = existing
        let initialName = existing?.name ?? String(localized: "New Smart Playlist")
        let initialFolderID = existing?.folderID
        let initialRootGroup = existing?.rootGroup ?? SmartRuleGroup(
            matchMode: .all,
            children: [
                .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))
            ]
        )
        let initialSortBy = existing?.sortBy ?? .dateAdded
        let initialSortAscending = existing?.sortAscending ?? false
        let initialLimitEnabled = existing?.limit != nil
        let initialLimitAmount = existing?.limit?.amount ?? 50
        let initialLimitUnit = existing?.limit?.unit ?? .tracks
        let initialWholeAlbums = existing?.wholeAlbumsMode ?? false
        let initialExcludeOffline = existing?.excludeOffline ?? false

        self.initialSnapshot = DraftSnapshot(
            name: initialName,
            folderID: initialFolderID,
            rootGroup: initialRootGroup,
            sortBy: initialSortBy,
            sortAscending: initialSortAscending,
            limitEnabled: initialLimitEnabled,
            limitAmount: initialLimitAmount,
            limitUnit: initialLimitUnit,
            wholeAlbumsMode: initialWholeAlbums,
            excludeOffline: initialExcludeOffline
        )
        _name = State(initialValue: initialName)
        _folderID = State(initialValue: initialFolderID)
        _rootGroup = State(initialValue: initialRootGroup)
        _sortBy = State(initialValue: initialSortBy)
        _sortAscending = State(initialValue: initialSortAscending)
        _limitEnabled = State(initialValue: initialLimitEnabled)
        _limitAmount = State(initialValue: initialLimitAmount)
        _limitText = State(initialValue: String(initialLimitAmount))
        _draftID = State(initialValue: existing?.id ?? UUID())
        _limitUnit = State(initialValue: initialLimitUnit)
        _wholeAlbumsMode = State(initialValue: initialWholeAlbums)
        _excludeOffline = State(initialValue: initialExcludeOffline)
    }

    private var currentSnapshot: DraftSnapshot {
        DraftSnapshot(
            name: name,
            folderID: folderID,
            rootGroup: rootGroup,
            sortBy: sortBy,
            sortAscending: sortAscending,
            limitEnabled: limitEnabled,
            limitAmount: limitAmount,
            limitUnit: limitUnit,
            wholeAlbumsMode: wholeAlbumsMode,
            excludeOffline: excludeOffline
        )
    }

    private var isDirty: Bool {
        currentSnapshot != initialSnapshot
    }

    private var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Enter a playlist name.")
        }
        if limitEnabled && limitAmount < 1 {
            return String(localized: "Limit amount must be at least 1.")
        }
        return Self.validateGroup(rootGroup)
    }

    /// What has to be corrected before the rules can be saved, nil when nothing.
    static func validateGroup(_ group: SmartRuleGroup) -> String? {
        for child in group.children {
            switch child {
            case .group(let sub):
                if let err = validateGroup(sub) { return err }
            case .predicate(let pred):
                if pred.field == .customField && (pred.fieldKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                    return String(localized: "Enter a custom field key for Custom Field rules.")
                }
                let needsValue: Bool = {
                    switch pred.op {
                    case .isEmpty, .isNotEmpty, .isTrue, .isFalse: return false
                    default: return true
                    }
                }()
                guard needsValue else { continue }
                let trimmed = pred.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if pred.op == .regexMatches || pred.op == .regexNotMatches {
                    if !trimmed.isEmpty, (try? NSRegularExpression(pattern: trimmed)) == nil {
                        return String(localized: "Fix invalid regular expression in \(pred.field.displayLabel) rule.")
                    }
                }
                if pred.op == .between {
                    let sec = (pred.secondaryValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || sec.isEmpty {
                        return String(localized: "Enter both minimum and maximum values for \(pred.field.displayLabel) range.")
                    }
                }
                switch pred.field {
                case .year, .originalYear, .trackNumber, .discNumber, .bpm, .rating, .playCount, .skipCount,
                     .duration, .bitrate, .sampleRate, .bitDepth, .artworkWidth, .dynamicRange:
                    // A pattern such as 19[89] is no number and still finds years.
                    if pred.op == .regexMatches || pred.op == .regexNotMatches { break }
                    if !trimmed.isEmpty && Double(trimmed) == nil {
                        return String(localized: "Enter a valid number for \(pred.field.displayLabel).")
                    }
                    if pred.op == .between {
                        let sec = (pred.secondaryValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !sec.isEmpty && Double(sec) == nil {
                            return String(localized: "Enter a valid maximum number for \(pred.field.displayLabel).")
                        }
                    }
                case .lastPlayed, .dateAdded, .dateModified:
                    if pred.op == .inLastDays || pred.op == .notInLastDays, !trimmed.isEmpty, Double(trimmed) == nil {
                        return String(localized: "Enter a valid number for \(pred.field.displayLabel).")
                    }
                default:
                    break
                }
            }
        }
        return nil
    }

    private var evaluationKey: EvaluationKey {
        EvaluationKey(
            rootGroup: rootGroup,
            sortBy: sortBy,
            sortAscending: sortAscending,
            limitEnabled: limitEnabled,
            limitAmount: limitAmount,
            limitUnit: limitUnit,
            wholeAlbumsMode: wholeAlbumsMode,
            excludeOffline: excludeOffline,
            trackCount: max(appState.libraryStats.totalTracks, appState.allTracks.count)
        )
    }

    private var draftPlaylist: SmartPlaylist {
        SmartPlaylist(
            id: draftID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Untitled Smart Playlist") : name.trimmingCharacters(in: .whitespacesAndNewlines),
            folderID: folderID,
            rootGroup: rootGroup,
            sortBy: sortBy,
            sortAscending: sortAscending,
            limit: limitEnabled ? SmartPlaylistLimit(amount: max(1, limitAmount), unit: limitUnit) : nil,
            wholeAlbumsMode: wholeAlbumsMode,
            excludeOffline: excludeOffline,
            dateCreated: existing?.dateCreated ?? Date(),
            dateModified: Date()
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Text(existing == nil ? "New Smart Playlist" : "Edit Smart Playlist")
                    .font(.headline)

                Spacer()

                HStack(spacing: 6) {
                    if isEvaluating {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text("\(countText(previewTotalCount, "track")) · \(WorkbenchFormatters.duration(previewTotalDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Name & Folder
                    HStack(spacing: 10) {
                        Text("Name:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Smart Playlist Name", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)

                        if !appState.playlistFolders.isEmpty {
                            Text("Folder:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Folder", selection: $folderID) {
                                Text("Top Level").tag(UUID?.none)
                                ForEach(appState.playlistFolders) { folder in
                                    Text(folder.name).tag(UUID?.some(folder.id))
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 150)
                        }
                    }

                    Divider()

                    // Recursive Nested AND/OR Rule Tree (Finder / Apple Music Smart Folder aesthetic)
                    RuleGroupEditorView(
                        group: $rootGroup,
                        depth: 0,
                        virtualTags: appState.virtualTags,
                        customKeys: cachedCustomKeys,
                        sources: appState.sources,
                        onDeleteGroup: nil
                    )

                    // Sorting, Limits & Options
                    WorkbenchCard(title: String(localized: "Sorting & Limits")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Toggle("Limit to", isOn: $limitEnabled)
                                    .toggleStyle(.checkbox)
                                    .font(.caption)

                                TextField("50", text: $limitText)
                                    .onChange(of: limitText) { _, typed in
                                        limitAmount = Int(typed.filter { $0.isASCII && $0.isNumber }) ?? 0
                                    }
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .frame(width: 64)
                                    .disabled(!limitEnabled)
                                    .accessibilityLabel("Limit amount")

                                Picker("Unit", selection: $limitUnit) {
                                    Text("tracks").tag(SmartLimitUnit.tracks)
                                    Text("albums").tag(SmartLimitUnit.albums)
                                    Text("minutes").tag(SmartLimitUnit.minutes)
                                    Text("MB").tag(SmartLimitUnit.megabytes)
                                    Text("GB").tag(SmartLimitUnit.gigabytes)
                                }
                                .labelsHidden()
                                .accessibilityLabel("Limit unit")
                                .controlSize(.small)
                                .frame(width: 96)
                                .disabled(!limitEnabled)

                                Divider().frame(height: 16)

                                Text("Sort by:")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)

                                Picker("Sort by", selection: $sortBy) {
                                    ForEach(SmartSortField.allCases, id: \.self) { sf in
                                        Text(sf.displayLabel).tag(sf)
                                    }
                                }
                                .labelsHidden()
                                .accessibilityLabel("Sort field")
                                .controlSize(.small)
                                .frame(width: 160)

                                Picker("Order", selection: $sortAscending) {
                                    Text("Asc").tag(true)
                                    Text("Desc").tag(false)
                                }
                                .segmentsOrMenu()
                                .accessibilityLabel("Sort order")
                                .controlSize(.small)
                                .disabled(sortBy == .random)
                            }

                            HStack(spacing: 16) {
                                Toggle("Keep whole albums together", isOn: $wholeAlbumsMode)
                                Toggle("Exclude offline tracks", isOn: $excludeOffline)
                            }
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        }
                    }

                    // Compact Live Match Preview
                    WorkbenchCard(title: String(localized: "Match Preview (\(previewTotalCount))")) {
                        if previewMatches.isEmpty {
                            Text(isEvaluating ? "Evaluating…" : "No matching tracks.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(previewMatches) { track in
                                    HStack(spacing: 8) {
                                        Text(track.displayTitle)
                                            .font(.caption)
                                            .lineLimit(1)
                                        Text(track.artistDisplay)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(track.album)
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                        AudioFormatPill(track: track)
                                        Text(WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(palette.secondaryInk)
                                            .frame(width: 42, alignment: .trailing)
                                    }
                                    .padding(.vertical, 3)
                                    Divider()
                                }
                                if previewTotalCount > previewMatches.count {
                                    let remaining = previewTotalCount - previewMatches.count
                                    Text("+ \(countText(remaining, "more track"))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .padding(.top, 4)
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }

            Divider()

            // Footer
            HStack(spacing: 10) {
                Button("Cancel") {
                    if isDirty {
                        showDiscardConfirmation = true
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.cancelAction)

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                        .lineLimit(1)
                }

                Spacer()

                Button(existing == nil ? "Create Smart Playlist" : "Save") {
                    guard !isSaving else { return }
                    isSaving = true
                    let saved = draftPlaylist
                    let count = previewTotalCount
                    Task {
                        guard await appState.upsertSmartPlaylist(saved) else {
                            isSaving = false
                            return
                        }
                        // Also from Now Playing, where the menu offers a new list too.
                        appState.navigate(to: .smartPlaylist(saved.id))
                        appState.showToast(String(localized: "Smart Playlist Saved"), detail: "\(saved.name) (\(countText(count, "track")))")
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .keyboardShortcut(.defaultAction)
                .disabled(validationError != nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(palette.background)
        .frame(minWidth: 780, idealWidth: 860, minHeight: 560, idealHeight: 660)
        .onAppear {
            loadCustomKeys()
            scheduleDebouncedEvaluation(delayMs: 0)
        }
        .onChange(of: evaluationKey) { _, _ in
            scheduleDebouncedEvaluation(delayMs: 150)
        }
        .onDisappear {
            evaluationTask?.cancel()
        }
        .alert("Discard Unsaved Changes?", isPresented: $showDiscardConfirmation) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard Changes", role: .destructive) {
                dismiss()
            }
        } message: {
            Text("Your edits to this smart playlist have not been saved.")
        }
    }

    private func loadCustomKeys() {
        let loadedTracks = appState.allTracks
        let database = appState.database
        Task.detached(priority: .utility) {
            let tracks = loadedTracks.isEmpty ? ((try? await database.fetchAllTracks()) ?? []) : loadedTracks
            var keys = Set<String>()
            for track in tracks {
                for k in track.customFields.keys { keys.insert(k) }
            }
            let sorted = keys.sorted()
            await MainActor.run {
                if loadedTracks.isEmpty { largeLibraryTracks = tracks }
                cachedCustomKeys = sorted
            }
        }
    }

    private func scheduleDebouncedEvaluation(delayMs: UInt64) {
        evaluationTask?.cancel()
        let playlist = draftPlaylist
        let loadedTracks = appState.allTracks.isEmpty ? largeLibraryTracks : appState.allTracks
        let database = appState.database
        let vTags = appState.virtualTags
        let evaluator = appState.smartPlaylistEvaluator
        let sourceNames = Dictionary(appState.sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let manualPlaylists = appState.manualPlaylists
        let smartPlaylists = appState.smartPlaylists

        isEvaluating = true
        evaluationTask = Task.detached(priority: .userInitiated) {
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            guard !Task.isCancelled else { return }
            let tracks = loadedTracks.isEmpty ? ((try? await database.fetchAllTracks()) ?? []) : loadedTracks
            guard !Task.isCancelled else { return }

            let matches = evaluator.evaluate(
                playlist,
                tracks: tracks,
                virtualTagDefinitions: vTags,
                sourceNames: sourceNames,
                randomSeed: AppState.randomOrderSeed,
                manualPlaylists: manualPlaylists,
                smartPlaylists: smartPlaylists
            )
            let count = matches.count
            let duration = matches.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            let previewSlice = Array(matches.prefix(6))
            guard !Task.isCancelled else { return }

            await MainActor.run {
                previewMatches = previewSlice
                previewTotalCount = count
                previewTotalDuration = duration
                isEvaluating = false
            }
        }
    }
}

// MARK: - Recursive Rule Group Editor (Native Finder / Apple Music Style)

private struct RuleGroupEditorView: View {
    @Environment(\.skPalette) private var palette
    @Binding var group: SmartRuleGroup
    let depth: Int
    let virtualTags: [VirtualTagDefinition]
    let customKeys: [String]
    let sources: [LibrarySource]
    let onDeleteGroup: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Group Header Bar
            HStack(spacing: 6) {
                Text("Match")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)

                Picker("Match Mode", selection: $group.matchMode) {
                    Text("all").tag(RuleMatchMode.all)
                    Text("any").tag(RuleMatchMode.any)
                    Text("none").tag(RuleMatchMode.none)
                }
                .labelsHidden()
                .accessibilityLabel("Rule match mode")
                .controlSize(.small)
                .fixedSize()

                Text("of the following rules:")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)

                Spacer()

                Button("+ Rule") {
                    group.children.append(.predicate(SmartRulePredicate(field: .genre, op: .contains, value: "")))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("+ Group") {
                    group.children.append(.group(SmartRuleGroup(
                        matchMode: group.matchMode == .all ? .any : .all,
                        children: [
                            .predicate(SmartRulePredicate(field: .artist, op: .contains, value: ""))
                        ]
                    )))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let onDeleteGroup {
                    Button(role: .destructive, action: onDeleteGroup) {
                        Image(systemName: "minus")
                            .font(.caption2)
                            .frame(minWidth: 16, minHeight: 16)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Remove Nested Group")
                    .accessibilityLabel("Remove nested rule group")
                }
            }

            if group.children.isEmpty {
                Text("No rules. Matches all tracks.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(group.children) { child in
                        switch child {
                        case .predicate:
                            PredicateRowEditor(
                                predicate: Binding(
                                    get: {
                                        if let idx = group.children.firstIndex(where: { $0.id == child.id }),
                                           case .predicate(let p) = group.children[idx] {
                                            return p
                                        }
                                        return SmartRulePredicate(field: .title, op: .contains)
                                    },
                                    set: { newPred in
                                        if let idx = group.children.firstIndex(where: { $0.id == child.id }) {
                                            group.children[idx] = .predicate(newPred)
                                        }
                                    }
                                ),
                                virtualTags: virtualTags,
                                customKeys: customKeys,
                                sources: sources,
                                onDelete: {
                                    group.children.removeAll { $0.id == child.id }
                                }
                            )

                        case .group:
                            RuleGroupEditorView(
                                group: Binding(
                                    get: {
                                        if let idx = group.children.firstIndex(where: { $0.id == child.id }),
                                           case .group(let g) = group.children[idx] {
                                            return g
                                        }
                                        return SmartRuleGroup()
                                    },
                                    set: { newSubgroup in
                                        if let idx = group.children.firstIndex(where: { $0.id == child.id }) {
                                            group.children[idx] = .group(newSubgroup)
                                        }
                                    }
                                ),
                                depth: depth + 1,
                                virtualTags: virtualTags,
                                customKeys: customKeys,
                                sources: sources,
                                onDeleteGroup: {
                                    group.children.removeAll { $0.id == child.id }
                                }
                            )
                        }
                    }
                }
            }
        }
        .padding(.leading, depth > 0 ? 12 : 10)
        .padding(.trailing, depth > 0 ? 0 : 10)
        .padding(.vertical, depth > 0 ? 6 : 10)
        .background {
            if depth == 0 {
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .fill(palette.surface)
            }
        }
        .overlay(alignment: .leading) {
            if depth > 0 {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 1)
                    .padding(.vertical, 2)
            }
        }
        .overlay {
            if depth == 0 {
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
            }
        }
    }
}

// MARK: - Single Predicate Row Editor

private struct PredicateRowEditor: View {
    @Environment(\.skPalette) private var palette
    @Binding var predicate: SmartRulePredicate
    let virtualTags: [VirtualTagDefinition]
    let customKeys: [String]
    let sources: [LibrarySource]
    let onDelete: () -> Void

    private var needsValueInput: Bool {
        switch predicate.op {
        case .isEmpty, .isNotEmpty, .isTrue, .isFalse:
            return false
        default:
            return true
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Picker("Field", selection: Binding(
                get: { predicate.field },
                set: { newField in
                    var updated = predicate
                    updated.field = newField
                    if !newField.preferredOperators.contains(updated.op) {
                        updated.op = newField.defaultOperator
                    }
                    if newField == .virtualTag && (updated.fieldKey?.isEmpty ?? true) {
                        updated.fieldKey = virtualTags.first?.key ?? "decade"
                    }
                    if newField == .rating && Double(updated.value.trimmingCharacters(in: .whitespaces)) == nil {
                        updated.value = "80"
                    }
                    predicate = updated.withRatingRangeAsShown
                }
            )) {
                Section("Core Tags") {
                    ForEach(SmartRuleField.coreTagFields, id: \.self) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
                Section("Classical") {
                    ForEach(SmartRuleField.classicalFields, id: \.self) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
                Section("Ratings & Stats") {
                    ForEach(SmartRuleField.playStatFields, id: \.self) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
                Section("Audio & Technical") {
                    ForEach(SmartRuleField.technicalFields, id: \.self) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
                Section("Files & Dynamic") {
                    ForEach(SmartRuleField.sourceAndDynamicFields, id: \.self) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
            }
            .labelsHidden()
            .accessibilityLabel("Rule field")
            .controlSize(.small)
            .frame(width: 172)

            if predicate.field == .virtualTag {
                Picker("Virtual Tag", selection: Binding(
                    get: { predicate.fieldKey ?? virtualTags.first?.key ?? "" },
                    set: { predicate.fieldKey = $0 }
                )) {
                    ForEach(virtualTags) { vt in
                        Text("\(vt.displayName) (\(vt.key))").tag(vt.key)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Virtual tag field")
                .controlSize(.small)
                .frame(width: 145)
            } else if predicate.field == .customField {
                HStack(spacing: 2) {
                    TextField("Key", text: Binding(
                        get: { predicate.fieldKey ?? "" },
                        set: { predicate.fieldKey = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 105)
                    .accessibilityLabel("Custom field key")

                    if !customKeys.isEmpty {
                        Menu {
                            ForEach(customKeys, id: \.self) { k in
                                Button(k) { predicate.fieldKey = k }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .frame(width: 22, height: 22)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .frame(width: 22)
                        .accessibilityLabel("Choose existing custom field key")
                    }
                }
            }

            Picker("Operator", selection: Binding(
                get: { predicate.op },
                set: { newOp in
                    var updated = predicate
                    updated.op = newOp
                    predicate = updated.withRatingRangeAsShown
                }
            )) {
                Section("Recommended") {
                    ForEach(predicate.field.preferredOperators, id: \.self) { op in
                        Text(op.displayLabel).tag(op)
                    }
                }
                let others = SmartRuleOperator.allCases.filter { !predicate.field.preferredOperators.contains($0) }
                if !others.isEmpty {
                    Section("All Operators") {
                        ForEach(others, id: \.self) { op in
                            Text(op.displayLabel).tag(op)
                        }
                    }
                }
            }
            .labelsHidden()
            .accessibilityLabel("Rule operator")
            .controlSize(.small)
            .frame(width: 172)

            if needsValueInput {
                if predicate.field == .rating {
                    ratingStarPicker(
                        label: predicate.op == .between ? String(localized: "Minimum star rating") : String(localized: "Star rating"),
                        rawValue: $predicate.value
                    )
                    if predicate.op == .between {
                        Text("and")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                        ratingStarPicker(
                            label: String(localized: "Maximum star rating"),
                            rawValue: Binding(
                                get: { predicate.secondaryValue ?? "100" },
                                set: { predicate.secondaryValue = $0 }
                            )
                        )
                    } else {
                        Spacer(minLength: 0)
                    }
                } else {
                    if predicate.field == .sourceName && !sources.isEmpty && (predicate.op == .equals || predicate.op == .notEquals) {
                        Picker("Source", selection: $predicate.value) {
                            Text("Select Source…").tag("")
                            ForEach(sources) { src in
                                Text(src.name).tag(src.name)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Library source")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                    } else {
                        TextField(valuePlaceholder, text: $predicate.value)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("\(predicate.field.displayLabel) value")
                    }

                    if predicate.op == .between {
                        Text("and")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                        TextField("Max", text: Binding(
                            get: { predicate.secondaryValue ?? "" },
                            set: { predicate.secondaryValue = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 96)
                        .accessibilityLabel("Maximum value")
                    } else if predicate.op == .inLastDays || predicate.op == .notInLastDays {
                        Text("days")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            } else {
                Spacer()
            }

            Button(action: onDelete) {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Remove Rule")
            .accessibilityLabel("Remove \(predicate.field.displayLabel) rule")
        }
    }

    private func ratingStarPicker(label: String, rawValue: Binding<String>) -> some View {
        let currentStars = min(5, max(0, Int(clamped: ((Double(rawValue.wrappedValue) ?? 0) / 20.0).rounded())))
        return Picker(label, selection: Binding<Int>(
            get: { currentStars },
            set: { stars in rawValue.wrappedValue = "\(stars * 20)" }
        )) {
            Text("Unrated (0★)").tag(0)
            Text("1 Star (★)").tag(1)
            Text("2 Stars (★★)").tag(2)
            Text("3 Stars (★★★)").tag(3)
            Text("4 Stars (★★★★)").tag(4)
            Text("5 Stars (★★★★★)").tag(5)
        }
        .labelsHidden()
        .accessibilityLabel(label)
        .controlSize(.small)
        .frame(width: 140)
    }

    private var valuePlaceholder: String {
        switch predicate.op {
        case .inLastDays, .notInLastDays:
            return "e.g. 30"
        case .regexMatches, .regexNotMatches:
            return String(localized: "Regex…")
        default:
            break
        }
        switch predicate.field {
        case .rating: return String(localized: "0 to 100 (80 = 4★)")
        case .year, .originalYear: return "e.g. 1995"
        case .sampleRate: return String(localized: "Hz (e.g. 96000)")
        case .bitDepth: return String(localized: "Bits (e.g. 24)")
        case .bitrate: return String(localized: "kbps (e.g. 320)")
        case .dynamicRange: return "e.g. 12"
        case .integrity: return String(localized: "suspect, upsampled, lossy, hires, lossless")
        case .duration: return String(localized: "Seconds")
        case .lastPlayed, .dateAdded, .dateModified: return String(localized: "YYYY-MM-DD")
        case .format: return String(localized: "FLAC, ALAC, DSD, MP3…")
        default: return String(localized: "Value…")
        }
    }
}

extension SmartRulePredicate {
    /// The star menu shows 5 stars for the upper end of a range nobody has chosen yet. The rule has to say it too,
    /// or the sheet asks for a value that is on the screen and cannot be saved.
    var withRatingRangeAsShown: SmartRulePredicate {
        guard field == .rating, op == .between,
              Double((secondaryValue ?? "").trimmingCharacters(in: .whitespaces)) == nil else { return self }
        var shown = self
        shown.secondaryValue = "100"
        return shown
    }
}

// MARK: - SmartRuleField / Operator / SortField Labels

private extension SmartRuleField {
    static let coreTagFields: [SmartRuleField] = [
        .title, .artist, .album, .albumArtist, .genre,
        .year, .originalYear, .trackNumber, .discNumber,
        .comment, .grouping, .recordLabel, .mood, .style, .bpm, .anyText
    ]

    static let classicalFields: [SmartRuleField] = [
        .composer, .work, .movement, .conductor, .performer
    ]

    static let playStatFields: [SmartRuleField] = [
        .rating, .playCount, .skipCount, .isLoved, .isSkippedInAutomation, .lastPlayed, .dateAdded, .dateModified
    ]

    static let technicalFields: [SmartRuleField] = [
        .format, .bitrate, .sampleRate, .bitDepth, .duration,
        .isLossless, .isHiRes, .hasReplayGain, .dynamicRange, .integrity,
        .hasArtwork, .artworkWidth, .hasLyrics,
        .isCompilation, .isOffline, .isCorrupt
    ]

    static let sourceAndDynamicFields: [SmartRuleField] = [
        .filePath, .sourceName, .sourceID, .virtualTag, .customField
    ]

    var displayLabel: String {
        switch self {
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .genre: return String(localized: "Genre")
        case .composer: return String(localized: "Composer")
        case .work: return String(localized: "Work")
        case .movement: return String(localized: "Movement")
        case .conductor: return String(localized: "Conductor")
        case .performer: return String(localized: "Performer")
        case .comment: return String(localized: "Comment")
        case .grouping: return String(localized: "Grouping")
        case .recordLabel: return String(localized: "Record Label")
        case .mood: return String(localized: "Mood")
        case .style: return String(localized: "Style")
        case .year: return String(localized: "Year")
        case .originalYear: return String(localized: "Original Year")
        case .trackNumber: return String(localized: "Track #")
        case .discNumber: return String(localized: "Disc #")
        case .bpm: return String(localized: "BPM")
        case .rating: return String(localized: "Rating")
        case .playCount: return String(localized: "Play Count")
        case .skipCount: return String(localized: "Skip Count")
        case .isLoved: return String(localized: "Is Loved")
        case .isSkippedInAutomation: return String(localized: "Skipped in Automation")
        case .lastPlayed: return String(localized: "Last Played")
        case .dateAdded: return String(localized: "Date Added")
        case .dateModified: return String(localized: "Date Modified")
        case .duration: return String(localized: "Duration (sec)")
        case .format: return String(localized: "Format")
        case .bitrate: return String(localized: "Bitrate (kbps)")
        case .sampleRate: return String(localized: "Sample Rate (Hz)")
        case .bitDepth: return String(localized: "Bit Depth")
        case .isLossless: return String(localized: "Is Lossless")
        case .isHiRes: return String(localized: "Is Hi-Res")
        case .isOffline: return String(localized: "Is Offline")
        case .isCorrupt: return String(localized: "Is Corrupt")
        case .isCompilation: return String(localized: "Is Compilation")
        case .hasArtwork: return String(localized: "Has Artwork")
        case .artworkWidth: return String(localized: "Artwork Width (px)")
        case .hasLyrics: return String(localized: "Has Lyrics")
        case .hasReplayGain: return String(localized: "Has ReplayGain")
        case .dynamicRange: return String(localized: "Dynamic Range (DR)")
        case .integrity: return String(localized: "Integrity")
        case .filePath: return String(localized: "File Path")
        case .sourceID: return String(localized: "Source ID")
        case .sourceName: return String(localized: "Library Source")
        case .virtualTag: return String(localized: "Virtual Tag")
        case .customField: return String(localized: "Custom Field")
        case .playlist: return String(localized: "Playlist")
        case .anyText: return String(localized: "Any Text Field")
        }
    }

    var preferredOperators: [SmartRuleOperator] {
        switch self {
        case .playlist:
            return [.equals, .notEquals, .contains, .notContains]
        case .isLoved, .isSkippedInAutomation, .isLossless, .isHiRes, .isOffline, .isCorrupt, .isCompilation, .hasArtwork, .hasLyrics, .hasReplayGain:
            return [.isTrue, .isFalse]
        case .integrity:
            return [.equals, .notEquals]
        case .lastPlayed, .dateAdded, .dateModified:
            return [.inLastDays, .notInLastDays, .greaterThan, .lessThan, .between, .isEmpty, .isNotEmpty]
        case .year, .originalYear, .trackNumber, .discNumber, .bpm, .rating, .playCount, .skipCount,
             .duration, .bitrate, .sampleRate, .bitDepth, .artworkWidth, .dynamicRange:
            return [.equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between, .isEmpty, .isNotEmpty]
        default:
            return [.contains, .notContains, .equals, .notEquals, .startsWith, .endsWith, .regexMatches, .regexNotMatches, .isEmpty, .isNotEmpty]
        }
    }

    var defaultOperator: SmartRuleOperator {
        preferredOperators.first ?? .contains
    }
}

private extension SmartRuleOperator {
    var displayLabel: String {
        switch self {
        case .equals: return String(localized: "is")
        case .notEquals: return String(localized: "is not")
        case .contains: return String(localized: "contains")
        case .notContains: return String(localized: "does not contain")
        case .startsWith: return String(localized: "starts with")
        case .endsWith: return String(localized: "ends with")
        case .regexMatches: return String(localized: "matches regex")
        case .regexNotMatches: return String(localized: "does not match regex")
        case .greaterThan: return String(localized: "is greater than")
        case .greaterThanOrEqual: return String(localized: "is at least (≥)")
        case .lessThan: return String(localized: "is less than")
        case .lessThanOrEqual: return String(localized: "is at most (≤)")
        case .between: return String(localized: "is between")
        case .inLastDays: return String(localized: "in the last N days")
        case .notInLastDays: return String(localized: "not in the last N days")
        case .isEmpty: return String(localized: "is empty")
        case .isNotEmpty: return String(localized: "is not empty")
        case .isTrue: return String(localized: "is true")
        case .isFalse: return String(localized: "is false")
        }
    }
}

private extension SmartSortField {
    var displayLabel: String {
        switch self {
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .year: return String(localized: "Year")
        case .rating: return String(localized: "Rating")
        case .playCount: return String(localized: "Play Count")
        case .skipCount: return String(localized: "Skip Count")
        case .dateAdded: return String(localized: "Date Added")
        case .lastPlayed: return String(localized: "Last Played")
        case .duration: return String(localized: "Duration")
        case .bitrate: return String(localized: "Bitrate")
        case .sampleRate: return String(localized: "Sample Rate")
        case .random: return String(localized: "Random")
        }
    }
}
