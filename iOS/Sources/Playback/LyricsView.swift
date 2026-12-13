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
            userIsScrollingManually = false
        }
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
                            onSeek(line.timestampSeconds)
                        } label: {
                            Text(displayText)
                                .font(
                                    isRegular
                                        ? (isActive ? .title2.weight(.semibold) : .title3)
                                        : (isActive ? .title3.weight(.semibold) : .body)
                                )
                                .foregroundStyle(
                                    isActive ? Color.primary : Color.secondary
                                )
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
                .padding(.vertical, 24)
            }
            .simultaneousGesture(
                DragGesture()
                    .onChanged { _ in
                        if !userIsScrollingManually {
                            userIsScrollingManually = true
                        }
                        if resumeAutoScrollTask != nil {
                            resumeAutoScrollTask?.cancel()
                            resumeAutoScrollTask = nil
                        }
                    }
                    .onEnded { _ in
                        resumeAutoScrollTask?.cancel()
                        resumeAutoScrollTask = Task {
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                userIsScrollingManually = false
                                if let current = activeIndex {
                                    if reduceMotion {
                                        proxy.scrollTo(current, anchor: .center)
                                    } else {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            proxy.scrollTo(current, anchor: .center)
                                        }
                                    }
                                }
                            }
                        }
                    }
            )
            .onChange(of: active, initial: true) { oldIdx, newIdx in
                guard let newIdx, !userIsScrollingManually else { return }
                if reduceMotion || oldIdx == newIdx {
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
