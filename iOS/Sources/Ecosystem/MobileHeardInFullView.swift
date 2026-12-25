import CoreTransferable
import SonoKeepCore
import SwiftUI
import UniformTypeIdentifiers

/// Wave L3 "Heard in Full" yearly typographic index (`date · album · duration · signal path`)
/// with 100% free watermark-free PNG share-sheet export via `ArchiveEditionRenderer`.
public struct MobileHeardInFullView: View {
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mobileStudio) private var studio

    @State private var selectedYear: Int = Calendar.gregorianHere.component(.year, from: Date())
    @State private var records: [AlbumSessionRecord] = []
    @ScaledMetric(relativeTo: .caption) private var dateWidth: CGFloat = 60
    @State private var isLoading: Bool = true
    @State private var exportFormat: ArchiveEditionFormat = .portrait
    @State private var renderedPNGData: Data?
    @State private var isRenderingPNG: Bool = false

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var entries: [HeardInFullIndexEntry] {
        HeardInFullIndexEntry.entries(from: records)
    }

    private var totalSeconds: Double {
        entries.reduce(0.0) { $0 + max(0, $1.durationSeconds) }
    }

    private var isDarkPaper: Bool {
        switch studio.value.look.linerTreatment {
        case .carbonPrint: return true
        case .archivePaper, .swissCatalogue: return false
        case .standard: return colorScheme == .dark
        }
    }

    private var palette: WaveKReferencePalette {
        studio.value.look.linerTreatment == .standard ? theme.instrument : .resolved(isDark: isDarkPaper)
    }

    private var paperBackground: Color {
        switch studio.value.look.linerTreatment {
        case .standard: return palette.instrumentPaper.color
        case .archivePaper: return (StudioSRGB(hex: "#EFE6D5") ?? palette.instrumentPaper).color
        case .carbonPrint: return (StudioSRGB(hex: "#191B1B") ?? palette.instrumentPaper).color
        case .swissCatalogue: return (StudioSRGB(hex: "#F8F9FA") ?? palette.instrumentPaper).color
        }
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var currentYear: Int {
        Calendar.gregorianHere.component(.year, from: Date())
    }

    private var selectableYears: [Int] {
        Array((max(2020, currentYear - 5)...currentYear).reversed())
    }

    private struct ExportRenderKey: Equatable {
        let year: Int
        let recordIDs: [UUID]
        let treatment: StudioLinerTreatment
        let format: ArchiveEditionFormat
        let owned: Bool
        let isLoading: Bool
    }

    private var exportRenderKey: ExportRenderKey {
        ExportRenderKey(
            year: selectedYear,
            recordIDs: records.map(\.id),
            treatment: studio.value.look.linerTreatment,
            format: exportFormat,
            owned: studio.owned,
            isLoading: isLoading
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBlock
                controlsBar
                indexSheet
            }
            .padding(16)
        }
        .background(paperBackground.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Heard in Full")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: selectedYear) {
            await loadYear()
        }
        .task(id: exportRenderKey) {
            guard !isLoading else { return }
            renderedPNGData = nil
            // A year without an album has nothing to share.
            guard !records.isEmpty else { return }
            await renderExportPNG()
        }
    }

    // MARK: - Editorial Header & Controls

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Heard in Full · \(String(selectedYear))")
                    .font(.system(.title2, design: .serif, weight: .semibold))
                Spacer()
                Menu {
                    ForEach(selectableYears, id: \.self) { year in
                        Button(String(year)) {
                            selectedYear = year
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(String(selectedYear))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Select year, currently \(String(selectedYear))")
            }

            Text("\(countText(entries.count, "ALBUM", plural: "ALBUMS")) · \(HeardInFullIndexEntry.formatDuration(totalSeconds))")
                .font(.system(.caption, design: .monospaced, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryInk.color)
        }
    }

    private var paperPicker: some View {
        Picker("Paper", selection: studio.listeningChoice(\.linerTreatment)) {
            ForEach(StudioLinerTreatment.allCases, id: \.self) { finish in
                mobileChoiceLabel(finish.displayName, paid: finish.isStudioPass, owned: studio.owned).tag(finish)
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44)
    }

    private var formatPicker: some View {
        Picker("Format", selection: $exportFormat) {
            Text("Portrait").tag(ArchiveEditionFormat.portrait)
            Text("Square").tag(ArchiveEditionFormat.square)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var exportControl: some View {
        if let data = renderedPNGData {
            ShareLink(
                item: HeardInFullPNGExport(pngData: data),
                preview: SharePreview("Heard in Full · \(String(selectedYear))")
            ) {
                Label("Export PNG", systemImage: "square.and.arrow.up")
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color, lineWidth: hairline))
            }
            .buttonStyle(.plain)
        } else if isRenderingPNG {
            ProgressView()
                .frame(width: 44, height: 44)
        }
    }

    private var controlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                paperPicker
                formatPicker
                    .frame(maxWidth: 160)
                Spacer(minLength: 4)
                exportControl
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    paperPicker
                    Spacer(minLength: 4)
                    exportControl
                }
                formatPicker
            }
        }
    }

    // MARK: - Swiss Typographic Index Sheet

    private var indexSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("DATE")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: dateWidth, alignment: .leading)
                Text("ALBUM")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("DURATION")
                    .frame(width: 68, alignment: .trailing)
            }
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(palette.secondaryInk.color)
            .padding(.bottom, 8)

            Rectangle()
                .fill(palette.primaryInk.color.opacity(0.65))
                .frame(height: hairline)

            if isLoading {
                ProgressView("Loading sessions…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if entries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No albums heard in full in \(String(selectedYear)).")
                        .font(.system(.headline, design: .serif))
                    Text("Start an Album Session from any album detail view and listen straight through in album order without skipping to record an archival entry here.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk.color)
                }
                .padding(.vertical, 24)
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(Self.shortDateFormatter.string(from: entry.date).uppercased())
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.terracottaLow.color)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(width: dateWidth, alignment: .leading)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.albumTitle)
                                    .font(.system(.subheadline, design: .serif, weight: .semibold))
                                    .lineLimit(2)
                                if !entry.albumArtist.isEmpty {
                                    Text(entry.albumArtist)
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk.color)
                                        .lineLimit(1)
                                }
                                if let path = AlbumSessionRecord.shownSummary(entry.signalPathSummary), !path.isEmpty {
                                    Text(path)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(palette.secondaryInk.color)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(HeardInFullIndexEntry.formatDuration(entry.durationSeconds))
                                .font(.system(.caption, design: .monospaced, weight: .medium))
                                .monospacedDigit()
                                .frame(width: 68, alignment: .trailing)
                        }
                        .padding(.vertical, 10)
                        .accessibilityElement(children: .combine)

                        Rectangle()
                            .fill(palette.steelReference.color.opacity(0.32))
                            .frame(height: hairline)
                    }
                }
            }

            HStack {
                Text("SONOKEEP · HEARD IN FULL · COMPUTED ON DEVICE")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
            }
            .padding(.top, 14)
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }

    // MARK: - Loading & Rendering

    private func loadYear() async {
        isLoading = true
        defer { isLoading = false }
        let fetched = (try? await store.database.fetchAlbumSessions(year: selectedYear, heardInFullOnly: true)) ?? []
        guard !Task.isCancelled else { return }
        records = fetched
    }

    private func renderExportPNG() async {
        isRenderingPNG = true
        defer { isRenderingPNG = false }
        let year = selectedYear
        let currentEntries = entries
        let treatment = studio.value.look.linerTreatment
        let format = exportFormat
        let hasPass = studio.owned

        let png = await Task.detached(priority: .utility) { () -> Data? in
            try? ArchiveEditionRenderer.renderHeardInFullIndexPNGData(
                year: year,
                entries: currentEntries,
                treatment: treatment,
                format: format,
                hasStudioPass: hasPass
            )
        }.value

        guard !Task.isCancelled else { return }
        renderedPNGData = png
    }

    private static let shortDateFormatter = DateFormatter.dayAndMonth()
}

private struct HeardInFullPNGExport: Transferable {
    let pngData: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.pngData
        }
        .suggestedFileName("SonoKeep-HeardInFull.png")
    }
}
