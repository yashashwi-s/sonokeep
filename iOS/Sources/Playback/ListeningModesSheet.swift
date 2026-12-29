import SwiftUI
import UIKit
import SonoKeepCore

struct MobileDriveModeView: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var keepAwake = false
    @State private var idleTimerToken = UUID()

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: space.size.height < 420 ? 10 : 28) {
                    HStack {
                        driveButton("xmark", String(localized: "Exit Drive Mode"), size: 56) { dismiss() }
                        Spacer()
                        Text("Drive Mode").font(.headline)
                        Spacer()
                        driveButton(controller.isCurrentTrackLoved ? "heart.fill" : "heart",
                                    controller.isCurrentTrackLoved ? String(localized: "Remove from Loved") : String(localized: "Love song"),
                                    size: 56) {
                            MobileHaptics.loveToggled(isLoved: !controller.isCurrentTrackLoved, reduceMotion: reduceMotion)
                            Task { await controller.toggleLoveCurrentTrack() }
                        }
                        .disabled(controller.currentTrack == nil)
                    }
                    Spacer(minLength: 0)
                    if space.size.width > 580 && space.size.height < 480 && !typeSize.isAccessibilitySize {
                        HStack(spacing: 28) {
                            metadata.frame(maxWidth: .infinity)
                            transport.frame(maxWidth: .infinity)
                        }
                    } else {
                        metadata
                        transport
                    }
                    Spacer(minLength: 0)
                    Toggle("Keep Screen Awake", isOn: $keepAwake).frame(minHeight: 56)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .frame(maxWidth: 760, minHeight: space.size.height)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                    let delta = drag.translation
                    guard abs(delta.width) > 64, abs(delta.width) > abs(delta.height) * 1.5,
                          drag.startLocation.y < space.size.height - 64 else { return }
                    skip(forward: delta.width < 0)
                })
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear { applyIdleTimerPolicy() }
        .onChange(of: keepAwake) { _, _ in
            applyIdleTimerPolicy()
        }
        .onChange(of: scenePhase) { _, _ in
            applyIdleTimerPolicy()
        }
        .onDisappear { restoreIdleSetting() }
    }

    private var metadata: some View {
        VStack(spacing: 8) {
            Text(controller.currentTrack?.displayTitle ?? String(localized: "Not Playing"))
                .font(.largeTitle.bold())
            if let track = controller.currentTrack {
                if let problem = controller.silenceReason {
                    // The player that says it lies behind this page.
                    Text(problem).font(.title3.weight(.medium)).foregroundStyle(.orange)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 4)
                } else {
                    Text(track.artistDisplay).font(.title2.weight(.medium))
                    Text(track.album).font(.title3).foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
    }

    private var transport: some View {
        VStack(spacing: 18) {
            ListeningProgress(clock: controller.clock)
            HStack(spacing: 0) {
                driveButton("backward.fill", String(localized: "Previous song"), size: 60) { skip(forward: false) }
                Spacer(minLength: 4)
                driveButton(controller.isPlaying ? "pause.fill" : "play.fill",
                            controller.isPlaying ? String(localized: "Pause") : String(localized: "Play"), size: 76) {
                    controller.togglePlayPause()
                }
                Spacer(minLength: 4)
                driveButton("forward.fill", String(localized: "Next song"), size: 60) { skip(forward: true) }
                    .disabled(!controller.hasSongToSkipTo)
                    .opacity(controller.hasSongToSkipTo || controller.currentTrack == nil ? 1 : 0.35)
            }
            .frame(maxWidth: 390)
            .disabled(controller.currentTrack == nil)
            .opacity(controller.currentTrack == nil ? 0.35 : 1)
        }
    }

    private func applyIdleTimerPolicy() {
        if keepAwake && scenePhase == .active {
            SharedIdleTimerCoordinator.shared.setKeepAwake(true, token: idleTimerToken)
        } else {
            SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
        }
    }

    private func restoreIdleSetting() {
        SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
    }

    private func skip(forward: Bool) {
        // After the last song a swipe would stop the music.
        guard !forward || controller.hasSongToSkipTo else { return }
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        Task {
            if forward { await controller.nextTrack() }
            else { await controller.previousTrack() }
        }
    }

    private func driveButton(_ symbol: String, _ title: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(size == 76 ? Color.black : Color.white)
                .frame(width: size, height: size)
                .background(size == 76 ? Color.white : Color(white: 0.18), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct ListeningProgress: View {
    @ObservedObject var clock: MobilePlaybackClock

    var body: some View {
        VStack {
            ProgressView(value: min(max(0, clock.currentTime), max(0, clock.duration)), total: max(1, clock.duration))
                .tint(.primary)
            HStack {
                Text(SleepTimerSheet.formatCountdown(clock.currentTime.rounded(.down)))
                Spacer()
                Text("−" + SleepTimerSheet.formatCountdown(clock.duration - clock.currentTime))
            }
            .font(.headline.monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(SleepTimerSheet.spokenCountdown(clock.currentTime)) of \(SleepTimerSheet.spokenCountdown(clock.duration))")
    }
}

struct MobileStudyPracticeSheet: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MobilePracticePanel(controller: controller)
                .navigationTitle("Study / Practice")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { controller.togglePlayPause() } label: {
                            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        }
                        .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The sheet and iPad inspector share the same transport, loop and bookmark controls.
struct MobilePracticePanel: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @State private var bookmarkName = ""
    @State private var loopEndWasRefused = false
    @State private var showingSaveLoopAlert = false
    @State private var saveLoopNameDraft = ""
    @State private var renamingLoop: TrackPracticeLoop?
    @State private var renameLoopDraft = ""
    @State private var speedDraft: Double = 1.0
    @State private var isEditingSpeed = false

    var body: some View {
        MobileList {
            speed
            Section("Quick Jumps") {
                ListeningProgress(clock: controller.clock)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach([-30, -15, -5, 5, 15, 30], id: \.self) { seconds in
                        Button {
                            if seconds < 0 { controller.skipBackward(seconds: Double(-seconds)) }
                            else { controller.skipForward(seconds: Double(seconds)) }
                        } label: {
                            Text(String(format: "%+ds", seconds))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(.quaternary, in: Capsule())
                        }
                        .accessibilityLabel(seconds < 0 ? Text("Back \(-seconds) seconds") : Text("Forward \(seconds) seconds"))
                    }
                }
                .buttonStyle(.plain)
                .font(.subheadline.monospacedDigit())
            }
            loop
                .disabled(controller.currentTrack == nil)
            savedLoops
                .disabled(controller.currentTrack == nil)
            bookmarks
        }
        .environment(\.defaultMinListRowHeight, 44)
        .mobileGroupedListSurface()
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            speedDraft = controller.playbackRate
        }
        .onChange(of: controller.playbackRate) { _, newRate in
            if !isEditingSpeed {
                speedDraft = newRate
            }
        }
        .onDisappear {
            if isEditingSpeed {
                isEditingSpeed = false
                if abs(controller.playbackRate - speedDraft) > 0.0001 {
                    controller.playbackRate = speedDraft
                }
            }
        }
        .onChange(of: controller.currentTrack?.id) { _, _ in
            bookmarkName = ""
            loopEndWasRefused = false
            showingSaveLoopAlert = false // it names a passage of the song before
        }
        .alert("Save Practice Loop", isPresented: $showingSaveLoopAlert) {
            TextField("Loop name", text: $saveLoopNameDraft)
            Button("Save") {
                let name = saveLoopNameDraft
                Task { _ = await controller.saveCurrentPracticeLoop(name: name) }
                saveLoopNameDraft = ""
            }
            Button("Cancel", role: .cancel) {
                saveLoopNameDraft = ""
            }
        } message: {
            if let a = controller.abLoopStartSeconds, let b = controller.abLoopEndSeconds {
                Text("\(TrackPracticeLoop.formatPreciseTime(a)) – \(TrackPracticeLoop.formatPreciseTime(b))")
            }
        }
        .alert(
            "Rename Loop",
            isPresented: Binding(
                get: { renamingLoop != nil },
                set: { if !$0 { renamingLoop = nil } }
            ),
            presenting: renamingLoop
        ) { target in
            TextField("Loop name", text: $renameLoopDraft)
            Button("Save") {
                let updatedName = renameLoopDraft
                Task { _ = await controller.renamePracticeLoop(target, name: updatedName) }
                renamingLoop = nil
                renameLoopDraft = ""
            }
            Button("Cancel", role: .cancel) {
                renamingLoop = nil
            }
        }
    }

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 76), spacing: 8)]
    }

    private var speed: some View {
        let displayedRate = isEditingSpeed ? speedDraft : controller.playbackRate
        return Section("Playback Speed") {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    let selected = abs(displayedRate - rate) < 0.001
                    Button {
                        isEditingSpeed = false
                        speedDraft = rate
                        controller.playbackRate = rate
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text(rate.formatted(.number.precision(.fractionLength(1...2))) + "×")
                            .font(.subheadline.monospacedDigit().weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(.quaternary, in: Capsule())
                            .overlay { if selected { Capsule().stroke(Color.primary, lineWidth: 2) } }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)
            VStack {
                LabeledContent("Speed", value: shownNumber("%.2f×", displayedRate))
                    .monospacedDigit()
                Slider(
                    value: Binding(
                        get: { isEditingSpeed ? speedDraft : controller.playbackRate },
                        set: { next in
                            let clamped = max(0.5, min(2.0, next))
                            speedDraft = clamped
                            if isEditingSpeed {
                                controller.engine.setPlaybackRate(clamped, preservePitch: controller.preservePitch)
                            } else {
                                controller.playbackRate = clamped
                            }
                        }
                    ),
                    in: 0.5...2,
                    step: 0.05,
                    onEditingChanged: { editing in
                        if editing {
                            speedDraft = controller.playbackRate
                            isEditingSpeed = true
                        } else {
                            isEditingSpeed = false
                            if abs(controller.playbackRate - speedDraft) > 0.0001 {
                                controller.playbackRate = speedDraft
                            }
                        }
                    }
                )
                    .frame(minHeight: 44)
                    .accessibilityLabel("Playback speed")
                    .accessibilityValue("\(shownNumber("%.2f", displayedRate)) times")
            }
            Toggle("Preserve Pitch", isOn: $controller.preservePitch)
                .frame(minHeight: 44)
        }
    }

    private var loop: some View {
        Section {
            loopEndpointRow(
                tag: "A",
                value: controller.abLoopStartSeconds,
                canNudgeBack: controller.canNudgeLoopABackward,
                canNudgeForward: controller.canNudgeLoopAForward,
                onSetHere: {
                    controller.setABLoopStart()
                    loopEndWasRefused = false
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    if let updated = controller.abLoopStartSeconds {
                        UIAccessibility.post(notification: .announcement, argument: String(localized: "Loop \("A") \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                },
                onNudge: { delta in
                    if let updated = controller.nudgeLoopA(by: delta) {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        UIAccessibility.post(notification: .announcement, argument: String(localized: "Loop \("A") \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                }
            )

            loopEndpointRow(
                tag: "B",
                value: controller.abLoopEndSeconds,
                canNudgeBack: controller.canNudgeLoopBBackward,
                canNudgeForward: controller.canNudgeLoopBForward,
                onSetHere: {
                    // After A was set and the song was moved back, this did nothing at all.
                    guard controller.setABLoopEnd() else {
                        loopEndWasRefused = true
                        MobileHaptics.error(reduceMotion: reduceMotion)
                        return
                    }
                    loopEndWasRefused = false
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    if let updated = controller.abLoopEndSeconds {
                        UIAccessibility.post(notification: .announcement, argument: String(localized: "Loop \("B") \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                },
                onNudge: { delta in
                    if let updated = controller.nudgeLoopB(by: delta) {
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        UIAccessibility.post(notification: .announcement, argument: String(localized: "Loop \("B") \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                }
            )

            HStack(spacing: 12) {
                if loopEndWasRefused {
                    Text("B has to come after A.")
                        .font(.subheadline)
                        .foregroundStyle(palette.cautionColor)
                } else if let a = controller.abLoopStartSeconds, let b = controller.abLoopEndSeconds, b > a {
                    Text("\(shownNumber("%.2f", b - a)) seconds")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text("Set A and B to loop")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer(minLength: 8)

                Button {
                    saveLoopNameDraft = controller.nextDefaultPracticeLoopName()
                    showingSaveLoopAlert = true
                } label: {
                    Text("Save Loop")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(controller.isABLoopActive ? palette.accentColor : palette.secondaryInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!controller.isABLoopActive)
            }

            markProblem(aboutLoop: true)

            Button("Clear Loop") {
                controller.clearABLoop()
                loopEndWasRefused = false
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .disabled(controller.abLoopStartSeconds == nil && controller.abLoopEndSeconds == nil)
        } header: {
            HStack(spacing: 6) {
                Text("A–B Loop")
                MobileInfoPopoverButton(
                    title: String(localized: "A–B Loop"),
                    message: String(localized: "Tap A or B to mark the current time, nudge in quarter-second steps, or save named passages for this song.")
                )
                Spacer()
                if controller.isABLoopActive {
                    Text("Active")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accentColor)
                }
            }
        }
    }

    @ViewBuilder
    private func loopEndpointRow(
        tag: String,
        value: Double?,
        canNudgeBack: Bool,
        canNudgeForward: Bool,
        onSetHere: @escaping () -> Void,
        onNudge: @escaping (Double) -> Void
    ) -> some View {
        let formatted = value.map(TrackPracticeLoop.formatPreciseTime) ?? String(localized: "Unset")
        let mainButton = Button(action: onSetHere) {
            HStack(spacing: 10) {
                Text(tag)
                    .font(.subheadline.weight(.semibold).monospaced())
                    .foregroundStyle(palette.primaryInk)
                    .frame(width: 18, alignment: .leading)
                Text(formatted)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(value == nil ? palette.secondaryInk : palette.primaryInk)
                    .lineLimit(1)
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Set loop point \(tag)")
        .accessibilityValue(formatted)

        let nudgeControls = HStack(spacing: 6) {
            Button {
                onNudge(-TrackPracticeLoop.nudgeStepSeconds)
            } label: {
                Text("−0.25")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(canNudgeBack ? palette.primaryInk : palette.secondaryInk.opacity(0.45))
                    .padding(.horizontal, 10)
                    .frame(minWidth: 54, minHeight: 44)
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canNudgeBack)
            .accessibilityLabel("Nudge loop point \(tag) earlier by 0.25 seconds")

            Button {
                onNudge(TrackPracticeLoop.nudgeStepSeconds)
            } label: {
                Text("+0.25")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(canNudgeForward ? palette.primaryInk : palette.secondaryInk.opacity(0.45))
                    .padding(.horizontal, 10)
                    .frame(minWidth: 54, minHeight: 44)
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canNudgeForward)
            .accessibilityLabel("Nudge loop point \(tag) later by 0.25 seconds")
        }

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                mainButton
                nudgeControls
            }
            .padding(.vertical, 2)
        } else {
            HStack(spacing: 8) {
                mainButton
                Spacer(minLength: 4)
                nudgeControls
            }
        }
    }

    @ViewBuilder
    private var savedLoops: some View {
        if !controller.currentTrackPracticeLoops.isEmpty {
            Section("Saved Loops") {
                ForEach(controller.currentTrackPracticeLoops) { savedLoop in
                    let isActiveMatch: Bool = {
                        guard let a = controller.abLoopStartSeconds, let b = controller.abLoopEndSeconds else { return false }
                        return abs(a - savedLoop.startSeconds) < 0.01 && abs(b - savedLoop.endSeconds) < 0.01
                    }()
                    Button {
                        controller.applyPracticeLoop(savedLoop)
                        loopEndWasRefused = false
                        UIAccessibility.post(notification: .announcement, argument: String(localized: "Applied \(savedLoop.name), \(savedLoop.formattedRange)"))
                    } label: {
                        HStack(spacing: 10) {
                            Text(savedLoop.name)
                                .font(.body.weight(isActiveMatch ? .semibold : .regular))
                                .foregroundStyle(isActiveMatch ? palette.accentColor : palette.primaryInk)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            Spacer(minLength: 8)
                            Text(savedLoop.formattedRange)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(savedLoop.name), \(savedLoop.formattedRange)")
                    .accessibilityAddTraits(isActiveMatch ? .isSelected : [])
                    .accessibilityHint("Applies this loop and jumps to its start")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) { // nothing brings a loop back
                        Button("Delete", role: .destructive) {
                            Task { await controller.deletePracticeLoop(id: savedLoop.id) }
                        }
                        Button("Rename") {
                            renamingLoop = savedLoop
                            renameLoopDraft = savedLoop.name
                        }
                        .tint(palette.accentColor)
                    }
                    .contextMenu {
                        Button("Apply Loop", systemImage: "repeat") {
                            controller.applyPracticeLoop(savedLoop)
                            loopEndWasRefused = false
                        }
                        Button("Rename…", systemImage: "pencil") {
                            renamingLoop = savedLoop
                            renameLoopDraft = savedLoop.name
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { await controller.deletePracticeLoop(id: savedLoop.id) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markProblem(aboutLoop: Bool) -> some View {
        if let problem = controller.markProblem, controller.markProblemIsAboutLoop == aboutLoop {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(palette.cautionColor)
        }
    }

    private var bookmarks: some View {
        Section("Track Bookmarks") {
            TextField("Label (optional)", text: $bookmarkName)
                .accessibilityLabel("Optional bookmark label")
                .frame(minHeight: 44)
            Button {
                let label = bookmarkName
                let position = controller.currentTime
                Task {
                    if await controller.addBookmark(name: label, at: position) != nil, bookmarkName == label {
                        bookmarkName = ""
                    }
                }
            } label: {
                Label("Add Bookmark Here", systemImage: "bookmark")
                    .frame(minHeight: 44)
            }
            .disabled(controller.currentTrack == nil)
            markProblem(aboutLoop: false)
            ForEach(controller.currentTrackBookmarks) { bookmark in
                Button { controller.jumpToBookmark(bookmark) } label: {
                    LabeledContent(bookmark.name, value: bookmark.formattedTimestamp)
                        .frame(minHeight: 44)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { // nor a bookmark
                    Button("Delete", role: .destructive) {
                        Task { await controller.deleteBookmark(bookmark) }
                    }
                }
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { await controller.deleteBookmark(bookmark) }
                    }
                }
            }
        }
    }
}
