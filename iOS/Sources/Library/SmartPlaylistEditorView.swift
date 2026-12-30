import SonoKeepCore
import SwiftUI
import UIKit

/// Keep the original group hierarchy and identifiers, including rules synced from a Mac.
public struct SmartPlaylistEditorView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @FocusState private var limitFieldFocused: Bool
    private let isNew: Bool
    @State private var initial: SmartPlaylist
    @State private var draft: SmartPlaylist
    @State private var limitAmount: Int
    @State private var limitText: String
    @State private var limitUnit: SmartLimitUnit
    @State private var matchCount: Int?
    @State private var confirmDiscard = false
    @StateObject private var change = LibraryChange()

    public init(store: MobileLibraryStore, existing: SmartPlaylist?) {
        self.store = store
        self.isNew = existing == nil
        var base = existing ?? SmartPlaylist(
            name: "",
            rootGroup: SmartRuleGroup(
                children: [.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue, value: "true"))]
            )
        )
        base.rootGroup = SmartRuleRows.normalizedGroup(base.rootGroup)
        let amount = base.limit?.amount ?? 50
        _initial = State(initialValue: base)
        _draft = State(initialValue: base)
        _limitAmount = State(initialValue: amount)
        _limitText = State(initialValue: String(amount))
        _limitUnit = State(initialValue: base.limit?.unit ?? .tracks)
    }

    private var hasEdits: Bool { draft != initial }
    /// What is counted and saved.
    private var finished: SmartPlaylist {
        var playlist = draft
        playlist.rootGroup = SmartRuleRows.withoutTypedSpaces(draft.rootGroup, since: initial.rootGroup)
        return playlist
    }
    private var maxLimitAmount: Int { max(5000, initial.limit?.amount ?? 0) }
    private var rulesReadyForPreview: Bool { SmartRuleRows.canSave(draft.rootGroup) }
    private var isLimitValid: Bool {
        guard draft.limit != nil else { return true }
        guard let parsed = Int(limitText), parsed >= 1, parsed <= maxLimitAmount else { return false }
        return true
    }

    private var limitEnabled: Binding<Bool> {
        Binding(get: { draft.limit != nil }, set: { enabled in
            draft.limit = enabled ? SmartPlaylistLimit(amount: limitAmount, unit: limitUnit) : nil
        })
    }

    private struct PreviewRequest: Hashable {
        let group: SmartRuleGroup
        let limit: SmartPlaylistLimit?
        let sortBy: SmartSortField
        let ascending: Bool
        let wholeAlbums: Bool
        let excludeOffline: Bool
        let version: Int
        let isValid: Bool
    }

    private var previewRequest: PreviewRequest {
        PreviewRequest(
            group: finished.rootGroup,
            limit: draft.limit,
            sortBy: draft.sortBy,
            ascending: draft.sortAscending,
            wholeAlbums: draft.wholeAlbumsMode,
            excludeOffline: draft.excludeOffline,
            version: store.searchIndexVersion,
            isValid: rulesReadyForPreview
        )
    }

    public var body: some View {
        NavigationStack {
            MobileForm {
                Section("Details") {
                    TextField("Smart Playlist Name", text: $draft.name)
                }
                SmartRuleRows(group: $draft.rootGroup, depth: 0, onRemoveGroup: nil)
                Section {
                    if !rulesReadyForPreview {
                        Text("Finish incomplete rules to preview matches.")
                            .foregroundStyle(.secondary)
                    } else if let matchCount {
                        Text("Matches \(MobileLibraryFormatting.songCountLabel(matchCount)) in your library.")
                    } else {
                        ProgressView("Checking matches...")
                    }
                }
                orderAndLimits
            }
            .mobileGroupedListSurface()
            // Between Cancel and Save, "Neue intelligente Playlist" does not fit on an iPhone.
            .navigationTitle(isNew ? "Smart Playlist" : "Edit Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasEdits { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        limitFieldFocused = false
                        let playlist = finished
                        change.perform(String(localized: "Couldn't save this smart playlist")) {
                            try await store.upsertSmartPlaylist(playlist)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || !rulesReadyForPreview
                              || !isLimitValid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        // The bar stands above the keyboard of every field here, not only of the limit.
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .task(id: previewRequest) {
                guard previewRequest.isValid else {
                    matchCount = nil
                    return
                }
                matchCount = nil
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                let count = await store.smartPlaylistPreviewCount(finished)
                if !Task.isCancelled { matchCount = count }
            }
            .confirmationDialog("Discard your playlist changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .mobilePresentationSizingPage()
        .libraryChangeFeedback(change)
        .interactiveDismissDisabled(hasEdits || change.isWorking)
    }

    private var orderAndLimits: some View {
        Section("Ordering & Limits") {
            Picker("Sort By", selection: $draft.sortBy) {
                ForEach(SmartSortField.allCases, id: \.self) { field in
                    Text(SmartRuleRows.sortFieldDisplayName(field)).tag(field)
                }
            }
            if draft.sortBy != .random { Toggle("Ascending Order", isOn: $draft.sortAscending) }
            Toggle("Limit Results", isOn: limitEnabled)
            if draft.limit != nil {
                HStack(spacing: 12) {
                    Text("Limit")
                    TextField("50", text: Binding(
                        get: { limitText },
                        set: { raw in
                            let digits = raw.withPlainDigits.filter { $0.isASCII && $0.isNumber }
                            limitText = digits
                            if let parsed = Int(digits), parsed >= 1, parsed <= maxLimitAmount {
                                limitAmount = parsed
                                draft.limit?.amount = parsed
                            }
                        }
                    ))
                    .keyboardType(.numberPad)
                    .focused($limitFieldFocused)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .monospacedDigit()
                    .accessibilityLabel("Limit amount")

                    Spacer()

                    Stepper(value: $limitAmount, in: 1...maxLimitAmount) {
                        EmptyView()
                    }
                    .labelsHidden()
                    .onChange(of: limitAmount) { _, value in
                        draft.limit?.amount = value
                        if limitText != String(value) {
                            limitText = String(value)
                        }
                    }
                }
                if !isLimitValid {
                    Text("Enter a limit between 1 and \(maxLimitAmount).")
                        .font(.caption)
                        .foregroundStyle(palette.criticalColor)
                }
                Picker("Unit", selection: $limitUnit) {
                    ForEach(SmartLimitUnit.allCases, id: \.self) { unit in
                        Text(SmartRuleRows.limitUnitDisplayName(unit)).tag(unit)
                    }
                }
                .onChange(of: limitUnit) { _, value in draft.limit?.unit = value }
            }
            Toggle("Include Whole Albums", isOn: $draft.wholeAlbumsMode)
            Toggle("Only Songs Stored on This Device", isOn: $draft.excludeOffline)
        }
    }
}

struct SmartRuleRows: View {
    static let maxDepth = 4

    @Binding var group: SmartRuleGroup
    var depth: Int = 0
    var onRemoveGroup: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @State private var pendingGroupDeletionID: UUID?
    @State private var confirmingSelfRemove = false

    private static func makeLocalCalendarDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private static let integrityOptions: [(token: String, label: String)] = [
        ("suspect", String(localized: "Suspect (upsampled or from a lossy file)")),
        ("upsampled", String(localized: "Probably upsampled (any rate)")),
        ("fakehires", String(localized: "Probably not Hi-Res")),
        ("fakelossless", String(localized: "Probably from a lossy file")),
        ("lossy", String(localized: "Lossy")),
        ("hires", String(localized: "Hi-res content found")),
        ("lossless", String(localized: "No sign of lossy encoding")),
        ("verified", String(localized: "Hi-res content or no sign of lossy encoding")),
        ("inconclusive", String(localized: "Inconclusive")),
        ("unscanned", String(localized: "Unscanned"))
    ]

    private static let groupedFields: [(section: String, fields: [SmartRuleField])] = [
        (String(localized: "Library & Tags"), [
            .title, .artist, .album, .albumArtist, .genre, .year, .originalYear,
            .trackNumber, .discNumber, .bpm, .comment, .grouping, .recordLabel,
            .mood, .style, .isCompilation, .playlist, .anyText
        ]),
        (String(localized: "Classical & Credits"), [
            .composer, .work, .movement, .conductor, .performer
        ]),
        (String(localized: "Playback & Ratings"), [
            .rating, .isLoved, .isSkippedInAutomation, .playCount, .skipCount, .lastPlayed, .dateAdded, .dateModified, .duration
        ]),
        (String(localized: "Audio & Integrity"), [
            .format, .bitrate, .sampleRate, .bitDepth, .isLossless, .isHiRes,
            .hasReplayGain, .dynamicRange, .integrity, .hasArtwork, .artworkWidth, .hasLyrics
        ]),
        (String(localized: "Files & Custom"), [
            .filePath, .sourceName, .sourceID, .isOffline, .isCorrupt, .virtualTag, .customField
        ])
    ]

    /// Normalizes Mac-synced boolean `.equals`/`.notEquals` operators to `.isTrue`/`.isFalse`
    /// so every loaded rule maps cleanly onto the mobile editor controls.
    static func normalizedGroup(_ group: SmartRuleGroup) -> SmartRuleGroup {
        var copy = group
        copy.children = group.children.map { child in
            switch child {
            case .predicate(var pred):
                if isBooleanField(pred.field) {
                    let truthy = ["true", "yes", "1", "on"].contains(
                        pred.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    )
                    switch pred.op {
                    case .equals:
                        pred.op = truthy ? .isTrue : .isFalse
                        pred.value = truthy ? "true" : "false"
                    case .notEquals:
                        pred.op = truthy ? .isFalse : .isTrue
                        pred.value = truthy ? "false" : "true"
                    default:
                        break
                    }
                }
                return .predicate(pred)
            case .group(let nested):
                return .group(normalizedGroup(nested))
            }
        }
        return copy
    }

    /// The keyboard adds a space after a word it suggested, and "Artist contains Radiohead " finds nothing. Rules that
    /// were there before stay as they are, and so does "starts with The ", where the space is meant.
    static func withoutTypedSpaces(_ group: SmartRuleGroup, since old: SmartRuleGroup) -> SmartRuleGroup {
        func predicates(_ group: SmartRuleGroup) -> [SmartRulePredicate] {
            group.children.flatMap { child -> [SmartRulePredicate] in
                switch child {
                case .predicate(let rule): [rule]
                case .group(let nested): predicates(nested)
                }
            }
        }
        let known = Set(predicates(old))
        func cleaned(_ group: SmartRuleGroup) -> SmartRuleGroup {
            var copy = group
            copy.children = group.children.map { child in
                switch child {
                case .group(let nested):
                    return .group(cleaned(nested))
                case .predicate(var rule):
                    let ops: [SmartRuleOperator] = [.contains, .notContains, .equals, .notEquals, .endsWith]
                    if ops.contains(rule.op), !known.contains(rule) {
                        while rule.value.last?.isWhitespace == true { rule.value.removeLast() }
                    }
                    return .predicate(rule)
                }
            }
            return copy
        }
        return cleaned(group)
    }

    static func canSave(_ group: SmartRuleGroup) -> Bool {
        group.children.allSatisfy { child in
            switch child {
            case .predicate(let rule): return issue(for: rule) == nil
            case .group(let nested): return !nested.children.isEmpty && canSave(nested)
            }
        }
    }

    private static func parseCalendarDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = makeLocalCalendarDateFormatter().date(from: trimmed) {
            return exact
        }
        if let iso = iso8601Formatter.date(from: trimmed) {
            return iso
        }
        // Accept Mac-synced Unix epoch timestamps while rejecting bare day counts ("30") or years ("2024").
        if let epoch = Double(trimmed), epoch.isFinite, abs(epoch) >= 100_000 {
            return Date(timeIntervalSince1970: epoch)
        }
        return nil
    }

    private static func formatCalendarDate(_ date: Date) -> String {
        makeLocalCalendarDateFormatter().string(from: date)
    }

    private static func issue(for rule: SmartRulePredicate) -> String? {
        if rule.field == .customField || rule.field == .virtualTag {
            if (rule.fieldKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(localized: "Enter a field key.")
            }
        }
        guard requiresValueInput(for: rule.op, field: rule.field) else { return nil }
        let raw = rule.op == .between ? [rule.value, rule.secondaryValue ?? ""] : [rule.value]
        for value in raw.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if value.isEmpty { return rule.op == .between ? String(localized: "Enter both ends of the range.") : String(localized: "Enter a value.") }
            if isNumericOrDayField(rule.field, op: rule.op) {
                guard let number = Double(value), number.isFinite else { return String(localized: "Enter a number.") }
                if (rule.op == .inLastDays || rule.op == .notInLastDays) && number < 0 {
                    return String(localized: "Enter a positive number of days.")
                }
            } else if isDateField(rule.field) {
                if parseCalendarDate(value) == nil {
                    return String(localized: "Use a date like 2024-03-25.")
                }
            } else if rule.op == .regexMatches || rule.op == .regexNotMatches {
                if (try? NSRegularExpression(pattern: rule.value)) == nil { return String(localized: "Check the regular expression.") }
            }
        }
        return nil
    }

    private func requiresConfirmationToDelete(_ nested: SmartRuleGroup) -> Bool {
        nested.children.count > 1 || nested.children.contains { node in
            if case .group = node { return true }
            return false
        }
    }

    var body: some View {
        Section {
            Picker("Match", selection: $group.matchMode) {
                Text("All rules").tag(RuleMatchMode.all)
                Text("Any rule").tag(RuleMatchMode.any)
                Text("None (NOT)").tag(RuleMatchMode.none)
            }
            ForEach(group.children) { node in
                switch node {
                case .predicate(let rule):
                    predicateEditorRow(predicateBinding(rule))
                case .group(let nested):
                    NavigationLink {
                        NestedSmartRuleGroupView(
                            group: groupBinding(nested),
                            depth: depth + 1
                        ) {
                            group.children.removeAll { $0.id == nested.id }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(
                                nested.matchMode == .all ? "Match All" : (nested.matchMode == .any ? "Match Any" : "Match None (NOT)"),
                                systemImage: "list.bullet.indent"
                            )
                            Text(groupSummary(nested))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if nested.children.isEmpty || !Self.canSave(nested) {
                                Text("Finish this group before saving.")
                                    .font(.caption)
                                    .foregroundStyle(palette.criticalColor)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                }
            }
            .onDelete { offsets in
                for index in offsets.sorted(by: >) where group.children.indices.contains(index) {
                    let child = group.children[index]
                    if case .group(let nested) = child, requiresConfirmationToDelete(nested) {
                        pendingGroupDeletionID = nested.id
                    } else {
                        group.children.remove(at: index)
                    }
                }
            }
            Button {
                group.children.append(.predicate(SmartRulePredicate(field: .artist, op: .contains)))
            } label: {
                Label("Add Rule", systemImage: "plus.circle")
            }
            .mobilePointerHover(.highlight)

            if depth < Self.maxDepth {
                Button {
                    let mode: RuleMatchMode = group.matchMode == .all ? .any : .all
                    group.children.append(.group(SmartRuleGroup(matchMode: mode, children: [
                        .predicate(SmartRulePredicate(field: .artist, op: .contains))
                    ])))
                } label: {
                    Label("Add Group", systemImage: "folder.badge.plus")
                }
                .mobilePointerHover(.highlight)
            }
        } header: {
            Text(depth == 0 ? "Rules" : "Group Rules (Level \(depth + 1))")
        } footer: {
            if group.children.isEmpty {
                if depth == 0 {
                    Text("With no rules, every eligible song matches.")
                } else {
                    Text("Add at least one rule, or remove this group before saving.")
                        .foregroundStyle(palette.criticalColor)
                }
            } else if depth >= Self.maxDepth {
                Text("Maximum group nesting depth reached. Swipe left to remove a rule.")
            } else {
                Text("Group rules to combine all and any conditions. Swipe left to remove a rule or group.")
            }
        }
        .confirmationDialog(
            "Remove this rule group?",
            isPresented: Binding(
                get: { pendingGroupDeletionID != nil },
                set: { if !$0 { pendingGroupDeletionID = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let id = pendingGroupDeletionID {
                Button("Remove Group", role: .destructive) {
                    group.children.removeAll { $0.id == id }
                    pendingGroupDeletionID = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingGroupDeletionID = nil
            }
        } message: {
            Text("This removes all rules inside this group.")
        }

        if depth > 0, let onRemoveGroup {
            Section {
                Button(role: .destructive) {
                    if requiresConfirmationToDelete(group) {
                        confirmingSelfRemove = true
                    } else {
                        onRemoveGroup()
                    }
                } label: {
                    Label("Remove Group", systemImage: "trash")
                        .foregroundStyle(palette.criticalColor)
                }
                .mobilePointerHover(.highlight)
                .confirmationDialog(
                    "Remove this rule group?",
                    isPresented: $confirmingSelfRemove,
                    titleVisibility: .visible
                ) {
                    Button("Remove Group", role: .destructive) {
                        onRemoveGroup()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes all rules inside this group.")
                }
            }
        }
    }

    private func groupSummary(_ nested: SmartRuleGroup) -> String {
        if nested.children.isEmpty {
            return String(localized: "Empty group")
        }
        return nested.children.map { child in
            switch child {
            case .group: return String(localized: "Rule group")
            case .predicate(let p): return Self.fieldDisplayName(p.field)
            }
        }.joined(separator: " · ")
    }

    private func predicateBinding(_ rule: SmartRulePredicate) -> Binding<SmartRulePredicate> {
        Binding(get: {
            guard case .predicate(let current)? = group.children.first(where: { $0.id == rule.id }) else { return rule }
            return current
        }, set: { updated in
            guard let index = group.children.firstIndex(where: { $0.id == rule.id }) else { return }
            group.children[index] = .predicate(updated)
        })
    }

    private func groupBinding(_ nested: SmartRuleGroup) -> Binding<SmartRuleGroup> {
        Binding(get: {
            guard case .group(let current)? = group.children.first(where: { $0.id == nested.id }) else { return nested }
            return current
        }, set: { updated in
            guard let index = group.children.firstIndex(where: { $0.id == nested.id }) else { return }
            group.children[index] = .group(updated)
        })
    }

    // MARK: - Rule Row Editor

    /// The rule for another field, with values that fit it.
    static func rule(_ rule: SmartRulePredicate, asking field: SmartRuleField) -> SmartRulePredicate {
        var next = rule
        next.field = field
        next.fieldKey = nil
        next.secondaryValue = nil
        let ops = operators(for: field)
        if !ops.contains(next.op), let first = ops.first { next.op = first }
        if isBooleanField(field) {
            next.value = "true"
        } else if field == .rating {
            next.value = "0"
        } else if field == .integrity {
            next.value = "suspect"
        } else if isDateField(field) {
            let isRelative = next.op == .inLastDays || next.op == .notInLastDays
            next.value = isRelative ? "30" : formatCalendarDate(Date())
            // The page shows today for an empty end of the range, so the rule has to say it too.
            if next.op == .between { next.secondaryValue = next.value }
        } else {
            next.value = ""
        }
        return next
    }

    private func fieldPicker(for predicate: Binding<SmartRulePredicate>) -> some View {
        Picker("Field", selection: Binding(
            get: { predicate.wrappedValue.field },
            set: { nextField in
                guard nextField != predicate.wrappedValue.field else { return }
                predicate.wrappedValue = Self.rule(predicate.wrappedValue, asking: nextField)
            }
        )) {
            ForEach(Self.groupedFields, id: \.section) { group in
                Section(group.section) {
                    ForEach(group.fields, id: \.self) { f in
                        Text(Self.fieldDisplayName(f)).tag(f)
                    }
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minHeight: 44)
        .accessibilityLabel("Rule field")
    }

    private func conditionPicker(
        for predicate: Binding<SmartRulePredicate>,
        field: SmartRuleField,
        allowedOps: [SmartRuleOperator]
    ) -> some View {
        Picker("Condition", selection: Binding(
            get: { predicate.wrappedValue.op },
            set: { nextOp in
                let oldOp = predicate.wrappedValue.op
                guard nextOp != oldOp else { return }
                predicate.wrappedValue.op = nextOp

                if oldOp == .between && nextOp != .between {
                    predicate.wrappedValue.secondaryValue = nil
                }

                if Self.isDateField(field) {
                    let wasRelative = (oldOp == .inLastDays || oldOp == .notInLastDays)
                    let isRelative = (nextOp == .inLastDays || nextOp == .notInLastDays)
                    if wasRelative != isRelative {
                        predicate.wrappedValue.value = isRelative ? "30" : Self.formatCalendarDate(Date())
                        predicate.wrappedValue.secondaryValue = nil
                    } else if !isRelative && Self.requiresValueInput(for: nextOp, field: field) {
                        if Self.parseCalendarDate(predicate.wrappedValue.value) == nil {
                            predicate.wrappedValue.value = Self.formatCalendarDate(Date())
                        }
                        if nextOp == .between && Self.parseCalendarDate(predicate.wrappedValue.secondaryValue ?? "") == nil {
                            predicate.wrappedValue.secondaryValue = Self.formatCalendarDate(Date())
                        }
                    }
                } else if field == .integrity && Self.requiresValueInput(for: nextOp, field: field) {
                    if predicate.wrappedValue.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        predicate.wrappedValue.value = "suspect"
                    }
                }
            }
        )) {
            ForEach(allowedOps, id: \.self) { op in
                Text(Self.operatorDisplayName(op)).tag(op)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minHeight: 44)
        .accessibilityLabel("Rule condition")
    }

    @ViewBuilder
    private func predicateEditorRow(_ predicate: Binding<SmartRulePredicate>) -> some View {
        let field = predicate.wrappedValue.field
        let ops = Self.operators(for: field)
        let allowedOps = ops.contains(predicate.wrappedValue.op) ? ops : ops + [predicate.wrappedValue.op]
        let ruleID = predicate.wrappedValue.id

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 4) {
                            fieldPicker(for: predicate)
                            conditionPicker(for: predicate, field: field, allowedOps: allowedOps)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        fieldPicker(for: predicate)
                        conditionPicker(for: predicate, field: field, allowedOps: allowedOps)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !group.children.isEmpty {
                    Button(role: .destructive) {
                        group.children.removeAll { $0.id == ruleID }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(palette.criticalColor)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Remove rule")
                }
            }

            if field == .virtualTag || field == .customField {
                TextField("Field key", text: Binding(
                    get: { predicate.wrappedValue.fieldKey ?? "" },
                    set: { predicate.wrappedValue.fieldKey = $0 }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            if Self.requiresValueInput(for: predicate.wrappedValue.op, field: field) {
                ruleValueInputView(predicate: predicate, field: field)
            }
            if let issue = Self.issue(for: predicate.wrappedValue) {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(palette.criticalColor)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func ruleValueInputView(predicate: Binding<SmartRulePredicate>, field: SmartRuleField) -> some View {
        if field == .rating {
            ratingInput(String(localized: "Stars"), selection: predicate.value)
            if predicate.wrappedValue.op == .between {
                ratingInput(String(localized: "Through"), selection: Binding(
                    get: { predicate.wrappedValue.secondaryValue ?? "" },
                    set: { predicate.wrappedValue.secondaryValue = $0 }
                ))
            }
        } else if field == .integrity {
            integrityPicker(selection: predicate.value)
        } else if Self.isDateField(field) && predicate.wrappedValue.op != .inLastDays && predicate.wrappedValue.op != .notInLastDays {
            calendarDatePicker(
                label: predicate.wrappedValue.op == .between ? String(localized: "From") : String(localized: "Date"),
                value: predicate.value
            )
            if predicate.wrappedValue.op == .between {
                calendarDatePicker(
                    label: String(localized: "To"),
                    value: Binding(
                        get: { predicate.wrappedValue.secondaryValue ?? "" },
                        set: { predicate.wrappedValue.secondaryValue = $0 }
                    )
                )
            }
        } else {
            let isNumber = Self.isNumericOrDayField(field, op: predicate.wrappedValue.op)
            TextField(Self.valuePlaceholder(for: field, op: predicate.wrappedValue.op), text: Binding(
                get: { predicate.wrappedValue.value },
                set: { predicate.wrappedValue.value = isNumber ? $0.asStoredNumber() : $0 }
            ))
                .textFieldStyle(.roundedBorder)
                .keyboardType(isNumber ? .numbersAndPunctuation : .default)

            if predicate.wrappedValue.op == .between {
                TextField("And", text: Binding(
                    get: { predicate.wrappedValue.secondaryValue ?? "" },
                    set: { predicate.wrappedValue.secondaryValue = isNumber ? $0.asStoredNumber() : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .keyboardType(isNumber ? .numbersAndPunctuation : .default)
            }
        }
    }

    private func calendarDatePicker(label: String, value: Binding<String>) -> some View {
        let parsed = Self.parseCalendarDate(value.wrappedValue) ?? Date()
        return DatePicker(
            label,
            selection: Binding(
                get: { parsed },
                set: { newDate in
                    value.wrappedValue = Self.formatCalendarDate(newDate)
                }
            ),
            displayedComponents: .date
        )
    }

    private func integrityPicker(selection: Binding<String>) -> some View {
        let currentRaw = selection.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownTokens = Self.integrityOptions.map(\.token)
        return Picker("Verdict", selection: selection) {
            if !currentRaw.isEmpty && !knownTokens.contains(currentRaw.lowercased()) {
                Text(currentRaw).tag(currentRaw)
            }
            ForEach(Self.integrityOptions, id: \.token) { option in
                Text(option.label).tag(option.token)
            }
        }
        .pickerStyle(.menu)
        .onAppear {
            if currentRaw.isEmpty {
                selection.wrappedValue = "suspect"
            }
        }
    }

    private func ratingInput(_ label: String, selection: Binding<String>) -> some View {
        let parsedStars: Int = {
            let trimmed = selection.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let numeric = Double(trimmed), numeric.isFinite else { return -1 }
            return MobileLibraryFormatting.stars(fromRating: Int(clamped: numeric.rounded()))
        }()
        return Picker(label, selection: Binding(
            get: { parsedStars },
            set: { selection.wrappedValue = String(MobileLibraryFormatting.rawRating(fromStars: $0)) }
        )) {
            if parsedStars < 0 { Text("Choose rating").tag(-1) }
            ForEach(0...5, id: \.self) { stars in
                Text(stars == 0 ? String(localized: "Unrated") : countText(stars, "Star")).tag(stars)
            }
        }
    }

    // MARK: - Field & Operator Metadata

    private static func isBooleanField(_ field: SmartRuleField) -> Bool {
        switch field {
        case .isLoved, .isSkippedInAutomation, .isLossless, .isHiRes, .isOffline, .isCorrupt, .isCompilation, .hasArtwork, .hasLyrics, .hasReplayGain:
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
        if field == .integrity {
            return [.equals, .notEquals, .isEmpty, .isNotEmpty]
        }
        if isDateField(field) {
            return [.inLastDays, .notInLastDays, .greaterThan, .lessThan, .between, .isEmpty, .isNotEmpty]
        }
        if isNumericField(field) {
            return [.equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between, .isEmpty, .isNotEmpty]
        }
        return [.contains, .notContains, .equals, .notEquals, .startsWith, .endsWith, .isEmpty, .isNotEmpty, .regexMatches, .regexNotMatches]
    }

    private static func valuePlaceholder(for field: SmartRuleField, op: SmartRuleOperator) -> String {
        if op == .inLastDays || op == .notInLastDays {
            return String(localized: "Number of days (e.g. 30)")
        }
        if isDateField(field) {
            return String(localized: "YYYY-MM-DD")
        }
        switch field {
        case .year: return String(localized: "Year (e.g. 1995)")
        case .duration: return String(localized: "Seconds (e.g. 180)")
        case .bitrate: return String(localized: "kbps (e.g. 320)")
        case .sampleRate: return String(localized: "Hz (e.g. 96000)")
        case .bitDepth: return String(localized: "Bits (e.g. 24)")
        case .playlist: return String(localized: "Playlist name")
        default: return String(localized: "Value")
        }
    }

    private static func fieldDisplayName(_ field: SmartRuleField) -> String {
        switch field {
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
        case .trackNumber: return String(localized: "Track Number")
        case .discNumber: return String(localized: "Disc Number")
        case .bpm: return String(localized: "BPM")
        case .rating: return String(localized: "Rating")
        case .playCount: return String(localized: "Play Count")
        case .skipCount: return String(localized: "Skip Count")
        case .isLoved: return String(localized: "Loved")
        case .isSkippedInAutomation: return String(localized: "Skipped in Automation")
        case .lastPlayed: return String(localized: "Last Played")
        case .dateAdded: return String(localized: "Date Added")
        case .dateModified: return String(localized: "Date Modified")
        case .duration: return String(localized: "Duration")
        case .format: return String(localized: "Format")
        case .bitrate: return String(localized: "Bitrate")
        case .sampleRate: return String(localized: "Sample Rate")
        case .bitDepth: return String(localized: "Bit Depth")
        case .isLossless: return String(localized: "Lossless")
        case .isHiRes: return String(localized: "Hi-Res")
        case .isOffline: return String(localized: "Offline")
        case .isCorrupt: return String(localized: "Corrupt")
        case .isCompilation: return String(localized: "Compilation")
        case .hasArtwork: return String(localized: "Has Artwork")
        case .artworkWidth: return String(localized: "Artwork Width")
        case .hasLyrics: return String(localized: "Has Lyrics")
        case .hasReplayGain: return String(localized: "Has ReplayGain")
        case .dynamicRange: return String(localized: "Dynamic Range")
        case .integrity: return String(localized: "Integrity")
        case .filePath: return String(localized: "File Path")
        case .sourceID: return String(localized: "Source ID")
        case .sourceName: return String(localized: "Source Name")
        case .virtualTag: return String(localized: "Virtual Tag")
        case .customField: return String(localized: "Custom Field")
        case .playlist: return String(localized: "Playlist")
        case .anyText: return String(localized: "Any Text")
        }
    }

    private static func operatorDisplayName(_ op: SmartRuleOperator) -> String {
        switch op {
        case .equals: return String(localized: "is")
        case .notEquals: return String(localized: "is not")
        case .contains: return String(localized: "contains")
        case .notContains: return String(localized: "does not contain")
        case .startsWith: return String(localized: "starts with")
        case .endsWith: return String(localized: "ends with")
        case .regexMatches: return String(localized: "matches regex")
        case .regexNotMatches: return String(localized: "does not match regex")
        case .greaterThan: return String(localized: "is greater than")
        case .greaterThanOrEqual: return String(localized: "is at least")
        case .lessThan: return String(localized: "is less than")
        case .lessThanOrEqual: return String(localized: "is at most")
        case .between: return String(localized: "is between")
        case .inLastDays: return String(localized: "in the last (days)")
        case .notInLastDays: return String(localized: "not in the last (days)")
        case .isEmpty: return String(localized: "is empty")
        case .isNotEmpty: return String(localized: "is not empty")
        case .isTrue: return String(localized: "is true")
        case .isFalse: return String(localized: "is false")
        }
    }

    static func sortFieldDisplayName(_ field: SmartSortField) -> String {
        switch field {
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

    static func limitUnitDisplayName(_ unit: SmartLimitUnit) -> String {
        switch unit {
        case .tracks: return String(localized: "Songs")
        case .albums: return String(localized: "Albums")
        case .minutes: return String(localized: "Minutes")
        case .megabytes: return String(localized: "MB")
        case .gigabytes: return String(localized: "GB")
        }
    }
}

private struct NestedSmartRuleGroupView: View {
    @Binding var group: SmartRuleGroup
    let depth: Int
    let onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MobileForm {
            SmartRuleRows(group: $group, depth: depth) {
                onRemove()
                dismiss()
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Rule Group (Level \(depth + 1))")
        .navigationBarTitleDisplayMode(.inline)
    }
}
