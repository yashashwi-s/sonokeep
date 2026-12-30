import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Wave N6 — Annotated Folio: time-coded `TrackMarginalia` hairline pins on the track timeline,
/// category badges (`.listening`/`.mastering`/`.scoreCue`/`.bookletAnchor`), PDF booklet page links,
/// and open Markdown / JSON export via `MarginaliaExporter`.
public struct MobileAnnotatedFolioView: View {
    @ObservedObject private var store: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openMobileImportHub) private var openImportHub

    @State private var selectedTrack: Track?
    @State private var marginalia: [TrackMarginalia] = []
    @State private var booklets: [DigitalBookletAsset] = []
    @State private var showingTrackPicker = false
    @State private var showingBookletSheet = false
    @State private var requestedBookletPageIndex = 0
    @State private var editingItem: TrackMarginalia?
    @State private var showingNewEditor = false
    @State private var statusMessage: String?
    @State private var itemToDelete: TrackMarginalia?
    /// A song played from a server can have notes too, although the library never knew it.
    @State private var selectionWasInLibrary = false

    public init(store: MobileLibraryStore, playback: MobilePlaybackController) {
        self.store = store
        self.playback = playback
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var deletionTitle: String {
        guard let itemToDelete else { return String(localized: "Delete Note") }
        let time = MobileLibraryFormatting.trackDuration(itemToDelete.timestampSeconds)
        return String(localized: "Delete note at \(time)")
    }

    private var isSelectedTrackPlaying: Bool {
        guard let selectedTrack else { return false }
        return playback.currentTrack?.id == selectedTrack.id
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !store.isEmpty || selectedTrack != nil { trackHeaderCard }
                if let track = selectedTrack {
                    timelinePinCard(track: track)
                    notesListCard(track: track)
                    exportCard(track: track)
                } else if store.isEmpty {
                    ContentUnavailableView {
                        Label("No Music Yet", systemImage: "music.note")
                    } description: {
                        Text("Import songs first. Then you can write notes at exact moments of a song here.")
                    } actions: {
                        if let openImportHub {
                            Button("Add Music") { openImportHub() }
                                .buttonStyle(.borderedProminent)
                                .mobileProminentButtonTint()
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Annotated Folio")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingTrackPicker) {
            MobileSongPickerSheet(
                title: "Choose a Song",
                tracks: store.tracks,
                tracksVersion: store.searchIndexVersion,
                onSelect: { track in
                    selectedTrack = track
                    showingTrackPicker = false
                },
                onCancel: {
                    showingTrackPicker = false
                }
            )
        }
        .sheet(isPresented: $showingBookletSheet) {
            NavigationStack {
                MobileAlbumBookletViewer(assets: booklets, initialPageIndex: requestedBookletPageIndex)
                    .navigationTitle("Album Booklet")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingBookletSheet = false }
                        }
                    }
            }
            .mobileSheetTheme()
            .mobilePresentationSizingPage()
        }
        .sheet(item: $editingItem, onDismiss: { followLibrary() }) { item in
            if let track = selectedTrack {
                MarginaliaEditorSheet(
                    track: track,
                    existing: item,
                    defaultTimestamp: item.timestampSeconds,
                    onSave: { await saveMarginalia($0) }
                )
            }
        }
        .sheet(isPresented: $showingNewEditor, onDismiss: { followLibrary() }) {
            if let track = selectedTrack {
                let defaultTime = isSelectedTrackPlaying ? playback.clock.currentTime : 0.0
                MarginaliaEditorSheet(
                    track: track,
                    existing: nil,
                    defaultTimestamp: defaultTime,
                    onSave: { await saveMarginalia($0) }
                )
            }
        }
        .confirmationDialog(
            deletionTitle,
            isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }),
            titleVisibility: .visible,
            presenting: itemToDelete
        ) { item in
            Button("Delete Note", role: .destructive) {
                Task { await deleteMarginalia(item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.note)
        }
        .onChange(of: store.isEmpty) { _, isEmpty in
            // The first songs can arrive while this page is open.
            if !isEmpty, selectedTrack == nil { selectedTrack = playback.currentTrack ?? store.tracks.first }
        }
        .onAppear { followLibrary() }
        .onChange(of: store.searchIndexVersion) { _, _ in followLibrary() }
        .task(id: selectedTrack?.id) {
            selectionWasInLibrary = selectedTrack.map { store.track(by: $0.id) != nil } ?? false
            statusMessage = nil
            // The notes of this song show before its booklet is found, and must not open the one of the song before.
            booklets = []
            if selectedTrack == nil {
                selectedTrack = playback.currentTrack ?? store.tracks.first
                if selectedTrack != nil {
                    return
                }
            }
            await reloadSelectedTrackData()
        }
    }

    // MARK: - Track Header

    private var trackHeaderCard: some View {
        instrumentCard(
            title: String(localized: "ANNOTATED TRACK"),
            trailing: selectedTrack.map { MobileLibraryFormatting.trackDuration($0.effectiveDurationSeconds) } ?? "—"
        ) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedTrack?.displayTitle ?? String(localized: "Choose a Song"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let selectedTrack {
                        Text([selectedTrack.artistDisplay, selectedTrack.album].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if !booklets.isEmpty {
                    Button {
                        requestedBookletPageIndex = 0
                        showingBookletSheet = true
                    } label: {
                        Label("Booklet", systemImage: "book")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.prussian.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    showingTrackPicker = true
                } label: {
                    Text("Change")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Timeline Hairline Pins

    private func timelinePinCard(track: Track) -> some View {
        let duration = max(1.0, track.effectiveDurationSeconds)

        return instrumentCard(
            title: String(localized: "MARGINALIA TIMELINE"),
            trailing: countText(marginalia.count, "PIN", plural: "PINS"),
            infoTitle: String(localized: "Marginalia Timeline"),
            infoMessage: String(localized: "Hairline pins sit at exact track timestamps. Tap any pin to jump directly to that moment without restarting from 0:00.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    let width = max(1.0, geo.size.width)
                    let stemWidth = max(1.5, hairline * 2)
                    ZStack(alignment: .leading) {
                        // Baseline rule
                        Rectangle()
                            .fill(palette.steelReference.color.opacity(0.45))
                            .frame(height: 2)
                            .frame(maxHeight: .infinity, alignment: .center)

                        // Playhead indicator
                        if isSelectedTrackPlaying {
                            AnnotatedFolioPlayheadBar(
                                clock: playback.clock,
                                duration: duration,
                                width: width,
                                color: palette.primaryInk.color
                            )
                        }

                        // Hairline pins for each marginalia entry:
                        // Stem stays at exact timestamp x; only the cap badge & 44pt tap target clamp inside bounds.
                        ForEach(marginalia) { item in
                            let ratio = min(1.0, max(0.0, item.timestampSeconds / duration))
                            let exactX = width * ratio
                            let stemX = max(0, min(max(0, width - stemWidth), exactX - stemWidth / 2))
                            let badgeX = max(0, min(max(0, width - 8), exactX - 4))
                            let hitX = max(0, min(max(0, width - 44), exactX - 22))
                            let pinColor = categoryColor(item.category)

                            Rectangle()
                                .fill(pinColor)
                                .frame(width: stemWidth, height: 22)
                                .offset(x: stemX, y: 6)
                                .allowsHitTesting(false)

                            Circle()
                                .fill(pinColor)
                                .frame(width: 8, height: 8)
                                .offset(x: badgeX, y: -10)
                                .allowsHitTesting(false)

                            Button {
                                jumpTo(item, in: track)
                            } label: {
                                Color.clear
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: hitX)
                            .accessibilityLabel("\(categoryTitle(item.category)) note at \(MobileLibraryFormatting.trackDuration(item.timestampSeconds)): \(item.note)")
                            .accessibilityHint("Jumps playback to this timestamp")
                        }
                    }
                }
                .frame(height: 44)

                HStack {
                    Text("0:00")
                    Spacer()
                    Text(MobileLibraryFormatting.trackDuration(duration))
                }
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)

                AnnotatedFolioPinAtPlayheadButton(
                    clock: playback.clock,
                    isSelectedTrackPlaying: isSelectedTrackPlaying,
                    foregroundColor: palette.instrumentPaper.color,
                    backgroundColor: palette.primaryInk.color
                ) {
                    showingNewEditor = true
                }
            }
        }
    }

    // MARK: - Notes List

    private func notesListCard(track: Track) -> some View {
        instrumentCard(title: String(localized: "FOLIO ENTRIES"), trailing: String(localized: "TIME-ORDERED")) {
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            }
            if marginalia.isEmpty {
                Text("No notes for this song yet. Write down what you hear, a place in the score or a page of the booklet.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            } else {
                VStack(spacing: 10) {
                    ForEach(marginalia) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            entryHeader(item, in: track)

                            Text(item.note)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(palette.steelReference.color.opacity(0.32), lineWidth: hairline)
                        )
                    }
                }
            }
        }
    }

    /// One line where it fits. On a narrow screen the kind of note goes below instead of breaking between its letters.
    private func entryHeader(_ item: TrackMarginalia, in track: Track) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                timeButton(item, in: track)
                categoryLabel(item).fixedSize()
                bookletButton(item)
                Spacer(minLength: 0)
                changeButtons(item)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    timeButton(item, in: track)
                    bookletButton(item)
                    Spacer(minLength: 0)
                    changeButtons(item)
                }
                categoryLabel(item)
            }
        }
    }

    private func timeButton(_ item: TrackMarginalia, in track: Track) -> some View {
        Button {
            jumpTo(item, in: track)
        } label: {
            Text(MobileLibraryFormatting.trackDuration(item.timestampSeconds))
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .foregroundStyle(palette.instrumentPaper.color)
                .background(categoryColor(item.category), in: RoundedRectangle(cornerRadius: 3))
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump to \(MobileLibraryFormatting.trackDuration(item.timestampSeconds))")
    }

    private func categoryLabel(_ item: TrackMarginalia) -> some View {
        Text(categoryTitle(item.category).uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(categoryColor(item.category))
    }

    @ViewBuilder
    private func bookletButton(_ item: TrackMarginalia) -> some View {
        if let page = item.bookletPageIndex {
            Button {
                guard !booklets.isEmpty else { return }
                requestedBookletPageIndex = max(0, page)
                showingBookletSheet = true
            } label: {
                Label("p. \(page + 1)", systemImage: "book")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(booklets.isEmpty ? palette.secondaryInk.color.opacity(0.6) : palette.prussian.color)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(booklets.isEmpty)
            .accessibilityLabel(booklets.isEmpty ? "Booklet page \(page + 1) unavailable" : "Open booklet page \(page + 1)")
        }
    }

    private func changeButtons(_ item: TrackMarginalia) -> some View {
        HStack(spacing: 8) {
            Button {
                editingItem = item
            } label: {
                Image(systemName: "pencil")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit note at \(MobileLibraryFormatting.trackDuration(item.timestampSeconds))")

            Button(role: .destructive) {
                itemToDelete = item
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(palette.oxblood.color)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete note at \(MobileLibraryFormatting.trackDuration(item.timestampSeconds))")
        }
    }

    // MARK: - Open Export

    private func exportCard(track: Track) -> some View {
        let markdownPayload = LazyMarginaliaMarkdownExport(track: track, items: marginalia)
        let jsonPayload = LazyMarginaliaJSONExport(track: track, items: marginalia)
        return instrumentCard(
            title: String(localized: "OPEN ARCHIVAL EXPORT"),
            trailing: String(localized: "ZERO LOCK-IN"),
            infoTitle: String(localized: "Open Archival Export"),
            infoMessage: String(localized: "Generates plain Markdown or structured JSON on demand when shared so your listening notes stay portable and never lock you in.")
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ShareLink(
                        item: markdownPayload,
                        preview: SharePreview("\(track.displayTitle) Marginalia.md")
                    ) {
                        Label("Share Markdown", systemImage: "doc.richtext")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    ShareLink(
                        item: jsonPayload,
                        preview: SharePreview("\(track.displayTitle) Marginalia.json")
                    ) {
                        Label("Share JSON", systemImage: "curlybraces")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Persistence & Helpers

    private func reloadSelectedTrackData() async {
        guard let track = selectedTrack else {
            marginalia = []
            booklets = []
            return
        }
        let targetTrackID = track.id
        do {
            let fetched = try await store.database.fetchTrackMarginalia(trackID: targetTrackID)
            guard !Task.isCancelled, selectedTrack?.id == targetTrackID else { return }
            marginalia = fetched
        } catch {
            guard !Task.isCancelled, selectedTrack?.id == targetTrackID else { return }
            marginalia = []
            statusMessage = error.plainText
        }
        // Looking for booklets reads the folder of the album. The notes do not wait for that.
        let albumTracks = store.album(containing: targetTrackID)?.tracks ?? [track]
        let fetchedBooklets = await MobileAlbumBooklets.discover(for: albumTracks)
        guard !Task.isCancelled, selectedTrack?.id == targetTrackID else { return }
        booklets = fetchedBooklets
    }

    /// The song can be changed or deleted on another page or by a sync. An open note stays with its song until it is closed.
    private func followLibrary() {
        guard let selected = selectedTrack, editingItem == nil, !showingNewEditor else { return }
        if let current = store.track(by: selected.id) {
            selectedTrack = current
        } else if selectionWasInLibrary {
            selectedTrack = playback.currentTrack.flatMap { store.track(by: $0.id) } ?? store.tracks.first
        }
    }

    /// Answers with what went wrong, so that the words typed stay on screen.
    private func saveMarginalia(_ item: TrackMarginalia) async -> String? {
        if selectionWasInLibrary, store.track(by: item.trackID) == nil {
            return String(localized: "This recording is no longer in your library.")
        }
        do {
            try await store.database.upsertTrackMarginalia(item)
        } catch {
            return String(localized: "Could not save note: \(error.plainText)")
        }
        statusMessage = String(localized: "Saved marginalia pin.")
        Task { await reloadSelectedTrackData() } // looks for the booklet too, and the editor must not wait for that
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        return nil
    }

    private func deleteMarginalia(_ item: TrackMarginalia) async {
        do {
            try await store.database.deleteTrackMarginalia(id: item.id)
            try? await store.database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: SidecarMergeEngine.EntityKind.marginalia,
                entityID: item.id.uuidString,
                deletedAt: Date(),
                trackID: item.trackID
            ))
            statusMessage = nil // "Saved" was about another note
            await reloadSelectedTrackData()
        } catch {
            statusMessage = String(localized: "Could not delete note: \(error.plainText)")
        }
    }

    private func jumpTo(_ item: TrackMarginalia, in track: Track) {
        if playback.currentTrack?.id == track.id {
            playback.seek(to: item.timestampSeconds)
        } else {
            Task {
                await playback.play(
                    tracks: [track],
                    startingAt: 0,
                    sourceLabel: String(localized: "Annotated Folio"),
                    elapsedSeconds: item.timestampSeconds
                )
            }
        }
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func categoryTitle(_ category: MarginaliaCategory) -> String {
        switch category {
        case .listening: return String(localized: "Listening")
        case .mastering: return String(localized: "Mastering")
        case .scoreCue: return String(localized: "Score Cue")
        case .bookletAnchor: return String(localized: "Booklet Anchor")
        }
    }

    private func categoryColor(_ category: MarginaliaCategory) -> Color {
        switch category {
        case .listening: return palette.primaryInk.color
        case .mastering: return palette.terracottaLow.color
        case .scoreCue: return palette.celadonHigh.color
        case .bookletAnchor: return palette.prussian.color
        }
    }

    private func instrumentCard<Content: View>(
        title: String,
        trailing: String,
        infoTitle: String? = nil,
        infoMessage: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MobileInstrumentCardHeader(title: title, trailing: trailing, infoTitle: infoTitle,
                                       infoMessage: infoMessage, secondaryInk: palette.secondaryInk.color)
            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }
}

private struct LazyMarginaliaMarkdownExport: Transferable {
    let track: Track
    let items: [TrackMarginalia]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { payload in
            Data(MarginaliaExporter.markdown(track: payload.track, items: payload.items).utf8)
        }
        .suggestedFileName("SonoKeep-Marginalia.md")
    }
}

private struct LazyMarginaliaJSONExport: Transferable {
    let track: Track
    let items: [TrackMarginalia]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { payload in
            (try? MarginaliaExporter.jsonData(track: payload.track, items: payload.items)) ?? Data("{}".utf8)
        }
        .suggestedFileName("SonoKeep-Marginalia.json")
    }
}

private struct AnnotatedFolioPlayheadBar: View {
    @ObservedObject var clock: MobilePlaybackClock
    let duration: Double
    let width: CGFloat
    let color: Color

    var body: some View {
        let ratio = min(1.0, max(0.0, clock.currentTime / max(1.0, duration)))
        Rectangle()
            .fill(color)
            .frame(width: 2, height: 34)
            .offset(x: width * ratio)
            .accessibilityHidden(true)
    }
}

private struct AnnotatedFolioPinAtPlayheadButton: View {
    @ObservedObject var clock: MobilePlaybackClock
    let isSelectedTrackPlaying: Bool
    let foregroundColor: Color
    let backgroundColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                isSelectedTrackPlaying
                    ? "Pin Note at Playhead (\(MobileLibraryFormatting.trackDuration(clock.currentTime)))"
                    : "Add Time-Coded Marginalia Pin",
                systemImage: "plus"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

private struct MarginaliaEditorSheet: View {
    let track: Track
    let existing: TrackMarginalia?
    /// Answers with the reason when the note could not be saved.
    let onSave: @MainActor (TrackMarginalia) async -> String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var theme
    @State private var timestampSeconds: Double
    @State private var noteText: String
    @State private var category: MarginaliaCategory
    @State private var linkBookletPage: Bool
    @State private var bookletPageOneBased: Int
    @State private var confirmingDiscard = false
    @State private var saving = false
    @State private var problem: String?

    /// Only what was typed or chosen counts, not a moved slider without a word beside it.
    private var hasEdits: Bool {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let existing else { return !trimmed.isEmpty }
        let page: Int? = linkBookletPage ? bookletPageOneBased - 1 : nil
        return trimmed != existing.note
            || category != existing.category
            || abs(timestampSeconds - existing.timestampSeconds) > 0.001
            || page != existing.bookletPageIndex
    }

    init(
        track: Track,
        existing: TrackMarginalia?,
        defaultTimestamp: Double,
        onSave: @escaping @MainActor (TrackMarginalia) async -> String?
    ) {
        self.track = track
        self.existing = existing
        self.onSave = onSave
        self._timestampSeconds = State(initialValue: existing?.timestampSeconds ?? defaultTimestamp)
        self._noteText = State(initialValue: existing?.note ?? "")
        self._category = State(initialValue: existing?.category ?? .listening)
        self._linkBookletPage = State(initialValue: existing?.bookletPageIndex != nil)
        self._bookletPageOneBased = State(initialValue: (existing?.bookletPageIndex ?? 0) + 1)
    }

    var body: some View {
        NavigationStack {
            MobileForm {
                if let problem {
                    Section { Text(problem).foregroundStyle(.criticalInk) }
                }
                Section("Timecode") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Position")
                            Spacer()
                            Text(MobileLibraryFormatting.trackDuration(timestampSeconds))
                                .font(.body.monospacedDigit())
                        }
                        Slider(value: $timestampSeconds, in: 0...max(1.0, track.effectiveDurationSeconds))
                    }
                }

                Section("Category") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        categoryPill(.listening, title: "Listening")
                        categoryPill(.mastering, title: "Mastering")
                        categoryPill(.scoreCue, title: "Score Cue")
                        categoryPill(.bookletAnchor, title: "Booklet Anchor")
                    }
                    .padding(.vertical, 4)
                }

                Section("Note") {
                    TextEditor(text: $noteText)
                        .frame(minHeight: 110)
                }

                Section("PDF Booklet Reference") {
                    Toggle("Anchor to Booklet Page", isOn: $linkBookletPage)
                    if linkBookletPage {
                        Stepper("Booklet Page \(bookletPageOneBased)", value: $bookletPageOneBased, in: 1...999)
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle(existing == nil ? "New Marginalia Pin" : "Edit Marginalia Pin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasEdits { confirmingDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        let now = Date()
                        let item = TrackMarginalia(
                            id: existing?.id ?? UUID(),
                            trackID: track.id,
                            timestampSeconds: timestampSeconds,
                            note: trimmed,
                            category: category,
                            bookletPageIndex: linkBookletPage ? max(0, bookletPageOneBased - 1) : nil,
                            createdAt: existing?.createdAt ?? now,
                            updatedAt: now
                        )
                        saving = true
                        Task {
                            problem = await onSave(item)
                            saving = false
                            if problem == nil { dismiss() }
                        }
                    }
                    .disabled(saving || noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Discard your note changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(hasEdits)
        .mobilePresentationSizingForm()
        .mobileSheetTheme() // also keeps a resized window and page shortcuts from closing it with the note
    }

    private func categoryPill(_ value: MarginaliaCategory, title: LocalizedStringKey) -> some View {
        let selected = category == value
        return Button {
            category = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? theme.onFill : theme.primaryInk)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .background(selected ? theme.accentButtonFill : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
