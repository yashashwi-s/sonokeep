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
            MobileForm {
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
                    Section("Stage Style") {
                        MobileStagePreview(settings: studio.value)
                        MobileStageStylePicker()
                    }
                    MobileListeningRoomControls()
                    Section("Artwork Frame") { MobileFramePicker() }
                    MobileSkinSelector()
                case .timeline:
                    MobileTimelineChoices()
                case .badges:
                    MobileBadgeChoices()
                case .workspace:
                    if isPad { IPadStudioControls() }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle(page == .workspace ? "Customize Workspace" : "Customize Player").navigationBarTitleDisplayMode(.inline)
            .musicHost()
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .mobileSheetTheme()
    }
}

/// Both editors use the same atomic edit, so Undo never leaves a mismatched legacy stage.
struct MobileSkinSelector: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        Section("Now Playing") {
            ForEach(StudioMobilePlayerSkin.allCases) { skin in
                let selected = skin == studio.value.playerSkin
                Button {
                    studio.edit {
                        $0.playerSkin = skin
                        $0.listening.mobileStage = skin.mappedLegacyStage
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: skin.systemImage)
                            .font(.title2)
                            .foregroundStyle(skin == .oledPureBlack ? Color.white : palette.primaryInk)
                            .frame(width: 44, height: 54)
                            .background(skin == .oledPureBlack ? Color.black : palette.selectionBackground,
                                        in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skin.displayName).font(.headline)
                            Text(skin.summary).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if skin.isStudioPass {
                                Text("Studio Pass")
                                    .font(.caption2.weight(.semibold)).foregroundStyle(palette.accentColor)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(palette.selectionBackground, in: Capsule())
                            }
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accentColor) }
                    }
                    .padding(10)
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(selected ? palette.selectionBorder : palette.separator, lineWidth: selected ? 2 : 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Toggle("Spectrum and levels", isOn: studio.binding(\.meters))
        }
    }
}

func mobileChoiceLabel(_ name: String, paid: Bool, owned: Bool) -> Text {
    let label = Text(LocalizedStringKey(name))
    guard paid, !owned else { return label }
    return label + Text(verbatim: " · ") + Text("Studio Pass")
}

private struct ListeningChoicePicker<Choice: MobileListeningChoice>: View {
    let title: LocalizedStringKey
    let key: WritableKeyPath<StudioAppearancePreferences, Choice>
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Picker(title, selection: studio.listeningChoice(key)) {
            ForEach(Array(Choice.allCases), id: \.self) { choice in
                mobileChoiceLabel(choice.displayName, paid: choice.isStudioPass, owned: studio.owned).tag(choice)
            }
        }.pickerStyle(.menu).frame(minHeight: 44)
    }
}

struct MobileStageStylePicker: View {
    @Environment(\.mobileStudio) private var studio
    var body: some View {
        ListeningChoicePicker(title: "Stage Style", key: \.stageStyle)
        Text(LocalizedStringKey(studio.value.look.stageStyle.summary)).font(.caption).foregroundStyle(.secondary)
    }
}

struct MobileMeterFacePicker: View {
    var body: some View {
        ListeningChoicePicker(title: "Reference Meter Face", key: \.meterFace)
    }
}

