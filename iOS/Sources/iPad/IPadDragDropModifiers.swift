import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Transferable Track Payload

public extension UTType {
    /// Exported JSON-conforming type for dragging songs across views and windows in SonoKeep on iPadOS.
    static let sonoKeepDraggableTrack: UTType =
        UTType(exportedAs: "audio.sonokeep.draggable-track", conformingTo: .json)
}

/// Lightweight `Transferable` track reference dragged from Songs, Albums, or Search onto playlists.
public struct MobileDraggableTrack: Codable, Hashable, Sendable, Transferable {
    public let trackID: UUID
    public let title: String
    public let artist: String
    // Optional for compatibility with single-song drags from older windows.
    public let additionalTrackIDs: [UUID]?
    /// Set when the drag started in the queue. Dropped there again, the songs would only be added a second time.
    let isFromQueue: Bool?

    public init(trackID: UUID, title: String = "", artist: String = "") {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.additionalTrackIDs = nil
        self.isFromQueue = nil
    }

    public init(track: Track) {
        self.init(track: track, additionalTrackIDs: [])
    }

    init(track: Track, additionalTrackIDs: [UUID], fromQueue: Bool = false) {
        self.isFromQueue = fromQueue ? true : nil
        self.additionalTrackIDs = additionalTrackIDs.isEmpty ? nil : additionalTrackIDs
        self.trackID = track.id
        self.title = MobileDesignTokens.trackDisplayTitle(for: track)
        self.artist = MobileDesignTokens.artistDisplayName(for: track)
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .sonoKeepDraggableTrack)
    }
}

// MARK: - Dropped Audio URL Helpers

public enum MobileAudioDropHelper {
    fileprivate static let dropStagingRootName = "SonoKeepDroppedAudio"

    /// Filters dropped URLs down to unique local file or folder URLs so web links never trigger audio import.
    public static func filterDroppedFileURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for url in urls where url.isFileURL {
            let standardized = url.standardizedFileURL
            if seen.insert(standardized).inserted {
                result.append(url)
            }
        }
        return result
    }

    /// Removes temporary drop-staging folders created by `MobileAudioFileDropModifier` once import completes.
    public static func cleanupStagedDropURLs(_ urls: [URL]) {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory
            .appendingPathComponent(dropStagingRootName, isDirectory: true)
            .standardizedFileURL.path
        var directoriesToRemove = Set<URL>()
        for url in urls where url.isFileURL {
            let parent = url.standardizedFileURL.deletingLastPathComponent()
            if parent.path.hasPrefix(stagingRoot + "/") {
                directoriesToRemove.insert(parent)
            }
        }
        for dir in directoriesToRemove {
            try? fm.removeItem(at: dir)
        }
    }

    /// The songs a drop on the queue adds. Those dragged out of the queue itself are left out.
    static func trackIDsForQueue(from tracks: [MobileDraggableTrack]) -> [UUID] {
        uniqueTrackIDs(from: tracks.filter { $0.isFromQueue != true })
    }

    /// Deduplicates dropped track IDs while keeping drag order intact.
    public static func uniqueTrackIDs(from tracks: [MobileDraggableTrack]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for item in tracks {
            for id in [item.trackID] + (item.additionalTrackIDs ?? []) where seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }
}

/// Transferable audio/folder item that stages ephemeral drag-and-drop files synchronously inside
/// SwiftUI's `FileRepresentation` import closure before iOS deletes the temporary drop URL.
private struct MobileDroppedAudioItem: Transferable, Sendable {
    let url: URL

    private static func stageReceivedFile(_ sourceURL: URL) throws -> URL {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent(
            MobileAudioDropHelper.dropStagingRootName,
            isDirectory: true
        )
        let batchDir = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let safeName = sourceURL.lastPathComponent.isEmpty ? "dropped-audio" : sourceURL.lastPathComponent
        let destination = batchDir.appendingPathComponent(safeName)
        let didScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if didScope { sourceURL.stopAccessingSecurityScopedResource() } }
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: sourceURL, to: destination)
        return destination
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .audio) { received in
            MobileDroppedAudioItem(url: try Self.stageReceivedFile(received.file))
        }
        FileRepresentation(importedContentType: .folder) { received in
            MobileDroppedAudioItem(url: try Self.stageReceivedFile(received.file))
        }
        ProxyRepresentation { (url: URL) in
            guard url.isFileURL else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            return MobileDroppedAudioItem(url: url)
        }
    }
}

// MARK: - Audio File / Folder Drop Destination (Files App -> Library)

public struct MobileAudioFileDropModifier: ViewModifier {
    public let externalTargeted: Binding<Bool>?
    public let onDropAudioURLs: ([URL]) -> Void

