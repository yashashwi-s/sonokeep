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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedTrack: Track?
    @State private var marginalia: [TrackMarginalia] = []
    @State private var booklets: [DigitalBookletAsset] = []
    @State private var showingTrackPicker = false
    @State private var showingBookletSheet = false
    @State private var requestedBookletPageIndex = 0
    @State private var editingItem: TrackMarginalia?
    @State private var showingNewEditor = false
    @State private var statusMessage: String?

    public init(store: MobileLibraryStore, playback: MobilePlaybackController) {
        self.store = store
        self.playback = playback
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var isSelectedTrackPlaying: Bool {
        guard let selectedTrack else { return false }
        return playback.currentTrack?.id == selectedTrack.id
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                trackHeaderCard
                if let track = selectedTrack {
                    timelinePinCard(track: track)
                    notesListCard(track: track)
                    exportCard(track: track)
                } else {
                    ContentUnavailableView(
                        "No Track Selected",
                        systemImage: "bookmark.square",
                        description: Text("Import or play a song to anchor time-coded listening marginalia.")
                    )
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
            AnnotatedFolioTrackPickerSheet(
                tracks: store.tracks,
                onSelect: { track in
                    selectedTrack = track
                    showingTrackPicker = false
                },
                onCancel: {
                    showingTrackPicker = false
                }
            )
            .mobilePresentationSizingPage()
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
        .sheet(item: $editingItem) { item in
            if let track = selectedTrack {
                MarginaliaEditorSheet(
                    track: track,
                    existing: item,
                    defaultTimestamp: item.timestampSeconds,
                    onSave: { updated in
                        Task { await saveMarginalia(updated) }
                    }
                )
            }
        }
        .sheet(isPresented: $showingNewEditor) {
            if let track = selectedTrack {
                let defaultTime = isSelectedTrackPlaying ? playback.clock.currentTime : 0.0
                MarginaliaEditorSheet(
                    track: track,
                    existing: nil,
                    defaultTimestamp: defaultTime,
                    onSave: { created in
                        Task { await saveMarginalia(created) }
                    }
                )
            }
        }
        .task(id: selectedTrack?.id) {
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
                        Text("\(selectedTrack.artistDisplay) · \(selectedTrack.album)")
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
                Button("Change") {
                    showingTrackPicker = true
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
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
            if marginalia.isEmpty {
                Text("No marginalia anchored to this track yet. Record mastering observations, score cues, or liner booklet page references.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            } else {
                VStack(spacing: 10) {
                    ForEach(marginalia) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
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

                                Text(categoryTitle(item.category).uppercased())
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(categoryColor(item.category))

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

                                Spacer()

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
                                    Task { await deleteMarginalia(item) }
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(palette.oxblood.color)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete note at \(MobileLibraryFormatting.trackDuration(item.timestampSeconds))")
                            }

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

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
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
        let fetchedMarginalia = (try? await store.database.fetchTrackMarginalia(trackID: targetTrackID)) ?? []
        let albumTracks = store.album(containing: targetTrackID)?.tracks ?? [track]
        let fetchedBooklets = await MobileAlbumBooklets.discover(for: albumTracks)
        guard !Task.isCancelled, selectedTrack?.id == targetTrackID else { return }
        marginalia = fetchedMarginalia
        booklets = fetchedBooklets
    }

    private func saveMarginalia(_ item: TrackMarginalia) async {
        do {
            try await store.database.upsertTrackMarginalia(item)
            await reloadSelectedTrackData()
            statusMessage = String(localized: "Saved marginalia pin.")
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } catch {
            statusMessage = String(localized: "Could not save note: \(error.localizedDescription)")
        }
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
            await reloadSelectedTrackData()
        } catch {
            statusMessage = String(localized: "Could not delete note: \(error.localizedDescription)")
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
                    sourceLabel: "Annotated Folio",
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
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let infoTitle, let infoMessage {
                    MobileInfoPopoverButton(
                        title: infoTitle,
                        message: infoMessage,
                        tint: palette.secondaryInk.color
                    )
                }
                Spacer(minLength: 8)
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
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
    let onSave: (TrackMarginalia) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var timestampSeconds: Double
    @State private var noteText: String
    @State private var category: MarginaliaCategory
    @State private var linkBookletPage: Bool
    @State private var bookletPageOneBased: Int

    init(
        track: Track,
        existing: TrackMarginalia?,
        defaultTimestamp: Double,
        onSave: @escaping (TrackMarginalia) -> Void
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
                    Button("Cancel") { dismiss() }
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
                        onSave(item)
                        dismiss()
                    }
                    .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .mobilePresentationSizingForm()
    }

    private func categoryPill(_ value: MarginaliaCategory, title: LocalizedStringKey) -> some View {
        let selected = category == value
        return Button {
            category = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AnnotatedFolioTrackPickerSheet: View {
    let tracks: [Track]
    let onSelect: (Track) -> Void
    let onCancel: () -> Void

    @State private var searchText = ""

    private var filteredTracks: [Track] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tracks }
        return tracks.filter { track in
            track.displayTitle.localizedCaseInsensitiveContains(query)
                || track.artistDisplay.localizedCaseInsensitiveContains(query)
                || track.album.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredTracks.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List(filteredTracks, id: \.id) { track in
                        Button {
                            onSelect(track)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle).font(.body)
                                Text("\(track.artistDisplay) · \(track.album)")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search songs, artists, or albums")
            .navigationTitle("Select Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
    }
}
