import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

public struct ImportExportView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum ToolSection: String, CaseIterable, Identifiable, Hashable {
        case itunes = "Apple Music / iTunes"
        case swinsian = "Swinsian 3"
        case lastFM = "Last.fm Stats"
        case streamingMatcher = "Match Streaming Playlist"
        case playlists = "Playlists"
        case mixtape = "Export Digital Mixtape"
        case backup = "Backup & Export"

        var id: String { rawValue }
    }

    @State private var activeSection: ToolSection = .itunes

    // 1. iTunes / Music.app XML Import
    @State private var itunesFilePath: String?
    @State private var itunesPreview: ITunesImportResult?
    @State private var isParsingITunes: Bool = false
    @State private var isImportingITunes: Bool = false
    @State private var itunesRemapFrom: String = ""
    @State private var itunesRemapTo: String = ""

    // 1b. Swinsian 3 SQLite Import
    @State private var swinsianFilePath: String?
    @State private var swinsianPreview: SwinsianImportResult?
    @State private var isParsingSwinsian: Bool = false
    @State private var isImportingSwinsian: Bool = false
    @State private var swinsianRemapFrom: String = ""
    @State private var swinsianRemapTo: String = ""

    // 2. Last.fm Play Count Import
    @State private var lfmUsername: String = ""
    @State private var lfmAPIKey: String = ""
    @State private var lfmPageLimit: Int = 5
    @State private var lfmMergeStrategy: PlayCountMergeStrategy = .keepMaximum
    @State private var isFetchingLastFM: Bool = false
    @State private var lfmMatches: [LastFMPlayCountMatch] = []
    @State private var lfmFetchedCount: Int = 0
    @State private var isMergingLastFM: Bool = false
    @State private var showLastFMReplaceConfirm: Bool = false

    // 3. Playlist File Import / Export
    @State private var exportPlaylistSelection: String = "currentView"
    @State private var exportFormat: PlaylistFileFormat = .m3u8
    @State private var exportRelativePaths: Bool = true

    // 3b. Streaming Playlist Matcher (Spotify CSV / M3U8)
    @State private var streamingFilePath: String?
    @State private var streamingReport: StreamingMatchReport?
    @State private var streamingPlaylistName: String = ""
    @State private var isMatchingStreaming: Bool = false
    @State private var isCreatingMatchedPlaylist: Bool = false

    // 3c. Digital Mixtape Exporter
    @State private var mixtapePlaylistSelection: String = "currentView"
    @State private var mixtapeTitle: String = ""
    @State private var mixtapeCreator: String = ""
    @State private var mixtapeDedicationNote: String = ""
    @State private var mixtapeIncludeM3U8: Bool = true
    @State private var mixtapeIncludeLinerNotes: Bool = true
    @State private var isExportingMixtape: Bool = false
    @State private var lastMixtapeResult: DigitalMixtapeResult?

    // 4. Database Backup, Integrity & Export
    @State private var integrityResult: (ok: Bool, checkedAt: Date)?
    @State private var isCheckingIntegrity: Bool = false
    @State private var exportEntireLibrary: Bool = true

    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    public var body: some View {
        HSplitView {
            List(selection: $activeSection) {
                Section("Import & Export") {
                    ForEach(ToolSection.allCases) { section in
                        Text(LocalizedStringKey(section.rawValue))
                            .font(.caption)
                            .chosenListRow(activeSection == section)
                            .listRowSeparator(.hidden)
                            .tag(section)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(palette.surface)
            .frame(minWidth: 180, idealWidth: 200, maxWidth: 230)

            VStack(spacing: 0) {
                HStack {
                    Text(LocalizedStringKey(activeSection.rawValue))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Import Wizard…") {
                        appState.activeSheet = .importWizard(step: .source, source: .appleMusic, fileURL: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let statusBanner {
                            WorkbenchNoticeBar(message: statusBanner, isError: false) { self.statusBanner = nil }
                        }
                        if let errorBanner {
                            WorkbenchNoticeBar(message: errorBanner, isError: true) { self.errorBanner = nil }
                        }

                        if activeSection == .itunes || activeSection == .swinsian {
                            VStack(alignment: .leading, spacing: SKTokens.space8) {
                                Text("Incremental Import & Re-import")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                ReimportSourceCardView(
                                    source: .appleMusic,
                                    lastImportedAt: nil,
                                    pendingChangeCount: nil,
                                    sourceURL: itunesFilePath.map { URL(fileURLWithPath: $0) }
                                ) {
                                    appState.activeSheet = .importWizard(
                                        step: itunesFilePath != nil ? .changes : .source,
                                        source: .appleMusic,
                                        fileURL: itunesFilePath.map { URL(fileURLWithPath: $0) }
                                    )
                                }

                                ReimportSourceCardView(
                                    source: .swinsian,
                                    lastImportedAt: nil,
                                    pendingChangeCount: nil,
                                    sourceURL: swinsianFilePath.map { URL(fileURLWithPath: $0) }
                                ) {
                                    appState.activeSheet = .importWizard(
                                        step: swinsianFilePath != nil ? .changes : .source,
                                        source: .swinsian,
                                        fileURL: swinsianFilePath.map { URL(fileURLWithPath: $0) }
                                    )
                                }

                                ReimportSourceCardView(
                                    source: .musicBee,
                                    lastImportedAt: nil
                                ) {
                                    appState.activeSheet = .importWizard(step: .source, source: .musicBee, fileURL: nil)
                                }

                                ReimportSourceCardView(
                                    source: .foobar2000,
                                    lastImportedAt: nil
                                ) {
                                    appState.activeSheet = .importWizard(step: .source, source: .foobar2000, fileURL: nil)
                                }
                            }
                        }

                        switch activeSection {
                        case .itunes:
                            itunesImportSection
                        case .swinsian:
                            swinsianImportSection
                        case .lastFM:
                            lastFMImportSection
                        case .streamingMatcher:
                            streamingMatcherSection
                        case .playlists:
                            playlistIOSection
                        case .mixtape:
                            digitalMixtapeSection
                        case .backup:
                            databaseBackupSection
                        }
                    }
                    .padding(14)
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
        .onAppear {
            if lfmUsername.isEmpty { lfmUsername = appState.preferences.lastFMUsername }
            if lfmAPIKey.isEmpty { lfmAPIKey = appState.preferences.lastFMAPIKey }
        }
        .alert("Replace Local Play Counts?", isPresented: $showLastFMReplaceConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Replace Play Counts", role: .destructive) {
                Task { await applyLastFMMatches() }
            }
        } message: {
            Text("Replace local play counts on \(countText(lfmMatches.count, "track")) with Last.fm values? Higher local play counts will be overwritten.")
        }
    }

    // MARK: - 1. Apple Music / iTunes Library.xml

    private var itunesImportSection: some View {
        WorkbenchCard(title: String(localized: "Library.xml Import")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        pickAndParseITunesXML()
                    } label: {
                        if isParsingITunes {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("Reading…")
                            }
                        } else {
                            Text("Choose Library.xml…")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isParsingITunes || isImportingITunes)

                    if let path = itunesFilePath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    } else {
                        Text("Apple Music: File → Library → Export Library…")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                }

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("From prefix:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional old path prefix (e.g. /Volumes/OldDrive)", text: $itunesRemapFrom)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                    GridRow {
                        Text("To prefix:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional new path prefix (e.g. /Volumes/Music)", text: $itunesRemapTo)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                if let parsed = itunesPreview {
                    Divider()

                    HStack(spacing: 16) {
                        metricPair(String(localized: "Tracks"), value: parsed.tracks.count)
                        metricPair(String(localized: "Playlists"), value: parsed.manualPlaylists.count)
                        metricPair(String(localized: "Folders"), value: parsed.folders.count)
                        metricPair(String(localized: "Smart Playlists"), value: parsed.smartPlaylists.count)

                        Spacer()

                        Button("Cancel") {
                            itunesPreview = nil
                            itunesFilePath = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { await commitITunesImport(parsed) }
                        } label: {
                            if isImportingITunes {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Import")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isImportingITunes)
                    }

                    if !parsed.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(parsed.warnings.prefix(100).enumerated()), id: \.offset) { _, w in
                                Text("Warning: \(w)")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            if parsed.warnings.count > 100 {
                                let remaining = parsed.warnings.count - 100
                                Text("+ \(countText(remaining, "more warning"))")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    }
                }
            }
        }
    }

    private func metricPair(_ label: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 1b. Swinsian 3 SQLite Library Import

    private var swinsianImportSection: some View {
        WorkbenchCard(title: String(localized: "Import from Swinsian 3")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        pickAndParseSwinsianLibrary()
                    } label: {
                        if isParsingSwinsian {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("Reading…")
                            }
                        } else {
                            Text("Import from Swinsian 3…")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isParsingSwinsian || isImportingSwinsian)

                    if FileManager.default.fileExists(atPath: SwinsianImporter.defaultLibraryURL.path) {
                        Button("Use Default Library") {
                            parseSwinsianLibrary(at: SwinsianImporter.defaultLibraryURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isParsingSwinsian || isImportingSwinsian)
                    }

                    if let path = swinsianFilePath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    } else {
                        Text("Reads Library.sqlite read-only (ratings, play counts, loved, playlists).")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                }

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("From prefix:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional old path prefix (e.g. /Volumes/OldDrive)", text: $swinsianRemapFrom)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                    GridRow {
                        Text("To prefix:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional new path prefix (e.g. /Volumes/Music)", text: $swinsianRemapTo)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                if let parsed = swinsianPreview {
                    Divider()

                    HStack(spacing: 16) {
                        metricPair(String(localized: "Tracks"), value: parsed.tracks.count)
                        metricPair(String(localized: "Playlists"), value: parsed.manualPlaylists.count)

                        Spacer()

                        Button("Cancel") {
                            swinsianPreview = nil
                            swinsianFilePath = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { await commitSwinsianImport(parsed) }
                        } label: {
                            if isImportingSwinsian {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Import")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isImportingSwinsian)
                    }

                    if !parsed.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(parsed.warnings.prefix(100).enumerated()), id: \.offset) { _, w in
                                Text("Warning: \(w)")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            if parsed.warnings.count > 100 {
                                let remaining = parsed.warnings.count - 100
                                Text("+ \(countText(remaining, "more warning"))")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Last.fm Play Counts

    private var lastFMImportSection: some View {
        WorkbenchCard(title: String(localized: "Last.fm Play Counts & Loved")) {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Username:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Last.fm username", text: $lfmUsername)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(maxWidth: 220)
                    }
                    GridRow {
                        Text("API Key:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField("Last.fm API key", text: $lfmAPIKey)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(maxWidth: 260)
                    }
                    GridRow {
                        Text("Merge:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Picker("Merge Strategy", selection: $lfmMergeStrategy) {
                                Text("Keep Maximum").tag(PlayCountMergeStrategy.keepMaximum)
                                Text("Replace with Remote").tag(PlayCountMergeStrategy.replaceWithRemote)
                                Text("Add to Local").tag(PlayCountMergeStrategy.addToLocal)
                            }
                            .labelsHidden()
                            .accessibilityLabel("Play count merge strategy")
                            .controlSize(.small)
                            .frame(width: 170)

                            Stepper("Pages: \(lfmPageLimit)", value: $lfmPageLimit, in: 1...20)
                                .font(.caption.monospacedDigit())
                                .controlSize(.small)
                        }
                    }
                }

                HStack {
                    Button {
                        Task { await fetchLastFMPlayCounts() }
                    } label: {
                        if isFetchingLastFM {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Fetch & Preview")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isFetchingLastFM || lfmUsername.isEmpty || lfmAPIKey.isEmpty)

                    Spacer()
                }

                if !lfmMatches.isEmpty {
                    Divider()
                    HStack {
                        Text("Fetched \(lfmFetchedCount) · Matched \(countText(lfmMatches.count, "local track"))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Button("Clear") { lfmMatches = [] }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button {
                            if lfmMergeStrategy == .replaceWithRemote {
                                showLastFMReplaceConfirm = true
                            } else {
                                Task { await applyLastFMMatches() }
                            }
                        } label: {
                            if isMergingLastFM {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Merge (\(lfmMatches.count))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isMergingLastFM)
                    }

                    // Header row
                    HStack(spacing: 8) {
                        Text("Track").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Local").frame(width: 52, alignment: .trailing)
                        Text("Last.fm").frame(width: 56, alignment: .trailing)
                        Text("Merged").fixedSize().frame(width: 56, alignment: .trailing)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(lfmMatches.prefix(100), id: \.trackID) { match in
                                let track = appState.tracksByID[match.trackID]
                                HStack(spacing: 8) {
                                    HStack(spacing: 4) {
                                        Text(track?.displayTitle ?? match.matchedStat.title)
                                            .font(.caption)
                                            .lineLimit(1)
                                        Text("· \(track?.artistDisplay ?? match.matchedStat.artist)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if match.isLoved {
                                            Image(systemName: "heart.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text("\(match.currentPlayCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                    Text("\(match.importedPlayCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 56, alignment: .trailing)
                                    Text("\(match.plays(from: match.currentPlayCount, strategy: lfmMergeStrategy))")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .frame(width: 56, alignment: .trailing)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                Divider()
                            }
                            if lfmMatches.count > 100 {
                                Text("Showing first 100 of \(lfmMatches.count) matched tracks.")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                                    .padding(.vertical, 6)
                            }
                        }
                    }
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
                    .frame(minHeight: 110, maxHeight: 220)
                }
            }
        }
    }

    // MARK: - 3. Playlist File I/O

    private var playlistIOSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Import Playlist")) {
                HStack(spacing: 10) {
                    Button("Import File…") {
                        Task { await importPlaylistFile() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)

                    Text(".m3u, .m3u8, .pls, .xspf, .cue (supports Windows paths)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            WorkbenchCard(title: String(localized: "Export Playlist")) {
                VStack(alignment: .leading, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text("Source:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Playlist", selection: $exportPlaylistSelection) {
                                Text("Current View (\(countText(appState.displayedTracks.count, "track")))").tag("currentView")
                                if !appState.manualPlaylists.isEmpty {
                                    Divider()
                                    ForEach(appState.manualPlaylists) { mp in
                                        Text("\(mp.name) (\(mp.trackIDs.count))").tag("manual:\(mp.id.uuidString)")
                                    }
                                }
                                if !appState.smartPlaylists.isEmpty {
                                    Divider()
                                    ForEach(appState.smartPlaylists) { sp in
                                        Text("Smart: \(sp.name)").tag("smart:\(sp.id.uuidString)")
                                    }
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Source playlist to export")
                            .controlSize(.small)
                            .frame(width: 260)
                        }

                        GridRow {
                            Text("Format:")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                            HStack(spacing: 12) {
                                Picker("Format", selection: $exportFormat) {
                                    Text("M3U8 (UTF-8)").tag(PlaylistFileFormat.m3u8)
                                    Text("PLS").tag(PlaylistFileFormat.pls)
                                    Text("XSPF").tag(PlaylistFileFormat.xspf)
                                    Text("CUE").tag(PlaylistFileFormat.cue)
                                }
                                .labelsHidden()
                                .accessibilityLabel("Export playlist format")
                                .controlSize(.small)
                                .frame(width: 130)

                                Toggle("Relative paths", isOn: $exportRelativePaths)
                                    .accentCheckbox()
                                    .font(.caption)
                            }
                        }
                    }

                    HStack {
                        Button("Export Playlist…") {
                            Task { await exportSelectedPlaylist() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - 3b. Match Spotify / Apple Music Playlist

    private var streamingMatcherSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(
                title: String(localized: "Match Streaming Playlist (Spotify CSV / M3U8)"),
                subtitle: String(localized: "Compare an Exportify / TuneMyMusic CSV, M3U8, or plain Artist - Title list against your local library.")
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button {
                            Task { await pickAndMatchStreamingPlaylist() }
                        } label: {
                            if isMatchingStreaming {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Choose CSV / M3U8 File…")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isMatchingStreaming)

                        if let path = streamingFilePath {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                        } else {
                            Text("Supports Spotify Exportify CSV, TuneMyMusic CSV, M3U/M3U8, and plain text lists.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                    }

                    if let report = streamingReport {
                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(report.matchedCount) of \(report.totalEntries) songs matched in your library")
                                .font(.callout.weight(.semibold).monospacedDigit())

                            HStack(spacing: 16) {
                                metricPair(String(localized: "Exact"), value: report.exactCount)
                                metricPair(String(localized: "Strong"), value: report.strongCount)
                                metricPair(String(localized: "Fuzzy"), value: report.fuzzyCount)
                                metricPair(String(localized: "Missing"), value: report.unmatchedCount)
                                metricPair(String(localized: "Missing Albums"), value: report.missingAlbums.count)
                                Spacer()
                            }

                            HStack(spacing: 8) {
                                Text("Playlist name:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("Local playlist name", text: $streamingPlaylistName)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .frame(maxWidth: 260)
                                Spacer()
                            }

                            HStack(spacing: 8) {
                                Button {
                                    Task { await createLocalPlaylistFromMatch(report) }
                                } label: {
                                    if isCreatingMatchedPlaylist {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text("Create Local Playlist (\(report.matchedCount))")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.buttonTint)
                                .controlSize(.small)
                                .disabled(report.matchedTracks.isEmpty || isCreatingMatchedPlaylist)

                                Button("Save Missing Albums Checklist (.md)…") {
                                    saveMissingAlbumsChecklist(report)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(report.unmatchedEntries.isEmpty)

                                Spacer()

                                Button("Clear") {
                                    streamingReport = nil
                                    streamingFilePath = nil
                                    streamingPlaylistName = ""
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if !report.items.isEmpty {
                            Divider()

                            HStack(spacing: 8) {
                                Text("Imported Track").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Local Match").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Status").fixedSize().frame(width: 56, alignment: .trailing)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)

                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(report.items.prefix(200)) { item in
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.entry.title)
                                                    .font(.caption)
                                                    .lineLimit(1)
                                                Text(item.entry.artist.isEmpty ? String(localized: "Unknown Artist") : item.entry.artist)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                            if let matched = item.matchedTrack {
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(matched.displayTitle)
                                                        .font(.caption)
                                                        .lineLimit(1)
                                                    Text(matched.album.isEmpty ? matched.artistDisplay : "\(matched.artistDisplay) · \(matched.album)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            } else {
                                                Text(item.entry.album.isEmpty ? "Not in library" : "Missing · \(item.entry.album)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }

                                            Text(item.confidence.displayName)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(item.confidence == .unmatched ? Color.secondary : Color.primary)
                                                .frame(width: 56, alignment: .trailing)
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                        Divider()
                                    }
                                    if report.items.count > 200 {
                                        Text("Showing first 200 of \(report.items.count) items.")
                                            .font(.caption2)
                                            .foregroundStyle(palette.tertiaryInk)
                                            .padding(.vertical, 6)
                                    }
                                }
                            }
                            .background(palette.background)
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                            .frame(minHeight: 120, maxHeight: 240)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3c. Export Digital Mixtape

    private var digitalMixtapeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(
                title: String(localized: "Export Digital Mixtape"),
                subtitle: String(localized: "Copies untouched audio files into a self-contained folder with cover.jpg, playlist.m3u8, and plain-text LINER_NOTES.txt.")
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text("Playlist:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Mixtape Playlist", selection: $mixtapePlaylistSelection) {
                                Text("Current View (\(countText(appState.displayedTracks.count, "track")))").tag("currentView")
                                if !appState.manualPlaylists.isEmpty {
                                    Divider()
                                    ForEach(appState.manualPlaylists) { mp in
                                        Text("\(mp.name) (\(mp.trackIDs.count))").tag("manual:\(mp.id.uuidString)")
                                    }
                                }
                                if !appState.smartPlaylists.isEmpty {
                                    Divider()
                                    ForEach(appState.smartPlaylists) { sp in
                                        Text("Smart: \(sp.name)").tag("smart:\(sp.id.uuidString)")
                                    }
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Playlist for digital mixtape")
                            .controlSize(.small)
                            .frame(width: 280)
                        }

                        GridRow {
                            Text("Title:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Leave blank to use playlist name", text: $mixtapeTitle)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(maxWidth: 300)
                        }

                        GridRow {
                            Text("Curated by:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Optional name for liner notes", text: $mixtapeCreator)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(maxWidth: 300)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dedication note (optional):")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                        TextEditor(text: $mixtapeDedicationNote)
                            .font(.caption)
                            .scrollContentBackground(.hidden)
                            .accessibilityLabel("Mixtape dedication note")
                            .frame(height: 68)
                            .padding(4)
                            .background(palette.background)
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                    }

                    HStack(spacing: 14) {
                        Toggle("Include playlist.m3u8", isOn: $mixtapeIncludeM3U8)
                        Toggle("Include LINER_NOTES.txt", isOn: $mixtapeIncludeLinerNotes)
                    }
                    .accentCheckbox()
                    .font(.caption)

                    HStack(spacing: 8) {
                        Button {
                            Task { await startExportDigitalMixtape() }
                        } label: {
                            if isExportingMixtape {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Choose Folder & Export Mixtape…")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isExportingMixtape)

                        Spacer()
                    }

                    if let result = lastMixtapeResult {
                        Divider()

                        HStack(spacing: 12) {
                            metricPair(String(localized: "Copied"), value: result.copiedTrackCount)
                            if !result.skippedMissingFiles.isEmpty {
                                metricPair(String(localized: "Skipped"), value: result.skippedMissingFiles.count)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(WorkbenchFormatters.byteCount(result.totalBytes))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                Text("Total Size")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()

                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([result.exportedFolderURL])
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Database Backup, Integrity & CSV/JSON

    private var databaseBackupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Library Backup & Integrity")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Quick Backup") {
                            Task {
                                if await appState.createDatabaseBackup() {
                                    statusBanner = String(localized: "Saved library backup in SonoKeep Backups.")
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)

                        Button("Save Backup As…") {
                            Task { await createBackupToCustomPath() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { await runFullIntegrityCheck() }
                        } label: {
                            if isCheckingIntegrity {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Integrity Check")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isCheckingIntegrity)

                        if let res = integrityResult {
                            Text(res.ok ? "OK (\(WorkbenchFormatters.shortDateTime(res.checkedAt)))" : "Integrity Error")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(res.ok ? palette.secondaryInk : palette.criticalTextColor)
                        }

                        Spacer()
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Metadata Export (CSV / JSON)")) {
                HStack(spacing: 10) {
                    Picker("Export Scope", selection: $exportEntireLibrary) {
                        Text("Entire Library (\(max(appState.libraryStats.totalTracks, appState.allTracks.count)))").tag(true)
                        Text("Current View (\(appState.displayedTracks.count))").tag(false)
                    }
                    .segmentsOrMenu()
                    .accessibilityLabel("Metadata export scope")
                    .controlSize(.small)

                    Spacer()

                    Button("Export CSV…") {
                        Task { await exportLibraryCSV() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Export JSON…") {
                        Task { await exportLibraryJSON() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Actions

    /// Merges a library that was already read. The folder change is applied here and only here: applied twice,
    /// "/Volumes/Music" to "/Volumes/Music SSD" would end up as "/Volumes/Music SSD SSD".
    private func importLibrary(
        _ library: ITunesImportResult, remapFrom: String, remapTo: String, work: WorkCounter
    ) async throws -> IncrementalImportApplyResult {
        var library = library
        if !remapFrom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rules = [PathRemappingRule(from: remapFrom, to: remapTo)]
            let tracks = library.tracks
            library.tracks = await Task.detached(priority: .userInitiated) {
                tracks.map { track in
                    var track = track
                    track.filePath = ImporterPathRemapper.remap(track.filePath, rules: rules).path
                    return track
                }
            }.value
        }
        return try await appState.importLibrary(library) { try work.count($0, of: $1) }
    }

    /// What changed in this library, not how much the file holds: imported a second time, nothing does.
    /// What was left out only now, such as songs of a PC, is said as well.
    private func importSummary(_ result: IncrementalImportApplyResult, warningsBefore: [String]) -> String {
        let diff = result.diff
        let playlistCount = diff.newPlaylists.count + diff.updatedPlaylists.count
            + diff.newSmartPlaylists.count + diff.updatedSmartPlaylists.count
        let summary = String(localized: "Added \(countText(result.addedTracks.count, "track")), updated \(countText(result.updatedTracks.count, "track")) and \(countText(playlistCount, "playlist")).")
        return ([summary] + diff.warnings.filter { !warningsBefore.contains($0) }.prefix(3)).joined(separator: " ")
    }

    /// Imported songs that SonoKeep may not read need their folder in SonoKeep. The banner says so once that is known.
    private func sayWhetherAFolderIsMissing(for result: IncrementalImportApplyResult, of library: ITunesImportResult, after summary: String) {
        let songs = result.addedTracks + result.updatedTracks, sources = appState.sources
        Task {
            let isMissing = await Task.detached(priority: .userInitiated) { ImportWizardEngine.needsFolderAccess(songs, sources: sources) }.value
            guard isMissing || ImportWizardEngine.leftOutSongsOfAPC(library, result), statusBanner == summary else { return }
            statusBanner = summary + " " + String(localized: "Choose one or more music folders so SonoKeep can read and play your local audio files.")
        }
    }

    private func pickAndParseITunesXML() {
        errorBanner = nil
        statusBanner = nil
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Select Music.app / iTunes Library.xml"),
            allowedContentTypes: [.xml],
            allowedExtensions: ["xml"]
        ) else { return }

        isParsingITunes = true
        Task {
            let running = appState.musicRoot.runningWork
            let work = running.begin(String(localized: "Reading \(url.lastPathComponent)…"))
            defer {
                isParsingITunes = false
                running.end(work)
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ITunesLibraryImporter.importLibrary(from: url) { try work.count($0, of: $1) }
                }.value
                itunesFilePath = url.path
                itunesPreview = result
            } catch is CancellationError {
                return // Nothing was changed, and the button is there again.
            } catch {
                errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not read Library.xml."))
            }
        }
    }

    private func commitITunesImport(_ parsed: ITunesImportResult) async {
        isImportingITunes = true
        errorBanner = nil
        statusBanner = nil
        defer { isImportingITunes = false }
        let work = appState.musicRoot.runningWork.begin(String(localized: "Importing…"))
        defer { appState.musicRoot.runningWork.end(work) }

        do {
            let result = try await importLibrary(parsed, remapFrom: itunesRemapFrom, remapTo: itunesRemapTo, work: work)
            let summary = importSummary(result, warningsBefore: parsed.warnings)
            statusBanner = summary
            sayWhetherAFolderIsMissing(for: result, of: parsed, after: summary)
            appState.showToast(String(localized: "Apple Music Import Complete"), detail: summary)
            itunesPreview = nil
        } catch is CancellationError {
            statusBanner = String(localized: "Stopped. Everything is as it was before.")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import Apple Music library."))
        }
    }

    private func pickAndParseSwinsianLibrary() {
        errorBanner = nil
        statusBanner = nil
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Select Swinsian 3 Library.sqlite"),
            allowedExtensions: ["sqlite", "sqlite3", "db"]
        ) else { return }
        parseSwinsianLibrary(at: url)
    }

    private func parseSwinsianLibrary(at url: URL) {
        errorBanner = nil
        statusBanner = nil
        isParsingSwinsian = true
        Task {
            defer { isParsingSwinsian = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try SwinsianImporter.importLibrary(from: url)
                }.value
                swinsianFilePath = url.path
                swinsianPreview = result
            } catch {
                errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not read Swinsian library."))
            }
        }
    }

    private func commitSwinsianImport(_ parsed: SwinsianImportResult) async {
        isImportingSwinsian = true
        errorBanner = nil
        statusBanner = nil
        defer { isImportingSwinsian = false }
        let work = appState.musicRoot.runningWork.begin(String(localized: "Importing…"))
        defer { appState.musicRoot.runningWork.end(work) }

        do {
            let library = ITunesImportResult(tracks: parsed.tracks, manualPlaylists: parsed.manualPlaylists, warnings: parsed.warnings)
            let result = try await importLibrary(library, remapFrom: swinsianRemapFrom, remapTo: swinsianRemapTo, work: work)
            let summary = importSummary(result, warningsBefore: parsed.warnings)
            statusBanner = summary
            sayWhetherAFolderIsMissing(for: result, of: library, after: summary)
            appState.showToast(String(localized: "Swinsian Import Complete"), detail: summary)
            swinsianPreview = nil
        } catch is CancellationError {
            statusBanner = String(localized: "Stopped. Everything is as it was before.")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import Swinsian library."))
        }
    }

    private func fetchLastFMPlayCounts() async {
        isFetchingLastFM = true
        errorBanner = nil
        statusBanner = nil
        defer { isFetchingLastFM = false }

        do {
            let stats = try await appState.lastFMClient.importPlayCounts(
                username: lfmUsername,
                apiKey: lfmAPIKey,
                pageLimit: lfmPageLimit
            )
            lfmFetchedCount = stats.count
            let client = appState.lastFMClient
            let library = try await appState.wholeLibraryTracks()
            let strategy = lfmMergeStrategy
            let matches = await Task.detached(priority: .userInitiated) {
                client.matchPlayCounts(stats: stats, against: library, strategy: strategy)
            }.value
            lfmMatches = matches
            if matches.isEmpty {
                statusBanner = String(localized: "Fetched \(countText(stats.count, "Last.fm track")); none matched local library.")
            }
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not fetch Last.fm play counts."))
        }
    }

    private func applyLastFMMatches() async {
        guard !lfmMatches.isEmpty, !isMergingLastFM else { return }
        isMergingLastFM = true
        errorBanner = nil
        defer { isMergingLastFM = false }
        let work = appState.musicRoot.runningWork.begin(String(localized: "Importing…"), canStop: false)
        defer { appState.musicRoot.runningWork.end(work) }

        do {
            let count = try await appState.mergeLastFMPlays(lfmMatches, strategy: lfmMergeStrategy)
            statusBanner = String(localized: "Merged Last.fm stats into \(countText(count, "track")).")
            appState.showToast(String(localized: "Last.fm Stats Merged"), detail: String(localized: "\(countText(count, "track")) updated"))
            lfmMatches = []
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save merged play counts."))
        }
    }

    private func importPlaylistFile() async {
        errorBanner = nil
        statusBanner = nil
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Import Playlist File"),
            allowedExtensions: ["m3u", "m3u8", "pls", "xspf", "cue"]
        ) else { return }

        let work = appState.musicRoot.runningWork.begin(String(localized: "Importing…"), canStop: false)
        defer { appState.musicRoot.runningWork.end(work) }
        do {
            let imported = try await Task.detached(priority: .userInitiated) { try PlaylistFileIO.importPlaylist(from: url) }.value
            let matchedIDs = await appState.matchTrackIDsForImportedPlaylist(imported)

            guard !matchedIDs.isEmpty else {
                errorBanner = String(localized: "None of the songs in “\(imported.name)” are in your library, so no playlist was made. Add the songs first, then import the playlist again.")
                return
            }
            await appState.createManualPlaylist(name: imported.name, trackIDs: matchedIDs)
            statusBanner = String(localized: "Imported \"\(imported.name)\" (\(matchedIDs.count)/\(imported.entries.count) matched).")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import playlist file."))
        }
    }

    private func exportSelectedPlaylist() async {
        errorBanner = nil
        statusBanner = nil
        let (name, tracks): (String, [Track]) = await resolvePlaylist(for: exportPlaylistSelection)
        guard !tracks.isEmpty else {
            errorBanner = String(localized: "Selected playlist has no tracks to export.")
            return
        }

        let safeName = FileOrganizer.sanitizePathComponent(name)
        guard let dest = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Export Playlist"),
            defaultFilename: "\(safeName).\(exportFormat.fileExtension)",
            allowedExtensions: [exportFormat.fileExtension]
        ) else { return }

        do {
            try PlaylistFileIO.exportPlaylist(
                name: name,
                tracks: tracks,
                to: dest,
                format: exportFormat,
                useRelativePaths: exportRelativePaths
            )
            statusBanner = String(localized: "Exported \"\(name)\" (\(countText(tracks.count, "track"))) to \(dest.lastPathComponent).")
            appState.showToast(String(localized: "Playlist Exported"), detail: dest.lastPathComponent, file: dest)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export playlist."))
        }
    }

    private func resolvePlaylist(for selection: String) async -> (String, [Track]) {
        if selection.hasPrefix("manual:"),
           let id = UUID(uuidString: String(selection.dropFirst("manual:".count))),
           let mp = appState.manualPlaylists.first(where: { $0.id == id }) {
            return (mp.name, await appState.resolveFullTracks(ids: mp.trackIDs))
        }
        if selection.hasPrefix("smart:"),
           let id = UUID(uuidString: String(selection.dropFirst("smart:".count))),
           let sp = appState.smartPlaylists.first(where: { $0.id == id }) {
            return (sp.name, await appState.smartPlaylistTracks(sp))
        }
        // A chosen playlist that was deleted meanwhile is not the current view.
        guard selection == "currentView" else { return ("", []) }
        return (String(localized: "SonoKeep View"), appState.displayedTracks)
    }

    private func pickAndMatchStreamingPlaylist() async {
        errorBanner = nil
        statusBanner = nil
        guard let url = NativeFilePanels.chooseFile(
            title: String(localized: "Select Spotify CSV, M3U8, or Playlist Text File"),
            allowedExtensions: ["csv", "m3u", "m3u8", "txt"]
        ) else { return }

        isMatchingStreaming = true
        defer { isMatchingStreaming = false }

        do {
            let librarySnapshot = try await appState.wholeLibraryTracks()
            let report = try await Task.detached(priority: .userInitiated) {
                let parsed = try StreamingPlaylistMatcher.parse(url: url)
                return StreamingPlaylistMatcher.match(
                    entries: parsed.entries,
                    against: librarySnapshot,
                    sourceName: parsed.sourceName
                )
            }.value

            streamingFilePath = url.path
            streamingReport = report
            streamingPlaylistName = report.sourceName
            statusBanner = String(localized: "Matched \(report.matchedCount) of \(report.totalEntries) songs in your library.")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not match playlist file."))
        }
    }

    private func createLocalPlaylistFromMatch(_ report: StreamingMatchReport) async {
        guard !report.matchedTracks.isEmpty else { return }
        isCreatingMatchedPlaylist = true
        errorBanner = nil
        defer { isCreatingMatchedPlaylist = false }

        let trimmedName = streamingPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? report.sourceName : trimmedName
        let trackIDs = report.matchedTracks.map(\.id)
        await appState.createManualPlaylist(name: finalName, trackIDs: trackIDs)
        statusBanner = String(localized: "Created local playlist \"\(finalName)\" with \(countText(trackIDs.count, "matched track")).")
    }

    private func saveMissingAlbumsChecklist(_ report: StreamingMatchReport) {
        errorBanner = nil
        let safeStem = DigitalMixtapeExporter.sanitizeFilenameComponent(
            report.sourceName,
            fallback: "Missing-Albums",
            maxLength: 80
        )
        guard let dest = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Save Missing Albums Checklist"),
            defaultFilename: "\(safeStem)-Missing-Albums.md",
            allowedExtensions: ["md"]
        ) else { return }

        let markdown = report.missingAlbumsChecklistMarkdown()
        do {
            try markdown.write(to: dest, atomically: true, encoding: .utf8)
            statusBanner = String(localized: "Saved missing albums checklist (\(countText(report.missingAlbums.count, "album"))) to \(dest.lastPathComponent).")
            appState.showToast(String(localized: "Checklist Saved"), detail: dest.lastPathComponent, file: dest)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save missing albums checklist."))
        }
    }

    private func startExportDigitalMixtape() async {
        errorBanner = nil
        statusBanner = nil

        let (resolvedName, tracks) = await resolvePlaylist(for: mixtapePlaylistSelection)
        guard !tracks.isEmpty else {
            errorBanner = String(localized: "Selected playlist has no tracks to export.")
            return
        }

        guard let destinationParent = NativeFilePanels.chooseDirectory(
            title: String(localized: "Choose Destination Folder for Digital Mixtape")
        ) else { return }

        await exportDigitalMixtape(resolvedName: resolvedName, tracks: tracks, destinationParent: destinationParent)
    }

    private func exportDigitalMixtape(
        resolvedName: String,
        tracks: [Track],
        destinationParent: URL
    ) async {
        isExportingMixtape = true
        let appState = self.appState // The page may be closed long before this ends.
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Exporting \(countText(tracks.count, "track")) to mixtape…"), total: tracks.count)
        defer {
            isExportingMixtape = false
            running.end(work)
        }

        let trimmedTitle = mixtapeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? resolvedName : trimmedTitle
        let artworkData = await resolveMixtapeArtwork(for: tracks)

        let request = DigitalMixtapeRequest(
            title: finalTitle,
            creator: mixtapeCreator,
            dedicationNote: mixtapeDedicationNote,
            tracks: tracks,
            artworkData: artworkData,
            includeM3U8: mixtapeIncludeM3U8,
            includeLinerNotes: mixtapeIncludeLinerNotes
        )

        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> DigitalMixtapeResult in
                // The song of a CUE album would else be the whole album.
                let cut = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeep-Mixtape-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: cut) }
                var request = request
                request.tracks = try await CueSongCopies.ownFiles(for: request.tracks, in: cut) { _ in try work.throwIfStopped() }
                return try DigitalMixtapeExporter.export(request, into: destinationParent) { try work.startItem($0) }
            }.value

            lastMixtapeResult = result
            let skippedCount = result.skippedMissingFiles.count
            let skippedSuffix = skippedCount == 0
                ? ""
                : " (" + String(localized: "skipped: \(countText(skippedCount, "missing file"))") + ")"
            let summary = String(localized: "Exported \(countText(result.copiedTrackCount, "track")) (\(WorkbenchFormatters.byteCount(result.totalBytes))) to \(result.exportedFolderURL.lastPathComponent)\(skippedSuffix).")
            statusBanner = summary
            appState.showToast(String(localized: "Digital Mixtape Exported"), detail: result.exportedFolderURL.lastPathComponent, file: result.exportedFolderURL)
        } catch {
            if error is CancellationError {
                statusBanner = String(localized: "Mixtape export cancelled.")
                appState.showToast(String(localized: "Mixtape export cancelled."))
                return
            }
            let message = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export digital mixtape."))
            errorBanner = message
            appState.showToast(String(localized: "Export Failed"), detail: message, isError: true)
        }
    }

    private func resolveMixtapeArtwork(for tracks: [Track]) async -> Data? {
        for track in tracks {
            guard let hash = track.artworkHash, !hash.isEmpty else { continue }
            if let cached = appState.artworkCache.cachedRawData(hash: hash) {
                return cached
            }
            if let stored = try? await appState.database.fetchArtwork(hash: hash) {
                return stored.data
            }
        }
        return nil
    }

    private func createBackupToCustomPath() async {
        // Only an empty stand-in is open then. It must not take the place of a good backup.
        guard appState.databaseOpenError == nil else {
            errorBanner = String(localized: "Could not create library backup.")
            return
        }
        guard let dest = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Save Library Backup"),
            defaultFilename: "SonoKeep-Library-Backup.sqlite",
            allowedExtensions: ["sqlite"]
        ) else { return }

        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Saving \(dest.lastPathComponent)…"), canStop: false)
        defer { running.end(work) }
        do {
            try await appState.database.createBackup(to: dest)
            statusBanner = String(localized: "Saved backup to \(dest.lastPathComponent).")
            appState.showToast(String(localized: "Backup Saved"), detail: dest.lastPathComponent, file: dest)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not create library backup."))
        }
    }

    private func runFullIntegrityCheck() async {
        isCheckingIntegrity = true
        errorBanner = nil
        defer { isCheckingIntegrity = false }
        do {
            let ok = try await appState.database.checkIntegrity(full: true)
            integrityResult = (ok, Date())
            if ok {
                statusBanner = String(localized: "Library integrity check passed.")
            } else {
                errorBanner = String(localized: "Library integrity check found issues.")
            }
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not complete library integrity check."))
        }
    }

    private func exportLibraryCSV() async {
        guard let dest = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Export Library to CSV"),
            defaultFilename: "SonoKeep-Library.csv",
            allowedContentTypes: [.commaSeparatedText],
            allowedExtensions: ["csv"]
        ) else { return }

        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Saving \(dest.lastPathComponent)…"), canStop: false)
        defer { running.end(work) }
        do {
            let tracksToExport = exportEntireLibrary ? try await appState.wholeLibraryTracks() : appState.displayedTracks
            try await appState.database.exportTracksToCSV(url: dest, tracks: tracksToExport, includeUTF8BOM: true)
            statusBanner = String(localized: "Exported \(countText(tracksToExport.count, "track")) to \(dest.lastPathComponent).")
            appState.showToast(String(localized: "CSV Export Complete"), detail: dest.lastPathComponent, file: dest)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export CSV."))
        }
    }

    private func exportLibraryJSON() async {
        guard let dest = NativeFilePanels.chooseSaveFile(
            title: String(localized: "Export Library to JSON"),
            defaultFilename: "SonoKeep-Library.json",
            allowedContentTypes: [.json],
            allowedExtensions: ["json"]
        ) else { return }

        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Saving \(dest.lastPathComponent)…"), canStop: false)
        defer { running.end(work) }
        do {
            let tracksToExport = exportEntireLibrary ? try await appState.wholeLibraryTracks() : appState.displayedTracks
            try await appState.database.exportTracksToJSON(url: dest, tracks: tracksToExport)
            statusBanner = String(localized: "Exported \(countText(tracksToExport.count, "track")) to \(dest.lastPathComponent).")
            appState.showToast(String(localized: "JSON Export Complete"), detail: dest.lastPathComponent, file: dest)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not export JSON."))
        }
    }
}