    @State private var isTargetedInternal = false
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        isTargeted: Binding<Bool>? = nil,
        onDropAudioURLs: @escaping ([URL]) -> Void
    ) {
        self.externalTargeted = isTargeted
        self.onDropAudioURLs = onDropAudioURLs
    }

    private var isTargeted: Bool {
        externalTargeted?.wrappedValue ?? isTargetedInternal
    }

    public func body(content: Content) -> some View {
        content
            .dropDestination(for: MobileDroppedAudioItem.self) { items, _ in
                let fileURLs = MobileAudioDropHelper.filterDroppedFileURLs(items.map(\.url))
                guard !fileURLs.isEmpty else { return false }
                MobileHaptics.dropAccepted(reduceMotion: reduceMotion)
                onDropAudioURLs(fileURLs)
                return true
            } isTargeted: { targeted in
                let apply = {
                    isTargetedInternal = targeted
                    externalTargeted?.wrappedValue = targeted
                }
                if let animation = MobileDesignTokens.subtleAnimation(reduceMotion: reduceMotion) {
                    withAnimation(animation) { apply() }
                } else {
                    apply()
                }
            }
            .overlay(alignment: .center) {
                if isTargeted {
                    RoundedRectangle(cornerRadius: MobileDesignTokens.cardRadius, style: .continuous)
                        .strokeBorder(
                            palette.accentColor,
                            style: StrokeStyle(lineWidth: contrast == .increased ? 2.5 : 2.0, dash: [8, 6])
                        )
                        .padding(MobileDesignTokens.space8)
                        .overlay(alignment: .top) {
                            Label("Drop audio files or folders to import", systemImage: "square.and.arrow.down")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryInk)
                                .padding(.horizontal, MobileDesignTokens.space16)
                                .padding(.vertical, MobileDesignTokens.space8)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                                )
                                .padding(.top, MobileDesignTokens.space16)
                        }
                        .allowsHitTesting(false)
                        .accessibilityLabel("Drop audio files or folders to import into SonoKeep")
                }
            }
    }
}

// MARK: - Playlist Track Drop Destination (Track -> Playlist Row)

public struct MobilePlaylistTrackDropModifier: ViewModifier {
    public let playlistID: UUID
    public let playlistName: String
    public let onDropTracksToPlaylist: ([UUID], UUID) -> Void

    @State private var isTargeted = false
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        playlistID: UUID,
        playlistName: String,
        onDropTracksToPlaylist: @escaping ([UUID], UUID) -> Void
    ) {
        self.playlistID = playlistID
        self.playlistName = playlistName
        self.onDropTracksToPlaylist = onDropTracksToPlaylist
    }

    public func body(content: Content) -> some View {
        content
            .dropDestination(for: MobileDraggableTrack.self) { items, _ in
                let ids = MobileAudioDropHelper.uniqueTrackIDs(from: items)
                guard !ids.isEmpty else { return false }
                MobileHaptics.dropAccepted(reduceMotion: reduceMotion)
                onDropTracksToPlaylist(ids, playlistID)
                return true
            } isTargeted: { targeted in
                if let animation = MobileDesignTokens.subtleAnimation(reduceMotion: reduceMotion) {
                    withAnimation(animation) { isTargeted = targeted }
                } else {
                    isTargeted = targeted
                }
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: MobileDesignTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.accentColor, lineWidth: contrast == .increased ? 2.5 : 1.5)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Add dragged songs to \(playlistName)")
                }
            }
    }
}

// MARK: - Draggable Track Modifier & Preview

public struct MobileDraggableTrackPreview: View {
    public let item: MobileDraggableTrack

    private let artworkTrack: Track?

    public init(item: MobileDraggableTrack, artworkTrack: Track? = nil) {
        self.item = item
        self.artworkTrack = artworkTrack
    }

    public var body: some View {
        HStack(spacing: MobileDesignTokens.space12) {
            MobileArtworkImage(
                artworkHash: artworkTrack?.artworkHash,
                trackFilePath: artworkTrack?.artworkFallbackFilePath,
                size: 44, cornerRadius: MobileDesignTokens.artworkCompactRadius, showsBorder: true
            )
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.isEmpty ? String(localized: "Track") : item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !item.artist.isEmpty {
                    Text(item.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, MobileDesignTokens.space12)
        .padding(.vertical, MobileDesignTokens.space8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MobileDesignTokens.controlRadius, style: .continuous))
    }
}

public struct MobileStackedTracksDragPreview: View {
    public let tracks: [Track]
    private let firstTrack: Track?
    private let totalCount: Int
    @Environment(\.mobileThemePalette) private var palette

