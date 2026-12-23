import SwiftUI
import SonoKeepCore

/// The audio clock publishes approximately every tenth of a second. Each tick replaces
/// the interpolation origin, including on seeks, loops, rate changes and track changes.
struct MobileOpenReelStage: View {
    let controller: MobilePlaybackController?
    var isCovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let controller {
                ReelClock(controller: controller, clock: controller.clock,
                          sessionController: controller.albumSessionController,
                          active: phase == .active && !isCovered, reduced: reduceMotion)
            } else {
                ReelDeck(time: 0, duration: nil, sessionSideLabel: nil, isLeaderCue: false, reduced: true)
            }
        }
        .aspectRatio(480.0 / 304, contentMode: .fit)
    }
}

private struct ReelClock: View {
    @ObservedObject var controller: MobilePlaybackController
    @ObservedObject var clock: MobilePlaybackClock
    @ObservedObject var sessionController: MobileAlbumSessionController
    let active: Bool
    let reduced: Bool
    @State private var origin = Date()

    var body: some View {
        let time = clock.currentTime
        let running = controller.isPlaying && active
        let sideLabel = sessionController.sessionSideLabel
        let leaderCue = sessionController.isSessionActive && sessionController.isAtSideTail
        Group {
            if running && !reduced && clock.duration > 0 {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                    let delta = min(0.15, max(0, context.date.timeIntervalSince(origin)))
                    ReelDeck(time: min(clock.duration, time + delta * controller.playbackRate),
                             duration: clock.duration,
                             sessionSideLabel: sideLabel,
                             isLeaderCue: leaderCue,
                             reduced: false)
                }
            } else {
                ReelDeck(time: reduced && running ? floor(time) : time,
                         duration: clock.duration,
                         sessionSideLabel: sideLabel,
                         isLeaderCue: leaderCue,
                         reduced: reduced)
                    .equatable()
            }
        }
        .transaction { $0.animation = nil }
        .onChange(of: time, initial: true) { _, _ in origin = Date() }
        .onChange(of: running) { _, _ in origin = Date() }
    }
}

private struct ReelDeck: View, Equatable {
    let time: Double
    let duration: Double?
    let sessionSideLabel: String?
    let isLeaderCue: Bool
    let reduced: Bool
    @Environment(\.displayScale) private var scale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.time == rhs.time
            && lhs.duration == rhs.duration
            && lhs.sessionSideLabel == rhs.sessionSideLabel
            && lhs.isLeaderCue == rhs.isLeaderCue
            && lhs.reduced == rhs.reduced
    }

    var body: some View {
        let transport = ReelTransportGeometry(elapsed: time, duration: duration)
        let drawing = reduced ? ReelTransportGeometry(elapsed: 0, duration: nil) : transport
        GeometryReader { geo in
            let unit = geo.size.width / 480
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    context.scaleBy(x: unit, y: unit)
                    ReelDrawing.draw(
                        &context,
                        geometry: drawing,
                        isLeaderCue: isLeaderCue && !reduced,
                        pixel: 1 / max(0.01, scale * unit)
                    )
                }
                if let sessionSideLabel {
                    Text(verbatim: isLeaderCue ? "\(sessionSideLabel) · LEADER" : sessionSideLabel)
                        .id("\(sessionSideLabel)-\(isLeaderCue)")
                        .font(.system(size: 11 * unit, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isLeaderCue ? ReelDrawing.mark : ReelDrawing.hub)
                        .lineLimit(1)
                        .padding(.horizontal, 8 * unit)
                        .padding(.vertical, 4 * unit)
                        .background(ReelDrawing.flange.opacity(0.92), in: RoundedRectangle(cornerRadius: 3 * unit))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3 * unit)
                                .strokeBorder(ReelDrawing.hub.opacity(0.35), lineWidth: 1 / scale)
                        )
                        .position(x: 94 * unit, y: 278 * unit)
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: sessionSideLabel)
                }
                Text(verbatim: transport.counter)
                    .font(.system(size: 20 * unit, weight: .medium, design: .monospaced))
                    .monospacedDigit().foregroundStyle(.white).lineLimit(1)
                    .frame(width: 148 * unit, height: 32 * unit)
                    .background(ReelDrawing.hub, in: RoundedRectangle(cornerRadius: 3 * unit))
                    .position(x: 240 * unit, y: 278 * unit)
                if reduced, let progress = transport.progress {
                    ProgressView(value: progress).tint(ReelDrawing.mark)
                        .frame(width: 110 * unit).position(x: 400 * unit, y: 278 * unit)
                }
            }
            .background(ReelDrawing.deck)
            .clipShape(RoundedRectangle(cornerRadius: 8 * unit))
            .overlay(RoundedRectangle(cornerRadius: 8 * unit)
                .strokeBorder(ReelDrawing.hub.opacity(0.6), lineWidth: 1 / scale))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sessionSideLabel.map { String(localized: "Open Reel, \($0)") } ?? String(localized: "Open Reel"))
        .accessibilityValue(Text(verbatim: isLeaderCue ? String(localized: "\(transport.counter), approaching end of side") : transport.counter))
    }
}

