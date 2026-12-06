import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

public struct CueAndConverterView: View {
    @EnvironmentObject var appState: AppState

    private enum Mode: String, CaseIterable, Identifiable {
        case cueSheet = "CUE Sheet"
        case converter = "Format Converter"

        var id: String { rawValue }
    }

    private struct EditableCueTrackRow: Identifiable {
        let id = UUID()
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
    @State private var showRawCuePreview: Bool = false

    // CUE Splitter options
    @State private var splitPresetID: String = ConversionPreset.defaults[0].id
    @State private var splitOutputDir: String = ""
    @State private var splitPreserveArtwork: Bool = true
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
    @State private var conversionProgress: Double = 0
    @State private var conversionResults: [ConversionResult] = []

    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var libraryCueSheetPaths: [String] {
        let paths = Set(appState.allTracks.compactMap(\.cueSheetPath).filter { !$0.isEmpty })
        return paths.sorted()
    }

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
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if converterTracks.isEmpty {
                converterTracks = appState.selectedTracks.filter { !$0.isOffline }
            }
            if outputDirectoryPath.isEmpty {
                let musicDir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser
                outputDirectoryPath = musicDir.appendingPathComponent("SonoKeep Converted").path
                splitOutputDir = musicDir.appendingPathComponent("SonoKeep Split CUE").path
            }
            if cueRows.isEmpty, let firstCue = libraryCueSheetPaths.first {
                loadCueFile(at: URL(fileURLWithPath: firstCue))
            }
        }
        .onChange(of: selectedPresetID) { _, newID in
            if let preset = ConversionPreset.defaults.first(where: { $0.id == newID }) {
                if let br = preset.bitrateKbps { customBitrateKbps = br }
                if let lvl = preset.flacCompressionLevel { customFlacLevel = lvl }
            }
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
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 240)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - CUE Sheet Section

