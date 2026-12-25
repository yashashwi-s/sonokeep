import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Option-click on the red button closes every window, so it has to know about the unsaved tags of every window.
@MainActor
final class CloseAllQuestionTests: XCTestCase {
    private final class Closing: NSObject {
        var count = 0
        @objc func close(_ sender: Any?) { count += 1 }
    }

    func testUnsavedTagsInAnotherWindowCount() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepCloseAll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let second = state.makeSecondaryBrowserState(), third = state.makeSecondaryBrowserState()
        XCTAssertFalse(state.losesEditsWhenAllWindowsClose)
        second.hasUnsavedInspectorChanges = true
        XCTAssertFalse(state.losesEditsWhenClosed, "The first window alone loses nothing")
        XCTAssertTrue(state.losesEditsWhenAllWindowsClose)
        XCTAssertTrue(third.losesEditsWhenAllWindowsClose)
        third.discardEditsOfAllWindows()
        XCTAssertFalse(second.hasUnsavedInspectorChanges)
        XCTAssertFalse(state.losesEditsWhenAllWindowsClose)
    }

    func testTheRedButtonWithOptionAsksForAllWindows() {
        _ = NSApplication.shared
        let window = Closing(), button = NSButton(title: "", target: nil, action: nil)
        button.target = window
        button.action = #selector(Closing.close(_:))
        var asked = 0, closedAll = 0, answer = false
        let question = CloseButtonQuestion(button: button, mayClose: {
            asked += 1
            return answer
        }, closeAll: { closedAll += 1 })
        question.isOptionDown = { true }
        button.sendAction(button.action, to: button.target)
        XCTAssertEqual([asked, closedAll, window.count], [0, 1, 0], "AppKit must not close the other windows by itself")
        question.isOptionDown = { false }
        button.sendAction(button.action, to: button.target)
        XCTAssertEqual([asked, closedAll, window.count], [1, 1, 0])
        answer = true
        button.sendAction(button.action, to: button.target)
        XCTAssertEqual([asked, closedAll, window.count], [2, 1, 1])
    }

    /// `performClose` presses the red button again while the Option key is still down.
    func testCloseAllEndsWithRealWindows() async {
        _ = NSApplication.shared
        let windows = (0..<2).map { _ -> NSWindow in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            return window
        }
        defer { windows.forEach { $0.close() } }
        var rounds = 0, asked = 0
        let questions = windows.compactMap { window in
            window.standardWindowButton(.closeButton).map { button in
                CloseButtonQuestion(button: button, mayClose: {
                    asked += 1
                    return true
                }, closeAll: {
                    rounds += 1
                    guard rounds < 4 else { return }
                    windows.forEach { $0.performClose(nil) }
                })
            }
        }
        XCTAssertEqual(questions.count, 2)
        questions.forEach { question in question.isOptionDown = { true } }
        windows[0].standardWindowButton(.closeButton)?.performClick(nil)
        let areClosed = await eventually { windows.allSatisfy { !$0.isVisible } }
        XCTAssertTrue(areClosed)
        XCTAssertEqual(rounds, 1, "Close All must not begin again")
        XCTAssertEqual(asked, 0, "the question was answered for all windows")
    }
}
