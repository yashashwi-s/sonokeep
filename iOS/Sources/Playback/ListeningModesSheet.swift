import SwiftUI
import UIKit
import SonoKeepCore

struct MobileDriveModeView: View {
    @ObservedObject var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var keepAwake = false
    @State private var previousIdleSetting: Bool?

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: space.size.height < 420 ? 10 : 28) {
                    HStack {
                        driveButton("xmark", "Exit Drive Mode", size: 56) { dismiss() }
                        Spacer()
                        Text("Drive Mode").font(.headline)
                        Spacer()
                        driveButton(controller.isCurrentTrackLoved ? "heart.fill" : "heart",
                                    controller.isCurrentTrackLoved ? "Remove from Loved" : "Love song",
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
        .onChange(of: keepAwake) { _, enabled in
            if enabled {
                previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else {
                restoreIdleSetting()
            }
        }
        .onDisappear { restoreIdleSetting() }
    }

    private var metadata: some View {
        VStack(spacing: 8) {
            Text(controller.currentTrack?.displayTitle ?? "Not Playing")
                .font(.largeTitle.bold())
            if let track = controller.currentTrack {
                Text(track.artistDisplay).font(.title2.weight(.medium))
                Text(track.album).font(.title3).foregroundStyle(.secondary)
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
                driveButton("backward.fill", "Previous song", size: 60) { skip(forward: false) }
                Spacer(minLength: 4)
                driveButton(controller.isPlaying ? "pause.fill" : "play.fill",
                            controller.isPlaying ? "Pause" : "Play", size: 76) {
                    controller.togglePlayPause()
                }
                Spacer(minLength: 4)
                driveButton("forward.fill", "Next song", size: 60) { skip(forward: true) }
            }
            .frame(maxWidth: 390)
            .disabled(controller.currentTrack == nil)
        }
    }

    private func restoreIdleSetting() {
        if let previousIdleSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
            self.previousIdleSetting = nil
        }
    }

    private func skip(forward: Bool) {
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
    @State private var bookmarkName = ""

    var body: some View {
        List {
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
                        .accessibilityLabel("\(seconds < 0 ? "Back" : "Forward") \(abs(seconds)) seconds")
                    }
                }
                .buttonStyle(.plain)
                .font(.subheadline.monospacedDigit())
            }
            loop
                .disabled(controller.currentTrack == nil)
            bookmarks
        }
        .environment(\.defaultMinListRowHeight, 44)
        .mobileGroupedListSurface()
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: controller.currentTrack?.id) { _, _ in bookmarkName = "" }
    }

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 76), spacing: 8)]
    }

    private var speed: some View {
        Section("Playback Speed") {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    let selected = abs(controller.playbackRate - rate) < 0.001
                    Button {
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
                LabeledContent("Speed", value: String(format: "%.2f×", controller.playbackRate))
                    .monospacedDigit()
                Slider(value: $controller.playbackRate, in: 0.5...2, step: 0.05)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Playback speed")
                    .accessibilityValue(String(format: "%.2f times", controller.playbackRate))
            }
            Toggle("Preserve Pitch", isOn: $controller.preservePitch)
                .frame(minHeight: 44)
        }
    }

    private var loop: some View {
        Section {
            Button { controller.setABLoopStart() } label: {
                LabeledContent("Set A", value: loopTime(controller.abLoopStartSeconds))
                    .frame(minHeight: 44)
            }
            Button { controller.setABLoopEnd() } label: {
                LabeledContent("Set B", value: loopTime(controller.abLoopEndSeconds))
                    .frame(minHeight: 44)
            }
            Button("Clear Loop") { controller.clearABLoop() }
                .frame(minHeight: 44)
                .disabled(controller.abLoopStartSeconds == nil && controller.abLoopEndSeconds == nil)
        } header: {
            Text(controller.isABLoopActive ? "A–B Loop · Active" : "A–B Loop")
        } footer: {
            Text("Set B more than a quarter second after A to start looping.")
        }
    }

    private func loopTime(_ seconds: Double?) -> String {
        guard let seconds else { return "Unset" }
        let ticks = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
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
            ForEach(controller.currentTrackBookmarks) { bookmark in
                Button { controller.jumpToBookmark(bookmark) } label: {
                    LabeledContent(bookmark.name, value: bookmark.formattedTimestamp)
                        .frame(minHeight: 44)
                }
            }
            .onDelete { offsets in
                let removed = offsets.map { controller.currentTrackBookmarks[$0] }
                Task { for bookmark in removed { await controller.deleteBookmark(bookmark) } }
            }
        }
    }
}
