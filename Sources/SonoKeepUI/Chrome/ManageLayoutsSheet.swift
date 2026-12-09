import SwiftUI
import SonoKeepCore

/// Native sheet for managing built-in and user-named WorkspaceLayouts:
/// Apply, Save Current, Update, Rename, Duplicate, Reset to Default, and Delete.
public struct ManageLayoutsSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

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
                        .font(.headline)
                    Text("Built-in presets can be reset at any time. Custom layouts can be renamed, duplicated, or deleted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(userLayouts) { layout in
                            userLayoutRow(layout)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Save Current Layout…") {
                    newLayoutNameDraft = ""
                    showSaveNewPrompt = true
                }
                Spacer()
                Text("\(appState.savedLayouts.count) layouts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 470)
        .sheet(isPresented: $showSaveNewPrompt) {
            layoutNamePromptSheet(
                title: "Save Current Layout",
                placeholder: "Layout name",
                confirmTitle: "Save",
                text: $newLayoutNameDraft
            ) { name in
                showSaveNewPrompt = false
                Task { _ = await appState.saveCurrentAsLayout(name: name) }
            } onCancel: {
                showSaveNewPrompt = false
            }
        }
        .sheet(item: $renamingLayout) { layout in
            layoutNamePromptSheet(
                title: "Rename Layout",
                placeholder: "Layout name",
                confirmTitle: "Rename",
                text: $renameDraft
            ) { name in
                renamingLayout = nil
                Task { await appState.renameLayout(id: layout.id, to: name) }
            } onCancel: {
                renamingLayout = nil
            }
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
                    Text(layout.name)
                        .fontWeight(isActive ? .semibold : .regular)
                    if let kind = layout.builtInKind {
                        Text("⌃⌘\(kind.shortcutDigit)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if layout.isModifiedFromDefault {
                        Text("Modified")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    if isActive {
                        Text("Active")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(layout.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    Text(layout.name)
                        .fontWeight(isActive ? .semibold : .regular)
                    if isActive {
                        Text("Active")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(layout.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button("Apply") {
                appState.applyLayout(layout)
            }
            .controlSize(.small)
            .disabled(isActive)

            if isActive {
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
                .font(.headline)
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
                .keyboardShortcut(.defaultAction)
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
