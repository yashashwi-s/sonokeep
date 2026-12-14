import SwiftUI
import SonoKeepAudio
import SonoKeepCore

enum MobileStudioEditorPage: Int, Hashable {
    case stage = 0
    case timeline = 1
    case badges = 2
    case workspace = 3
}

struct MobilePlayerStudio: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var page: MobileStudioEditorPage

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    init(initialPage: MobileStudioEditorPage = .stage) {
        let resolved: MobileStudioEditorPage = (initialPage == .workspace && UIDevice.current.userInterfaceIdiom != .pad) ? .stage : initialPage
        _page = State(initialValue: resolved)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Customize", selection: $page) {
                    Text("Stage").tag(MobileStudioEditorPage.stage)
                    Text("Timeline").tag(MobileStudioEditorPage.timeline)
                    Text("Badges").tag(MobileStudioEditorPage.badges)
                    if isPad {
                        Text("Workspace").tag(MobileStudioEditorPage.workspace)
                    }
                }.pickerStyle(.segmented)
                switch page {
                case .stage:
                    ForEach(StudioMobileStage.allCases) { stage in
                        Button {
                            studio.edit { $0.listening.mobileStage = stage }
                        } label: {
                            HStack {
                                Text(stage.displayName)
                                Spacer()
                                if stage.isStudioPass { Text("Studio Pass").font(.caption).foregroundStyle(.secondary) }
                                if stage == studio.value.listening.mobileStage { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    if studio.value.listening.mobileStage == .technicalConsole {
                        Toggle("Spectrum and levels", isOn: studio.binding(\.meters))
                    }
                case .timeline:
                    ForEach(StudioSeekbarStyle.allCases) { style in
                        Button {
                            studio.edit { $0.timeline = style }
                        } label: {
                            HStack {
                                Text(style.displayName)
                                Spacer()
                                if style.isStudioPass { Text("Studio Pass").font(.caption).foregroundStyle(.secondary) }
                                if style == studio.value.timeline { Image(systemName: "checkmark") }
                            }
                        }
                    }
                case .badges:
                    Section("Badges") {
                        Toggle("File", isOn: studio.binding(\.badges.file))
                        Toggle("Route", isOn: studio.binding(\.badges.route))
                        Toggle("DR", isOn: studio.binding(\.badges.dr))
                        Toggle("Rating", isOn: studio.binding(\.badges.rating))
                        Toggle("Love", isOn: studio.binding(\.badges.love))
                    }
                case .workspace:
                    if isPad { IPadStudioControls() }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle(page == .workspace ? "Customize Workspace" : "Customize Player").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .mobileSheetTheme()
    }
}

struct MobilePlayerBadges: View {
    let track: Track
    let telemetry: MobilePlaybackTelemetry
    var technical = false
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    var body: some View {
        let flags = studio.value.badges
        let stars = max(0, min(5, Int((Double(track.rating) / 20).rounded())))
        VStack(spacing: 4) {
            if flags.file && !technical { Text(PlayerFormat.summary(track)) }
            if flags.route && !technical { Label(telemetry.outputRouteName, systemImage: telemetry.outputRouteKind.systemImage) }
            if flags.dr, let dr = track.dynamicRangeDR { Text("DR\(dr)") }
            if flags.rating {
                HStack(spacing: 3) {
                    if palette.studio.ratingGlyph == .numbers { Text("\(stars) / 5") }
                    else {
                        let symbol = palette.studio.ratingGlyph == .dots ? "circle" : palette.studio.ratingGlyph == .hearts ? "heart" : "star"
                        ForEach(0..<5) { index in Image(systemName: symbol + (index < stars ? ".fill" : "")) }
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel("Rating \(stars) of 5")
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryInk)
    }
}

private enum PlayerFormat {
    static func summary(_ track: Track) -> String {
        var fields = [track.format.displayName]
        if track.bitDepth > 0 { fields.append("\(track.bitDepth) bit") }
        if track.sampleRate > 0 { fields.append(MobileDesignTokens.formatSampleRate(hz: track.sampleRate)) }
        return fields.joined(separator: " · ")
    }
}

struct MobileLinerNotes: View {
    let track: Track
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileThemePalette) private var palette
    @State private var note: AlbumNoteRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(track.album).font(.title2.bold())
            Text(track.albumArtistDisplay).font(.headline)
            if !track.composers.isEmpty { LabeledContent("Composer", value: track.composerDisplay) }
            if !track.genres.isEmpty { LabeledContent("Genre", value: track.genreDisplay) }
            if let year = track.year { LabeledContent("Released", value: String(year)) }
            Divider()
            Text("Local Album Notes").font(.headline)
            if let note {
                Text(note.note)
                if !note.acquiredNote.isEmpty { Text(note.acquiredNote).foregroundStyle(.secondary) }
            } else { Text("No notes for this album").foregroundStyle(.secondary) }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: palette.radius))
        .task(id: track.id) {
            note = nil
            guard let library, let album = library.album(containing: track.id) else { return }
            let record = await library.albumNotesStore.note(for: album)
            if !Task.isCancelled { note = record }
        }
    }
}

/// One coordinate space for the playhead, markers and touch input across styles.
struct StudioTimeline: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let abLoopStart: Double?
    let abLoopEnd: Double?
    let bookmarkPositions: [Double]
    let onEditingChanged: (Bool) -> Void
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @GestureState private var dragging = false
    @State private var lastX: CGFloat?
    @State private var position = 0.0
    @State private var sensitivity = 1.0

    init(value: Binding<Double>, in bounds: ClosedRange<Double>,
         abLoopStart: Double? = nil, abLoopEnd: Double? = nil, bookmarkPositions: [Double] = [],
         onEditingChanged: @escaping (Bool) -> Void) {
        _value = value
        self.bounds = bounds
        self.abLoopStart = abLoopStart
        self.abLoopEnd = abLoopEnd
        self.bookmarkPositions = bookmarkPositions
        self.onEditingChanged = onEditingChanged
    }

    private var duration: Double { max(0.001, bounds.upperBound - bounds.lowerBound) }

    private func fraction(_ time: Double) -> Double {
        min(1, max(0, (time - bounds.lowerBound) / duration))
    }

    private var speedLabel: String {
        switch sensitivity {
        case 1: "1×"
        case 0.5: "½×"
        case 0.25: "¼×"
        default: "Fine"
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 18)
            let x = width * fraction(value)
            ZStack(alignment: .leading) {
                track(width: width, x: x)
                markers(width: width)
                Capsule()
                    .fill(palette.primaryInk)
                    .overlay(Capsule().stroke(palette.canvasBackground, lineWidth: 1.5))
                    .frame(width: 14, height: dragging ? 34 : 26)
                    .offset(x: x - 7)
            }
            .frame(width: width, height: 44, alignment: .leading)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
            .gesture(scrub(width: width))
            .overlay {
                if dragging {
                    Text("Fine Scrubbing · \(speedLabel)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: -38)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityHint("Drag away from the timeline while scrubbing for finer control.")
        .onChange(of: dragging) { _, active in
            // A sheet dismissal gesture can cancel a drag without invoking onEnded.
            if !active { finishEditing() }
        }
    }

    @ViewBuilder
    private func track(width: CGFloat, x: CGFloat) -> some View {
        let style = studio.value.timeline
        let peaks = studio.playback?.currentTrack?.waveformPeaks ?? []
        if style == .waveformBar && !peaks.isEmpty {
            WaveBars(values: peaks, fraction: fraction(value))
        } else {
            if style == .miniSpectrum { MobileSpectrum() }
            Capsule().fill(palette.separator)
                .overlay(alignment: .leading) {
                    Capsule().fill(palette.playerAccent).frame(width: x)
                }
                .frame(height: style == .minimalLine ? 2 : 5)
        }
    }

    private func markers(width: CGFloat) -> some View {
        Canvas { context, _ in
            if let a = abLoopStart, let b = abLoopEnd, b > a {
                let x = width * fraction(a)
                let rect = CGRect(x: x, y: 9, width: width * fraction(b) - x, height: 26)
                context.fill(Path(rect), with: .color(palette.playerAccent.opacity(0.22)))
            }
            for point in [abLoopStart, abLoopEnd].compactMap({ $0 }) {
                let x = width * fraction(point)
                context.fill(Path(CGRect(x: x - 1.5, y: 8, width: 3, height: 28)), with: .color(palette.primaryInk))
            }
            for point in bookmarkPositions where bounds.contains(point) {
                let rect = CGRect(x: width * fraction(point) - 2.5, y: 1, width: 5, height: 5)
                context.fill(Path(ellipseIn: rect), with: .color(palette.primaryInk))
            }
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { drag in
                let distance = abs(drag.translation.height)
                let scale = distance < 36 ? 1.0 : distance < 80 ? 0.5 : distance < 136 ? 0.25 : 0.1
                if lastX == nil {
                    let start = drag.startLocation.x - 9
                    // Grabbing the thumb preserves its exact time even on a long recording.
                    position = abs(start - width * fraction(value)) <= 12
                        ? value : bounds.lowerBound + duration * Double(start / width)
                    onEditingChanged(true)
                }
                // Integrate horizontal deltas so changing sensitivity never jumps the playhead.
                let delta = drag.location.x - (lastX ?? drag.startLocation.x)
                position = min(bounds.upperBound, max(bounds.lowerBound, position + Double(delta / width) * duration * scale))
                value = position
                lastX = drag.location.x
                sensitivity = scale
            }
            .onEnded { _ in finishEditing() }
    }

    private func finishEditing() {
        guard lastX != nil else { return }
        lastX = nil
        sensitivity = 1
        onEditingChanged(false)
    }
}

private struct WaveBars: View {
    let values: [Float]
    let fraction: Double
    @Environment(\.mobileThemePalette) private var palette
    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let count = min(values.count, max(1, Int(size.width / 3)))
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let level = abs(values[index * values.count / count])
                let h = max(1, size.height * min(1, CGFloat(level)))
                let bar = CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: step * 0.7, height: h)
                context.fill(Path(bar), with: .color(Double(index) / Double(count) < fraction ? palette.playerAccent : palette.separator))
            }
        }.frame(height: 32).accessibilityHidden(true)
    }
}

struct MobileSpectrum: View {
    var levels = false
    @Environment(\.mobileStudio) private var studio
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let controller = studio.playback {
            MeterDisplay(controller: controller, enabled: phase == .active && !reduceMotion, levels: levels)
        }
    }
    private struct MeterDisplay: View {
        @ObservedObject var controller: MobilePlaybackController
        let enabled: Bool
        let levels: Bool
        @State private var frame = AudioTelemetryFrame.silent
        var body: some View {
            let running = enabled && controller.isPlaying
            VStack {
                WaveBars(values: frame.spectrum24, fraction: 1)
                if levels {
                    Text(String(format: "L %.1f   R %.1f dBFS", frame.leftRMSdBFS, frame.rightRMSdBFS))
                        .font(.caption.monospacedDigit())
                }
            }.task(id: running) {
                frame = .silent
                guard running else { return }
                let tap = controller.engine.telemetryTap
                tap.registerObserver()
                defer { tap.unregisterObserver() }
                while !Task.isCancelled {
                    let next = await Task.detached(priority: .utility) { tap.pollFrame(isPlaying: true) }.value
                    guard !Task.isCancelled else { break }
                    frame = next
                    do { try await Task.sleep(for: .milliseconds(67)) } catch { break }
                }
            }
        }
    }
}
