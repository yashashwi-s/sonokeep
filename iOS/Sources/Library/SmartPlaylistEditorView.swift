import SonoKeepCore
import SwiftUI

/// Rule editor for creating and editing `SmartPlaylist` definitions using the exact same
/// shared rule model and `SmartPlaylistEvaluator` as SonoKeep for Mac.
public struct SmartPlaylistEditorView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let existing: SmartPlaylist?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var name: String
    @State private var matchMode: RuleMatchMode
    @State private var predicates: [SmartRulePredicate]
    @State private var sortBy: SmartSortField
    @State private var sortAscending: Bool
    @State private var limitEnabled: Bool
    @State private var limitAmount: Int
    @State private var limitUnit: SmartLimitUnit
    @State private var wholeAlbumsMode: Bool
    @State private var excludeOffline: Bool

    public init(store: MobileLibraryStore, existing: SmartPlaylist?) {
        self.store = store
        self.existing = existing

        let base = existing ?? SmartPlaylist(
            name: "",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true"))]
            ),
            sortBy: .dateAdded,
            sortAscending: false
        )

        var flatPredicates: [SmartRulePredicate] = []
        Self.collectPredicates(from: base.rootGroup, into: &flatPredicates)
        if flatPredicates.isEmpty {
            flatPredicates = [SmartRulePredicate(field: .genre, op: .contains, value: "")]
        }

        _name = State(initialValue: base.name)
        _matchMode = State(initialValue: base.rootGroup.matchMode)
        _predicates = State(initialValue: flatPredicates)
        _sortBy = State(initialValue: base.sortBy)
        _sortAscending = State(initialValue: base.sortAscending)
        _limitEnabled = State(initialValue: base.limit != nil)
        _limitAmount = State(initialValue: base.limit?.amount ?? 50)
        _limitUnit = State(initialValue: base.limit?.unit ?? .tracks)
        _wholeAlbumsMode = State(initialValue: base.wholeAlbumsMode)
        _excludeOffline = State(initialValue: base.excludeOffline)
    }

    private static func collectPredicates(from group: SmartRuleGroup, into output: inout [SmartRulePredicate]) {
        for child in group.children {
            switch child {
            case .predicate(let p):
                output.append(p)
            case .group(let nested):
                collectPredicates(from: nested, into: &output)
            }
        }
    }

    private static let supportedFields: [SmartRuleField] = [
        .title, .artist, .album, .albumArtist, .genre, .composer, .year,
        .rating, .playCount, .skipCount, .isLoved, .lastPlayed, .dateAdded,
        .duration, .format, .bitrate, .sampleRate, .bitDepth, .isLossless,
        .isHiRes, .isCompilation, .hasArtwork, .hasLyrics, .comment, .grouping,
        .filePath, .anyText
    ]

    private var draftPlaylist: SmartPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return SmartPlaylist(
            id: existing?.id ?? UUID(),
            name: trimmed.isEmpty ? "Untitled Smart Playlist" : trimmed,
            folderID: existing?.folderID,
            rootGroup: SmartRuleGroup(
                matchMode: matchMode,
                children: predicates.map { .predicate($0) }
            ),
            sortBy: sortBy,
            sortAscending: sortAscending,
            limit: limitEnabled ? SmartPlaylistLimit(amount: max(1, limitAmount), unit: limitUnit) : nil,
            wholeAlbumsMode: wholeAlbumsMode,
            excludeOffline: excludeOffline,
            dateCreated: existing?.dateCreated ?? Date(),
            dateModified: Date()
        )
    }

    private var liveMatchCount: Int {
        store.tracks(for: draftPlaylist).count
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Smart Playlist Name", text: $name)
                    Picker("Match", selection: $matchMode) {
                        Text("All rules").tag(RuleMatchMode.all)
                        Text("Any rule").tag(RuleMatchMode.any)
                    }
                }

                Section {
                    ForEach($predicates) { $predicate in
                        predicateEditorRow($predicate)
                    }
                    .onDelete { offsets in
                        for idx in offsets.sorted(by: >) where predicates.indices.contains(idx) {
                            predicates.remove(at: idx)
                        }
                    }

                    Button {
                        predicates.append(SmartRulePredicate(field: .artist, op: .contains, value: ""))
                    } label: {
                        Label("Add Rule", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Rules")
                } footer: {
                    Text("Matches \(MobileLibraryFormatting.songCountLabel(liveMatchCount)) in your library.")
                }

                Section("Ordering & Limits") {
                    Picker("Sort By", selection: $sortBy) {
                        ForEach(SmartSortField.allCases, id: \.self) { field in
                            Text(Self.sortFieldDisplayName(field)).tag(field)
                        }
                    }

                    Toggle("Ascending Order", isOn: $sortAscending)

                    Toggle("Limit Results", isOn: $limitEnabled)

                    if limitEnabled {
                        Stepper(value: $limitAmount, in: 1...5000, step: 5) {
                            Text("Limit: \(limitAmount)")
                                .monospacedDigit()
                        }

                        Picker("Unit", selection: $limitUnit) {
                            ForEach(SmartLimitUnit.allCases, id: \.self) { unit in
                                Text(Self.limitUnitDisplayName(unit)).tag(unit)
                            }
                        }
                    }

                    Toggle("Include whole albums", isOn: $wholeAlbumsMode)
                    Toggle("Only songs stored on this device", isOn: $excludeOffline)
                }
            }
            .navigationTitle(existing == nil ? "New Smart Playlist" : "Edit Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let playlistToSave = draftPlaylist
                        Task {
                            try? await store.upsertSmartPlaylist(playlistToSave)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Rule Row Editor

    @ViewBuilder
    private func predicateEditorRow(_ predicate: Binding<SmartRulePredicate>) -> some View {
        let field = predicate.wrappedValue.field
        let allowedOps = Self.operators(for: field)
        let ruleID = predicate.wrappedValue.id

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("Field", selection: Binding(
                    get: { predicate.wrappedValue.field },
                    set: { nextField in
                        predicate.wrappedValue.field = nextField
                        let ops = Self.operators(for: nextField)
                        if !ops.contains(predicate.wrappedValue.op), let first = ops.first {
                            predicate.wrappedValue.op = first
                        }
                        if Self.isBooleanField(nextField) {
                            predicate.wrappedValue.value = "true"
                        }
                    }
                )) {
                    ForEach(Self.supportedFields, id: \.self) { f in
                        Text(Self.fieldDisplayName(f)).tag(f)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minHeight: 44)
                .accessibilityLabel("Rule field")

                Picker("Condition", selection: predicate.op) {
                    ForEach(allowedOps, id: \.self) { op in
                        Text(Self.operatorDisplayName(op)).tag(op)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minHeight: 44)
                .accessibilityLabel("Rule condition")

                if horizontalSizeClass == .regular && Self.requiresValueInput(for: predicate.wrappedValue.op, field: field) {
                    ruleValueInputView(predicate: predicate, field: field)
                }

                Spacer(minLength: 4)

                if predicates.count > 1 {
                    Button(role: .destructive) {
                        predicates.removeAll { $0.id == ruleID }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove rule")
                }
            }

            if horizontalSizeClass != .regular && Self.requiresValueInput(for: predicate.wrappedValue.op, field: field) {
                ruleValueInputView(predicate: predicate, field: field)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func ruleValueInputView(predicate: Binding<SmartRulePredicate>, field: SmartRuleField) -> some View {
        if field == .rating {
            Picker("Stars", selection: Binding(
                get: {
                    MobileLibraryFormatting.stars(fromRating: Int(predicate.wrappedValue.value) ?? 0)
                },
                set: { stars in
                    predicate.wrappedValue.value = String(MobileLibraryFormatting.rawRating(fromStars: stars))
                }
            )) {
                ForEach(0...5, id: \.self) { stars in
                    Text(stars == 0 ? "Unrated" : "\(stars) \(stars == 1 ? "Star" : "Stars")").tag(stars)
                }
            }
        } else {
            TextField(Self.valuePlaceholder(for: field, op: predicate.wrappedValue.op), text: predicate.value)
                .textFieldStyle(.roundedBorder)
                .keyboardType(Self.isNumericOrDayField(field, op: predicate.wrappedValue.op) ? .numbersAndPunctuation : .default)

            if predicate.wrappedValue.op == .between {
                TextField("And", text: Binding(
                    get: { predicate.wrappedValue.secondaryValue ?? "" },
                    set: { predicate.wrappedValue.secondaryValue = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .keyboardType(Self.isNumericOrDayField(field, op: predicate.wrappedValue.op) ? .numbersAndPunctuation : .default)
            }
        }
    }

    // MARK: - Field & Operator Metadata

    private static func isBooleanField(_ field: SmartRuleField) -> Bool {
        switch field {
        case .isLoved, .isLossless, .isHiRes, .isOffline, .isCorrupt, .isCompilation, .hasArtwork, .hasLyrics, .hasReplayGain:
            return true
        default:
            return false
        }
    }

    private static func isDateField(_ field: SmartRuleField) -> Bool {
        field == .lastPlayed || field == .dateAdded || field == .dateModified
    }

    private static func isNumericField(_ field: SmartRuleField) -> Bool {
        switch field {
        case .year, .originalYear, .trackNumber, .discNumber, .bpm, .rating, .playCount, .skipCount,
             .duration, .bitrate, .sampleRate, .bitDepth, .artworkWidth, .dynamicRange:
            return true
        default:
            return false
        }
    }

    private static func isNumericOrDayField(_ field: SmartRuleField, op: SmartRuleOperator) -> Bool {
        isNumericField(field) || op == .inLastDays || op == .notInLastDays
    }

    private static func requiresValueInput(for op: SmartRuleOperator, field: SmartRuleField) -> Bool {
        switch op {
        case .isEmpty, .isNotEmpty, .isTrue, .isFalse:
            return false
        default:
            return !isBooleanField(field)
        }
    }

    private static func operators(for field: SmartRuleField) -> [SmartRuleOperator] {
        if isBooleanField(field) {
            return [.isTrue, .isFalse]
        }
        if isDateField(field) {
            return [.inLastDays, .notInLastDays, .greaterThan, .lessThan, .isEmpty, .isNotEmpty]
        }
        if isNumericField(field) {
            return [.equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between]
        }
        return [.contains, .notContains, .equals, .notEquals, .startsWith, .endsWith, .isEmpty, .isNotEmpty]
    }

    private static func valuePlaceholder(for field: SmartRuleField, op: SmartRuleOperator) -> String {
        if op == .inLastDays || op == .notInLastDays {
            return "Number of days (e.g. 30)"
        }
        if isDateField(field) {
            return "YYYY-MM-DD"
        }
        switch field {
        case .year: return "Year (e.g. 1995)"
        case .duration: return "Seconds (e.g. 180)"
        case .bitrate: return "kbps (e.g. 320)"
        case .sampleRate: return "Hz (e.g. 96000)"
        case .bitDepth: return "Bits (e.g. 24)"
        default: return "Value"
        }
    }

    private static func fieldDisplayName(_ field: SmartRuleField) -> String {
        switch field {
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
        case .trackNumber: return "Track Number"
        case .discNumber: return "Disc Number"
        case .bpm: return "BPM"
        case .rating: return "Rating"
        case .playCount: return "Play Count"
        case .skipCount: return "Skip Count"
        case .isLoved: return "Loved"
        case .lastPlayed: return "Last Played"
        case .dateAdded: return "Date Added"
        case .dateModified: return "Date Modified"
        case .duration: return "Duration"
        case .format: return "Format"
        case .bitrate: return "Bitrate"
        case .sampleRate: return "Sample Rate"
        case .bitDepth: return "Bit Depth"
        case .isLossless: return "Lossless"
        case .isHiRes: return "Hi-Res"
        case .isOffline: return "Offline"
        case .isCorrupt: return "Corrupt"
        case .isCompilation: return "Compilation"
        case .hasArtwork: return "Has Artwork"
        case .artworkWidth: return "Artwork Width"
        case .hasLyrics: return "Has Lyrics"
        case .hasReplayGain: return "Has ReplayGain"
        case .dynamicRange: return "Dynamic Range"
        case .integrity: return "Integrity"
        case .filePath: return "File Path"
        case .sourceID: return "Source ID"
        case .sourceName: return "Source Name"
        case .virtualTag: return "Virtual Tag"
        case .customField: return "Custom Field"
        case .anyText: return "Any Text"
        }
    }

    private static func operatorDisplayName(_ op: SmartRuleOperator) -> String {
        switch op {
        case .equals: return "is"
        case .notEquals: return "is not"
        case .contains: return "contains"
        case .notContains: return "does not contain"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        case .regexMatches: return "matches regex"
        case .regexNotMatches: return "does not match regex"
        case .greaterThan: return "is greater than"
        case .greaterThanOrEqual: return "is at least"
        case .lessThan: return "is less than"
        case .lessThanOrEqual: return "is at most"
        case .between: return "is between"
        case .inLastDays: return "in the last (days)"
        case .notInLastDays: return "not in the last (days)"
        case .isEmpty: return "is empty"
        case .isNotEmpty: return "is not empty"
        case .isTrue: return "is true"
        case .isFalse: return "is false"
        }
    }

    private static func sortFieldDisplayName(_ field: SmartSortField) -> String {
        switch field {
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

    private static func limitUnitDisplayName(_ unit: SmartLimitUnit) -> String {
        switch unit {
        case .tracks: return "Songs"
        case .albums: return "Albums"
        case .minutes: return "Minutes"
        case .megabytes: return "MB"
        case .gigabytes: return "GB"
        }
    }
}
