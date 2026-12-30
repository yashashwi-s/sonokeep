import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Studio Pass physical Compact Cassette Deck stage inspired by Sony Walkman WM-DD, TDK MA-XG / SA-90,
/// Maxell XLII, and Braun industrial craft. Drives all pack radii, 6-tooth hub angles, tape formulation,
/// side letter, and C-length strictly from `CassetteDeckGeometry`.
struct CassetteDeckStage<Sleeve: View, Credits: View>: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var inWindow = false
    @State private var liveFrame = AudioTelemetryFrame.silent
    @State private var albumProgramSeconds: Double?

    let available: CGSize
    let visible: Bool
    let capturedFrame: AudioTelemetryFrame?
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

    /// Worked out once per song: the deck itself redraws twenty times a second.
    private func readAlbumProgramSeconds() async -> Double? {
        guard let track = state.currentTrack, !track.album.isEmpty else { return nil }
        let songs = (try? await state.database.fetchTracksForAlbum(
            album: track.album, albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track)
        )) ?? []
        let total = songs.reduce(0.0) { $0 + max(0, $1.effectiveDurationSeconds) }
        return total > 0 ? total : nil
    }

    var body: some View {
        let height = available.height - 116
        let side = min(340, height, max(240, available.width * 0.28))
        // Deck unit aspect ratio: 500 wide by 362 tall (500x318 5:3.18 shell + 44pt precision transport strip)
        let deckAspect: CGFloat = 500.0 / 362.0
        let deckWidth = min(680, available.width - side - 84, height * deckAspect)

        VStack(spacing: 18) {
            if side >= 240, deckWidth >= 360 {
                HStack(spacing: 36) {
                    sleeve(side)
                    cassetteClockView
                        .frame(width: deckWidth, height: deckWidth / deckAspect)
                }
            } else {
                let soloWidth = min(560, max(260, available.width - 48), max(160, height) * deckAspect)
                cassetteClockView
                    .frame(width: soloWidth, height: soloWidth / deckAspect)
            }
            credits().frame(maxWidth: 680)
        }
        .padding(.horizontal, 24)
        .background(ListeningWindowVisibility(visible: $inWindow))
        .modifier(TelemetrySubscription(active: shouldObserveTelemetry, interval: reduceMotion ? 0.25 : 0.05) {
            liveFrame = $0
        })
        .onChange(of: state.currentTrack?.id) { _, _ in liveFrame = .silent }
        .task(id: state.currentTrack?.id) { albumProgramSeconds = await readAlbumProgramSeconds() }
    }

    private var cassetteClockView: some View {
        CassetteClock(
            // The radio is heard instead of the song that waits, as in the rest of the theater.
            track: state.isRadioPlayingInMenuBar ? nil : state.currentTrack,
            programSeconds: albumProgramSeconds,
            progress: state.playbackProgress,
            playing: state.playbackStatus == .playing,
            visible: visible && inWindow,
            reduceMotion: reduceMotion,
            rate: state.effectivePlaybackSpeedRate,
            phaseCorrelation: activeFrame.isAvailable ? activeFrame.phaseCorrelation : 0,
            sessionSideIndex: state.activeAlbumSessionSideIndex
        )
        .opacity(state.isRadioPlayingInMenuBar ? 0.35 : 1)
        .accessibilityHidden(state.isRadioPlayingInMenuBar)
    }
}

/// Absolute playback clock with drift-free sub-frame extrapolation between engine updates.
private struct CassetteClock: View {
    let track: Track?
    let programSeconds: Double?
    let progress: PlaybackProgressState
    let playing: Bool
    let visible: Bool
    let reduceMotion: Bool
    let rate: Double
    let phaseCorrelation: Float
    let sessionSideIndex: Int?

    @State private var anchor = Date()
    @State private var seconds = 0.0
    @State private var length = 0.0
    @State private var lastCounterUpdate = -Double.infinity

    private func resolvedCassetteSide(for track: Track?) -> CassetteSide {
        if let index = sessionSideIndex { return index.isMultiple(of: 2) ? .a : .b }
        return CassetteSide.forDisc(track?.discNumber)
    }

