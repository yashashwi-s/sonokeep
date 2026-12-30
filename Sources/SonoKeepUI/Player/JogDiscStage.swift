import SwiftUI
import SonoKeepAudio
import SonoKeepCore

// MARK: - Studio Pass TP-7-Inspired Machined Aluminum Jog Disc Stage

/// Studio Pass `StudioStageStyle.jogDisc` — machined brushed-aluminum jog platter inside an anodized
/// matte square chassis inspired by Teenage Engineering TP-7 & Dieter Rams / Braun instrument craft.
/// Drives platter rotation, etched progress arc, finger-dimple orbit, counter readout, and interactive
/// radial scrubbing strictly from `JogDiscGeometry`.
struct JogDiscStage<Sleeve: View, Credits: View>: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var inWindow = false
    @State private var liveFrame = AudioTelemetryFrame.silent

    let available: CGSize
    let visible: Bool
    let capturedFrame: AudioTelemetryFrame?
    let onSeek: ((Double) -> Void)?
    @ViewBuilder var sleeve: (CGFloat) -> Sleeve
    @ViewBuilder var credits: () -> Credits

    private var activeFrame: AudioTelemetryFrame { capturedFrame ?? liveFrame }

    private var shouldObserveTelemetry: Bool {
        capturedFrame == nil
            && visible
            && inWindow
            && scenePhase == .active
            && state.playbackStatus == .playing
            && !state.signalPath.isDoPActive
    }

    var body: some View {
        let verticalBudget = max(220, available.height - 84)
        let isWide = available.width >= 780 && verticalBudget >= 320

        Group {
            if isWide {
                let unitSide = min(460, max(280, min(verticalBudget - 12, available.width * 0.44)))
                let sleeveSide = min(230, max(150, unitSide * 0.56))
                HStack(alignment: .center, spacing: 40) {
                    VStack(alignment: .leading, spacing: 18) {
                        sleeve(sleeveSide)
                        credits()
                            .frame(maxWidth: 320, alignment: .leading)
                    }
                    jogClockView
                        .frame(width: unitSide, height: unitSide)
                }
            } else {
                let unitSide = min(400, max(230, min(available.width - 48, verticalBudget - 92)))
                VStack(spacing: 16) {
                    jogClockView
                        .frame(width: unitSide, height: unitSide)
                    credits()
                        .frame(maxWidth: 520)
                }
            }
        }
        .padding(.horizontal, 24)
        .background(ListeningWindowVisibility(visible: $inWindow))
        .modifier(TelemetrySubscription(active: shouldObserveTelemetry, interval: reduceMotion ? 0.25 : 0.08) {
            liveFrame = $0
        })
        .onChange(of: state.currentTrack?.id) { _, _ in liveFrame = .silent }
    }

    private var jogClockView: some View {
        JogDiscClock(
            // The radio is heard instead of the song that waits, as in the rest of the theater.
            track: state.isRadioPlayingInMenuBar ? nil : state.currentTrack,
            progress: state.playbackProgress,
            playing: state.playbackStatus == .playing,
            visible: visible && inWindow,
            reduceMotion: reduceMotion,
            rate: state.effectivePlaybackSpeedRate,
            shortTermLUFS: activeFrame.isAvailable ? activeFrame.shortTermLUFS : nil,
            onSeek: onSeek
        )
        .opacity(state.isRadioPlayingInMenuBar ? 0.35 : 1)
        .disabled(state.isRadioPlayingInMenuBar)
        .accessibilityHidden(state.isRadioPlayingInMenuBar)
    }
}

/// Drift-free playback clock driving `JogDiscChassis` with interactive radial scrubbing state.
private struct JogDiscClock: View {
    let track: Track?
    let progress: PlaybackProgressState
    let playing: Bool
    let visible: Bool
    let reduceMotion: Bool
    let rate: Double
    let shortTermLUFS: Float?
    let onSeek: ((Double) -> Void)?

    @State private var anchor = Date()
    @State private var seconds = 0.0
    @State private var length = 0.0
    @State private var lastCounterUpdate = -Double.infinity
    @State private var scrubPreviewSeconds: Double?

    private var displayedDuration: Double {
        length > 0 ? length : (track?.effectiveDurationSeconds ?? 0)
    }

