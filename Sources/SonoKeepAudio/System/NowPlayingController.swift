import Foundation
import MediaPlayer
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import SonoKeepCore

/// Integrates macOS Control Center, Lock Screen, Touch Bar, AirPods, and keyboard media keys
/// via `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
@MainActor
public final class NowPlayingController {
    public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    public var onTogglePlayPause: (() -> Void)?
    public var onStop: (() -> Void)?
    public var onNextTrack: (() -> Void)?
    public var onPreviousTrack: (() -> Void)?
    public var onSeek: ((Double) -> Void)?
    public var onLikeChanged: ((Bool) -> Void)?
    /// Receives rating on MusicBee's `0...100` scale (20 = 1 star ... 100 = 5 stars).
    public var onRatingChanged: ((Int) -> Void)?

    private var isActivated: Bool = false
    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var currentTrackID: UUID?
    private var cachedArtworkHash: String?
    private var cachedArtwork: MPMediaItemArtwork?

    public init() {}

    /// Registers handlers with `MPRemoteCommandCenter.shared()`.
    public func activate() {
        guard !isActivated else { return }
        isActivated = true

        let center = MPRemoteCommandCenter.shared()

        register(center.playCommand) { [weak self] _ in
            Task { @MainActor in self?.onPlay?() }
            return .success
        }

        register(center.pauseCommand) { [weak self] _ in
            Task { @MainActor in self?.onPause?() }
            return .success
        }

        register(center.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor in self?.onTogglePlayPause?() }
            return .success
        }

        register(center.stopCommand) { [weak self] _ in
            Task { @MainActor in self?.onStop?() }
            return .success
        }

        register(center.nextTrackCommand) { [weak self] _ in
            Task { @MainActor in self?.onNextTrack?() }
            return .success
        }

        register(center.previousTrackCommand) { [weak self] _ in
            Task { @MainActor in self?.onPreviousTrack?() }
            return .success
        }

        register(center.changePlaybackPositionCommand) { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = posEvent.positionTime
            Task { @MainActor in self?.onSeek?(target) }
            return .success
        }

        center.likeCommand.localizedTitle = "Love Track"
        center.likeCommand.localizedShortTitle = "Love"
        register(center.likeCommand) { [weak self] event in
            guard let feedback = event as? MPFeedbackCommandEvent else {
                return .commandFailed
            }
            let loved = !feedback.isNegative
            Task { @MainActor in
                MPRemoteCommandCenter.shared().likeCommand.isActive = loved
                self?.onLikeChanged?(loved)
            }
            return .success
        }

