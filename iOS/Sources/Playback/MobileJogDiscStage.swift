import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Machined aluminum platter stage driven deterministically by `JogDiscGeometry`.
/// Supports smooth 60 fps rotation (paused under `accessibilityReduceMotion`), live `LUFS-S`
/// readout, and interactive circular angular drag scrubbing.
struct MobileJogDiscStage: View {
    let controller: MobilePlaybackController?
    var externalTime: Double? = nil
    var externalDuration: Double? = nil
    var externalIsPlaying: Bool = false
    var externalTrack: Track? = nil
    var isCovered: Bool = false
    var onScrubbingChanged: ((Bool) -> Void)? = nil
    var onSeek: ((Double) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Group {
            if let controller {
                JogDiscClockStage(
                    controller: controller,
                    clock: controller.clock,
                    active: phase == .active && !isCovered,
                    metersEnabled: studio.value.meters && !isCovered,
                    reduced: reduceMotion,
                    onScrubbingChanged: onScrubbingChanged,
                    onSeek: onSeek ?? { controller.seek(to: $0) }
                )
            } else {
                JogDiscDeckView(
                    track: externalTrack,
                    time: externalTime ?? 0,
                    duration: externalDuration ?? (externalTrack?.effectiveDurationSeconds ?? 0),
                    isPlaying: externalIsPlaying,
                    shortTermLUFS: nil,
                    reduced: reduceMotion,
                    onScrubbingChanged: onScrubbingChanged,
                    onSeek: onSeek
                )
            }
        }
        .aspectRatio(340.0 / 388.0, contentMode: .fit)
    }
}

private struct JogDiscClockStage: View {
    @ObservedObject var controller: MobilePlaybackController
    @ObservedObject var clock: MobilePlaybackClock
    let active: Bool
    let metersEnabled: Bool
    let reduced: Bool
    let onScrubbingChanged: ((Bool) -> Void)?
    let onSeek: (Double) -> Void

    @State private var origin = Date()

    var body: some View {
        let time = clock.currentTime
        let duration = max(clock.duration, controller.currentTrack?.effectiveDurationSeconds ?? 0)
        let running = controller.isPlaying && active

        MobileTelemetryDisplay(controller: controller, isCovered: !metersEnabled) { frame in
            let lufsShort: Float? = (frame.isAvailable && controller.isPlaying && frame.shortTermLUFS > -70)
                ? frame.shortTermLUFS
                : nil
            Group {
                if running && !reduced && duration > 0 {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        let delta = min(0.15, max(0, context.date.timeIntervalSince(origin)))
                        let liveTime = min(duration, time + delta * controller.playbackRate)
                        JogDiscDeckView(
                            track: controller.currentTrack,
                            time: liveTime,
                            duration: duration,
                            isPlaying: true,
                            shortTermLUFS: lufsShort,
                            reduced: false,
                            onScrubbingChanged: onScrubbingChanged,
                            onSeek: onSeek
                        )
                    }
                } else {
                    JogDiscDeckView(
                        track: controller.currentTrack,
                        time: reduced && running ? floor(time) : time,
                        duration: duration,
                        isPlaying: running,
                        shortTermLUFS: lufsShort,
                        reduced: reduced,
                        onScrubbingChanged: onScrubbingChanged,
                        onSeek: onSeek
                    )
                    .equatable()
                }
            }
            .transaction { $0.animation = nil }
            .onChange(of: time, initial: true) { _, _ in origin = Date() }
            .onChange(of: running) { _, _ in origin = Date() }
        }
    }
}

private struct JogDiscDeckView: View, Equatable {
    let track: Track?
    let time: Double
    let duration: Double
    let isPlaying: Bool
    let shortTermLUFS: Float?
    let reduced: Bool
    let onScrubbingChanged: ((Bool) -> Void)?
    let onSeek: ((Double) -> Void)?

