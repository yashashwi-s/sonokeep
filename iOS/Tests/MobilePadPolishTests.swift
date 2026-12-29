import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// The iPad in narrow and wide windows, and its keyboard.
@MainActor
final class MobilePadPolishTests: XCTestCase {
    private struct Player: View {
        let window: UUID
        let workspace: IPadWorkspacePresentation
        @State private var panel: IPadNowPlayingPanel = .upNext

        var body: some View {
            IPadNowPlayingSplitView(state: .empty, actions: IPadNowPlayingActions(), selectedPanel: $panel)
                .environment(\.playerWindowID, window)
                .environment(workspace)
        }
    }

    private func makeWorkspace() throws -> IPadWorkspacePresentation {
        let name = "MobilePadPolishTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return IPadWorkspacePresentation(preferences: MobileInspectorPreferences(defaults: defaults))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func segments(in view: UIView) -> [UISegmentedControl] {
        view.subviews.flatMap { child in
            ((child as? UISegmentedControl).map { [$0] } ?? []) + segments(in: child)
        }
    }

    private func show(_ root: some View, size: CGSize) async throws -> UIWindow {
        _ = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        return window
    }

    /// In half an iPad the player shows the cover or the queue. Command-U closed the player there.
    func testTheQueueKeySwitchesBetweenCoverAndQueueInANarrowWindow() async throws {
        let id = UUID()
        let window = try await show(Player(window: id, workspace: makeWorkspace()), size: CGSize(width: 600, height: 900))
        let onCover = await eventually { self.segments(in: window).first?.selectedSegmentIndex == 0 }
        XCTAssertTrue(onCover)

        NotificationCenter.default.post(name: .sonoKeepMobileToggleQueue, object: UUID())
        NotificationCenter.default.post(name: .sonoKeepMobileToggleQueue, object: id)
        let onQueue = await eventually { self.segments(in: window).first?.selectedSegmentIndex == 1 }
        XCTAssertTrue(onQueue)

        NotificationCenter.default.post(name: .sonoKeepMobileToggleQueue, object: id)
        let back = await eventually { self.segments(in: window).first?.selectedSegmentIndex == 0 }
        XCTAssertTrue(back)
    }

    func testAPlayerOpenedForItsQueueStartsThere() async throws {
        let workspace = try makeWorkspace()
        workspace.opensPlayerOnQueue = true
        let window = try await show(Player(window: UUID(), workspace: workspace), size: CGSize(width: 600, height: 900))
        let onQueue = await eventually { self.segments(in: window).first?.selectedSegmentIndex == 1 }
        XCTAssertTrue(onQueue)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(segments(in: window).first?.selectedSegmentIndex, 1, "Nothing puts another page in front of it")
        let isForgotten = await eventually { !workspace.opensPlayerOnQueue }
        XCTAssertTrue(isForgotten, "The next time the player opens on the cover again")
    }

    /// Pulled wide with the iPad on its side, the inspector left a page of 316 points when the iPad was turned upright.
    func testAWideInspectorGivesWayToThePage() {
        let upright = MobileLayoutMetrics(containerWidth: 1024, containerHeight: 1366)
        let shown = min(460, upright.widestInspector(besideSidebar: upright.idealSidebarWidth))
        XCTAssertGreaterThanOrEqual(upright.containerWidth - upright.idealSidebarWidth - shown, 420)
        XCTAssertGreaterThanOrEqual(shown, upright.idealInspectorWidth, "The usual width is not touched")

        let sideways = MobileLayoutMetrics(containerWidth: 1366, containerHeight: 1024)
        XCTAssertGreaterThanOrEqual(sideways.widestInspector(besideSidebar: sideways.idealSidebarWidth), 460)
        XCTAssertEqual(upright.widestInspector(besideSidebar: 700), 280, "Never narrower than its buttons need")
    }
}
