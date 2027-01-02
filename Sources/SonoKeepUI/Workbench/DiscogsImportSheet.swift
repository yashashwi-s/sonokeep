import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Wave L4 Offline Discogs Collection CSV Importer & Physical Shelf Export Sheet

public struct DiscogsImportSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    @State private var isDropTargeted: Bool = false
    @State private var isImporting: Bool = false
    @State private var lastResult: DiscogsCollectionImportResult? = nil
    @State private var errorMessage: String? = nil

    public init() {}

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: appState.studioAppearance.linerTreatment
        ).themed(palette, appState.studioAppearance.linerTreatment)
    }

    public var body: some View {
        let px = 1.0 / max(1.0, displayScale)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Physical Shelf & Discogs Import")
                        .font(.system(size: 20, weight: .semibold, design: .serif))
                        .foregroundStyle(surface.primaryInk)
                    Text("100% offline. Export your collection CSV from Discogs, drop it here, and match against local barcodes, catalogue numbers, and titles.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(surface.secondaryInk)
                }
                Spacer()
                Text("\(appState.physicalEditions.count) on shelf")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.secondaryInk)
            }

            Rectangle().fill(surface.hairline).frame(height: px)

            // Drag-and-drop & file picker zone
            VStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(isDropTargeted ? surface.accent : surface.secondaryInk)
                    .accessibilityHidden(true)

                Text(isDropTargeted ? "Release to import Discogs CSV" : "Drop a Discogs Collection CSV here")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(surface.primaryInk)

                Button(isImporting ? "Importing…" : "Choose Discogs CSV File…") {
                    chooseCSVFile()
                }
                .buttonStyle(.borderedProminent)
                .tint(surface.accent)
                .controlSize(.regular)
                .disabled(isImporting)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .background(isDropTargeted ? surface.panelFill : surface.panelFill.opacity(0.45))
            .overlay(
                Rectangle()
                    .strokeBorder(
                        isDropTargeted ? surface.accent : surface.hairline,
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : max(px, 0.75), dash: [5, 3])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(surface.editionB)
            }

            if let result = lastResult {
                matchBreakdownCard(result, px: px)
            }

            Rectangle().fill(surface.hairline).frame(height: px)

            // Export & Close footer
            HStack(spacing: 10) {
                Button("Export Shelf CSV…") {
                    exportCSV()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.physicalEditions.isEmpty)

                Button("Export Shelf JSON…") {
                    exportJSON()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.physicalEditions.isEmpty)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .prominentButton()
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(surface.paper)
        .foregroundStyle(surface.primaryInk)
        .task {
            await appState.refreshPhysicalEditions()
        }
    }

    private func matchBreakdownCard(_ result: DiscogsCollectionImportResult, px: CGFloat) -> some View {
        let byBarcode = result.matches.filter { $0.method == .barcode }.count
        let byCatalog = result.matches.filter { $0.method == .catalogNumber }.count
        let byArtistTitle = result.matches.filter { $0.method == .artistAndTitle }.count
        let standalone = result.unmatchedEditionIDs.count

        return VStack(alignment: .leading, spacing: 8) {
            Text("IMPORT SUMMARY")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.7)
                .foregroundStyle(surface.secondaryInk)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                breakdownRow(String(localized: "Total editions imported"), "\(result.editions.count)")
                breakdownRow(String(localized: "Matched by barcode"), "\(byBarcode)")
                breakdownRow(String(localized: "Matched by catalogue #"), "\(byCatalog)")
                breakdownRow(String(localized: "Matched by artist & title"), "\(byArtistTitle)")
                breakdownRow(String(localized: "Stand-alone (unmatched)"), "\(standalone)")
                if result.skippedRowCount > 0 {
                    breakdownRow(String(localized: "Skipped empty rows"), "\(result.skippedRowCount)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface.panelFill.opacity(0.6))
        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
    }

    private func breakdownRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(surface.secondaryInk)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(surface.primaryInk)
        }
    }

    private func chooseCSVFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Discogs Collection CSV")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(at: url)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            Task { @MainActor in
                importFile(at: url)
            }
        }
        return true
    }

    private func importFile(at url: URL) {
        isImporting = true
        errorMessage = nil
        Task {
            defer { isImporting = false }
            do {
                let res = try await appState.importDiscogsCollectionCSV(from: url)
                lastResult = res
            } catch {
                errorMessage = error.plainText
            }
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Physical Shelf CSV")
        panel.nameFieldStringValue = "SonoKeep-Physical-Shelf.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let csv = appState.exportPhysicalShelfCSV()
            try Data(csv.utf8).write(to: url, options: .atomic)
            appState.showToast(String(localized: "Physical Shelf Exported"), detail: url.lastPathComponent, file: url)
        } catch {
            errorMessage = error.plainText
        }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Physical Shelf JSON")
        panel.nameFieldStringValue = "SonoKeep-Physical-Shelf.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try appState.exportPhysicalShelfJSON()
            try data.write(to: url, options: .atomic)
            appState.showToast(String(localized: "Physical Shelf Exported"), detail: url.lastPathComponent, file: url)
        } catch {
            errorMessage = error.plainText
        }
    }
}
