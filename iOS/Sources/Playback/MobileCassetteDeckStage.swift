import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Physical Compact Cassette Deck stage driven deterministically by `CassetteDeckGeometry`.
/// Matches `MobileOpenReelStage`'s clock interpolation pattern and respects `accessibilityReduceMotion`.
struct MobileCassetteDeckStage: View {
    let controller: MobilePlaybackController?
    var programSeconds: Double? = nil
    var isCovered: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Group {
            if let controller {
                CassetteClockStage(
                    controller: controller,
                    clock: controller.clock,
                    sessionController: controller.albumSessionController,
                    programSeconds: programSeconds,
                    active: phase == .active && !isCovered,
                    metersEnabled: studio.value.meters && !isCovered,
                    reduced: reduceMotion
                )
            } else {
                CassetteShellView(
                    track: nil,
                    time: 0,
                    duration: 240,
                    programSeconds: programSeconds,
                    sessionSide: nil,
                    sessionDesignation: nil,
                    sessionSideLabel: nil,
                    phaseCorrelation: 0,
                    reduced: true
                )
            }
        }
        .aspectRatio(500.0 / 318.0, contentMode: .fit)
    }
}

private struct CassetteClockStage: View {
    @ObservedObject var controller: MobilePlaybackController
    @ObservedObject var clock: MobilePlaybackClock
    @ObservedObject var sessionController: MobileAlbumSessionController
    let programSeconds: Double?
    let active: Bool
    let metersEnabled: Bool
    let reduced: Bool
    @State private var origin = Date()

