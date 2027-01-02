import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Wave L3 "Heard in Full" Swiss Typographic Yearly Index (100% Free in Standard)

public struct HeardInFullIndexView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public let overrideSessions: [AlbumSessionRecord]?
    public let overrideYear: Int?
    public let isSnapshotMode: Bool

    @State private var selectedYear: Int
    @State private var exportFormat: ArchiveEditionFormat = .portrait
    @State private var exportError: String? = nil

    public init(overrideSessions: [AlbumSessionRecord]? = nil, overrideYear: Int? = nil, isSnapshotMode: Bool = false) {
        self.overrideSessions = overrideSessions
        self.overrideYear = overrideYear
        self.isSnapshotMode = isSnapshotMode
        let initialYear = overrideYear ?? Calendar.gregorianHere.component(.year, from: Date())
        _selectedYear = State(initialValue: initialYear)
    }

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: appState.studioAppearance.linerTreatment
        ).themed(palette, appState.studioAppearance.linerTreatment)
    }

    private var entries: [HeardInFullIndexEntry] {
        let source = overrideSessions ?? appState.heardInFullSessions
        let cal = Calendar.gregorianHere
        let matching = source.filter {
            $0.heardInFull && cal.component(.year, from: $0.startedAt) == selectedYear
        }
        return HeardInFullIndexEntry.entries(from: matching)
    }

    private var availableYears: [Int] {
        let current = Calendar.gregorianHere.component(.year, from: Date())
        var years = Set((current - 4)...current)
        years.insert(selectedYear)
        for rec in (overrideSessions ?? appState.heardInFullSessions) {
            years.insert(Calendar.gregorianHere.component(.year, from: rec.startedAt))
        }
        return years.sorted(by: >)
    }

    private static let rowDateFormatter = DateFormatter.dayAndMonth()

    public var body: some View {
        let px = contrast == .increased ? 1.0 : (1.0 / max(1.0, displayScale))
        let rows = entries
        let totalDuration = rows.reduce(0.0) { $0 + max(0, $1.durationSeconds) }

        VStack(alignment: .leading, spacing: 10) {
            // Swiss editorial header
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Heard in Full · \(String(selectedYear))")
                        .font(.system(size: 20, weight: .semibold, design: .serif))
                        .foregroundStyle(surface.primaryInk)
                        .accessibilityAddTraits(.isHeader)

                    Text("\(countText(rows.count, "album")) · \(HeardInFullIndexEntry.formatDuration(totalDuration)) · every track ≥90% in order, zero skips")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.secondaryInk)
                }

                Spacer()

                if isSnapshotMode {
                    Text(String(selectedYear))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))

                    Text(exportFormat == .portrait ? "Portrait" : "Square")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
                } else {
                    HStack(spacing: 12) {
                        Picker("Year", selection: $selectedYear) {
                            ForEach(availableYears, id: \.self) { yr in
                                Text(String(yr)).tag(yr)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 82)
                        .accessibilityLabel("Heard in Full index year")

                        Picker("Format", selection: $exportFormat) {
                            Text("Portrait").tag(ArchiveEditionFormat.portrait)
                            Text("Square").tag(ArchiveEditionFormat.square)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 90)
                        .accessibilityLabel("Export image aspect ratio")
                    }
                    .measuredOnce()
                }

                Button {
                    exportIndexPNG()
                } label: {
                    let previewingPaid = appState.studioAppearance.linerTreatment.isStudioPass && !appState.isStudioPassUnlocked
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 10, weight: .semibold))
                        Text(previewingPaid ? "Export PNG (Standard)" : "Export PNG")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(surface.primaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
                }
                .buttonStyle(.plain)
            }

            Rectangle()
                .fill(surface.primaryInk.opacity(0.45))
                .frame(height: max(px, 0.75))

            // Column headers (small-caps tracked mono)
            HStack(spacing: 12) {
                Text("DATE")
                    .frame(width: 64, alignment: .leading)
                Text("ALBUM")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("DURATION")
                    .frame(width: 68, alignment: .trailing)
                Text("SIGNAL PATH")
                    .frame(width: 300, alignment: .leading)
            }
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(surface.secondaryInk)

            Rectangle()
                .fill(surface.hairline)
                .frame(height: px)

            if rows.isEmpty {
                Text("No albums heard in full in \(String(selectedYear)). Start an Album Session from any album to keep a quiet record.")
                    .font(.system(size: 13, design: .serif))
                    .foregroundStyle(surface.secondaryInk)
                    .padding(.vertical, 16)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { entry in
                        indexRow(entry, px: px)
                    }
                }
            }

            if let exportError {
                Text(exportError)
                    .font(.system(size: 11))
                    .foregroundStyle(surface.editionB)
            }
        }
        .padding(16)
        .background(surface.paper)
        .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
        .task(id: appState.activeLibraryGeneration) {
            if overrideSessions == nil {
                await appState.refreshHeardInFullSessions()
            }
        }
    }

    private func indexRow(_ entry: HeardInFullIndexEntry, px: CGFloat) -> some View {
        let artist = entry.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleLine = artist.isEmpty ? entry.albumTitle : "\(entry.albumTitle) — \(artist)"
        let dateText = Self.rowDateFormatter.string(from: entry.date).uppercased()
        let durText = HeardInFullIndexEntry.formatDuration(entry.durationSeconds)
        let pathText = AlbumSessionRecord.shownSummary(entry.signalPathSummary) ?? "—"

        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(dateText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 64, alignment: .leading)

                Text(titleLine)
                    .font(.system(size: 13.5, weight: .regular, design: .serif))
                    .foregroundStyle(surface.primaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(durText)
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.primaryInk)
                    .frame(width: 68, alignment: .trailing)

                Text(pathText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(surface.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 300, alignment: .leading)
            }
            .padding(.vertical, 7)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(dateText), \(titleLine), duration \(durText), signal path \(pathText)")

            Rectangle()
                .fill(surface.hairline)
                .frame(height: px)
        }
    }

    private func exportIndexPNG() {
        exportError = nil
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Heard in Full Index")
        panel.nameFieldStringValue = "SonoKeep-HeardInFull-\(selectedYear).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let treatment = appState.studioAppearance.linerTreatment
            let pngData: Data?
            if let overrideSessions {
                let cal = Calendar.gregorianHere
                let filtered = overrideSessions.filter { $0.heardInFull && cal.component(.year, from: $0.startedAt) == selectedYear }
                pngData = try ArchiveEditionRenderer.renderHeardInFullIndexPNGData(
                    year: selectedYear,
                    entries: HeardInFullIndexEntry.entries(from: filtered),
                    treatment: treatment,
                    format: exportFormat,
                    hasStudioPass: appState.isStudioPassUnlocked
                )
            } else {
                pngData = try appState.exportHeardInFullIndexPNG(
                    year: selectedYear,
                    treatment: treatment,
                    format: exportFormat
                )
            }
            guard let pngData else {
                exportError = String(localized: "Could not render PNG image.")
                return
            }
            try pngData.write(to: url, options: .atomic)
            appState.showToast(String(localized: "Heard in Full Index Exported"), detail: url.lastPathComponent, file: url)
        } catch {
            exportError = error.plainText
        }
    }
}