    @Environment(\.displayScale) private var scale
    @GestureState private var isGestureActive = false
    @State private var isDragging = false
    @State private var dragStartSeconds: Double = 0
    @State private var previousDragAngle: Double? = nil
    @State private var previousDragOffset: CGPoint? = nil
    @State private var accumulatedDeltaRadians: Double = 0
    @State private var scrubPreviewSeconds: Double = 0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track?.id == rhs.track?.id
            && lhs.track?.format == rhs.track?.format
            && lhs.track?.bitDepth == rhs.track?.bitDepth
            && lhs.track?.sampleRate == rhs.track?.sampleRate
            && lhs.time == rhs.time
            && lhs.duration == rhs.duration
            && lhs.isPlaying == rhs.isPlaying
            && lhs.shortTermLUFS == rhs.shortTermLUFS
            && lhs.reduced == rhs.reduced
    }

    private var displayedSeconds: Double {
        isDragging ? scrubPreviewSeconds : time
    }

    private var geometry: JogDiscGeometry {
        JogDiscGeometry(elapsedSeconds: displayedSeconds, durationSeconds: duration)
    }

    private var formatTag: String {
        guard let track else { return "" }
        if track.format.isDSD { return track.formatBadge }
        var parts = [track.format.displayName]
        if track.sampleRate > 0 {
            let khz = track.sampleRate >= 1000
                ? String(format: "%g", Double(track.sampleRate) / 1000.0)
                : "\(track.sampleRate)"
            parts.append(track.storedBitDepth.map { "\($0)/\(khz)" } ?? "\(khz)k")
        }
        return parts.joined(separator: " ")
    }

    private var lufsTag: String {
        guard let shortTermLUFS, shortTermLUFS.isFinite, shortTermLUFS > -70 else {
            return "— LUFS-S"
        }
        return shownNumber("%.1f LUFS-S", shortTermLUFS)
    }

    var body: some View {
        let g = geometry
        let activeProgress = g.progressFraction
        let activeDimpleAngle = (reduced && !isDragging) ? 0.0 : g.dimpleAngleRadians

        GeometryReader { geo in
            let unit = max(0.01, geo.size.width / 340.0)
            let pixel = 1.0 / max(0.01, scale * unit)
            let platterCenter = CGPoint(x: 170.0 * unit, y: 214.0 * unit)

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.scaleBy(x: unit, y: unit)
                    JogDiscDrawing.draw(
                        &ctx,
                        progressFraction: activeProgress,
                        dimpleAngleRadians: activeDimpleAngle,
                        isPlaying: isPlaying || isDragging,
                        pixel: pixel
                    )
                }

                // Crisp top micro-readout strip (FORMAT · LUFS-S · COUNTER)
                HStack(spacing: 6 * unit) {
                    Text(formatTag)
                        .font(.system(size: 10 * unit, weight: .semibold, design: .monospaced))
                        .foregroundStyle(JogDiscPalette.stripSecondaryInk)
                        .lineLimit(1)

                    Spacer(minLength: 4 * unit)

                    Text(lufsTag)
                        .font(.system(size: 10 * unit, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(JogDiscPalette.accentOrange)
                        .lineLimit(1)

                    Text("·")
                        .font(.system(size: 10 * unit, weight: .bold, design: .monospaced))
                        .foregroundStyle(JogDiscPalette.stripSecondaryInk)

                    Text(verbatim: g.counterText)
                        .font(.system(size: 12 * unit, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(JogDiscPalette.stripPrimaryInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14 * unit)
                .frame(width: 308 * unit, height: 32 * unit)
                .background(JogDiscPalette.stripBackground, in: RoundedRectangle(cornerRadius: 4 * unit, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4 * unit, style: .continuous)
                        .strokeBorder(JogDiscPalette.stripBorder, lineWidth: max(0.5, pixel * unit))
                )
                .position(x: 170 * unit, y: 30 * unit)
                .allowsHitTesting(false)

                // Narrow gesture hit-target exclusively to the circular platter ring so outer
                // chassis / vertical ScrollView / sheet drags work natively without conflict.
                let platterDiameter = 272.0 * unit
                let ringRadius = platterDiameter * 0.5
                let deadzone = 18.0 * Double(unit)
                Circle()
                    .fill(Color.clear)
                    .frame(width: platterDiameter, height: platterDiameter)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .updating($isGestureActive) { _, active, _ in active = true }
                            .onChanged { value in
                                guard onSeek != nil, duration > 0 else { return }
                                let dx = Double(value.location.x - ringRadius)
                                let dy = Double(value.location.y - ringRadius)
                                guard hypot(dx, dy) >= deadzone else {
                                    previousDragAngle = nil
                                    previousDragOffset = nil
                                    return
                                }
                                let angle = atan2(dy, dx)
                                let currentOffset = CGPoint(x: dx, y: dy)

                                if !isDragging {
                                    isDragging = true
                                    dragStartSeconds = time
                                    previousDragAngle = angle
                                    previousDragOffset = currentOffset
                                    accumulatedDeltaRadians = 0
                                    scrubPreviewSeconds = time
                                    onScrubbingChanged?(true)
                                    return
                                }

                                guard let prev = previousDragAngle, let prevOffset = previousDragOffset else {
                                    previousDragAngle = angle
                                    previousDragOffset = currentOffset
                                    return
                                }

                                if JogDiscGeometry.segmentCrossesDeadzone(
                                    fromX: Double(prevOffset.x),
                                    fromY: Double(prevOffset.y),
                                    toX: dx,
                                    toY: dy,
                                    deadzoneRadius: deadzone
                                ) {
                                    previousDragAngle = angle
                                    previousDragOffset = currentOffset
                                    return
                                }

                                var delta = angle - prev
                                if delta > .pi { delta -= 2.0 * .pi }
                                if delta < -.pi { delta += 2.0 * .pi }
                                previousDragAngle = angle
                                previousDragOffset = currentOffset
                                accumulatedDeltaRadians += delta

                                scrubPreviewSeconds = JogDiscGeometry.seekTarget(
                                    currentSeconds: dragStartSeconds,
                                    durationSeconds: duration,
                                    angularDeltaRadians: accumulatedDeltaRadians
                                )
                            }
                            .onEnded { _ in
                                guard isDragging else { return }
                                let target = scrubPreviewSeconds
                                resetDragState()
                                onSeek?(target)
                            }
                    )
                    .position(platterCenter)
            }
            .onDisappear {
                // The disc can go away under the finger, for example when a call pauses the song.
                // Without this the player could no longer be pulled down.
                if isDragging { onScrubbingChanged?(false) }
            }
            .onChange(of: track?.id) { _, _ in
                // The song ended under the finger. The turn goes on, counted from the start of the next one.
                if isDragging { resetDragState() }
            }
            .onChange(of: isGestureActive) { _, active in
                // Gesture cancelled by system/scroll/sheet: reset cleanly without committing a seek.
                if !active && isDragging {
                    resetDragState()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Machined Jog Disc")
        .accessibilityValue("\(formatTag), \(lufsTag), \(g.counterText)")
        .accessibilityAdjustableAction { direction in
            guard let onSeek, duration > 0 else { return }
            let step = direction == .increment ? 15.0 : -15.0
            let next = min(duration, max(0.0, time + step))
            onSeek(next)
        }
    }

    private func resetDragState() {
        isDragging = false
        previousDragAngle = nil
        previousDragOffset = nil
        accumulatedDeltaRadians = 0
        onScrubbingChanged?(false)
    }
}

private enum JogDiscPalette {
    static let chassisTop = Color(red: 0.87, green: 0.88, blue: 0.89)
    static let chassisBottom = Color(red: 0.78, green: 0.79, blue: 0.81)
    static let chassisBorder = Color.black.opacity(0.22)
    static let stripBackground = Color(red: 0.08, green: 0.09, blue: 0.10)
    static let stripBorder = Color.white.opacity(0.14)
    static let stripPrimaryInk = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let stripSecondaryInk = Color(red: 0.68, green: 0.70, blue: 0.73)
    static let platterTop = Color(red: 0.90, green: 0.91, blue: 0.92)
    static let platterMid = Color(red: 0.81, green: 0.82, blue: 0.84)
    static let platterBottom = Color(red: 0.72, green: 0.74, blue: 0.77)
    static let latheGroove = Color.black.opacity(0.075)
    static let latheHighlight = Color.white.opacity(0.32)
    static let bezelRecess = Color(red: 0.12, green: 0.13, blue: 0.15)
    static let accentOrange = Color(red: 0.89, green: 0.30, blue: 0.14)
    static let dimpleOuter = Color(red: 0.62, green: 0.64, blue: 0.67)
    static let dimpleInner = Color(red: 0.76, green: 0.78, blue: 0.80)
    static let spindleCollar = Color(red: 0.24, green: 0.26, blue: 0.28)
    static let spindleBore = Color(red: 0.08, green: 0.09, blue: 0.10)
}

private enum JogDiscDrawing {
    static func draw(
        _ ctx: inout GraphicsContext,
        progressFraction: Double,
        dimpleAngleRadians: Double,
        isPlaying: Bool,
        pixel: CGFloat
    ) {
        // 1. Brushed anodized aluminum chassis (340 x 388 coordinate space)
        let chassisRect = CGRect(x: 2, y: 2, width: 336, height: 384)
        let chassisPath = Path(roundedRect: chassisRect, cornerRadius: 16, style: .continuous)
        ctx.fill(
            chassisPath,
            with: .linearGradient(
                Gradient(colors: [JogDiscPalette.chassisTop, JogDiscPalette.chassisBottom]),
                startPoint: CGPoint(x: 170, y: 2),
                endPoint: CGPoint(x: 170, y: 386)
            )
        )
        ctx.stroke(chassisPath, with: .color(JogDiscPalette.chassisBorder), lineWidth: max(0.8, pixel))

        // Corner precision hex screws
        let screws: [CGPoint] = [
            CGPoint(x: 20, y: 368),
            CGPoint(x: 320, y: 368)
        ]
        for screw in screws {
            let r: CGFloat = 4.2
            let sPath = Path(ellipseIn: CGRect(x: screw.x - r, y: screw.y - r, width: r * 2, height: r * 2))
            ctx.fill(sPath, with: .color(Color.black.opacity(0.24)))
            ctx.stroke(sPath, with: .color(Color.white.opacity(0.45)), lineWidth: 0.6)
        }

        // 2. Platter center & outer recess ring
        let center = CGPoint(x: 170, y: 214)
        let outerRadius: CGFloat = 136
        let platterRadius: CGFloat = 128

        let recessRect = CGRect(
            x: center.x - outerRadius,
            y: center.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        )
        ctx.fill(Path(ellipseIn: recessRect), with: .color(JogDiscPalette.bezelRecess))

        // Radial progress groove channel in outer bezel ring (0° at top, clockwise 0 -> 360°)
        let trackRadius: CGFloat = 132
        var bgArc = Path()
        bgArc.addArc(
            center: center,
            radius: trackRadius,
            startAngle: .radians(-.pi / 2),
            endAngle: .radians(1.5 * .pi),
            clockwise: false
        )
        ctx.stroke(bgArc, with: .color(Color.white.opacity(0.08)), lineWidth: 3.0)

        let clampedProgress = min(1.0, max(0.0, progressFraction))
        if clampedProgress > 0.002 {
            var progArc = Path()
            progArc.addArc(
                center: center,
                radius: trackRadius,
                startAngle: .radians(-.pi / 2),
                endAngle: .radians(-.pi / 2 + clampedProgress * 2.0 * .pi),
                clockwise: false
            )
            ctx.stroke(
                progArc,
                with: .color(JogDiscPalette.accentOrange),
                style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
            )
        }

        // 3. Machined aluminum platter body with beveled rim
        let platterRect = CGRect(
            x: center.x - platterRadius,
            y: center.y - platterRadius,
            width: platterRadius * 2,
            height: platterRadius * 2
        )
        let platterPath = Path(ellipseIn: platterRect)
        ctx.fill(
            platterPath,
            with: .linearGradient(
                Gradient(colors: [
                    JogDiscPalette.platterTop,
                    JogDiscPalette.platterMid,
                    JogDiscPalette.platterBottom
                ]),
                startPoint: CGPoint(x: center.x - 90, y: center.y - 110),
                endPoint: CGPoint(x: center.x + 90, y: center.y + 110)
            )
        )

        // Anisotropic conical sheen lines rotating gently with dimple
        for offset in [-0.35, 0.25] {
            let theta = dimpleAngleRadians + offset
            var sheen = Path()
            sheen.move(to: center)
            sheen.addLine(to: CGPoint(
                x: center.x + cos(theta) * (platterRadius - 2),
                y: center.y + sin(theta) * (platterRadius - 2)
            ))
            sheen.addArc(
                center: center,
                radius: platterRadius - 2,
                startAngle: .radians(theta),
                endAngle: .radians(theta + 0.22),
                clockwise: false
            )
            sheen.closeSubpath()
            ctx.fill(sheen, with: .color(Color.white.opacity(0.09)))
        }

        // Beveled rim highlight & shadow
        ctx.stroke(
            Path(ellipseIn: platterRect.insetBy(dx: 1, dy: 1)),
            with: .color(JogDiscPalette.latheHighlight),
            lineWidth: 1.4
        )
        ctx.stroke(
            platterPath,
            with: .color(Color.black.opacity(0.32)),
            lineWidth: max(0.8, pixel)
        )

        // 4. Concentric lathe micro-grooves
        for r in stride(from: 34.0, through: 120.0, by: 6.0) {
            let grooveRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: grooveRect), with: .color(JogDiscPalette.latheGroove), lineWidth: 0.65)
        }

        // 5. Orbiting machined finger-dimple (`0` radians at top, clockwise)
        let dimpleOrbitRadius: CGFloat = 94.0
        let dimpleScreenAngle = dimpleAngleRadians - .pi / 2.0
        let dimpleCenter = CGPoint(
            x: center.x + CGFloat(cos(dimpleScreenAngle)) * dimpleOrbitRadius,
            y: center.y + CGFloat(sin(dimpleScreenAngle)) * dimpleOrbitRadius
        )
        let dimpleRadius: CGFloat = 17.5
        let dimpleRect = CGRect(
            x: dimpleCenter.x - dimpleRadius,
            y: dimpleCenter.y - dimpleRadius,
            width: dimpleRadius * 2,
            height: dimpleRadius * 2
        )
        ctx.fill(
            Path(ellipseIn: dimpleRect),
            with: .linearGradient(
                Gradient(colors: [JogDiscPalette.dimpleOuter, JogDiscPalette.dimpleInner]),
                startPoint: CGPoint(x: dimpleCenter.x - 10, y: dimpleCenter.y - 12),
                endPoint: CGPoint(x: dimpleCenter.x + 10, y: dimpleCenter.y + 12)
            )
        )
        ctx.stroke(Path(ellipseIn: dimpleRect), with: .color(Color.black.opacity(0.28)), lineWidth: 0.9)
        ctx.stroke(
            Path(ellipseIn: dimpleRect.insetBy(dx: 1.5, dy: 1.5)),
            with: .color(Color.white.opacity(0.35)),
            lineWidth: 0.8
        )

        // Small orange index dot at top of platter when active
        if isPlaying {
            let dotR: CGFloat = 2.4
            let dotCenter = CGPoint(x: center.x, y: center.y - outerRadius - 6)
            ctx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(JogDiscPalette.accentOrange)
            )
        }

        // 6. Central spindle bore & machined collar
        let collarRadius: CGFloat = 22.0
        let collarRect = CGRect(
            x: center.x - collarRadius,
            y: center.y - collarRadius,
            width: collarRadius * 2,
            height: collarRadius * 2
        )
        ctx.fill(Path(ellipseIn: collarRect), with: .color(JogDiscPalette.spindleCollar))
        ctx.stroke(Path(ellipseIn: collarRect), with: .color(Color.white.opacity(0.30)), lineWidth: 1.0)

        let boreRadius: CGFloat = 9.0
        let boreRect = CGRect(
            x: center.x - boreRadius,
            y: center.y - boreRadius,
            width: boreRadius * 2,
            height: boreRadius * 2
        )
        ctx.fill(Path(ellipseIn: boreRect), with: .color(JogDiscPalette.spindleBore))
        ctx.stroke(Path(ellipseIn: boreRect), with: .color(Color.white.opacity(0.18)), lineWidth: 0.8)
    }
}
