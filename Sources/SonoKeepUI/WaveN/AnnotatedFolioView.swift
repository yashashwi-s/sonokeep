import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

/// Wave N Annotated Folio:
/// Time-coded Track Marginalia drawer/popover supporting Listening, Mastering, Score Cue,
/// and PDF Booklet Page Anchor pins, with zero-lock-in Markdown & JSON export.
public struct AnnotatedFolioView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public let track: Track?
    public let onDismiss: (() -> Void)?

    @State private var noteText: String = ""
    @State private var draft = FolioDraft()
    @State private var selectedCategory: MarginaliaCategory = .listening
    @State private var bookletPageText: String = ""
    @State private var useCurrentTime: Bool = true
    @State private var manualTimeSeconds: Double = 0.0
    @State private var isSavingNote: Bool = false
    @State private var deletingIDs: Set<UUID> = []
    @State private var jumpTask: Task<Void, Never>? = nil

    public init(track: Track? = nil, onDismiss: (() -> Void)? = nil) {
        self.track = track
        self.onDismiss = onDismiss
    }

    private var activeTrack: Track? {
        track ?? draft.track ?? appState.currentTrack ?? appState.selectedTracks.first
    }

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: hairlineHeight)
    }

    private var currentTrackItems: [TrackMarginalia] {
        guard let tid = activeTrack?.id else { return [] }
        if tid == draft.track?.id, tid != appState.currentTrack?.id, !draft.pins.isEmpty { return draft.pins }
        return appState.trackMarginalia
            .filter { $0.trackID == tid }
            .sorted { $0.timestampSeconds < $1.timestampSeconds }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Annotated Folio")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    if let activeTrack {
                        Text("\(activeTrack.displayTitle) — \(activeTrack.artistDisplay)")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    } else {
                        Text("Play or select a track to record time-coded notes.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                Spacer()
                if let activeTrack {
                    Menu("Export") {
                        Button("Copy Markdown") {
                            Task {
                                let md = await appState.exportTrackMarginaliaMarkdown(for: activeTrack, items: currentTrackItems)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(md, forType: .string)
                                appState.showToast(String(localized: "Copied Folio Markdown"), detail: activeTrack.displayTitle)
                            }
                        }
                        Button("Export Markdown (.md)…") {
                            exportMarkdown(for: activeTrack)
                        }
                        Button("Export JSON (.json)…") {
                            exportJSON(for: activeTrack)
                        }
                    }
                    .controlSize(.small)
                }
                if let onDismiss {
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Annotated Folio")
                }
            }

            hairline

            if let activeTrack {
                // Composer
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("Category", selection: $selectedCategory) {
                            ForEach(MarginaliaCategory.allCases, id: \.self) { cat in
                                Text(categoryTitle(cat)).tag(cat)
                            }
                        }
                        .segmentedSwitch()
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        AnnotatedFolioTimestampToggle(
                            playbackProgress: appState.playbackProgress,
                            isCurrentTrack: appState.currentTrack?.id == activeTrack.id,
                            useCurrentTime: $useCurrentTime,
                            manualTimeSeconds: $manualTimeSeconds
                        )

                        Spacer()

                        if selectedCategory == .bookletAnchor {
                            HStack(spacing: 4) {
                                Text("PDF p.")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                TextField("1", text: $bookletPageText)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .frame(width: 48)
                                    .accessibilityLabel("Booklet page number")
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Add listening, mastering, score cue, or booklet note…", text: $noteText)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit {
                                commitNote(for: activeTrack)
                            }

                        Button("Pin") {
                            commitNote(for: activeTrack)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isSavingNote || noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
                )

                // Marginalia List
                if currentTrackItems.isEmpty {
                    VStack(spacing: 4) {
                        Text("No Marginalia Pins")
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                        Text("Pin timestamped observations above. Booklet anchors auto-turn pages in an open Digital Booklet window.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 110)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(currentTrackItems) { item in
                                marginaliaRow(item, track: activeTrack)
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(palette.background)
        .onChange(of: noteText) { _, text in
            let playing = appState.currentTrack
            if let seconds = draft.typed(
                text, on: activeTrack, pins: currentTrackItems,
                seconds: playing != nil && playing?.id == activeTrack?.id ? appState.playbackProgress.currentTimeSeconds : nil
            ), useCurrentTime {
                manualTimeSeconds = seconds
            }
        }
        .task(id: activeTrack?.id) {
            if let tid = activeTrack?.id {
                await appState.refreshTrackMarginalia(for: tid)
            }
        }
        .onDisappear {
            jumpTask?.cancel()
            jumpTask = nil
        }
    }

    private func marginaliaRow(_ item: TrackMarginalia, track: Track) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                jumpTask?.cancel()
                if appState.currentTrack?.id == track.id {
                    appState.seek(to: item.timestampSeconds)
                } else {
                    jumpTask = Task {
                        await appState.playTrack(track)
                        guard !Task.isCancelled, appState.currentTrack?.id == track.id else { return }
                        appState.seek(to: item.timestampSeconds)
                    }
                }
                if let pageIdx = item.bookletPageIndex {
                    _ = DigitalBookletWindowController.open(
                        for: track,
                        appState: appState,
                        jumpingToPDFPageIndex: pageIdx
                    )
                }
            } label: {
                Text(WaveformSeekbarView.formatTimestamp(item.timestampSeconds))
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(item.category == .bookletAnchor ? SKTokens.braunSignalOrange : palette.accentText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (item.category == .bookletAnchor ? SKTokens.braunSignalOrange.opacity(0.12) : palette.accentSoftFill),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("Jump to \(WaveformSeekbarView.formatTimestamp(item.timestampSeconds))")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(categoryTitle(item.category).uppercased())
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.tertiaryInk)
                    if let pageIdx = item.bookletPageIndex {
                        Text("Booklet p. \(pageIdx + 1)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(SKTokens.braunSignalOrange)
                    }
                }
                Text(item.note)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.ink)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(role: .destructive) {
                guard !deletingIDs.contains(item.id) else { return }
                deletingIDs.insert(item.id)
                Task {
                    defer { deletingIDs.remove(item.id) }
                    await appState.deleteTrackMarginalia(id: item.id, trackID: track.id)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
            }
            .buttonStyle(.borderless)
            .disabled(deletingIDs.contains(item.id))
            .accessibilityLabel("Delete marginalia note")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
        )
    }

    private func commitNote(for track: Track) {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSavingNote, !trimmed.isEmpty else { return }
        let isPlayingThisTrack = (appState.currentTrack?.id == track.id)
        let ts = (useCurrentTime && isPlayingThisTrack) ? appState.playbackProgress.currentTimeSeconds : max(0.0, manualTimeSeconds)
        let pageIdx: Int? = {
            guard selectedCategory == .bookletAnchor,
                  let oneBased = Int(bookletPageText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  oneBased >= 1 else {
                return nil
            }
            return oneBased - 1
        }()
        let cat = selectedCategory
        isSavingNote = true
        Task {
            defer { isSavingNote = false }
            let saved = await appState.addTrackMarginalia(
                trackID: track.id,
                timestampSeconds: ts,
                note: trimmed,
                category: cat,
                bookletPageIndex: pageIdx
            )
            if saved != nil {
                noteText = ""
                bookletPageText = ""
            }
        }
    }

    private func categoryTitle(_ category: MarginaliaCategory) -> String {
        switch category {
        case .listening: return String(localized: "Listening")
        case .mastering: return String(localized: "Mastering")
        case .scoreCue: return String(localized: "Score Cue")
        case .bookletAnchor: return String(localized: "Booklet")
        }
    }

    private func exportMarkdown(for track: Track) {
        let snapshotItems = currentTrackItems
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Track Marginalia (Markdown)")
        panel.nameFieldStringValue = "\(track.displayTitle) Marginalia.md"
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        panel.allowedContentTypes = [markdownType, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let md = await appState.exportTrackMarginaliaMarkdown(for: track, items: snapshotItems)
            do {
                try Data(md.utf8).write(to: url, options: .atomic)
                appState.showToast(String(localized: "Exported Marginalia Markdown"), detail: url.lastPathComponent, file: url)
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    private func exportJSON(for track: Track) {
        let snapshotItems = currentTrackItems
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Track Marginalia (JSON)")
        panel.nameFieldStringValue = "\(track.displayTitle) Marginalia.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try await appState.exportTrackMarginaliaJSON(for: track, items: snapshotItems)
                try data.write(to: url, options: .atomic)
                appState.showToast(String(localized: "Exported Marginalia JSON"), detail: url.lastPathComponent, file: url)
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }
}

/// The song a note is being written about. The music goes on meanwhile, and the note must not land on the next song.
struct FolioDraft {
    private(set) var track: Track?
    /// The pins of that song: the library's list changes with the music.
    private(set) var pins: [TrackMarginalia] = []

    /// Returns the place in the song when a note is begun, which counts once the song is over.
    mutating func typed(_ text: String, on current: Track?, pins: [TrackMarginalia], seconds: Double?) -> Double? {
        guard !text.isEmpty else {
            self = FolioDraft()
            return nil
        }
        guard track == nil, let current else { return nil }
        track = current
        self.pins = pins
        return seconds
    }
}

/// Isolated 5 Hz playback timestamp observer so "At mm:ss" ticks live during playback
/// without re-rendering the entire Annotated Folio list.
private struct AnnotatedFolioTimestampToggle: View {
    @Environment(\.skTextSize) private var textSize
    @ObservedObject var playbackProgress: PlaybackProgressState
    let isCurrentTrack: Bool
    @Binding var useCurrentTime: Bool
    @Binding var manualTimeSeconds: Double

    var body: some View {
        let effectiveUseLive = useCurrentTime && isCurrentTrack
        let resolvedTS = effectiveUseLive ? playbackProgress.currentTimeSeconds : manualTimeSeconds
        HStack(spacing: 8) {
            Toggle("At \(WaveformSeekbarView.formatTimestamp(resolvedTS))", isOn: $useCurrentTime)
                .accentCheckbox()
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .disabled(!isCurrentTrack)

            if !effectiveUseLive {
                TextField("sec", value: $manualTimeSeconds, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 68)
            }
        }
    }
}