    private var cueSheetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: "Source", subtitle: cueSheetPath) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button("Open .cue…") {
                            if let url = NativeFilePanels.chooseFile(title: "Open CUE Sheet", allowedExtensions: ["cue"]) {
                                loadCueFile(at: url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        if !libraryCueSheetPaths.isEmpty {
                            Menu("Library (\(libraryCueSheetPaths.count))") {
                                ForEach(libraryCueSheetPaths, id: \.self) { path in
                                    Button(URL(fileURLWithPath: path).lastPathComponent) {
                                        loadCueFile(at: URL(fileURLWithPath: path))
                                    }
                                }
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                        }

                        Button("New Blank") { createBlankCueSheet() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Spacer()

                        Button("Save") { saveCueSheet(saveAs: false) }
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

                        Button("Import Tracks") {
                            Task { await importCueAsVirtualTracks() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(cueRows.isEmpty || cueSheetPath == nil)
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

            WorkbenchCard(title: "Album Metadata") {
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
                        .frame(width: 110)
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
                        Text("Comment:").font(.caption).foregroundStyle(.secondary)
                        TextField("REM COMMENT", text: $cueComment)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            }

            WorkbenchCard(title: "Tracks (\(cueRows.count))", subtitle: "MM:SS:FF (75 frames/sec)") {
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
                                return "End"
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
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .frame(width: 20)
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
                                title: "Track \(nextNum)",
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
                            .background(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                            )
                        }
                        .font(.caption)
                        .frame(maxWidth: 420)
                    }
                }
            }

            WorkbenchCard(title: "Split CUE into Files") {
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
                        .frame(width: 210)

                        Toggle("Embed cover art", isOn: $splitPreserveArtwork)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    HStack(spacing: 6) {
                        Text("Folder:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("/Users/…/Split", text: $splitOutputDir)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                        Button("Choose…") {
                            if let url = NativeFilePanels.chooseDirectory(title: "Choose CUE Split Output Folder") {
                                splitOutputDir = url.path
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { await runSplitCueSheet() }
                        } label: {
                            if isSplittingCue {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Split (\(cueRows.count))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSplittingCue || cueRows.isEmpty || cueSheetPath == nil || splitOutputDir.isEmpty)
                    }

                    if !splitOutputURLs.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Created \(splitOutputURLs.count) \(splitOutputURLs.count == 1 ? "file" : "files"):")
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
            WorkbenchCard(title: "Queue (\(converterTracks.count) tracks)") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Button("Load Selected (\(appState.selectedTracks.count))") {
                            converterTracks = appState.selectedTracks.filter { !$0.isOffline }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Load View (\(appState.displayedTracks.count))") {
                            converterTracks = appState.displayedTracks.filter { !$0.isOffline }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Add Files…") {
                            let urls = NativeFilePanels.chooseMultipleFiles(
                                title: "Select Audio Files to Convert",
                                allowedExtensions: Array(AudioFormat.supportedExtensions)
                            )
                            for url in urls {
                                if let (track, _) = try? MetadataIO.readTrack(at: url),
                                   !converterTracks.contains(where: { $0.filePath == track.filePath }) {
                                    converterTracks.append(track)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        if !converterTracks.isEmpty {
                            Button("Clear") { converterTracks = [] }
                                .buttonStyle(.link)
                                .font(.caption)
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
                                                .foregroundStyle(.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    Divider()
                                }
                            }
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        )
                        .frame(minHeight: 72, maxHeight: 180)
                    }
                }
            }

            WorkbenchCard(title: "Encoding & Output") {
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
                            .frame(width: 240)
                        }

                        if activeConverterPreset.targetFormat == .flac {
                            GridRow {
                                Text("Compression:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Slider(value: Binding(
                                        get: { Double(customFlacLevel) },
                                        set: { customFlacLevel = Int($0.rounded()) }
                                    ), in: 0...12, step: 1)
                                    .controlSize(.small)
                                    .frame(width: 150)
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
                                .frame(width: 120)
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
                            .frame(width: 140)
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
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption, design: .monospaced))
                                Button("Choose…") {
                                    if let url = NativeFilePanels.chooseDirectory(title: "Choose Output Folder") {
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

                    if isConverting {
                        ProgressView(value: conversionProgress, total: 1.0)
                    }

                    HStack {
                        Spacer()
                        Button {
                            Task { await runBatchConversion() }
                        } label: {
                            if isConverting {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.small)
                                    Text("Converting…")
                                }
                            } else {
                                Text("Convert \(converterTracks.count) \(converterTracks.count == 1 ? "Track" : "Tracks")")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isConverting || converterTracks.isEmpty || outputDirectoryPath.isEmpty)
                    }
                }
            }

            if !conversionResults.isEmpty {
                WorkbenchCard(title: "Completed (\(conversionResults.count))") {
                    VStack(spacing: 0) {
                        ForEach(conversionResults, id: \.outputPath) { res in
                            HStack(spacing: 8) {
                                Text(URL(fileURLWithPath: res.outputPath).lastPathComponent)
                                    .font(.caption)
                                    .lineLimit(1)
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

    private func loadCueFile(at url: URL) {
        errorBanner = nil
        statusBanner = nil
        do {
            let sheet = try CueSheetEngine.parse(url: url)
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
            statusBanner = "Loaded \"\(url.lastPathComponent)\" (\(cueRows.count) tracks)."
        } catch {
            errorBanner = "Failed to parse CUE sheet: \(error.localizedDescription)"
        }
    }

    private func createBlankCueSheet() {
        cueSheetPath = nil
        cueAudioFileName = "album.flac"
        cueAudioFileType = "WAVE"
        cueAlbumTitle = "Untitled Album"
        cueAlbumPerformer = "Artist"
        cueGenre = ""
        cueDate = ""
        cueCatalog = ""
        cueComment = ""
        cueRows = [
            EditableCueTrackRow(number: 1, title: "Track 1", performer: "Artist", index01Text: "00:00:00", pregapText: "", isrc: "", songwriter: ""),
            EditableCueTrackRow(number: 2, title: "Track 2", performer: "Artist", index01Text: "03:30:00", pregapText: "", isrc: "", songwriter: "")
        ]
    }

    private func buildCueSheet() -> CueSheet {
        let tracks: [CueTrack] = cueRows.map { row in
            CueTrack(
                number: row.number,
                title: row.title,
                performer: row.performer.isEmpty ? nil : row.performer,
                songwriter: row.songwriter.isEmpty ? nil : row.songwriter,
                isrc: row.isrc.isEmpty ? nil : row.isrc,
                pregapSeconds: row.pregapText.isEmpty ? nil : CueSheetEngine.parseCueTimestamp(row.pregapText),
                index01Seconds: CueSheetEngine.parseCueTimestamp(row.index01Text) ?? 0
            )
        }
        return CueSheet(
            sheetPath: cueSheetPath,
            audioFileName: cueAudioFileName,
            audioFileType: cueAudioFileType,
            albumTitle: cueAlbumTitle,
            albumPerformer: cueAlbumPerformer,
            catalog: cueCatalog.isEmpty ? nil : cueCatalog,
            genre: cueGenre.isEmpty ? nil : cueGenre,
            date: cueDate.isEmpty ? nil : cueDate,
            comment: cueComment.isEmpty ? nil : cueComment,
            tracks: tracks
        )
    }

    private func saveCueSheet(saveAs: Bool) {
        errorBanner = nil
        statusBanner = nil
        let effectiveSaveAs = saveAs || (cueSheetPath != nil && !canOverwriteExistingCue)
        let targetURL: URL?
        if !effectiveSaveAs, let existing = cueSheetPath {
            targetURL = URL(fileURLWithPath: existing)
        } else {
            let defaultName = cueAlbumTitle.isEmpty ? "album.cue" : "\(FileOrganizer.sanitizePathComponent(cueAlbumTitle)).cue"
            targetURL = NativeFilePanels.chooseSaveFile(
                title: "Save CUE Sheet",
                defaultFilename: defaultName,
                allowedExtensions: ["cue"]
            )
        }
        guard let url = targetURL else { return }

        if !canOverwriteExistingCue, FileManager.default.fileExists(atPath: url.path) {
            errorBanner = "Library Only mode: turn on Safe Tag Writing in Settings ▸ General to overwrite existing .cue files."
            return
        }

        var sheet = buildCueSheet()
        sheet.sheetPath = url.path
        let serialized = CueSheetEngine.serialize(sheet)
        do {
            try serialized.write(to: url, atomically: true, encoding: .utf8)
            cueSheetPath = url.path
            statusBanner = "Saved \(url.lastPathComponent)."
            appState.showToast("CUE Sheet Saved", detail: url.lastPathComponent)
        } catch {
            errorBanner = "Failed to save CUE sheet: \(error.localizedDescription)"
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
        guard let path = cueSheetPath else { return }
        errorBanner = nil
        statusBanner = nil
        let sheetURL = URL(fileURLWithPath: path)
        let sheet = buildCueSheet()
        let audioURL = sheetURL.deletingLastPathComponent().appendingPathComponent(sheet.audioFileName)
        let owningSourceID = matchingSourceID(for: [audioURL, sheetURL])

        do {
            let virtualTracks = try CueSheetEngine.expandToVirtualTracks(
                sheet,
                audioURL: audioURL,
                sourceID: owningSourceID
            )
            try await appState.database.upsertTracks(virtualTracks)
            await appState.reloadTracksFromDatabase()
            statusBanner = "Imported \(virtualTracks.count) CUE \(virtualTracks.count == 1 ? "track" : "tracks")."
            appState.showToast("CUE Imported", detail: "\(virtualTracks.count) virtual tracks added")
        } catch {
            errorBanner = "CUE virtual track import failed: \(error.localizedDescription)"
        }
    }

    private func runSplitCueSheet() async {
        guard let path = cueSheetPath else { return }
        isSplittingCue = true
        errorBanner = nil
        statusBanner = nil
        splitOutputURLs = []
        defer { isSplittingCue = false }

        let sheetURL = URL(fileURLWithPath: path)
        let sheet = buildCueSheet()
        let audioURL = sheetURL.deletingLastPathComponent().appendingPathComponent(sheet.audioFileName)
        let outDir = URL(fileURLWithPath: splitOutputDir)

        var artworkData: Data? = nil
        if splitPreserveArtwork {
            artworkData = (try? MetadataIO.extractArtworks(from: audioURL).first?.data)
        }

        do {
            let urls = try await CueSheetEngine.splitCueSheet(
                sheet,
                audioURL: audioURL,
                outputDirectory: outDir,
                preset: activeSplitPreset,
                preserveArtwork: artworkData
            )
            splitOutputURLs = urls
            statusBanner = "Split CUE into \(urls.count) \(activeSplitPreset.targetFormat.displayName) \(urls.count == 1 ? "file" : "files")."
            appState.showToast("CUE Split Complete", detail: "\(urls.count) files written")
        } catch {
            errorBanner = "CUE split failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Converter Action

    private func runBatchConversion() async {
        guard !converterTracks.isEmpty else { return }
        isConverting = true
        conversionProgress = 0.15
        conversionResults = []
        errorBanner = nil
        statusBanner = nil
        defer { isConverting = false }

        let outDir = URL(fileURLWithPath: outputDirectoryPath)
        let preset = activeConverterPreset
        let pattern = filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "%track:02d% %title%"
            : filenameTemplate

        do {
            let results = try await FormatConverter.convertBatch(
                tracks: converterTracks,
                outputDirectory: outDir,
                preset: preset,
                filenamePattern: pattern
            )
            conversionProgress = 1.0
            conversionResults = results
            statusBanner = "Converted \(results.count) \(results.count == 1 ? "track" : "tracks") to \(preset.targetFormat.displayName)."
            appState.showToast("Conversion Complete", detail: "\(results.count) \(results.count == 1 ? "file" : "files") transcoded")
        } catch {
            errorBanner = "Batch conversion failed: \(error.localizedDescription)"
            appState.showToast("Conversion Failed", detail: error.localizedDescription, isError: true)
        }
    }
}
