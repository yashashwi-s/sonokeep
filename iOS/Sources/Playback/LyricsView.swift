import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

/// Local-only lyrics viewer supporting synced LRC lines (with highlight, smooth auto-scroll,
/// and tap-to-seek) and plain embedded or sidecar text lyrics. Zero online lookups.
public struct LyricsView: View {
    public let lyrics: LyricsData
    public let syncedLines: [SyncedLyricLine]
    public let currentTime: Double
    public let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var userIsScrollingManually = false
    @Environment(\.colorSchemeContrast) private var contrast
    private let lyricsOffsetSeconds: Double
    private let onNudgeOffset: ((Double) -> Void)?
    private let onResetOffset: (() -> Void)?
    private let onOpenTapSync: (() -> Void)?

    public init(
        lyrics: LyricsData,
        syncedLines: [SyncedLyricLine],
        currentTime: Double,
        onSeek: @escaping (Double) -> Void,
        lyricsOffsetSeconds: Double = 0.0,
        onNudgeOffset: ((Double) -> Void)? = nil,
        onResetOffset: (() -> Void)? = nil,
        onOpenTapSync: (() -> Void)? = nil
    ) {
        self.lyrics = lyrics
        self.syncedLines = syncedLines
        self.currentTime = currentTime
        self.onSeek = onSeek
        self.lyricsOffsetSeconds = lyricsOffsetSeconds
        self.onNudgeOffset = onNudgeOffset
        self.onResetOffset = onResetOffset
        self.onOpenTapSync = onOpenTapSync
    }

    /// Computes the active synced line index for `time` (latest line whose timestamp <= time + 0.05s).
    public static func activeLineIndex(in lines: [SyncedLyricLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        let threshold = time + 0.05
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if lines[mid].timestampSeconds <= threshold { lower = mid + 1 }
            else { upper = mid }
        }
        return lower == 0 ? nil : lower - 1
    }