struct MobileListeningRoomControls: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var library
    @State private var showingHarmonicDial = false
    @State private var showingEditionCompare = false
    @State private var showingABX = false

    var body: some View {
        let controller = playback ?? studio.playback
        let look = studio.value.look
        Section("The Listening Room") {
            ForEach(MusicSurface.allCases, id: \.self) { MusicEntry(surface: $0) }
            if let library {
                Button {
                    showingHarmonicDial = true
                } label: {
                    Label("Harmonic Dial", systemImage: "dial.medium")
                        .frame(minHeight: 44)
                }
                if controller?.currentTrack != nil {
                    Button {
                        showingEditionCompare = true
                    } label: {
                        Label("Compare Editions", systemImage: "slider.horizontal.2.rectangle.and.arrow.triangle.2.circlepath")
                            .frame(minHeight: 44)
                    }
                }
                Button {
                    showingABX = true
                } label: {
                    Label("Blind ABX Test", systemImage: "ear.badge.checkmark")
                        .frame(minHeight: 44)
                }
            }
            MobileMeterFacePicker()
            if look.meterFace != .standard, let controller {
                MobileMeterPanel(controller: controller, face: look.meterFace)
                    .listRowInsets(EdgeInsets())
            }
            ListeningChoicePicker(title: "Reverse Sleeve Print Style", key: \.linerTreatment)
            if look.linerTreatment != .standard, let library,
               let album = controller?.currentTrack.flatMap({ library.album(containing: $0.id) }) ?? library.groupedAlbums.first {
                MobileLinerPreview(album: album, store: library, style: look.linerTreatment)
            }
            ListeningChoicePicker(title: "Lyrics Style", key: \.lyricsTreatment)
            if look.lyricsTreatment == .libretto, let controller {
                MobileLyricsPreview(controller: controller, clock: controller.clock)
                    .frame(height: 240)
                    .listRowInsets(EdgeInsets())
            }
        }
        .sheet(isPresented: $showingHarmonicDial) {
            if let library {
                MobileHarmonicDial(track: controller?.currentTrack, store: library, playback: controller)
                    .mobileSheetTheme()
                    .mobilePresentationSizingPage()
            }
        }
        .sheet(isPresented: $showingEditionCompare) {
            if let library, let track = controller?.currentTrack {
                MobileEditionCompareView(trackA: track, store: library, playback: controller)
                    .mobileSheetTheme()
                    .mobilePresentationSizingPage()
            }
        }
        .sheet(isPresented: $showingABX) {
            if let library {
                MobileABXView(trackA: controller?.currentTrack, store: library, playback: controller)
                    .mobileSheetTheme()
                    .mobilePresentationSizingPage()
            }
        }
    }
}

private struct MobileLinerPreview: View {
    let album: GroupedAlbum
    let store: MobileLibraryStore
    let style: StudioLinerTreatment
    @State private var document: AlbumLinerDocument?
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            if let document {
                MobileLinerPaper(document: document, style: style, showEditions: nil, play: nil)
                    .frame(height: 196).allowsHitTesting(false).accessibilityHidden(true)
            } else { ProgressView() }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reverse Sleeve")
        .sheet(isPresented: $presented) {
            MobileReverseSleeveView(album: album, store: store)
                .mobilePresentationSizingPage()
        }
        .task(id: album.id) {
            let result = await Task.detached(priority: .utility) {
                AlbumLinerDocument.build(albumTitle: album.title, albumArtist: album.albumArtist, tracks: album.tracks)
            }.value
            if !Task.isCancelled { document = result }
        }
    }
}

private struct MobileLyricsPreview: View {
    @ObservedObject var controller: MobilePlaybackController
    @ObservedObject var clock: MobilePlaybackClock
    var body: some View {
        LyricsView(lyrics: controller.currentLyrics, syncedLines: controller.parsedSyncedLyrics,
                   currentTime: clock.currentTime, onSeek: { controller.seek(to: $0) },
                   lyricsOffsetSeconds: controller.lyricsOffsetSeconds,
                   trackTitle: controller.currentTrack?.displayTitle, trackArtist: controller.currentTrack?.artistDisplay)
    }
}

struct MobileFramePicker: View {
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Picker(
            "Artwork Frame",
            selection: Binding(
                get: { studio.value.artworkFrame },
                set: { next in
                    studio.edit(
                        { $0.artworkFrame = next },
                        label: next.isStudioPass ? next.displayName : nil
                    )
                }
            )
        ) {
            ForEach(StudioArtworkFrameStyle.allCases) { frame in
                mobileChoiceLabel(frame.displayName, paid: frame.isStudioPass, owned: studio.owned).tag(frame)
            }
        }
        Text(LocalizedStringKey(studio.value.artworkFrame.summary)).font(.caption).foregroundStyle(.secondary)
    }
}

struct MobileTimelineChoices: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        Section("Timeline") {
            MobileWaveformPicker()
            ForEach(StudioSeekbarStyle.allCases) { style in
                Button {
                    studio.edit { $0.timeline = style }
                } label: {
                    HStack {
                        Text(style.displayName)
                        Spacer()
                        if style.isStudioPass { Text("Studio Pass").font(.caption).foregroundStyle(Color.secondary) }
                        if style == studio.value.timeline { Image(systemName: "checkmark").foregroundStyle(palette.accentColor) }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(style == studio.value.timeline ? .isSelected : [])
            }
        }
    }
}

