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
                    Section("Badges · Studio Pass") {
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

/// A single slider owns time, scrubbing, and accessibility for every visual style.
struct StudioTimeline: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let onEditingChanged: (Bool) -> Void
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    init(value: Binding<Double>, in bounds: ClosedRange<Double>, onEditingChanged: @escaping (Bool) -> Void) {
        _value = value
        self.bounds = bounds
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        let style = studio.value.timeline
        let peaks = studio.playback?.currentTrack?.waveformPeaks ?? []
        let fallback = style == .waveformBar && peaks.isEmpty
        ZStack {
            if style == .waveformBar && !fallback {
                WaveBars(values: peaks, fraction: value / bounds.upperBound)
            } else if style == .miniSpectrum {
                MobileSpectrum()
            } else if style == .minimalLine {
                GeometryReader { geo in
                    Capsule().fill(palette.separator)
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.playerAccent).frame(width: geo.size.width * min(1, max(0, value / bounds.upperBound)))
                        }
                }.frame(height: 2)
            }
            Slider(value: $value, in: bounds, onEditingChanged: onEditingChanged)
                .tint(palette.playerAccent)
                .opacity(style == .classicBar || fallback ? 1 : style == .miniSpectrum ? 0.8 : 0.05)
        }.frame(height: 44)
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