    var body: some View {
        Group {
            if let scrub = scrubPreviewSeconds {
                JogDiscChassis(
                    geometry: JogDiscGeometry(elapsedSeconds: scrub, durationSeconds: displayedDuration),
                    track: track,
                    shortTermLUFS: shortTermLUFS,
                    isPlaying: playing,
                    isScrubbing: true,
                    freezePlatter: reduceMotion,
                    onScrubDelta: handleScrubDelta,
                    onScrubEnd: handleScrubEnd,
                    onStepSeek: handleStepSeek
                )
            } else if playing && visible && !reduceMotion && displayedDuration > 0 {
                TimelineView(.animation(minimumInterval: 1 / 30)) { frame in
                    let delta = min(0.25, max(0, frame.date.timeIntervalSince(anchor)))
                    let t = min(displayedDuration, seconds + delta * rate)
                    JogDiscChassis(
                        geometry: JogDiscGeometry(elapsedSeconds: t, durationSeconds: displayedDuration),
                        track: track,
                        shortTermLUFS: shortTermLUFS,
                        isPlaying: playing,
                        isScrubbing: false,
                        freezePlatter: false,
                        onScrubDelta: handleScrubDelta,
                        onScrubEnd: handleScrubEnd,
                        onStepSeek: handleStepSeek
                    )
                }
            } else {
                JogDiscChassis(
                    geometry: JogDiscGeometry(elapsedSeconds: seconds, durationSeconds: displayedDuration),
                    track: track,
                    shortTermLUFS: shortTermLUFS,
                    isPlaying: playing,
                    isScrubbing: false,
                    freezePlatter: reduceMotion,
                    onScrubDelta: handleScrubDelta,
                    onScrubEnd: handleScrubEnd,
                    onStepSeek: handleStepSeek
                )
            }
        }
        .onReceive(progress.$currentTimeSeconds) { time in
            guard visible, scrubPreviewSeconds == nil else { return }
            if reduceMotion && playing {
                let now = ProcessInfo.processInfo.systemUptime
                let discontinuity = time < seconds || abs(time - seconds) > max(1, rate) + 0.5
                guard discontinuity || now - lastCounterUpdate >= 1 else { return }
                lastCounterUpdate = now
            }
            seconds = time
            anchor = Date()
        }
        .onReceive(progress.$durationSeconds) { next in
            length = next > 0 ? next : (track?.effectiveDurationSeconds ?? 0)
        }
        .onChange(of: [visible, playing, reduceMotion], initial: true) { _, _ in
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : (track?.effectiveDurationSeconds ?? 0)
            anchor = Date()
        }
        .onChange(of: track?.id) { _, _ in
            scrubPreviewSeconds = nil
            lastCounterUpdate = -Double.infinity
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : (track?.effectiveDurationSeconds ?? 0)
            anchor = Date()
        }
    }

    private func handleScrubDelta(_ angularDeltaRadians: Double) {
        let duration = displayedDuration
        guard duration > 0 else { return }
        let base = scrubPreviewSeconds ?? seconds
        let target = JogDiscGeometry.seekTarget(
            currentSeconds: base,
            durationSeconds: duration,
            angularDeltaRadians: angularDeltaRadians
        )
        scrubPreviewSeconds = target
        seconds = target
        anchor = Date()
        onSeek?(target)
    }

    private func handleScrubEnd() {
        if let finalSeconds = scrubPreviewSeconds {
            seconds = finalSeconds
            anchor = Date()
            onSeek?(finalSeconds)
        }
        scrubPreviewSeconds = nil
    }

    private func handleStepSeek(_ deltaSeconds: Double) {
        let duration = displayedDuration
        guard duration > 0 else { return }
        let target = min(duration, max(0, seconds + deltaSeconds))
        seconds = target
        anchor = Date()
        onSeek?(target)
    }
}