    private func makeGeometry(at elapsed: Double) -> CassetteDeckGeometry {
        let side = resolvedCassetteSide(for: track)
        if let track {
            let effectiveLength = length > 0 ? length : track.effectiveDurationSeconds
            let prog = programSeconds ?? effectiveLength
            return CassetteDeckGeometry(
                tapeType: CassetteTapeType.classify(track: track),
                side: side,
                designation: CassetteDesignation.forProgram(seconds: prog),
                elapsedSeconds: elapsed,
                durationSeconds: effectiveLength
            )
        }
        return CassetteDeckGeometry(
            tapeType: .typeIIChrome,
            side: side,
            designation: .c90,
            elapsedSeconds: elapsed,
            durationSeconds: length
        )
    }

    var body: some View {
        Group {
            if playing && visible && !reduceMotion && length > 0 {
                TimelineView(.animation(minimumInterval: 1 / 30)) { frame in
                    let delta = min(0.25, max(0, frame.date.timeIntervalSince(anchor)))
                    let t = min(length, seconds + delta * rate)
                    CassetteDeckMechanism(
                        geometry: makeGeometry(at: t),
                        track: track,
                        phaseCorrelation: phaseCorrelation,
                        freezeSprockets: false
                    )
                }
            } else {
                CassetteDeckMechanism(
                    geometry: makeGeometry(at: seconds),
                    track: track,
                    phaseCorrelation: phaseCorrelation,
                    freezeSprockets: reduceMotion
                )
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
        .onReceive(progress.$durationSeconds) { next in
            length = next > 0 ? next : (track?.effectiveDurationSeconds ?? 0)
        }
        .onChange(of: [visible, playing, reduceMotion], initial: true) { _, _ in
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : (track?.effectiveDurationSeconds ?? 0)
            anchor = Date()
        }
        .onChange(of: track?.id) { _, _ in
            lastCounterUpdate = -Double.infinity
            seconds = progress.currentTimeSeconds
            length = progress.durationSeconds > 0 ? progress.durationSeconds : (track?.effectiveDurationSeconds ?? 0)
            anchor = Date()
        }
    }
}

private struct CassetteDeckMechanism: View {
    @Environment(\.displayScale) private var displayScale

    let geometry: CassetteDeckGeometry
    let track: Track?
    let phaseCorrelation: Float
    let freezeSprockets: Bool

    private struct FormulationFinish {
        let shellTop: Color
        let shellBottom: Color
        let shellEdgeHighlight: Color
        let labelBackground: Color
        let labelHeaderBand: Color
        let labelStripe: Color
        let labelInk: Color
        let labelMutedInk: Color
        let labelBandInk: Color
        let oxideFill: Color
        let hubFill: Color
        let accentGoldOrTag: Color
    }

    private var finish: FormulationFinish {
        switch geometry.tapeType {
        case .typeIVMetal:
            // Type IV METAL: dark machined graphite + champagne gold foil (70 µs)
            return FormulationFinish(
                shellTop: Color(red: 0.135, green: 0.142, blue: 0.155),
                shellBottom: Color(red: 0.082, green: 0.088, blue: 0.098),
                shellEdgeHighlight: Color(red: 0.85, green: 0.73, blue: 0.47).opacity(0.35),
                labelBackground: Color(red: 0.115, green: 0.120, blue: 0.130),
                labelHeaderBand: Color(red: 0.835, green: 0.715, blue: 0.465),
                labelStripe: Color(red: 0.835, green: 0.715, blue: 0.465),
                labelInk: Color(red: 0.96, green: 0.94, blue: 0.89),
                labelMutedInk: Color(red: 0.78, green: 0.74, blue: 0.66),
                labelBandInk: Color(red: 0.09, green: 0.09, blue: 0.10),
                oxideFill: Color(red: 0.11, green: 0.11, blue: 0.12),
                hubFill: Color(red: 0.89, green: 0.86, blue: 0.79),
                accentGoldOrTag: Color(red: 0.87, green: 0.75, blue: 0.49)
            )
        case .typeIIChrome:
            // Type II CrO₂: satin slate + vermilion-crimson band (70 µs)
            return FormulationFinish(
                shellTop: Color(red: 0.165, green: 0.180, blue: 0.205),
                shellBottom: Color(red: 0.105, green: 0.118, blue: 0.138),
                shellEdgeHighlight: Color(red: 0.80, green: 0.84, blue: 0.90).opacity(0.26),
                labelBackground: Color(red: 0.195, green: 0.215, blue: 0.250),
                labelHeaderBand: Color(red: 0.785, green: 0.235, blue: 0.170),
                labelStripe: Color(red: 0.82, green: 0.27, blue: 0.20),
                labelInk: Color(red: 0.96, green: 0.965, blue: 0.975),
                labelMutedInk: Color(red: 0.74, green: 0.77, blue: 0.82),
                labelBandInk: Color(red: 0.98, green: 0.97, blue: 0.96),
                oxideFill: Color(red: 0.13, green: 0.125, blue: 0.125),
                hubFill: Color(red: 0.92, green: 0.93, blue: 0.94),
                accentGoldOrTag: Color(red: 0.92, green: 0.36, blue: 0.27)
            )
        case .typeINormal:
            // Type I NORMAL: warm archival cream paper + cobalt band (120 µs)
            return FormulationFinish(
                shellTop: Color(red: 0.185, green: 0.172, blue: 0.158),
                shellBottom: Color(red: 0.120, green: 0.112, blue: 0.104),
                shellEdgeHighlight: Color(red: 0.94, green: 0.90, blue: 0.83).opacity(0.24),
                labelBackground: Color(red: 0.945, green: 0.915, blue: 0.850),
                labelHeaderBand: Color(red: 0.165, green: 0.365, blue: 0.655),
                labelStripe: Color(red: 0.165, green: 0.365, blue: 0.655),
                labelInk: Color(red: 0.11, green: 0.115, blue: 0.125),
                labelMutedInk: Color(red: 0.33, green: 0.33, blue: 0.32),
                labelBandInk: Color(red: 0.97, green: 0.98, blue: 1.0),
                oxideFill: Color(red: 0.22, green: 0.155, blue: 0.125),
                hubFill: Color(red: 0.94, green: 0.92, blue: 0.88),
                accentGoldOrTag: Color(red: 0.22, green: 0.45, blue: 0.78)
            )
        }
    }

    private var formatBadgeText: String {
        guard let track else { return "PCM · 16-bit · 44.1 kHz" }
        var parts: [String] = []
        let fmt = track.format.displayName
        if !fmt.isEmpty { parts.append(fmt) }
        if track.format.isDSD {
            let rate = SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: true)
            if !rate.isEmpty { parts.append(rate) }
        } else {
            if let bitDepth = track.storedBitDepth { parts.append("\(bitDepth)-bit") }
            if track.sampleRate > 0 {
                let khz = Double(track.sampleRate) / 1000.0
                let formatted = khz.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(khz)) kHz"
                    : shownNumber("%.1f kHz", khz)
                parts.append(formatted)
            }
        }
        return parts.joined(separator: " · ")
    }

