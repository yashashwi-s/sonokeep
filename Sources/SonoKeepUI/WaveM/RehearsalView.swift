import SwiftUI
import SonoKeepCore
import SonoKeepAudio

@MainActor @Observable
final class RehearsalDeck {
    var showSleeve = false
    var fraction = 0.0
    var leaf = 0
    var album = [Track]()
    var booklet: DigitalBookletSession?
    var bookletImage: NSImage?
    var editions = [PhysicalEdition]()
    var selectedCredit: String?
    var waveform: WaveformEnvelope?
    var drive = PracticeDrive.unity
    var loops = [TrackPracticeLoop]()
    var a = 0.0
    var b = 0.0
    var name = ""
    var pass: Int?
    var applied: DriveRatios?
    var armed = false
    var loading = false
    var sourceID: UUID?
    var position: Double?
    var targetB = false
    var ramp = true
    let training = TrainingPlan()

    func load(_ track: Track, selection: MusicSelection?) {
        sourceID = track.id
        waveform = nil
        pass = nil
        armed = false
        applied = nil
        let duration = max(0, track.effectiveDurationSeconds)
        a = min(duration, max(0, selection?.mediaRange?.lowerBound ?? 0))
        b = min(duration, max(a, selection?.mediaRange?.upperBound ?? duration))
    }

    func adjust(_ value: Double, end: Bool, duration: Double) {
        let minimum = TrackPracticeLoop.minimumLoopDurationSeconds
        if end { b = min(duration, max(a+minimum, value)) }
        else { a = max(0, min(b-minimum,value)) }
    }

    func loop(_ track: Track) -> TrackPracticeLoop {
        TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath,
                          cueTrackNumber: track.cueTrackNumber, name: name.isEmpty ? track.displayTitle : name,
                          startSeconds: a, endSeconds: b)
    }

    /// Nil when it is saved already: a second click made a second loop with the same name and times.
    func loopToSave(_ track: Track) -> TrackPracticeLoop? {
        let made = self.loop(track)
        guard !loops.contains(where: {
            $0.trackID == made.trackID && $0.name == made.name && $0.startSeconds == made.startSeconds && $0.endSeconds == made.endSeconds
        }) else { return nil }
        loops.append(made)
        return made
    }

    func rehearse(_ track: Track, engine: AudioPlaybackEngine) async throws {
        guard engine.currentTrack?.id == track.id else { throw MusicWorkspaceError.unavailable }
        guard !engine.isProtectedOutputBypassingDSP else { throw MusicWorkspaceError.protectedOutput }
        let plan = ramp && drive.mode == .lock ? training : nil
        var request = drive
        if let plan { request.rate = RehearsalMath.rate(pass: 0, plan: plan) }
        applied = try await engine.applyDrive(request)
        guard engine.currentTrack?.id == track.id, !Task.isCancelled else { throw CancellationError() }
        try await engine.arm(loop: loop(track), plan: plan)
        armed = true
        pass = plan == nil ? nil : engine.practicePassIndex
        if engine.status == .paused { engine.resume() }
    }
}

struct MusicSpectrum: View {
    let envelope: WaveformEnvelope
    let dark: Bool
    var body: some View {
        Canvas { c, size in
            let columns = SpectralWaveformLayout.columns(peaks: envelope.peaks, rms: envelope.rms,
                spectralBins: envelope.spectralBins, targetColumns: max(1, Int(size.width*2)))
            let width = size.width/CGFloat(max(1,columns.count))
            for (i, column) in columns.enumerated() {
                let h = CGFloat(column.peak)*size.height
                let shade = SpectralWaveformLayout.inkColor(for: column.bin, isDark: dark, presentation: .referenceSpectral)
                let rect = CGRect(x: width*CGFloat(i), y: (size.height-h)/2, width: width, height: h)
                c.fill(Path(rect), with: .color(shade.color))
            }
        }.accessibilityHidden(true)
    }
}

