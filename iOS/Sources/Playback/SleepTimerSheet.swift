import SwiftUI
import SonoKeepCore

/// Native iOS sheet for configuring the playback Sleep Timer:
/// 15, 30, 45, 60 minute presets, custom duration, and "End of this song".
public struct SleepTimerSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette

    @State private var customMinutes: Int = 20

    private let presets: [Int] = [15, 30, 45, 60]

    public init(controller: MobilePlaybackController) {
        self.controller = controller
    }

    private var hasActiveTimer: Bool {
        controller.sleepTimerEndOfSong
            || controller.isSleepTimerTimedActive
            || controller.sleepTimerRemainingSeconds != nil
    }

    public var body: some View {
        NavigationStack {
            List {
                if hasActiveTimer {
                    Section("Active Timer") {
                        SleepTimerActiveCountdownRow(
                            clock: controller.clock,
                            sleepTimerEndOfSong: controller.sleepTimerEndOfSong
                        )

                        Button(role: .destructive) {
                            controller.cancelSleepTimer()
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Text("Turn Off Sleep Timer")
                        }
                        .mobilePointerHover(.highlight)
                    }
                }

                Section("Stop Playback") {
                    Button {
                        controller.setSleepTimerEndOfSong()
                        MobileHaptics.sleepTimerSet(reduceMotion: reduceMotion)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("End of this song")
                                    .foregroundStyle(.primary)
                                Text("Stops cleanly with a gentle fade out when the current song finishes.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if controller.sleepTimerEndOfSong {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityAddTraits(controller.sleepTimerEndOfSong ? [.isSelected] : [])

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
            }
            .listStyle(.insetGrouped)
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
    }

    public static func formatCountdown(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.up)))
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    public static func spokenCountdown(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.up)))
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append(hours == 1 ? "1 hour" : "\(hours) hours")
        }
        if mins > 0 {
            parts.append(mins == 1 ? "1 minute" : "\(mins) minutes")
        }
        if secs > 0 || parts.isEmpty {
            parts.append(secs == 1 ? "1 second" : "\(secs) seconds")
        }
        return parts.joined(separator: " ")
    }
}

private struct SleepTimerActiveCountdownRow: View {
    @ObservedObject var clock: MobilePlaybackClock
    let sleepTimerEndOfSong: Bool

    var body: some View {
        HStack {
            Label(
                sleepTimerEndOfSong ? "Stops at end of this song" : "Time remaining",
                systemImage: "moon.zzz"
            )
            Spacer()
            if let remaining = clock.sleepTimerRemainingSeconds {
                Text(SleepTimerSheet.formatCountdown(remaining))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(SleepTimerSheet.spokenCountdown(remaining))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