    private var albumTitleText: String {
        if let album = track?.album, !album.isEmpty { return album }
        if let title = track?.displayTitle, !title.isEmpty { return title }
        return String(localized: "Reference Recording")
    }

    private var artistText: String {
        track?.artistDisplay ?? String(localized: "SonoKeep Archive")
    }

    var body: some View {
        let f = finish
        let supplyAngle = freezeSprockets ? 0 : geometry.shell.supplySprocketAngle
        let takeupAngle = freezeSprockets ? 0 : geometry.shell.takeupSprocketAngle

        Canvas { context, size in
            guard size.width > 10, size.height > 10 else { return }
            // Logical space: 500 x 362 (top 500x318 = exact 5:3.18 Compact Cassette shell, bottom 44pt = transport deck rail)
            let scale = min(size.width / 500.0, size.height / 362.0)
            let pixel = 1.0 / (max(1.0, displayScale) * scale)
            let offsetX = (size.width - 500.0 * scale) * 0.5
            let offsetY = (size.height - 362.0 * scale) * 0.5
            context.translateBy(x: offsetX, y: offsetY)
            context.scaleBy(x: scale, y: scale)

            // 1. Machined Compact Cassette Shell (500 x 318 = exact 5:3.18 Philips aspect ratio)
            let shellRect = CGRect(x: 0, y: 0, width: 500, height: 318)
            let shellPath = chamferedShellPath(in: shellRect, chamfer: 10)
            context.fill(
                shellPath,
                with: .linearGradient(
                    Gradient(colors: [f.shellTop, f.shellBottom]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: 318)
                )
            )
            context.stroke(shellPath, with: .color(f.shellEdgeHighlight), lineWidth: pixel * 1.4)

            // Subtle inner shell molding shoulder
            let innerRim = Path(roundedRect: CGRect(x: 8, y: 8, width: 484, height: 302), cornerRadius: 6)
            context.stroke(innerRim, with: .color(Color.white.opacity(0.06)), lineWidth: pixel)

            // 2. Tactile Paper / Foil Label Strip (upper field, recessed cleanly inside shell)
            let labelRect = CGRect(x: 24, y: 18, width: 452, height: 192)
            let labelPath = Path(roundedRect: labelRect, cornerRadius: 5)
            context.fill(labelPath, with: .color(f.labelBackground))

            // Top specification band across label
            context.drawLayer { layer in
                layer.clip(to: labelPath)
                layer.fill(
                    Path(CGRect(x: 24, y: 18, width: 452, height: 30)),
                    with: .color(f.labelHeaderBand)
                )
                // Precision secondary hairline stripe beneath band
                layer.fill(
                    Path(CGRect(x: 24, y: 50, width: 452, height: 2.2)),
                    with: .color(f.labelStripe.opacity(0.65))
                )
                // Ruled archival index lines behind title & artist
                layer.fill(
                    Path(CGRect(x: 38, y: 80, width: 424, height: pixel)),
                    with: .color(f.labelInk.opacity(0.14))
                )
                layer.fill(
                    Path(CGRect(x: 38, y: 102, width: 424, height: pixel)),
                    with: .color(f.labelInk.opacity(0.14))
                )
            }
            context.stroke(labelPath, with: .color(Color.black.opacity(0.35)), lineWidth: pixel)

            // Header band typography: Side A/B box + C-length + Tape Type + EQ + Real Format Badge
            let sideBox = Path(roundedRect: CGRect(x: 34, y: 23, width: 22, height: 20), cornerRadius: 2.5)
            context.fill(sideBox, with: .color(f.labelBandInk))
            context.draw(
                Text(verbatim: geometry.side.letter)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(f.labelHeaderBand),
                at: CGPoint(x: 45, y: 33)
            )
            context.draw(
                Text(verbatim: "\(geometry.designation.label) · \(geometry.tapeType.shellLabel)")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(f.labelBandInk),
                at: CGPoint(x: 66, y: 33),
                anchor: .leading
            )
            context.draw(
                Text(verbatim: "\(geometry.tapeType.equalizationLabel) · \(formatBadgeText)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(f.labelBandInk.opacity(0.92)),
                at: CGPoint(x: 464, y: 33),
                anchor: .trailing
            )

            // Real Album Title & Artist printed cleanly on the label
            context.draw(
                Text(verbatim: albumTitleText)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(f.labelInk),
                at: CGPoint(x: 250, y: 67)
            )
            context.draw(
                Text(verbatim: artistText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(f.labelMutedInk),
                at: CGPoint(x: 250, y: 90)
            )

            // Flanking left/right technical label callouts beside the smoked window
            context.draw(
                Text(verbatim: geometry.side.label.uppercased())
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(f.labelInk),
                at: CGPoint(x: 64, y: 132)
            )
            context.draw(
                Text(verbatim: "STEREO")
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(f.labelMutedInk),
                at: CGPoint(x: 64, y: 148)
            )
            context.draw(
                Text(verbatim: geometry.tapeType.equalizationLabel)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundColor(f.labelMutedInk),
                at: CGPoint(x: 64, y: 162)
            )

            let typeTag: String = {
                switch geometry.tapeType {
                case .typeIVMetal: return "TYPE IV"
                case .typeIIChrome: return "TYPE II"
                case .typeINormal: return "TYPE I"
                }
            }()
            context.draw(
                Text(verbatim: typeTag)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(f.labelInk),
                at: CGPoint(x: 436, y: 132)
            )
            context.draw(
                Text(verbatim: geometry.tapeType.shellLabel)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(f.labelMutedInk),
                at: CGPoint(x: 436, y: 148)
            )
            context.draw(
                Text(verbatim: geometry.designation.label)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundColor(f.labelMutedInk),
                at: CGPoint(x: 436, y: 162)
            )

            // 3. Recessed Clear Smoked Tape Window revealing area-conserving packs & 6-tooth hubs
            let windowRect = CGRect(x: 102, y: 112, width: 296, height: 84)
            let windowPath = Path(roundedRect: windowRect, cornerRadius: 14)

            // Recessed bezel surround
            let bezelPath = Path(roundedRect: windowRect.insetBy(dx: -3, dy: -3), cornerRadius: 16)
            context.fill(bezelPath, with: .color(Color.black.opacity(0.68)))
            context.fill(windowPath, with: .color(Color(red: 0.045, green: 0.048, blue: 0.055)))

            let supplyCenter = CGPoint(x: 166, y: 154)
            let takeupCenter = CGPoint(x: 334, y: 154)
            let maxDrawRadius: Double = 64.0
            let hubDrawRadius = maxDrawRadius * geometry.shell.hubRadiusFraction
            let supplyDrawRadius = maxDrawRadius * geometry.shell.supplyRadiusFraction
            let takeupDrawRadius = maxDrawRadius * geometry.shell.takeupRadiusFraction

            context.drawLayer { layer in
                layer.clip(to: windowPath)

                // Dark interior bridge deck behind packs
                layer.fill(
                    Path(CGRect(x: 196, y: 120, width: 108, height: 68)),
                    with: .color(Color(red: 0.075, green: 0.080, blue: 0.090))
                )

                // Area-conserving dark oxide tape packs
                drawTapePack(&layer, center: supplyCenter, packRadius: supplyDrawRadius, hubRadius: hubDrawRadius, oxide: f.oxideFill, pixel: pixel)
                drawTapePack(&layer, center: takeupCenter, packRadius: takeupDrawRadius, hubRadius: hubDrawRadius, oxide: f.oxideFill, pixel: pixel)

                // Spinning 6-tooth drive sprockets
                drawSprocketHub(&layer, center: supplyCenter, hubRadius: hubDrawRadius, angle: supplyAngle, hubFill: f.hubFill, pixel: pixel)
                drawSprocketHub(&layer, center: takeupCenter, hubRadius: hubDrawRadius, angle: takeupAngle, hubFill: f.hubFill, pixel: pixel)

                // Printed window tape-remaining graduation scale (100 · 50 · 0)
                let scaleY: CGFloat = 123
                for idx in 0...8 {
                    let tx = 204.0 + CGFloat(idx) * 11.5
                    let tickH: CGFloat = idx.isMultiple(of: 2) ? 6 : 3.5
                    layer.fill(
                        Path(CGRect(x: tx, y: scaleY, width: pixel * 1.1, height: tickH)),
                        with: .color(Color.white.opacity(0.42))
                    )
                }

                // Subtle smoked-acrylic diagonal reflection highlight
                var glassSheen = Path()
                glassSheen.move(to: CGPoint(x: 118, y: 112))
                glassSheen.addLine(to: CGPoint(x: 170, y: 112))
                glassSheen.addLine(to: CGPoint(x: 132, y: 196))
                glassSheen.addLine(to: CGPoint(x: 96, y: 196))
                glassSheen.closeSubpath()
                layer.fill(glassSheen, with: .color(Color.white.opacity(0.05)))
            }
            context.stroke(windowPath, with: .color(Color.white.opacity(0.22)), lineWidth: pixel * 1.1)

            // 4. Trapezoidal Lower Head Bridge with Locator Holes, Capstan Holes & Magnetic Tape Path
            var bridge = Path()
            bridge.move(to: CGPoint(x: 94, y: 242))
            bridge.addLine(to: CGPoint(x: 406, y: 242))
            bridge.addLine(to: CGPoint(x: 424, y: 318))
            bridge.addLine(to: CGPoint(x: 76, y: 318))
            bridge.closeSubpath()
            context.fill(
                bridge,
                with: .linearGradient(
                    Gradient(colors: [f.shellTop.opacity(0.95), f.shellBottom]),
                    startPoint: CGPoint(x: 250, y: 242),
                    endPoint: CGPoint(x: 250, y: 318)
                )
            )
            context.stroke(bridge, with: .color(Color.white.opacity(0.16)), lineWidth: pixel * 1.2)

            // Central head aperture revealing dark oxide magnetic tape strip & pressure pad
            let headOpening = Path(roundedRect: CGRect(x: 214, y: 288, width: 72, height: 24), cornerRadius: 3)
            context.fill(headOpening, with: .color(Color(red: 0.03, green: 0.035, blue: 0.04)))
            // Copper leaf spring + felt pressure pad
            context.fill(Path(CGRect(x: 236, y: 292, width: 28, height: 6)), with: .color(Color(red: 0.72, green: 0.50, blue: 0.28)))
            context.fill(Path(CGRect(x: 242, y: 298, width: 16, height: 8)), with: .color(Color(red: 0.78, green: 0.75, blue: 0.68)))
            // Magnetic tape running across aperture
            context.fill(Path(CGRect(x: 214, y: 304, width: 72, height: 4.5)), with: .color(f.oxideFill))
            context.stroke(headOpening, with: .color(Color.white.opacity(0.14)), lineWidth: pixel)

            // Capstan drive holes (outer) & locator alignment pin holes (inner)
            drawMechanicalHole(&context, center: CGPoint(x: 136, y: 292), radius: 10, pixel: pixel)
            drawMechanicalHole(&context, center: CGPoint(x: 364, y: 292), radius: 10, pixel: pixel)
            drawMechanicalHole(&context, center: CGPoint(x: 178, y: 298), radius: 7.5, pixel: pixel)
            drawMechanicalHole(&context, center: CGPoint(x: 322, y: 298), radius: 7.5, pixel: pixel)

            // 5. Four Corner Micro-Screws + Center Bridge Screw
            let screwPositions: [CGPoint] = [
                CGPoint(x: 16, y: 16),
                CGPoint(x: 484, y: 16),
                CGPoint(x: 16, y: 302),
                CGPoint(x: 484, y: 302),
                CGPoint(x: 250, y: 262)
            ]
            for (idx, pt) in screwPositions.enumerated() {
                drawMicroScrew(&context, center: pt, angle: Double(idx) * 0.55 + 0.3, pixel: pixel)
            }

            // 6. Integrated Deck Transport Strip (Counter + Tape Spec + Micro Phase-Correlation LED Strip)
            let stripRect = CGRect(x: 0, y: 326, width: 500, height: 36)
            let stripPath = Path(roundedRect: stripRect, cornerRadius: 6)
            context.fill(stripPath, with: .color(Color(red: 0.070, green: 0.075, blue: 0.085)))
            context.stroke(stripPath, with: .color(Color.white.opacity(0.14)), lineWidth: pixel)

            // Recessed mechanical counter readout (uses geometry.runtimeLabel)
            let counterRect = CGRect(x: 10, y: 332, width: 176, height: 24)
            let counterPath = Path(roundedRect: counterRect, cornerRadius: 3.5)
            context.fill(counterPath, with: .color(Color(red: 0.03, green: 0.035, blue: 0.042)))
            context.stroke(counterPath, with: .color(Color.white.opacity(0.12)), lineWidth: pixel)
            context.draw(
                Text(verbatim: geometry.runtimeLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(Color(red: 0.94, green: 0.93, blue: 0.89)),
                at: CGPoint(x: 98, y: 344)
            )

            // Tape formulation readout center
            context.draw(
                Text(verbatim: geometry.tapeLabel)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(f.accentGoldOrTag),
                at: CGPoint(x: 268, y: 344)
            )

            // Integrated micro Phase Correlation LED strip (-1 .. 0 .. +1)
            drawMicroPhaseStrip(&context, origin: CGPoint(x: 356, y: 333), width: 134, correlation: phaseCorrelation, pixel: pixel)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(localized: "Cassette Deck, \(geometry.tapeLabel), \(albumTitleText)")))
        .accessibilityValue(Text(verbatim: geometry.runtimeLabel))
    }

    private func chamferedShellPath(in rect: CGRect, chamfer: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + chamfer, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - chamfer, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + chamfer))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - chamfer))
        p.addLine(to: CGPoint(x: rect.maxX - chamfer, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + chamfer, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - chamfer))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + chamfer))
        p.closeSubpath()
        return p
    }

    private func drawTapePack(
        _ context: inout GraphicsContext,
        center: CGPoint,
        packRadius: Double,
        hubRadius: Double,
        oxide: Color,
        pixel: CGFloat
    ) {
        let packRect = CGRect(
            x: center.x - packRadius,
            y: center.y - packRadius,
            width: packRadius * 2,
            height: packRadius * 2
        )
        context.fill(Path(ellipseIn: packRect), with: .color(oxide))
        context.stroke(Path(ellipseIn: packRect), with: .color(Color.white.opacity(0.14)), lineWidth: pixel)

        // Subtle concentric tape wind rings between hub and pack outer diameter
        if packRadius > hubRadius + 4 {
            let steps = 4
            for i in 1..<steps {
                let r = hubRadius + (packRadius - hubRadius) * (Double(i) / Double(steps))
                let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                context.stroke(ring, with: .color(Color.white.opacity(0.06)), lineWidth: pixel)
            }
        }
    }

    private func drawSprocketHub(
        _ context: inout GraphicsContext,
        center: CGPoint,
        hubRadius: Double,
        angle: Double,
        hubFill: Color,
        pixel: CGFloat
    ) {
        var hubCtx = context
        hubCtx.translateBy(x: center.x, y: center.y)

        // Molded outer hub collar
        let outerRing = Path(ellipseIn: CGRect(x: -hubRadius, y: -hubRadius, width: hubRadius * 2, height: hubRadius * 2))
        hubCtx.fill(outerRing, with: .color(hubFill))
        hubCtx.stroke(outerRing, with: .color(Color.black.opacity(0.45)), lineWidth: pixel)

        // Recessed inner hub bore
        let boreRadius = hubRadius * 0.66
        let bore = Path(ellipseIn: CGRect(x: -boreRadius, y: -boreRadius, width: boreRadius * 2, height: boreRadius * 2))
        hubCtx.fill(bore, with: .color(Color(red: 0.055, green: 0.060, blue: 0.068)))

        // Six-tooth rotating sprocket teeth (clockwise rotation by `angle`)
        hubCtx.rotate(by: .radians(angle))
        let teeth = CassetteShellState.sprocketTeeth
        let toothInner = boreRadius * 0.62
        let toothOuter = boreRadius + 1.0
        for i in 0..<teeth {
            let theta = Double(i) * CassetteShellState.toothPitch
            var tooth = Path()
            let halfWidth = 0.14
            tooth.move(to: CGPoint(x: cos(theta - halfWidth) * toothOuter, y: sin(theta - halfWidth) * toothOuter))
            tooth.addLine(to: CGPoint(x: cos(theta - halfWidth * 0.7) * toothInner, y: sin(theta - halfWidth * 0.7) * toothInner))
            tooth.addLine(to: CGPoint(x: cos(theta + halfWidth * 0.7) * toothInner, y: sin(theta + halfWidth * 0.7) * toothInner))
            tooth.addLine(to: CGPoint(x: cos(theta + halfWidth) * toothOuter, y: sin(theta + halfWidth) * toothOuter))
            tooth.closeSubpath()
            hubCtx.fill(tooth, with: .color(hubFill))
        }

        // Subtle index mark on the flange collar so rotation reads cleanly
        let indexDot = Path(CGRect(x: hubRadius * 0.74, y: -1.2, width: hubRadius * 0.22, height: 2.4))
        hubCtx.fill(indexDot, with: .color(Color(red: 0.78, green: 0.24, blue: 0.17)))
    }

    private func drawMechanicalHole(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat, pixel: CGFloat) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.028, green: 0.032, blue: 0.038)))
        context.stroke(Path(ellipseIn: rect), with: .color(Color.white.opacity(0.16)), lineWidth: pixel)
    }

    private func drawMicroScrew(_ context: inout GraphicsContext, center: CGPoint, angle: Double, pixel: CGFloat) {
        let r: CGFloat = 5.2
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        context.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.24, green: 0.25, blue: 0.27)))
        context.stroke(Path(ellipseIn: rect), with: .color(Color.black.opacity(0.65)), lineWidth: pixel)
        var slot = Path()
        let dx = cos(angle) * Double(r * 0.68)
        let dy = sin(angle) * Double(r * 0.68)
        slot.move(to: CGPoint(x: center.x - dx, y: center.y - dy))
        slot.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))
        context.stroke(slot, with: .color(Color.black.opacity(0.75)), lineWidth: 1.2)
    }

    private func drawMicroPhaseStrip(
        _ context: inout GraphicsContext,
        origin: CGPoint,
        width: CGFloat,
        correlation: Float,
        pixel: CGFloat
    ) {
        let clamped = Double(min(1, max(-1, correlation)))
        let corrLabel = abs(clamped) < 0.005 ? shownNumber("%.2f", 0.0) : shownNumber("%+.2f", clamped)
        context.draw(
            Text(verbatim: "Φ \(corrLabel)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(clamped < -0.15 ? Color(red: 1.0, green: 0.56, blue: 0.34) : Color(red: 0.72, green: 0.94, blue: 0.80)),
            at: CGPoint(x: origin.x + width, y: origin.y + 4),
            anchor: .trailing
        )
        context.draw(
            Text("PHASE")
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55)),
            at: CGPoint(x: origin.x, y: origin.y + 4),
            anchor: .leading
        )

        // 11-segment LED strip (-5..0..+5)
        let segCount = 11
        let gap: CGFloat = 2.0
        let segW = (width - CGFloat(segCount - 1) * gap) / CGFloat(segCount)
        let activeSteps = Int((clamped * 5.0).rounded())
        for i in 0..<segCount {
            let signedIndex = i - 5
            let x = origin.x + CGFloat(i) * (segW + gap)
            let rect = CGRect(x: x, y: origin.y + 13, width: segW, height: 6)
            let isLit: Bool
            if signedIndex == 0 {
                isLit = true
            } else if activeSteps > 0 {
                isLit = signedIndex > 0 && signedIndex <= activeSteps
            } else if activeSteps < 0 {
                isLit = signedIndex < 0 && signedIndex >= activeSteps
            } else {
                isLit = false
            }

            let litColor: Color
            if signedIndex < 0 {
                litColor = Color(red: 1.0, green: 0.54, blue: 0.32)
            } else if signedIndex == 0 {
                litColor = Color(red: 0.78, green: 0.84, blue: 0.88)
            } else {
                litColor = Color(red: 0.36, green: 0.90, blue: 0.63)
            }

            let offColor = Color.white.opacity(0.10)
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(isLit ? litColor : offColor))
        }
        // Subtle center tick under zero LED
        let centerX = origin.x + width * 0.5
        context.fill(Path(CGRect(x: centerX - pixel * 0.5, y: origin.y + 20, width: pixel, height: 2.5)), with: .color(Color.white.opacity(0.45)))
    }
}