    var body: some View {
        let time = clock.currentTime
        let duration = max(clock.duration, controller.currentTrack?.effectiveDurationSeconds ?? 0)
        let running = controller.isPlaying && active
        let sessionSide = sessionController.cassetteSideOverride
        let sessionDesignation = sessionController.cassetteDesignationOverride
        let sessionSideLabel = sessionController.sessionSideLabel
        let effectiveProgram = sessionController.currentSide?.totalDurationSeconds ?? programSeconds

        MobileTelemetryDisplay(controller: controller, isCovered: !metersEnabled) { frame in
            Group {
                if running && !reduced && duration > 0 {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        let delta = min(0.15, max(0, context.date.timeIntervalSince(origin)))
                        let liveTime = min(duration, time + delta * controller.playbackRate)
                        CassetteShellView(
                            track: controller.currentTrack,
                            time: liveTime,
                            duration: duration,
                            programSeconds: effectiveProgram,
                            sessionSide: sessionSide,
                            sessionDesignation: sessionDesignation,
                            sessionSideLabel: sessionSideLabel,
                            phaseCorrelation: frame.isAvailable ? frame.phaseCorrelation : 0,
                            reduced: false
                        )
                    }
                } else {
                    CassetteShellView(
                        track: controller.currentTrack,
                        time: reduced && running ? floor(time) : time,
                        duration: duration,
                        programSeconds: effectiveProgram,
                        sessionSide: sessionSide,
                        sessionDesignation: sessionDesignation,
                        sessionSideLabel: sessionSideLabel,
                        phaseCorrelation: frame.isAvailable && controller.isPlaying ? frame.phaseCorrelation : 0,
                        reduced: reduced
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

private struct CassetteShellView: View, Equatable {
    let track: Track?
    let time: Double
    let duration: Double
    let programSeconds: Double?
    let sessionSide: CassetteSide?
    let sessionDesignation: CassetteDesignation?
    let sessionSideLabel: String?
    let phaseCorrelation: Float
    let reduced: Bool

    @Environment(\.displayScale) private var scale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track?.id == rhs.track?.id
            && lhs.track?.format == rhs.track?.format
            && lhs.track?.bitDepth == rhs.track?.bitDepth
            && lhs.track?.sampleRate == rhs.track?.sampleRate
            && lhs.track?.discNumber == rhs.track?.discNumber
            && lhs.time == rhs.time
            && lhs.duration == rhs.duration
            && lhs.programSeconds == rhs.programSeconds
            && lhs.sessionSide == rhs.sessionSide
            && lhs.sessionDesignation == rhs.sessionDesignation
            && lhs.sessionSideLabel == rhs.sessionSideLabel
            && lhs.phaseCorrelation == rhs.phaseCorrelation
            && lhs.reduced == rhs.reduced
    }

    private var geometry: CassetteDeckGeometry {
        if let track {
            let effectiveDuration = duration > 0 ? duration : track.durationSeconds
            let side = sessionSide ?? CassetteSide.forDisc(track.discNumber)
            let program = programSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? effectiveDuration
            let designation = sessionDesignation ?? CassetteDesignation.forProgram(seconds: program)
            return CassetteDeckGeometry(
                tapeType: CassetteTapeType.classify(track: track),
                side: side,
                designation: designation,
                elapsedSeconds: time,
                durationSeconds: effectiveDuration
            )
        }
        return CassetteDeckGeometry(
            tapeType: .typeIIChrome,
            side: sessionSide ?? .a,
            designation: sessionDesignation ?? .c90,
            elapsedSeconds: time,
            durationSeconds: duration
        )
    }

    private var formatSpecText: String {
        guard let track else { return "FLAC · 16-bit · 44.1 kHz" }
        var parts = [track.format.displayName]
        if let bitDepth = track.storedBitDepth { parts.append("\(bitDepth)-bit") }
        if track.sampleRate > 0 {
            parts.append(MobileDesignTokens.formatSampleRate(hz: track.sampleRate))
        }
        return parts.joined(separator: " · ")
    }

    private var titleText: String {
        guard let track else { return String(localized: "SonoKeep Reference Cassette") }
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        return album.isEmpty ? track.displayTitle : album
    }

    private var subtitleText: String {
        guard let track else { return String(localized: "High-Bias Master") }
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        return "\(artist) · \(track.displayTitle)"
    }

    var body: some View {
        let g = geometry
        let palette = CassettePalette.of(g.tapeType)

        GeometryReader { geo in
            let unit = max(0.01, geo.size.width / 500.0)
            let pixel = 1.0 / max(0.01, scale * unit)

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.scaleBy(x: unit, y: unit)
                    CassetteDrawing.draw(
                        &ctx,
                        geometry: g,
                        palette: palette,
                        phaseCorrelation: phaseCorrelation,
                        reduced: reduced,
                        pixel: pixel
                    )
                }

                // Printed label typography overlay
                labelOverlay(geometry: g, palette: palette, unit: unit)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cassette Deck, \(g.tapeLabel)")
        .accessibilityValue(
            [titleText, sessionSideLabel, g.runtimeLabel, formatSpecText]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
    }

    @ViewBuilder
    private func labelOverlay(geometry g: CassetteDeckGeometry, palette: CassettePalette, unit: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Top index bar inside label plate (x: 46...454, y: 34...102)
            HStack(alignment: .center, spacing: 10 * unit) {
                Text(g.side.letter)
                    .id(g.side.letter)
                    .font(.system(size: 16 * unit, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.sideText)
                    .frame(width: 26 * unit, height: 26 * unit)
                    .background(palette.sideBadge, in: RoundedRectangle(cornerRadius: 4 * unit))
                    .transition(.opacity)
                    .animation(reduced ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1.0), value: g.side.letter)

                VStack(alignment: .leading, spacing: 2 * unit) {
                    Text(titleText)
                        .font(.system(size: 13.5 * unit, weight: .semibold))
                        .foregroundStyle(palette.labelInk)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 10.5 * unit, weight: .regular))
                        .foregroundStyle(palette.labelSecondaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2 * unit) {
                    Text(g.designation.label)
                        .font(.system(size: 13 * unit, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.labelInk)
                    Text("\(g.tapeType.shellLabel) · \(g.tapeType.equalizationLabel)")
                        .font(.system(size: 9 * unit, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.foilText)
                }
            }
            .padding(.horizontal, 48 * unit)
            .padding(.top, 38 * unit)

            Spacer(minLength: 0)

            // Bottom label strip below smoked window (y: 196...226)
            HStack(spacing: 8 * unit) {
                Text(sessionSideLabel ?? formatSpecText)
                    .font(.system(size: 9.5 * unit, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.stripeInk)
                    .lineLimit(1)
                Spacer(minLength: 4 * unit)
                Text(g.runtimeLabel)
                    .font(.system(size: 9.5 * unit, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.stripeInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 48 * unit)
            .padding(.bottom, 94 * unit)
        }
        .frame(width: 500 * unit, height: 318 * unit, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct CassettePalette {
    let shellFill: Color
    let shellEdge: Color
    let shellHighlight: Color
    let bridgeFill: Color
    let labelFill: Color
    let labelInk: Color
    let labelSecondaryInk: Color
    let foilColor: Color
    let foilText: Color
    let stripeFill: Color
    let stripeInk: Color
    let sideBadge: Color
    let sideText: Color
    let screwMetal: Color
    let oxidePack: Color
    let hubSpool: Color
    let hubMark: Color

    // Read from their hex codes once, not sixty times a second.
    private static let metal = CassettePalette(tapeType: .typeIVMetal)
    private static let chrome = CassettePalette(tapeType: .typeIIChrome)
    private static let normal = CassettePalette(tapeType: .typeINormal)

    static func of(_ tapeType: CassetteTapeType) -> CassettePalette {
        switch tapeType {
        case .typeIVMetal: return metal
        case .typeIIChrome: return chrome
        case .typeINormal: return normal
        }
    }

    private init(tapeType: CassetteTapeType) {
        screwMetal = StudioSRGB(hex: "#9EA3A8")?.color ?? .gray
        oxidePack = StudioSRGB(hex: "#2B201B")?.color ?? .brown
        hubSpool = StudioSRGB(hex: "#EAE7DF")?.color ?? .white
        hubMark = StudioSRGB(hex: "#C93D28")?.color ?? .red

        switch tapeType {
        case .typeIVMetal:
            shellFill = StudioSRGB(hex: "#181A1D")?.color ?? .black
            shellEdge = StudioSRGB(hex: "#0D0E10")?.color ?? .black
            shellHighlight = Color.white.opacity(0.14)
            bridgeFill = StudioSRGB(hex: "#121417")?.color ?? .black
            labelFill = StudioSRGB(hex: "#202328")?.color ?? .black
            labelInk = StudioSRGB(hex: "#F4EFE4")?.color ?? .white
            labelSecondaryInk = StudioSRGB(hex: "#B5B2A8")?.color ?? .gray
            foilColor = StudioSRGB(hex: "#D5B467")?.color ?? .yellow
            foilText = StudioSRGB(hex: "#E4C77E")?.color ?? .yellow
            stripeFill = StudioSRGB(hex: "#D5B467")?.color ?? .yellow
            stripeInk = StudioSRGB(hex: "#151514")?.color ?? .black
            sideBadge = StudioSRGB(hex: "#D5B467")?.color ?? .yellow
            sideText = StudioSRGB(hex: "#151514")?.color ?? .black

        case .typeIIChrome:
            shellFill = StudioSRGB(hex: "#1E2228")?.color ?? .black
            shellEdge = StudioSRGB(hex: "#101317")?.color ?? .black
            shellHighlight = Color.white.opacity(0.14)
            bridgeFill = StudioSRGB(hex: "#161A1F")?.color ?? .black
            labelFill = StudioSRGB(hex: "#2A3038")?.color ?? .gray
            labelInk = StudioSRGB(hex: "#F4F4F1")?.color ?? .white
            labelSecondaryInk = StudioSRGB(hex: "#B6BDC6")?.color ?? .gray
            foilColor = StudioSRGB(hex: "#C9422B")?.color ?? .red
            foilText = StudioSRGB(hex: "#F27B66")?.color ?? .red
            stripeFill = StudioSRGB(hex: "#C9422B")?.color ?? .red
            stripeInk = .white
            sideBadge = StudioSRGB(hex: "#C9422B")?.color ?? .red
            sideText = .white

        case .typeINormal:
            shellFill = StudioSRGB(hex: "#282623")?.color ?? .black
            shellEdge = StudioSRGB(hex: "#161412")?.color ?? .black
            shellHighlight = Color.white.opacity(0.12)
            bridgeFill = StudioSRGB(hex: "#1E1C1A")?.color ?? .black
            labelFill = StudioSRGB(hex: "#F2ECE0")?.color ?? .white
            labelInk = StudioSRGB(hex: "#1B1B19")?.color ?? .black
            labelSecondaryInk = StudioSRGB(hex: "#52504B")?.color ?? .gray
            foilColor = StudioSRGB(hex: "#1E56A0")?.color ?? .blue
            foilText = StudioSRGB(hex: "#1E56A0")?.color ?? .blue
            stripeFill = StudioSRGB(hex: "#1E56A0")?.color ?? .blue
            stripeInk = .white
            sideBadge = StudioSRGB(hex: "#1E56A0")?.color ?? .blue
            sideText = .white
        }
    }
}

private enum CassetteDrawing {
    static let supplyCenter = CGPoint(x: 164, y: 150)
    static let takeupCenter = CGPoint(x: 336, y: 150)
    static let windowRect = CGRect(x: 120, y: 108, width: 260, height: 84)
    private static let windowFill = StudioSRGB(hex: "#0B0D10")?.color ?? .black
    private static let ribbonOxide = StudioSRGB(hex: "#4A352A")?.color ?? .brown
    private static let boreFill = StudioSRGB(hex: "#0D0F12")?.color ?? .black
    private static let ledLeft = StudioSRGB(hex: "#FF6E54")?.color ?? .red
    private static let ledCenter = StudioSRGB(hex: "#D8D6CE")?.color ?? .white
    private static let ledRight = StudioSRGB(hex: "#4CE89C")?.color ?? .green

    static func draw(
        _ ctx: inout GraphicsContext,
        geometry g: CassetteDeckGeometry,
        palette p: CassettePalette,
        phaseCorrelation: Float,
        reduced: Bool,
        pixel: CGFloat
    ) {
        // 1. Outer cassette shell (500 x 318)
        let shellRect = CGRect(x: 2, y: 2, width: 496, height: 314)
        let shellPath = Path(roundedRect: shellRect, cornerRadius: 16)
        ctx.fill(shellPath, with: .color(p.shellFill))
        ctx.stroke(shellPath, with: .color(p.shellEdge), lineWidth: 2)
        ctx.stroke(
            Path(roundedRect: shellRect.insetBy(dx: 2, dy: 2), cornerRadius: 14),
            with: .color(p.shellHighlight),
            lineWidth: pixel
        )

        // 2. Corner micro-screws
        for pt in [
            CGPoint(x: 22, y: 22),
            CGPoint(x: 478, y: 22),
            CGPoint(x: 22, y: 296),
            CGPoint(x: 478, y: 296)
        ] {
            drawScrew(&ctx, center: pt, metal: p.screwMetal, recess: p.shellEdge)
        }

        // 3. Tactile paper / foil label plate
        let labelRect = CGRect(x: 34, y: 26, width: 432, height: 204)
        let labelPath = Path(roundedRect: labelRect, cornerRadius: 8)
        ctx.fill(labelPath, with: .color(p.labelFill))
        ctx.stroke(labelPath, with: .color(p.shellEdge.opacity(0.65)), lineWidth: pixel)

        // Top hairline rule under title block
        var rule = Path()
        rule.move(to: CGPoint(x: 46, y: 92))
        rule.addLine(to: CGPoint(x: 454, y: 92))
        ctx.stroke(rule, with: .color(p.foilColor.opacity(0.65)), lineWidth: 1.2)

        // Foil accent stripe across lower label edge
        let stripeRect = CGRect(x: 34, y: 202, width: 432, height: 28)
        let stripePath = Path(
            roundedRect: stripeRect,
            cornerRadii: RectangleCornerRadii(topLeading: 0, bottomLeading: 8, bottomTrailing: 8, topTrailing: 0)
        )
        ctx.fill(stripePath, with: .color(p.stripeFill))

        // Metallic foil hairline above stripe
        var foilLine = Path()
        foilLine.move(to: CGPoint(x: 34, y: 199))
        foilLine.addLine(to: CGPoint(x: 466, y: 199))
        ctx.stroke(foilLine, with: .color(p.foilColor), lineWidth: 1.5)

        // 4. Smoked central tape window (recessed)
        let winPath = Path(roundedRect: windowRect, cornerRadius: 10)
        ctx.fill(winPath, with: .color(windowFill))

        ctx.drawLayer { layer in
            layer.clip(to: winPath)
            drawTapePack(
                &layer,
                center: supplyCenter,
                radiusFraction: g.shell.supplyRadiusFraction,
                hubFraction: g.shell.hubRadiusFraction,
                oxide: p.oxidePack,
                pixel: pixel
            )
            drawTapePack(
                &layer,
                center: takeupCenter,
                radiusFraction: g.shell.takeupRadiusFraction,
                hubFraction: g.shell.hubRadiusFraction,
                oxide: p.oxidePack,
                pixel: pixel
            )

            // Center window gauge ticks (100 · 50 · 0)
            for frac in stride(from: 0.2, through: 0.8, by: 0.15) {
                let x = windowRect.minX + windowRect.width * frac
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: windowRect.minY + 2))
                tick.addLine(to: CGPoint(x: x, y: windowRect.minY + 9))
                layer.stroke(tick, with: .color(Color.white.opacity(0.28)), lineWidth: 0.9)
            }

            // Smoked window specular glass sheen
            var sheen = Path()
            sheen.move(to: CGPoint(x: windowRect.minX + 18, y: windowRect.minY))
            sheen.addLine(to: CGPoint(x: windowRect.minX + 58, y: windowRect.minY))
            sheen.addLine(to: CGPoint(x: windowRect.minX + 28, y: windowRect.maxY))
            sheen.addLine(to: CGPoint(x: windowRect.minX - 12, y: windowRect.maxY))
            sheen.closeSubpath()
            layer.fill(sheen, with: .color(Color.white.opacity(0.05)))
        }
        ctx.stroke(winPath, with: .color(Color.white.opacity(0.20)), lineWidth: 1.2)

        // 5. Spinning 6-tooth hubs
        let supplyAngle = reduced ? 0 : g.shell.supplySprocketAngle
        let takeupAngle = reduced ? 0 : g.shell.takeupSprocketAngle
        drawSprocketHub(&ctx, center: supplyCenter, angle: supplyAngle, spool: p.hubSpool, mark: p.hubMark, pixel: pixel)
        drawSprocketHub(&ctx, center: takeupCenter, angle: takeupAngle, spool: p.hubSpool, mark: p.hubMark, pixel: pixel)

        // 6. Trapezoidal lower head bridge
        var bridge = Path()
        bridge.move(to: CGPoint(x: 92, y: 316))
        bridge.addLine(to: CGPoint(x: 112, y: 244))
        bridge.addLine(to: CGPoint(x: 388, y: 244))
        bridge.addLine(to: CGPoint(x: 408, y: 316))
        bridge.closeSubpath()
        ctx.fill(bridge, with: .color(p.bridgeFill))
        ctx.stroke(bridge, with: .color(p.shellHighlight), lineWidth: 1)

        // Center screw on bridge
        drawScrew(&ctx, center: CGPoint(x: 250, y: 268), metal: p.screwMetal, recess: p.shellEdge)

        // Capstan & locator holes on lower bridge
        for (x, r) in [(136.0, 9.0), (176.0, 7.0), (324.0, 7.0), (364.0, 9.0)] {
            let hole = Path(ellipseIn: CGRect(x: x - r, y: 292 - r, width: r * 2, height: r * 2))
            ctx.fill(hole, with: .color(Color.black.opacity(0.85)))
            ctx.stroke(hole, with: .color(p.screwMetal.opacity(0.55)), lineWidth: 1)
        }

        // Subtle exposed oxide ribbon along bottom head window
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: 196, y: 306))
        ribbon.addLine(to: CGPoint(x: 304, y: 306))
        ctx.stroke(ribbon, with: .color(ribbonOxide), lineWidth: 3.5)

        // 7. Micro phase-correlation LED strip (between label and head bridge, y: 235)
        drawPhaseLEDs(&ctx, correlation: phaseCorrelation, y: 236)
    }

    private static func drawTapePack(
        _ ctx: inout GraphicsContext,
        center: CGPoint,
        radiusFraction: Double,
        hubFraction: Double,
        oxide: Color,
        pixel: CGFloat
    ) {
        // Scale pack radius relative to visual hub (23 pt) .. max pack (56 pt)
        let maxVisual: Double = 56
        let minVisual: Double = 23
        let norm = max(0, min(1, (radiusFraction - hubFraction) / max(0.001, 1.0 - hubFraction)))
        let r = minVisual + (maxVisual - minVisual) * norm
        let pack = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ctx.fill(pack, with: .color(oxide))
        ctx.stroke(pack, with: .color(Color.white.opacity(0.10)), lineWidth: pixel)
        if r > 30 {
            let midR = (r + minVisual) * 0.5
            let ring = Path(ellipseIn: CGRect(x: center.x - midR, y: center.y - midR, width: midR * 2, height: midR * 2))
            ctx.stroke(ring, with: .color(Color.white.opacity(0.06)), lineWidth: pixel)
        }
    }

    private static func drawSprocketHub(
        _ ctx: inout GraphicsContext,
        center: CGPoint,
        angle: Double,
        spool: Color,
        mark: Color,
        pixel: CGFloat
    ) {
        let outerR: CGFloat = 23
        let innerR: CGFloat = 14

        // White molded spool ring
        let outerRing = Path(ellipseIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
        ctx.fill(outerRing, with: .color(spool))
        ctx.stroke(outerRing, with: .color(Color.black.opacity(0.35)), lineWidth: pixel)

        // Dark spindle aperture
        let bore = Path(ellipseIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
        ctx.fill(bore, with: .color(boreFill))

        // 6 rotating drive teeth
        let teeth = CassetteShellState.sprocketTeeth
        for i in 0..<teeth {
            let theta = angle + Double(i) * CassetteShellState.toothPitch
            let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: theta)
            let tooth = Path(roundedRect: CGRect(x: -2.0, y: -innerR - 0.5, width: 4.0, height: 5.5), cornerRadius: 1)
            ctx.fill(tooth.applying(transform), with: .color(spool))

            // Subtle index mark on tooth 0 to show rotation clearly
            if i == 0 {
                let marker = Path(CGRect(x: -1.5, y: -outerR + 2, width: 3.0, height: 5.0))
                ctx.fill(marker.applying(transform), with: .color(mark))
            }
        }
    }

    private static func drawScrew(_ ctx: inout GraphicsContext, center: CGPoint, metal: Color, recess: Color) {
        let r: CGFloat = 5.5
        let head = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ctx.fill(head, with: .color(metal))
        ctx.stroke(head, with: .color(recess), lineWidth: 0.8)
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - 3, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + 3, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - 3))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + 3))
        ctx.stroke(cross, with: .color(recess), lineWidth: 1.0)
    }

    private static func drawPhaseLEDs(_ ctx: inout GraphicsContext, correlation: Float, y: CGFloat) {
        let count = 9
        let pitch: CGFloat = 12
        let startX: CGFloat = 250 - CGFloat(count - 1) * pitch * 0.5
        let c = max(-1.0, min(1.0, Double(correlation)))
        let activeIdx = Int(((c + 1.0) * 0.5 * Double(count - 1)).rounded())

        for i in 0..<count {
            let x = startX + CGFloat(i) * pitch
            let led = Path(roundedRect: CGRect(x: x - 3.5, y: y - 1.5, width: 7, height: 3), cornerRadius: 1)
            let isLit = i == activeIdx || (c > 0.1 && i >= 4 && i <= activeIdx) || (c < -0.1 && i <= 4 && i >= activeIdx)
            let activeColor: Color = i < 3 ? ledLeft : (i == 4 ? ledCenter : ledRight)
            ctx.fill(led, with: .color(isLit ? activeColor : Color.white.opacity(0.12)))
        }
    }
}
