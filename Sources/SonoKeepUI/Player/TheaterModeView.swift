import AppKit
import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// The library stays mounted, retaining its split views, selection, scroll anchors and tab.
struct TheaterModeView: View {
    var embedded: Bool = false
    var capturedFrame: AudioTelemetryFrame? = nil
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true
    @State private var hovered = false
    @State private var scrubbing = false
    @State private var chrome = true
    @State private var lastInput = Date()
    @State private var pausedSync = false
    @State private var sleeve: NSImage?
    @State private var portrait: NSImage?
    @FocusState private var focused: Bool
    private var listening: StudioListeningPreferences { state.studioListening }
    private var track: Track? { state.currentTrack }
    private var show: Bool { chrome || hovered || focused || scrubbing || voiceOver }
    private func wake() {
        lastInput = Date()
        chrome = true
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                p.background
                if listening.theaterStage == .albumStage, listening.theaterBackdrop != .solid,
                   let image = listening.theaterBackdrop == .artist ? portrait : sleeve {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 76).opacity(0.28).clipped()
                    p.background.opacity(0.32)
                }
                stage(geo.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 50)
                    .padding(.bottom, embedded ? 16 : (state.studioDraft == nil ? 82 : 124))
                VStack(spacing: 0) {
                    header(compact: geo.size.width < 640).onHover { hovered = $0 }.focusSection()
                    Spacer()
                    if !embedded {
                        VStack(spacing: 0) {
                            transport
                            if state.studioDraft != nil { StudioPassPreviewBar() }
                        }.onHover { hovered = $0 }.focusSection()
                    }
                }
                .focused($focused)
                .tint(p.playerAccent)
                .opacity(embedded || show ? 1 : 0).allowsHitTesting(embedded || show)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: show)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .foregroundStyle(p.ink)
            .background {
                if !embedded {
                    TheaterWindow(native: listening.theaterUseNativeFullScreen, visible: $visible) { event in
                        wake()
                        if event.type == .scrollWheel { pausedSync = true }
                        guard event.type == .keyDown, !(event.window?.firstResponder is NSTextView) else { return false }
                        if event.keyCode == 53 { state.toggleTheater(); return true }
                        if event.keyCode == 49 && !focused && event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
                            state.togglePlayPause()
                            return true
                        }
                        return false
                    }
                }
            }
            .onExitCommand {
                if embedded { state.closeEmbeddedTheater() }
            }
        }
        .onContinuousHover { if case .active = $0 { wake() } }
        .task(id: lastInput) {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            chrome = false
        }
        .task(id: track?.id) {
            pausedSync = false
            sleeve = nil
            portrait = nil
            guard let track else { return }
            if let hash = track.artworkHash {
                let image = await state.artworkCache.loadThumbnail(hash: hash, maxPixelSize: 1400, database: state.database, fallbackFilePath: track.filePath)
                guard !Task.isCancelled else { return }
                sleeve = image
            }
            let folder = URL(fileURLWithPath: track.filePath).deletingLastPathComponent()
            let data = await Task.detached(priority: .utility) { () -> Data? in
                for directory in [folder, folder.deletingLastPathComponent()] {
                    for name in ["artist.jpg", "artist.png", "artist.jpeg"] {
                        let url = directory.appendingPathComponent(name)
                        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) { return data }
                    }
                }
                return nil
            }.value
            if !Task.isCancelled { portrait = data.flatMap(NSImage.init(data:)) }
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            if embedded {
                // Tab bar already supplies the tab close affordance when multiple tabs exist;
                // only show an explicit Close button when Theater is the sole tab.
                if state.tabs.count <= 1 {
                    Button {
                        state.closeEmbeddedTheater()
                    } label: {
                        Label("Close Theater", systemImage: "xmark")
                            .labelStyle(.titleAndIcon)
                    }
                }
                Button {
                    state.expandEmbeddedTheaterToWindow()
                } label: {
                    if compact {
                        Label("Full Window", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                    } else {
                        Label("Full Window", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
                .help("Expand Theater Mode to full window")
                .accessibilityLabel("Expand Theater Mode to full window")
            } else {
                Button("Exit Theater", systemImage: "arrow.down.right.and.arrow.up.left") { state.toggleTheater() }
            }
            Spacer(minLength: 4)
            Picker("Stage", selection: state.listeningBinding(\.theaterStage, theater: true)) {
                ForEach(StudioTheaterStage.allCases) { Text($0.displayName).tag($0) }
            }.labelsHidden().fixedSize()
            if listening.theaterStage == .albumStage {
                Picker("Backdrop", selection: state.listeningBinding(\.theaterBackdrop, theater: true)) {
                    ForEach(StudioTheaterBackdrop.allCases) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
        .padding(.horizontal, compact ? 12 : 22)
        .frame(height: compact ? 40 : 48)
        .background(p.surface)
    }

    @ViewBuilder private func stage(_ size: CGSize) -> some View {
        let height = size.height - (state.studioDraft == nil ? 132 : 174)
        switch listening.theaterStage {
        case .albumStage:
            VStack(spacing: 14) {
                cover(min(size.width * 0.8, size.height * 0.58, max(80, height - 120)))
                    .shadow(color: .black.opacity(0.19), radius: 18, y: 10)
                credits.padding(.horizontal, 32).padding(.vertical, 12)
                    .background(p.surface, in: RoundedRectangle(cornerRadius: 14))
            }.padding(.horizontal)
        case .lyricsCinema, .linerNotes:
            HStack(spacing: 38) {
                VStack(spacing: 16) {
                    cover(min(size.width * 0.27, max(80, height - 180)))
                    credits
                    if listening.theaterStage == .linerNotes, let track {
                        Text([track.composerDisplay, track.genreDisplay, track.year.map(String.init) ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(p.secondaryInk)
                    }
                }.frame(width: size.width * 0.3)
                Divider()
                if listening.theaterStage == .lyricsCinema {
                    CinemaLyrics(progress: state.playbackProgress, paused: $pausedSync).id(track?.id)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Local Album Notes").font(.largeTitle.bold())
                            if let track { InspectorAlbumNotesSection(theater: true, track: track) }
                            Divider()
                            StudioUpNext()
                        }.padding()
                    }.id(track?.album)
                }
            }.padding(.horizontal, 32).padding(.vertical, 12)
        case .hifiConsole:
            HStack(spacing: 32) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) { cover(76); credits }
                    TheaterMeters(visible: visible, capturedFrame: capturedFrame)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    Text("File").font(.headline)
                    Text(state.signalPath.sourceSummary.isEmpty ? track.map { PlayerIcons.compactFormatSummary(for: $0) } ?? "No file" : state.signalPath.sourceSummary)
                    Text("Output").font(.headline)
                    Text(state.activeOutputDevice?.name ?? "System Output")
                    if !state.signalPath.outputSummary.isEmpty { Text(state.signalPath.outputSummary) }
                    Divider()
                    SignalPathPopoverView(embedded: true)
                }.padding(20).frame(width: min(330, size.width * 0.37))
                    .background(p.surface, in: RoundedRectangle(cornerRadius: 16))
            }.padding(26)
        }
    }

    private var credits: some View {
        VStack(spacing: 4) {
            Text(track?.displayTitle ?? "Not Playing").font(.system(size: 28, weight: .bold))
            Text(track?.artistDisplay ?? "SonoKeep").font(.title3.weight(.medium)).foregroundStyle(p.playerAccent)
            if let album = track?.album { Text(album).font(.body).foregroundStyle(p.secondaryInk) }
        }.lineLimit(1)
    }

    @ViewBuilder private func cover(_ size: CGFloat) -> some View {
        if let sleeve {
            Image(nsImage: sleeve).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "music.note").font(.largeTitle).frame(width: size, height: size).background(p.surface)
        }
    }

    private var transport: some View {
        HStack(spacing: 20) {
            StudioTransport()
            NowPlayingScrubBarView(progress: state.playbackProgress, fallbackDurationSeconds: track?.effectiveDurationSeconds ?? 0,
                                   onSeek: { state.seek(to: $0) }, editingChanged: { scrubbing = $0 })
        }.padding(.horizontal, 26).frame(maxWidth: 700).frame(height: 70)
            .background(p.surface, in: RoundedRectangle(cornerRadius: 18)).padding(.bottom, 10)

    }
}

