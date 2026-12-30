import Foundation
import MediaPlayer
#if os(macOS)
import AppKit
import ImageIO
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
    public var onSkipForward: ((Double) -> Void)?
    public var onSkipBackward: ((Double) -> Void)?
    public var onChangePlaybackRate: ((Float) -> Void)?
    public var onChangeShuffleMode: ((Bool) -> Void)?
    public var onChangeRepeatMode: ((RepeatMode) -> Void)?
    public var onBookmark: (() -> Void)?

    private var isActivated: Bool = false
    private var isShowingLiveStation: Bool = false
    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var currentTrackID: UUID?
    private var cachedArtworkHash: String?
    private(set) var cachedArtwork: MPMediaItemArtwork?
    private var skipIntervalsEnabled: Bool = false
    private var skipIntervalSeconds: Double = 15.0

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

        center.likeCommand.localizedTitle = String(localized: "Love Track")
        center.likeCommand.localizedShortTitle = String(localized: "Love")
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

        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        register(center.changePlaybackRateCommand, enabled: onChangePlaybackRate != nil) { [weak self] event in
            guard let rateEvent = event as? MPChangePlaybackRateCommandEvent else {
                return .commandFailed
            }
            let rate = rateEvent.playbackRate
            Task { @MainActor in self?.onChangePlaybackRate?(rate) }
            return .success
        }

        register(center.changeShuffleModeCommand, enabled: onChangeShuffleMode != nil) { [weak self] event in
            guard let shuffleEvent = event as? MPChangeShuffleModeCommandEvent else {
                return .commandFailed
            }
            let enabled = shuffleEvent.shuffleType != .off
            Task { @MainActor in self?.onChangeShuffleMode?(enabled) }
            return .success
        }

        register(center.changeRepeatModeCommand, enabled: onChangeRepeatMode != nil) { [weak self] event in
            guard let repeatEvent = event as? MPChangeRepeatModeCommandEvent else {
                return .commandFailed
            }
            let mapped: RepeatMode
            switch repeatEvent.repeatType {
            case .off: mapped = .off
            case .one: mapped = .one
            case .all: mapped = .all
            @unknown default: mapped = .off
            }
            Task { @MainActor in self?.onChangeRepeatMode?(mapped) }
            return .success
        }

        center.bookmarkCommand.localizedTitle = String(localized: "Add Bookmark")
        center.bookmarkCommand.localizedShortTitle = String(localized: "Bookmark")
        register(center.bookmarkCommand, enabled: onBookmark != nil) { [weak self] _ in
            Task { @MainActor in self?.onBookmark?() }
            return .success
        }

        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipIntervalSeconds)]
        register(center.skipForwardCommand, enabled: skipIntervalsEnabled && onSkipForward != nil) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? self?.skipIntervalSeconds ?? 15.0
            Task { @MainActor in self?.onSkipForward?(interval) }
            return .success
        }

        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipIntervalSeconds)]
        register(center.skipBackwardCommand, enabled: skipIntervalsEnabled && onSkipBackward != nil) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? self?.skipIntervalSeconds ?? 15.0
            Task { @MainActor in self?.onSkipBackward?(interval) }
            return .success
        }
        updateAvailableCommands()
    }

    /// A live station can be played, paused and stopped. Everything else is about songs.
    private func updateAvailableCommands() {
        guard isActivated else { return }
        let center = MPRemoteCommandCenter.shared()
        let song = !isShowingLiveStation
        center.nextTrackCommand.isEnabled = song
        center.previousTrackCommand.isEnabled = song
        center.changePlaybackPositionCommand.isEnabled = song
        center.likeCommand.isEnabled = song
        center.ratingCommand.isEnabled = song
        center.changePlaybackRateCommand.isEnabled = song && onChangePlaybackRate != nil
        center.changeShuffleModeCommand.isEnabled = song && onChangeShuffleMode != nil
        center.changeRepeatModeCommand.isEnabled = song && onChangeRepeatMode != nil
        center.bookmarkCommand.isEnabled = song && onBookmark != nil
        center.skipForwardCommand.isEnabled = song && skipIntervalsEnabled && onSkipForward != nil
        center.skipBackwardCommand.isEnabled = song && skipIntervalsEnabled && onSkipBackward != nil
    }

    /// Toggles ±N-second skip interval commands on `MPRemoteCommandCenter`.
    /// Off by default so iOS Lock Screen keeps Next/Previous track buttons for music playback.
    public func setSkipIntervalCommandsEnabled(_ enabled: Bool, intervalSeconds: Double = 15.0) {
        skipIntervalsEnabled = enabled
        skipIntervalSeconds = max(5.0, min(60.0, intervalSeconds))
        guard isActivated else { return }
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipIntervalSeconds)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipIntervalSeconds)]
        updateAvailableCommands()
    }

    /// Unregisters all remote command handlers and clears `MPNowPlayingInfoCenter`.
    public func deactivate() {
        guard isActivated else { return }
        isActivated = false
        isShowingLiveStation = false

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
        artworkData: Data? = nil,
        playbackRate: Double = 1.0,
        isShuffleEnabled: Bool? = nil,
        repeatMode: RepeatMode? = nil
    ) {
        if isShowingLiveStation {
            isShowingLiveStation = false
            updateAvailableCommands()
        }
        guard let track else {
            clear()
            return
        }

        let effectiveRate = max(0.5, min(2.0, playbackRate))
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.artistDisplay,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: max(0.0, durationSeconds > 0 ? durationSeconds : track.effectiveDurationSeconds),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0.0, elapsedSeconds),
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? effectiveRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: effectiveRate,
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
        } else if currentTrackID != track.id, cachedArtworkHash != artKey {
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
            let remote = MPRemoteCommandCenter.shared()
            remote.likeCommand.isActive = track.isLoved
            if let isShuffleEnabled {
                remote.changeShuffleModeCommand.currentShuffleType = isShuffleEnabled ? .items : .off
            }
            if let repeatMode {
                switch repeatMode {
                case .off: remote.changeRepeatModeCommand.currentRepeatType = .off
                case .one: remote.changeRepeatModeCommand.currentRepeatType = .one
                case .all: remote.changeRepeatModeCommand.currentRepeatType = .all
                }
            }
        }
    }

    /// Shows a live radio station until the next `updateNowPlaying`. `title` is empty until the station names a song.
    public func showLiveStation(_ name: String, title: String = "", artist: String = "", isPlaying: Bool) {
        if !isShowingLiveStation {
            isShowingLiveStation = true
            updateAvailableCommands()
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? name : title,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if !title.isEmpty {
            info[MPMediaItemPropertyArtist] = artist.isEmpty ? name : artist
            info[MPMediaItemPropertyAlbumTitle] = name
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    /// Lightweight progress-only update preserving existing metadata and `MPMediaItemArtwork`.
    public func updatePlaybackProgress(
        elapsedSeconds: Double,
        status: PlaybackStatus,
        playbackRate: Double = 1.0
    ) {
        let center = MPNowPlayingInfoCenter.default()
        guard !isShowingLiveStation, var info = center.nowPlayingInfo else { return }
        let effectiveRate = max(0.5, min(2.0, playbackRate))
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0.0, elapsedSeconds)
        info[MPNowPlayingInfoPropertyPlaybackRate] = status == .playing ? effectiveRate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = effectiveRate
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
        enabled: Bool = true,
        handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    ) {
        command.isEnabled = enabled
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

    #if os(macOS)
    nonisolated static func smallCopy(of data: Data) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }
    #endif

    static func makeArtwork(from data: Data) -> MPMediaItemArtwork? {
        #if os(macOS)
        // NSImage only reads the header here.
        guard let image = NSImage(data: data) else { return nil }
        // Control Center shows a small picture and asks for it on a thread of its own. A scan of 3,000 pixels a side would take
        // 36 MB unpacked, for every song. The bounds keep the shape of the cover, which is not always a square.
        let longest = max(image.size.width, image.size.height)
        let size = image.size.width > 0 && image.size.height > 0
            ? NSSize(width: image.size.width * 600 / longest, height: image.size.height * 600 / longest)
            : NSSize(width: 600, height: 600)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
            smallCopy(of: data) ?? image
        }
        #elseif canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size.width > 0 && image.size.height > 0 ? image.size : CGSize(width: 512, height: 512)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in image }
        #else
        return nil
        #endif
    }
}