    public init(tracks: [Track]) {
        self.tracks = tracks
        self.firstTrack = tracks.first
        self.totalCount = tracks.count
    }

    init(firstTrack: Track, count: Int) {
        self.tracks = []
        self.firstTrack = firstTrack
        self.totalCount = count
    }

    public var body: some View {
        if let first = firstTrack {
            MobileDraggableTrackPreview(item: MobileDraggableTrack(track: first), artworkTrack: first)
                .frame(maxWidth: 260)
                .background {
                    if totalCount > 1 {
                        RoundedRectangle(cornerRadius: MobileDesignTokens.controlRadius)
                            .fill(.regularMaterial).rotationEffect(.degrees(-4))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if totalCount > 1 {
                        Text("+\(totalCount - 1)")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(palette.onFill).padding(6)
                            .background(palette.accentButtonFill, in: Capsule())
                            .offset(x: 10, y: -10)
                    }
                }
                .padding(12)
        }
    }
}

private struct QueueTrackDropModifier: ViewModifier {
    let onDrop: ([UUID]) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: MobileDraggableTrack.self) { items, _ in
                let ids = MobileAudioDropHelper.trackIDsForQueue(from: items)
                guard !ids.isEmpty, onDrop(ids) else { return false }
                MobileHaptics.dropAccepted(reduceMotion: reduceMotion)
                return true
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.tint, lineWidth: 2)
                        .overlay {
                            Label("Add to Queue", systemImage: "text.append")
                                .padding().background(.regularMaterial, in: Capsule())
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - Pointer Hover Support (Trackpad & Mouse on iPadOS)

public enum MobilePointerHoverStyle: Sendable {
    case automatic
    case highlight
    case lift
}

public struct MobilePointerHoverModifier: ViewModifier {
    public let style: MobilePointerHoverStyle

    public init(style: MobilePointerHoverStyle = .highlight) {
        self.style = style
    }

    public func body(content: Content) -> some View {
        switch style {
        case .automatic:
            content.hoverEffect(.automatic)
        case .highlight:
            content.hoverEffect(.highlight)
        case .lift:
            content.hoverEffect(.lift)
        }
    }
}

// MARK: - Track Context Menu (Right-Click / Long-Press)

public struct MobileTrackContextMenuActions {
    public var onPlayNow: (() -> Void)?
    public var onPlayNext: (() -> Void)?
    public var onAddToQueue: (() -> Void)?
    public var onToggleLove: (() -> Void)?
    public var onAddToPlaylist: ((UUID) -> Void)?
    public var onEditTags: (() -> Void)?
    public var onOpenNowPlayingWindow: (() -> Void)?

    public init(
        onPlayNow: (() -> Void)? = nil,
        onPlayNext: (() -> Void)? = nil,
        onAddToQueue: (() -> Void)? = nil,
        onToggleLove: (() -> Void)? = nil,
        onAddToPlaylist: ((UUID) -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onOpenNowPlayingWindow: (() -> Void)? = nil
    ) {
        self.onPlayNow = onPlayNow
        self.onPlayNext = onPlayNext
        self.onAddToQueue = onAddToQueue
        self.onToggleLove = onToggleLove
        self.onAddToPlaylist = onAddToPlaylist
        self.onEditTags = onEditTags
        self.onOpenNowPlayingWindow = onOpenNowPlayingWindow
    }
}

public struct MobileTrackContextMenuModifier: ViewModifier {
    public let track: Track
    public let playlists: [ManualPlaylist]
    public let actions: MobileTrackContextMenuActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        track: Track,
        playlists: [ManualPlaylist],
        actions: MobileTrackContextMenuActions
    ) {
        self.track = track
        self.playlists = playlists
        self.actions = actions
    }

    public func body(content: Content) -> some View {
        content.contextMenu {
            if let onPlayNow = actions.onPlayNow {
                Button {
                    onPlayNow()
                } label: {
                    Label("Play", systemImage: "play")
                }
            }

            if let onPlayNext = actions.onPlayNext {
                Button {
                    MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                    onPlayNext()
                } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
            }

            if let onAddToQueue = actions.onAddToQueue {
                Button {
                    MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                    onAddToQueue()
                } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }
            }

            if let onToggleLove = actions.onToggleLove {
                Divider()
                Button {
                    MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                    onToggleLove()
                } label: {
                    Label(
                        track.isLoved ? "Remove Love" : "Love",
                        systemImage: track.isLoved ? "heart.slash" : "heart"
                    )
                }
            }

            if let onAddToPlaylist = actions.onAddToPlaylist, !playlists.isEmpty {
                Menu {
                    ForEach(playlists) { playlist in
                        Button {
                            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                            onAddToPlaylist(playlist.id)
                        } label: {
                            Label(playlist.name, systemImage: "music.note.list")
                        }
                    }
                } label: {
                    Label("Add to Playlist", systemImage: "plus.square.on.square")
                }
            }

            if let onEditTags = actions.onEditTags {
                Divider()
                Button {
                    onEditTags()
                } label: {
                    Label("Edit Info", systemImage: "tag")
                }
            }

            if let onOpenNowPlayingWindow = actions.onOpenNowPlayingWindow {
                Button {
                    onOpenNowPlayingWindow()
                } label: {
                    Label("Open Now Playing Window", systemImage: "macwindow.badge.plus")
                }
            }
        }
    }
}

// MARK: - View Convenience Extensions

public extension View {
    /// Accepts dragged audio files or folders from the iPadOS Files app.
    func mobileAudioFileDropTarget(
        isTargeted: Binding<Bool>? = nil,
        onDropAudioURLs: @escaping ([URL]) -> Void
    ) -> some View {
        modifier(MobileAudioFileDropModifier(isTargeted: isTargeted, onDropAudioURLs: onDropAudioURLs))
    }

