import AppKit
import SwiftUI
import SonoKeepCore

/// 320 pt precision Practice & Named A–B Loops popover (100% Free).
/// Follows Swiss instrument typography with tabular hundredths precision and ±0.25s nudging.
public struct StudioPracticePopover: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    @State private var isShowingSaveComposer: Bool = false
    @State private var newLoopName: String = ""
    @State private var renamingLoopID: UUID? = nil
    @State private var renameDraft: String = ""

    public init() {}

    private var currentTrack: Track? { appState.currentTrack }
    private var pointA: Double? { appState.abLoop.pointASeconds }
    private var pointB: Double? { appState.abLoop.pointBSeconds }

    private var effectiveDuration: Double? {
        if appState.durationSeconds > 0 { return appState.durationSeconds }
        if let dur = currentTrack?.effectiveDurationSeconds, dur > 0 { return dur }
        return nil
    }

    private var canSaveCurrentLoop: Bool {
        guard currentTrack != nil, let a = pointA, let b = pointB else { return false }
        return TrackPracticeLoop.isValidRange(start: a, end: b, trackDuration: effectiveDuration)
    }

    private func canNudgeA(_ delta: Double) -> Bool {
        guard let a = pointA else { return false }
        if let b = pointB {
            return TrackPracticeLoop.nudgedStart(
                currentStart: a,
                currentEnd: b,
                delta: delta,
                trackDuration: effectiveDuration
            ) != nil
        }
        let candidate = ((a + delta) * 100.0).rounded() / 100.0
        guard candidate >= 0 else { return false }
        if let dur = effectiveDuration, candidate > dur + 0.001 { return false }
        return abs(candidate - a) >= 0.001
    }

    private func canNudgeB(_ delta: Double) -> Bool {
        guard let b = pointB else { return false }
        if let a = pointA {
            guard let candidate = TrackPracticeLoop.nudgedEnd(
                currentStart: a,
                currentEnd: b,
                delta: delta,
                trackDuration: effectiveDuration
            ) else { return false }
            return abs(candidate - b) >= 0.001
        }
        let raw = ((b + delta) * 100.0).rounded() / 100.0
        let candidate: Double
        if let dur = effectiveDuration {
            candidate = min(dur, raw)
        } else {
            candidate = raw
        }
        guard candidate >= 0 else { return false }
        return abs(candidate - b) >= 0.001
    }

    private func announceVoiceOver(_ text: String) {
        if let app = NSApp {
            NSAccessibility.post(
                element: app as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue
                ]
            )
        }
    }

    public var body: some View {
        let px = CGFloat(1.0 / max(1.0, displayScale))
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .firstTextBaseline) {
                Text("A–B LOOP")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(statusLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(appState.abLoop.isActive ? palette.accentText : palette.secondaryInk)
            }

            Button(MusicSurface.rehearsal.musicTitle) {
                if appState.theaterPresented {
                    appState.theaterPresented = false
                }
                if appState.destination == .theater {
                    appState.closeEmbeddedTheater()
                }
                if appState.isInNowPlaying {
                    appState.exitNowPlaying()
                }
                if let track = currentTrack, let a = pointA, let b = pointB, b > a {
                    let selection = MusicSelection(libraryID: appState.musicRoot.musicLibraryID,trackID: track.id,mediaRange: a..<b)
                    appState.musicWorkspace.show(.init(surface: .rehearsal, selection: selection))
                } else {
                    appState.openMusic(.rehearsal,track: currentTrack)
                }
                dismiss()
            }
            // Point A Row
            endpointRow(
                marker: "A",
                seconds: pointA,
                onSetCurrent: { appState.setLoopPointA() },
                canNudgeMinus: canNudgeA(-TrackPracticeLoop.nudgeStepSeconds),
                canNudgePlus: canNudgeA(TrackPracticeLoop.nudgeStepSeconds),
                onNudgeMinus: {
                    if let updated = appState.nudgeLoopA(by: -TrackPracticeLoop.nudgeStepSeconds) {
                        announceVoiceOver(String(localized: "Loop point A \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                },
                onNudgePlus: {
                    if let updated = appState.nudgeLoopA(by: TrackPracticeLoop.nudgeStepSeconds) {
                        announceVoiceOver(String(localized: "Loop point A \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                }
            )

            // Point B Row
            endpointRow(
                marker: "B",
                seconds: pointB,
                onSetCurrent: { appState.setLoopPointB() },
                canNudgeMinus: canNudgeB(-TrackPracticeLoop.nudgeStepSeconds),
                canNudgePlus: canNudgeB(TrackPracticeLoop.nudgeStepSeconds),
                onNudgeMinus: {
                    if let updated = appState.nudgeLoopB(by: -TrackPracticeLoop.nudgeStepSeconds) {
                        announceVoiceOver(String(localized: "Loop point B \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                },
                onNudgePlus: {
                    if let updated = appState.nudgeLoopB(by: TrackPracticeLoop.nudgeStepSeconds) {
                        announceVoiceOver(String(localized: "Loop point B \(TrackPracticeLoop.formatPreciseTime(updated))"))
                    }
                }
            )

            // Duration + Save / Clear Row
            HStack(spacing: 8) {
                if let a = pointA, let b = pointB, b > a {
                    Text("\(String(format: "%.2f", b - a)) seconds")
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text(currentTrack == nil ? "Play a track to loop" : "Set A and B to loop")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer(minLength: 4)

                if pointA != nil || pointB != nil {
                    Button("Clear") {
                        isShowingSaveComposer = false
                        appState.clearABLoop()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(minHeight: 28)
                    .padding(.horizontal, 6)
                    .accessibilityLabel("Clear active A–B loop")
                }

                Button("Save Loop") {
                    newLoopName = TrackPracticeLoop.defaultName(existingCount: appState.currentTrackPracticeLoops.count)
                    isShowingSaveComposer = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 28)
                .disabled(!canSaveCurrentLoop)
            }

            if isShowingSaveComposer && canSaveCurrentLoop {
                HStack(spacing: 6) {
                    TextField(
                        TrackPracticeLoop.defaultName(existingCount: appState.currentTrackPracticeLoops.count),
                        text: $newLoopName
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { commitSaveLoop() }

                    Button("Save") { commitSaveLoop() }
                        .buttonStyle(StudioPrimaryButton())
                        .controlSize(.small)

                    Button("Cancel") {
                        isShowingSaveComposer = false
                        newLoopName = ""
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                }
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: px)

            // Saved Loops Section
            VStack(alignment: .leading, spacing: 6) {
                Text("SAVED LOOPS")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk)

                if currentTrack == nil {
                    Text("No active track.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.vertical, 4)
                } else if appState.currentTrackPracticeLoops.isEmpty {
                    Text("No saved loops for this track.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.vertical, 4)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(appState.currentTrackPracticeLoops) { loop in
                                savedLoopRow(loop)
                            }
                        }
                    }
                    .frame(maxHeight: 196)
                }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(palette.background)
        .foregroundStyle(palette.ink)
        .onAppear {
            appState.refreshPracticeLoopsForCurrentTrack()
        }
    }

    private var statusLabel: String {
        if appState.abLoop.isActive { return String(localized: "Active") }
        if pointA != nil || pointB != nil { return String(localized: "Incomplete") }
        return String(localized: "Off")
    }

    private func endpointRow(
        marker: String,
        seconds: Double?,
        onSetCurrent: @escaping () -> Void,
        canNudgeMinus: Bool,
        canNudgePlus: Bool,
        onNudgeMinus: @escaping () -> Void,
        onNudgePlus: @escaping () -> Void
    ) -> some View {
        let px = CGFloat(1.0 / max(1.0, displayScale))
        return HStack(spacing: 10) {
            Button(action: onSetCurrent) {
                Text(marker)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(seconds != nil ? palette.accentText : palette.ink)
                    .frame(width: 28, height: 28)
                    .background(
                        seconds != nil ? palette.accentSoftFill : palette.surface,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: px)
                    )
            }
            .buttonStyle(.plain)
            .disabled(currentTrack == nil)
            .help("Set loop point \(marker) to current playback time")
            .accessibilityLabel("Set loop point \(marker) to current position")

            Text(seconds.map(TrackPracticeLoop.formatPreciseTime) ?? "--:--.--")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(seconds != nil ? palette.ink : palette.secondaryInk)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                nudgeButton(label: "−0.25", enabled: canNudgeMinus, action: onNudgeMinus)
                    .accessibilityLabel("Decrease loop point \(marker) by 0.25 seconds")
                nudgeButton(label: "+0.25", enabled: canNudgePlus, action: onNudgePlus)
                    .accessibilityLabel("Increase loop point \(marker) by 0.25 seconds")
            }
        }
    }

    private func nudgeButton(label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        let px = CGFloat(1.0 / max(1.0, displayScale))
        return Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(enabled ? palette.ink : palette.secondaryInk.opacity(0.45))
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: px)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    @ViewBuilder
    private func savedLoopRow(_ loop: TrackPracticeLoop) -> some View {
        let isMatchingActive: Bool = {
            guard let a = pointA, let b = pointB else { return false }
            return abs(a - loop.startSeconds) < 0.01 && abs(b - loop.endSeconds) < 0.01
        }()

        if renamingLoopID == loop.id {
            HStack(spacing: 6) {
                TextField("Loop name", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { commitRename(loop.id) }
                Button("Save") { commitRename(loop.id) }
                    .controlSize(.small)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel") {
                    renamingLoopID = nil
                    renameDraft = ""
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
            }
            .frame(minHeight: 28)
        } else {
            Button {
                appState.applyPracticeLoop(loop)
            } label: {
                HStack(spacing: 8) {
                    Text(loop.name)
                        .font(.system(size: 12.5, weight: isMatchingActive ? .semibold : .regular))
                        .foregroundStyle(isMatchingActive ? palette.accentText : palette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(loop.formattedRange)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .background(
                    isMatchingActive ? palette.accentSoftFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(loop.name), \(loop.formattedRange)")
            .accessibilityAddTraits(isMatchingActive ? .isSelected : [])
            .contextMenu {
                Button("Rename…") {
                    renamingLoopID = loop.id
                    renameDraft = loop.name
                }
                Divider()
                Button("Delete", role: .destructive) {
                    Task { await appState.deletePracticeLoop(id: loop.id) }
                }
            }
        }
    }

    private func commitSaveLoop() {
        let nameToSave = newLoopName
        isShowingSaveComposer = false
        newLoopName = ""
        Task {
            _ = await appState.saveCurrentPracticeLoop(name: nameToSave)
        }
    }

    private func commitRename(_ id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        renamingLoopID = nil
        renameDraft = ""
        Task {
            await appState.renamePracticeLoop(id: id, name: trimmed)
        }
    }
}