struct StudioTransport: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 10 : 20) {
            if !compact {
                Button("Previous", systemImage: "backward.fill") { Task { await state.previousTrack() } }
            }
            let playing = state.playbackStatus == .playing
            Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") { state.togglePlayPause() }
                .font(.title2).foregroundStyle(p.playerAccent)
            Button("Next", systemImage: "forward.fill") { Task { await state.nextTrack() } }
        }.labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
    }
}

struct StudioUpNext: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        let start = min(state.queueTrackIDs.count, (state.queueCurrentIndex ?? -1) + 1)
        LazyVStack(alignment: .leading, spacing: 10) {
            Text("Up Next").font(.headline)
            if start == state.queueTrackIDs.count { Text("Queue is empty").foregroundStyle(.secondary) }
            ForEach(start..<state.queueTrackIDs.count, id: \.self) { index in
                Button(state.queuedTrack(for: state.queueTrackIDs[index])?.displayTitle ?? "Track \(index + 1)") {
                    Task { await state.jumpToQueueIndex(index) }
                }.buttonStyle(.plain).lineLimit(1)
            }
        }
    }
}

private struct CinemaLyrics: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var progress: PlaybackProgressState
    @Binding var paused: Bool
    @State private var lines: [SyncedLyricLine] = []
    @State private var autoResumeTask: Task<Void, Never>?

    private func renderedLineText(_ line: SyncedLyricLine, isActive: Bool) -> Text {
        let baseWeight: Font.Weight = isActive ? .bold : .regular
        guard isActive, !line.words.isEmpty else {
            return Text(line.text.isEmpty ? "…" : line.text)
                .font(.system(size: 26, weight: baseWeight))
                .foregroundStyle(isActive ? p.ink : p.secondaryInk)
        }
        let now = progress.currentTimeSeconds + 0.04
        return line.words.reduce(Text("")) { acc, word in
            let sung = word.timestampSeconds <= now
            return acc + Text(word.text)
                .font(.system(size: 26, weight: sung ? .bold : .medium))
                .foregroundStyle(sung ? p.ink : p.secondaryInk.opacity(0.65))
        }
    }

    var body: some View {
        let active = NowPlayingLyricsEngine.activeLineIndex(in: lines, at: progress.currentTimeSeconds)
        ScrollViewReader { proxy in
            VStack(alignment: .leading) {
                if lines.isEmpty {
                    if let plain = state.currentTrack?.lyricsPlain, !plain.isEmpty {
                        ScrollView { Text(plain).font(.title).lineSpacing(9).textSelection(.enabled) }
                    } else {
                        Text("No lyrics for this track").font(.title)
                        Button("Album Stage") { state.listeningBinding(\.theaterStage, theater: true).wrappedValue = .albumStage }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(lines.indices, id: \.self) { i in
                                Button {
                                    paused = false
                                    autoResumeTask?.cancel()
                                    state.seek(to: lines[i].timestampSeconds)
                                } label: {
                                    renderedLineText(lines[i], isActive: i == active)
                                        .multilineTextAlignment(.leading).padding(.leading, 16)
                                        .overlay(alignment: .leading) { if i == active { Capsule().fill(p.playerAccent).frame(width: 4) } }
                                }.buttonStyle(.plain).id(i)
                            }
                        }.padding(.vertical, 24)
                    }.simultaneousGesture(DragGesture().onChanged { _ in
                        paused = true
                        autoResumeTask?.cancel()
                        autoResumeTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 3_500_000_000)
                            guard !Task.isCancelled else { return }
                            paused = false
                        }
                    })
                    .onChange(of: active, initial: true) { _, index in
                        if !paused, let index { withAnimation(reduceMotion ? nil : .easeOut) { proxy.scrollTo(index, anchor: .center) } }
                    }
                    if paused {
                        Button("Resume Sync") {
                            paused = false
                            autoResumeTask?.cancel()
                            if let active { proxy.scrollTo(active, anchor: .center) }
                        }
                    }
                }
            }.frame(maxWidth: 770, alignment: .leading)
        }
        .task(id: state.currentTrack?.id) {
            paused = false
            autoResumeTask?.cancel()
            lines = NowPlayingLyricsEngine.parseSyncedLRC(state.currentTrack?.lyricsSyncedLRC ?? "")
        }
        .onChange(of: state.currentTrack?.lyricsSyncedLRC) { _, newValue in
            lines = NowPlayingLyricsEngine.parseSyncedLRC(newValue ?? "")
        }
        .onDisappear {
            autoResumeTask?.cancel()
            autoResumeTask = nil
        }
    }
}

