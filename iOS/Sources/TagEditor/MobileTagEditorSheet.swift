import PhotosUI
import SonoKeepCore
import SonoKeepMetadata
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Single-track and multi-track batch tag & artwork editor.
/// Records `userEditedFields`, `tagsUpdatedAt`, and `change_log` entries via `MobileLibraryStore`
/// so edits sync back to Mac under the Mac's configured tag-writing policy.
public struct MobileTagEditorSheet: View {
    private enum EditableFieldKey: Hashable {
        case title
        case artists
        case album
        case albumArtists
        case composers
        case genres
        case year
        case trackNumber
        case trackTotal
        case discNumber
        case discTotal
        case isCompilation
        case lyrics
        case lyricsSyncedLRC
    }

    private enum LyricsEditorTab: String, CaseIterable, Identifiable {
        case plain = "Plain"
        case synced = "Synced (LRC)"

        var id: String { rawValue }
    }

    private enum BatchLyricsMode: String, CaseIterable {
        case keep = "Keep Existing"
        case replace = "Replace"
        case clear = "Clear"

        func update(_ text: String) -> MobileTagFieldUpdate<String?> {
            switch self {
            case .keep: return .unchanged
            case .clear: return .set(nil)
            case .replace:
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .unchanged : .set(text)
            }
        }
    }

    @ObservedObject private var store: MobileLibraryStore
    private let tracks: [Track]
    private let onSaved: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @FocusState private var focusedField: EditableFieldKey?

    @State private var titleText: String
    @State private var artistText: String
    @State private var albumText: String
    @State private var albumArtistText: String
    @State private var composerText: String
    @State private var genreText: String
    @State private var yearText: String
    @State private var trackNumberText: String
    @State private var trackTotalText: String
    @State private var discNumberText: String
    @State private var discTotalText: String
    @State private var isCompilation: Bool
    @State private var plainLyricsText: String
    @State private var syncedLRCText: String
    @State private var lyricsTab: LyricsEditorTab = .plain
    @State private var plainMode: BatchLyricsMode = .keep
    @State private var syncedMode: BatchLyricsMode = .keep
    @State private var showingClearConfirmation = false
    @State private var importingLRC = false
    @State private var readingLRC = false

    @State private var dirtyFields: Set<EditableFieldKey> = []
    @State private var isMixedField: Set<EditableFieldKey>

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var replacementArtworkData: Data?
    @State private var replacementPreviewImage: UIImage?
    @State private var removeArtwork = false
    @State private var showingFileImporter = false
    @State private var showingDiscardConfirmation = false

    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isBatchEdit: Bool {
        tracks.count > 1
    }