struct RehearsalView: View {
    let workspace: MusicWorkspace
    let page: MusicPage
    let ink: WaveKReferencePalette
    var deck: RehearsalDeck { page.deck }
    var engine: AudioPlaybackEngine? { workspace.state?.playbackEngine }
    @State private var draggingEnd: Bool?
    @State private var driveApplyTask: Task<Void, Never>? = nil

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        if let state = workspace.state {
            let engine = state.playbackEngine
            VStack(alignment: .leading, spacing: 12) {
            if let track = page.track {
                HStack {
                    Button(deck.showSleeve ? MusicSurface.rehearsal.musicTitle : musicText("deck.gatefold", "Gatefold")) {
                        deck.showSleeve.toggle()
                    }
                    Text(track.album).font(.headline)
                    Spacer()
                    if deck.showSleeve {
                        Button(deck.fraction < 0.5 ? musicText("deck.open", "Open gatefold") : musicText("deck.close", "Close gatefold")) {
                            withAnimation(reduceMotion ? nil : .interpolatingSpring(mass: 1, stiffness: 1024, damping: 64)) {
                                deck.fraction = deck.fraction < 0.5 ? 1 : 0
                            }
                        }
                        Button(musicText("flight.compare", "Edition Compare")) {
                            state.openEditionCompare(trackA: track)
                        }
                    } else {
                        Menu(musicText("deck.loops", "Saved loops")) {
                            ForEach(deck.loops) { loop in
                                Button(loop.name) {
                                    deck.name = loop.name; deck.a = loop.startSeconds; deck.b = loop.endSeconds
                                    changed(track)
                                }
                            }
                        }.fixedSize().disabled(deck.loops.isEmpty)
                    }
                }
                if deck.showSleeve {
                    GatefoldView(workspace: workspace, page: page, track: track, ink: ink)
                } else {
                    calipers(track)
                    parameters(track)
                    ramp
                    controls(track)
                }
            } else {
                Text(musicText("deck.choose", "Select a track to rehearse."))
            }
        }
        .task(id: page.track?.id) {
            guard let track = page.track else { return }
            let isSame = deck.sourceID == track.id
            // Leaving the page stops the reading of the waveform, so it goes on when the page is shown again.
            if isSame, deck.waveform != nil { return }
            if !isSame { deck.load(track, selection: page.selection) }
            guard let db = workspace.state?.database else { return }
            deck.loops = (try? await db.fetchPracticeLoops(forTrackID: track.id)) ?? []
            if engine.armedPracticeLoop?.trackID == track.id {
                deck.armed = true
                deck.applied = engine.effectivePracticeRatios
                deck.pass = engine.armedTrainingPlan == nil ? nil : engine.practicePassIndex
            }
            guard !Task.isCancelled, LocalMapScan.readable(track) else { return }
            do {
                let data = try await WaveformAnalyzer().analyzeSpectral(for: track)
                if !Task.isCancelled { deck.waveform = data }
            } catch { if !Task.isCancelled { page.message = error.plainText } }
        }
        .task {
            for await boundary in engine.boundaries() {
                guard !Task.isCancelled else { break }
                if engine.armedPracticeLoop?.trackID == page.track?.id, engine.armedTrainingPlan != nil {
                    deck.pass = boundary.passIndex
                    deck.applied = engine.effectivePracticeRatios
                }
            }
        }
        .onReceive(engine.$armedPracticeLoop) { loop in
            if deck.armed, loop?.trackID != page.track?.id { deck.armed = false; deck.pass = nil }
        }
        .onChange(of: deck.drive) { _, _ in
            if let track = page.track {
                scheduleReapplyDriveIfArmed(track)
            }
        }
        .onChange(of: deck.ramp) { _, _ in
            if let track = page.track, deck.armed {
                scheduleReapplyRampIfArmed(track)
            }
        }
            .onDisappear {
                driveApplyTask?.cancel()
                driveApplyTask = nil
            }
        }
    }

    private func scheduleReapplyDriveIfArmed(_ track: Track) {
        guard let engine, deck.armed, engine.currentTrack?.id == track.id, !engine.isProtectedOutputBypassingDSP else { return }
        if deck.ramp {
            scheduleReapplyRampIfArmed(track)
            return
        }
        let requested = deck.drive
        driveApplyTask?.cancel()
        driveApplyTask = Task {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled, deck.armed, !deck.ramp, engine.currentTrack?.id == track.id else { return }
            do {
                let applied = try await engine.applyDrive(requested)
                if !Task.isCancelled {
                    deck.applied = applied
                    deck.pass = nil
                }
            } catch {
                if !Task.isCancelled {
                    page.message = error.plainText
                }
            }
        }
    }

    private func scheduleReapplyRampIfArmed(_ track: Track) {
        guard let engine, deck.armed, engine.currentTrack?.id == track.id, !engine.isProtectedOutputBypassingDSP else { return }
        driveApplyTask?.cancel()
        driveApplyTask = Task {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled, deck.armed, engine.currentTrack?.id == track.id else { return }
            do {
                try await deck.rehearse(track, engine: engine)
                if !Task.isCancelled && !deck.ramp {
                    deck.pass = nil
                }
            } catch {
                if !Task.isCancelled {
                    page.message = error.plainText
                }
            }
        }
    }

    private func calipers(_ track: Track) -> some View {
        let duration = max(0.001, track.effectiveDurationSeconds)
        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack {
                if let envelope = deck.waveform {
                    MusicSpectrum(envelope: envelope, dark: ink == .dark).padding(.vertical, 34)
                }
                Canvas { c, size in
                    for i in 0...50 {
                        let x = width * CGFloat(i) / 50
                        let big = i % 5 == 0
                        let h: CGFloat = big ? 14 : 6
                        c.fill(Path(CGRect(x: x, y: 0, width: 0.75, height: h)), with: .color(ink.secondaryInk.color))
                        if big {
                            let text = Text(shownNumber("%.2f", duration * Double(i) / 50)).font(.caption.monospacedDigit())
                            c.draw(text, at: .init(x: x, y: 23), anchor: i == 0 ? .leading : i == 50 ? .trailing : .center)
                        }
                    }
                    for end in [false, true] {
                        let x = width * (end ? deck.b : deck.a) / duration
                        var jaw = Path()
                        jaw.move(to: .init(x: x, y: 0)); jaw.addLine(to: .init(x: x, y: size.height - 3))
                        jaw.addLine(to: .init(x: x + (end ? -22 : 22), y: size.height - 3))
                        c.stroke(jaw, with: .color(ink.celadonHigh.color), lineWidth: 3)
                        c.draw(Text(end ? "B" : "A").bold(), at: .init(x: x + (end ? -11 : 11), y: size.height - 16))
                    }
                }
                if let state = workspace.state {
                    RehearsalPlayheadOverlay(
                        playbackProgress: state.playbackProgress,
                        trackID: track.id,
                        currentTrackID: state.currentTrack?.id,
                        overridePosition: deck.position,
                        duration: duration,
                        ink: ink
                    )
                }
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let t = duration*v.location.x/width
                if draggingEnd == nil { draggingEnd = abs(t-deck.b) < abs(t-deck.a) }
                deck.targetB = draggingEnd == true
                deck.adjust(t, end: deck.targetB, duration: duration)
            }.onEnded { _ in draggingEnd = nil; changed(track) })
        }.frame(minHeight: 110)
        .quietFocusable()
        .onKeyPress(keys: [.leftArrow,.rightArrow]) { key in
            let offset = (key.modifiers.contains(.shift) ? 0.25 : 0.01) * (key.key == .leftArrow ? -1.0 : 1.0)
            deck.adjust((deck.targetB ? deck.b : deck.a)+offset, end: deck.targetB, duration: duration)
            changed(track)
            return .handled
        }
    }

    private func changed(_ track: Track) {
        if deck.armed {
            deck.armed = false
            deck.pass = nil
            Task {
                if let engine, engine.armedPracticeLoop?.trackID == track.id {
                    await engine.disarm()
                }
            }
        }
        if deck.b > deck.a {
            page.selection = MusicSelection(libraryID: workspace.libraryID, trackID: track.id, mediaRange: deck.a..<deck.b,
                                            editionID: page.selection?.editionID)
        }
    }

    private func endpoint(_ end: Bool, _ track: Track) -> some View {
        let isTargeted = (deck.targetB == end)
        return HStack(spacing: 4) {
            Button {
                deck.targetB = end
            } label: {
                Text(end ? "B" : "A")
                    .font(.system(size: 12, weight: isTargeted ? .bold : .medium, design: .monospaced))
                    .frame(width: 22, height: 22)
                    .foregroundStyle(isTargeted ? ink.instrumentPaper.color : ink.primaryInk.color)
                    .background(isTargeted ? ink.primaryInk.color : Color.clear)
                    .overlay(Rectangle().stroke(isTargeted ? ink.primaryInk.color : ink.secondaryInk.color.opacity(0.75), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isTargeted ? .isSelected : [])
            TextField("", value: Binding(get: { end ? deck.b : deck.a }, set: {
                deck.adjust($0, end: end, duration: track.effectiveDurationSeconds); changed(track)
            }), format: .number.precision(.fractionLength(3))).frame(width: 82)
                .accessibilityLabel(end ? musicText("deck.b", "Loop end") : musicText("deck.a", "Loop start"))
            Text("s")
        }
    }

    private func parameters(_ track: Track) -> some View {
        @Bindable var deck = deck
        let tape = deck.drive.mode == .tape
        let ratios = try? RehearsalMath.ratios(for: deck.drive)
        return VStack(spacing: 14) {
            HStack {
                endpoint(false, track)
                endpoint(true, track)
                Spacer()
                TextField(musicText("deck.name", "Loop name"), text: $deck.name).frame(maxWidth: 230)
                Button(musicText("save", "Save")) {
                    guard let db = workspace.state?.database, let loop = deck.loopToSave(track) else { return }
                    Task {
                        do {
                            try await db.upsertPracticeLoop(loop)
                            deck.loops = try await db.fetchPracticeLoops(forTrackID: track.id)
                            workspace.state?.refreshPracticeLoopsForCurrentTrack()
                        } catch {
                            deck.loops.removeAll { $0.id == loop.id }
                            page.message = error.plainText
                        }
                    }
                }.disabled(deck.b-deck.a < TrackPracticeLoop.minimumLoopDurationSeconds)
            }
            Divider()
            HStack(spacing: 20) {
                HStack(spacing: 0) {
                    ForEach([PracticeDriveMode.tape, PracticeDriveMode.lock], id: \.self) { mode in
                        let selected = deck.drive.mode == mode
                        Button {
                            guard deck.drive.mode != mode else { return }
                            deck.drive.mode = mode
                            deck.drive.rate = 1
                            deck.ramp = false
                            if mode == .tape { deck.drive.fineTrimCents = 0; deck.drive.targetReferenceHz = nil }
                        } label: {
                            Text(mode == .tape ? musicText("deck.tape", "Tape") : musicText("deck.lock", "Lock pitch"))
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 26)
                                .foregroundStyle(selected ? ink.instrumentPaper.color : ink.primaryInk.color)
                                .background(selected ? ink.primaryInk.color : Color.clear)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .overlay(Rectangle().stroke(ink.secondaryInk.color, lineWidth: 0.75))
                Text(tape ? "−12%" : "0.5×")
                Slider(value: $deck.drive.rate, in: tape ? 0.88...1.12 : 0.5...1.5, step: 0.001)
                    .disabled(deck.ramp).accessibilityLabel(musicText("deck.speed", "Speed"))
                Text(tape ? "+12%" : "1.5×")
                Text(shownNumber("%.3f×",deck.ramp ? deck.applied?.effectiveMediaRate ?? 0.75 : deck.drive.rate))
                    .font(.system(size: 22,weight: .medium,design: .monospaced))
                Text(shownNumber("%+.2f¢", ratios?.appliedPitchCents ?? 0))
            }
            HStack(spacing: 12) {
                Stepper("A \(deck.drive.sourceReference.hz.formatted()) Hz", value: Binding(
                    get: { deck.drive.sourceReference.hz }, set: { deck.drive.sourceReference = .custom(hz: $0) }
                ), in: 415...466)
                AccentToggle("→ 432 Hz", isOn: Binding(get: { deck.drive.targetReferenceHz != nil },
                    set: { deck.drive.targetReferenceHz = $0 ? 432 : nil }))
                Spacer()
                Text("−50¢")
                Slider(value: $deck.drive.fineTrimCents, in: -50...50, step: 1).frame(maxWidth: 300)
                    .accessibilityLabel(musicText("deck.trim", "Fine tuning"))
                Text("+50¢")
                Text(String(format: "%+.0f¢",deck.drive.fineTrimCents))
            }.disabled(tape)
        }.monospacedDigit()
    }

    private var ramp: some View {
        @Bindable var deck = deck
        return HStack(spacing: 0) {
            AccentToggle(musicText("deck.ramp", "Speed ramp"), isOn: $deck.ramp).disabled(deck.drive.mode == .tape).padding(.trailing, 24)
            ForEach(0..<6, id: \.self) { index in
                let active = deck.pass.map { min($0,5) == index } ?? false
                let value = Int((RehearsalMath.rate(pass: index, plan: deck.training)*100).rounded())
                Text("\(value)%").font(.system(size: 16, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .foregroundStyle(active ? ink.instrumentPaper.color : ink.primaryInk.color)
                    .background(active ? ink.celadonHigh.color : ink.instrumentPaper.color)
                    .overlay(Rectangle().stroke(ink.secondaryInk.color,lineWidth: 0.5))
            }
        }.padding(.vertical, 8)
    }

    private func controls(_ track: Track) -> some View {
        HStack {
            if let pass = deck.pass { Text("\(musicText("deck.pass", "Pass")) \(pass+1)") }
            if let applied = deck.applied {
                Text(shownNumber("%.3f×   %+.2f¢",applied.effectiveMediaRate,applied.appliedPitchCents))
            }
            Spacer()
            Button(musicText("deck.restore", "Restore playback")) {
                guard !deck.loading, let engine else { return }
                deck.loading = true
                Task {
                    defer { deck.loading = false }
                    await engine.restorePracticePlayback()
                    deck.drive = .unity; deck.applied = nil; deck.pass = nil; deck.armed = false; deck.ramp = false
                }
            }
            .disabled(deck.loading)
            Button(musicText("deck.start", "Start loop")) {
                guard !deck.loading, let state = workspace.state, !state.blockedByBlindTest() else { return }
                Task {
                    deck.loading = true
                    defer { deck.loading = false }
                    do {
                        guard let state = workspace.state else { throw MusicWorkspaceError.unavailable }
                        let engine = state.playbackEngine
                        let library = workspace.libraryID
                        if engine.isProtectedOutputBypassingDSP { throw MusicWorkspaceError.protectedOutput }
                        workspace.lease?.stop(resume: false)
                        // Keep the queue: the rehearsed track plays now and the rest stays behind it.
                        if engine.currentTrack?.id != track.id {
                            guard await state.playTrackNowKeepingUpcoming(track) else {
                                throw MusicWorkspaceError.unavailable
                            }
                        }
                        guard workspace.libraryID == library, page === workspace.page else { return }
                        try await deck.rehearse(track, engine: engine)
                    } catch { page.message = error.plainText }
                }
            }.prominentButton(ink.terracottaLow).disabled(deck.loading || deck.b-deck.a < TrackPracticeLoop.minimumLoopDurationSeconds)
        }
    }
}

/// Isolated 5 Hz playback position observer so the Rehearsal caliper playhead moves smoothly during playback.
private struct RehearsalPlayheadOverlay: View {
    @ObservedObject var playbackProgress: PlaybackProgressState
    let trackID: UUID
    let currentTrackID: UUID?
    let overridePosition: Double?
    let duration: Double
    let ink: WaveKReferencePalette

    var body: some View {
        let position = overridePosition ?? (currentTrackID == trackID ? playbackProgress.currentTimeSeconds : nil)
        GeometryReader { proxy in
            if let position {
                let frac = max(0.0, min(1.0, position / max(0.001, duration)))
                Rectangle()
                    .fill(ink.terracottaLow.color)
                    .frame(width: 2, height: max(0, proxy.size.height - 64))
                    .offset(x: proxy.size.width * frac, y: 32)
            }
        }
        .allowsHitTesting(false)
    }
}
