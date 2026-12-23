import AppKit
import SwiftUI
import SonoKeepCore

/// Non-activating floating cursor-anchored Quick Peek HUD ("Who sings this?") that answers
/// what is playing without stealing focus from your active app, supporting both timed peek and hold-key peek.
@MainActor
public final class QuickPeekHUDController {
    public static let shared = QuickPeekHUDController()

    public nonisolated static let panelSize = NSSize(width: 332, height: 82)

    private var panel: NSPanel?
    private var autoHideTask: Task<Void, Never>?
    private var isHoldActive: Bool = false

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public init() {}

    /// Shows the Quick Peek HUD near the current mouse pointer and dismisses automatically after `autoHideAfter` seconds.
    public func showPeek(state: AppState, autoHideAfter: TimeInterval = 3.5) {
        guard state.preferences.quickPeekHUDEnabled else { return }
        isHoldActive = false
        presentPanel(state: state)
        scheduleAutoHide(after: autoHideAfter)
    }

    /// Starts a hold-to-peek presentation that stays visible until `endHoldPeek()` is called.
    public func beginHoldPeek(state: AppState) {
        guard state.preferences.quickPeekHUDEnabled else { return }
        autoHideTask?.cancel()
        autoHideTask = nil
        isHoldActive = true
        presentPanel(state: state)
    }

    /// Ends a hold-to-peek presentation and dismisses the HUD immediately.
    public func endHoldPeek() {
        guard isHoldActive else { return }
        isHoldActive = false
        dismiss()
    }

    /// Dismisses the Quick Peek HUD immediately.
    public func dismiss() {
        autoHideTask?.cancel()
        autoHideTask = nil
        isHoldActive = false
        panel?.orderOut(nil)
    }

    /// Pure geometry helper computing a screen-clamped top-left/bottom-left origin near `cursorPoint`.
    public static func clampedOrigin(
        near cursorPoint: NSPoint,
        panelSize: NSSize = QuickPeekHUDController.panelSize,
        in visibleFrame: NSRect,
        margin: CGFloat = 14
    ) -> NSPoint {
        var x = cursorPoint.x - (panelSize.width * 0.5)
        var y = cursorPoint.y + 22
        if y + panelSize.height + margin > visibleFrame.maxY {
            y = cursorPoint.y - panelSize.height - 22
        }
        x = max(visibleFrame.minX + margin, min(x, visibleFrame.maxX - panelSize.width - margin))
        y = max(visibleFrame.minY + margin, min(y, visibleFrame.maxY - panelSize.height - margin))
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func presentPanel(state: AppState) {
        let cursor = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = Self.clampedOrigin(near: cursor, panelSize: Self.panelSize, in: visibleFrame)

        let hudPanel: NSPanel
        if let existing = panel {
            hudPanel = existing
        } else {
            let p = NSPanel(
                contentRect: NSRect(origin: origin, size: Self.panelSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.ignoresMouseEvents = false
            self.panel = p
            hudPanel = p
        }

        let isDarkAppearance = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let palette = SKTokens.palette(
            appearance: state.studioAppearance,
            dark: isDarkAppearance,
            seed: state.activeArtworkSeed,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        let rootView = QuickPeekHUDView(
            onDismiss: { [weak self] in self?.dismiss() }
        )
        .environmentObject(state)
        .environment(\.skPalette, palette)
        .environment(\.skTextSize, state.studioText)
        .environment(\.colorScheme, palette.preferredColorScheme ?? (isDarkAppearance ? .dark : .light))
        .preferredColorScheme(palette.preferredColorScheme)
        .tint(palette.playerAccent)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: Self.panelSize)
        hudPanel.contentView = hosting
        hudPanel.setFrame(NSRect(origin: origin, size: Self.panelSize), display: true)
        hudPanel.orderFrontRegardless()
    }

    private func scheduleAutoHide(after delay: TimeInterval) {
        autoHideTask?.cancel()
        guard delay > 0 else { return }
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled, let self, !self.isHoldActive else { return }
            self.dismiss()
        }
    }
}

private struct QuickPeekHUDView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let onDismiss: () -> Void

    var body: some View {
        let track = appState.currentTrack
        let duration = max(0.01, appState.playbackProgress.durationSeconds)
        let progress = min(1.0, max(0.0, appState.playbackProgress.currentTimeSeconds / duration))

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                artworkView
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.displayTitle ?? String(localized: "Nothing Playing"))
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    if let track {
                        let subtitle = track.album.isEmpty ? track.artistDisplay : "\(track.artistDisplay) · \(track.album)"
                        Text(subtitle)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)

                        Text(track.formatBadge)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                    } else {
                        Text("Press Space in SonoKeep to start listening")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Button {
                        appState.togglePlayPause()
                    } label: {
                        Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(palette.surface))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.ink)
                    .accessibilityLabel(appState.playbackStatus == .playing ? "Pause" : "Play")

                    Button {
                        Task { await appState.nextTrack() }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.secondaryInk)
                    .accessibilityLabel("Next track")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(palette.hairline.opacity(0.6))
                    Rectangle()
                        .fill(palette.accent)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 3)
        }
        .frame(width: QuickPeekHUDController.panelSize.width, height: QuickPeekHUDController.panelSize.height)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onExitCommand { onDismiss() }
    }

    @ViewBuilder
    private var artworkView: some View {
        CachedArtworkView(
            hash: appState.currentTrack?.artworkHash,
            fallbackPath: appState.currentTrack?.filePath,
            size: 48,
            cornerRadius: 6
        )
    }
}
