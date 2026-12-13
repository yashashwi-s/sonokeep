import AppKit
import Combine
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Sleek 280pt native macOS monochrome menu-bar mini player popover.
/// High-frequency timeline updates are isolated to `MiniPlayerTimelineView`.
public struct MenuBarMiniPlayerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    public let onOpenMainWindow: (() -> Void)?

    public init(onOpenMainWindow: (() -> Void)? = nil) {
        self.onOpenMainWindow = onOpenMainWindow
    }

    private var playPauseAccessibilityLabel: String {
        switch appState.playbackStatus {
        case .loading: return "Loading track"
        case .playing: return "Pause"
        case .paused, .stopped: return "Play"
        }
    }

    private var playPauseAccessibilityValue: String {
        switch appState.playbackStatus {
        case .loading: return "Loading"
        case .playing: return "Playing"
        case .paused: return "Paused"
        case .stopped: return "Stopped"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Artwork + Track Info + Signal Status
            HStack(alignment: .top, spacing: 10) {
                CachedArtworkView(
                    hash: appState.currentTrack?.artworkHash,
                    fallbackPath: appState.currentTrack?.filePath,
                    size: 48,
                    cornerRadius: SKTokens.artworkRadius
                )

                VStack(alignment: .leading, spacing: 2) {
                    if let track = appState.currentTrack {
                        Text(track.displayTitle)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        Text(artistAlbumLine(for: track))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            let style = SignalQualityStyle.forBadge(appState.signalPath.badge, accent: palette.accent)
                            Circle()
                                .fill(style.dotColor)
                                .frame(width: 6, height: 6)
                                .help("Signal Path: \(style.label)")
                                .accessibilityHidden(true)

                            Text(PlayerIcons.compactFormatSummary(for: track))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .padding(.top, 1)
                    } else {
                        Text("SonoKeep")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("Not Playing")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Isolated 5Hz Timeline Scrubber
            MiniPlayerTimelineView(
                progress: appState.playbackProgress,
                isIdle: appState.currentTrack == nil,
                fallbackDurationSeconds: appState.currentTrack?.effectiveDurationSeconds ?? 0
            ) { targetSeconds in
                appState.seek(to: targetSeconds)
            }

            // Transport Controls
            HStack(spacing: 18) {
                Spacer()

                Button {
                    Task { await appState.previousTrack() }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(appState.currentTrack == nil ? palette.tertiaryInk : palette.ink)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(appState.currentTrack == nil)
                .help("Previous Track")
                .accessibilityLabel("Previous track")

                Button {
                    appState.togglePlayPause()
                } label: {
                    Group {
                        if appState.playbackStatus == .loading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .offset(x: appState.playbackStatus == .playing ? 0 : 1)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(playPauseAccessibilityLabel)
                .accessibilityLabel(playPauseAccessibilityLabel)
                .accessibilityValue(playPauseAccessibilityValue)

                Button {
                    Task { await appState.nextTrack() }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(appState.currentTrack == nil ? palette.tertiaryInk : palette.ink)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(appState.currentTrack == nil)
                .help("Next Track")
                .accessibilityLabel("Next track")

                Button {
                    appState.stopAfterCurrent.toggle()
                } label: {
                    Image(systemName: appState.stopAfterCurrent ? "stop.circle.fill" : "stop.circle")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(appState.stopAfterCurrent ? palette.accent : palette.secondaryInk)
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.plain)
                .help("Stop After Current Track")
                .accessibilityLabel("Stop after current track")
                .accessibilityValue(appState.stopAfterCurrent ? "On" : "Off")

                Spacer()
            }

            // Rating & Love Row
            if let track = appState.currentTrack {
                HStack {
                    PlayerStarRatingControl(rating: track.rating, starSize: 10.5) { newRating in
                        Task { await appState.setTrackRating(trackID: track.id, rating: newRating) }
                    }

                    Spacer()

                    Button {
                        let nextLoved = !track.isLoved
                        Task { await appState.setTrackLoved(trackID: track.id, isLoved: nextLoved) }
                    } label: {
                        Image(systemName: track.isLoved ? "heart.fill" : "heart")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(track.isLoved ? palette.accent : palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help(track.isLoved ? "Unlove Track" : "Love Track")
                    .accessibilityLabel(track.isLoved ? "Loved" : "Love track")
                }
            }

            // Dedicated In-App Volume (honors Exclusive Mode hardware lock + accurate muted VoiceOver)
            TransportAppVolumeControlView(showReadout: false, sliderWidth: 210)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))

            // Quick Output Device Menu + Open Window Button
            HStack(spacing: 8) {
                Menu {
                    if appState.outputDevices.isEmpty {
                        Text("No output devices")
                    } else {
                        Picker(
                            "Output Device",
                            selection: Binding<String?>(
                                get: { appState.activeOutputDevice?.uid },
                                set: { uid in
                                    if let uid, let dev = appState.outputDevices.first(where: { $0.uid == uid }) {
                                        appState.selectOutputDevice(dev)
                                    }
                                }
                            )
                        ) {
                            ForEach(appState.outputDevices) { device in
                                Text(device.name).tag(Optional(device.uid))
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: appState.activeOutputDevice.map { PlayerIcons.symbol(for: $0.transportType) } ?? "hifispeaker")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Text(appState.activeOutputDevice?.name ?? "System Output")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: 150, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Quick output device menu")

                Spacer(minLength: 4)

                Button("Open Window") {
                    if let onOpenMainWindow {
                        onOpenMainWindow()
                    } else {
                        NSApp.activateAppCompat()
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 280)
        .background(palette.background)
    }

    private func artistAlbumLine(for track: Track) -> String {
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay
        if track.album.isEmpty { return artist }
        return "\(artist) · \(track.album)"
    }
}

// MARK: - Isolated 5Hz Mini Player Timeline

private struct MiniPlayerTimelineView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let isIdle: Bool
    let fallbackDurationSeconds: Double
    let onSeek: (Double) -> Void

    private var effectiveDuration: Double {
        if progress.durationSeconds > 0 { return progress.durationSeconds }
        return fallbackDurationSeconds
    }

    var body: some View {
        VStack(spacing: 2) {
            WaveformSeekbarView(
                peaks: progress.currentWaveform,
                currentTime: progress.currentTimeSeconds,
                duration: effectiveDuration,
                onSeek: onSeek
            )
            .frame(height: 18)
            .opacity(isIdle ? 0.35 : 1.0)
            .disabled(isIdle)
            .allowsHitTesting(!isIdle)
            .accessibilityHidden(isIdle)

            HStack {
                Text(WaveformSeekbarView.formatTimestamp(progress.currentTimeSeconds))
                Spacer()
                Text(WaveformSeekbarView.formatTimestamp(effectiveDuration))
            }
            .font(SKTokens.monoCaption(textSize))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryInk)
        }
    }
}

// MARK: - Menu-Bar Status Item & Popover Controller

/// Manages the native macOS `NSStatusItem` and `NSPopover` hosting `MenuBarMiniPlayerView`.
@MainActor
public final class MenuBarMiniPlayerController: NSObject, NSMenuDelegate {
    private let appState: AppState
    private var statusItem: NSStatusItem?
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    public private(set) var isEnabled: Bool = false
    public var onOpenMainWindow: (() -> Void)?

    public init(appState: AppState) {
        self.appState = appState
        self.popover = NSPopover()
        super.init()

        self.popover.behavior = .transient
        self.popover.animates = true

        let hosting = NSHostingController(
            rootView: MenuBarMiniPlayerView(onOpenMainWindow: { [weak self] in
                self?.closePopover()
                self?.onOpenMainWindow?()
                NSApp.activateAppCompat()
            })
            .skThemedPresentation(appState: appState)
        )
        hosting.sizingOptions = .preferredContentSize
        self.popover.contentViewController = hosting
        syncPopoverAppearance()

        observePlaybackState()
    }

    private func syncPopoverAppearance() {
        let palette = SKTokens.palette(
            for: appState.preferences.themePreset,
            accent: appState.preferences.accentColor
        )
        popover.appearance = SKTokens.nsAppearance(for: palette.preferredColorScheme)
    }

    /// Shows or removes the macOS menu-bar status item cleanly.
    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled

        if enabled {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityLabel("SonoKeep Mini Player")
            }
            self.statusItem = item
            updateStatusItemAppearance()
        } else {
            closePopover()
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    /// Toggles visibility of the mini-player popover anchored to the menu-bar icon.
    public func togglePopover() {
        if popover.isShown {
            closePopover()
            return
        }
        if !isEnabled {
            setEnabled(true)
        }
        guard let button = statusItem?.button else { return }
        syncPopoverAppearance()
        appState.refreshAudioDevices()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Closes the mini-player popover if visible.
    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            showStatusItemContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showStatusItemContextMenu() {
        guard let item = statusItem, let button = item.button else { return }
        closePopover()

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let isPlaying = (appState.playbackStatus == .playing)
        let hasCurrentTrack = (appState.currentTrack != nil)

        let playPauseItem = NSMenuItem(
            title: isPlaying ? "Pause" : "Play",
            action: #selector(menuTogglePlayPause(_:)),
            keyEquivalent: ""
        )
        playPauseItem.target = self
        menu.addItem(playPauseItem)

        let nextItem = NSMenuItem(
            title: "Next Track",
            action: #selector(menuNextTrack(_:)),
            keyEquivalent: ""
        )
        nextItem.target = self
        nextItem.isEnabled = hasCurrentTrack
        menu.addItem(nextItem)

        let previousItem = NSMenuItem(
            title: "Previous Track",
            action: #selector(menuPreviousTrack(_:)),
            keyEquivalent: ""
        )
        previousItem.target = self
        previousItem.isEnabled = hasCurrentTrack
        menu.addItem(previousItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: "Open SonoKeep",
            action: #selector(menuOpenMainWindow(_:)),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit SonoKeep",
            action: #selector(menuQuitApp(_:)),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    @objc private func menuTogglePlayPause(_ sender: AnyObject?) {
        appState.togglePlayPause()
    }

    @objc private func menuNextTrack(_ sender: AnyObject?) {
        Task { await appState.nextTrack() }
    }

    @objc private func menuPreviousTrack(_ sender: AnyObject?) {
        Task { await appState.previousTrack() }
    }

    @objc private func menuOpenMainWindow(_ sender: AnyObject?) {
        closePopover()
        onOpenMainWindow?()
        NSApp.activateAppCompat()
    }

    @objc private func menuQuitApp(_ sender: AnyObject?) {
        NSApp.terminate(nil)
    }

    // MARK: - Live Status Item Icon & Tooltip Sync

    private func observePlaybackState() {
        Publishers.CombineLatest(appState.$playbackStatus, appState.$currentTrack)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.updateStatusItemAppearance()
            }
            .store(in: &cancellables)

        appState.$preferences
            .map(\.menuBarMiniPlayerEnabled)
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.setEnabled(enabled)
            }
            .store(in: &cancellables)

        appState.$preferences
            .map(\.themePreset)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPopoverAppearance()
            }
            .store(in: &cancellables)
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }

        let isPlaying = (appState.playbackStatus == .playing)
        let tooltip: String
        switch appState.playbackStatus {
        case .playing:
            if let track = appState.currentTrack {
                let artist = track.artistDisplay.isEmpty ? "" : " · \(track.artistDisplay)"
                tooltip = "SonoKeep (Playing): \(track.displayTitle)\(artist)"
            } else {
                tooltip = "SonoKeep · Playing"
            }
        case .paused:
            if let track = appState.currentTrack {
                let artist = track.artistDisplay.isEmpty ? "" : " · \(track.artistDisplay)"
                tooltip = "SonoKeep (Paused): \(track.displayTitle)\(artist)"
            } else {
                tooltip = "SonoKeep · Paused"
            }
        case .loading:
            tooltip = "SonoKeep · Loading Track…"
        case .stopped:
            tooltip = "SonoKeep"
        }

        let image = Self.makeSonoKeepStatusIcon(isPlaying: isPlaying)
        image.accessibilityDescription = tooltip
        button.image = image
        button.toolTip = tooltip
    }

    /// Bespoke pixel-aligned 18×18pt macOS menu bar template icon echoing the SonoKeep
    /// archival sleeve + emerging master disc silhouette (never generic SF Symbols).
    private static func makeSonoKeepStatusIcon(isPlaying: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            // Use opaque black (alpha = 1.0) so AppKit template compositing matches native
            // system status bar icons (Bluetooth, Wi-Fi) at full contrast in Light and Dark mode.
            NSColor.black.setFill()

            let sx = rect.width / 18.0
            let sy = rect.height / 18.0

            // Left archival sleeve ("Keep") with negative-space top catalog pill
            let sleevePath = NSBezierPath()
            sleevePath.windingRule = .evenOdd
            sleevePath.appendRoundedRect(
                NSRect(x: rect.minX + 1.5 * sx, y: rect.minY + 2.5 * sy, width: 7.8 * sx, height: 13.0 * sy),
                xRadius: 1.5 * sx,
                yRadius: 1.5 * sy
            )
            sleevePath.appendRoundedRect(
                NSRect(x: rect.minX + 3.6 * sx, y: rect.minY + 11.8 * sy, width: 3.6 * sx, height: 1.35 * sy),
                xRadius: 0.65 * sx,
                yRadius: 0.65 * sy
            )
            if isPlaying {
                sleevePath.appendRoundedRect(
                    NSRect(x: rect.minX + 3.6 * sx, y: rect.minY + 4.8 * sy, width: 3.8 * sx, height: 1.15 * sy),
                    xRadius: 0.55 * sx,
                    yRadius: 0.55 * sy
                )
            }
            sleevePath.fill()

            // Right emerging master disc ("Sono") with 1pt separation & negative-space spindle cutout
            let discPath = NSBezierPath()
            discPath.windingRule = .evenOdd
            let cx = rect.minX + 10.3 * sx
            let cy = rect.minY + 9.0 * sy
            let outerR = 6.0 * sx
            let innerR = 2.0 * sx

            discPath.move(to: CGPoint(x: cx, y: cy - outerR))
            discPath.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: outerR, startAngle: -90, endAngle: 90, clockwise: false)
            discPath.close()

            discPath.move(to: CGPoint(x: cx, y: cy - innerR))
            discPath.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: innerR, startAngle: -90, endAngle: 90, clockwise: false)
            discPath.close()
            discPath.fill()

            if isPlaying {
                let indicator = NSBezierPath(
                    ovalIn: NSRect(x: rect.minX + 15.2 * sx, y: rect.minY + 13.8 * sy, width: 2.0 * sx, height: 2.0 * sy)
                )
                indicator.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Floating Mini Player Panel Controller (⌘⌥M)

/// Always-on-top non-activating floating NSPanel hosting `MenuBarMiniPlayerView`.
@MainActor
public final class FloatingMiniPlayerController: NSObject {
    private let appState: AppState
    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []
    public var onOpenMainWindow: (() -> Void)?

    public init(appState: AppState) {
        self.appState = appState
        super.init()

        appState.$preferences
            .map(\.themePreset)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPanelAppearance()
            }
            .store(in: &cancellables)
    }

    private func syncPanelAppearance() {
        let palette = SKTokens.palette(
            for: appState.preferences.themePreset,
            accent: appState.preferences.accentColor
        )
        SKTokens.syncWindowAppearance(panel, for: palette)
        panel?.backgroundColor = palette.backgroundNSColor
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        show()
    }

    public func show() {
        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
        } else {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 248),
                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.title = "Mini Player"
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.hidesOnDeactivate = false
            newPanel.isMovableByWindowBackground = true
            newPanel.isReleasedWhenClosed = false
            newPanel.titlebarAppearsTransparent = true
            newPanel.setFrameAutosaveName("SonoKeepFloatingMiniPlayer")

            let hosting = NSHostingController(
                rootView: MenuBarMiniPlayerView(onOpenMainWindow: { [weak self] in
                    self?.onOpenMainWindow?()
                    NSApp.activateAppCompat()
                })
                .skThemedPresentation(appState: appState)
            )
            hosting.sizingOptions = .preferredContentSize
            newPanel.contentViewController = hosting

            if !newPanel.setFrameUsingName("SonoKeepFloatingMiniPlayer"),
               let screen = NSScreen.main ?? NSScreen.screens.first {
                let vis = screen.visibleFrame
                let origin = NSPoint(
                    x: vis.maxX - newPanel.frame.width - 24,
                    y: vis.maxY - newPanel.frame.height - 24
                )
                newPanel.setFrameOrigin(origin)
            }
            self.panel = newPanel
            syncPanelAppearance()
            targetPanel = newPanel
        }

        syncPanelAppearance()
        appState.refreshAudioDevices()
        targetPanel.orderFrontRegardless()
    }

    public func close() {
        panel?.orderOut(nil)
    }
}
