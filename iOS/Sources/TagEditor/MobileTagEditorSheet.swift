import ImageIO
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
        case classical(ClassicalTag)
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

    private enum BatchEditMode: String, CaseIterable {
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
    @State private var classicalModes: [ClassicalTag: BatchEditMode] = [:]
    @State private var classicalText: [ClassicalTag: String]
    @State private var plainMode: BatchEditMode = .keep
    @State private var syncedMode: BatchEditMode = .keep
    @State private var showingClearConfirmation = false
    @State private var importingLRC = false
    @State private var readingLRC = false

    @State private var dirtyFields: Set<EditableFieldKey> = []
    @State private var isMixedField: Set<EditableFieldKey>
    @State private var explicitlyClearedMixedFields: Set<EditableFieldKey> = []
    private let originallyMixedFields: Set<EditableFieldKey>
    /// What the fields said when the page opened. A field that says it again is not a change.
    private let originalTexts: [EditableFieldKey: String]

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var replacementArtworkData: Data?
    @State private var replacementPreviewImage: UIImage?
    @State private var removeArtwork = false
    @State private var isProcessingArtwork = false
    @State private var artworkPickGeneration: UInt64 = 0
    @State private var showingFileImporter = false
    @State private var showingDiscardConfirmation = false

    @State private var isSaving = false
    @State private var isUndoing = false
    @State private var saveTask: Task<Void, Never>?
    @StateObject private var saveProgress = MobileTagProgress()
    /// The last edit of these songs since the app was opened.
    @State private var lastEdit: MobileTagEditRecord?
    @State private var errorMessage: String?
    /// Counts up with every error, also when the same one happens twice.
    @State private var errorCount = 0

    private var isBatchEdit: Bool {
        tracks.count > 1
    }

    private var hasOriginalArtwork: Bool {
        tracks.contains(where: { $0.hasFrontCover || $0.artworkHash != nil })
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
        var classical: [ClassicalTag: String] = [:]
        for tag in ClassicalTag.allCases {
            classical[tag] = commonString({ tag.value(in: $0) }, key: .classical(tag))
        }
        _classicalText = State(initialValue: classical)
        _isMixedField = State(initialValue: mixed)
        self.originallyMixedFields = mixed
        self.originalTexts = [
            .title: initialTitle, .artists: initialArtist, .album: initialAlbum, .albumArtists: initialAlbumArtist,
            .composers: initialComposer, .genres: initialGenre, .year: initialYear,
            .trackNumber: initialTrackNum, .trackTotal: initialTrackTotal,
            .discNumber: initialDiscNum, .discTotal: initialDiscTotal
        ]
    }

    private var hasUnsavedChanges: Bool {
        !classicalChanges.isEmpty || !dirtyFields.isEmpty || replacementArtworkData != nil || removeArtwork
            || (isBatchEdit && (plainMode != .keep || syncedMode != .keep))
    }

    private var classicalChanges: [ClassicalTag] {
        ClassicalTag.allCases.filter { classicalModes[$0, default: .keep] != .keep }
    }

    private var preview: String {
        var lines = classicalChanges.map { tag in
            let value = classicalModes[tag] == .clear ? String(localized: "Clear") : classicalText[tag, default: ""]
            return "\(tag.title) → \(value)"
        }
        if plainMode == .clear && syncedMode == .clear {
            lines.append(String(localized: "Clear plain lyrics and synced lyrics (LRC)"))
        } else if plainMode == .clear {
            lines.append(String(localized: "Clear plain lyrics"))
        } else if syncedMode == .clear {
            lines.append(String(localized: "Clear synced lyrics (LRC)"))
        }
        lines.append(String(localized: "This will also save your other tag changes."))
        return lines.joined(separator: "\n")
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
        if !isBatchEdit { return String(localized: "Edit Tags") }
        if Self.areOneAlbum(tracks) {
            return String(localized: "Edit Album (\(tracks.count) Songs)")
        }
        return String(localized: "Edit \(tracks.count) Songs")
    }

    /// Whether all songs that name an album name the same one. Asked at every letter typed, also when the whole library
    /// is selected, so it stops at the first song that differs.
    static func areOneAlbum(_ tracks: [Track]) -> Bool {
        var known: String?
        for track in tracks {
            let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if album.isEmpty { continue }
            if let known, known != album { return false }
            known = album
        }
        return known != nil
    }

    static func haveDifferentCovers(_ tracks: [Track]) -> Bool {
        guard let known = tracks.lazy.compactMap(\.artworkHash).first else { return false }
        return tracks.contains { $0.artworkHash != nil && $0.artworkHash != known }
    }

    public var body: some View {
        NavigationStack {
            editorForm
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
                        if !classicalChanges.isEmpty || (isBatchEdit && !clearedFormats.isEmpty) {
                            showingClearConfirmation = true
                        } else {
                            saveTask = Task { await saveEdits() }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || readingLRC || isProcessingArtwork || !hasUnsavedChanges || missingReplacement || invalidClassicalReplacement)
                    .confirmationDialog(
                        "Review changes to \(countText(tracks.count, "track"))",
                        isPresented: $showingClearConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button("Save Changes", role: (clearedFormats.isEmpty && !classicalModes.values.contains(.clear)) ? nil : .destructive) {
                            let confirmed = clearedFormats
                            saveTask = Task { await saveEdits(confirmedClear: confirmed) }
                        }
                        Button("Keep Editing", role: .cancel) {}
                    } message: {
                        Text(preview)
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
                    Task { await handleImportedImageFile(result) }
                }
            }
            .onChange(of: selectedPhotoItem) { _, nextItem in
                guard let nextItem else { return }
                Task { await loadPickedPhoto(nextItem) }
            }
            .task {
                lastEdit = store.tagUndo.newestEdit(of: Set(tracks.map(\.id)))
                await hydrateSingleTrackLyricsIfNeeded()
            }
        }
        .mobilePresentationSizingPage()
    }

    // MARK: - Sections

    private static let errorRowID = "tag-editor-error"

    private var editorForm: some View {
        ScrollViewReader { proxy in
            MobileForm {
                errorSection
                artworkSection
                coreMetadataSection
                numberingSection
                classicalSection
                lyricsSection
                undoSection
                syncPolicyFooterSection
            }
            .disabled(isSaving || readingLRC || isProcessingArtwork)
            .mobileGroupedListSurface()
            .overlay {
                savingOverlay
            }
            .onChange(of: errorCount) { _, _ in
                // The message stands at the top. Without this, Save seemed to do nothing further down.
                Task { @MainActor in
                    withAnimation(reduceMotion ? nil : .default) {
                        proxy.scrollTo(Self.errorRowID, anchor: .top)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var savingOverlay: some View {
        if isUndoing {
            MobileLateView {
                MobileTagProgressCard(progress: store.tagUndo.progress, isUndo: true)
            }
        } else if isSaving {
            MobileLateView {
                MobileTagProgressCard(progress: saveProgress, onStop: { saveTask?.cancel() })
            }
        }
    }

    /// The offer after saving is gone after a few seconds. Here the last edit can still be taken back.
    @ViewBuilder
    private var undoSection: some View {
        if let lastEdit, !hasUnsavedChanges {
            Section {
                Button {
                    Task { await undoLastEdit(lastEdit) }
                } label: {
                    Label("Undo Last Tag Edit", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                }
                .mobilePointerHover(.highlight)
            } footer: {
                Text("Tags changed: \(MobileLibraryFormatting.songCountLabel(lastEdit.songs.count))")
            }
        }
    }

    private func undoLastEdit(_ edit: MobileTagEditRecord) async {
        guard !isSaving else { return }
        errorMessage = nil
        isSaving = true
        isUndoing = true
        defer {
            isSaving = false
            isUndoing = false
        }
        do {
            let count = try await store.undoTagEdit(edit)
            if count > 0 {
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                store.tagUndo.say(String(localized: "Tags restored: \(MobileLibraryFormatting.songCountLabel(count))"))
            }
            dismiss()
        } catch {
            lastEdit = store.tagUndo.newestEdit(of: Set(tracks.map(\.id)))
            showError(UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't undo the tag changes")))
        }
    }

    @ViewBuilder
    private var errorSection: some View {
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
                .id(Self.errorRowID)
            }
        }
    }

    private func showError(_ message: String) {
        errorMessage = message
        errorCount += 1
        MobileHaptics.error(reduceMotion: reduceMotion)
    }

    /// The picture is the one of the first song, so the page says when others have a different one.
    private var artworkTitle: LocalizedStringKey {
        if removeArtwork { return "No Cover Artwork" }
        let isMixed = replacementArtworkData == nil && Self.haveDifferentCovers(tracks)
        return isMixed ? "Different Covers" : "Cover Artwork"
    }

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
                            trackFilePath: tracks.first?.artworkFallbackFilePath,
                            size: 76,
                            cornerRadius: 8,
                            cache: store.artworkCache
                        )
                        .frame(width: 76, height: 76)
                    }
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(artworkTitle)
                        .font(.subheadline.weight(.medium))
                    Text(isBatchEdit ? "Applies to all \(tracks.count) selected songs" : "Embedded or cached cover image")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isProcessingArtwork {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Preparing artwork…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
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
                if hasOriginalArtwork {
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
            } else if replacementArtworkData != nil && !hasOriginalArtwork {
                Button(role: .destructive) {
                    artworkPickGeneration &+= 1
                    replacementArtworkData = nil
                    replacementPreviewImage = nil
                    removeArtwork = false
                    errorMessage = nil
                } label: {
                    Label("Clear Selected Artwork", systemImage: "xmark.circle")
                        .foregroundStyle(palette.criticalColor)
                        .frame(maxWidth: .infinity, minHeight: MobileDesignTokens.minTapTarget, alignment: .leading)
                }
                .mobilePointerHover(.highlight)
            } else if hasOriginalArtwork {
                Button(role: .destructive) {
                    artworkPickGeneration &+= 1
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
                numberPlaceholder: String(localized: "Track"),
                numberAccessibility: String(localized: "Track number"),
                numberText: $trackNumberText,
                numberKey: .trackNumber,
                totalPlaceholder: String(localized: "Total"),
                totalAccessibility: String(localized: "Total tracks"),
                totalText: $trackTotalText,
                totalKey: .trackTotal
            )

            numberPairRow(
                rowLabel: "Disc",
                numberPlaceholder: String(localized: "Disc"),
                numberAccessibility: String(localized: "Disc number"),
                numberText: $discNumberText,
                numberKey: .discNumber,
                totalPlaceholder: String(localized: "Total"),
                totalAccessibility: String(localized: "Total discs"),
                totalText: $discTotalText,
                totalKey: .discTotal
            )

            Toggle(isOn: Binding(
                get: { isCompilation },
                set: { newValue in
                    isCompilation = newValue
                    isMixedField.remove(.isCompilation)
                    if !originallyMixedFields.contains(.isCompilation) && newValue == tracks.first?.isCompilation {
                        dirtyFields.remove(.isCompilation)
                    } else {
                        dirtyFields.insert(.isCompilation)
                    }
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

    private var invalidClassicalReplacement: Bool {
        classicalChanges.contains { tag in
            guard classicalModes[tag] == .replace else { return false }
            let value = classicalText[tag, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            if tag.numeric { return !(1...999).contains(Int(value.withPlainDigits) ?? 0) }
            if tag == .conductor { return MobileLibraryFormatting.parseMultiValueTag(value).isEmpty }
            return value.isEmpty
        }
    }

    private var classicalSection: some View {
        Section {
            DisclosureGroup {
                ForEach(ClassicalTag.allCases, id: \.self) { tag in
                    classicalField(tag)
                }
                Text("Separate conductors with a semicolon. Classical fields are saved on this device.")
                    .font(.footnote).foregroundStyle(.secondary)
            } label: {
                Label("Classical", systemImage: "music.quarternote.3").frame(minHeight: 44)
            }
            // Below the fields and not among them: Save waits for this also while they are folded away.
            if invalidClassicalReplacement {
                Text("Enter a value for each replacement. Movement numbers must be between 1 and 999.")
                    .font(.footnote).foregroundStyle(palette.cautionColor)
            }
        }
    }

    private func classicalField(_ tag: ClassicalTag) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let mode = classicalModes[tag, default: .keep]
            if isBatchEdit {
                Picker(tag.title, selection: Binding(
                    get: { classicalModes[tag, default: .keep] },
                    set: { classicalModes[tag] = $0 }
                )) {
                    ForEach(BatchEditMode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .frame(minHeight: 44)
            } else {
                Text(tag.title).font(.subheadline)
                    .foregroundStyle(mode == .keep ? Color.secondary : palette.accentColor)
            }
            if !isBatchEdit || mode == .replace {
                TextField(tag.title, text: Binding(
                    get: { classicalText[tag, default: ""] },
                    set: { text in
                        classicalText[tag] = text
                        if !isBatchEdit {
                            let trimmedNew = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            let trimmedOriginal = tag.value(in: tracks.first).trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmedNew == trimmedOriginal {
                                classicalModes[tag] = .keep
                            } else if trimmedNew.isEmpty {
                                classicalModes[tag] = .clear
                            } else {
                                classicalModes[tag] = .replace
                            }
                        }
                    }
                ))
                .focused($focusedField, equals: .classical(tag))
                .keyboardType(tag.numeric ? .numberPad : .default)
                .frame(minHeight: 44)
            } else if mode == .keep {
                let current = isMixedField.contains(.classical(tag)) ? String(localized: "Multiple Values") : tag.value(in: tracks.first)
                Text(current.isEmpty ? String(localized: "Empty") : current).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var lyricsSection: some View {
        Section {
            if isBatchEdit {
                batchLyricsPicker(String(localized: "Plain Lyrics"), mode: $plainMode, format: .plain)
                batchLyricsPicker(String(localized: "Synced Lyrics (LRC)"), mode: $syncedMode, format: .synced)
                if missingReplacement {
                    Text("Enter replacement lyrics or choose Keep Existing. Only Clear removes lyrics.")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                }
            } else {
                Picker("Lyrics Format", selection: $lyricsTab) {
                    ForEach(LyricsEditorTab.allCases) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .mobileSegments()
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
    private func batchLyricsPicker(_ title: String, mode: Binding<BatchEditMode>, format: LyricsEditorTab) -> some View {
        Picker(title, selection: mode) {
            ForEach(BatchEditMode.allCases, id: \.self) { choice in
                Text(LocalizedStringKey(choice.rawValue)).tag(choice)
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
            Text("If you sync with a Mac, most of your changes go there too. The Mac writes them into its files only with the setting “Safe Tag Writing”, not with “Library Only”.")
        }
    }

    // MARK: - Field Helpers

    /// The name of a changed field has the accent colour, so that it is clear what Save will write.
    private func labelColor(_ keys: EditableFieldKey...) -> Color {
        keys.contains { dirtyFields.contains($0) } ? palette.accentColor : .secondary
    }

    private func allowsExplicitBatchClear(for key: EditableFieldKey) -> Bool {
        switch key {
        case .albumArtists, .composers, .genres, .year, .trackNumber, .trackTotal, .discNumber, .discTotal:
            return true
        default:
            return false
        }
    }

    private func updateTextFieldValue(_ next: String, into text: Binding<String>, key: EditableFieldKey) {
        text.wrappedValue = next
        let isBlank = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if originallyMixedFields.contains(key) && isBlank && !explicitlyClearedMixedFields.contains(key) {
            // Backspacing a mixed batch field back to empty reverts to "keep mixed" instead of wiping all tracks.
            dirtyFields.remove(key)
            isMixedField.insert(key)
        } else if !originallyMixedFields.contains(key) && next == originalTexts[key] {
            dirtyFields.remove(key)
        } else {
            dirtyFields.insert(key)
            isMixedField.remove(key)
            if !isBlank {
                explicitlyClearedMixedFields.remove(key)
            }
        }
    }

    @ViewBuilder
    private func mixedBatchClearControl(label: String, text: Binding<String>, key: EditableFieldKey) -> some View {
        if isBatchEdit && originallyMixedFields.contains(key) && allowsExplicitBatchClear(for: key) {
            if explicitlyClearedMixedFields.contains(key) {
                Button {
                    explicitlyClearedMixedFields.remove(key)
                    dirtyFields.remove(key)
                    isMixedField.insert(key)
                    text.wrappedValue = ""
                } label: {
                    Text("Undo Clear")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.accentColor)
                        .frame(minHeight: MobileDesignTokens.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep existing \(label)")
            } else if isMixedField.contains(key) {
                Button {
                    text.wrappedValue = ""
                    explicitlyClearedMixedFields.insert(key)
                    dirtyFields.insert(key)
                    isMixedField.remove(key)
                } label: {
                    Text("Clear")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.criticalColor)
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear \(label) on all selected songs")
            }
        }
    }

    @ViewBuilder
    private func labeledTextField(
        _ name: String,
        text: Binding<String>,
        key: EditableFieldKey,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        let label = NSLocalizedString(name, comment: "")
        let placeholder: String = {
            if explicitlyClearedMixedFields.contains(key) { return String(localized: "Will Clear") }
            return isMixedField.contains(key) ? String(localized: "Multiple Values") : label
        }()
        let fieldBinding = Binding(
            get: { text.wrappedValue },
            set: { next in updateTextFieldValue(next, into: text, key: key) }
        )
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(labelColor(key))
                    Spacer()
                    mixedBatchClearControl(label: label, text: text, key: key)
                }
                TextField(placeholder, text: fieldBinding)
                    .keyboardType(keyboard)
                    .focused($focusedField, equals: key)
                    .multilineTextAlignment(.leading)
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                Text(label)
                    .foregroundStyle(labelColor(key))
                    .frame(minWidth: 96, alignment: .leading)
                TextField(placeholder, text: fieldBinding)
                    .keyboardType(keyboard)
                    .focused($focusedField, equals: key)
                    .multilineTextAlignment(.leading)
                mixedBatchClearControl(label: label, text: text, key: key)
            }
        }
    }

    @ViewBuilder
    private func numberPairRow(
        rowLabel: LocalizedStringKey,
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
                    .foregroundStyle(labelColor(numberKey, totalKey))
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
                    .foregroundStyle(labelColor(numberKey, totalKey))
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
        let placeholder: String = {
            if explicitlyClearedMixedFields.contains(key) { return String(localized: "Clear") }
            return isMixedField.contains(key) ? String(localized: "Mixed") : placeholderLabel
        }()
        return TextField(placeholder, text: Binding(
            get: { text.wrappedValue },
            set: { next in updateTextFieldValue(next, into: text, key: key) }
        ))
        .keyboardType(.numberPad)
        .focused($focusedField, equals: key)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(accessibilityLabel)
        .contextMenu {
            if isBatchEdit && originallyMixedFields.contains(key) && allowsExplicitBatchClear(for: key) {
                if explicitlyClearedMixedFields.contains(key) {
                    Button("Keep Existing Values") {
                        explicitlyClearedMixedFields.remove(key)
                        dirtyFields.remove(key)
                        isMixedField.insert(key)
                        text.wrappedValue = ""
                    }
                } else {
                    Button("Clear on All Selected", role: .destructive) {
                        text.wrappedValue = ""
                        explicitlyClearedMixedFields.insert(key)
                        dirtyFields.insert(key)
                        isMixedField.remove(key)
                    }
                }
            }
        }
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

    private enum ArtworkImportError: LocalizedError {
        case tooLarge
        case unreadable
        case unsupported

        var errorDescription: String? {
            switch self {
            case .tooLarge:
                return String(localized: "Choose an image smaller than 32 MB.")
            case .unreadable:
                return String(localized: "Couldn't read the selected image file.")
            case .unsupported:
                return String(localized: "The selected file is not a supported image.")
            }
        }
    }

    private nonisolated static let maxArtworkInputBytes = 32 * 1024 * 1024
    private nonisolated static let maxArtworkEncodedBytes = 1_950_000
    private nonisolated static let maxArtworkPixelDimension = 1600

    private nonisolated static func imageHasMeaningfulAlpha(_ cgImage: CGImage) -> Bool {
        let info = cgImage.alphaInfo
        switch info {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        // Sample downscaled RGBA pixels to detect whether any pixel is actually translucent.
        let sampleWidth = min(128, max(1, cgImage.width))
        let sampleHeight = min(128, max(1, cgImage.height))
        var pixels = [UInt8](repeating: 255, count: sampleWidth * sampleHeight * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleWidth,
            height: sampleHeight,
            bitsPerComponent: 8,
            bytesPerRow: sampleWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
        var idx = 3
        while idx < pixels.count {
            if pixels[idx] < 250 { return true }
            idx += 4
        }
        return false
    }

    private nonisolated static func downscaledCGImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Downscales and transcodes replacement artwork off the main thread to sync-safe JPEG
    /// (or PNG when genuinely translucent), bounded to `maxPixelSize: 1600` and `< 2 MB`.
    private nonisolated static func prepareReplacementArtwork(from rawData: Data) throws -> (encoded: Data, preview: UIImage) {
        guard !rawData.isEmpty else { throw ArtworkImportError.unreadable }
        guard rawData.count <= maxArtworkInputBytes else { throw ArtworkImportError.tooLarge }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let primaryCG = downscaledCGImage(from: source, maxPixelSize: maxArtworkPixelDimension) else {
            throw ArtworkImportError.unsupported
        }
        let previewCG = downscaledCGImage(from: source, maxPixelSize: 256) ?? primaryCG
        let preview = UIImage(cgImage: previewCG)

        let hasAlpha = imageHasMeaningfulAlpha(primaryCG)
        var encoded: Data?

        if hasAlpha {
            for maxDim in [maxArtworkPixelDimension, 1200, 960, 720] {
                guard let candidate = (maxDim == maxArtworkPixelDimension)
                    ? primaryCG
                    : downscaledCGImage(from: source, maxPixelSize: maxDim) else { continue }
                if let png = UIImage(cgImage: candidate).pngData(), png.count < maxArtworkEncodedBytes {
                    encoded = png
                    break
                }
            }
        }

        if encoded == nil {
            let primaryUI = UIImage(cgImage: primaryCG)
            for quality in [0.88, 0.80, 0.72, 0.62, 0.50] {
                if let jpeg = primaryUI.jpegData(compressionQuality: quality), jpeg.count < maxArtworkEncodedBytes {
                    encoded = jpeg
                    break
                }
            }
        }

        if encoded == nil {
            for maxDim in [1200, 960, 720] {
                guard let smaller = downscaledCGImage(from: source, maxPixelSize: maxDim) else { continue }
                let smallerUI = UIImage(cgImage: smaller)
                for quality in [0.78, 0.65, 0.52] {
                    if let jpeg = smallerUI.jpegData(compressionQuality: quality), jpeg.count < maxArtworkEncodedBytes {
                        encoded = jpeg
                        break
                    }
                }
                if encoded != nil { break }
            }
        }

        guard let finalData = encoded, !finalData.isEmpty else {
            throw ArtworkImportError.unsupported
        }
        return (finalData, preview)
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        artworkPickGeneration &+= 1
        let gen = artworkPickGeneration
        isProcessingArtwork = true
        defer {
            if artworkPickGeneration == gen {
                isProcessingArtwork = false
            }
        }
        do {
            guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                throw CocoaError(.fileReadUnknown)
            }
            guard !Task.isCancelled, artworkPickGeneration == gen else { return }
            let prepared = try await Task.detached(priority: .userInitiated) {
                try Self.prepareReplacementArtwork(from: rawData)
            }.value
            guard !Task.isCancelled, artworkPickGeneration == gen else { return }
            replacementArtworkData = prepared.encoded
            replacementPreviewImage = prepared.preview
            removeArtwork = false
            errorMessage = nil
        } catch {
            guard artworkPickGeneration == gen else { return }
            showError((error as? ArtworkImportError)?.errorDescription ?? String(localized: "Couldn't load the selected photo."))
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
            showError(String(localized: "Couldn’t import lyrics. Choose a UTF-8 .lrc file up to 2 MB with timestamped lines."))
        }
    }

    private func handleImportedImageFile(_ result: Result<[URL], Error>) async {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            artworkPickGeneration &+= 1
            let gen = artworkPickGeneration
            isProcessingArtwork = true
            defer {
                if artworkPickGeneration == gen {
                    isProcessingArtwork = false
                }
            }
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let limit = Self.maxArtworkInputBytes
                    guard let data = try file.read(upToCount: limit + 1), !data.isEmpty else {
                        throw ArtworkImportError.unreadable
                    }
                    guard data.count <= limit else {
                        throw ArtworkImportError.tooLarge
                    }
                    return try Self.prepareReplacementArtwork(from: data)
                }.value
                guard !Task.isCancelled, artworkPickGeneration == gen else { return }
                replacementArtworkData = prepared.encoded
                replacementPreviewImage = prepared.preview
                removeArtwork = false
                errorMessage = nil
            } catch {
                guard artworkPickGeneration == gen else { return }
                showError((error as? ArtworkImportError)?.errorDescription ?? String(localized: "Couldn't read the selected image file."))
            }
        case .failure(let error):
            if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
            showError(UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't open the selected image file.")))
        }
    }

    private func validatedOptionalInt(
        _ raw: String,
        fieldName: String,
        range: ClosedRange<Int>
    ) -> Int?? {
        let trimmed = raw.withPlainDigits.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .some(nil)
        }
        guard let parsed = Int(trimmed), range.contains(parsed) else {
            showError(String(localized: "Enter a valid \(fieldName) between \(range.lowerBound) and \(range.upperBound), or leave it blank."))
            return nil
        }
        return .some(parsed)
    }

    private func saveEdits(confirmedClear: String = "") async {
        guard !isSaving, !readingLRC, !invalidClassicalReplacement else { return }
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
            guard let parsed = validatedOptionalInt(yearText, fieldName: String(localized: "year"), range: 1...9999) else { return }
            draft.year = .set(parsed)
        }
        if dirtyFields.contains(.trackNumber) {
            guard let parsed = validatedOptionalInt(trackNumberText, fieldName: String(localized: "track number"), range: 1...999) else { return }
            draft.trackNumber = .set(parsed)
        }
        if dirtyFields.contains(.trackTotal) {
            guard let parsed = validatedOptionalInt(trackTotalText, fieldName: String(localized: "total tracks"), range: 1...999) else { return }
            draft.trackTotal = .set(parsed)
        }
        if dirtyFields.contains(.discNumber) {
            guard let parsed = validatedOptionalInt(discNumberText, fieldName: String(localized: "disc number"), range: 1...999) else { return }
            draft.discNumber = .set(parsed)
        }
        if dirtyFields.contains(.discTotal) {
            guard let parsed = validatedOptionalInt(discTotalText, fieldName: String(localized: "total discs"), range: 1...999) else { return }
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

        for tag in classicalChanges {
            let mode = classicalModes[tag, default: .keep]
            let cleaned = mode == .clear
                ? ""
                : classicalText[tag, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            switch tag {
            case .work:
                draft.work = .set(cleaned.isEmpty ? nil : cleaned)
            case .movement:
                draft.movement = .set(cleaned.isEmpty ? nil : cleaned)
            case .number:
                draft.movementNumber = .set(cleaned.isEmpty ? nil : Int(cleaned.withPlainDigits))
            case .total:
                draft.movementTotal = .set(cleaned.isEmpty ? nil : Int(cleaned.withPlainDigits))
            case .conductor:
                draft.conductors = .set(cleaned.isEmpty ? [] : MobileLibraryFormatting.parseMultiValueTag(cleaned))
            case .orchestra:
                draft.orchestra = .set(cleaned.isEmpty ? nil : cleaned)
            }
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let ids = tracks.map(\.id)
            try await store.applyTagEdits(draft, to: ids, progress: saveProgress)
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            onSaved?()
            dismiss()
        } catch is CancellationError {
            showError(String(localized: "Stopped. No tags were changed."))
        } catch {
            showError(UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't save your tag edits. Try again.")))
        }
    }
}

private enum ClassicalTag: String, CaseIterable, Sendable {
    case work = "Work"
    case movement = "Movement"
    case number = "Movement #"
    case total = "Movement Total"
    case conductor = "Conductor"
    case orchestra = "Orchestra"

    var title: String { NSLocalizedString(rawValue, comment: "") }
    var numeric: Bool { self == .number || self == .total }

    func value(in track: Track?) -> String {
        guard let track else { return "" }
        return switch self {
        case .work: track.work ?? ""
        case .movement: track.movement ?? ""
        case .number: track.movementNumber.map(String.init) ?? ""
        case .total: track.movementTotal.map(String.init) ?? ""
        case .conductor: track.conductorDisplay
        case .orchestra: track.orchestra ?? ""
        }
    }
}
