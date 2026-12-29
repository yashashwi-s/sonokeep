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

    @Environment(\.mobileStudio) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @GestureState private var isTouchDraggingLyrics = false
    @State private var userIsScrollingManually = false
    @State private var autoResumeFollowTask: Task<Void, Never>?
    @State private var lyricCardImageToShare: UIImage?
    @Environment(\.colorSchemeContrast) private var contrast
    private let lyricsOffsetSeconds: Double
    private let onNudgeOffset: ((Double) -> Void)?
    private let onResetOffset: (() -> Void)?
    private let onOpenTapSync: (() -> Void)?
    private let trackTitle: String?
    private let trackArtist: String?
    private let trackID: UUID?
    private let onShareCard: ((UIImage) -> Void)?

    public init(
        lyrics: LyricsData,
        syncedLines: [SyncedLyricLine],
        currentTime: Double,
        onSeek: @escaping (Double) -> Void,
        lyricsOffsetSeconds: Double = 0.0,
        onNudgeOffset: ((Double) -> Void)? = nil,
        onResetOffset: (() -> Void)? = nil,
        onOpenTapSync: (() -> Void)? = nil,
        trackTitle: String? = nil,
        trackArtist: String? = nil,
        trackID: UUID? = nil,
        onShareCard: ((UIImage) -> Void)? = nil
    ) {
        self.lyrics = lyrics
        self.syncedLines = syncedLines
        self.currentTime = currentTime
        self.onSeek = onSeek
        self.lyricsOffsetSeconds = lyricsOffsetSeconds
        self.onNudgeOffset = onNudgeOffset
        self.onResetOffset = onResetOffset
        self.onOpenTapSync = onOpenTapSync
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.trackID = trackID
        self.onShareCard = onShareCard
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
            if studio.value.look.lyricsTreatment == .libretto,
               !syncedLines.isEmpty || lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                MobileLibrettoView(lines: syncedLines, plain: lyrics.plainText, time: currentTime,
                                   offset: lyricsOffsetSeconds, seek: onSeek) { index in
                    guard syncedLines.indices.contains(index) else { return }
                    shareCard(around: index)
                }
            } else if !syncedLines.isEmpty {
                syncedLyricsScrollView
            } else if let plain = lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !plain.isEmpty {
                unsyncedLyricsScrollView(plain)
            } else {
                emptyLyricsView
            }
        }
        .onChange(of: syncedLines) { _, _ in
            autoResumeFollowTask?.cancel()
            autoResumeFollowTask = nil
            userIsScrollingManually = false
        }
        .onChange(of: trackID) { _, _ in
            autoResumeFollowTask?.cancel()
            autoResumeFollowTask = nil
            userIsScrollingManually = false
        }
        .onDisappear {
            autoResumeFollowTask?.cancel()
            autoResumeFollowTask = nil
            userIsScrollingManually = false
        }
        .sheet(isPresented: Binding(
            get: { lyricCardImageToShare != nil },
            set: { if !$0 { lyricCardImageToShare = nil } }
        )) {
            if let image = lyricCardImageToShare {
                LyricShareCardSheet(image: image)
            }
        }
    }

    /// "+0.25", with the same minus sign as the button beside it.
    private var offsetText: String {
        shownNumber(lyricsOffsetSeconds == 0 ? "%.2f" : "%+.2f", lyricsOffsetSeconds).replacingOccurrences(of: "-", with: "−")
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
                    Text("lyrics.offset \(offsetText)")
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
                            autoResumeFollowTask?.cancel()
                            userIsScrollingManually = false
                            onSeek(max(0, line.timestampSeconds - lyricsOffsetSeconds))
                        } label: {
                            lyricLineText(line: line, displayText: displayText, isActive: isActive, isRegular: isRegular)
                                .lineSpacing(4)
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
                        .contextMenu {
                            if !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button("Share Lyric Card", systemImage: "square.and.arrow.up") {
                                    shareCard(around: idx)
                                }
                                Button("Copy Line", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = line.text
                                }
                            }
                        }
                        .id(idx)
                        .accessibilityLabel(line.text.isEmpty ? String(localized: "Instrumental break") : line.text)
                        .accessibilityValue(isActive ? String(localized: "Current line") : formatTimestampForVoiceOver(line.timestampSeconds))
                        .accessibilityHint("Double tap to jump to this lyric")
                        .accessibilityAddTraits(isActive ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24).padding(.bottom, 84)
            }
            .lyricsEdgeFade()
            .simultaneousGesture(
                DragGesture(minimumDistance: 6).updating($isTouchDraggingLyrics) { _, state, _ in
                    state = true
                }
            )
            .onChange(of: isTouchDraggingLyrics) { _, dragging in readerScrolls(dragging) }
            .modifier(NoticesPointerScroll(changed: readerScrolls))
            .overlay(alignment: .bottom) {
                if userIsScrollingManually {
                    Button {
                        autoResumeFollowTask?.cancel()
                        autoResumeFollowTask = nil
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
                guard !userIsScrollingManually, !isTouchDraggingLyrics else { return }
                let target = newIdx ?? 0
                if reduceMotion || oldIdx == newIdx {
                    proxy.scrollTo(target, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .onChange(of: userIsScrollingManually) { _, manual in
                guard !manual, !isTouchDraggingLyrics else { return }
                let target = active ?? 0
                if reduceMotion {
                    proxy.scrollTo(target, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .onChange(of: trackID) { _, _ in
                proxy.scrollTo(active ?? 0, anchor: .top)
            }
        }
    }

    /// The lines stay where the reader moved them, and follow the song again a moment after the last movement.
    private func readerScrolls(_ scrolling: Bool) {
        guard !syncedLines.isEmpty else { return }
        if scrolling {
            autoResumeFollowTask?.cancel()
            autoResumeFollowTask = nil
            if !userIsScrollingManually { userIsScrollingManually = true }
        } else if userIsScrollingManually {
            autoResumeFollowTask?.cancel()
            autoResumeFollowTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
                guard !isTouchDraggingLyrics else { return }
                userIsScrollingManually = false
                autoResumeFollowTask = nil
            }
        }
    }

    private func unsyncedLyricsScrollView(_ text: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear
                        .frame(height: 0)
                        .id("unsynced-lyrics-top")
                    if let source = lyrics.source, !source.isEmpty {
                        Text(source == "embedded" ? String(localized: "Embedded lyrics") : source)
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
                .padding(.vertical, 32)
            }
            .lyricsEdgeFade()
            .onChange(of: trackID) { _, _ in
                proxy.scrollTo("unsynced-lyrics-top", anchor: .top)
            }
        }
    }

    private var emptyLyricsView: some View {
        ContentUnavailableView {
            Label("No Lyrics", systemImage: "quote.bubble")
        } description: {
            Text("Embedded lyrics and .lrc files stored next to this song appear here.")
        }
    }

    private func lyricLineText(line: SyncedLyricLine, displayText: String, isActive: Bool, isRegular: Bool) -> Text {
        let baseFont: Font = isRegular ? .title2.weight(.medium) : .title3.weight(.medium)
        guard isActive, !line.words.isEmpty else {
            return Text(displayText)
                .font(baseFont)
                .foregroundStyle(isActive || contrast == .increased ? Color.primary : Color.secondary)
        }
        let now = currentTime + lyricsOffsetSeconds + 0.04
        return line.words.reduce(Text("")) { acc, word in
            let sung = word.timestampSeconds <= now
            return acc + Text(word.text)
                .font(isRegular ? (sung ? .title2.weight(.semibold) : .title2.weight(.regular)) : (sung ? .title3.weight(.semibold) : .title3.weight(.regular)))
                .foregroundStyle(sung || contrast == .increased ? Color.primary : Color.secondary)
        }
    }

    /// The player shows the card itself: turning the iPhone replaces this view, and its sheet would close with it.
    private func shareCard(around index: Int) {
        let card = renderLyricCard(lines: buildLyricExcerpt(around: index))
        if let card, let onShareCard { onShareCard(card) } else { lyricCardImageToShare = card }
    }

    private func buildLyricExcerpt(around index: Int) -> [String] {
        let end = min(syncedLines.count - 1, index + 2)
        return (index...end)
            .map { syncedLines[$0].text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    @MainActor
    private func renderLyricCard(lines excerpt: [String]) -> UIImage? {
        // Long lines wrap several times; a smaller size keeps all of them on the square card.
        let length = excerpt.reduce(0) { $0 + $1.count }
        let size: CGFloat = length > 240 ? 20 : (length > 130 ? 24 : 30)
        let card = VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            ForEach(Array(excerpt.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: size, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = trackTitle, !title.isEmpty {
                        Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    }
                    if let artist = trackArtist, !artist.isEmpty {
                        Text(artist).font(.system(size: 15)).foregroundStyle(.white.opacity(0.72))
                    }
                }
                Spacer()
                Text("SONOKEEP")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(36)
        .frame(width: 540, height: 540, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.13, blue: 0.18), Color(red: 0.06, green: 0.07, blue: 0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2.0
        return renderer.uiImage
    }

    private func formatTimestampForVoiceOver(_ seconds: Double) -> String {
        let total = max(0, Int(clamped: seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        let minLabel = mins == 1 ? String(localized: "1 minute") : String(localized: "\(mins) minutes")
        let secLabel = secs == 1 ? String(localized: "1 second") : String(localized: "\(secs) seconds")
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

struct LyricShareCardSheet: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(radius: 12)
                    .padding()

                ShareLink(
                    item: Image(uiImage: image),
                    preview: SharePreview("SonoKeep Lyric Card", image: Image(uiImage: image))
                ) {
                    Label("Share Lyric Card", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .mobileProminentButtonTint()
                .padding(.horizontal)
            }
            .navigationTitle("Lyric Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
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
    @State private var confirmDiscard = false
    @State private var saving = false
    @State private var returning = false
    @State private var isDestinationWritable = true

    private var sameTrack: Bool { controller.currentTrack?.id == source.id }
    /// In a linked folder a file can only be seen while access to the folder is open.
    private var lyricsFileExists: Bool {
        let path = source.track.filePath
        let lease = controller.engine.securityScopedAccessResolver?(path)
        defer { lease?() }
        let url = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("lrc")
        return FileManager.default.fileExists(atPath: url.path)
    }
    private var complete: Bool { stamps.count == source.lines.count && !stamps.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(source.track.displayTitle).font(.headline)
                    if !isDestinationWritable {
                        Label(
                            "This song's folder is read-only, so SonoKeep can't save a lyrics file next to it.",
                            systemImage: "lock.slash"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    Text("\(stamps.count) of \(source.lines.count) lines timed")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    ProgressView(value: Double(stamps.count), total: Double(max(1, source.lines.count)))
                    if sameTrack {
                        playback
                    } else {
                        Text("Playback changed. Return to this song to continue timing.")
                        Button("Back to This Song", systemImage: "arrow.uturn.backward", action: returnToSong)
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(returning || saving)
                    }
                    if complete {
                        Label("All lines timed", systemImage: "checkmark.circle")
                            .font(.title2.bold())
                    } else if source.lines.indices.contains(stamps.count) {
                        Text(source.lines[stamps.count].isEmpty ? String(localized: "Instrumental break") : source.lines[stamps.count])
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
                    .disabled(!isDestinationWritable || !sameTrack || complete || saving)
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
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if stamps.isEmpty { dismiss() } else { confirmDiscard = true }
                    }
                    .disabled(saving)
                    .confirmationDialog("Discard the lines you timed?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save .lrc") {
                        if lyricsFileExists { confirmOverwrite = true } else { save() }
                    }
                    .disabled(!isDestinationWritable || !complete || saving)
                    .confirmationDialog("Replace the existing .lrc file?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
                        Button("Replace Lyrics", role: .destructive) { save() }
                    }
                }
            }
        }
        .task(id: source.id) {
            isDestinationWritable = controller.canWriteSyncedLRC(for: source.track)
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

    /// Nothing else on this page leads back, and closing it would throw the timed lines away.
    private func returnToSong() {
        guard !returning else { return }
        returning = true
        errorMessage = nil
        // A little before the last timed line, so that the next one is not missed.
        let seconds = stamps.last.map { Double($0) / 100 - 3 } ?? 0
        Task {
            defer { returning = false }
            await controller.returnToSong(source.track, at: seconds)
            if !controller.isPlaying, let problem = controller.lastPlaybackError { errorMessage = problem }
        }
    }

    private func stamp() {
        guard sameTrack, source.lines.indices.contains(stamps.count) else { return }
        let tick = Int(clamped: (max(0, controller.currentTime) * 100).rounded())
        guard tick > (stamps.last ?? -1) else {
            errorMessage = String(localized: "Play past the previous line or undo its timestamp.")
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
                controller.resetLyricsOffset(for: source.id)
                dismiss()
            } catch {
                errorMessage = error.plainText
            }
        }
    }

    private struct StampClock: View {
        @ObservedObject var clock: MobilePlaybackClock
        var body: some View {
            let ticks = Int(clamped: (max(0, clock.currentTime) * 100).rounded())
            Text(String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100))
                .font(.title3.monospacedDigit())
        }
    }
}

/// A trackpad or mouse wheel scrolls without touching the screen, so a drag gesture never hears of it.
struct NoticesPointerScroll: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                switch phase {
                case .interacting, .decelerating: changed(true)
                case .idle: changed(false)
                default: break // the page follows the song by itself, or a finger only rests on it
                }
            }
        } else {
            content
        }
    }
}

extension View {
    /// Lines leave the page softly instead of being cut at the edge.
    func lyricsEdgeFade(_ length: CGFloat = 32) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: length)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: length)
            }
        }
    }
}
