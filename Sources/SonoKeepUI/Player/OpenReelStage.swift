import AppKit
import SwiftUI
import SonoKeepCore

/// Window-local visibility works in secondary library windows and embedded Theater tabs too.
struct ListeningWindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.visibility = $visible
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.visibility = $visible }

    final class Probe: NSView {
        var visibility: Binding<Bool>?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            refresh()
        }
        override func viewDidHide() { super.viewDidHide(); refresh() }
        override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let shown = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
                if visibility?.wrappedValue != shown { visibility?.wrappedValue = shown }
            }
        }
    }
}

struct OpenReelStage<Sleeve: View, Credits: View>: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inWindow = false
    let available: CGSize
    let visible: Bool
    @ViewBuilder var sleeve: (CGFloat) -> Sleeve
    @ViewBuilder var credits: () -> Credits

    var body: some View {
        let height = available.height - 116
        let side = min(360, height, max(280, available.width * 0.30))
        let deck = min(720, available.width - side - 88, height * 480 / 304)
        VStack(spacing: 16) {
            if side >= 280, deck >= 360 {
                HStack(spacing: 40) {
                    sleeve(side)
                    ReelClock(trackID: state.currentTrack?.id,
                              progress: state.playbackProgress,
                              duration: state.currentTrack?.effectiveDurationSeconds ?? 0,
                              playing: state.playbackStatus == .playing,
                              visible: visible && inWindow, reduceMotion: reduceMotion,
                              rate: state.effectivePlaybackSpeedRate,
                              sessionSideLabel: state.activeAlbumSessionSideLabel)
                        .frame(width: deck, height: deck * 304 / 480)
                        // Its counter is the place of the song that waits, not of the radio, as in the cassette deck.
                        .opacity(state.isRadioPlayingInMenuBar ? 0.35 : 1)
                        .accessibilityHidden(state.isRadioPlayingInMenuBar)
                }
            } else {
                sleeve(max(80, min(360, available.width - 48, height)))
            }
            credits().frame(maxWidth: 680)
        }
        .padding(.horizontal, 24)
        .background(ListeningWindowVisibility(visible: $inWindow))
    }
}

/// Use the absolute playback clock at every sample. Extrapolate only the brief gaps
/// between engine updates, so seeks, changes of rate and A–B loops never accumulate drift.
private struct ReelClock: View {
    let trackID: UUID?
    let progress: PlaybackProgressState
    let duration: Double
    let playing: Bool
    let visible: Bool
    let reduceMotion: Bool
    let rate: Double
    let sessionSideLabel: String?
    @State private var anchor = Date()
    @State private var seconds = 0.0
    @State private var length = 0.0
    @State private var lastCounterUpdate = -Double.infinity
    @State private var sessionSideRemainingSeconds: Double? = nil

    var body: some View {
        Group {
            if playing && visible && !reduceMotion && length > 0 {
                TimelineView(.animation(minimumInterval: 1 / 30)) { frame in
                    let delta = min(0.25, max(0, frame.date.timeIntervalSince(anchor)))
                    ReelDeck(time: min(length, seconds + delta * rate), duration: length, stationary: false,
                             sessionSideLabel: sessionSideLabel, sessionSideRemainingSeconds: sessionSideRemainingSeconds)
                }
            } else {
                ReelDeck(time: seconds, duration: length, stationary: reduceMotion,
                         sessionSideLabel: sessionSideLabel, sessionSideRemainingSeconds: sessionSideRemainingSeconds)
            }
        }
        .onReceive(progress.$currentTimeSeconds) { time in
            guard visible else { return }
            if reduceMotion && playing {
                let now = ProcessInfo.processInfo.systemUptime
                let discontinuity = time < seconds || abs(time - seconds) > max(1, rate) + 0.5
                guard discontinuity || now - lastCounterUpdate >= 1 else { return }
                lastCounterUpdate = now
            }
            seconds = time
            anchor = Date()
        }
        .onReceive(progress.$durationSeconds) { length = $0 > 0 ? $0 : duration }
        .onReceive(progress.$albumSessionSideRemainingSeconds) { remaining in
            sessionSideRemainingSeconds = remaining
        }
        .onChange(of: [visible, playing, reduceMotion], initial: true) { _, _ in
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : duration
            sessionSideRemainingSeconds = progress.albumSessionSideRemainingSeconds
            anchor = Date()
        }
        .onChange(of: trackID) { _, _ in
            lastCounterUpdate = -Double.infinity
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : duration
            sessionSideRemainingSeconds = progress.albumSessionSideRemainingSeconds
            anchor = Date()
        }
    }
}

