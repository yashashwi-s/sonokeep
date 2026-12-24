import SwiftUI
import SonoKeepCore

/// Stop at a playback boundary or after a chosen duration.
public struct SleepTimerSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette

    @State private var customMinutes: Int = 20
    @State private var stopAfterSongCount: Int = 3
    @State private var fadeDraft: Double
    @State private var isEditingFade = false

    private let presets: [Int] = [15, 30, 45, 60]

    public init(controller: MobilePlaybackController) {
        self.controller = controller
        _fadeDraft = State(initialValue: controller.sleepTimerFadeOutSeconds)
    }

    private var hasActiveTimer: Bool {
        controller.hasActiveSleepTimer
    }

    private func boundary(_ mode: MobileSleepTimerMode, action: @escaping () -> Void) -> some View {
        let selected = controller.sleepTimerMode == mode
        return Button {
            action()
            MobileHaptics.sleepTimerSet(reduceMotion: reduceMotion)
            dismiss()
        } label: {
            HStack {
                Text(mode.boundaryTitle)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(palette.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var songBoundaries: some View {
        Section("Stop Playback") {
            boundary(.endOfSong) { controller.setSleepTimerEndOfSong() }
            boundary(.endOfAlbum) { controller.setSleepTimerEndOfAlbum() }
            boundary(.endOfQueue) { controller.setSleepTimerEndOfQueue() }

            Stepper(value: $stopAfterSongCount, in: 1...10, step: 1) {
                HStack {
                    Text("Stop After Songs")
                    Spacer()
                    Text(countText(stopAfterSongCount, "song"))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                controller.setSleepTimer(songs: stopAfterSongCount)
                MobileHaptics.sleepTimerSet(reduceMotion: reduceMotion)
                dismiss()
            } label: {
                Text("Stop After \(countText(stopAfterSongCount, "Song"))")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .mobilePointerHover(.highlight)
        }
    }

    public var body: some View {
        NavigationStack {
            MobileList {
                if hasActiveTimer {
                    Section("Active Timer") {
                        SleepTimerActiveCountdownRow(
                            clock: controller.clock,
                            mode: controller.sleepTimerMode,
                            remainingSongs: controller.sleepTimerRemainingSongs
                        )

                        if controller.isSleepTimerTimedActive {
                            HStack(spacing: 12) {
                                Button {
                                    controller.extendSleepTimer(byMinutes: 5)
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    Label("+5 min", systemImage: "plus.circle")
                                        .mobileButtonLabel()
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .mobilePointerHover(.highlight)

                                Button {
                                    controller.extendSleepTimer(byMinutes: 10)
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    Label("+10 min", systemImage: "plus.circle")
                                        .mobileButtonLabel()
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .mobilePointerHover(.highlight)
                            }
                            .padding(.vertical, 2)
                        }

                        Button(role: .destructive) {
                            controller.cancelSleepTimer()
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Text("Turn Off Sleep Timer")
                        }
                        .mobilePointerHover(.highlight)
                    }
                }

                // A radio station has no songs to count.
                if controller.liveRadio?.isOn != true { songBoundaries }

                Section("Duration") {
                    ForEach(presets, id: \.self) { minutes in
                        Button {
                            controller.setSleepTimer(minutes: minutes)
                            MobileHaptics.sleepTimerSet(reduceMotion: reduceMotion)
                            dismiss()
                        } label: {
                            HStack {
                                Text("\(minutes) minutes")
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                    }
                }

                Section("Custom Duration") {
                    Stepper(value: $customMinutes, in: 5...180, step: 5) {
                        HStack {
                            Text("Duration")
                            Spacer()
                            Text("\(customMinutes) min")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        controller.setSleepTimer(minutes: customMinutes)
                        MobileHaptics.sleepTimerSet(reduceMotion: reduceMotion)
                        dismiss()
                    } label: {
                        Text("Start \(customMinutes)-Minute Timer")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .mobilePointerHover(.highlight)
                }

                Section {
                    let displayedFade = isEditingFade ? fadeDraft : controller.sleepTimerFadeOutSeconds
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Fade-Out Duration") {
                            Text("\(Int(displayedFade.rounded())) s")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { isEditingFade ? fadeDraft : controller.sleepTimerFadeOutSeconds },
                                set: { next in
                                    let clamped = max(2.0, min(15.0, next))
                                    fadeDraft = clamped
                                    if !isEditingFade {
                                        controller.sleepTimerFadeOutSeconds = clamped
                                    }
                                }
                            ),
                            in: 2...15,
                            step: 1,
                            onEditingChanged: { editing in
                                if editing {
                                    fadeDraft = controller.sleepTimerFadeOutSeconds
                                    isEditingFade = true
                                } else {
                                    isEditingFade = false
                                    if abs(controller.sleepTimerFadeOutSeconds - fadeDraft) > 0.001 {
                                        controller.sleepTimerFadeOutSeconds = fadeDraft
                                    }
                                }
                            }
                        )
                            .frame(minHeight: 44)
                            .accessibilityLabel("Sleep timer fade-out duration")
                            .accessibilityValue("\(Int(displayedFade.rounded())) seconds")
                    }
                } header: {
                    Text("Fade-Out")
                } footer: {
                    Text("Gradually lowers output volume over the final seconds before pausing.")
                }
            }
            .listStyle(.insetGrouped)
            .mobileGroupedListSurface()
            .navigationTitle("Sleep Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationBackground(.regularMaterial)
        .mobilePresentationSizingForm()
        .onChange(of: controller.sleepTimerFadeOutSeconds) { _, newValue in
            if !isEditingFade {
                fadeDraft = newValue
            }
        }
        .onDisappear {
            if isEditingFade {
                isEditingFade = false
                if abs(controller.sleepTimerFadeOutSeconds - fadeDraft) > 0.001 {
                    controller.sleepTimerFadeOutSeconds = fadeDraft
                }
            }
        }
    }

    public static func formatCountdown(_ seconds: Double) -> String {
        let clamped = max(0, Int(clamped: seconds.rounded(.up)))
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    public static func spokenCountdown(_ seconds: Double) -> String {
        let clamped = max(0, Int(clamped: seconds.rounded(.up)))
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append(hours == 1 ? String(localized: "1 hour") : String(localized: "\(hours) hours"))
        }
        if mins > 0 {
            parts.append(mins == 1 ? String(localized: "1 minute") : String(localized: "\(mins) minutes"))
        }
        if secs > 0 || parts.isEmpty {
            parts.append(secs == 1 ? String(localized: "1 second") : String(localized: "\(secs) seconds"))
        }
        return parts.joined(separator: " ")
    }
}

private extension MobileSleepTimerMode {
    var boundaryTitle: String {
        switch self {
        case .endOfSong: String(localized: "End of this song")
        case .endOfAlbum: String(localized: "End of this album")
        case .endOfQueue: String(localized: "End of queue")
        case .timed: String(localized: "Time remaining")
        case .off: String(localized: "Off")
        }
    }
}

private struct SleepTimerActiveCountdownRow: View {
    @ObservedObject var clock: MobilePlaybackClock
    let mode: MobileSleepTimerMode
    let remainingSongs: Int?

    private var titleText: String {
        if let songs = remainingSongs, songs > 0 {
            return String(localized: "Stop after \(countText(songs, "song"))")
        }
        return mode.boundaryTitle
    }

    var body: some View {
        HStack {
            Label(
                titleText,
                systemImage: "moon.zzz"
            )
            Spacer()
            if mode == .timed, let remaining = clock.sleepTimerRemainingSeconds {
                Text(SleepTimerSheet.formatCountdown(remaining))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(SleepTimerSheet.spokenCountdown(remaining))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