    public init(tracks: [Track], store: MobileLibraryStore, onSaved: (() -> Void)? = nil) {
        self.tracks = tracks
        self.store = store
        self.onSaved = onSaved

        var mixed: Set<EditableFieldKey> = []

        func commonString(_ extract: (Track) -> String, key: EditableFieldKey) -> String {
            guard let first = tracks.first else { return "" }
            let val = extract(first)
            let allMatch = tracks.allSatisfy { extract($0) == val }
            if allMatch {
                return val
            }
            mixed.insert(key)
            return ""
        }

        func commonInt(_ extract: (Track) -> Int?, key: EditableFieldKey) -> String {
            guard let first = tracks.first else { return "" }
            let val = extract(first)
            let allMatch = tracks.allSatisfy { extract($0) == val }
            if allMatch {
                return val.map(String.init) ?? ""
            }
            mixed.insert(key)
            return ""
        }

        let initialTitle = commonString(\.title, key: .title)
        let initialArtist = commonString(\.artistDisplay, key: .artists)
        let initialAlbum = commonString(\.album, key: .album)
        let initialAlbumArtist = commonString({ $0.albumArtists.joined(separator: "; ") }, key: .albumArtists)
        let initialComposer = commonString(\.composerDisplay, key: .composers)
        let initialGenre = commonString(\.genreDisplay, key: .genres)
        let initialYear = commonInt(\.year, key: .year)
        let initialTrackNum = commonInt(\.trackNumber, key: .trackNumber)
        let initialTrackTotal = commonInt(\.trackTotal, key: .trackTotal)
        let initialDiscNum = commonInt(\.discNumber, key: .discNumber)
        let initialDiscTotal = commonInt(\.discTotal, key: .discTotal)

        let firstComp = tracks.first?.isCompilation ?? false
        if !tracks.allSatisfy({ $0.isCompilation == firstComp }) {
            mixed.insert(.isCompilation)
        }

        let initialPlainLyrics = tracks.count == 1 ? (tracks.first?.lyricsPlain ?? "") : ""
        let initialSyncedLyrics = tracks.count == 1 ? (tracks.first?.lyricsSyncedLRC ?? "") : ""
        let initialHasSynced = tracks.count == 1 && !(initialSyncedLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        _titleText = State(initialValue: initialTitle)
        _artistText = State(initialValue: initialArtist)
        _albumText = State(initialValue: initialAlbum)
        _albumArtistText = State(initialValue: initialAlbumArtist)
        _composerText = State(initialValue: initialComposer)
        _genreText = State(initialValue: initialGenre)
        _yearText = State(initialValue: initialYear)
        _trackNumberText = State(initialValue: initialTrackNum)
        _trackTotalText = State(initialValue: initialTrackTotal)
        _discNumberText = State(initialValue: initialDiscNum)
        _discTotalText = State(initialValue: initialDiscTotal)
        _isCompilation = State(initialValue: firstComp)
        _plainLyricsText = State(initialValue: initialPlainLyrics)
        _syncedLRCText = State(initialValue: initialSyncedLyrics)
        _lyricsTab = State(initialValue: (initialHasSynced && initialPlainLyrics.isEmpty) ? .synced : .plain)
        _isMixedField = State(initialValue: mixed)
    }

    private var hasUnsavedChanges: Bool {
        !dirtyFields.isEmpty || replacementArtworkData != nil || removeArtwork
            || (isBatchEdit && (plainMode != .keep || syncedMode != .keep))
    }

    private var clearedFormats: String {
        var formats: [String] = []
        if plainMode == .clear { formats.append("plain lyrics") }
        if syncedMode == .clear { formats.append("synced lyrics (LRC)") }
        return formats.joined(separator: " and ")
    }

    private var missingReplacement: Bool {
        isBatchEdit && ((plainMode == .replace && plainLyricsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (syncedMode == .replace && syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
    }

    private var sheetTitle: String {
        if !isBatchEdit { return "Edit Tags" }
        let uniqueAlbums = Set(tracks.map { $0.album.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        if uniqueAlbums.count == 1 {
            return "Edit Album (\(tracks.count) Songs)"
        }
        return "Edit \(tracks.count) Songs"
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let errorMessage, !errorMessage.isEmpty {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(palette.criticalColor)
                                .accessibilityHidden(true)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(palette.criticalColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                artworkSection
                coreMetadataSection
                numberingSection
                lyricsSection
                syncPolicyFooterSection
            }
            .disabled(isSaving || readingLRC)
            .mobileGroupedListSurface()
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasUnsavedChanges {
                            showingDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        focusedField = nil
                        if isBatchEdit && !clearedFormats.isEmpty {
                            showingClearConfirmation = true
                        } else {
                            Task { await saveEdits() }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || readingLRC || !hasUnsavedChanges || missingReplacement)
                    .confirmationDialog(
                        "Clear \(clearedFormats) from \(tracks.count) tracks?",
                        isPresented: $showingClearConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button("Clear and Save", role: .destructive) {
                            let confirmed = clearedFormats
                            Task { await saveEdits(confirmedClear: confirmed) }
                        }
                        Button("Keep Editing", role: .cancel) {}
                    } message: {
                        Text("This will also save your other tag changes.")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                }
            }
            .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
            .confirmationDialog(
                "Discard your tag changes?",
                isPresented: $showingDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your unsaved edits will not be kept.")
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: importingLRC ? [UTType(filenameExtension: "lrc") ?? .plainText, .plainText] : [.image],
                allowsMultipleSelection: false
            ) { result in
                if importingLRC {
                    Task { await importLyrics(result) }
                } else {
                    handleImportedImageFile(result)
                }
            }
            .onChange(of: selectedPhotoItem) { _, nextItem in
                guard let nextItem else { return }
                Task { await loadPickedPhoto(nextItem) }
            }
            .task {
                await hydrateSingleTrackLyricsIfNeeded()
            }
        }
        .mobilePresentationSizingPage()
    }

    // MARK: - Sections

    private var artworkSection: some View {
        Section("Artwork") {
            HStack(spacing: 16) {
                Group {
                    if let replacementPreviewImage {
                        Image(uiImage: replacementPreviewImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if removeArtwork {
                        ZStack {
                            Color(uiColor: .secondarySystemFill)
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        MobileArtworkImage(
                            artworkHash: tracks.first?.artworkHash,
                            trackFilePath: tracks.first?.filePath,
                            size: 76,
                            cornerRadius: 8,
                            cache: store.artworkCache
                        )
                        .frame(width: 76, height: 76)
                    }
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(removeArtwork ? "No Cover Artwork" : "Cover Artwork")
                        .font(.subheadline.weight(.medium))
                    Text(isBatchEdit ? "Applies to all \(tracks.count) selected songs" : "Embedded or cached cover image")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
            }
            .mobilePointerHover(.highlight)

            Button {
                importingLRC = false
                showingFileImporter = true
            } label: {
                Label("Choose from Files", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
            }
            .mobilePointerHover(.highlight)

            if removeArtwork {
                if tracks.contains(where: { $0.artworkHash != nil }) {
                    Button {
                        removeArtwork = false
                        errorMessage = nil
                    } label: {
                        Label("Restore Original Artwork", systemImage: "arrow.uturn.backward")
                            .foregroundStyle(palette.accentColor)
                            .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                    }
                    .mobilePointerHover(.highlight)
                }
            } else if tracks.contains(where: { $0.artworkHash != nil }) || replacementArtworkData != nil {
                Button(role: .destructive) {
                    replacementArtworkData = nil
                    replacementPreviewImage = nil
                    removeArtwork = true
                } label: {
                    Label("Remove Artwork", systemImage: "trash")
                        .foregroundStyle(palette.criticalColor)
                        .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                }
                .mobilePointerHover(.highlight)
            }
        }
    }

    private var coreMetadataSection: some View {
        Section {
            labeledTextField("Title", text: $titleText, key: .title)
            labeledTextField("Artist", text: $artistText, key: .artists)
            labeledTextField("Album", text: $albumText, key: .album)
            labeledTextField("Album Artist", text: $albumArtistText, key: .albumArtists)
            labeledTextField("Composer", text: $composerText, key: .composers)
            labeledTextField("Genre", text: $genreText, key: .genres)
            labeledTextField("Year", text: $yearText, key: .year, keyboard: .numberPad)
        } header: {
            Text("Tags")
        } footer: {
            Text("Separate multiple artists, composers, or genres with a semicolon (;).")
        }
    }

    private var numberingSection: some View {
        Section("Track & Disc") {
            numberPairRow(
                rowLabel: "Track",
                numberPlaceholder: "Track",
                numberAccessibility: "Track number",
                numberText: $trackNumberText,
                numberKey: .trackNumber,
                totalPlaceholder: "Total",
                totalAccessibility: "Total tracks",
                totalText: $trackTotalText,
                totalKey: .trackTotal
            )

            numberPairRow(
                rowLabel: "Disc",
                numberPlaceholder: "Disc",
                numberAccessibility: "Disc number",
                numberText: $discNumberText,
                numberKey: .discNumber,
                totalPlaceholder: "Total",
                totalAccessibility: "Total discs",
                totalText: $discTotalText,
                totalKey: .discTotal
            )

            Toggle(isOn: Binding(
                get: { isCompilation },
                set: { newValue in
                    isCompilation = newValue
                    dirtyFields.insert(.isCompilation)
                    isMixedField.remove(.isCompilation)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Part of a Compilation")
                    if isMixedField.contains(.isCompilation) {
                        Text("Multiple Values")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var lyricsSection: some View {
        Section {
            if isBatchEdit {
                batchLyricsPicker("Plain Lyrics", mode: $plainMode, format: .plain)
                batchLyricsPicker("Synced Lyrics (LRC)", mode: $syncedMode, format: .synced)
                if missingReplacement {
                    Text("Enter replacement lyrics or choose Keep Existing. Only Clear removes lyrics.")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                }
            } else {
                Picker("Lyrics Format", selection: $lyricsTab) {
                    ForEach(LyricsEditorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                lyricsEditor(lyricsTab)
                Button {
                    importingLRC = true
                    showingFileImporter = true
                } label: {
                    Label("Import .lrc", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                }
                if readingLRC { ProgressView("Reading lyrics…") }
                if !plainLyricsText.isEmpty || !syncedLRCText.isEmpty {
                    Button(role: .destructive) {
                        plainLyricsText = ""
                        syncedLRCText = ""
                        dirtyFields.formUnion([.lyrics, .lyricsSyncedLRC])
                    } label: {
                        Label("Clear All Lyrics", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                    }
                    .mobilePointerHover(.highlight)
                }
            }
        } header: {
            Text("Lyrics")
        } footer: {
            if isBatchEdit {
                Text("Each choice applies to all \(tracks.count) tracks. Plain and synced lyrics are edited separately.")
            } else {
                Text("Import replaces the synced lyrics in this draft. Now Playing displays synced lyrics first.")
            }
        }
    }

    @ViewBuilder
    private func batchLyricsPicker(_ title: String, mode: Binding<BatchLyricsMode>, format: LyricsEditorTab) -> some View {
        Picker(title, selection: mode) {
            ForEach(BatchLyricsMode.allCases, id: \.self) { choice in
                Text(choice.rawValue).tag(choice)
            }
        }
        .frame(minHeight: MobileDesignTokens.minTapTarget)
        if mode.wrappedValue == .replace { lyricsEditor(format) }
    }

    private func lyricsEditor(_ format: LyricsEditorTab) -> some View {
        let synced = format == .synced
        let key: EditableFieldKey = synced ? .lyricsSyncedLRC : .lyrics
        let source = synced ? $syncedLRCText : $plainLyricsText
        return ZStack(alignment: .topLeading) {
            TextEditor(text: Binding(get: { source.wrappedValue }, set: { value in
                source.wrappedValue = value
                if !isBatchEdit { dirtyFields.insert(key) }
            }))
            .font(synced ? .body.monospaced() : .body)
            .frame(minHeight: 110)
            .focused($focusedField, equals: key)
            .accessibilityLabel(synced ? "Synced LRC lyrics" : "Plain lyrics")
            .id(format)
            if source.wrappedValue.isEmpty {
                Text(synced ? "[00:12.40] Timestamped .lrc lines…" : "Plain lyrics…")
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var syncPolicyFooterSection: some View {
        Section {
            EmptyView()
        } footer: {
            Text("Edits are saved on this device and sync back to your Mac under your Mac's Library Only or Safe Tag Writing setting.")
        }
    }

    // MARK: - Field Helpers

    @ViewBuilder
    private func labeledTextField(
        _ label: String,
        text: Binding<String>,
        key: EditableFieldKey,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        let placeholder = isMixedField.contains(key) ? "Multiple Values" : label
        let fieldBinding = Binding(
            get: { text.wrappedValue },
            set: { next in
                text.wrappedValue = next
                dirtyFields.insert(key)
                isMixedField.remove(key)
            }
        )
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField(placeholder, text: fieldBinding)
                    .keyboardType(keyboard)
                    .focused($focusedField, equals: key)
                    .multilineTextAlignment(.leading)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 96, alignment: .leading)
                TextField(placeholder, text: fieldBinding)
                    .keyboardType(keyboard)
                    .focused($focusedField, equals: key)
                    .multilineTextAlignment(.leading)
            }
        }
    }

    @ViewBuilder
    private func numberPairRow(
        rowLabel: String,
        numberPlaceholder: String,
        numberAccessibility: String,
        numberText: Binding<String>,
        numberKey: EditableFieldKey,
        totalPlaceholder: String,
        totalAccessibility: String,
        totalText: Binding<String>,
        totalKey: EditableFieldKey
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text(rowLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                labeledCompactNumber(
                    numberPlaceholder,
                    accessibilityLabel: numberAccessibility,
                    text: numberText,
                    key: numberKey
                )
                Text("of")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                labeledCompactNumber(
                    totalPlaceholder,
                    accessibilityLabel: totalAccessibility,
                    text: totalText,
                    key: totalKey
                )
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                Text(rowLabel)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 96, alignment: .leading)
                labeledCompactNumber(
                    numberPlaceholder,
                    accessibilityLabel: numberAccessibility,
                    text: numberText,
                    key: numberKey
                )
                Text("of")
                    .foregroundStyle(.secondary)
                labeledCompactNumber(
                    totalPlaceholder,
                    accessibilityLabel: totalAccessibility,
                    text: totalText,
                    key: totalKey
                )
            }
        }
    }

    private func labeledCompactNumber(
        _ placeholderLabel: String,
        accessibilityLabel: String,
        text: Binding<String>,
        key: EditableFieldKey
    ) -> some View {
        let placeholder = isMixedField.contains(key) ? "Multiple Values" : placeholderLabel
        return TextField(placeholder, text: Binding(
            get: { text.wrappedValue },
            set: { next in
                text.wrappedValue = next
                dirtyFields.insert(key)
                isMixedField.remove(key)
            }
        ))
        .keyboardType(.numberPad)
        .focused($focusedField, equals: key)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Loading & Saving

    private func hydrateSingleTrackLyricsIfNeeded() async {
        guard tracks.count == 1, let track = tracks.first else { return }
        if track.hasLyrics || track.lyricsPlain == nil || track.lyricsSyncedLRC == nil {
            let loaded = await store.fetchFullLyrics(for: track.id)
            if !dirtyFields.contains(.lyrics) {
                plainLyricsText = loaded.plain ?? ""
            }
            if !dirtyFields.contains(.lyricsSyncedLRC) {
                syncedLRCText = loaded.syncedLRC ?? ""
            }
            let hasSynced = !(loaded.syncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasPlain = !(plainLyricsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if hasSynced && !hasPlain && focusedField == nil && !dirtyFields.contains(.lyrics) {
                lyricsTab = .synced
            }
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        do {
            if let data = try await item.loadTransferable(type: Data.self), !data.isEmpty {
                applyReplacementArtwork(data)
            }
        } catch {
            errorMessage = "Couldn't load the selected photo."
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
    }

    private func importLyrics(_ result: Result<[URL], Error>) async {
        guard !isBatchEdit, !isSaving else { return }
        readingLRC = true
        defer { readingLRC = false }
        do {
            guard let url = try result.get().first else { return }
            let lyrics = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let limit = 2 * 1024 * 1024
                guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
                      let text = String(data: data, encoding: .utf8),
                      !LyricsManager.parseLRC(text).lines.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return text
            }.value
            syncedLRCText = lyrics
            dirtyFields.insert(.lyricsSyncedLRC)
            lyricsTab = .synced
            errorMessage = nil
        } catch {
            if (error as? CocoaError)?.code == .userCancelled { return }
            errorMessage = "Couldn’t import lyrics. Choose a UTF-8 .lrc file up to 2 MB with timestamped lines."
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
    }

    private func handleImportedImageFile(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                applyReplacementArtwork(data)
            } else {
                errorMessage = "Couldn't read the selected image file."
                MobileHaptics.error(reduceMotion: reduceMotion)
            }
        case .failure(let error):
            if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
            errorMessage = UserFacingErrorFormatter.format(error, fallback: "Couldn't open the selected image file.")
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
    }

    private func applyReplacementArtwork(_ data: Data) {
        if let preview = MobileArtworkCache.downscaleImage(data: data, maxPixelSize: 256) ?? UIImage(data: data) {
            replacementArtworkData = data
            replacementPreviewImage = preview
            removeArtwork = false
            errorMessage = nil
        } else {
            errorMessage = "The selected file is not a supported image."
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
    }

    private func validatedOptionalInt(
        _ raw: String,
        fieldName: String,
        range: ClosedRange<Int>
    ) -> Int?? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .some(nil)
        }
        guard let parsed = Int(trimmed), range.contains(parsed) else {
            errorMessage = "Enter a valid \(fieldName) between \(range.lowerBound) and \(range.upperBound), or leave it blank."
            MobileHaptics.error(reduceMotion: reduceMotion)
            return nil
        }
        return .some(parsed)
    }

    private func saveEdits(confirmedClear: String = "") async {
        guard !isSaving, !readingLRC else { return }
        guard !isBatchEdit || clearedFormats == confirmedClear else {
            showingClearConfirmation = true
            return
        }
        errorMessage = nil

        var draft = MobileTagEditDraft()

        if dirtyFields.contains(.title) {
            draft.title = .set(titleText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if dirtyFields.contains(.artists) {
            draft.artists = .set(MobileLibraryFormatting.parseMultiValueTag(artistText))
        }
        if dirtyFields.contains(.album) {
            draft.album = .set(albumText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if dirtyFields.contains(.albumArtists) {
            draft.albumArtists = .set(MobileLibraryFormatting.parseMultiValueTag(albumArtistText))
        }
        if dirtyFields.contains(.composers) {
            draft.composers = .set(MobileLibraryFormatting.parseMultiValueTag(composerText))
        }
        if dirtyFields.contains(.genres) {
            draft.genres = .set(MobileLibraryFormatting.parseMultiValueTag(genreText))
        }
        if dirtyFields.contains(.year) {
            guard let parsed = validatedOptionalInt(yearText, fieldName: "year", range: 1...9999) else { return }
            draft.year = .set(parsed)
        }
        if dirtyFields.contains(.trackNumber) {
            guard let parsed = validatedOptionalInt(trackNumberText, fieldName: "track number", range: 1...999) else { return }
            draft.trackNumber = .set(parsed)
        }
        if dirtyFields.contains(.trackTotal) {
            guard let parsed = validatedOptionalInt(trackTotalText, fieldName: "total tracks", range: 1...999) else { return }
            draft.trackTotal = .set(parsed)
        }
        if dirtyFields.contains(.discNumber) {
            guard let parsed = validatedOptionalInt(discNumberText, fieldName: "disc number", range: 1...999) else { return }
            draft.discNumber = .set(parsed)
        }
        if dirtyFields.contains(.discTotal) {
            guard let parsed = validatedOptionalInt(discTotalText, fieldName: "total discs", range: 1...999) else { return }
            draft.discTotal = .set(parsed)
        }
        if dirtyFields.contains(.isCompilation) {
            draft.isCompilation = .set(isCompilation)
        }

        if isBatchEdit {
            guard !missingReplacement else { return }
            draft.lyricsPlain = plainMode.update(plainLyricsText)
            draft.lyricsSyncedLRC = syncedMode.update(syncedLRCText)
        } else {
            if dirtyFields.contains(.lyrics) {
                draft.lyricsPlain = .set(plainLyricsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : plainLyricsText)
            }
            if dirtyFields.contains(.lyricsSyncedLRC) {
                draft.lyricsSyncedLRC = .set(syncedLRCText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : syncedLRCText)
            }
        }

        draft.replacementArtworkData = replacementArtworkData
        draft.removeArtwork = removeArtwork

        isSaving = true
        defer { isSaving = false }

        do {
            try await store.applyTagEdits(draft, to: tracks.map(\.id))
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            onSaved?()
            dismiss()
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: "Couldn't save your tag edits. Try again.")
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
    }
}
