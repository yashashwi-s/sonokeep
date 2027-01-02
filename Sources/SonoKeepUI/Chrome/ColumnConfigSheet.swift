import SwiftUI
import SonoKeepCore

/// Native sheet for configuring table column visibility, order, and widths (40–480 pt)
/// stored per WorkspaceLayout.
public struct ColumnConfigSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public init() {}

    private var mergedColumns: [TableColumnConfig] {
        var result = appState.activeLayout.columns
        let existingIDs = Set(result.map(\.id))

        for def in TableColumnConfig.defaults where !existingIDs.contains(def.id) {
            result.append(def)
        }
        let updatedIDs = Set(result.map(\.id))
        for vtag in appState.virtualTags {
            let colID = "virtual:\(vtag.key)"
            if !updatedIDs.contains(colID) {
                result.append(TableColumnConfig(
                    id: colID,
                    title: vtag.displayName,
                    width: 110,
                    isVisible: false,
                    isVirtualTag: true
                ))
            }
        }
        return result
    }

    private var visibleColumnCount: Int {
        mergedColumns.filter(\.isVisible).count
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Configure Columns")
                        .font(.headline)
                    Text("Saved per layout (\(appState.activeLayout.displayName)). Drag rows to reorder.")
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

            List {
                ForEach(Array(mergedColumns.enumerated()), id: \.element.id) { index, column in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)

                        Toggle(isOn: visibilityBinding(for: column)) {
                            HStack(spacing: 6) {
                                Text(column.displayTitle)
                                if column.isVirtualTag {
                                    Text("Virtual Tag")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                            }
                        }
                        .accentCheckbox()
                        .disabled(column.isVisible && visibleColumnCount <= 1)

                        Spacer(minLength: 8)

                        HStack(spacing: 4) {
                            TextField(
                                "\(column.displayTitle) width",
                                value: widthBinding(for: column),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 58)
                            .controlSize(.small)
                            .accessibilityLabel("\(column.displayTitle) width in points")

                            Stepper("\(column.displayTitle) width", value: widthBinding(for: column), in: 34...480, step: 10)
                                .labelsHidden()
                                .controlSize(.small)
                                .accessibilityLabel("\(column.displayTitle) width stepper")
                                .accessibilityValue("\(Int(column.width)) points")

                            Text("pt")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .contain)

                        HStack(spacing: 2) {
                            Button {
                                moveColumn(from: index, delta: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            .help("Move Up")
                            .accessibilityLabel("Move \(column.displayTitle) up")

                            Button {
                                moveColumn(from: index, delta: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .disabled(index >= mergedColumns.count - 1)
                            .help("Move Down")
                            .accessibilityLabel("Move \(column.displayTitle) down")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onMove { source, destination in
                    var updated = mergedColumns
                    updated.move(fromOffsets: source, toOffset: destination)
                    appState.updateActiveLayoutColumns(updated, actionName: String(localized: "Reorder Columns"))
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Button("Reset Columns to Default") {
                    appState.resetActiveLayoutColumnsToDefault()
                }
                Spacer()
                Text("\(visibleColumnCount) visible")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 500, height: 480)
        .background(palette.background)
    }

    private func visibilityBinding(for column: TableColumnConfig) -> Binding<Bool> {
        Binding(
            get: {
                mergedColumns.first(where: { $0.id == column.id })?.isVisible ?? column.isVisible
            },
            set: { newValue in
                var cols = mergedColumns
                guard let idx = cols.firstIndex(where: { $0.id == column.id }) else { return }
                if !newValue && cols.filter(\.isVisible).count <= 1 { return }
                cols[idx].isVisible = newValue
                appState.updateActiveLayoutColumns(cols, actionName: newValue ? String(localized: "Show Column") : String(localized: "Hide Column"))
            }
        )
    }

    private func widthBinding(for column: TableColumnConfig) -> Binding<Double> {
        Binding(
            get: {
                mergedColumns.first(where: { $0.id == column.id })?.width ?? column.width
            },
            set: { rawWidth in
                var cols = mergedColumns
                guard let idx = cols.firstIndex(where: { $0.id == column.id }) else { return }
                cols[idx].width = max(34, min(480, rawWidth.rounded()))
                appState.updateActiveLayoutColumns(cols, actionName: String(localized: "Resize Column"))
            }
        )
    }

    private func moveColumn(from index: Int, delta: Int) {
        var cols = mergedColumns
        let target = index + delta
        guard cols.indices.contains(index), cols.indices.contains(target) else { return }
        let item = cols.remove(at: index)
        cols.insert(item, at: target)
        appState.updateActiveLayoutColumns(cols, actionName: String(localized: "Reorder Columns"))
    }
}
