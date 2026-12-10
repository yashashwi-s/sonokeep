import PhotosUI
import SonoKeepCore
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
    }

    @ObservedObject private var store: MobileLibraryStore
    private let tracks: [Track]
    @Environment(\.dismiss) private var dismiss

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
    @State private var lyricsText: String

    @State private var dirtyFields: Set<EditableFieldKey> = []
    @State private var isMixedField: Set<EditableFieldKey>

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var replacementArtworkData: Data?
    @State private var replacementPreviewImage: UIImage?
    @State private var removeArtwork = false
    @State private var showingFileImporter = false

    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isBatchEdit: Bool {
        tracks.count > 1
    }

    public init(tracks: [Track], store: MobileLibraryStore) {
        self.tracks = tracks
        self.store = store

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

        let initialLyrics = tracks.count == 1 ? (tracks.first?.lyricsPlain ?? "") : ""
        if tracks.count > 1 {
            mixed.insert(.lyrics)
        }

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
        _lyricsText = State(initialValue: initialLyrics)
        _isMixedField = State(initialValue: mixed)
    }

    private var hasUnsavedChanges: Bool {
        !dirtyFields.isEmpty || replacementArtworkData != nil || removeArtwork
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
                artworkSection
                coreMetadataSection
                numberingSection
                lyricsSection
                syncPolicyFooterSection
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await saveEdits() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || !hasUnsavedChanges)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                handleImportedImageFile(result)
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
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            }

            Button {
                showingFileImporter = true
            } label: {
                Label("Choose from Files", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            }

            if tracks.contains(where: { $0.artworkHash != nil }) || replacementArtworkData != nil {
                Button(role: .destructive) {
                    replacementArtworkData = nil
                    replacementPreviewImage = nil
                    removeArtwork = true
                } label: {
                    Label("Remove Artwork", systemImage: "trash")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }
            }
        }
    }

    private var coreMetadataSection: some View {
        Section("Tags") {
            labeledTextField("Title", text: $titleText, key: .title)
            labeledTextField("Artist", text: $artistText, key: .artists)
            labeledTextField("Album", text: $albumText, key: .album)
            labeledTextField("Album Artist", text: $albumArtistText, key: .albumArtists)
            labeledTextField("Composer", text: $composerText, key: .composers)
            labeledTextField("Genre", text: $genreText, key: .genres)
            labeledTextField("Year", text: $yearText, key: .year, keyboard: .numberPad)
        }
    }

    private var numberingSection: some View {
        Section("Track & Disc") {
            HStack(alignment: .center, spacing: 10) {
                Text("Track")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 96, alignment: .leading)
                labeledCompactNumber("Track", text: $trackNumberText, key: .trackNumber)
                Text("of")
                    .foregroundStyle(.secondary)
                labeledCompactNumber("Total", text: $trackTotalText, key: .trackTotal)
            }

            HStack(alignment: .center, spacing: 10) {
                Text("Disc")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 96, alignment: .leading)
                labeledCompactNumber("Disc", text: $discNumberText, key: .discNumber)
                Text("of")
                    .foregroundStyle(.secondary)
                labeledCompactNumber("Total", text: $discTotalText, key: .discTotal)
            }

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
                        Text("Multiple values")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var lyricsSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { lyricsText },
                    set: { newValue in
                        lyricsText = newValue
                        dirtyFields.insert(.lyrics)
                        isMixedField.remove(.lyrics)
                    }
                ))
                .frame(minHeight: 110)
                .accessibilityLabel("Lyrics")

                if lyricsText.isEmpty && isBatchEdit && isMixedField.contains(.lyrics) {
                    Text("Different lyrics across selected songs")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        } header: {
            Text("Lyrics")
        } footer: {
            if isBatchEdit && isMixedField.contains(.lyrics) {
                Text("Leave unchanged to keep each song's existing lyrics, or type here to replace lyrics on all selected songs.")
            }
        }
    }

    private var syncPolicyFooterSection: some View {
        Section {
            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } footer: {
            Text("Edits are saved on this device and sync back to your Mac under your Mac's tag-writing setting.")
        }
    }

    // MARK: - Field Helpers

    private func labeledTextField(
        _ label: String,
        text: Binding<String>,
        key: EditableFieldKey,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        let placeholder = isMixedField.contains(key) ? "Multiple Values" : label
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(minWidth: 96, alignment: .leading)
            TextField(placeholder, text: Binding(
                get: { text.wrappedValue },
                set: { next in
                    text.wrappedValue = next
                    dirtyFields.insert(key)
                    isMixedField.remove(key)
                }
            ))
            .keyboardType(keyboard)
            .multilineTextAlignment(.leading)
        }
    }

    private func labeledCompactNumber(
        _ label: String,
        text: Binding<String>,
        key: EditableFieldKey
    ) -> some View {
        let placeholder = isMixedField.contains(key) ? "Mixed" : label
        return TextField(placeholder, text: Binding(
            get: { text.wrappedValue },
            set: { next in
                text.wrappedValue = next
                dirtyFields.insert(key)
                isMixedField.remove(key)
            }
        ))
        .keyboardType(.numberPad)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(label)
    }

    // MARK: - Loading & Saving

    private func hydrateSingleTrackLyricsIfNeeded() async {
        guard tracks.count == 1, let track = tracks.first else { return }
        if track.lyricsPlain == nil && track.hasLyrics {
            let loaded = await store.fetchFullLyrics(for: track.id)
            if !dirtyFields.contains(.lyrics) {
                lyricsText = loaded.plain ?? loaded.syncedLRC ?? ""
            }
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        do {
            if let data = try await item.loadTransferable(type: Data.self), !data.isEmpty {
                applyReplacementArtwork(data)
            }
        } catch {
            errorMessage = "Could not load selected photo."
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
                errorMessage = "Could not read selected image file."
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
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
        }
    }

    private func saveEdits() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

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
            let trimmed = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.year = .set(trimmed.isEmpty ? nil : Int(trimmed))
        }
        if dirtyFields.contains(.trackNumber) {
            let trimmed = trackNumberText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.trackNumber = .set(trimmed.isEmpty ? nil : Int(trimmed))
        }
        if dirtyFields.contains(.trackTotal) {
            let trimmed = trackTotalText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.trackTotal = .set(trimmed.isEmpty ? nil : Int(trimmed))
        }
        if dirtyFields.contains(.discNumber) {
            let trimmed = discNumberText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.discNumber = .set(trimmed.isEmpty ? nil : Int(trimmed))
        }
        if dirtyFields.contains(.discTotal) {
            let trimmed = discTotalText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.discTotal = .set(trimmed.isEmpty ? nil : Int(trimmed))
        }
        if dirtyFields.contains(.isCompilation) {
            draft.isCompilation = .set(isCompilation)
        }
        if dirtyFields.contains(.lyrics) {
            let trimmed = lyricsText.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.lyricsPlain = .set(trimmed.isEmpty ? nil : lyricsText)
        }

        draft.replacementArtworkData = replacementArtworkData
        draft.removeArtwork = removeArtwork

        do {
            try await store.applyTagEdits(draft, to: tracks.map(\.id))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