struct MobileBadgeChoices: View {
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Section("Player Badges") {
            Toggle("File", isOn: studio.binding(\.badges.file))
            Toggle("Route", isOn: studio.binding(\.badges.route))
            Toggle("DR", isOn: studio.binding(\.badges.dr))
            Toggle("Rating", isOn: studio.binding(\.badges.rating))
            Toggle("Love", isOn: studio.binding(\.badges.love))
        }
    }
}

struct MobilePlayerBadges: View {
    let track: Track
    let telemetry: MobilePlaybackTelemetry
    var technical = false
    var showsDR = true
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingHarmonicDial = false
    @State private var harmonicAnalysis: TrackHarmonicAnalysis?
    @State private var optimisticStars: Int?

    private var currentStars: Int {
        optimisticStars ?? max(0, min(5, Int((Double(track.rating) / 20).rounded())))
    }

    private func applyStarRating(_ star: Int) {
        let nextStars = (star == currentStars) ? 0 : star
        optimisticStars = nextStars
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        let raw = MobileLibraryFormatting.rawRating(fromStars: nextStars)
        let activePlayback = playback ?? studio.playback
        Task {
            if let activePlayback, activePlayback.currentTrack?.id == track.id {
                await activePlayback.setRatingForCurrentTrack(raw)
                // The song knows its stars by now, also when they could not be saved.
                if optimisticStars == nextStars { optimisticStars = nil }
            } else if let library {
                await library.setStarRating(nextStars, for: [track.id])
            }
        }
    }

