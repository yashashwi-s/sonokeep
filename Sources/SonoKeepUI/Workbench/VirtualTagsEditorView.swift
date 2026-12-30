import Foundation
import SwiftUI
import SonoKeepCore

public struct VirtualTagsEditorView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var selectedTagID: UUID?
    @State private var editID: UUID = UUID()
    @State private var editKey: String = ""
    @State private var editDisplayName: String = ""
    @State private var editDescription: String = ""
    @State private var editExpression: String = ""
    @State private var editIsBuiltIn: Bool = false
    @State private var searchText: String = ""
    @State private var confirmDeleteTag: Bool = false
    /// The editor as it was when the tag was opened or saved.
    @State private var unchanged: VirtualTagDefinition?
    /// What the user wanted when the editor still held changes.
    @State private var afterDiscarding: (() -> Void)?

    public init() {}

    private var edited: VirtualTagDefinition {
        VirtualTagDefinition(
            id: editID, key: editKey, displayName: editDisplayName, expression: editExpression,
            isBuiltIn: editIsBuiltIn, description: editDescription
        )
    }

    private var hasUnsavedChanges: Bool { unchanged.map { $0 != edited } ?? false }

    private func discardingChanges(_ next: @escaping () -> Void) {
        if hasUnsavedChanges { afterDiscarding = next } else { next() }
    }

    private var filteredTags: [VirtualTagDefinition] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.virtualTags }
        return appState.virtualTags.filter {
            $0.displayName.lowercased().contains(q)
                || $0.key.lowercased().contains(q)
                || $0.description.lowercased().contains(q)
        }
    }

    private var previewTracks: [Track] {
        let selected = appState.selectedTracks
        if !selected.isEmpty {
            return Array(selected.prefix(5))
        }
        let pool = appState.displayedTracks.isEmpty ? appState.allTracks : appState.displayedTracks
        return Array(pool.prefix(5))
    }

    private var sanitizedKey: String {
        editKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9_]"#, with: "_", options: .regularExpression)
    }

    private let functionReferenceChips: [(label: String, snippet: String, help: String)] = [
        ("if", #"if(cond, "Yes", "No")"#, String(localized: "Conditional: if(condition, thenValue, elseValue)")),
        ("coalesce", #"coalesce(album_artist, artist, "Unknown")"#, String(localized: "First non-empty argument")),
        ("concat", #"concat(artist, " · ", title)"#, String(localized: "Concatenate values")),
        ("floor", #"floor(year / 10) * 10"#, String(localized: "Round down to integer")),
        ("regex", #"regex(title, "\\(([^)]+)\\)", 1)"#, String(localized: "Regex match or capture group")),
        ("custom", #"custom("EDITION")"#, String(localized: "Read custom tag field")),
        ("lower", #"lower(genre)"#, String(localized: "Lowercase string")),
        ("upper", #"upper(format)"#, String(localized: "Uppercase string")),
        ("replace", #"replace(title, " - ", ": ")"#, String(localized: "Replace substrings")),
        ("split", #"split(genre, "; ", 0)"#, String(localized: "Split by delimiter and pick index")),
        ("contains", #"contains(title, "Live")"#, String(localized: "Substring check"))
    ]

    private let fieldIdentifierChips: [String] = [
        "title", "artist", "album", "album_artist", "genre",
        "composer", "work", "movement", "conductor",
        "year", "bpm", "rating", "play_count", "duration",
        "format", "sample_rate", "bit_depth", "bitrate",
        "is_hires", "is_lossless", "is_dsd", "is_loved",
        "has_artwork", "has_lyrics", "record_label"
    ]

    public var body: some View {
        let validation = VirtualTagEngine.shared.validate(expression: editExpression)
        let isValid: Bool = {
            if case .success = validation { return true }
            return false
        }()
        let errorMsg: String? = {
            if case .failure(let err) = validation { return err.localizedDescription }
            return nil
        }()

        VStack(spacing: 0) {
            HStack {
                Text("Virtual Tags")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("New Virtual Tag") {
                    discardingChanges { beginNewVirtualTag() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surface)

            Divider()

            HSplitView {
                // Left Pane: Built-in & Custom List
                VStack(spacing: 0) {
                    TextField("Filter…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .padding(8)

                    Divider()

                    List(selection: $selectedTagID) {
                        Section("Built-In") {
                            ForEach(filteredTags.filter(\.isBuiltIn)) { tag in
                                virtualTagListRow(tag).tag(tag.id)
                            }
                        }

                        let customs = filteredTags.filter { !$0.isBuiltIn }
                        Section("Custom (\(customs.count))") {
                            if customs.isEmpty {
                                Text("No custom tags")
                                    .font(.caption)
                                    .foregroundStyle(palette.tertiaryInk)
                            } else {
                                ForEach(customs) { tag in
                                    virtualTagListRow(tag).tag(tag.id)
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                }
                .frame(minWidth: 210, idealWidth: 240, maxWidth: 300)

                // Right Pane: Editor & Live Preview
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        metadataFieldsCard
                        formulaEditorCard(isValid: isValid, errorMsg: errorMsg)
                        liveOutputPreviewCard
                    }
                    .padding(12)
                }
                .frame(minWidth: 440)
            }
        }
        .background(palette.background)
        .confirmationDialog(
            "Delete virtual tag \"\(editDisplayName.isEmpty ? sanitizedKey : editDisplayName)\"?",
            isPresented: $confirmDeleteTag,
            titleVisibility: .visible
        ) {
            Button("Delete Virtual Tag", role: .destructive) {
                Task { await deleteCurrentVirtualTag() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any Smart Playlists or table columns referencing v:\(sanitizedKey) will stop matching this virtual tag.")
        }
        .alert("Discard Unsaved Changes?", isPresented: Binding(
            get: { afterDiscarding != nil }, set: { if !$0 { afterDiscarding = nil } }
        )) {
            Button("Cancel", role: .cancel) { afterDiscarding = nil }
            Button("Discard Changes", role: .destructive) {
                let next = afterDiscarding
                afterDiscarding = nil
                next?()
            }
        }
        .onAppear {
            if let draft = appState.virtualTagDraft {
                appState.virtualTagDraft = nil
                if appState.virtualTags.contains(where: { $0.id == draft.edited.id }) { selectedTagID = draft.edited.id }
                loadIntoEditor(draft.edited)
                unchanged = draft.unchanged
            } else if selectedTagID == nil, let first = appState.virtualTags.first {
                selectedTagID = first.id
                loadIntoEditor(first)
            }
        }
        .onChange(of: hasUnsavedChanges, initial: true) { _, unsaved in appState.setUnsavedInput(unsaved, on: .virtualTags) }
        .onDisappear {
            guard appState.pagesWithUnsavedInput.remove(.virtualTags) != nil, let unchanged else { return }
            appState.virtualTagDraft = VirtualTagDraft(unchanged: unchanged, edited: edited)
        }
        .onChange(of: selectedTagID) { oldID, newID in
            // The one in the editor, too, when the list goes back to it below.
            guard let id = newID, id != editID, let tag = appState.virtualTags.first(where: { $0.id == id }) else { return }
            guard hasUnsavedChanges else { return loadIntoEditor(tag) }
            selectedTagID = oldID == editID ? oldID : nil
            afterDiscarding = {
                loadIntoEditor(tag)
                selectedTagID = tag.id
            }
        }
    }

    private func virtualTagListRow(_ tag: VirtualTagDefinition) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(tag.displayName)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text("v:\(tag.key)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var metadataFieldsCard: some View {
        WorkbenchCard(
            title: editIsBuiltIn ? String(localized: "Definition (Built-In, Read-Only)") : String(localized: "Definition")
        ) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Key:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("e.g. audiophile_badge", text: $editKey)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                            .disabled(editIsBuiltIn)
                        if !sanitizedKey.isEmpty {
                            Text("v:\(sanitizedKey):…")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                GridRow {
                    Text("Name:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Display Name", text: $editDisplayName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .disabled(editIsBuiltIn)
                }
                GridRow {
                    Text("Description:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Optional note", text: $editDescription)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .disabled(editIsBuiltIn)
                }
            }
        }
    }

    private func formulaEditorCard(isValid: Bool, errorMsg: String?) -> some View {
        WorkbenchCard(title: String(localized: "Expression")) {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $editExpression)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 76, maxHeight: 130)
                    .padding(4)
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(isValid ? palette.hairline : palette.criticalTextColor.opacity(0.65), lineWidth: SKTokens.hairlineWidth())
                    )
                    .accessibilityLabel("Virtual tag expression")
                    .disabled(editIsBuiltIn)

                HStack(spacing: 6) {
                    Text(isValid ? String(localized: "Syntax valid") : (errorMsg ?? String(localized: "Invalid expression")))
                        .font(.caption2)
                        .foregroundStyle(isValid ? palette.secondaryInk : palette.criticalTextColor)
                    Spacer()
                }

                // Functions
                Text("Functions")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryInk)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(functionReferenceChips, id: \.label) { chip in
                        Button {
                            guard !editIsBuiltIn else { return }
                            editExpression = editExpression.isEmpty ? chip.snippet : "\(editExpression) \(chip.snippet)"
                        } label: {
                            Text("\(chip.label)()")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity)
                                .background(palette.background)
                                .overlay(
                                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                                )
                        }
                        .buttonStyle(.plain)
                        .help(chip.help)
                        .disabled(editIsBuiltIn)
                    }
                }

                // Track Fields
                Text("Fields")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryInk)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(fieldIdentifierChips, id: \.self) { ident in
                        Button {
                            guard !editIsBuiltIn else { return }
                            editExpression = editExpression.isEmpty ? ident : "\(editExpression) \(ident)"
                        } label: {
                            Text(ident)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity)
                                .background(palette.ink.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(editIsBuiltIn)
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    if editIsBuiltIn {
                        Button("Clone as Custom") {
                            cloneCurrentAsCustom()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                    } else {
                        Button("Save") {
                            Task { await saveCurrentVirtualTag(isValid: isValid) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(!isValid || sanitizedKey.isEmpty || editDisplayName.trimmingCharacters(in: .whitespaces).isEmpty)

                        if appState.virtualTags.contains(where: { $0.id == editID && !$0.isBuiltIn }) {
                            Button("Delete…", role: .destructive) {
                                confirmDeleteTag = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private var liveOutputPreviewCard: some View {
        WorkbenchCard(title: String(localized: "Live Output (\(countText(previewTracks.count, "track")))")) {
            if previewTracks.isEmpty {
                Text("No tracks loaded.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            } else {
                VStack(spacing: 0) {
                    ForEach(previewTracks) { track in
                        let output: (text: String, isError: Bool) = {
                            do {
                                let val = try VirtualTagEngine.shared.evaluate(expression: editExpression, for: track)
                                return (val, false)
                            } catch {
                                return (error.localizedDescription, true)
                            }
                        }()

                        HStack(spacing: 8) {
                            Text(track.displayTitle)
                                .font(.caption)
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(track.artistDisplay)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                            Spacer()
                            Text(output.text.isEmpty ? String(localized: "(empty)") : output.text)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(output.isError ? palette.criticalTextColor : (output.text.isEmpty ? palette.tertiaryInk : palette.ink))
                                .lineLimit(1)
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func loadIntoEditor(_ def: VirtualTagDefinition) {
        editID = def.id
        editKey = def.key
        editDisplayName = def.displayName
        editDescription = def.description
        editExpression = def.expression
        editIsBuiltIn = def.isBuiltIn
        unchanged = def
    }

    private func beginNewVirtualTag() {
        selectedTagID = nil
        editID = UUID()
        editKey = freeVirtualTagKey("custom_tag", for: editID, among: appState.virtualTags)
        editDisplayName = String(localized: "Custom Tag")
        editDescription = ""
        editExpression = #"if(is_hires, concat("Hi-Res ", format), format)"#
        editIsBuiltIn = false
        unchanged = edited
    }

    private func cloneCurrentAsCustom() {
        selectedTagID = nil
        editID = UUID()
        editKey = freeVirtualTagKey("\(sanitizedKey)_custom", for: editID, among: appState.virtualTags)
        editDisplayName = String(localized: "\(editDisplayName) (Custom)")
        editIsBuiltIn = false
        unchanged = edited
    }

    private func saveCurrentVirtualTag(isValid: Bool) async {
        guard isValid, !sanitizedKey.isEmpty else { return }
        var typed = edited
        let def = VirtualTagDefinition(
            id: editID,
            key: freeVirtualTagKey(sanitizedKey, for: editID, among: appState.virtualTags),
            displayName: editDisplayName.trimmingCharacters(in: .whitespacesAndNewlines),
            expression: editExpression.trimmingCharacters(in: .whitespacesAndNewlines),
            isBuiltIn: false,
            description: editDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard await appState.upsertVirtualTag(def) else { return }
        guard appState.virtualTags.contains(where: { $0.id == def.id && $0.key == def.key }) else {
            appState.showToast(String(localized: "Save Failed"), isError: true)
            return
        }
        // More can have been typed while it was saved.
        if editID == def.id {
            editKey = def.key
            typed.key = def.key
            unchanged = typed
            selectedTagID = def.id
        }
        appState.showToast(String(localized: "Virtual Tag Saved"), detail: "\(def.displayName) (v:\(def.key))")
    }

    private func deleteCurrentVirtualTag() async {
        guard !editIsBuiltIn else { return }
        let idToDelete = editID
        guard await appState.deleteVirtualTag(id: idToDelete) else { return }
        if let first = appState.virtualTags.first {
            selectedTagID = first.id
            loadIntoEditor(first)
        }
        appState.showToast(String(localized: "Virtual Tag Deleted"))
    }
}

/// A virtual tag with changes that are not saved, kept while another page is open.
struct VirtualTagDraft {
    let unchanged: VirtualTagDefinition
    let edited: VirtualTagDefinition
}

/// Each key exists once, because searches and columns find a virtual tag by it. A second one could not be saved.
func freeVirtualTagKey(_ wanted: String, for id: UUID, among tags: [VirtualTagDefinition]) -> String {
    let taken = Set(tags.lazy.filter { $0.id != id }.map(\.key))
    guard taken.contains(wanted) else { return wanted }
    var number = 2
    while taken.contains("\(wanted)_\(number)") { number += 1 }
    return "\(wanted)_\(number)"
}