private struct TheaterMeters: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var liveFrame = AudioTelemetryFrame.silent
    let visible: Bool
    let capturedFrame: AudioTelemetryFrame?
    private var frame: AudioTelemetryFrame { capturedFrame ?? liveFrame }
    private var running: Bool { visible && phase == .active && !reduceMotion && state.playbackStatus == .playing && !state.signalPath.isDoPActive }
    private var secondary: Color { p.resolved?.meterSecondary.color ?? p.secondaryInk }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !frame.isAvailable || state.signalPath.isDoPActive {
                Text("Meters unavailable for DoP DSD output")
            } else {
                Text("SPECTRUM   /   48 BANDS").font(.caption.monospaced().bold())
                Canvas { context, size in
                    let step = size.width / 48
                    for i in 0..<5 {
                        context.fill(Path(CGRect(x: 0, y: size.height * CGFloat(i) / 5, width: size.width, height: 1)), with: .color(p.hairline))
                    }
                    for (index, level) in frame.spectrum48.enumerated() {
                        let h = max(1, CGFloat(level) * size.height)
                        let rect = CGRect(x: CGFloat(index) * step, y: size.height - h, width: step * 0.72, height: h)
                        context.fill(Path(rect), with: .linearGradient(Gradient(colors: [p.playerAccent, secondary]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                    }
                }.frame(minHeight: 36, maxHeight: 280).accessibilityLabel("48 band spectrum")
                meter("L", frame.leftRMSdBFS, frame.leftPeakHolddBFS, p.playerAccent)
                meter("R", frame.rightRMSdBFS, frame.rightPeakHolddBFS, secondary)
                Text("RMS · Peak hold in dBFS     0 VU = -18 dBFS").foregroundStyle(p.secondaryInk)
                if reduceMotion { Text("Meters paused for Reduce Motion") }
            }
        }
        .task(id: running) {
            liveFrame = .silent
            guard running else { return }
            let tap = state.playbackEngine.telemetryTap
            tap.registerObserver()
            defer { tap.unregisterObserver() }
            while !Task.isCancelled {
                let next = await Task.detached(priority: .utility) { tap.pollFrame(isPlaying: true) }.value
                guard !Task.isCancelled else { return }
                liveFrame = next
                do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
            }
        }
    }

    private func meter(_ channel: String, _ rms: Float, _ peak: Float, _ color: Color) -> some View {
        HStack {
            Text(channel).bold()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(p.hairline)
                    Rectangle().fill(color).frame(width: g.size.width * CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: rms)))
                    Rectangle().fill(p.ink).frame(width: 2).offset(x: (g.size.width - 2) * CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: peak)))
                }
            }.frame(height: 12)
            Text(String(format: "%5.1f / %5.1f", rms, peak)).monospacedDigit()
        }
    }
}