private struct JogDiscChassis: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    let geometry: JogDiscGeometry
    let track: Track?
    let shortTermLUFS: Float?
    let isPlaying: Bool
    let isScrubbing: Bool
    let freezePlatter: Bool
    let onScrubDelta: (Double) -> Void
    let onScrubEnd: () -> Void
    let onStepSeek: (Double) -> Void

    @State private var lastDragAngle: Double?
    @State private var lastDragOffset: CGPoint?

    private var isDark: Bool { colorScheme == .dark }

    private var trackNumberAndTitle: String {
        guard let track else { return "00 · READY" }
        let prefix = track.trackNumber.map { String(format: "%02d · ", $0) } ?? ""
        return (prefix + track.displayTitle).uppercased()
    }

    private var formatSpecText: String {
        guard let track else { return "" }
        var parts: [String] = []
        if !track.format.displayName.isEmpty { parts.append(track.format.displayName) }
        if track.format.isDSD {
            let rate = SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: true)
            if !rate.isEmpty { parts.append(rate) }
        } else if track.sampleRate > 0 {
            let khz = Double(track.sampleRate) / 1000.0
            let rateStr = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : shownNumber("%.1f", khz)
            parts.append(track.storedBitDepth.map { "\($0)/\(rateStr)k" } ?? "\(rateStr)k")
        }
        return parts.joined(separator: " ")
    }

    private var lufsStripText: String {
        if let s = shortTermLUFS, s.isFinite, s > -69.5 {
            return shownNumber("%+.1f LUFS-S", s).replacingOccurrences(of: "-", with: "−")
        }
        return "33.3 RPM"
    }

    // Logical canvas coordinate space: 420 × 420 square anodized chassis
    private static let logicalSize: CGFloat = 420
    private static let platterCenter = CGPoint(x: 210, y: 244)
    private static let platterRadius: CGFloat = 136

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let scale = max(0.01, side / Self.logicalSize)
            let originX = (geo.size.width - side) * 0.5
            let originY = (geo.size.height - side) * 0.5
            let platterCenterInView = CGPoint(
                x: originX + Self.platterCenter.x * scale,
                y: originY + Self.platterCenter.y * scale
            )

            Canvas { context, size in
                guard size.width > 16, size.height > 16 else { return }
                let canvasSide = min(size.width, size.height)
                let s = canvasSide / Self.logicalSize
                let pixel = 1.0 / (max(1.0, displayScale) * s)
                let ox = (size.width - canvasSide) * 0.5
                let oy = (size.height - canvasSide) * 0.5
                context.translateBy(x: ox, y: oy)
                context.scaleBy(x: s, y: s)

                drawChassis(&context, pixel: pixel)
                drawTechnicalDisplayStrip(&context, pixel: pixel)
                drawJogPlatter(&context, pixel: pixel)
                drawCornerFasteners(&context, pixel: pixel)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let dx = Double(value.location.x - platterCenterInView.x)
                        let dy = Double(value.location.y - platterCenterInView.y)
                        let deadzone = Double(14 * scale)
                        // Ignore micro-jitter right at the spindle center and clear the previous anchor
                        // so crossing through the spindle (even between fast sampled events) never causes a ~180° seek jump.
                        guard hypot(dx, dy) > deadzone else {
                            lastDragAngle = nil
                            lastDragOffset = nil
                            return
                        }
                        let angle = atan2(dy, dx)
                        if let previous = lastDragAngle, let prevOffset = lastDragOffset {
                            if !JogDiscGeometry.segmentCrossesDeadzone(
                                fromX: Double(prevOffset.x),
                                fromY: Double(prevOffset.y),
                                toX: dx,
                                toY: dy,
                                deadzoneRadius: deadzone
                            ) {
                                var delta = angle - previous
                                if delta > .pi { delta -= 2.0 * .pi }
                                if delta < -.pi { delta += 2.0 * .pi }
                                if abs(delta) > 0.0005 {
                                    onScrubDelta(delta)
                                }
                            }
                        }
                        lastDragAngle = angle
                        lastDragOffset = CGPoint(x: dx, y: dy)
                    }
                    .onEnded { _ in
                        lastDragAngle = nil
                        lastDragOffset = nil
                        onScrubEnd()
                    }
            )
        }
        .aspectRatio(1.0, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(localized: "Machined aluminum jog disc, \(track?.displayTitle ?? String(localized: "Ready")), \(formatSpecText)")))
        .accessibilityValue(Text(verbatim: String(localized: "\(geometry.counterText), \(Int((geometry.progressFraction * 100).rounded())) percent")))
        .accessibilityAdjustableAction { direction in
            onStepSeek(direction == .increment ? 5.0 : -5.0)
        }
    }

    // MARK: - Anodized Square Chassis

    private func drawChassis(_ context: inout GraphicsContext, pixel: CGFloat) {
        let bodyRect = CGRect(x: 4, y: 4, width: 412, height: 412)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 20)

        let topColor = isDark
            ? Color(red: 0.118, green: 0.126, blue: 0.140)
            : Color(red: 0.918, green: 0.922, blue: 0.930)
        let bottomColor = isDark
            ? Color(red: 0.092, green: 0.098, blue: 0.110) // #1A1C1F region
            : Color(red: 0.875, green: 0.880, blue: 0.892) // #E6E7E9 region

        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [topColor, bottomColor]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 420, y: 420)
            )
        )

        // Precision machined outer chamfer bevel
        let rimHighlight = isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.75)
        let rimShadow = isDark ? Color.black.opacity(0.65) : Color.black.opacity(0.18)
        context.stroke(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [rimHighlight, rimShadow]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 420, y: 420)
            ),
            lineWidth: max(1.2, pixel * 1.6)
        )

        // Subtle inner CNC step hairline
        let innerStep = Path(roundedRect: bodyRect.insetBy(dx: 7, dy: 7), cornerRadius: 15)
        context.stroke(
            innerStep,
            with: .color(isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.06)),
            lineWidth: pixel
        )

        // Legible engraved model serial mark along bottom-left & right chamfer (>= 4.5:1 contrast)
        let markColor = isDark ? Color.white.opacity(0.64) : Color.black.opacity(0.66)
        context.draw(
            Text("SK-07 · MACHINED DISC")
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .tracking(0.9)
                .foregroundColor(markColor),
            at: CGPoint(x: 44, y: 398),
            anchor: .leading
        )
        context.draw(
            Text(isScrubbing ? "SCRUB ACTIVE" : "DRAG PLATTER TO SCRUB")
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .tracking(0.5)
                .foregroundColor(isScrubbing ? Color(red: 0.96, green: 0.42, blue: 0.24) : markColor),
            at: CGPoint(x: 376, y: 398),
            anchor: .trailing
        )
    }

    // MARK: - Top Technical OLED Display Strip (TRACK · FORMAT · LUFS-S · COUNTER)

    private func drawTechnicalDisplayStrip(_ context: inout GraphicsContext, pixel: CGFloat) {
        let stripRect = CGRect(x: 42, y: 24, width: 336, height: 50)
        let stripPath = Path(roundedRect: stripRect, cornerRadius: 6)

        // Recessed matte dark OLED bezel
        let bezelPath = Path(roundedRect: stripRect.insetBy(dx: -2, dy: -2), cornerRadius: 7.5)
        context.fill(bezelPath, with: .color(isDark ? Color.black.opacity(0.55) : Color.black.opacity(0.16)))
        context.fill(stripPath, with: .color(Color(red: 0.048, green: 0.054, blue: 0.064)))
        context.stroke(stripPath, with: .color(Color.white.opacity(0.14)), lineWidth: pixel)

        // Subtle vermilion status indicator LED
        let ledColor = isScrubbing
            ? Color(red: 1.0, green: 0.72, blue: 0.22)
            : (isPlaying ? Color(red: 0.91, green: 0.33, blue: 0.16) : Color.white.opacity(0.28))
        let ledRect = CGRect(x: 54, y: 35, width: 6, height: 6)
        context.fill(Path(ellipseIn: ledRect), with: .color(ledColor))

        // Upper row: Track title (truncated cleanly) + Format badge
        let truncatedTitle = trackNumberAndTitle.count > 26
            ? String(trackNumberAndTitle.prefix(25)) + "…"
            : trackNumberAndTitle
        context.draw(
            Text(verbatim: truncatedTitle)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(red: 0.93, green: 0.94, blue: 0.96)),
            at: CGPoint(x: 66, y: 38),
            anchor: .leading
        )
        context.draw(
            Text(verbatim: formatSpecText)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundColor(Color(red: 0.62, green: 0.66, blue: 0.72)),
            at: CGPoint(x: 366, y: 38),
            anchor: .trailing
        )

        // Divider hairline inside display
        var divider = Path()
        divider.move(to: CGPoint(x: 52, y: 48))
        divider.addLine(to: CGPoint(x: 368, y: 48))
        context.stroke(divider, with: .color(Color.white.opacity(0.10)), lineWidth: pixel)

        // Lower row: LUFS-S (or RPM) left + high-precision MM:SS.d counter right
        context.draw(
            Text(verbatim: lufsStripText)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(Color(red: 0.91, green: 0.44, blue: 0.24)),
            at: CGPoint(x: 54, y: 61),
            anchor: .leading
        )

        let totalStr = geometry.durationSeconds > 0 ? " / " + JogDiscGeometry.formatCounter(geometry.durationSeconds) : ""
        context.draw(
            Text(verbatim: geometry.counterText + totalStr)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(Color(red: 0.96, green: 0.97, blue: 0.98)),
            at: CGPoint(x: 366, y: 61),
            anchor: .trailing
        )
    }

    // MARK: - Machined Brushed-Aluminum Circular Jog Platter

    private func drawJogPlatter(_ context: inout GraphicsContext, pixel: CGFloat) {
        let center = Self.platterCenter
        let r = Self.platterRadius

        // 1. Etched 60-tick radial perimeter scale & progress collar outside platter
        let collarRadius = r + 14.0
        for i in 0..<60 {
            let theta = Double(i) * (2.0 * .pi / 60.0) - .pi * 0.5
            let isMajor = i.isMultiple(of: 5)
            let innerR = collarRadius - (isMajor ? 5.5 : 3.0)
            let outerR = collarRadius
            let cosT = CGFloat(cos(theta))
            let sinT = CGFloat(sin(theta))
            var tick = Path()
            tick.move(to: CGPoint(x: center.x + cosT * innerR, y: center.y + sinT * innerR))
            tick.addLine(to: CGPoint(x: center.x + cosT * outerR, y: center.y + sinT * outerR))
            let tickColor = isDark
                ? Color.white.opacity(isMajor ? 0.28 : 0.12)
                : Color.black.opacity(isMajor ? 0.30 : 0.14)
            context.stroke(tick, with: .color(tickColor), lineWidth: isMajor ? 1.1 : pixel)
        }

        // Recessed perimeter track arc (360°)
        let arcRadius = r + 6.5
        let fullRing = Path(ellipseIn: CGRect(x: center.x - arcRadius, y: center.y - arcRadius, width: arcRadius * 2, height: arcRadius * 2))
        context.stroke(
            fullRing,
            with: .color(isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.11)),
            lineWidth: 2.6
        )

        // Etched progress arc (0° -> 360° * progressFraction, starting at 12 o'clock)
        if geometry.progressFraction > 0.001 {
            var progressArc = Path()
            let endDeg = -90.0 + 360.0 * geometry.progressFraction
            progressArc.addArc(
                center: center,
                radius: arcRadius,
                startAngle: .degrees(-90),
                endAngle: .degrees(endDeg),
                clockwise: false
            )
            let accentOrange = Color(red: 0.91, green: 0.33, blue: 0.16)
            context.stroke(
                progressArc,
                with: .color(isScrubbing ? Color(red: 1.0, green: 0.45, blue: 0.20) : accentOrange),
                style: StrokeStyle(lineWidth: isScrubbing ? 3.4 : 2.8, lineCap: .round)
            )
        }

        // 2. Recessed platter well shadow
        let wellRadius = r + 3.0
        let wellPath = Path(ellipseIn: CGRect(x: center.x - wellRadius, y: center.y - wellRadius, width: wellRadius * 2, height: wellRadius * 2))
        context.fill(wellPath, with: .color(Color.black.opacity(isDark ? 0.72 : 0.32)))

        // 3. Machined brushed-aluminum platter body
        let platterRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let platterPath = Path(ellipseIn: platterRect)

        // Base brushed silver-aluminum gradient
        let aluBase = Gradient(colors: [
            Color(red: 0.875, green: 0.882, blue: 0.896),
            Color(red: 0.765, green: 0.776, blue: 0.794),
            Color(red: 0.840, green: 0.848, blue: 0.862),
            Color(red: 0.710, green: 0.722, blue: 0.742)
        ])
        context.fill(
            platterPath,
            with: .linearGradient(
                aluBase,
                startPoint: CGPoint(x: center.x - r, y: center.y - r),
                endPoint: CGPoint(x: center.x + r, y: center.y + r)
            )
        )

        // Anisotropic conical metallic sheen sweep (subtle machined brushed luster)
        let sheenAngle: Angle = .radians(freezePlatter ? -0.45 : geometry.dimpleAngleRadians * 0.15 - 0.45)
        let conicSheen = Gradient(colors: [
            Color.white.opacity(0.28),
            Color.black.opacity(0.08),
            Color.white.opacity(0.22),
            Color.black.opacity(0.12),
            Color.white.opacity(0.28)
        ])
        context.fill(
            platterPath,
            with: .conicGradient(conicSheen, center: center, angle: sheenAngle)
        )

        // Fine concentric CNC lathe grooves
        context.drawLayer { layer in
            layer.clip(to: platterPath)
            var grooveR: CGFloat = 34.0
            var idx = 0
            while grooveR < r - 3.5 {
                let ring = Path(ellipseIn: CGRect(
                    x: center.x - grooveR,
                    y: center.y - grooveR,
                    width: grooveR * 2,
                    height: grooveR * 2
                ))
                let color = idx.isMultiple(of: 2)
                    ? Color.black.opacity(0.065)
                    : Color.white.opacity(0.11)
                layer.stroke(ring, with: .color(color), lineWidth: pixel * 0.9)
                grooveR += 3.6
                idx += 1
            }

            // Subtle radial index hairline aligned with finger dimple
            let angle = (freezePlatter ? -Double.pi / 3.0 : geometry.dimpleAngleRadians - Double.pi * 0.5)
            let cosA = CGFloat(cos(angle))
            let sinA = CGFloat(sin(angle))
            var indexLine = Path()
            indexLine.move(to: CGPoint(x: center.x + cosA * 32.0, y: center.y + sinA * 32.0))
            indexLine.addLine(to: CGPoint(x: center.x + cosA * (r - 4.0), y: center.y + sinA * (r - 4.0)))
            layer.stroke(indexLine, with: .color(Color.black.opacity(0.12)), lineWidth: pixel)
        }

        // Precision machined beveled platter rim
        context.stroke(
            platterPath,
            with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.85), Color.black.opacity(0.45)]),
                startPoint: CGPoint(x: center.x - r, y: center.y - r),
                endPoint: CGPoint(x: center.x + r, y: center.y + r)
            ),
            lineWidth: 2.0
        )

        // 4. Recessed tactile CNC finger-dimple crater orbiting at dimpleAngleRadians
        let dimpleOrbit: CGFloat = r * 0.62
        let dimpleAngle = freezePlatter ? (-Double.pi / 3.0) : (geometry.dimpleAngleRadians - Double.pi * 0.5)
        let dimpleCenter = CGPoint(
            x: center.x + CGFloat(cos(dimpleAngle)) * dimpleOrbit,
            y: center.y + CGFloat(sin(dimpleAngle)) * dimpleOrbit
        )
        let dimpleR: CGFloat = 22.0
        let dimpleRect = CGRect(x: dimpleCenter.x - dimpleR, y: dimpleCenter.y - dimpleR, width: dimpleR * 2, height: dimpleR * 2)
        let dimplePath = Path(ellipseIn: dimpleRect)

        // Inverted light direction for concave machined dimple (dark upper-left wall, bright lower-right catchlight)
        let craterGradient = Gradient(colors: [
            Color(red: 0.44, green: 0.46, blue: 0.49),
            Color(red: 0.66, green: 0.68, blue: 0.71),
            Color(red: 0.87, green: 0.88, blue: 0.90)
        ])
        context.fill(
            dimplePath,
            with: .linearGradient(
                craterGradient,
                startPoint: CGPoint(x: dimpleCenter.x - dimpleR, y: dimpleCenter.y - dimpleR),
                endPoint: CGPoint(x: dimpleCenter.x + dimpleR, y: dimpleCenter.y + dimpleR)
            )
        )
        // Subtle radial concentric dimple floor shadow
        context.fill(
            dimplePath,
            with: .radialGradient(
                Gradient(colors: [Color.black.opacity(0.14), Color.clear]),
                center: CGPoint(x: dimpleCenter.x - 4, y: dimpleCenter.y - 4),
                startRadius: 2,
                endRadius: dimpleR
            )
        )
        context.stroke(
            dimplePath,
            with: .linearGradient(
                Gradient(colors: [Color.black.opacity(0.42), Color.white.opacity(0.75)]),
                startPoint: CGPoint(x: dimpleCenter.x - dimpleR, y: dimpleCenter.y - dimpleR),
                endPoint: CGPoint(x: dimpleCenter.x + dimpleR, y: dimpleCenter.y + dimpleR)
            ),
            lineWidth: 1.3
        )

        // Tiny vermilion tactile center pip inside the finger dimple
        let pipRect = CGRect(x: dimpleCenter.x - 2.0, y: dimpleCenter.y - 2.0, width: 4.0, height: 4.0)
        context.fill(Path(ellipseIn: pipRect), with: .color(Color(red: 0.91, green: 0.33, blue: 0.16).opacity(0.85)))

        // 5. Machined circular central spindle cap
        let hubOuterR: CGFloat = 29.0
        let hubOuter = Path(ellipseIn: CGRect(x: center.x - hubOuterR, y: center.y - hubOuterR, width: hubOuterR * 2, height: hubOuterR * 2))
        context.fill(
            hubOuter,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.22, green: 0.24, blue: 0.27), Color(red: 0.10, green: 0.11, blue: 0.13)]),
                startPoint: CGPoint(x: center.x - hubOuterR, y: center.y - hubOuterR),
                endPoint: CGPoint(x: center.x + hubOuterR, y: center.y + hubOuterR)
            )
        )
        context.stroke(hubOuter, with: .color(Color.white.opacity(0.32)), lineWidth: 1.0)

        let hubCapR: CGFloat = 17.0
        let hubCap = Path(ellipseIn: CGRect(x: center.x - hubCapR, y: center.y - hubCapR, width: hubCapR * 2, height: hubCapR * 2))
        context.fill(
            hubCap,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.88, green: 0.89, blue: 0.91), Color(red: 0.65, green: 0.67, blue: 0.70)]),
                startPoint: CGPoint(x: center.x - hubCapR, y: center.y - hubCapR),
                endPoint: CGPoint(x: center.x + hubCapR, y: center.y + hubCapR)
            )
        )
        context.stroke(hubCap, with: .color(Color.black.opacity(0.35)), lineWidth: pixel)

        // Precision center spindle pin
        let pinR: CGFloat = 4.2
        let pin = Path(ellipseIn: CGRect(x: center.x - pinR, y: center.y - pinR, width: pinR * 2, height: pinR * 2))
        context.fill(pin, with: .color(Color(red: 0.14, green: 0.15, blue: 0.17)))
        context.stroke(pin, with: .color(Color.white.opacity(0.45)), lineWidth: pixel)
    }

    // MARK: - 4 Chamfered Corner Micro-Fasteners

    private func drawCornerFasteners(_ context: inout GraphicsContext, pixel: CGFloat) {
        let positions: [CGPoint] = [
            CGPoint(x: 24, y: 24),
            CGPoint(x: 396, y: 24),
            CGPoint(x: 24, y: 396),
            CGPoint(x: 396, y: 396)
        ]
        for (idx, pt) in positions.enumerated() {
            let r: CGFloat = 5.4
            let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            let head = Path(ellipseIn: rect)
            let screwFill = isDark
                ? Color(red: 0.23, green: 0.245, blue: 0.265)
                : Color(red: 0.74, green: 0.755, blue: 0.775)
            context.fill(head, with: .color(screwFill))
            context.stroke(head, with: .color(Color.black.opacity(isDark ? 0.72 : 0.34)), lineWidth: pixel)

            let angle = Double(idx) * 0.78 + 0.35
            let dx = CGFloat(cos(angle)) * 3.5
            let dy = CGFloat(sin(angle)) * 3.5
            var slot = Path()
            slot.move(to: CGPoint(x: pt.x - dx, y: pt.y - dy))
            slot.addLine(to: CGPoint(x: pt.x + dx, y: pt.y + dy))
            context.stroke(slot, with: .color(Color.black.opacity(isDark ? 0.78 : 0.48)), lineWidth: 1.2)
        }
    }
}
