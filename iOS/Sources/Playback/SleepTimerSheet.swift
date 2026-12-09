import SwiftUI
import SonoKeepCore

/// Native iOS sheet for configuring the playback Sleep Timer:
/// 15, 30, 45, 60 minute presets, custom duration, and "End of this song".
public struct SleepTimerSheet: View {
    @ObservedObject public var controller: MobilePlaybackController
    @Environment(\.dismiss) private var dismiss

    @State private var customMinutes: Int = 20

    private let presets: [Int] = [15, 30, 45, 60]

    public init(controller: MobilePlaybackController) {
        self.controller = controller
    }

    private var hasActiveTimer: Bool {
        controller.sleepTimerEndOfSong || controller.sleepTimerRemainingSeconds != nil
    }

    public var body: some View {
        NavigationStack {
            List {
                if hasActiveTimer {
                    Section("Active Timer") {
                        HStack {
                            Label(activeStatusTitle, systemImage: "moon")
                            Spacer()
                            if let remaining = controller.sleepTimerRemainingSeconds {
                                Text(Self.formatCountdown(remaining))
                                    .font(.body.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button(role: .destructive) {
                            controller.cancelSleepTimer()
                        } label: {
                            Text("Turn Off Sleep Timer")
                        }
                    }
                }

                Section("Stop Playback") {
                    Button {
                        controller.setSleepTimerEndOfSong()
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("End of this song")
                                    .foregroundStyle(.primary)
                                Text("Stops cleanly with a gentle fade out when the current track finishes.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if controller.sleepTimerEndOfSong {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(controller.sleepTimerEndOfSong ? [.isSelected] : [])

                    ForEach(presets, id: \.self) { minutes in
                        Button {
                            controller.setSleepTimer(minutes: minutes)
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
                        dismiss()
                    } label: {
                        Text("Start \(customMinutes)-Minute Timer")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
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
    }

    private var activeStatusTitle: String {
        if controller.sleepTimerEndOfSong {
            return "Stops at end of this song"
        }
        return "Time remaining"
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
}
