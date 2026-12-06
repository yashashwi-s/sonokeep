import Foundation
import SwiftUI
import SonoKeepCore

public struct SmartPlaylistEditorSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private let existing: SmartPlaylist?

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

    // Debounced live preview state (never evaluates 200k tracks synchronously in body)
    @State private var previewMatches: [Track] = []
    @State private var previewTotalCount: Int = 0
    @State private var previewTotalDuration: Double = 0
    @State private var isEvaluating: Bool = false
    @State private var evaluationTask: Task<Void, Never>?
    @State private var cachedCustomKeys: [String] = []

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
        _name = State(initialValue: existing?.name ?? "New Smart Playlist")
        _folderID = State(initialValue: existing?.folderID)
        _rootGroup = State(initialValue: existing?.rootGroup ?? SmartRuleGroup(
            matchMode: .all,
            children: [
                .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))
            ]
        ))
        _sortBy = State(initialValue: existing?.sortBy ?? .dateAdded)
        _sortAscending = State(initialValue: existing?.sortAscending ?? false)
        _limitEnabled = State(initialValue: existing?.limit != nil)
        _limitAmount = State(initialValue: existing?.limit?.amount ?? 50)
        _limitUnit = State(initialValue: existing?.limit?.unit ?? .tracks)
        _wholeAlbumsMode = State(initialValue: existing?.wholeAlbumsMode ?? false)
        _excludeOffline = State(initialValue: existing?.excludeOffline ?? false)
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
            trackCount: appState.allTracks.count
        )
    }

    private var draftPlaylist: SmartPlaylist {
        SmartPlaylist(
            id: existing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled Smart Playlist" : name.trimmingCharacters(in: .whitespacesAndNewlines),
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
                    Text("\(previewTotalCount) track\(previewTotalCount == 1 ? "" : "s") · \(WorkbenchFormatters.duration(previewTotalDuration))")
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
                    WorkbenchCard(title: "Sorting & Limits") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Toggle("Limit to", isOn: $limitEnabled)
                                    .toggleStyle(.checkbox)
                                    .font(.caption)

                                TextField("50", value: $limitAmount, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .frame(width: 64)
                                    .disabled(!limitEnabled)

                                Picker("Unit", selection: $limitUnit) {
                                    Text("tracks").tag(SmartLimitUnit.tracks)
                                    Text("albums").tag(SmartLimitUnit.albums)
                                    Text("minutes").tag(SmartLimitUnit.minutes)
                                    Text("MB").tag(SmartLimitUnit.megabytes)
                                    Text("GB").tag(SmartLimitUnit.gigabytes)
                                }
                                .labelsHidden()
                                .controlSize(.small)
                                .frame(width: 96)
                                .disabled(!limitEnabled)

                                Divider().frame(height: 16)

                                Text("Sort by:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Picker("Sort by", selection: $sortBy) {
                                    ForEach(SmartSortField.allCases, id: \.self) { sf in
                                        Text(sf.displayLabel).tag(sf)
                                    }
                                }
                                .labelsHidden()
                                .controlSize(.small)
                                .frame(width: 132)

                                Picker("Order", selection: $sortAscending) {
                                    Text("Asc").tag(true)
                                    Text("Desc").tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .controlSize(.small)
                                .frame(width: 100)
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
                    WorkbenchCard(title: "Match Preview (\(previewTotalCount))") {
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
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                        AudioFormatPill(track: track)
                                        Text(WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 42, alignment: .trailing)
                                    }
                                    .padding(.vertical, 3)
                                    Divider()
                                }
                                if previewTotalCount > previewMatches.count {
                                    let remaining = previewTotalCount - previewMatches.count
                                    Text("+ \(remaining) more \(remaining == 1 ? "track" : "tracks")")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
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
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(existing == nil ? "Create Smart Playlist" : "Save") {
                    let saved = draftPlaylist
                    let count = previewTotalCount
                    Task {
                        await appState.upsertSmartPlaylist(saved)
                        appState.destination = .smartPlaylist(saved.id)
                        appState.showToast("Smart Playlist Saved", detail: "\(saved.name) (\(count) tracks)")
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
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
    }

    private func loadCustomKeys() {
        let tracks = appState.allTracks
        Task.detached(priority: .utility) {
            var keys = Set<String>()
            for track in tracks {
                for k in track.customFields.keys { keys.insert(k) }
            }
            let sorted = keys.sorted()
            await MainActor.run {
                cachedCustomKeys = sorted
            }
        }
    }

    private func scheduleDebouncedEvaluation(delayMs: UInt64) {
        evaluationTask?.cancel()
        let playlist = draftPlaylist
        let tracks = appState.allTracks
        let vTags = appState.virtualTags
        let evaluator = appState.smartPlaylistEvaluator
        let sourceNames = Dictionary(appState.sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        isEvaluating = true
        evaluationTask = Task.detached(priority: .userInitiated) {
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            guard !Task.isCancelled else { return }

            let matches = evaluator.evaluate(
                playlist,
                tracks: tracks,
                virtualTagDefinitions: vTags,
                sourceNames: sourceNames,
                randomSeed: 42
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
                    .foregroundStyle(.secondary)

                Picker("Match Mode", selection: $group.matchMode) {
                    Text("all").tag(RuleMatchMode.all)
                    Text("any").tag(RuleMatchMode.any)
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 68)

                Text("of the following rules:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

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
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Remove Nested Group")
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
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            }
        }
        .overlay(alignment: .leading) {
            if depth > 0 {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .padding(.vertical, 2)
            }
        }
        .overlay {
            if depth == 0 {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }
        }
    }
}

// MARK: - Single Predicate Row Editor

private struct PredicateRowEditor: View {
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
                    predicate = updated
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
            .controlSize(.small)
            .frame(width: 140)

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

                    if !customKeys.isEmpty {
                        Menu {
                            ForEach(customKeys, id: \.self) { k in
                                Button(k) { predicate.fieldKey = k }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 16)
                    }
                }
            }

            Picker("Operator", selection: $predicate.op) {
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
            .controlSize(.small)
            .frame(width: 136)

            if needsValueInput {
                if predicate.field == .sourceName && !sources.isEmpty && (predicate.op == .equals || predicate.op == .notEquals) {
                    Picker("Source", selection: $predicate.value) {
                        Text("Select Source…").tag("")
                        ForEach(sources) { src in
                            Text(src.name).tag(src.name)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                } else {
                    TextField(valuePlaceholder, text: $predicate.value)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                }

                if predicate.op == .between {
                    Text("and")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Max", text: Binding(
                        get: { predicate.secondaryValue ?? "" },
                        set: { predicate.secondaryValue = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 96)
                } else if predicate.op == .inLastDays || predicate.op == .notInLastDays {
                    Text("days")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Spacer()
            }

            Button(action: onDelete) {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove Rule")
        }
    }

    private var valuePlaceholder: String {
        switch predicate.op {
        case .inLastDays, .notInLastDays:
            return "e.g. 30"
        case .regexMatches, .regexNotMatches:
            return "Regex…"
        default:
            break
        }
        switch predicate.field {
        case .rating: return "0 to 100 (80 = 4★)"
        case .year, .originalYear: return "e.g. 1995"
        case .sampleRate: return "Hz (e.g. 96000)"
        case .bitDepth: return "Bits (e.g. 24)"
        case .bitrate: return "kbps (e.g. 320)"
        case .dynamicRange: return "e.g. 12"
        case .integrity: return "suspect, upsampled, lossy, hires, lossless"
        case .duration: return "Seconds"
        case .lastPlayed, .dateAdded, .dateModified: return "YYYY-MM-DD"
        case .format: return "FLAC, ALAC, DSD, MP3…"
        default: return "Value…"
        }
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
        .rating, .playCount, .skipCount, .isLoved, .lastPlayed, .dateAdded, .dateModified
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
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .genre: return "Genre"
        case .composer: return "Composer"
        case .work: return "Work"
        case .movement: return "Movement"
        case .conductor: return "Conductor"
        case .performer: return "Performer"
        case .comment: return "Comment"
        case .grouping: return "Grouping"
        case .recordLabel: return "Record Label"
        case .mood: return "Mood"
        case .style: return "Style"
        case .year: return "Year"
        case .originalYear: return "Original Year"
        case .trackNumber: return "Track #"
        case .discNumber: return "Disc #"
        case .bpm: return "BPM"
        case .rating: return "Rating (0 to 100)"
        case .playCount: return "Play Count"
        case .skipCount: return "Skip Count"
        case .isLoved: return "Is Loved"
        case .lastPlayed: return "Last Played"
        case .dateAdded: return "Date Added"
        case .dateModified: return "Date Modified"
        case .duration: return "Duration (sec)"
        case .format: return "Format"
        case .bitrate: return "Bitrate (kbps)"
        case .sampleRate: return "Sample Rate (Hz)"
        case .bitDepth: return "Bit Depth"
        case .isLossless: return "Is Lossless"
        case .isHiRes: return "Is Hi-Res"
        case .isOffline: return "Is Offline"
        case .isCorrupt: return "Is Corrupt"
        case .isCompilation: return "Is Compilation"
        case .hasArtwork: return "Has Artwork"
        case .artworkWidth: return "Artwork Width (px)"
        case .hasLyrics: return "Has Lyrics"
        case .hasReplayGain: return "Has ReplayGain"
        case .dynamicRange: return "Dynamic Range (DR)"
        case .integrity: return "Integrity"
        case .filePath: return "File Path"
        case .sourceID: return "Source ID"
        case .sourceName: return "Library Source"
        case .virtualTag: return "Virtual Tag"
        case .customField: return "Custom Field"
        case .anyText: return "Any Text Field"
        }
    }

    var preferredOperators: [SmartRuleOperator] {
        switch self {
        case .isLoved, .isLossless, .isHiRes, .isOffline, .isCorrupt, .isCompilation, .hasArtwork, .hasLyrics, .hasReplayGain:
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
        case .equals: return "is"
        case .notEquals: return "is not"
        case .contains: return "contains"
        case .notContains: return "does not contain"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        case .regexMatches: return "matches regex"
        case .regexNotMatches: return "does not match regex"
        case .greaterThan: return "is greater than"
        case .greaterThanOrEqual: return "is at least (≥)"
        case .lessThan: return "is less than"
        case .lessThanOrEqual: return "is at most (≤)"
        case .between: return "is between"
        case .inLastDays: return "in the last N days"
        case .notInLastDays: return "not in the last N days"
        case .isEmpty: return "is empty"
        case .isNotEmpty: return "is not empty"
        case .isTrue: return "is true"
        case .isFalse: return "is false"
        }
    }
}

private extension SmartSortField {
    var displayLabel: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .year: return "Year"
        case .rating: return "Rating"
        case .playCount: return "Play Count"
        case .skipCount: return "Skip Count"
        case .dateAdded: return "Date Added"
        case .lastPlayed: return "Last Played"
        case .duration: return "Duration"
        case .bitrate: return "Bitrate"
        case .sampleRate: return "Sample Rate"
        case .random: return "Random"
        }
    }
}