        center.ratingCommand.minimumRating = 0
        center.ratingCommand.maximumRating = 5
        register(center.ratingCommand) { [weak self] event in
            guard let ratingEvent = event as? MPRatingCommandEvent else {
                return .commandFailed
            }
            let scaled = max(0, min(100, Int((Double(ratingEvent.rating) * 20.0).rounded())))
            Task { @MainActor in self?.onRatingChanged?(scaled) }
            return .success
        }
    }

    /// Unregisters all remote command handlers and clears `MPNowPlayingInfoCenter`.
    public func deactivate() {
        guard isActivated else { return }
        isActivated = false

        for (command, token) in commandTokens {
            command.removeTarget(token)
            command.isEnabled = false
        }
        commandTokens.removeAll()
        clear()
    }

    /// Convenience helper wiring media keys to an `AudioPlaybackEngine` with optional overrides
    /// (e.g., so pressing media Play when stopped starts the current selection/queue).
    public func bind(
        to engine: AudioPlaybackEngine,
        onPlay: (() -> Void)? = nil,
        onTogglePlayPause: (() -> Void)? = nil,
        onNextTrack: @escaping () -> Void,
        onPreviousTrack: @escaping () -> Void,
        onLikeChanged: ((Bool) -> Void)? = nil,
        onRatingChanged: ((Int) -> Void)? = nil
    ) {
        self.onPlay = onPlay ?? { [weak engine] in engine?.resume() }
        self.onPause = { [weak engine] in engine?.pause() }
        self.onTogglePlayPause = onTogglePlayPause ?? { [weak engine] in engine?.togglePlayPause() }
        self.onStop = { [weak engine] in engine?.stop() }
        self.onNextTrack = onNextTrack
        self.onPreviousTrack = onPreviousTrack
        self.onSeek = { [weak engine] seconds in
            Task { @MainActor in
                try? await engine?.seek(to: seconds)
            }
        }
        self.onLikeChanged = onLikeChanged
        self.onRatingChanged = onRatingChanged
        activate()
    }

    /// Updates `MPNowPlayingInfoCenter.default()` metadata, artwork, elapsed time, and playback state.
    public func updateNowPlaying(
        track: Track?,
        status: PlaybackStatus,
        elapsedSeconds: Double,
        durationSeconds: Double,
        artworkData: Data? = nil
    ) {
        guard let track else {
            clear()
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.artistDisplay,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: max(0.0, durationSeconds > 0 ? durationSeconds : track.effectiveDurationSeconds),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0.0, elapsedSeconds),
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if !track.albumArtistDisplay.isEmpty {
            info[MPMediaItemPropertyAlbumArtist] = track.albumArtistDisplay
        }
        if let trackNum = track.trackNumber {
            info[MPMediaItemPropertyAlbumTrackNumber] = trackNum
        }
        if let trackTotal = track.trackTotal {
            info[MPMediaItemPropertyAlbumTrackCount] = trackTotal
        }
        if let discNum = track.discNumber {
            info[MPMediaItemPropertyDiscNumber] = discNum
        }
        if let discTotal = track.discTotal {
            info[MPMediaItemPropertyDiscCount] = discTotal
        }
        if !track.composerDisplay.isEmpty {
            info[MPMediaItemPropertyComposer] = track.composerDisplay
        }
        if !track.genreDisplay.isEmpty {
            info[MPMediaItemPropertyGenre] = track.genreDisplay
        }

        // Cache artwork object across updates for the same track/artworkHash
        let artKey = track.artworkHash ?? track.id.uuidString
        if let artworkData, !artworkData.isEmpty {
            if cachedArtworkHash != artKey || cachedArtwork == nil {
                cachedArtwork = Self.makeArtwork(from: artworkData)
                cachedArtworkHash = artKey
            }
        } else if currentTrackID != track.id {
            cachedArtwork = nil
            cachedArtworkHash = nil
        }

        if let artwork = cachedArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        currentTrackID = track.id

        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = mapPlaybackState(status)
        #endif

        if isActivated {
            MPRemoteCommandCenter.shared().likeCommand.isActive = track.isLoved
        }
    }

    /// Lightweight progress-only update preserving existing metadata and `MPMediaItemArtwork`.
    public func updatePlaybackProgress(elapsedSeconds: Double, status: PlaybackStatus) {
        let center = MPNowPlayingInfoCenter.default()
        guard var info = center.nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0.0, elapsedSeconds)
        info[MPNowPlayingInfoPropertyPlaybackRate] = status == .playing ? 1.0 : 0.0
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = mapPlaybackState(status)
        #endif
    }

    public func clear() {
        currentTrackID = nil
        cachedArtwork = nil
        cachedArtworkHash = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }

    // MARK: - Helpers

    private func register(
        _ command: MPRemoteCommand,
        handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    ) {
        command.isEnabled = true
        let token = command.addTarget(handler: handler)
        commandTokens.append((command, token))
    }

    #if os(macOS)
    private func mapPlaybackState(_ status: PlaybackStatus) -> MPNowPlayingPlaybackState {
        switch status {
        case .playing: return .playing
        case .paused: return .paused
        // `.loading` is a transient between-tracks state: report `.paused` (not `.stopped`) so
        // Control Center does not flicker and the app keeps media-key ownership across tracks.
        case .loading: return .paused
        case .stopped: return .stopped
        }
    }
    #endif

    private static func makeArtwork(from data: Data) -> MPMediaItemArtwork? {
        #if os(macOS)
        guard let image = NSImage(data: data) else { return nil }
        let size = image.size.width > 0 && image.size.height > 0 ? image.size : NSSize(width: 512, height: 512)
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
        #elseif canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size.width > 0 && image.size.height > 0 ? image.size : CGSize(width: 512, height: 512)
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
        #else
        return nil
        #endif
    }
}
