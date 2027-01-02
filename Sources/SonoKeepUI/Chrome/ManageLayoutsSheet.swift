import SwiftUI
import SonoKeepCore

/// Native sheet for managing built-in and user-named WorkspaceLayouts:
/// Apply, Save Current, Update, Rename, Duplicate, Reset to Default, and Delete.
public struct ManageLayoutsSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var renamingLayout: WorkspaceLayout? = nil
    @State private var renameDraft: String = ""
    @State private var layoutPendingDelete: WorkspaceLayout? = nil
    @State private var showSaveNewPrompt: Bool = false
    @State private var newLayoutNameDraft: String = ""

    public init() {}

    private var builtInLayouts: [WorkspaceLayout] {
        appState.savedLayouts.filter(\.isBuiltIn)
    }

    private var userLayouts: [WorkspaceLayout] {
        appState.savedLayouts.filter { !$0.isBuiltIn }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Manage Layouts")
                        .font(.system(size: textSize.bodyFontSize + 2, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Built-in presets can be reset at any time. Custom layouts can be renamed, duplicated, or deleted.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .closesWithEsc { dismiss() }
            }
            .padding(16)

            Divider()

            Form {
                Section("Built-in Presets") {
                    ForEach(builtInLayouts) { layout in
                        builtInRow(layout)
                    }
                }

                Section("Saved Layouts") {
                    if userLayouts.isEmpty {
                        Text("No saved layouts yet. Click “Save Current Layout…” to capture your current workspace.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    } else {
                        ForEach(userLayouts) { layout in
                            userLayoutRow(layout)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            HStack {
                Button("Save Current Layout…") {
                    newLayoutNameDraft = ""
                    showSaveNewPrompt = true
                }
                Spacer()
                Text(countText(appState.savedLayouts.count, "layout"))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 470)
        .background(palette.background)
        .sheet(isPresented: $showSaveNewPrompt) {
            layoutNamePromptSheet(
                title: String(localized: "Save Current Layout"),
                placeholder: String(localized: "Layout name"),
                confirmTitle: String(localized: "Save"),
                text: $newLayoutNameDraft
            ) { name in
                showSaveNewPrompt = false
                Task { _ = await appState.saveCurrentAsLayout(name: name) }
            } onCancel: {
                showSaveNewPrompt = false
            }
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $renamingLayout) { layout in
            layoutNamePromptSheet(
                title: String(localized: "Rename Layout"),
                placeholder: String(localized: "Layout name"),
                confirmTitle: String(localized: "Rename"),
                text: $renameDraft
            ) { name in
                renamingLayout = nil
                Task { await appState.renameLayout(id: layout.id, to: name) }
            } onCancel: {
                renamingLayout = nil
            }
            .skThemedPresentation(appState: appState)
        }
        .confirmationDialog(
            "Delete Layout “\(layoutPendingDelete?.name ?? "")”?",
            isPresented: Binding(
                get: { layoutPendingDelete != nil },
                set: { if !$0 { layoutPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let layout = layoutPendingDelete {
                Button("Delete Layout", role: .destructive) {
                    layoutPendingDelete = nil
                    Task { _ = await appState.deleteLayout(id: layout.id) }
                }
            }
            Button("Cancel", role: .cancel) {
                layoutPendingDelete = nil
            }
        } message: {
            Text("If this layout is active, SonoKeep will switch back to Songs.")
        }
    }

    private func builtInRow(_ layout: WorkspaceLayout) -> some View {
        let isActive = (appState.effectiveActiveLayoutID == layout.id)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(layout.displayName)
                        .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(palette.ink)
                    if let keys = layout.builtInKind.flatMap({ appState.shortcutText(for: $0) }) {
                        Text(verbatim: keys)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    if layout.isModifiedFromDefault {
                        Text("Modified")
                            .font(.system(size: max(10, textSize.captionFontSize - 1)))
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                palette.ink.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                            )
                    }
                    if isActive {
                        activeBadge
                    }
                }
                Text(layout.summaryDescription)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            Spacer(minLength: 8)

            Button("Apply") {
                appState.applyLayout(layout)
            }
            .controlSize(.small)
            .disabled(isActive)

            Button("Duplicate") {
                Task { _ = await appState.duplicateLayout(id: layout.id) }
            }
            .controlSize(.small)

            Button("Reset") {
                Task { await appState.resetBuiltInLayout(id: layout.id) }
            }
            .controlSize(.small)
            .disabled(!layout.isModifiedFromDefault)
        }
        .padding(.vertical, 2)
    }

    private func userLayoutRow(_ layout: WorkspaceLayout) -> some View {
        let isActive = (appState.effectiveActiveLayoutID == layout.id)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(layout.displayName)
                        .font(SKTokens.bodyFont(textSize, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(palette.ink)
                    if isActive {
                        activeBadge
                    }
                }
                Text(layout.summaryDescription)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            Spacer(minLength: 8)

            // The layout in use needs no Apply, and in German there is no room for it beside the name.
            if !isActive {
                Button("Apply") {
                    appState.applyLayout(layout)
                }
                .controlSize(.small)
            } else {
                Button("Update") {
                    Task { await appState.updateLayout(id: layout.id) }
                }
                .controlSize(.small)
                .help("Save current workspace changes into this layout")
            }

            Button("Rename…") {
                renameDraft = layout.name
                renamingLayout = layout
            }
            .controlSize(.small)

            Button("Duplicate") {
                Task { _ = await appState.duplicateLayout(id: layout.id) }
            }
            .controlSize(.small)

            Button(role: .destructive) {
                layoutPendingDelete = layout
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Delete Layout")
            .accessibilityLabel("Delete \(layout.name)")
        }
        .padding(.vertical, 2)
    }

    private var activeBadge: some View {
        Text("Active")
            .font(.system(size: max(10, textSize.captionFontSize - 1), weight: .semibold))
            .foregroundStyle(palette.accentText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                palette.accentSoftFill,
                in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
            )
    }

    private func layoutNamePromptSheet(
        title: String,
        placeholder: String,
        confirmTitle: String,
        text: Binding<String>,
        onConfirm: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: textSize.bodyFontSize + 2, weight: .semibold))
                .foregroundStyle(palette.ink)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { onConfirm(trimmed) }
                }
            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle) {
                    let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { onConfirm(trimmed) }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .keyboardShortcut(.defaultAction)
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .background(palette.background)
    }
}
