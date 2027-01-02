import SwiftUI
import SonoKeepCore

/// Native sheet for showing, hiding, and reordering sidebar sections and items.
/// Enforces the guardrail that Library remains visible with at least one of All Tracks or Albums checked.
public struct SidebarCustomizationSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette

    @State private var selectedSection: SidebarSectionID = .library

    public init() {}

    private var config: SidebarCustomization {
        appState.preferences.sidebarConfig
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Customize Sidebar")
                        .font(.headline)
                    Text("Show, hide, or drag sections and items to reorder. Shortcuts and Command Palette always work.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .closesWithEsc { dismiss() }
            }
            .padding(16)

            Divider()

            HSplitView {
                // Left column: Sections (show/hide + reorder)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Sections")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    Divider()

                    List(selection: $selectedSection) {
                        let sections = config.orderedSections()
                        ForEach(Array(sections.enumerated()), id: \.element) { idx, section in
                            HStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)

                                Toggle("Show \(section.displayName) section", isOn: sectionVisibleBinding(section))
                                    .labelsHidden()
                                    .accentCheckbox()
                                    .disabled(!config.canHideSection(section))
                                    .help(
                                        config.canHideSection(section)
                                            ? "Show or hide \(section.displayName) section"
                                            : "Library must remain visible"
                                    )
                                    .accessibilityLabel("Show \(section.displayName) section")

                                Text(section.displayName)
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                Button {
                                    moveSection(from: idx, delta: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)
                                .help("Move Up")
                                .accessibilityLabel("Move \(section.displayName) section up")

                                Button {
                                    moveSection(from: idx, delta: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx >= sections.count - 1)
                                .help("Move Down")
                                .accessibilityLabel("Move \(section.displayName) section down")
                            }
                            .tag(section)
                        }
                        .onMove { source, destination in
                            appState.moveSidebarSections(fromOffsets: source, toOffset: destination)
                        }
                    }
                    .listStyle(.inset)
                }
                .frame(minWidth: 215, idealWidth: 235, maxWidth: 270)

                // Right column: Items in selected section
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(selectedSection.displayName) Items")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    Divider()

                    let items = config.orderedItems(in: selectedSection)
                    if items.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Dynamic Section")
                                .font(.subheadline.weight(.medium))
                            Text("\(selectedSection.displayName) lists your own items automatically. You can hide or reorder the entire section in the left column without deleting any data.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        List {
                            ForEach(Array(items.enumerated()), id: \.element) { idx, item in
                                let isVisible = config.isItemVisible(item)
                                let blockedByGuardrail = isVisible && !config.canHideItem(item)
                                HStack(spacing: 8) {
                                    Image(systemName: "line.3.horizontal")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)

                                    Toggle(isOn: itemVisibleBinding(item)) {
                                        Label(item.displayName, systemImage: item.systemImage)
                                    }
                                    .accentCheckbox()
                                    .disabled(blockedByGuardrail)
                                    .help(
                                        blockedByGuardrail
                                            ? "At least one of All Tracks or Albums must remain visible."
                                            : "Show or hide \(item.displayName)"
                                    )

                                    Spacer(minLength: 4)

                                    Button {
                                        moveItem(in: selectedSection, from: idx, delta: -1)
                                    } label: {
                                        Image(systemName: "chevron.up")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx == 0)
                                    .help("Move Up")
                                    .accessibilityLabel("Move \(item.displayName) up")

                                    Button {
                                        moveItem(in: selectedSection, from: idx, delta: 1)
                                    } label: {
                                        Image(systemName: "chevron.down")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx >= items.count - 1)
                                    .help("Move Down")
                                    .accessibilityLabel("Move \(item.displayName) down")
                                }
                                .padding(.vertical, 2)
                            }
                            .onMove { source, destination in
                                appState.moveSidebarItems(in: selectedSection, fromOffsets: source, toOffset: destination)
                            }
                        }
                        .listStyle(.inset)
                    }
                }
                .frame(minWidth: 260, maxWidth: .infinity)
            }

            Divider()

            HStack {
                Button("Reset Sidebar to Default") {
                    appState.resetSidebarToDefault()
                }
                .disabled(config.isDefault)

                Spacer()

                Text("At least one of All Tracks or Albums stays visible.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 430)
        .background(palette.background)
    }

    private func sectionVisibleBinding(_ section: SidebarSectionID) -> Binding<Bool> {
        Binding(
            get: { config.isSectionVisible(section) },
            set: { newValue in
                _ = appState.setSidebarSectionVisible(section, visible: newValue)
            }
        )
    }

    private func itemVisibleBinding(_ item: SidebarItemID) -> Binding<Bool> {
        Binding(
            get: { config.isItemVisible(item) },
            set: { newValue in
                _ = appState.setSidebarItemVisible(item, visible: newValue)
            }
        )
    }

    private func moveSection(from index: Int, delta: Int) {
        let dest = delta > 0 ? index + 2 : index - 1
        appState.moveSidebarSections(fromOffsets: IndexSet(integer: index), toOffset: dest)
    }

    private func moveItem(in section: SidebarSectionID, from index: Int, delta: Int) {
        let dest = delta > 0 ? index + 2 : index - 1
        appState.moveSidebarItems(in: section, fromOffsets: IndexSet(integer: index), toOffset: dest)
    }
}