    private var activeIndex: Int? {
        Self.activeLineIndex(in: syncedLines, at: currentTime + lyricsOffsetSeconds)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !syncedLines.isEmpty || lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                if onOpenTapSync != nil || (!syncedLines.isEmpty && onNudgeOffset != nil) {
                    ViewThatFits(in: .horizontal) {
                        timingControls.fixedSize(horizontal: true, vertical: false)
                        ScrollView(.horizontal) { timingControls }.scrollIndicators(.hidden)
                    }
                }
            }
            if !syncedLines.isEmpty {
                syncedLyricsScrollView
            } else if let plain = lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !plain.isEmpty {
                unsyncedLyricsScrollView(plain)
            } else {
                emptyLyricsView
            }
        }
        .onDisappear { userIsScrollingManually = false }
    }

    private var timingControls: some View {
        HStack(spacing: 8) {
            if !syncedLines.isEmpty, let onNudgeOffset {
                Button("−0.25s") { onNudgeOffset(-0.25) }
                    .accessibilityLabel("Show lyrics a quarter second later")
                    .disabled(lyricsOffsetSeconds <= -10)
                Button {
                    onResetOffset?()
                } label: {
                    Text(String(format: lyricsOffsetSeconds == 0 ? "%.2fs" : "%+.2fs", lyricsOffsetSeconds))
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.quaternary, in: Capsule())
                }
                .disabled(onResetOffset == nil)
                .accessibilityHint("Reset timing offset")
                Button("+0.25s") { onNudgeOffset(0.25) }
                    .accessibilityLabel("Show lyrics a quarter second earlier")
                    .disabled(lyricsOffsetSeconds >= 10)
            }
            if let onOpenTapSync {
                Button("Sync", systemImage: "metronome", action: onOpenTapSync)
                    .accessibilityLabel("Tap to sync lyrics")
            }
        }
        .padding(.horizontal, 12)
        .font(.subheadline.monospacedDigit())
        .buttonStyle(LyricTimingButtonStyle())
    }

    private var syncedLyricsScrollView: some View {
        let isRegular = horizontalSizeClass == .regular
        let active = activeIndex
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isRegular ? 18 : 14) {
                    ForEach(syncedLines.indices, id: \.self) { idx in
                        let line = syncedLines[idx]
                        let isActive = (idx == active)
                        let displayText = line.text.isEmpty ? "..." : line.text

                        Button {
                            userIsScrollingManually = false
                            onSeek(max(0, line.timestampSeconds - lyricsOffsetSeconds))
                        } label: {
                            Text(displayText)
                                .font(isRegular ? .title2.weight(.medium) : .title3.weight(.medium))
                                .lineSpacing(4)
                                .foregroundStyle(isActive || contrast == .increased ? Color.primary : Color.secondary)
                                // A fractional stroke adds emphasis without changing glyph advances.
                                .shadow(color: .primary.opacity(isActive ? 0.65 : 0), radius: 0, x: 0.4)
                                .scaleEffect(isActive && !reduceMotion ? 1.03 : 1, anchor: .leading)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isActive)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                        .accessibilityLabel(line.text.isEmpty ? "Instrumental break" : line.text)
                        .accessibilityValue(isActive ? "Current line" : formatTimestampForVoiceOver(line.timestampSeconds))
                        .accessibilityHint("Double tap to jump to this lyric")
                        .accessibilityAddTraits(isActive ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24).padding(.bottom, 84)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in
                if !userIsScrollingManually { userIsScrollingManually = true }
            })
            .overlay(alignment: .bottom) {
                if userIsScrollingManually {
                    Button {
                        userIsScrollingManually = false
                        proxy.scrollTo(active ?? 0, anchor: .center)
                    } label: {
                        Label("Follow Lyrics", systemImage: "location.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 8)
                }
            }
            .onChange(of: active, initial: true) { oldIdx, newIdx in
                guard !userIsScrollingManually else { return }
                let target = newIdx ?? 0
                if reduceMotion || oldIdx == newIdx {
                    proxy.scrollTo(target, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
    }

    private func unsyncedLyricsScrollView(_ text: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let source = lyrics.source, !source.isEmpty {
                    Text(source == "embedded" ? "Embedded lyrics" : source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(text)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
    }

    private var emptyLyricsView: some View {
        ContentUnavailableView {
            Label("No Lyrics", systemImage: "quote.bubble")
        } description: {
            Text("Embedded lyrics and .lrc files stored next to this song appear here.")
        }
    }

    private func formatTimestampForVoiceOver(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        let minLabel = mins == 1 ? "1 minute" : "\(mins) minutes"
        let secLabel = secs == 1 ? "1 second" : "\(secs) seconds"
        if mins == 0 {
            return secLabel
        }
        if secs == 0 {
            return minLabel
        }
        return "\(minLabel) \(secLabel)"
    }
}

private struct LyricTimingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Capture the source and text once. Playback may advance while the user reviews a take.
struct MobileTapToSyncLyricsSheet: View {
    struct Source: Identifiable {
        let track: Track
        let lines: [String]
        var id: UUID { track.id }

        init(track: Track, lyrics: LyricsData, syncedLines: [SyncedLyricLine]) {
            self.track = track
            let plain = lyrics.plainText?.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty } ?? []
            self.lines = plain.isEmpty ? syncedLines.map(\.text) : plain
        }
    }

    @ObservedObject var controller: MobilePlaybackController
    let source: Source
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stamps: [Int] = []
    @State private var errorMessage: String?
    @State private var confirmOverwrite = false
    @State private var saving = false

    private var sameTrack: Bool { controller.currentTrack?.id == source.id }
    private var complete: Bool { stamps.count == source.lines.count && !stamps.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(source.track.displayTitle).font(.headline)
                    Text("\(stamps.count) of \(source.lines.count) lines timed")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    ProgressView(value: Double(stamps.count), total: Double(max(1, source.lines.count)))
                    if sameTrack {
                        playback
                    } else {
                        Text("Playback changed. Return to this song to continue timing.")
                    }
                    if complete {
                        Label("All lines timed", systemImage: "checkmark.circle")
                            .font(.title2.bold())
                    } else if source.lines.indices.contains(stamps.count) {
                        Text(source.lines[stamps.count].isEmpty ? "Instrumental break" : source.lines[stamps.count])
                            .font(.title2.bold())
                            .accessibilityAddTraits(.updatesFrequently)
                        if stamps.count + 1 < source.lines.count {
                            Text(source.lines[stamps.count + 1]).foregroundStyle(.secondary)
                        }
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    Button(action: stamp) {
                        Text("Tap to Stamp Current Line")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .disabled(!sameTrack || complete || saving)
                    Button {
                        _ = stamps.popLast()
                        errorMessage = nil
                    } label: {
                        Label("Undo Last Stamp", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
                    }
                    .disabled(stamps.isEmpty || saving)
                }
                .padding(.horizontal)
            }
            .navigationTitle("Tap to Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save .lrc") {
                        let url = URL(fileURLWithPath: source.track.filePath)
                            .deletingPathExtension().appendingPathExtension("lrc")
                        if FileManager.default.fileExists(atPath: url.path) { confirmOverwrite = true }
                        else { save() }
                    }
                    .disabled(!complete || saving)
                    .confirmationDialog("Replace the existing .lrc file?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
                        Button("Replace Lyrics", role: .destructive) { save() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(!stamps.isEmpty)
    }

    private var playback: some View {
        HStack {
            Button { controller.seek(to: 0) } label: {
                Image(systemName: "backward.end.fill").frame(width: 44, height: 44)
            }.accessibilityLabel("Restart song")
            Button { controller.togglePlayPause() } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
            }.accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
            Spacer()
            StampClock(clock: controller.clock)
        }
    }

    private func stamp() {
        guard sameTrack, source.lines.indices.contains(stamps.count) else { return }
        let tick = Int((max(0, controller.currentTime) * 100).rounded())
        guard tick > (stamps.last ?? -1) else {
            errorMessage = "Play past the previous line or undo its timestamp."
            return
        }
        errorMessage = nil
        stamps.append(tick)
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func save() {
        guard complete else { return }
        saving = true
        let lrc = zip(stamps, source.lines).map { tick, line in
            String(format: "[%02d:%02d.%02d]", tick / 6000, tick / 100 % 60, tick % 100) + line
        }.joined(separator: "\n")
        Task {
            defer { saving = false }
            do {
                try await controller.saveSyncedLRC(lrc, for: source.track)
                if sameTrack { controller.resetLyricsOffset() }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private struct StampClock: View {
        @ObservedObject var clock: MobilePlaybackClock
        var body: some View {
            let ticks = Int((max(0, clock.currentTime) * 100).rounded())
            Text(String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100))
                .font(.title3.monospacedDigit())
        }
    }
}
