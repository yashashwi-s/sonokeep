import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Clicks must answer at once. Times are the main-thread work behind each action with the whole window on screen,
/// in an unoptimised build, so the limits are far above what the shipped app needs.
@MainActor
final class InteractionSpeedTests: XCTestCase {

    private func makeState(tracks count: Int) async throws -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSpeed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(
            appDataDirectory: dir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        let tracks = (0..<count).map { index in
            Track(
                filePath: "/Records/Album \(index / 12)/\(index).flac",
                format: .flac,
                isLossless: true,
                title: "Track \(index)",
                artists: ["Artist \(index % 40)"],
                album: "Album \(index / 12)",
                trackNumber: index % 12 + 1
            )
        }
        try await state.database.upsertTracks(tracks)
        state.applyUpsertedTracks(tracks)
        return state
    }

    private func host<Content: View>(_ content: Content, state: AppState, size: NSSize) -> NSWindow {
        let view = NSHostingView(
            rootView: content.environmentObject(state).skThemedPresentation(appState: state)
        )
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// Runs an action and everything it makes the open windows do before the next frame can be drawn.
    private func milliseconds(_ windows: [NSWindow], _ action: () -> Void) -> Double {
        let start = ContinuousClock.now
        action()
        for _ in 0..<3 {
            RunLoop.main.run(mode: .default, before: Date())
            for window in windows {
                window.layoutIfNeeded()
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    private func report(_ name: String, _ samples: [Double], limit: Double) {
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        // The check keeps only lines with this beginning, so the times can be compared from one version to the next.
        print(String(format: "zprobe: error: click %@: median %.0f ms, worst %.0f ms", name, median, sorted.last ?? 0))
        XCTAssertLessThan(median, timeLimit(limit), name)
    }

    func testEqualizerAnswersAtOnce() async throws {
        let state = try await makeState(tracks: 3_000)
        let main = host(MainWindowView(), state: state, size: NSSize(width: 1_440, height: 900))
        defer { main.contentView = nil; main.close() }
        try await Task.sleep(for: .milliseconds(600))
        report("idle pass", (0..<5).map { _ in milliseconds([main]) {} }, limit: 200)

        var opened: [NSWindow] = []
        report("open equalizer popover", (0..<5).map { _ in
            milliseconds([main]) {
                opened.append(host(EQAndDSPView(isPopover: true) {}, state: state, size: NSSize(width: 452, height: 560)))
            }
        }, limit: 600)
        while opened.count > 1 {
            let window = opened.removeLast()
            window.contentView = nil
            window.close()
        }
        let popover = try XCTUnwrap(opened.first)
        defer { popover.contentView = nil; popover.close() }
        try await Task.sleep(for: .milliseconds(300))

        report("equalizer on/off", (0..<8).map { step in
            milliseconds([main, popover]) { state.setEqualizerMasterEnabled(step.isMultiple(of: 2)) }
        }, limit: 400)
        report("change equalizer preset", state.eqPresets.prefix(6).map { preset in
            milliseconds([main, popover]) { state.saveEQPreset(preset) }
        }, limit: 400)
        report("volume step", (0..<8).map { step in
            milliseconds([main, popover]) { state.volume = 0.5 + Float(step) * 0.05 }
        }, limit: 400)
    }

    func testRatingAWholeSelectionAnswersAtOnce() async throws {
        let state = try await makeState(tracks: 3_000)
        state.destination = .allTracks
        let main = host(MainWindowView(), state: state, size: NSSize(width: 1_440, height: 900))
        defer { main.contentView = nil; main.close() }
        try await Task.sleep(for: .milliseconds(600))

        report("select everything", (0..<4).map { step in
            milliseconds([main]) {
                state.selectedTrackIDs = step.isMultiple(of: 2) ? Set(state.allTracks.map(\.id)) : []
            }
        }, limit: 800)
        let library = state.allTracks
        report("show new ratings on 3,000 songs", (1...4).map { step in
            milliseconds([main]) { state.updateTracksInMemory(library) { $0.rating = step * 20 } }
        }, limit: 1_500)
        report("play another song", library.prefix(6).map { track in
            milliseconds([main]) { state.currentTrack = track }
        }, limit: 400)
    }
}
