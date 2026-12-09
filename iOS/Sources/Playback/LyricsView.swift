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
    @State private var resumeAutoScrollTask: Task<Void, Never>?

    public init(
        lyrics: LyricsData,
        syncedLines: [SyncedLyricLine],
        currentTime: Double,
        onSeek: @escaping (Double) -> Void
    ) {
        self.lyrics = lyrics
        self.syncedLines = syncedLines
        self.currentTime = currentTime
        self.onSeek = onSeek
    }

    /// Computes the active synced line index for `time` (latest line whose timestamp <= time + 0.05s).
    public static func activeLineIndex(in lines: [SyncedLyricLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        let threshold = time + 0.05
        var active: Int?
        for (idx, line) in lines.enumerated() {
            if line.timestampSeconds <= threshold {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    private var activeIndex: Int? {
        Self.activeLineIndex(in: syncedLines, at: currentTime)
    }

    public var body: some View {
        Group {
            if !syncedLines.isEmpty {
                syncedLyricsScrollView
            } else if let plain = lyrics.plainText?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !plain.isEmpty {
                unsyncedLyricsScrollView(plain)
            } else {
                emptyLyricsView
            }
        }
        .onDisappear {
            resumeAutoScrollTask?.cancel()
            resumeAutoScrollTask = nil
        }
    }

    private var syncedLyricsScrollView: some View {
        let isRegular = horizontalSizeClass == .regular
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isRegular ? 18 : 14) {
                    ForEach(Array(syncedLines.enumerated()), id: \.offset) { idx, line in
                        let isActive = (idx == activeIndex)
                        let isPast = (activeIndex != nil && idx < activeIndex!)
                        let displayText = line.text.isEmpty ? "..." : line.text

                        Button {
                            userIsScrollingManually = false
                            onSeek(line.timestampSeconds)
                        } label: {
                            Text(displayText)
                                .font(
                                    isRegular
                                        ? (isActive ? .title2.weight(.semibold) : .title3)
                                        : (isActive ? .title3.weight(.semibold) : .body)
                                )
                                .foregroundStyle(
                                    isActive ? Color.primary : (isPast ? Color.secondary.opacity(0.65) : Color.secondary)
                                )
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                        .accessibilityLabel(displayText)
                        .accessibilityValue(isActive ? "Current line" : formatTimestampForVoiceOver(line.timestampSeconds))
                        .accessibilityHint("Double tap to jump to this lyric")
                        .accessibilityAddTraits(isActive ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
            }
            .simultaneousGesture(
                DragGesture().onChanged { _ in
                    userIsScrollingManually = true
                    resumeAutoScrollTask?.cancel()
                    resumeAutoScrollTask = Task {
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            userIsScrollingManually = false
                        }
                    }
                }
            )
            .onChange(of: activeIndex) { _, newIdx in
                guard let newIdx, !userIsScrollingManually else { return }
                if reduceMotion {
                    proxy.scrollTo(newIdx, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(newIdx, anchor: .center)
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
            Text("Embedded lyrics and .lrc files stored next to this track appear here.")
        }
    }

    private func formatTimestampForVoiceOver(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return "\(mins) minutes \(secs) seconds"
    }
}