    /// Accepts dragged `MobileDraggableTrack` items onto a playlist row in the sidebar or Playlists view.
    func mobilePlaylistTrackDropTarget(
        playlistID: UUID,
        playlistName: String,
        onDropTracksToPlaylist: @escaping ([UUID], UUID) -> Void
    ) -> some View {
        modifier(
            MobilePlaylistTrackDropModifier(
                playlistID: playlistID,
                playlistName: playlistName,
                onDropTracksToPlaylist: onDropTracksToPlaylist
            )
        )
    }

    /// Marks a row or card as draggable to any playlist target.
    func mobileDraggableTrack(_ track: Track, fromQueue: Bool = false) -> some View {
        let payload = MobileDraggableTrack(track: track, additionalTrackIDs: [], fromQueue: fromQueue)
        return draggable(payload) {
            MobileDraggableTrackPreview(item: payload, artworkTrack: track)
        }
    }

    /// The payload contains only IDs and display metadata. Artwork stays local to the preview.
    @ViewBuilder
    func mobileDraggableTracks(_ tracks: [Track], fromQueue: Bool = false) -> some View {
        if let first = tracks.first {
            // Written in the call, the payload is only made when a drag begins. The queue can hold 50,000 songs.
            draggable(
                MobileDraggableTrack(track: first, additionalTrackIDs: tracks.dropFirst().map(\.id), fromQueue: fromQueue)
            ) { MobileStackedTracksDragPreview(tracks: tracks) }
        } else {
            self
        }
    }

    /// Defers building `additionalTrackIDs()` until a drag begins and avoids retaining a 50,000-song
    /// `[Track]` queue array inside SwiftUI's `draggable` autoclosure or preview view.
    @ViewBuilder
    internal func mobileDraggableTracks(
        firstTrack: Track?,
        count: Int,
        fromQueue: Bool = false,
        additionalTrackIDs: @escaping () -> [UUID]
    ) -> some View {
        if let first = firstTrack, count > 0 {
            draggable(
                MobileDraggableTrack(
                    track: first,
                    additionalTrackIDs: additionalTrackIDs(),
                    fromQueue: fromQueue
                )
            ) { MobileStackedTracksDragPreview(firstTrack: first, count: count) }
        } else {
            self
        }
    }

    func mobileQueueTrackDropTarget(onDrop: @escaping ([UUID]) -> Bool) -> some View {
        modifier(QueueTrackDropModifier(onDrop: onDrop))
    }

    /// Marks a row or card as draggable using explicit track metadata.
    func mobileDraggableTrack(id: UUID, title: String, artist: String) -> some View {
        let payload = MobileDraggableTrack(trackID: id, title: title, artist: artist)
        return draggable(payload) {
            MobileDraggableTrackPreview(item: payload)
        }
    }

    /// Applies native iPadOS pointer hover feedback for trackpad and mouse users.
    func mobilePointerHover(_ style: MobilePointerHoverStyle = .highlight) -> some View {
        modifier(MobilePointerHoverModifier(style: style))
    }

    /// Attaches SonoKeep's standard track context menu for pointer right-click and touch long-press.
    func mobileTrackContextMenu(
        track: Track,
        playlists: [ManualPlaylist] = [],
        actions: MobileTrackContextMenuActions
    ) -> some View {
        modifier(MobileTrackContextMenuModifier(track: track, playlists: playlists, actions: actions))
    }
}
