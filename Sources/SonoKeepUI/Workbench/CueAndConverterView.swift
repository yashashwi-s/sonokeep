import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

public struct CueAndConverterView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum Mode: String, CaseIterable, Identifiable {
        case cueSheet = "CUE Sheet"
        case converter = "Format Converter"

        var id: String { rawValue }
    }

    struct EditableCueTrackRow: Identifiable, Equatable {
        let id = UUID()
        /// The track as read from the file, so what the editor does not show (its FILE, INDEX 00, REM lines) is kept.
        var source: CueTrack? = nil
        var number: Int
        var title: String
        var performer: String
        var index01Text: String
        var pregapText: String
        var isrc: String
        var songwriter: String
    }

    @State private var mode: Mode = .cueSheet

    // CUE Editor State
    @State private var cueSheetPath: String? = nil
    @State private var cueAudioFileName: String = ""
    @State private var cueAudioFileType: String = "WAVE"
    @State private var cueAlbumTitle: String = ""
    @State private var cueAlbumPerformer: String = ""
    @State private var cueGenre: String = ""
    @State private var cueDate: String = ""
    @State private var cueCatalog: String = ""
    @State private var cueComment: String = ""
    @State private var cueRows: [EditableCueTrackRow] = []
    @State private var loadedCueSheet: CueSheet?
    @State private var showRawCuePreview: Bool = false
    @State private var lastSavedCueSnapshot: String = ""
    @State private var showOverwriteCueConfirmation: Bool = false
    @State private var showDiscardCueConfirmation: Bool = false
    /// Opened once the unsaved edits are given up. Nil means a blank sheet.
    @State private var cueToOpen: URL? = nil
    @State private var libraryCueSheetPaths: [String] = []

    // CUE Splitter options
    @State private var splitPresetID: String = ConversionPreset.defaults[0].id
    @State private var splitOutputDir: String = ""
    @State private var splitPreserveArtwork: Bool = true
    @State private var isImporting: Bool = false
    @State private var isSplittingCue: Bool = false
    @State private var splitOutputURLs: [URL] = []

    // Format Converter State
    @State private var converterTracks: [Track] = []
    @State private var selectedPresetID: String = ConversionPreset.defaults[0].id
    @State private var customBitrateKbps: Int = 256
    @State private var customFlacLevel: Int = 5
    @State private var customSampleRate: Int = 0
    @State private var preserveTags: Bool = true
    @State private var preserveArtwork: Bool = true
    @State private var outputDirectoryPath: String = ""
    @State private var filenameTemplate: String = "%track:02d% %title%"
    @State private var isConverting: Bool = false
    @State private var conversionResults: [ConversionResult] = []

    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var activeConverterPreset: ConversionPreset {
        let base = ConversionPreset.defaults.first(where: { $0.id == selectedPresetID }) ?? ConversionPreset.defaults[0]
        var custom = base
        custom.preserveTags = preserveTags
        custom.preserveArtwork = preserveArtwork
        if base.targetFormat == .flac {
            custom.flacCompressionLevel = customFlacLevel
        }
        if !base.targetFormat.isLossless {
            custom.bitrateKbps = customBitrateKbps
        }
        custom.targetSampleRate = customSampleRate > 0 ? customSampleRate : nil
        return custom
    }

    private var activeSplitPreset: ConversionPreset {
        ConversionPreset.defaults.first(where: { $0.id == splitPresetID }) ?? ConversionPreset.defaults[0]
    }

    private var canOverwriteExistingCue: Bool {
        appState.preferences.tagWritePolicy == .canWriteTags
    }

    private var hasUnsavedCueChanges: Bool {
        guard !cueRows.isEmpty else { return false }
        return CueSheetEngine.serialize(buildCueSheet()) != lastSavedCueSnapshot
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let statusBanner {
                        WorkbenchNoticeBar(message: statusBanner, isError: false) { self.statusBanner = nil }
                    }
                    if let errorBanner {
                        WorkbenchNoticeBar(message: errorBanner, isError: true) { self.errorBanner = nil }
                    }

                    switch mode {
                    case .cueSheet:
                        cueSheetSection
                    case .converter:
                        formatConverterSection
                    }
                }
                .padding(14)
            }
        }
        .background(palette.background)
        .onChange(of: hasUnsavedCueChanges, initial: true) { _, unsaved in appState.setUnsavedInput(unsaved, on: .cueAndConverter) }
        .onDisappear {
            guard appState.pagesWithUnsavedInput.remove(.cueAndConverter) != nil else { return }
            appState.cueSheetDraft = CueSheetDraft(
                sheet: loadedCueSheet, edited: buildCueSheet(), rows: cueRows, saved: lastSavedCueSnapshot
            )
        }
        .onAppear {
            if let draft = appState.cueSheetDraft, cueRows.isEmpty { show(draft) }
            if converterTracks.isEmpty {
                converterTracks = appState.selectedTracks.filter { !$0.isOffline }
            }
            // The App Store version may only write where the user has chosen, so there it starts empty.
            if outputDirectoryPath.isEmpty, !AppDistribution.isMacAppStore {
                let musicDir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser
                outputDirectoryPath = musicDir.appendingPathComponent("SonoKeep Converted").path
                splitOutputDir = musicDir.appendingPathComponent("SonoKeep Split CUE").path
            }
        }
        .task(id: appState.libraryDataRevision) {
            let library = appState.allTracks
            let paths = await Task.detached(priority: .userInitiated) { cueSheetPaths(of: library) }.value
            guard !Task.isCancelled else { return }
            libraryCueSheetPaths = paths
            // Nobody asked for this sheet, so one that cannot be read (its drive may be away) says nothing.
            if cueRows.isEmpty, cueSheetPath == nil {
                let readable = await Task.detached(priority: .userInitiated) {
                    paths.first { (try? CueSheetEngine.parse(url: URL(fileURLWithPath: $0))) != nil }
                }.value
                guard !Task.isCancelled, cueRows.isEmpty, cueSheetPath == nil, let readable else { return }
                loadCueFile(at: URL(fileURLWithPath: readable))
            }
        }
        // Converting goes on while the user is on another page. Back here, the buttons still know it.
        .task {
            let running = appState.musicRoot.runningWork
            guard running.isRunning(.conversion) else { return }
            isConverting = true
            await running.waitUntilDone(.conversion)
            if !Task.isCancelled { isConverting = false }
        }
        .task {
            let running = appState.musicRoot.runningWork
            guard running.isRunning(.cueSplit) else { return }
            isSplittingCue = true
            await running.waitUntilDone(.cueSplit)
            if !Task.isCancelled { isSplittingCue = false }
        }
        .onChange(of: selectedPresetID) { newID in
            if let preset = ConversionPreset.defaults.first(where: { $0.id == newID }) {
                if let br = preset.bitrateKbps { customBitrateKbps = br }
                if let lvl = preset.flacCompressionLevel { customFlacLevel = lvl }
            }
        }
        .alert("Overwrite CUE Sheet?", isPresented: $showOverwriteCueConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Overwrite", role: .destructive) {
                saveCueSheet(saveAs: false)
            }
        } message: {
            let name = cueSheetPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "CUE file")
            Text("Replace \"\(name)\" on disk with your current CUE sheet changes?")
        }
        .alert("Discard Unsaved CUE Changes?", isPresented: $showDiscardCueConfirmation) {
            Button("Cancel", role: .cancel) {}
            if let cueToOpen {
                Button("Discard Changes", role: .destructive) { loadCueFile(at: cueToOpen) }
            } else {
                Button("Discard & Create Blank", role: .destructive) { createBlankCueSheet() }
            }
        } message: {
            Text(cueToOpen == nil
                ? "Creating a blank CUE sheet will discard your unsaved edits."
                : "Opening another CUE sheet will discard your unsaved edits.")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Text(mode == .cueSheet ? "CUE Sheet Editor & Splitter" : "Format Converter")
                .font(.subheadline.weight(.semibold))

            Spacer()

            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { m in
                    Text(LocalizedStringKey(m.rawValue)).tag(m)
                }
            }
            .segmentsOrMenu()
            .accessibilityLabel("CUE sheet or format converter mode")
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - CUE Sheet Section

    private var cueSheetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Source"), subtitle: cueSheetPath.map { URL(fileURLWithPath: $0).lastPathComponent }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button("Open .cue…") {
                            if let url = NativeFilePanels.chooseFile(title: String(localized: "Open CUE Sheet"), allowedExtensions: ["cue"]) {
                                openCueSheet(at: url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)

                        if !libraryCueSheetPaths.isEmpty {
                            Menu("Library (\(libraryCueSheetPaths.count))") {
                                ForEach(libraryCueSheetPaths, id: \.self) { path in
                                    Button(URL(fileURLWithPath: path).lastPathComponent) {
                                        openCueSheet(at: URL(fileURLWithPath: path))
                                    }
                                }
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                        }

                        Button("New Blank") {
                            if hasUnsavedCueChanges && !cueRows.isEmpty {
                                cueToOpen = nil
                                showDiscardCueConfirmation = true
                            } else {
                                createBlankCueSheet()
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("Save") {
                            if cueSheetPath != nil && canOverwriteExistingCue {
                                showOverwriteCueConfirmation = true
                            } else {
                                saveCueSheet(saveAs: false)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(cueRows.isEmpty || (cueSheetPath != nil && !canOverwriteExistingCue))
                        .help(
                            cueSheetPath != nil && !canOverwriteExistingCue
                                ? "Turn on Safe Tag Writing in Settings ▸ General to overwrite existing .cue files, or use Save As…."
                                : "Save CUE sheet"
                        )

                        Button("Save As…") { saveCueSheet(saveAs: true) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(cueRows.isEmpty)

                        Button {
                            Task { await importCueAsVirtualTracks() }
                        } label: {
                            if isImporting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Import Tracks")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isImporting || isSplittingCue || cueRows.isEmpty || cueSheetPath == nil)
                    }

                    if cueSheetPath != nil && !canOverwriteExistingCue {
                        HStack(spacing: 6) {
                            Image(systemName: "lock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Library Only mode: turn on Safe Tag Writing in Settings ▸ General to overwrite existing .cue files, or use Save As….")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Album Metadata")) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("Title:").font(.caption).foregroundStyle(.secondary)
                        TextField("Album Title", text: $cueAlbumTitle)
                        Text("Performer:").font(.caption).foregroundStyle(.secondary)
                        TextField("Album Performer", text: $cueAlbumPerformer)
                    }
                    GridRow {
                        Text("Audio File:").font(.caption).foregroundStyle(.secondary)
                        TextField("album.flac", text: $cueAudioFileName)
                        Text("Type:").font(.caption).foregroundStyle(.secondary)
                        Picker("File Type", selection: $cueAudioFileType) {
                            Text("WAVE").tag("WAVE")
                            Text("MP3").tag("MP3")
                            Text("AIFF").tag("AIFF")
                            Text("BINARY").tag("BINARY")
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 110, alignment: .leading)
                    }
                    GridRow {
                        Text("Genre:").font(.caption).foregroundStyle(.secondary)
                        TextField("Genre", text: $cueGenre)
                        Text("Date:").font(.caption).foregroundStyle(.secondary)
                        TextField("YYYY", text: $cueDate)
                    }
                    GridRow {
                        Text("Catalog:").font(.caption).foregroundStyle(.secondary)
                        TextField("UPC / EAN", text: $cueCatalog)
                        Text("Comment:").font(.caption).foregroundStyle(palette.secondaryInk)
                        TextField("Optional comment", text: $cueComment)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            }

            WorkbenchCard(title: String(localized: "Tracks (\(cueRows.count))"), subtitle: String(localized: "MM:SS:FF (75 frames/sec)")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("#").frame(width: 34, alignment: .leading)
                        Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Performer").frame(width: 160, alignment: .leading)
                        Text("INDEX 01").frame(width: 100, alignment: .leading)
                        Text("PREGAP").frame(width: 82, alignment: .leading)
                        Text("Dur").frame(width: 52, alignment: .trailing)
                        Text("").frame(width: 20)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                    if cueRows.isEmpty {
                        Text("Open a .cue file or click Add Track.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach($cueRows) { $row in
                            let rowIndex = cueRows.firstIndex(where: { $0.id == row.id }) ?? 0
                            let estDur: String = {
                                guard let start = CueSheetEngine.parseCueTimestamp(row.index01Text) else { return "" }
                                if rowIndex + 1 < cueRows.count,
                                   let nextStart = CueSheetEngine.parseCueTimestamp(cueRows[rowIndex + 1].index01Text),
                                   nextStart >= start {
                                    return WorkbenchFormatters.duration(nextStart - start)
                                }
                                return String(localized: "End")
                            }()

                            HStack(spacing: 6) {
                                TextField("#", value: $row.number, format: .number)
                                    .frame(width: 34)
                                TextField("Title", text: $row.title)
                                    .frame(maxWidth: .infinity)
                                TextField("Performer", text: $row.performer)
                                    .frame(width: 160)
                                TextField("00:00:00", text: $row.index01Text)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(width: 100)
                                TextField("Optional", text: $row.pregapText)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(width: 82)
                                Text(estDur)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .trailing)
                                Button {
                                    cueRows.removeAll { $0.id == row.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.plain)
                                .frame(width: 22)
                                .accessibilityLabel("Remove track \(row.number)")
                            }
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        }
                    }

                    HStack {
                        Button("Add Track") {
                            let nextNum = (cueRows.map(\.number).max() ?? 0) + 1
                            let lastSec = cueRows.last.flatMap { CueSheetEngine.parseCueTimestamp($0.index01Text) } ?? 0
                            cueRows.append(EditableCueTrackRow(
                                number: nextNum,
                                title: String(localized: "Track \(nextNum)"),
                                performer: cueAlbumPerformer,
                                index01Text: CueSheetEngine.formatCueTimestamp(cueRows.isEmpty ? 0 : lastSec + 180),
                                pregapText: "",
                                isrc: "",
                                songwriter: ""
                            ))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        DisclosureGroup("Raw .cue Preview", isExpanded: $showRawCuePreview) {
                            ScrollView {
                                Text(CueSheetEngine.serialize(buildCueSheet()))
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                            }
                            .frame(maxHeight: 140)
                            .background(palette.background)
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                        }
                        .font(.caption)
                        .frame(maxWidth: 420)
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Split CUE into Files")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("Preset:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Preset", selection: $splitPresetID) {
                            ForEach(ConversionPreset.defaults) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 210, alignment: .leading)

                        Toggle("Embed cover art", isOn: $splitPreserveArtwork)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    HStack(spacing: 6) {
                        Text("Folder:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("/Users/…/Split", text: $splitOutputDir)
                            .disabled(AppDistribution.isMacAppStore)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                        Button("Choose…") {
                            if let url = NativeFilePanels.chooseDirectory(title: String(localized: "Choose CUE Split Output Folder")) {
                                splitOutputDir = url.path
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            startSplitCueSheet()
                        } label: {
                            if isSplittingCue {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Split (\(cueRows.count))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isSplittingCue || cueRows.isEmpty || cueSheetPath == nil || splitOutputDir.isEmpty)
                    }

                    if !splitOutputURLs.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Created \(countText(splitOutputURLs.count, "file")):")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(splitOutputURLs, id: \.self) { url in
                                Text(url.lastPathComponent)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Format Converter Section

    private var formatConverterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Queue (\(countText(converterTracks.count, "track")))")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Button("Load Selected (\(appState.selectedTracks.count))") {
                            converterTracks = appState.selectedTracks.filter { !$0.isOffline }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isConverting)

                        Button("Load View (\(appState.displayedTracks.count))") {
                            converterTracks = appState.displayedTracks.filter { !$0.isOffline }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isConverting)

                        Button("Add Files…") {
                            let urls = NativeFilePanels.chooseMultipleFiles(
                                title: String(localized: "Select Audio Files to Convert"),
                                allowedExtensions: Array(AudioFormat.supportedExtensions)
                            )
                            Task {
                                let added = await Task.detached(priority: .userInitiated) {
                                    urls.compactMap { try? MetadataIO.readTrack(at: $0).0 }
                                }.value
                                let known = Set(converterTracks.map(\.filePath))
                                converterTracks += added.filter { !known.contains($0.filePath) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isConverting)

                        Spacer()

                        if !converterTracks.isEmpty {
                            Button("Clear") { converterTracks = [] }
                                .buttonStyle(.textLink)
                                .font(.caption)
                                .disabled(isConverting)
                        }
                    }

                    if converterTracks.isEmpty {
                        Text("No tracks queued.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(converterTracks) { track in
                                    HStack(spacing: 8) {
                                        Text(track.displayTitle)
                                            .font(.caption)
                                            .lineLimit(1)
                                        Text("· \(track.artistDisplay)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        AudioFormatPill(track: track)
                                        Button {
                                            converterTracks.removeAll { $0.id == track.id }
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isConverting)
                                        .accessibilityLabel("Remove \(track.displayTitle) from conversion queue")
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    Divider()
                                }
                            }
                        }
                        .background(palette.background)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )
                        .frame(minHeight: 72, maxHeight: 180)
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Encoding & Output")) {
                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text("Preset:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Target Preset", selection: $selectedPresetID) {
                                ForEach(ConversionPreset.defaults) { preset in
                                    Text(preset.name).tag(preset.id)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 240, alignment: .leading)
                        }

                        if activeConverterPreset.targetFormat == .flac {
                            GridRow {
                                Text("Compression:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Slider(value: Binding(
                                        get: { Double(customFlacLevel) },
                                        set: { customFlacLevel = Int(clamped: $0.rounded()) }
                                    ), in: 0...12, step: 1)
                                    .controlSize(.small)
                                    .frame(width: 150)
                                    .accessibilityLabel("FLAC compression level")
                                    .accessibilityValue("Level \(customFlacLevel)")
                                    Text("Level \(customFlacLevel)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else if !activeConverterPreset.targetFormat.isLossless {
                            GridRow {
                                Text("Bitrate:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("Bitrate", selection: $customBitrateKbps) {
                                    ForEach([128, 160, 192, 256, 320], id: \.self) { br in
                                        Text("\(br) kbps").tag(br)
                                    }
                                }
                                .labelsHidden()
                                .controlSize(.small)
                                .frame(width: 120, alignment: .leading)
                            }
                        }

                        GridRow {
                            Text("Sample Rate:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Sample Rate", selection: $customSampleRate) {
                                Text("Original").tag(0)
                                Text("44.1 kHz").tag(44100)
                                Text("48 kHz").tag(48000)
                                Text("88.2 kHz").tag(88200)
                                Text("96 kHz").tag(96000)
                                Text("192 kHz").tag(192000)
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 140, alignment: .leading)
                        }

                        GridRow {
                            Text("Metadata:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 14) {
                                Toggle("Preserve tags", isOn: $preserveTags)
                                Toggle("Preserve artwork", isOn: $preserveArtwork)
                            }
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        }

                        GridRow {
                            Text("Output Folder:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                TextField("/Users/…/Converted", text: $outputDirectoryPath)
                                    .disabled(AppDistribution.isMacAppStore)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption, design: .monospaced))
                                Button("Choose…") {
                                    if let url = NativeFilePanels.chooseDirectory(title: String(localized: "Choose Output Folder")) {
                                        outputDirectoryPath = url.path
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        GridRow {
                            Text("Filename:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                TextField("%track:02d% %title%", text: $filenameTemplate)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption, design: .monospaced))
                                if let sample = converterTracks.first {
                                    let stem = FileOrganizer.sanitizePathComponent(TagWorkbench.formatTemplate(filenameTemplate, for: sample))
                                    Text("\(stem).\(activeConverterPreset.targetFormat.defaultFileExtension)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .disabled(isConverting)

                    HStack {
                        Spacer()
                        Button {
                            startBatchConversion()
                        } label: {
                            if isConverting {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.small)
                                    Text("Converting…")
                                }
                            } else {
                                Text("Convert \(countText(converterTracks.count, "Track"))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isConverting || converterTracks.isEmpty || outputDirectoryPath.isEmpty)
                    }
                }
            }

            if !conversionResults.isEmpty {
                WorkbenchCard(title: String(localized: "Completed (\(conversionResults.count))")) {
                    VStack(spacing: 0) {
                        ForEach(conversionResults, id: \.outputPath) { res in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(URL(fileURLWithPath: res.outputPath).lastPathComponent)
                                        .font(.caption)
                                        .lineLimit(1)
                                    if let turnedDown = res.turnedDownDb {
                                        Text("Turned down by \(shownNumber("%.1f", turnedDown)) dB, so that no peak is cut off")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                AudioFormatPill(track: res.outputTrack)
                                Text(WorkbenchFormatters.byteCount(res.outputTrack.fileSize))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - CUE Actions

    private func openCueSheet(at url: URL) {
        if hasUnsavedCueChanges {
            cueToOpen = url
            showDiscardCueConfirmation = true
        } else {
            loadCueFile(at: url)
        }
    }

    private func loadCueFile(at url: URL) {
        errorBanner = nil
        statusBanner = nil
        do {
            let sheet = try CueSheetEngine.parse(url: url)
            loadedCueSheet = sheet
            cueSheetPath = url.path
            cueAudioFileName = sheet.audioFileName
            cueAudioFileType = sheet.audioFileType
            cueAlbumTitle = sheet.albumTitle
            cueAlbumPerformer = sheet.albumPerformer
            cueGenre = sheet.genre ?? ""
            cueDate = sheet.date ?? ""
            cueCatalog = sheet.catalog ?? ""
            cueComment = sheet.comment ?? ""
            cueRows = sheet.tracks.map { t in
                EditableCueTrackRow(
                    source: t,
                    number: t.number,
                    title: t.title,
                    performer: t.performer ?? "",
                    index01Text: CueSheetEngine.formatCueTimestamp(t.index01Seconds),
                    pregapText: t.pregapSeconds.map { CueSheetEngine.formatCueTimestamp($0) } ?? "",
                    isrc: t.isrc ?? "",
                    songwriter: t.songwriter ?? ""
                )
            }
            splitOutputURLs = []
            lastSavedCueSnapshot = CueSheetEngine.serialize(buildCueSheet())
            statusBanner = String(localized: "Loaded \"\(url.lastPathComponent)\" (\(countText(cueRows.count, "track"))).")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not parse CUE sheet."))
        }
    }

    private func show(_ draft: CueSheetDraft) {
        appState.cueSheetDraft = nil
        loadedCueSheet = draft.sheet
        cueSheetPath = draft.edited.sheetPath
        cueAudioFileName = draft.edited.audioFileName
        cueAudioFileType = draft.edited.audioFileType
        cueAlbumTitle = draft.edited.albumTitle
        cueAlbumPerformer = draft.edited.albumPerformer
        cueGenre = draft.edited.genre ?? ""
        cueDate = draft.edited.date ?? ""
        cueCatalog = draft.edited.catalog ?? ""
        cueComment = draft.edited.comment ?? ""
        cueRows = draft.rows
        lastSavedCueSnapshot = draft.saved
        statusBanner = String(localized: "Unsaved changes")
    }

    private func createBlankCueSheet() {
        loadedCueSheet = nil
        cueSheetPath = nil
        cueAudioFileName = "album.flac"
        cueAudioFileType = "WAVE"
        cueAlbumTitle = String(localized: "Untitled Album")
        cueAlbumPerformer = "Artist"
        cueGenre = ""
        cueDate = ""
        cueCatalog = ""
        cueComment = ""
        cueRows = [
            EditableCueTrackRow(number: 1, title: "Track 1", performer: "Artist", index01Text: "00:00:00", pregapText: "", isrc: "", songwriter: ""),
            EditableCueTrackRow(number: 2, title: "Track 2", performer: "Artist", index01Text: "03:30:00", pregapText: "", isrc: "", songwriter: "")
        ]
        lastSavedCueSnapshot = CueSheetEngine.serialize(buildCueSheet())
    }

    private func buildCueSheet() -> CueSheet {
        let loadedFileName = loadedCueSheet?.audioFileName
        let tracks: [CueTrack] = cueRows.map { row in
            var track = row.source ?? CueTrack(number: row.number, title: row.title, index01Seconds: 0)
            track.number = row.number
            track.title = row.title
            track.performer = row.performer.isEmpty ? nil : row.performer
            track.songwriter = row.songwriter.isEmpty ? nil : row.songwriter
            track.isrc = row.isrc.isEmpty ? nil : row.isrc
            track.pregapSeconds = row.pregapText.isEmpty ? nil : CueSheetEngine.parseCueTimestamp(row.pregapText)
            track.index01Seconds = CueSheetEngine.parseCueTimestamp(row.index01Text) ?? 0
            if let index00 = track.index00Seconds, index00 > track.index01Seconds { track.index00Seconds = nil }
            // The parser notes the file on every track. Follow a rename of the sheet's own file.
            if let loadedFileName, loadedFileName != cueAudioFileName,
               track.remFields[CueSheetEngine.trackFileRemKey] == loadedFileName {
                track.remFields[CueSheetEngine.trackFileRemKey] = cueAudioFileName
            }
            return track
        }
        var sheet = loadedCueSheet ?? CueSheet(audioFileName: cueAudioFileName)
        sheet.sheetPath = cueSheetPath
        sheet.audioFileName = cueAudioFileName
        sheet.audioFileType = cueAudioFileType
        sheet.albumTitle = cueAlbumTitle
        sheet.albumPerformer = cueAlbumPerformer
        sheet.catalog = cueCatalog.isEmpty ? nil : cueCatalog
        sheet.genre = cueGenre.isEmpty ? nil : cueGenre
        sheet.date = cueDate.isEmpty ? nil : cueDate
        sheet.comment = cueComment.isEmpty ? nil : cueComment
        sheet.tracks = tracks
        return sheet
    }

    /// Says which time is wrong. Nothing is written or cut then.
    private func everyCueTimeCanBeRead() -> Bool {
        guard let number = firstCueTrackWithUnreadableTime(cueRows.map { ($0.number, $0.index01Text, $0.pregapText) }) else { return true }
        statusBanner = nil
        errorBanner = String(localized: "The time of track \(number) cannot be read. Write it like 03:25:00 (minutes, seconds, frames).")
        return false
    }

    private func saveCueSheet(saveAs: Bool) {
        errorBanner = nil
        statusBanner = nil
        guard everyCueTimeCanBeRead() else { return }
        let effectiveSaveAs = saveAs || (cueSheetPath != nil && !canOverwriteExistingCue)
        let targetURL: URL?
        if !effectiveSaveAs, let existing = cueSheetPath {
            targetURL = URL(fileURLWithPath: existing)
        } else {
            let defaultName = cueAlbumTitle.isEmpty ? "album.cue" : "\(FileOrganizer.sanitizePathComponent(cueAlbumTitle)).cue"
            targetURL = NativeFilePanels.chooseSaveFile(
                title: String(localized: "Save CUE Sheet"),
                defaultFilename: defaultName,
                allowedExtensions: ["cue"]
            )
        }
        guard let url = targetURL else { return }

        if !canOverwriteExistingCue, FileManager.default.fileExists(atPath: url.path) {
            errorBanner = String(localized: "Library Only mode: turn on Safe Tag Writing in Settings ▸ General to overwrite existing .cue files.")
            return
        }

        var sheet = buildCueSheet()
        sheet.sheetPath = url.path
        let serialized = CueSheetEngine.serialize(sheet)
        do {
            try serialized.write(to: url, atomically: true, encoding: .utf8)
            cueSheetPath = url.path
            lastSavedCueSnapshot = serialized
            statusBanner = String(localized: "Saved \(url.lastPathComponent).")
            appState.showToast(String(localized: "CUE Sheet Saved"), detail: url.lastPathComponent)
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save CUE sheet."))
        }
    }

    private func matchingSourceID(for urls: [URL]) -> UUID? {
        let candidatePaths = urls.map { $0.standardizedFileURL.path }
        var bestMatch: (id: UUID, length: Int)? = nil
        for source in appState.sources {
            let root = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
            guard !root.isEmpty else { continue }
            let normalizedRoot = root.hasSuffix("/") ? root : root + "/"
            for candidate in candidatePaths {
                if candidate == root || candidate.hasPrefix(normalizedRoot) {
                    if bestMatch == nil || root.count > bestMatch!.length {
                        bestMatch = (source.id, root.count)
                    }
                }
            }
        }
        return bestMatch?.id
    }

    private func importCueAsVirtualTracks() async {
        guard !isImporting, let path = cueSheetPath, everyCueTimeCanBeRead() else { return }
        isImporting = true
        defer { isImporting = false }
        errorBanner = nil
        statusBanner = nil
        let sheetURL = URL(fileURLWithPath: path)
        let sheet = buildCueSheet()
        let audioURL = sheetURL.deletingLastPathComponent().appendingPathComponent(sheet.audioFileName)
        let owningSourceID = matchingSourceID(for: [audioURL, sheetURL])

        do {
            let count = try await appState.importCueSheet(sheet, audioURL: audioURL, sourceID: owningSourceID)
            statusBanner = String(localized: "Imported \(countText(count, "CUE track")).")
            appState.showToast(String(localized: "CUE Imported"), detail: String(localized: "\(countText(count, "virtual track")) added"))
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import CUE virtual tracks."))
        }
    }

    private func startSplitCueSheet() {
        guard let path = cueSheetPath, !isSplittingCue, everyCueTimeCanBeRead() else { return }
        isSplittingCue = true
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Splitting \(countText(cueRows.count, "CUE track"))…"), total: cueRows.count, kind: .cueSplit)
        let state = appState
        let task = Task {
            await runSplitCueSheet(path, work: work, state: state)
            running.end(work)
        }
        running.whenStopped(work) { task.cancel() }
    }

    /// `state` is handed in, because the page may be closed long before this ends.
    private func runSplitCueSheet(_ path: String, work: WorkCounter, state: AppState) async {
        errorBanner = nil
        statusBanner = nil
        splitOutputURLs = []
        defer { isSplittingCue = false }

        let sheetURL = URL(fileURLWithPath: path)
        let sheet = buildCueSheet()
        let audioURL = sheetURL.deletingLastPathComponent().appendingPathComponent(sheet.audioFileName)
        let outDir = folderURL(typed: splitOutputDir)

        var artworkData: Data? = nil
        if splitPreserveArtwork {
            artworkData = await Task.detached(priority: .userInitiated) {
                (try? MetadataIO.extractArtworks(from: audioURL))?.first?.data
            }.value
        }

        do {
            let urls = try await CueSheetEngine.splitCueSheet(
                sheet,
                audioURL: audioURL,
                outputDirectory: outDir,
                preset: activeSplitPreset,
                preserveArtwork: artworkData,
                onProgress: { written, total in work.set(done: written, total: total) }
            )
            splitOutputURLs = urls
            statusBanner = String(localized: "Split CUE into \(countText(urls.count, "file")) (\(activeSplitPreset.targetFormat.displayName)).")
            state.showToast(String(localized: "CUE Split Complete"), detail: String(localized: "\(countText(urls.count, "file")) written"))
        } catch {
            if work.stopRequested {
                statusBanner = String(localized: "CUE split cancelled.")
                state.showToast(String(localized: "Stopped"), detail: String(localized: "\(countText(work.count.done, "file")) completed before stopping."))
                return
            }
            let message = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not split CUE sheet."))
            errorBanner = message
            state.showToast(String(localized: "CUE Split Failed"), detail: message, isError: true)
        }
    }

    // MARK: - Converter Action

    private func startBatchConversion() {
        let queue = converterTracks
        guard !queue.isEmpty, !isConverting else { return }
        isConverting = true
        let running = appState.musicRoot.runningWork
        let work = running.begin(
            String(localized: "Converting \(countText(queue.count, "track"))…"), total: queue.count, kind: .conversion
        )
        let state = appState
        let task = Task {
            await runBatchConversion(queue, work: work, state: state)
            running.end(work)
        }
        running.whenStopped(work) { task.cancel() }
    }

    /// The song as the library has it now: with its lyrics, which the rows of a list leave out, and with what was edited since
    /// it was put into the queue. The pictures are nil unless the library has a cover that is not in the file.
    nonisolated static func asKeptInLibrary(_ queued: Track, database: LibraryDatabase) async -> (song: Track, pictures: [EmbeddedArtwork]?) {
        guard let song = try? await database.fetchTrack(id: queued.id) else { return (queued, nil) }
        guard song.userEditedFields.contains(TrackMetadataField.artwork.rawValue), let hash = song.artworkHash, !hash.isEmpty,
              let cover = try? await database.fetchArtwork(hash: hash) else { return (song, nil) }
        let inFile = (try? MetadataIO.extractArtworks(from: URL(fileURLWithPath: song.filePath))) ?? []
        return (song, MetadataIO.pictures(inFile, withFrontCover: cover.data))
    }

    /// `state` is handed in, because the page may be closed long before this ends.
    private func runBatchConversion(_ queue: [Track], work: WorkCounter, state: AppState) async {
        conversionResults = []
        errorBanner = nil
        statusBanner = nil
        defer { isConverting = false }

        let outDir = folderURL(typed: outputDirectoryPath)
        let preset = activeConverterPreset
        let pattern = filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "%track:02d% %title%"
            : filenameTemplate

        var completedResults: [ConversionResult] = []
        var failedCount = 0
        var lastError: String?

        for (index, track) in queue.enumerated() {
            if Task.isCancelled { break }
            work.set(done: index)
            do {
                let (song, pictures) = await Self.asKeptInLibrary(track, database: state.database)
                let batch = try await FormatConverter.convertBatch(
                    tracks: [song],
                    outputDirectory: outDir,
                    preset: preset,
                    filenamePattern: pattern,
                    artworksByTrackID: pictures.map { [song.id: $0] } ?? [:]
                )
                completedResults.append(contentsOf: batch)
                conversionResults = completedResults
            } catch {
                if Task.isCancelled { break }
                failedCount += 1
                lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not convert \(track.displayTitle)."))
            }
            work.set(done: index + 1)
        }

        if Task.isCancelled {
            statusBanner = String(localized: "Conversion cancelled after \(completedResults.count) of \(countText(queue.count, "track")).")
            state.showToast(String(localized: "Conversion Cancelled"), detail: String(localized: "\(countText(completedResults.count, "file")) completed before stopping."))
        } else if failedCount > 0 {
            let detail = lastError ?? String(localized: "Some tracks could not be converted.")
            errorBanner = String(localized: "\(failedCount) of \(queue.count) failed. \(detail)")
            if !completedResults.isEmpty {
                statusBanner = String(localized: "Converted \(completedResults.count) of \(countText(queue.count, "track")) to \(preset.targetFormat.displayName).")
            }
            state.showToast(String(localized: "Conversion Finished with Errors"), detail: detail, isError: true)
        } else {
            statusBanner = String(localized: "Converted \(countText(completedResults.count, "track")) to \(preset.targetFormat.displayName).")
            state.showToast(String(localized: "Conversion Complete"), detail: String(localized: "\(countText(completedResults.count, "file")) converted"))
        }
    }
}

/// A CUE sheet with changes that are not saved, kept while another page is open.
struct CueSheetDraft {
    /// As it was read, nil for a new one.
    let sheet: CueSheet?
    let edited: CueSheet
    /// As typed: a time that cannot be read is not in `edited`.
    let rows: [CueAndConverterView.EditableCueTrackRow]
    let saved: String
}

/// Every CUE sheet the songs of the library come from.
func cueSheetPaths(of library: [Track]) -> [String] {
    var paths: Set<String> = []
    for index in library.indices {
        if let path = library[index].cueSheetPath, !path.isEmpty { paths.insert(path) }
    }
    return paths.sorted()
}