/// Scope keyboard handling and visibility to the presenting window, including secondary library windows.
private struct TheaterWindow: NSViewRepresentable {
    let native: Bool
    @Binding var visible: Bool
    let input: (NSEvent) -> Bool
    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.owner = self
        return view
    }
    func updateNSView(_ view: Host, context: Context) { view.owner = self }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.restore() }

    final class Host: NSView {
        var owner: TheaterWindow!
        weak var host: NSWindow?
        weak var responder: NSResponder?
        var initialFrame = NSRect.zero
        var toolbar = false
        var title = NSWindow.TitleVisibility.visible
        var transparent = false
        var entered = false
        var monitor: Any?
        override func viewDidMoveToWindow() {
            guard let window, host == nil else { return }
            host = window
            responder = window.firstResponder
            initialFrame = window.frame
            toolbar = window.toolbar?.isVisible ?? false
            title = window.titleVisibility
            transparent = window.titlebarAppearsTransparent
            window.makeFirstResponder(nil)
            window.toolbar?.isVisible = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            entered = owner.native && !window.styleMask.contains(.fullScreen)
            if entered { window.toggleFullScreen(nil) }
            NotificationCenter.default.addObserver(self, selector: #selector(checkVisibility), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            DispatchQueue.main.async { [weak self] in self?.checkVisibility() }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown]) { [weak self] event in
                guard let self, let host = self.host, event.window === host, host.attachedSheet == nil else { return event }
                return self.owner.input(event) ? nil : event
            }
        }
        @objc func checkVisibility() { owner.visible = host?.occlusionState.contains(.visible) == true }
        func restore() {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor) }
            guard let host else { return }
            if entered && host.styleMask.contains(.fullScreen) { host.toggleFullScreen(nil) }
            host.titleVisibility = title
            host.titlebarAppearsTransparent = transparent
            host.toolbar?.isVisible = toolbar
            if !entered && !host.styleMask.contains(.fullScreen) { host.setFrame(initialFrame, display: true) }
            if let responder { host.makeFirstResponder(responder) }
        }
    }
}
