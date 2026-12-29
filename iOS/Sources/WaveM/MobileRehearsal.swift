import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct MusicSpectralStrip: View {
    let envelope: WaveformEnvelope?
    let fallback: [Float]
    let progress: Double
    let loupe: Bool
    var alignment: EditionAlignmentResult? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let count = max(1, Int(size.width / 1.6))
            let peaks = envelope?.peaks ?? fallback
            let rms = envelope?.rms ?? []
            let bins = envelope?.spectralBins
            let dark = scheme == .dark
            let ink = WaveKReferencePalette.resolved(isDark: dark)
            let window = loupe ? SpectralWaveformLayout.loupeWindow(peaks: peaks, rms: rms,
                spectralBins: bins, progress: progress, targetColumns: count) : nil
            let columns = window?.columns ?? SpectralWaveformLayout.columns(peaks: peaks, rms: rms,
                spectralBins: bins, targetColumns: count)
            let pitch = size.width / CGFloat(max(1,columns.count))
            let mid = size.height / 2
            for i in columns.indices {
                var source = i
                if let alignment, !loupe {
                    // Both catalogue masters are exactly six seconds at 44.1 kHz.
                    let t = alignment.mappedPositionInB(fromA: 6*Double(i)/Double(count))
                    source = Int((t*Double(count)/6).rounded())
                }
                guard columns.indices.contains(source) else { continue }
                let column = columns[source]
                let h = mid * CGFloat(column.peak)
                let color = SpectralWaveformLayout.inkColor(for: column.bin, isDark: dark, presentation: .referenceSpectral)
                context.fill(Path(CGRect(x: CGFloat(i)*pitch, y: mid-h, width: max(1,pitch-0.5), height: h*2)),
                             with: .color(color.color))
            }
            let x = size.width * (window?.centerFraction ?? progress)
            context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(ink.terracottaLow.color))
        }.accessibilityHidden(true)
    }
}

