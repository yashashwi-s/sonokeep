import SwiftUI
import SonoKeepCore

/// Unified trailing right side panel hosting Queue, Lyrics, and Artwork & Inspector
/// beside any workspace view (Albums, All Tracks, Playlists, Now Playing, etc.).
public struct RightSidePanelView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    private static let visibleModes: [RightPanelMode] = [.queue, .lyrics, .artworkInspector]

    public init() {}

    private var modeBinding: Binding<RightPanelMode> {
        Binding(
            get: {
                appState.rightPanel == .none ? appState.lastNonNoneRightPanel : appState.rightPanel
            },
            set: { newMode in
                appState.setRightPanel(newMode)
            }
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Compact native panel switcher header
            HStack(spacing: SKTokens.space8) {
                Picker("Right Panel", selection: modeBinding) {
                    ForEach(Self.visibleModes) { mode in
                        Text(mode.shortDisplayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                Button {
                    appState.setRightPanel(.none)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide Right Panel (⌥⌘I)")
                .accessibilityLabel("Hide Right Panel")
            }
            .padding(.horizontal, SKTokens.space12)
            .padding(.vertical, SKTokens.space8)
            .background(palette.surface)

            Divider()

            switch appState.rightPanel {
            case .queue:
                RightPanelQueueView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .lyrics:
                RightPanelLyricsView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .artworkInspector:
                InspectorDrawerView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none:
                EmptyView()
            }
        }
        .background(palette.background)
    }
}

// MARK: - Queue Mode

private struct RightPanelQueueView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.skRowDensity) private var rowDensity

    private var upcomingItems: [AppState.QueuedTrackItem] {
        appState.upcomingQueueItems(limit: 200)
    }

    private var totalRemainingDuration: Double {
        upcomingItems.reduce(0) { $0 + $1.track.effectiveDurationSeconds }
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
                        Text("\(current.format.displayName) · \(current.bitDepth > 0 ? "\(current.bitDepth)/" : "")\(String(format: "%.1f kHz", Double(current.sampleRate) / 1000.0))")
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
                        Text("\(upcomingItems.count) track\(upcomingItems.count == 1 ? "" : "s") · \(SonoKeepFormatters.duration(totalRemainingDuration))")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .monospacedDigit()
                    }
                }
                Spacer()
                if !upcomingItems.isEmpty {
                    Button("Clear") {
                        clearUpcomingTracks()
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
                    ForEach(upcomingItems) { entry in
                        Button {
                            Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                        } label: {
                            HStack(spacing: SKTokens.space8) {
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
                            }
                            .padding(.vertical, CGFloat(rowDensity.queueRowVerticalPadding))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Play Now") {
                                Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                            }
                            Button("Remove from Queue", role: .destructive) {
                                appState.removeQueueItem(at: entry.queueIndex)
                            }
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

    private func clearUpcomingTracks() {
        let upcomingIndices = upcomingItems.map(\.queueIndex).sorted(by: >)
        for idx in upcomingIndices {
            appState.removeQueueItem(at: idx)
        }
    }
}

// MARK: - Lyrics Mode

private struct RightPanelLyricsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var followSelection: Bool = false

    private var targetTrack: Track? {
        if followSelection {
            return appState.selectedTracks.first ?? appState.currentTrack
        }
        return appState.currentTrack ?? appState.selectedTracks.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SKTokens.space8) {
                if let track = targetTrack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.displayTitle)
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text(track.artistDisplay)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                } else {
                    Text("Lyrics")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer(minLength: 4)
                Toggle("Follow Selection", isOn: $followSelection)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(SKTokens.captionFont(textSize))
            }
            .padding(.horizontal, SKTokens.space12)
            .padding(.vertical, SKTokens.space8)
            .background(palette.surface)

            Divider()

            if let track = targetTrack {
                InspectorLyricsTab(track: track, followSelection: $followSelection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SonoKeepUnavailableView(
                    "No Track Playing",
                    systemImage: "quote.bubble",
                    description: Text("Play or select a track to view synced or plain lyrics.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