    private var harmonicTechnicalLine: String? {
        var parts: [String] = []
        if let key = harmonicAnalysis?.key ?? track.musicalKey.flatMap(HarmonicKey.parse) {
            parts.append(key.camelotCode)
        }
        if let analysis = harmonicAnalysis {
            parts.append(String(format: "A = %.0f", analysis.referencePitchHz))
        }
        if let bpm = harmonicAnalysis?.bpm ?? track.bpm.map(Double.init), bpm > 0 {
            parts.append("\(Int(clamped: bpm.rounded())) BPM")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let flags = studio.value.badges
        let stars = currentStars
        VStack(spacing: 4) {
            if flags.file && !technical { Text(PlayerFormat.summary(track)) }
            if flags.route && !technical { Label(telemetry.outputRouteName, systemImage: telemetry.outputRouteKind.systemImage) }
            if showsDR, flags.dr, let dr = track.dynamicRangeDR { Text("DR\(dr)") }
            if let line = harmonicTechnicalLine {
                Button {
                    if library != nil { showingHarmonicDial = true }
                } label: {
                    Text(line)
                        .font(.caption2.monospaced().monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library == nil)
                .accessibilityLabel("Harmonic analysis, \(line)")
                .accessibilityHint(library != nil ? "Opens Harmonic Dial" : "")
            }
            if flags.rating {
                if palette.studio.ratingGlyph == .numbers {
                    Button {
                        applyStarRating((stars + 1) % 6)
                    } label: {
                        Text("\(stars) / 5")
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rating \(stars) of 5")
                    .accessibilityHint("Tap to change star rating")
                } else {
                    let symbol = palette.studio.ratingGlyph == .dots ? "circle" : palette.studio.ratingGlyph == .hearts ? "heart" : "star"
                    HStack(spacing: 0) {
                        ForEach(1...5, id: \.self) { star in
                            let filled = star <= stars
                            Button {
                                applyStarRating(star)
                            } label: {
                                Image(systemName: symbol + (filled ? ".fill" : ""))
                                    .foregroundStyle(filled ? palette.playerAccent : palette.secondaryInk)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Rate \(star) of 5")
                            .accessibilityAddTraits(filled ? .isSelected : [])
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryInk)
        .onChange(of: track.id) { _, _ in
            optimisticStars = nil
        }
        .onChange(of: track.rating) { _, _ in
            optimisticStars = nil
        }
        .task(id: track.id) {
            harmonicAnalysis = try? await library?.database.fetchHarmonicAnalysis(trackID: track.id)
        }
        .sheet(isPresented: $showingHarmonicDial, onDismiss: {
            // The dial may just have measured this song.
            Task { harmonicAnalysis = try? await library?.database.fetchHarmonicAnalysis(trackID: track.id) }
        }) {
            if let library {
                MobileHarmonicDial(track: track, store: library, playback: playback ?? studio.playback)
                    .mobileSheetTheme()
                    .mobilePresentationSizingPage()
            }
        }
    }
}

private enum PlayerFormat {
    static func summary(_ track: Track) -> String {
        var fields = [track.format.displayName]
        if let bitDepth = track.storedBitDepth { fields.append("\(bitDepth) bit") }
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
    let onCommit: ((Double) -> Void)?
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @GestureState private var dragging = false
    @State private var lastX: CGFloat?
    @State private var initialValue: Double?
    @State private var position = 0.0
    @State private var sensitivity = 1.0
    @State private var scrubbedSong: UUID?

    init(value: Binding<Double>, in bounds: ClosedRange<Double>,
         abLoopStart: Double? = nil, abLoopEnd: Double? = nil, bookmarkPositions: [Double] = [],
         onEditingChanged: @escaping (Bool) -> Void,
         onCommit: ((Double) -> Void)? = nil) {
        _value = value
        self.bounds = bounds
        self.abLoopStart = abLoopStart
        self.abLoopEnd = abLoopEnd
        self.bookmarkPositions = bookmarkPositions
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }

    private var duration: Double { max(0.001, bounds.upperBound - bounds.lowerBound) }

    /// Where a finished drag leads, or nil when another song began under the finger:
    /// the old song's position means nothing in the new one.
    static func seekTarget(position: Double, startedOn song: UUID?, nowPlaying: UUID?) -> Double? {
        song == nowPlaying ? position : nil
    }

    private func fraction(_ time: Double) -> Double {
        min(1, max(0, (time - bounds.lowerBound) / duration))
    }

    private var speedLabel: String {
        switch sensitivity {
        case 1: "1×"
        case 0.5: "½×"
        case 0.25: "¼×"
        default: "⅒×"
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var hitHeight: CGFloat { isPad ? 48 : 44 }
    private var paper: WaveKReferencePalette { .resolved(isDark: palette.studio.isDark) }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 18)
            let x = width * fraction(value)
            ZStack(alignment: .leading) {
                track(width: width, x: x)
                markers(width: width)
                let wave = studio.value.timeline == .waveformBar
                Capsule()
                    .fill(wave ? paper.primaryInk.color : palette.primaryInk)
                    .overlay(Capsule().stroke(palette.canvasBackground, lineWidth: 1.5))
                    .frame(width: 14, height: dragging ? 34 : 26)
                    .offset(x: x - 7)
            }
            .frame(width: width, height: hitHeight, alignment: .leading)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
            .highPriorityGesture(scrub(width: width))
            .overlay {
                if dragging, let playback = studio.playback {
                    MobileSpectralScrubLoupe(
                        state: playback.waveform, progress: fraction(value), seconds: value,
                        speed: speedLabel, isPad: isPad, timelineWidth: width
                    )
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: hitHeight)
        .zIndex(dragging ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityHint("Drag away from the timeline while scrubbing for finer control.")
        .onChange(of: dragging) { _, active in
            // A sheet dismissal or scroll takeover cancels the drag without invoking onEnded.
            // Restore initialValue and cancel without committing an unintended seek.
            if !active { cancelEditing() }
        }
    }

    @ViewBuilder
    private func track(width: CGFloat, x: CGFloat) -> some View {
        let style = studio.value.timeline
        if style == .waveformBar, let playback = studio.playback {
            MobileWaveformStrip(state: playback.waveform, fallback: playback.currentTrack?.waveformPeaks ?? [],
                                progress: fraction(value))
                .frame(height: isPad ? 36 : 32)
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
        let ink = studio.value.timeline == .waveformBar ? paper.primaryInk.color : palette.primaryInk
        return Canvas { context, size in
            let top: CGFloat = 6
            let height = size.height - 2 * top
            if let a = abLoopStart, let b = abLoopEnd, b > a {
                let x = width * fraction(a)
                let wash = CGRect(x: x, y: top, width: width * fraction(b) - x, height: height)
                context.fill(Path(wash), with: .color(ink.opacity(0.08)))
            }
            for (index, point) in [abLoopStart, abLoopEnd].enumerated() {
                guard let point else { continue }
                let x = width * fraction(point)
                let end = x + (index == 0 ? 5 : -5)
                var bracket = Path()
                bracket.move(to: CGPoint(x: end, y: top))
                bracket.addLine(to: CGPoint(x: x, y: top))
                bracket.addLine(to: CGPoint(x: x, y: top + height))
                bracket.addLine(to: CGPoint(x: end, y: top + height))
                context.stroke(bracket, with: .color(ink), lineWidth: 2)
            }
            for point in bookmarkPositions where bounds.contains(point) {
                let x = width * fraction(point)
                context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: 0, width: 5, height: 5)), with: .color(palette.primaryInk))
                context.fill(Path(CGRect(x: x - 0.5, y: 4, width: 1, height: 6)), with: .color(ink))
            }
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { drag in
                let distance = abs(drag.translation.height)
                let scale = distance < 36 ? 1.0 : distance < 80 ? 0.5 : distance < 136 ? 0.25 : 0.1
                let playing = studio.playback?.currentTrack?.id
                if lastX == nil {
                    initialValue = value
                    scrubbedSong = playing
                    let start = drag.startLocation.x - 9
                    // Grabbing the thumb preserves its exact time even on a long recording.
                    position = abs(start - width * fraction(value)) <= 12
                        ? value : bounds.lowerBound + duration * Double(start / width)
                    onEditingChanged(true)
                }
                guard Self.seekTarget(position: position, startedOn: scrubbedSong, nowPlaying: playing) != nil else { return }
                // Integrate horizontal deltas so changing sensitivity never jumps the playhead.
                let delta = drag.location.x - (lastX ?? drag.startLocation.x)
                position = min(bounds.upperBound, max(bounds.lowerBound, position + Double(delta / width) * duration * scale))
                value = position
                lastX = drag.location.x
                sensitivity = scale
            }
            .onEnded { _ in commitEditing() }
    }

    private func commitEditing() {
        guard lastX != nil else { return }
        let committed = Self.seekTarget(position: position, startedOn: scrubbedSong,
                                        nowPlaying: studio.playback?.currentTrack?.id)
        lastX = nil
        initialValue = nil
        sensitivity = 1
        onEditingChanged(false)
        if let committed { onCommit?(committed) }
    }

    private func cancelEditing() {
        guard lastX != nil else { return }
        if let initial = initialValue {
            value = initial
            position = initial
        }
        lastX = nil
        initialValue = nil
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
    var isCovered = false
    @Environment(\.mobileStudio) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let controller = studio.playback, !reduceMotion || levels {
            MobileTelemetryDisplay(controller: controller, isCovered: isCovered) { frame in
                VStack {
                    if !frame.isAvailable {
                        Text(LocalizedStringKey(frame.unavailableReason ?? "Meters unavailable")).font(.caption)
                    } else {
                        if !reduceMotion { WaveBars(values: frame.spectrum24, fraction: 1) }
                        if levels {
                            Text(shownNumber("L %.1f   R %.1f dBFS", frame.leftRMSdBFS, frame.rightRMSdBFS))
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Shared Now Playing and preview surfaces

/// Resolve the palette locally so a light app can host an OLED player and vice versa.
/// Only the rendered copy gets these overrides. They never enter the user's theme or profiles.
struct MobileStageTheme {
    let palette: MobileThemePalette
    let oled: Bool
    let paper: Bool
    let gradient: [Color]
    let canvas: Color
    var ink: Color { oled ? .white : paper ? StudioSRGB(r: 29, g: 27, b: 24).color : palette.primaryInk }
    var scheme: ColorScheme { palette.studio.isDark ? .dark : .light }

    init(settings: MobileStudioSettings, dark: Bool, seed: ArtworkColorSeed?, flags: StudioAccessibilityFlags) {
        var local = settings
        let black = settings.oledPureBlackAccessibility || settings.playerSkin == .oledPureBlack
        let linen = !black && settings.playerSkin == .daylightPaper
        let ambient = !black && settings.playerSkin == .ultraBlur
        oled = black
        paper = linen
        if black || ambient {
            local.look.scheme = .dark
            local.look.themeOverrides.dark.canvasHex = black ? "#000000" : "#383838"
            local.look.themeOverrides.dark.surfaceHex = black ? "#101010" : "#22222A"
        } else if linen {
            local.look.scheme = .light
            local.look.themeOverrides.light.canvasHex = "#F7F3EA"
            local.look.themeOverrides.light.surfaceHex = "#EFE8DA"
        }
        let colors = MobileDesignTokens.palette(.init(), .free, settings: local, dark: dark, seed: seed, flags: flags)
        palette = colors
        let wash = colors.studio.transportBackground
        let canWash = !black && !linen && !ambient && !flags.reduceTransparency && !flags.increaseContrast
            && colors.studio.playerAccent.foreground.contrastRatio(against: wash) >= 4.5
        canvas = canWash ? wash.color : colors.canvasBackground
        if ambient && !flags.reduceTransparency && !flags.increaseContrast {
            // Bake the black scrim into the sRGB stops. Even a white seed peaks at #383838,
            // the brightest background used by the resolver for text and accent contrast.
            let primary = seed?.primary ?? colors.studio.playerAccent.swatch
            let secondary = seed?.secondary ?? colors.studio.meterSecondary
            gradient = [
                primary.mixed(with: .black, amount: 0.78).color,
                secondary.mixed(with: .black, amount: 0.80).color,
                primary.mixed(with: .black, amount: 0.93).color
            ]
        } else {
            gradient = []
        }
    }

    @ViewBuilder var background: some View {
        if gradient.isEmpty {
            canvas
        } else {
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// A stage above its text. The text keeps its full height and the stage takes what is left,
/// so a long title, a second badge or a small phone never cuts the last line.
struct MobileStageStack: Layout {
    /// Room for the stage and the text together.
    let height: CGFloat
    let spacing: CGFloat
    /// Width of the stage divided by its height. `.infinity` for a card that has its own height.
    var ratio: CGFloat = 1
    var leadingStage = false

    private func measure(_ width: CGFloat, _ subviews: Subviews) -> [(proposal: ProposedViewSize, size: CGSize)] {
        guard let stage = subviews.first else { return [] }
        let full = ProposedViewSize(width: width, height: nil)
        let text = subviews.dropFirst().map { (proposal: full, size: $0.sizeThatFits(full)) }
        let used = text.reduce(CGFloat.zero) { $0 + $1.size.height + spacing }
        let room = max(96, (height * 0.3).rounded(.down), (height - used).rounded(.down))
        let narrowed = ProposedViewSize(width: min(width, room * ratio), height: nil)
        return [(proposal: narrowed, size: stage.sizeThatFits(narrowed))] + text
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let parts = measure(width, subviews)
        let gaps = spacing * CGFloat(max(0, parts.count - 1))
        return CGSize(width: width, height: parts.reduce(gaps) { $0 + $1.size.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (index, part) in measure(bounds.width, subviews).enumerated() {
            let leading = leadingStage && index == 0
            subviews[index].place(at: CGPoint(x: leading ? bounds.minX : bounds.midX, y: y),
                                  anchor: leading ? .topLeading : .top, proposal: part.proposal)
            y += part.size.height + spacing
        }
    }
}

struct MobileStageCover: View {
    let image: UIImage?
    let frameStyle: StudioArtworkFrameStyle
    let radius: CGFloat
    let ink: Color
    var artworkPrimary: StudioSRGB? = nil
    var accentOverride: StudioSRGB? = nil
    var isDarkOverride: Bool? = nil
    var inkOverride: StudioSRGB? = nil

    var body: some View {
        GeometryReader { proxy in
            let edge = max(16, min(proxy.size.width, proxy.size.height))
            MobileFramedArtwork(
                style: frameStyle,
                slotSize: edge,
                cleanCornerRadius: radius,
                artworkPrimary: artworkPrimary,
                accentColor: accentOverride,
                isDarkOverride: isDarkOverride,
                inkOverride: inkOverride
            ) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        ink.opacity(0.08)
                        Image(systemName: "music.note")
                            .font(.system(size: max(12, edge * 0.25)))
                            .foregroundStyle(ink)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

struct MobileVinylPlatter: View {
    let image: UIImage?
    let diameter: CGFloat
    let playing: Bool
    var isCovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var started: Date?
    @State private var elapsed: TimeInterval = 0

    private var spinning: Bool { playing && !reduceMotion && scenePhase == .active && !isCovered }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !spinning)) { context in
            let seconds = elapsed + (started.map { max(0, context.date.timeIntervalSince($0)) } ?? 0)
            record.rotationEffect(.degrees(seconds.truncatingRemainder(dividingBy: 24) * 15))
        }
        .frame(width: diameter, height: diameter)
        .onChange(of: spinning, initial: true) { _, active in
            let now = Date()
            if let started { elapsed += max(0, now.timeIntervalSince(started)) }
            started = active ? now : nil
        }
        .transaction { $0.animation = nil }
    }

    private var record: some View {
        ZStack {
            Circle().fill(AngularGradient(colors: [.black, Color(white: 0.27), .black, Color(white: 0.20), .black],
                                          center: .center))
            ForEach(0..<10, id: \.self) { index in
                Circle().strokeBorder(Color.white.opacity(index == 0 ? 0.35 : 0.14), lineWidth: 0.6)
                    .padding(diameter * CGFloat(index) * 0.022)
            }
            MobileStageCover(image: image, frameStyle: .clean, radius: 0, ink: .white)
                .frame(width: diameter * 0.53, height: diameter * 0.53)
                .clipShape(Circle())
            Circle().fill(.black).overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                .frame(width: diameter * 0.055, height: diameter * 0.055)
        }
    }
}

/// The showcase provides a separate settings value, so trying a look never edits a draft.
struct MobileStagePreview: View {
    let settings: MobileStudioSettings
    var expanded = false
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        if let controller = playback ?? studio.playback {
            LiveStagePreview(controller: controller, settings: settings, expanded: expanded)
        } else {
            StagePreviewCard(settings: settings, expanded: expanded)
        }
    }
}

private struct LiveStagePreview: View {
    @ObservedObject var controller: MobilePlaybackController
    let settings: MobileStudioSettings
    let expanded: Bool

    var body: some View {
        StagePreviewCard(settings: settings, expanded: expanded, track: controller.currentTrack,
                         artwork: controller.currentArtworkImage, seed: controller.artworkSeed,
                         playing: controller.isPlaying)
    }
}

private struct StagePreviewCard: View {
    let settings: MobileStudioSettings
    let expanded: Bool
    var track: Track?
    var artwork: UIImage?
    var seed: ArtworkColorSeed?
    var playing = false
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio
    @State private var fallbackSample: MobileLookbookSample = .empty

    private var activePlayback: MobilePlaybackController? {
        playback ?? studio.playback
    }

    private var lookupKey: String {
        "\(track?.id.uuidString ?? "none")|\(track?.artworkHash ?? "")|\(library?.searchIndexVersion ?? 0)"
    }

    var body: some View {
        let effectiveImage = artwork ?? fallbackSample.image
        let effectiveSeed = seed ?? fallbackSample.seed
        let theme = MobileStageTheme(settings: settings, dark: scheme == .dark, seed: effectiveSeed,
                                     flags: palette.studio.accessibility)
        let skin = settings.playerSkin
        let stageStyle = settings.look.stageStyle
        let vertical = expanded || type.isAccessibilitySize || stageStyle == .vinylStage || stageStyle == .reelToReel || stageStyle == .cassetteDeck || stageStyle == .jogDisc
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
        let edge: CGFloat = expanded ? 148 : 84
        let displayTitle = track?.displayTitle ?? fallbackSample.title
        let displayArtist = track.map { MobileDesignTokens.artistDisplayName(for: $0) } ?? fallbackSample.artist
        let techSummary = track.map { MobileLookbookSample.technicalSummary(for: $0) } ?? fallbackSample.technicalLine

        layout {
            if stageStyle == .reelToReel {
                MobileOpenReelStage(controller: activePlayback)
                    .frame(maxWidth: expanded ? 340 : 248)
                MobileFramedArtwork(style: settings.artworkFrame, slotSize: 60, cleanCornerRadius: 3) {
                    previewCoverImage(image: effectiveImage, theme: theme)
                }
            } else if stageStyle == .cassetteDeck {
                MobileCassetteDeckStage(
                    controller: activePlayback,
                    programSeconds: track.flatMap { library?.album(containing: $0.id)?.totalDurationSeconds }
                )
                .frame(maxWidth: expanded ? 340 : 248)
                MobileFramedArtwork(style: settings.artworkFrame, slotSize: 56, cleanCornerRadius: 3) {
                    previewCoverImage(image: effectiveImage, theme: theme)
                }
            } else if stageStyle == .jogDisc {
                MobileJogDiscStage(controller: activePlayback)
                    .frame(maxWidth: expanded ? 260 : 210)
            } else if stageStyle == .vinylStage {
                let stageW: CGFloat = expanded ? 236 : 196
                MobileVinylStageArtwork(
                    stageWidth: stageW,
                    isPlaying: playing,
                    artworkPrimary: effectiveSeed?.primary,
                    accentColor: theme.palette.studio.accent.fill
                ) {
                    previewCoverImage(image: effectiveImage, theme: theme)
                }
            } else if skin == .vinylTurntable {
                MobileVinylPlatter(image: effectiveImage, diameter: edge, playing: playing)
            } else {
                let edgeSize = skin == .compactStudio ? edge * 0.82 : edge
                MobileFramedArtwork(
                    style: settings.artworkFrame,
                    slotSize: edgeSize,
                    cleanCornerRadius: theme.palette.radius,
                    artworkPrimary: effectiveSeed?.primary,
                    accentColor: theme.palette.studio.accent.fill,
                    isDarkOverride: theme.palette.studio.isDark,
                    inkOverride: theme.palette.studio.surfaces.text
                ) {
                    previewCoverImage(image: effectiveImage, theme: theme)
                }
            }

            VStack(alignment: vertical ? .center : .leading, spacing: 4) {
                Text(displayTitle)
                    .font(theme.paper ? .system(.headline, design: .serif) : theme.palette.headingFont(.headline, baseSize: 17))
                    .lineLimit(2)
                Text(displayArtist)
                    .font(theme.palette.captionFont())
                    .foregroundStyle(theme.palette.secondaryInk)
                    .lineLimit(1)
                if skin == .compactStudio || stageStyle == .minimalistPrint || stageStyle == .editorialSplit {
                    Text(techSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(theme.palette.secondaryInk)
                        .lineLimit(1)
                }
                let subtitle = stageStyle != .standard
                    ? "\(settings.look.skin.shortName) · \(NSLocalizedString(stageStyle.displayName, comment: "Stage Style"))"
                    : "\(settings.look.skin.shortName) · \(skin.displayName)"
                Label(subtitle, systemImage: stageStyle != .standard ? stageStyle.systemImage : skin.systemImage)
                    .mobileButtonLabel()
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.palette.playerAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(vertical ? .center : .leading)
        }
        .frame(maxWidth: .infinity, alignment: vertical ? .center : .leading)
        .padding(14)
        .foregroundStyle(theme.ink)
        .background { theme.background }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.palette.separator, lineWidth: theme.palette.hairlineWidth)
        }
        .accessibilityElement(children: .combine)
        .task(id: lookupKey) {
            guard artwork == nil else { return }
            let resolved = await MobileLookbookSample.resolve(playback: activePlayback, library: library)
            if !Task.isCancelled {
                fallbackSample = resolved
            }
        }
    }

    @ViewBuilder
    private func previewCoverImage(image: UIImage?, theme: MobileStageTheme) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            MobileGeometricSleeveFallback(
                canvas: theme.palette.canvasBackground,
                surface: theme.palette.surfaceBackground,
                ink: theme.ink,
                detail: theme.palette.secondaryInk,
                accent: theme.palette.accentButtonFill,
                hairline: theme.palette.separator,
                typography: theme.palette.studio.typography
            )
        }
    }
}
