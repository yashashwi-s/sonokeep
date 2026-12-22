import AppKit
import Foundation
import SonoKeepCore

/// Renders a crisp, CPU-throttled translucent circular playback progress ring and play/pause glyph
/// over SonoKeep's macOS Dock icon during active playback.
@MainActor
public final class DockTileProgressController {
    public static let shared = DockTileProgressController()

    private struct RenderSignature: Equatable {
        let enabled: Bool
        let isPlaying: Bool
        let isActive: Bool
        let progressBucket: Int
        let accent: SKAccentColor
    }

    private struct LastUpdateArgs {
        let enabled: Bool
        let status: PlaybackStatus
        let elapsedSeconds: Double
        let durationSeconds: Double
        let accent: SKAccentColor
    }

    private var lastSignature: RenderSignature?
    private var lastUpdateArgs: LastUpdateArgs?
    private var baseAppIcon: NSImage?

    public init() {}

    /// Updates the underlying Dock icon image (e.g. when the user selects an alternate macOS app icon)
    /// and immediately re-renders the active progress ring badge when playback is running.
    public func setBaseAppIcon(_ icon: NSImage?) {
        baseAppIcon = icon
        lastSignature = nil
        if let args = lastUpdateArgs {
            update(
                enabled: args.enabled,
                status: args.status,
                elapsedSeconds: args.elapsedSeconds,
                durationSeconds: args.durationSeconds,
                accent: args.accent
            )
        } else if let app = NSApp, app.dockTile.contentView != nil {
            app.dockTile.contentView = nil
            app.dockTile.display()
        }
    }

    /// Updates the macOS Dock tile icon when playback status, quantized progress, or accent changes.
    /// Quantizes progress into 40 buckets (2.5% steps) so a 3-minute song triggers at most ~40 tiny redraws.
    public func update(
        enabled: Bool,
        status: PlaybackStatus,
        elapsedSeconds: Double,
        durationSeconds: Double,
        accent: SKAccentColor
    ) {
        lastUpdateArgs = LastUpdateArgs(
            enabled: enabled,
            status: status,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds,
            accent: accent
        )
        let isActive = (status == .playing || status == .paused)
        let isPlaying = (status == .playing)
        let progress: Double
        if durationSeconds > 0.5 {
            progress = min(1.0, max(0.0, elapsedSeconds / durationSeconds))
        } else {
            progress = 0.0
        }
        let bucket = isActive ? Int((progress * 40.0).rounded()) : -1
        let sig = RenderSignature(
            enabled: enabled,
            isPlaying: isPlaying,
            isActive: isActive,
            progressBucket: bucket,
            accent: accent
        )
        guard sig != lastSignature else { return }
        lastSignature = sig

        // Headless unit test environments may not have a running NSApplication Dock connection.
        guard let app = NSApp else { return }
        if baseAppIcon == nil {
            baseAppIcon = app.applicationIconImage
        }
        guard enabled && isActive, let base = baseAppIcon else {
            if app.dockTile.contentView != nil {
                app.dockTile.contentView = nil
                app.dockTile.display()
            }
            return
        }

        let accentColor = SKTokens.adaptiveAccentFillNSColor(for: accent)
        let rendered = Self.renderBadgedIcon(
            baseIcon: base,
            progress: Double(bucket) / 40.0,
            isPlaying: isPlaying,
            accentNSColor: accentColor
        )
        let imageView: NSImageView
        if let existing = app.dockTile.contentView as? NSImageView {
            imageView = existing
        } else {
            imageView = NSImageView(frame: NSRect(origin: .zero, size: app.dockTile.size))
            imageView.imageScaling = .scaleProportionallyUpOrDown
            app.dockTile.contentView = imageView
        }
        imageView.image = rendered
        app.dockTile.display()
    }

    /// Resets the Dock tile back to the pristine app bundle icon.
    public func reset() {
        lastSignature = nil
        guard let app = NSApp else { return }
        if app.dockTile.contentView != nil {
            app.dockTile.contentView = nil
            app.dockTile.display()
        }
    }

    /// Pure vector renderer producing a 256×256 Retina Dock icon with a bottom-right progress ring badge.
    public static func renderBadgedIcon(
        baseIcon: NSImage,
        progress: Double,
        isPlaying: Bool,
        accentNSColor: NSColor
    ) -> NSImage {
        let clampedProgress = min(1.0, max(0.0, progress))
        let canvasSize = NSSize(width: 256, height: 256)
        let image = NSImage(size: canvasSize)
        image.lockFocus()
        defer { image.unlockFocus() }

        guard let ctx = NSGraphicsContext.current?.cgContext else {
            return baseIcon
        }
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Draw base app icon
        baseIcon.draw(
            in: NSRect(origin: .zero, size: canvasSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )

        // Bottom-right circular badge geometry (CoreGraphics bottom-left origin)
        let badgeDiameter: CGFloat = 94
        let badgeOrigin = CGPoint(x: canvasSize.width - badgeDiameter - 12, y: 12)
        let badgeRect = CGRect(origin: badgeOrigin, size: CGSize(width: badgeDiameter, height: badgeDiameter))
        let center = CGPoint(x: badgeRect.midX, y: badgeRect.midY)

        // Subtle drop shadow + dark translucent disc
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.90).cgColor)
        ctx.fillEllipse(in: badgeRect)
        ctx.restoreGState()

        // Crisp subtle outer rim
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: badgeRect.insetBy(dx: 1.5, dy: 1.5))

        // Track ring background
        let ringRadius: CGFloat = (badgeDiameter * 0.5) - 10.0
        let ringWidth: CGFloat = 7.0
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.20).cgColor)
        ctx.setLineWidth(ringWidth)
        ctx.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Active progress arc (clockwise from 12 o'clock)
        if clampedProgress > 0.005 {
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - CGFloat(clampedProgress) * (.pi * 2.0)
            ctx.setStrokeColor(accentNSColor.cgColor)
            ctx.setLineWidth(ringWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.strokePath()
        }

        // Play or Pause glyph centered inside the ring
        ctx.setFillColor(NSColor.white.cgColor)
        if isPlaying {
            // Crisp play triangle shifted +2pt right for optical centering
            let path = CGMutablePath()
            path.move(to: CGPoint(x: center.x - 8, y: center.y - 13))
            path.addLine(to: CGPoint(x: center.x - 8, y: center.y + 13))
            path.addLine(to: CGPoint(x: center.x + 14, y: center.y))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.fillPath()
        } else {
            // Crisp pause bars
            let barW: CGFloat = 7.5
            let barH: CGFloat = 24.0
            let gap: CGFloat = 6.0
            let leftBar = CGRect(x: center.x - gap * 0.5 - barW, y: center.y - barH * 0.5, width: barW, height: barH)
            let rightBar = CGRect(x: center.x + gap * 0.5, y: center.y - barH * 0.5, width: barW, height: barH)
            ctx.addPath(CGPath(roundedRect: leftBar, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.addPath(CGPath(roundedRect: rightBar, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }

        return image
    }
}