@MainActor
struct MobileRehearsal: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @ObservedObject var player: MobilePlaybackController
    let track: Track
    let initial: Range<Double>?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var envelope: WaveformEnvelope?
    @State private var a = 0.0
    @State private var b = 0.0
    @State private var head = 0.0
    @State private var drive = PracticeDrive.unity
    @State private var pass: Int?
    @State private var effective: Double?
    @State private var target = Target.head
    @State private var fine = true
    @State private var dragging = false
    @GestureState private var isWaveformGestureActive = false
    @GestureState private var isFlywheelGestureActive = false
    @FocusState private var focusedField: TimeField?
    @State private var ramp = false
    @State private var measured: Double?
    @State private var loopName = ""
    @State private var renaming: TrackPracticeLoop?
    @State private var loopToDelete: TrackPracticeLoop?
    @State private var wheel = MechanicalDetents()
    @State private var previousAngle: Double?
    @State private var previousTime = 0.0
    @State private var velocity = 0.0
    @State private var offset = 0.0
    @State private var origin = 0.0
    @State private var coast: Task<Void, Never>?
    @State private var coastGeneration: UInt64 = 0
    @State private var active = false
    @State private var visit = Visit()
    @State private var initialized = false
    @State private var busy = false
    /// Tells a loop that is still being prepared that its page was closed.
    private final class Visit { var isOver = false }
    private enum Target: String, CaseIterable { case head, a, b }
    private enum TimeField: Hashable { case a, b }
    private var duration: Double { max(0,track.effectiveDurationSeconds) }
    private var step: Double { fine ? 0.01 : 0.25 }
    private var ink: WaveKReferencePalette { theme.instrument }
    private var valid: Bool { TrackPracticeLoop.isValidRange(start: a, end: b, trackDuration: duration) }
    private var current: Bool { player.currentTrack?.id == track.id }
    private var value: Double { target == .head ? head : target == .a ? a : b }
    private var rateBounds: ClosedRange<Double> { drive.mode == .tape ? 0.88...1.12 : 0.5...1.5 }
    private var isInteracting: Bool { dragging || isWaveformGestureActive || isFlywheelGestureActive }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                waveform
                Picker(wm("deck.target"), selection: $target) {
                    Text(wm("deck.head")).tag(Target.head)
                    Text("A").tag(Target.a)
                    Text("B").tag(Target.b)
                }.pickerStyle(.segmented)
                Picker(wm("deck.step"), selection: $fine) {
                    Text(wm("deck.fine")).tag(true)
                    Text(wm("deck.coarse")).tag(false)
                }.pickerStyle(.segmented)
                flywheel
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        timeField("A", field: .a, bound: $a)
                        timeField("B", field: .b, bound: $b)
                        saveLoopButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            timeField("A", field: .a, bound: $a)
                            timeField("B", field: .b, bound: $b)
                        }
                        saveLoopButton
                    }
                }
                Divider()
                controls
                rampScale
                saved
            }.padding(.bottom,24)
        }
        .scrollDisabled(isInteracting)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(wm("done")) { focusedField = nil }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button(wm("deck.arm")) { arm() }.disabled(!valid || busy).bold()
                Spacer()
                if current {
                    Button(player.isPlaying ? wm("pause") : wm("play")) { player.togglePlayPause() }
                    Spacer()
                }
                Button(wm("deck.restore")) { restore() }.disabled(!active)
            }.frame(minHeight: 48).background(ink.instrumentPaper.color)
        }
        .onAppear {
            visit.isOver = false
            guard !initialized else { return }
            initialized = true
            let start = initial?.lowerBound ?? (current ? player.abLoopStartSeconds : nil) ?? 0
            a = min(start,max(0,duration-0.251))
            b = min(duration,initial?.upperBound ?? (current ? player.abLoopEndSeconds : nil) ?? (a+8))
            head = current ? player.currentTime : a
            wheel.prepare()
        }
        .onReceive(player.clock.$currentTime) { time in if current && !isInteracting { head = time } }
        .onChange(of: player.currentTrack?.id) { _, id in if id != track.id { active = false; pass = nil; effective = nil } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { wheel.stop() }
        }
        .onChange(of: isWaveformGestureActive) { _, active in
            if !active && dragging {
                dragging = false
            }
        }
        .onChange(of: isFlywheelGestureActive) { _, active in
            if !active {
                previousAngle = nil
                velocity = 0
                if coast == nil && dragging {
                    dragging = false
                }
            }
        }
        .task {
            guard track.canListenLocally else { return }
            let rev = MapMeasurementWriter.TrackRevision.resolve(for: track)
            if let info = try? await workspace.store.database.fetchHarmonicAnalysis(trackID: track.id),
               info.isFresh(fileSize: rev.fileSize, modificationTime: rev.modificationTime),
               info.confidence >= 0.6, (415...466).contains(info.referencePitchHz) { measured = info.referencePitchHz }
            if current, let cached = player.waveform.envelope { envelope = cached }
            else { envelope = try? await WaveformAnalyzer().analyzeSpectral(for: track) }
        }
        .task {
            for await boundary in player.engine.boundaries() {
                guard current, active, player.engine.armedPracticeLoop?.trackID == track.id else { continue }
                pass = boundary.passIndex
                effective = boundary.effectiveRate
                if UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: passText)
                }
            }
        }
        .onDisappear {
            visit.isOver = true
            coastGeneration &+= 1
            coast?.cancel()
            coast = nil
            dragging = false
            previousAngle = nil
            wheel.stop()
            restore()
        }
        .alert(wm("name"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(wm("name"), text: $loopName)
            Button(wm("save")) {
                if let loop = renaming {
                    let name = loopName
                    Task {
                        guard !(await player.renamePracticeLoop(loop, name: name)) else { return }
                        workspace.error = player.markProblem
                    }
                }
                renaming = nil
            }
            Button(wm("cancel"), role: .cancel) {}
        }
    }

    private var loopDeletionTitle: String {
        guard let loopToDelete else { return wm("remove") }
        return String(localized: "Delete \"\(loopToDelete.name)\"?")
    }

    private var waveform: some View {
        VStack(alignment: .leading) {
            Text(shownNumber("%02d     %.3f / %.3f s", track.trackNumber ?? 0, head, duration)).monospacedDigit()
            GeometryReader { geo in
                let width = max(1,geo.size.width)
                let total = max(0.001,duration)
                ZStack(alignment: .leading) {
                    MusicSpectralStrip(envelope: envelope, fallback: track.waveformPeaks, progress: head/total, loupe: false)
                    Rectangle().fill(ink.celadonHigh.color.opacity(0.12))
                        .frame(width: max(0,(b-a)/total*width)).offset(x: a/total*width)
                    ForEach([Target.a,.b], id: \.self) { side in
                        let x = (side == .a ? a : b)/total*width
                        Rectangle().fill(ink.terracottaLow.color).frame(width: 3)
                            .overlay(alignment: side == .a ? .topLeading : .bottomTrailing) {
                                Text(side == .a ? "A" : "B").bold().padding(4)
                                    .foregroundStyle(ink.instrumentPaper.color).background(ink.terracottaLow.color)
                                    .fixedSize()
                            }.offset(x: min(width-3,x))
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isWaveformGestureActive) { _, state, _ in state = true }
                        .onChanged { drag in
                            if !dragging {
                                coastGeneration &+= 1
                                coast?.cancel()
                                coast = nil
                                let touch = drag.startLocation.x / width * total
                                if min(abs(touch - a), abs(touch - b)) <= 22 / width * total {
                                    target = abs(touch - a) < abs(touch - b) ? .a : .b
                                } else { target = .head }
                            }
                            dragging = true
                            set(drag.location.x / width * total)
                        }
                        .onEnded { _ in finish() }
                )
            }.frame(height: 92)
            if isInteracting {
                MusicSpectralStrip(envelope: envelope, fallback: track.waveformPeaks,
                                   progress: value/max(0.001,duration), loupe: true).frame(height: 44)
            }
        }
    }

    private var saveLoopButton: some View {
        Button(wm("save")) {
            guard !busy else { return }
            focusedField = nil
            busy = true // a second tap would keep the same loop twice
            workspace.perform {
                defer { busy = false }
                try await ensureTrack()
                player.abLoopStartSeconds = a
                player.abLoopEndSeconds = b
                guard await player.saveCurrentPracticeLoop() == nil else { return }
                workspace.error = player.markProblem ?? MobileMusicError.invalid.plainText
            }
        }.disabled(!valid || busy).buttonStyle(MobileTextButtonStyle())
    }

    private func timeField(_ label: String, field: TimeField, bound: Binding<Double>) -> some View {
        let clamped = Binding<Double>(
            get: { bound.wrappedValue },
            set: { newValue in
                let safe = newValue.isFinite ? min(duration, max(0, newValue)) : 0
                bound.wrappedValue = safe
            }
        )
        return HStack(spacing: 4) {
            Text(label)
            TextField(label, value: clamped, format: .number.precision(.fractionLength(3)))
                .focused($focusedField, equals: field)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .textFieldStyle(.roundedBorder)
                .onChange(of: bound.wrappedValue) { _, newValue in
                    let safe = newValue.isFinite ? min(duration, max(0, newValue)) : 0
                    if safe != newValue { bound.wrappedValue = safe }
                    if !dragging { boundsChanged() }
                }
        }
    }

    private var flywheel: some View {
        HStack {
            Button { nudge(-1) } label: { Image(systemName: "minus").frame(width: 44,height: 44) }
                .accessibilityLabel(wm("deck.step") + " −")
                // In the fields for A and B the arrows belong to the text.
                .keyboardShortcut(focusedField == nil ? KeyboardShortcut(.leftArrow, modifiers: []) : nil)
            Spacer()
            ZStack {
                Canvas { context, size in
                    let r = size.width/2
                    context.translateBy(x: r, y: r)
                    for i in 0..<MechanicalDetents.teeth {
                        let major = i.isMultiple(of: 10)
                        let h: CGFloat = major ? 20 : 9
                        context.fill(Path(CGRect(x: -1, y: -r, width: major ? 3 : 1, height: h)),
                                     with: .color(major ? ink.primaryInk.color : ink.secondaryInk.color))
                        context.rotate(by: .degrees(6))
                    }
                }.rotationEffect(.degrees(reduced ? 0 : offset * 6))
                Text(shownNumber("%.3f s",value)).font(.body.monospacedDigit()).bold()
            }
            .frame(width: 156,height: 156).contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isFlywheelGestureActive) { _, state, _ in state = true }
                    .onChanged { event in
                        let x = event.location.x - 78, y = event.location.y - 78
                        coastGeneration &+= 1
                        coast?.cancel()
                        coast = nil
                        guard hypot(x, y) > 28 else { previousAngle = nil; velocity = 0; return }
                        let angle = atan2(y, x)
                        let now = ProcessInfo.processInfo.systemUptime
                        defer { previousAngle = angle; previousTime = now }
                        guard let previousAngle else {
                            dragging = true; velocity = 0; offset = 0; origin = value; wheel.reset()
                            return
                        }
                        let delta = atan2(sin(angle - previousAngle), cos(angle - previousAngle)) * 30 / Double.pi
                        let old = offset
                        offset += delta
                        let requested = origin + offset.rounded() * step
                        let tooth = wheel.crossDetent(from: old, to: offset, endpoint: requested <= 0 || requested >= duration)
                        set(origin + Double(tooth) * step)
                        velocity = delta * step / max(0.001, now - previousTime)
                    }
                    .onEnded { _ in
                        previousAngle = nil
                        if target == .head && !reduced && abs(velocity) > 0.1 { coastHead() }
                        else { finish() }
                    }
            )
            .accessibilityElement().accessibilityLabel(wm("deck.step"))
            .accessibilityValue(shownNumber("%.3f s",value))
            .accessibilityAdjustableAction { nudge($0 == .increment ? 1 : -1) }
            Spacer()
            Button { nudge(1) } label: { Image(systemName: "plus").frame(width: 44,height: 44) }
                .accessibilityLabel(wm("deck.step") + " +")
                .keyboardShortcut(focusedField == nil ? KeyboardShortcut(.rightArrow, modifiers: []) : nil)
        }
    }

    private func coastHead() {
        coast?.cancel()
        coastGeneration &+= 1
        let generation = coastGeneration
        let start = ProcessInfo.processInfo.systemUptime, base = head, speed = velocity
        coast = Task {
            defer {
                if coastGeneration == generation {
                    dragging = false
                    coast = nil
                }
            }
            while !Task.isCancelled {
                let time = ProcessInfo.processInfo.systemUptime - start
                let travel = RehearsalMath.integrateWheelCoast(initialVelocity: speed, elapsedSeconds: time)
                head = min(duration, max(0, base + travel))
                if time >= 0.35 || head == 0 || head == duration || abs(travel) >= 2 {
                    if coastGeneration == generation { finish() }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    private func nudge(_ direction: Double) {
        coastGeneration &+= 1
        coast?.cancel()
        coast = nil
        dragging = true
        set(value + step*direction)
        finish()
    }

    private func set(_ time: Double) {
        switch target {
        case .head: head = max(0,min(duration,time))
        case .a: a = max(0,min(b-0.251,time))
        case .b: b = min(duration,max(a+0.251,time))
        }
    }

    private func finish() {
        guard dragging else { return }
        dragging = false
        if target == .head { if current { player.seek(to: head) } }
        else { boundsChanged() }
    }

    private func boundsChanged() {
        if valid { workspace.select(track.id, range: a..<b) }
        if active { restore() }
    }

    @ViewBuilder private var controls: some View {
        Picker(wm("deck.title"), selection: $drive.mode) {
            Text(wm("deck.tape")).tag(PracticeDriveMode.tape)
            Text(wm("deck.lock")).tag(PracticeDriveMode.lock)
        }.pickerStyle(.segmented).onChange(of: drive.mode) { _, mode in
            if mode == .tape {
                drive = PracticeDrive(mode: .tape, rate: min(1.12,max(0.88,drive.rate)))
                ramp = false
            }
        }
        let bounds = rateBounds
        Slider(
            value: Binding(
                get: { min(bounds.upperBound, max(bounds.lowerBound, drive.rate)) },
                set: { drive.rate = min(bounds.upperBound, max(bounds.lowerBound, $0)) }
            ),
            in: bounds,
            step: 0.01
        )
            .accessibilityLabel(wm("deck.rate")).disabled(ramp)
            .onChange(of: drive.rate) { old, new in
                let activeBounds = rateBounds
                wheel.reset()
                wheel.crossDetent(
                    from: old * 100,
                    to: new * 100,
                    endpoint: abs(new - 1) < 1e-6 || abs(new - activeBounds.lowerBound) < 1e-6 || abs(new - activeBounds.upperBound) < 1e-6
                )
            }
        if drive.mode == .lock {
            Menu {
                Button(wm("deck.assume")) { drive.sourceReference = .assumeA440 }
                if let measured {
                    Button(wm("deck.measured") + shownNumber(" %.2f Hz",measured)) {
                        drive.sourceReference = .measured(hz: measured, provenance: "Wave L")
                    }
                }
            } label: {
                Text(drive.sourceReference == .assumeA440 ? wm("deck.assume") :
                        shownNumber("A %.2f Hz",drive.sourceReference.hz)).frame(minHeight: 44)
            }
            Stepper(wm("deck.source") + String(format:" %.1f Hz",drive.sourceReference.hz),
                    value: Binding(get: { drive.sourceReference.hz }, set: { drive.sourceReference = .custom(hz: $0) }),
                    in: 415...466, step: 0.5)
            Toggle(wm("deck.target") + " · 432 Hz", isOn: Binding(get: { drive.targetReferenceHz != nil },
                                                               set: { drive.targetReferenceHz = $0 ? 432 : nil }))
            if let hz = drive.targetReferenceHz {
                Stepper(shownNumber("A %.1f Hz",hz),
                        value: Binding(get: { drive.targetReferenceHz ?? 432 }, set: { drive.targetReferenceHz = $0 }),
                        in: 415...466, step: 0.5)
            }
            Stepper(String(format: "%+.0f ¢",drive.fineTrimCents), value: $drive.fineTrimCents, in: -50...50)
            Toggle(wm("deck.ramp"), isOn: $ramp)
        } else { Text(wm("deck.coupled")).font(.caption) }
        if let ratios = try? RehearsalMath.ratios(for: drive) {
            Text(shownNumber("%.2f×  ·  %+.2f ¢", ramp ? 0.75 : drive.rate, ratios.appliedPitchCents))
                .monospacedDigit()
        }
    }

    private var passText: String {
        String(format: wm("deck.pass"), Int64((pass ?? 0)+1)) + shownNumber("  ·  %.2f×",effective ?? 1)
    }

    @ViewBuilder private var rampScale: some View {
        if ramp {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach([75,80,85,90,95,100], id: \.self) { speed in
                    let selected = effective.map { Int(clamped: ($0*100).rounded()) == speed } ?? false
                    Text(String(speed)).font(.body.monospacedDigit())
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? ink.instrumentPaper.color : ink.primaryInk.color)
                        .background(selected ? ink.celadonHigh.color : Color.clear)
                        .overlay(Rectangle().stroke(ink.primaryInk.color,lineWidth: 0.5))
                }
            }
        }
        if active { Text(passText).bold().monospacedDigit() }
    }

    private var saved: some View {
        savedLoops.confirmationDialog(
            loopDeletionTitle,
            isPresented: Binding(get: { loopToDelete != nil }, set: { if !$0 { loopToDelete = nil } }),
            titleVisibility: .visible,
            presenting: loopToDelete
        ) { loop in
            Button(wm("remove"), role: .destructive) { Task { await player.deletePracticeLoop(id: loop.id) } }
            Button(wm("cancel"), role: .cancel) {}
        }
    }

    private var savedLoops: some View {
        VStack(alignment: .leading, spacing: 12) {
            savedLoopRows
        }
    }

    @ViewBuilder private var savedLoopRows: some View {
        if current {
            ForEach(player.currentTrackPracticeLoops) { loop in
                HStack {
                    Button(loop.name) {
                        a = loop.startSeconds
                        b = loop.endSeconds
                        boundsChanged()
                    }.buttonStyle(MobileTextButtonStyle())
                    Spacer()
                    Menu {
                        Button(wm("name")) { loopName = loop.name; renaming = loop }
                        Button(wm("remove"), role: .destructive) { loopToDelete = loop }
                    } label: { Image(systemName: "ellipsis").frame(width: 44,height: 44) }.accessibilityLabel(wm("edit"))
                }
            }
        }
    }

    private func ensureTrack() async throws {
        await player.privateListen.waitForRestoration()
        guard track.canListenLocally, !player.hasPrivateAudition else { throw MobileMusicError.unavailable }
        if !current { await player.play(tracks: [track], startingAt: 0, sourceLabel: nil, elapsedSeconds: a) }
        guard current, player.lastPlaybackError == nil else { throw MobileMusicError.unavailable }
    }

    private func arm() {
        busy = true
        let visit = visit
        workspace.perform {
            defer { busy = false }
            try await ensureTrack()
            let loop = TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath,
                                         cueTrackNumber: track.cueTrackNumber, name: player.nextDefaultPracticeLoopName(),
                                         startSeconds: a, endSeconds: b)
            try await player.armPractice(loop, drive: drive, plan: ramp ? TrainingPlan() : nil)
            guard !visit.isOver else {
                await player.restorePractice()
                return
            }
            active = true
            pass = 0
            effective = player.engine.effectivePracticeRatios.effectiveMediaRate
            if !player.isPlaying { player.resumePlayback() }
        }
    }

    private func restore() {
        guard active else { return }
        active = false
        pass = nil
        effective = nil
        if player.engine.armedPracticeLoop?.trackID == track.id {
            Task { await player.restorePractice() }
        }
    }
}