private struct ReelDeck: View {
    typealias Geometry = ReelTransportGeometry
    @Environment(\.displayScale) private var displayScale
    let time: Double
    let duration: Double
    let stationary: Bool
    let sessionSideLabel: String?
    let sessionSideRemainingSeconds: Double?

    private var isNearSideTail: Bool {
        guard let rem = sessionSideRemainingSeconds else { return false }
        return rem >= 0 && rem <= 18.0
    }

    private let oxide = Color(red: 57/255, green: 48/255, blue: 42/255)
    private let hub = Color(red: 37/255, green: 39/255, blue: 37/255)
    private let recess = Color(red: 164/255, green: 166/255, blue: 163/255)
    private let metal = Color(red: 230/255, green: 230/255, blue: 226/255)
    private let index = Color(red: 162/255, green: 44/255, blue: 23/255)

    var body: some View {
        let position = Geometry(elapsed: time, duration: duration)
        let mechanism = stationary ? Geometry(elapsed: 0, duration: nil) : position
        Canvas { context, size in
            guard size.width > 0 else { return }
            let scale = size.width / Geometry.width
            let pixel = 1 / (displayScale * scale)
            context.scaleBy(x: scale, y: scale)
            let deck = Path(roundedRect: CGRect(x: 0, y: 0, width: 480, height: 304), cornerRadius: 8)
            context.fill(deck, with: .color(Color(red: 215/255, green: 215/255, blue: 210/255)))
            context.stroke(deck, with: .color(recess), lineWidth: pixel)
            drawPack(&context, center: Geometry.supplyCenter, radius: mechanism.supplyRadius, pixel: pixel)
            drawPack(&context, center: Geometry.takeUpCenter, radius: mechanism.takeUpRadius, pixel: pixel)
            let head = Path(roundedRect: CGRect(x: 182, y: 216, width: 116, height: 28), cornerRadius: 3)
            context.fill(head, with: .color(hub))
            context.fill(Path(CGRect(x: 193, y: 220, width: 94, height: 17)), with: .color(recess))
            for x: CGFloat in [208, 240, 272] {
                context.fill(Path(CGRect(x: x - 5, y: 224, width: 10, height: 18)), with: .color(metal))
            }
            drawGuide(&context, guide: mechanism.supplyGuide, roller: Geometry.leftRoller, left: true, pixel: pixel)
            drawGuide(&context, guide: mechanism.takeUpGuide, roller: Geometry.rightRoller, left: false, pixel: pixel)
            context.fill(Path(CGRect(x: 182, y: 243.25, width: 116, height: Geometry.tapeWidth)), with: .color(oxide))
            // L3 Album Session tail leader tape cue near side end (crossfades to static label under Reduce Motion)
            if isNearSideTail && !stationary {
                let leaderRect = CGRect(x: 240, y: 243.25, width: 58, height: Geometry.tapeWidth)
                context.fill(Path(leaderRect), with: .color(metal))
                for stripe in stride(from: 244.0, to: 296.0, by: 8.0) {
                    context.fill(Path(CGRect(x: stripe, y: 243.25, width: 3.5, height: Geometry.tapeWidth)), with: .color(index))
                }
            }
            // The tape runs behind both flanges, even at the smallest pack radius.
            drawFlange(&context, center: Geometry.supplyCenter, angle: -mechanism.supplyAngleRadians, pixel: pixel)
            drawFlange(&context, center: Geometry.takeUpCenter, angle: -mechanism.takeUpAngleRadians, pixel: pixel)
            if let sideLabel = sessionSideLabel {
                let badgeText = isNearSideTail ? String(localized: "\(sideLabel.uppercased()) · TAIL LEADER") : sideLabel.uppercased()
                let badge = Text(verbatim: badgeText)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundColor(isNearSideTail ? index : hub)
                context.draw(badge, at: CGPoint(x: 240, y: 204))
            }
            let window = Path(roundedRect: CGRect(x: 166, y: 262, width: 148, height: 32), cornerRadius: 3)
            context.fill(window, with: .color(hub))
            let counter = Text(verbatim: position.counter).font(.system(size: 19, weight: .medium, design: .monospaced))
                .tracking(1).foregroundColor(metal)
            context.draw(counter, at: CGPoint(x: 240, y: 278))
            if stationary, let fraction = position.progress {
                context.fill(Path(CGRect(x: 166, y: 298, width: 148, height: 2)), with: .color(recess))
                context.fill(Path(CGRect(x: 166, y: 298, width: 148 * fraction, height: 2)), with: .color(index))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open Reel")
        .accessibilityValue(Text(verbatim: position.counter))
    }

    private func circle(_ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
    }

    private func drawPack(_ context: inout GraphicsContext, center: Geometry.Point, radius: Double, pixel: CGFloat) {
        var reel = context
        reel.translateBy(x: center.x, y: center.y)
        reel.fill(circle(98), with: .color(recess))
        reel.fill(circle(radius), with: .color(oxide))
        reel.stroke(circle(radius), with: .color(hub), lineWidth: pixel)
        reel.fill(circle(30), with: .color(hub))
    }

    private func drawFlange(_ context: inout GraphicsContext, center: Geometry.Point, angle: Double, pixel: CGFloat) {
        var reel = context
        reel.translateBy(x: center.x, y: center.y)
        // Rotate the cut-outs themselves, keeping the three material stops fixed in deck space.
        var flange = circle(98)
        for spoke in 0..<Geometry.spokeCount {
            let a = angle + Double(spoke) * 2 * .pi / 3
            let outerStart = a + 0.15, outerEnd = a + 2 * .pi / 3 - 0.15
            var opening = Path()
            opening.addArc(center: .zero, radius: 86, startAngle: .radians(outerStart),
                           endAngle: .radians(outerEnd), clockwise: false)
            opening.addArc(center: .zero, radius: 27, startAngle: .radians(outerEnd - 0.25),
                           endAngle: .radians(outerStart + 0.25), clockwise: true)
            opening.closeSubpath()
            flange.addPath(opening)
        }
        let finish = Gradient(colors: [metal, Color(white: 0.795), metal])
        reel.fill(flange, with: .radialGradient(finish, center: CGPoint(x: -28, y: -48),
                                                 startRadius: 0, endRadius: 154), style: FillStyle(eoFill: true))
        reel.stroke(flange, with: .color(hub.opacity(0.72)), lineWidth: pixel)
        reel.stroke(circle(94), with: .color(recess), lineWidth: pixel)
        reel.fill(circle(14), with: .color(recess))
        reel.fill(circle(9), with: .color(hub))
        reel.fill(circle(4), with: .color(metal))
        reel.rotate(by: .radians(angle))
        reel.fill(Path(CGRect(x: 86, y: -1.5, width: 12, height: 3)), with: .color(index))
    }

    private func drawGuide(_ context: inout GraphicsContext, guide: Geometry.TapeGuide,
                           roller: Geometry.Point, left: Bool, pixel: CGFloat) {
        func point(_ p: Geometry.Point) -> CGPoint { CGPoint(x: p.x, y: p.y) }
        func bearing(_ p: Geometry.Point) -> Angle { .radians(atan2(p.y - roller.y, p.x - roller.x)) }
        let outer = Path(ellipseIn: CGRect(x: roller.x - 8, y: roller.y - 8, width: 16, height: 16))
        context.fill(outer, with: .color(metal))
        context.stroke(outer, with: .color(hub), lineWidth: pixel)
        context.fill(Path(ellipseIn: CGRect(x: roller.x - 3, y: roller.y - 3, width: 6, height: 6)), with: .color(hub))
        var tape = Path()
        tape.move(to: point(guide.packContact))
        tape.addLine(to: point(guide.rollerEntry))
        tape.addArc(center: point(roller), radius: Geometry.rollerRadius, startAngle: bearing(guide.rollerEntry),
                    endAngle: bearing(guide.rollerExit), clockwise: left)
        tape.addLine(to: point(guide.headContact))
        context.stroke(tape, with: .color(oxide), lineWidth: Geometry.tapeWidth)
    }
}
