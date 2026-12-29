import Combine
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

/// Interactive Synchronized Lyrics (`.lrc`) Tap-to-Sync Studio.
/// Play the track, press Stamp Line in rhythm to capture timestamps, adjust global or per-line offsets,
/// and save cleanly to a sidecar `.lrc` file without altering audio bytes.
public struct LyricsSyncStudioSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let track: Track
    public let initialText: String
    public let onSavedLRC: ((String) -> Void)?

    @State private var lines: [LRCSyncLine] = []
    @State private var cursorIndex: Int = 0
    @State private var draftInputText: String = ""
    @State private var isEditingSourceText: Bool = false
    @State private var statusMessage: String? = nil
    @State private var hasUnsavedChanges: Bool = false
    @State private var showDiscardConfirmation: Bool = false
    @State private var showOverwriteConfirmation: Bool = false
    @State private var pendingOverwriteFilename: String = ""
    @State private var activeLineIndex: Int? = nil
    @State private var isSaving: Bool = false

    public init(track: Track, initialText: String, onSavedLRC: ((String) -> Void)? = nil) {
        self.track = track
        self.initialText = initialText
        self.onSavedLRC = onSavedLRC
    }

    private var isTargetTrackPlaying: Bool {
        appState.currentTrack?.id == track.id && appState.playbackStatus == .playing
    }

    private var currentPlaybackSeconds: Double {
        if appState.currentTrack?.id == track.id {
            return appState.playbackProgress.currentTimeSeconds
        }
        return 0
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Synchronized Lyrics Studio (.lrc)")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text("\(track.displayTitle) — \(track.artistDisplay)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
                Spacer()
                LyricsStudioClock(
                    progress: appState.playbackProgress,
                    isCurrentTrack: appState.currentTrack?.id == track.id
                )
            }

            HStack(spacing: 8) {
                Button {
                    appState.togglePlayPause(ofShown: track)
                } label: {
                    Label(
                        appState.currentTrack?.id == track.id && appState.playbackStatus == .playing ? "Pause" : "Play Track",
                        systemImage: appState.currentTrack?.id == track.id && appState.playbackStatus == .playing ? "pause.fill" : "play.fill"
                    )
                }
                .controlSize(.small)

                Button {
                    stampCurrentLineAndAdvance()
                } label: {
                    Label("Stamp Line", systemImage: "stopwatch.fill")
                }
                .prominentButton()
                .controlSize(.small)
                .keyboardShortcut("t", modifiers: [])
                .disabled(lines.isEmpty || isEditingSourceText || !isTargetTrackPlaying)
                .help(isTargetTrackPlaying ? "Stamp current playback timestamp onto highlighted line (T)" : "Play this track first before stamping timestamps")

                Divider().frame(height: 16)

                Group {
                    Button("-500ms") { shiftAll(-0.5) }
                    Button("-100ms") { shiftAll(-0.1) }
                    Button("+100ms") { shiftAll(0.1) }
                    Button("+500ms") { shiftAll(0.5) }
                }
                .controlSize(.mini)
                .disabled(lines.allSatisfy { $0.timestampSeconds == nil })

                Spacer()

                Button(isEditingSourceText ? "Done Editing Text" : "Edit Raw Text") {
                    if isEditingSourceText {
                        applyRawText()
                    } else {
                        draftInputText = lines.map { line in
                            if let ts = line.timestampSeconds {
                                return "\(LRCBuilderEngine.formatTimestamp(ts))\(line.text)"
                            }
                            return line.text
                        }.joined(separator: "\n")
                        isEditingSourceText = true
                    }
                }
                .controlSize(.small)
            }

            if isEditingSourceText {
                TextEditor(text: $draftInputText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 280)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                    .onChange(of: draftInputText) { _, _ in
                        hasUnsavedChanges = true
                    }
            } else if lines.isEmpty {
                VStack(spacing: 8) {
                    Text("No lyrics lines loaded yet.")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                    Button("Paste / Type Lyrics") {
                        isEditingSourceText = true
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 280)
                .background(palette.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                let activeIdx = activeLineIndex
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                            HStack(spacing: 10) {
                                Button {
                                    cursorIndex = idx
                                    if let ts = line.timestampSeconds, appState.currentTrack?.id == track.id {
                                        appState.seek(to: ts)
                                    }
                                } label: {
                                    Text(line.formattedTimestamp)
                                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                                        .foregroundStyle(line.timestampSeconds != nil ? palette.accent : palette.tertiaryInk)
                                        .frame(width: 78, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                Text(line.text)
                                    .font(SKTokens.bodyFont(textSize, weight: idx == cursorIndex || idx == activeIdx ? .semibold : .regular))
                                    .foregroundStyle(idx == activeIdx ? palette.accent : palette.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if line.timestampSeconds != nil {
                                    Button {
                                        LRCBuilderEngine.nudgeLine(lines: &lines, index: idx, by: -0.1)
                                        hasUnsavedChanges = true
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Nudge -100ms")
                                    .accessibilityLabel("Nudge line \(idx + 1) earlier by 100 milliseconds")

                                    Button {
                                        LRCBuilderEngine.nudgeLine(lines: &lines, index: idx, by: 0.1)
                                        hasUnsavedChanges = true
                                    } label: {
                                        Image(systemName: "plus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Nudge +100ms")
                                    .accessibilityLabel("Nudge line \(idx + 1) later by 100 milliseconds")

                                    Button {
                                        lines[idx].timestampSeconds = nil
                                        hasUnsavedChanges = true
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Clear timestamp")
                                    .accessibilityLabel("Clear timestamp for line \(idx + 1)")
                                }
                            }
                            .padding(.vertical, 2)
                            .listRowBackground(
                                idx == cursorIndex
                                    ? palette.accent.opacity(0.14)
                                    : (idx == activeIdx ? palette.surface : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                cursorIndex = idx
                            }
                            .id(idx)
                        }
                    }
                    .listStyle(.inset)
                    .frame(minHeight: 280)
                    .onChange(of: cursorIndex) { _, newIdx in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
            }

            HStack {
                if let statusMessage {
                    Text(statusMessage)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else if !isTargetTrackPlaying {
                    Text("Click Play Track above, then press T in rhythm to stamp each highlighted line.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text("Press T while playing to stamp each highlighted line. Saves sidecar .lrc without modifying audio bytes.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
                Spacer()
                Button("Close") {
                    if hasUnsavedChanges {
                        showDiscardConfirmation = true
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.cancelAction)
                Button("Save Sidecar .lrc") {
                    requestSaveSidecar()
                }
                .prominentButton()
                .disabled(isSaving || lines.allSatisfy { $0.timestampSeconds == nil })
            }
        }
        .padding(16)
        .frame(width: 680, height: 480)
        .background(palette.background)
        .onAppear {
            lines = LRCBuilderEngine.parseLines(from: initialText)
            draftInputText = initialText
            cursorIndex = 0
            hasUnsavedChanges = false
        }
        .onReceive(appState.playbackProgress.$currentTimeSeconds) { seconds in
            updateActiveLine(atSeconds: seconds)
        }
        .onChange(of: lines) { _, _ in
            updateActiveLine(atSeconds: appState.playbackProgress.currentTimeSeconds)
        }
        .confirmationDialog(
            "Discard unsaved lyric timestamps?",
            isPresented: $showDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                hasUnsavedChanges = false
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("You have unsaved timestamp edits for \"\(track.displayTitle)\". Closing now will discard them.")
        }
        .confirmationDialog(
            "Overwrite existing \(pendingOverwriteFilename)?",
            isPresented: $showOverwriteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Overwrite .lrc File", role: .destructive) {
                performSaveSidecar()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A sidecar lyrics file already exists alongside this audio file. Overwriting replaces its timestamps without modifying audio bytes.")
        }
    }

    /// Playback time ticks several times a second; the list only redraws when the active line changes.
    private func updateActiveLine(atSeconds seconds: Double) {
        let next = appState.currentTrack?.id == track.id
            ? LRCBuilderEngine.activeLineIndex(in: lines, atSeconds: seconds)
            : nil
        if next != activeLineIndex {
            activeLineIndex = next
        }
    }

    private func applyRawText() {
        lines = LRCBuilderEngine.parseLines(from: draftInputText)
        cursorIndex = min(cursorIndex, max(0, lines.count - 1))
        hasUnsavedChanges = true
        isEditingSourceText = false
    }

    private func stampCurrentLineAndAdvance() {
        guard isTargetTrackPlaying, cursorIndex < lines.count else { return }
        LRCBuilderEngine.stamp(lines: &lines, index: cursorIndex, atSeconds: currentPlaybackSeconds)
        hasUnsavedChanges = true
        if cursorIndex + 1 < lines.count {
            cursorIndex += 1
        }
    }

    private func shiftAll(_ delta: Double) {
        LRCBuilderEngine.shiftAll(lines: &lines, by: delta)
        hasUnsavedChanges = true
        statusMessage = String(localized: "Shifted all timestamps by \(shownNumber("%+.1f", delta))s")
    }

    private func requestSaveSidecar() {
        if isEditingSourceText {
            applyRawText()
            guard lines.contains(where: { $0.timestampSeconds != nil }) else {
                statusMessage = String(localized: "Add at least one timestamp before saving.")
                return
            }
        }
        if appState.preferences.tagWritePolicy == .canWriteTags {
            let dest = URL(fileURLWithPath: track.filePath).deletingPathExtension().appendingPathExtension("lrc")
            if FileManager.default.fileExists(atPath: dest.path) {
                pendingOverwriteFilename = dest.lastPathComponent
                showOverwriteConfirmation = true
                return
            }
        }
        performSaveSidecar()
    }

    /// The lyrics may be shown earlier or later than their old times say. That must not move the new times as well.
    private func resetOffsetForNewTimes(_ saved: [LRCSyncLine]) {
        guard appState.currentTrack?.id == track.id,
              LRCBuilderEngine.parseLines(from: initialText).map(\.timestampSeconds) != saved.map(\.timestampSeconds) else { return }
        appState.resetLyricsSyncOffset()
    }

    private func performSaveSidecar() {
        guard !isSaving else { return }
        let savedLines = lines
        let rendered = LRCBuilderEngine.renderLRC(
            lines: savedLines,
            title: track.displayTitle,
            artist: track.artistDisplay,
            album: track.album
        )
        let allPlainText = savedLines
            .map { SyncedLyricLine.parseEnhancedWords(from: $0.text, lineTimestamp: 0).plainText }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let plainToSave: String? = allPlainText.isEmpty ? nil : allPlainText
        let targetTrack = track

        isSaving = true
        // The songs of a CUE album share one file, so a text file beside it would only hold the words of the last one saved.
        if appState.preferences.tagWritePolicy != .canWriteTags || targetTrack.cueSheetPath != nil || targetTrack.cueTrackNumber != nil {
            Task { @MainActor in
                defer { isSaving = false }
                let saved = await appState.saveSyncedLyricsToLibrary(
                    rendered,
                    plainText: plainToSave,
                    for: targetTrack
                )
                guard saved else {
                    statusMessage = String(localized: "Save Failed")
                    return
                }
                if lines == savedLines {
                    hasUnsavedChanges = false
                }
                resetOffsetForNewTimes(savedLines)
                onSavedLRC?(rendered)
                statusMessage = String(localized: "Saved Synced Lyrics")
                appState.showToast(String(localized: "Saved Synced Lyrics"), detail: targetTrack.displayTitle)
            }
            return
        }

        Task { @MainActor in
            defer { isSaving = false }
            do {
                let (dest, isInLibrary) = try await appState.saveSidecarAndLibraryLyrics(
                    LyricsData(plainText: plainToSave, syncedLRC: rendered),
                    for: targetTrack
                )
                guard isInLibrary else {
                    statusMessage = String(localized: "Save Failed")
                    return
                }
                if lines == savedLines {
                    hasUnsavedChanges = false
                }
                resetOffsetForNewTimes(savedLines)
                onSavedLRC?(rendered)
                statusMessage = String(localized: "Saved \(dest.lastPathComponent)")
                appState.showToast(String(localized: "Saved Synced Lyrics"), detail: dest.lastPathComponent)
            } catch {
                statusMessage = String(localized: "Save failed: \(error.plainText)")
            }
        }
    }
}

/// Observes the playback clock on its own so the studio's lyric list does not redraw on every tick.
private struct LyricsStudioClock: View {
    @ObservedObject var progress: PlaybackProgressState
    let isCurrentTrack: Bool
    @Environment(\.skPalette) private var palette

    var body: some View {
        Text(LRCBuilderEngine.formatTimestamp(isCurrentTrack ? progress.currentTimeSeconds : 0))
            .font(.system(.body, design: .monospaced).weight(.semibold))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