private enum ReelDrawing {
    typealias G = ReelTransportGeometry
    static let deck = StudioSRGB(hex: "#D7D7D2")?.color ?? .gray
    static let hub = StudioSRGB(hex: "#252725")?.color ?? .black
    static let mark = StudioSRGB(hex: "#A22C17")?.color ?? .red
    static let oxide = StudioSRGB(hex: "#39302A")?.color ?? .brown
    static let recess = StudioSRGB(hex: "#A4A6A3")?.color ?? .gray
    static let flange = StudioSRGB(hex: "#E6E6E2")?.color ?? .white

    static func point(_ p: G.Point) -> CGPoint { CGPoint(x: p.x, y: p.y) }
    static func circle(_ p: G.Point, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    }

    static func draw(_ ctx: inout GraphicsContext, geometry g: G, isLeaderCue: Bool = false, pixel: CGFloat) {
        let block = Path(roundedRect: CGRect(x: 182, y: 216, width: 116, height: 28), cornerRadius: 3)
        ctx.fill(block, with: .color(recess))
        ctx.stroke(block, with: .color(hub), lineWidth: pixel)
        for x in [192, 230, 268] {
            ctx.fill(Path(CGRect(x: x, y: 222, width: 20, height: 18)), with: .color(hub))
        }
        var tape = Path()
        for (guide, roller, clockwise) in [(g.supplyGuide, G.leftRoller, true), (g.takeUpGuide, G.rightRoller, false)] {
            func angle(_ p: G.Point) -> Angle { .radians(atan2(p.y - roller.y, p.x - roller.x)) }
            tape.move(to: point(guide.packContact))
            tape.addLine(to: point(guide.rollerEntry))
            tape.addArc(center: point(roller), radius: G.rollerRadius, startAngle: angle(guide.rollerEntry),
                        endAngle: angle(guide.rollerExit), clockwise: clockwise)
            tape.addLine(to: point(guide.headContact))
            ctx.fill(circle(roller, G.rollerRadius), with: .color(recess))
            ctx.fill(circle(roller, 4), with: .color(hub))
        }
        tape.move(to: point(g.supplyGuide.headContact))
        tape.addLine(to: point(g.takeUpGuide.headContact))
        ctx.stroke(tape, with: .color(oxide), lineWidth: G.tapeWidth)
        if isLeaderCue {
            // Leader tape cue: high-contrast white/red studio leader strip approaching the head block
            var leader = Path()
            leader.move(to: point(g.supplyGuide.rollerExit))
            leader.addLine(to: point(g.supplyGuide.headContact))
            ctx.stroke(leader, with: .color(flange), lineWidth: G.tapeWidth + 0.5)
            ctx.stroke(
                leader,
                with: .color(mark),
                style: StrokeStyle(lineWidth: G.tapeWidth, dash: [6, 6])
            )
        }
        reel(&ctx, G.supplyCenter, g.supplyRadius, g.supplyAngleRadians, pixel)
        reel(&ctx, G.takeUpCenter, g.takeUpRadius, g.takeUpAngleRadians, pixel)
    }

    private static func reel(_ ctx: inout GraphicsContext, _ center: G.Point, _ radius: Double,
                             _ rotation: Double, _ pixel: CGFloat) {
        let metal = GraphicsContext.Shading.radialGradient(
            Gradient(colors: [flange, recess, flange]), center: point(center), startRadius: 0, endRadius: 98)
        ctx.fill(circle(center, radius), with: .color(oxide))
        ctx.stroke(circle(center, 90), with: metal, lineWidth: 16)
        ctx.stroke(circle(center, G.flangeRadius), with: .color(hub), lineWidth: pixel)
        ctx.stroke(circle(center, 82), with: .color(hub), lineWidth: pixel)
        for i in 0..<G.spokeCount {
            let angle = Double(i) * 2 * .pi / 3 - rotation
            let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle)
            let arm = Path(roundedRect: CGRect(x: -12, y: -87, width: 24, height: 68), cornerRadius: 5)
            ctx.fill(arm.applying(transform), with: metal)
            if i == 0 {
                ctx.fill(Path(CGRect(x: -2, y: -96, width: 4, height: 18)).applying(transform), with: .color(mark))
            }
        }
        ctx.fill(circle(center, G.hubRadius), with: metal)
        ctx.stroke(circle(center, G.hubRadius), with: .color(hub), lineWidth: pixel)
        ctx.fill(circle(center, G.axleRadius), with: .color(hub))
        ctx.fill(circle(center, 3), with: .color(flange))
    }
}
