import SwiftUI
import SonoKeepCore

/// Unified trailing right side panel hosting Queue, Lyrics, and Artwork & Inspector
/// beside any workspace view (Albums, All Tracks, Playlists, Now Playing, etc.).
public struct RightSidePanelView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    @GestureState private var drag: CGFloat = 0
    public init() {}

    public var body: some View {
        let w = appState.studioWorkspace
        GeometryReader { geo in
            let height = max(1, geo.size.height - 7)
            let fraction = min(0.75, max(0.25, w.rightPanelSplitFraction + drag / height))
            VStack(spacing: 0) {
                if let first = w.rightPanelSlots.first {
                    pane(first, index: 0)
                        .frame(height: w.rightPanelSlots.count == 2 ? height * fraction : geo.size.height)
                        .clipped()
                }
                if w.rightPanelSlots.count == 2 {
                    Capsule().fill(palette.secondaryInk).frame(width: 34, height: 3)
                        .frame(maxWidth: .infinity).frame(height: 7).background(palette.background)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace: .global)
                            .updating($drag) { value, d, _ in d = value.translation.height }
                            .onEnded { value in
                                appState.editWorkspace { $0.rightPanelSplitFraction = min(0.75, max(0.25, w.rightPanelSplitFraction + value.translation.height / height)) }
                            })
                        .onTapGesture(count: 2) { appState.editWorkspace { $0.rightPanelSplitFraction = 0.44 } }
                        .onHover { hovering in
                            if hovering {
                                NSCursor.resizeUpDown.push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                        .help("Drag to resize panes. Double-click to reset split.")
                        .accessibilityLabel("Pane split").accessibilityValue("\(Int(fraction * 100)) percent")
                        .accessibilityAdjustableAction { direction in
                            appState.editWorkspace { $0.rightPanelSplitFraction = min(0.75, max(0.25, fraction + (direction == .increment ? 0.05 : -0.05))) }
                        }
                    pane(w.rightPanelSlots[1], index: 1).frame(height: height * (1 - fraction)).clipped()
                }
            }
        }.background(palette.background)
    }

    private func pane(_ slot: StudioRightPanelSlot, index: Int) -> some View {
        VStack(spacing: 0) {
            StudioSlotControl(index: index, compact: true)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(palette.surface)
            Divider()
            Group {
                switch slot.content {
                case .upNext: RightPanelQueueView()
                case .inspector: InspectorDrawerView()
                case .artwork, .trackInfo, .liveLyrics:
                    if let track = slot.source == .playing ? appState.currentTrack : appState.selectedTracks.first {
                        if slot.content == .liveLyrics {
                            InspectorLyricsTab(track: track, followSelection: .constant(slot.source == .selection), liveOnly: true)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 6) {
                                    if slot.content == .artwork {
                                        CachedArtworkView(hash: track.artworkHash, fallbackPath: track.filePath, size: 216,
                                                          cornerRadius: palette.coverRadius).frame(maxWidth: .infinity)
                                    }
                                    HStack {
                                        if slot.content == .trackInfo {
                                            CachedArtworkView(hash: track.artworkHash, fallbackPath: track.filePath, size: 58, cornerRadius: palette.coverRadius)
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(track.displayTitle).font(.headline)
                                            Text(track.artistDisplay).foregroundStyle(palette.accentText)
                                            Text(track.album).foregroundStyle(palette.secondaryInk)
                                        }
                                    }
                                    if slot.content == .trackInfo {
                                        Divider()
                                        LabeledContent("File", value: track.formatBadge)
                                        if track.sampleRate > 0 { LabeledContent("Sample rate", value: "\(track.sampleRate) Hz") }
                                        if track.bitDepth > 0 { LabeledContent("Bit depth", value: "\(track.bitDepth) bit") }
                                        if !track.genres.isEmpty { LabeledContent("Genre", value: track.genreDisplay) }
                                        if !track.composers.isEmpty { LabeledContent("Composer", value: track.composerDisplay) }
                                        LabeledContent("Time", value: SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                                        if let year = track.year { LabeledContent("Year", value: String(year)) }
                                        if let dr = track.dynamicRangeDR { LabeledContent("Dynamic range", value: "DR\(dr)") }
                                    }
                                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }
                        }
                    } else {
                        Text(slot.source == .playing ? "Play a track" : "Select a track").foregroundStyle(palette.secondaryInk)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Queue Mode

private struct RightPanelQueueView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    @State private var selectedQueueIndex: Int?
    @State private var confirmClearUpcoming: Bool = false

    private var upcomingItems: [AppState.QueuedTrackItem] {
        appState.upcomingQueueItems(limit: 200)
    }

    private var trueUpcomingCount: Int {
        appState.strictUpcomingQueueCount
    }

    private var totalRemainingDuration: Double {
        upcomingItems.reduce(0) { $0 + $1.track.effectiveDurationSeconds }
    }

    private func currentTrackTechnicalLine(for track: Track) -> String {
        let rateText = SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)
        if track.format.isDSD {
            return rateText.isEmpty ? track.format.displayName : "\(track.format.displayName) · \(rateText)"
        }
        if track.bitDepth > 0 && !rateText.isEmpty {
            return "\(track.format.displayName) · \(track.bitDepth)/\(rateText)"
        }
        if !rateText.isEmpty {
            return "\(track.format.displayName) · \(rateText)"
        }
        return track.format.displayName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = appState.currentTrack {
                HStack(spacing: SKTokens.space12) {
                    CachedArtworkView(
                        hash: current.artworkHash,
                        fallbackPath: current.filePath,
                        size: 44,
                        cornerRadius: SKTokens.artworkRadius
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.displayTitle)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text(current.artistDisplay)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Text(currentTrackTechnicalLine(for: current))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, SKTokens.space12)
                .padding(.vertical, SKTokens.space12)
                .background(palette.surface)

                Divider()
            }

            HStack(spacing: SKTokens.space8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Up Next")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    if !upcomingItems.isEmpty {
                        let shownCount = trueUpcomingCount > 0 ? trueUpcomingCount : upcomingItems.count
                        let durationSuffix = trueUpcomingCount > upcomingItems.count
                            ? " · showing first \(upcomingItems.count)"
                            : " · \(SonoKeepFormatters.duration(totalRemainingDuration))"
                        Text("\(shownCount.formatted()) track\(shownCount == 1 ? "" : "s")\(durationSuffix)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .monospacedDigit()
                    }
                }
                Spacer()
                if trueUpcomingCount > 0 {
                    Button("Clear") {
                        if trueUpcomingCount > 1 {
                            confirmClearUpcoming = true
                        } else {
                            appState.clearUpcomingQueue()
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .help("Clear upcoming tracks")
                }
            }
            .padding(.horizontal, SKTokens.space12)
            .padding(.vertical, SKTokens.space8)

            Divider()

            if upcomingItems.isEmpty {
                SonoKeepUnavailableView(
                    "Queue Empty",
                    systemImage: "list.bullet",
                    description: Text(appState.currentTrack == nil ? "Play a track or album to build a queue." : "No upcoming tracks queued.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(upcomingItems.enumerated()), id: \.element.id) { rowIndex, entry in
                        let isSelected = (selectedQueueIndex == entry.queueIndex)
                        HStack(spacing: SKTokens.space8) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.tertiaryInk)
                                .accessibilityHidden(true)

                            CachedArtworkView(
                                hash: entry.track.artworkHash,
                                fallbackPath: entry.track.filePath,
                                size: 28,
                                cornerRadius: SKTokens.artworkRadius
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.track.displayTitle)
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text(entry.track.artistDisplay)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(SonoKeepFormatters.duration(entry.track.effectiveDurationSeconds))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .monospacedDigit()

                            Button {
                                appState.removeQueueItem(at: entry.queueIndex)
                                if selectedQueueIndex == entry.queueIndex {
                                    selectedQueueIndex = nil
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove from Queue")
                            .accessibilityLabel("Remove \(entry.track.displayTitle) from queue")
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, CGFloat(rowDensity.queueRowVerticalPadding))
                        .background(
                            isSelected ? palette.selectionBackground : Color.clear,
                            in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedQueueIndex = entry.queueIndex
                            if NSApp.currentEvent?.clickCount == 2 {
                                Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .contextMenu {
                            Button("Play Now") {
                                Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                            }
                            if rowIndex > 0 {
                                Button("Move Up") {
                                    moveUpcomingItems(from: IndexSet(integer: rowIndex), to: rowIndex - 1)
                                }
                            }
                            if rowIndex + 1 < upcomingItems.count {
                                Button("Move Down") {
                                    moveUpcomingItems(from: IndexSet(integer: rowIndex), to: rowIndex + 2)
                                }
                            }
                            Divider()
                            Button("Remove from Queue", role: .destructive) {
                                appState.removeQueueItem(at: entry.queueIndex)
                                if selectedQueueIndex == entry.queueIndex {
                                    selectedQueueIndex = nil
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(entry.track.displayTitle), \(entry.track.artistDisplay)")
                        .accessibilityValue(SonoKeepFormatters.duration(entry.track.effectiveDurationSeconds))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityAction(named: "Play Track") {
                            Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                        }
                        .accessibilityAction(named: "Remove from Queue") {
                            appState.removeQueueItem(at: entry.queueIndex)
                        }
                    }
                    .onMove { source, destination in
                        moveUpcomingItems(from: source, to: destination)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.background)
            }
        }
        .confirmationDialog(
            "Clear Upcoming Queue?",
            isPresented: $confirmClearUpcoming,
            titleVisibility: .visible
        ) {
            Button("Clear Upcoming Tracks", role: .destructive) {
                appState.clearUpcomingQueue()
                selectedQueueIndex = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes \(trueUpcomingCount.formatted()) upcoming \(trueUpcomingCount == 1 ? "track" : "tracks") after the currently playing track.")
        }
    }

    private func moveUpcomingItems(from source: IndexSet, to destination: Int) {
        let upcoming = upcomingItems
        guard !upcoming.isEmpty else { return }
        let baseQueueOffset = max(0, (appState.queueCurrentIndex ?? -1) + 1)
        var mappedSource = IndexSet()
        for idx in source where upcoming.indices.contains(idx) {
            mappedSource.insert(upcoming[idx].queueIndex)
        }
        guard !mappedSource.isEmpty else { return }
        let targetQueueIndex: Int
        if destination < upcoming.count {
            targetQueueIndex = upcoming[destination].queueIndex
        } else {
            targetQueueIndex = min(appState.queueTrackIDs.count, baseQueueOffset + upcoming.count)
        }
        appState.moveQueueItems(from: mappedSource, to: targetQueueIndex)
    }
}
