import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The window of the app, whose pages reach below its title bar. In a plain test window nothing can slip under the title bar.
@MainActor
final class RealWindowTests: XCTestCase {
    private static let pages: [(String, SidebarDestination)] = [
        ("home", .home), ("tracks", .allTracks), ("recent", .recentlyAdded), ("albums", .albums), ("artists", .artists), ("genres", .genres),
        ("folders", .folders), ("years", .yearsAndDecades), ("formats", .hiResAndFormats), ("classical", .classical), ("radio", .radio),
        ("insights", .insights(.overview)), ("devices", .devices), ("inbox", .inbox), ("tags", .tagWorkbench), ("health", .libraryHealth),
        ("duplicates", .duplicateFinder), ("genreCleanup", .genreCleanup), ("virtualTags", .virtualTags), ("converter", .cueAndConverter),
        ("importExport", .importExport), ("equalizer", .eqAndDSP), ("queue", .playQueue)
    ]

    /// Fields that lie below the title bar, where nobody can read or click them.
    private func hiddenFields(_ robot: MacRobot) -> [String] {
        guard let content = robot.window.contentView else { return [] }
        let top = robot.window.contentLayoutRect.maxY
        func all(_ view: NSView) -> [NSView] { view.isHidden ? [] : [view] + view.subviews.flatMap(all) }
        return all(content).compactMap { $0 as? NSTextField }.filter { $0.isEditable && !$0.visibleRect.isEmpty && $0.enclosingScrollView == nil }.compactMap { field in
            let frame = field.convert(field.bounds, to: nil)
            return frame.maxY > top + 1 ? "\(field.placeholderString ?? "?") \(Int(frame.maxY - top)) pt too high" : nil
        }
    }

    func testNothingSlipsUnderTheTitleBar() async throws {
        let only = ProcessInfo.processInfo.environment["SONOKEEP_PAGES"]?.split(separator: ",").map(String.init)
        let folder = ProcessInfo.processInfo.environment["SONOKEEP_PAGE_PICTURES"]
        let robot = try await MacRobot(size: NSSize(width: 1_380, height: 820), tracks: MacRobot.songs(18)) { state in
            state.destination = .home
            state.currentTrack = state.allTracks.first
            state.editLook { $0.scheme = ProcessInfo.processInfo.environment["SONOKEEP_LIGHT"] == nil ? .dark : .light }
        }
        defer { robot.close() }
        robot.window.styleMask.insert(.fullSizeContentView)
        robot.window.toolbarStyle = .unified
        robot.window.titlebarAppearsTransparent = true
        await robot.show(forPicture: folder != nil)
        func check(_ name: String) {
            let hidden = hiddenFields(robot)
            XCTAssertEqual(hidden, [], name)
            guard let folder, let image = ZZPictureTests.onScreen(robot.window),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return }
            try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).jpg"))
        }
        for (name, page) in Self.pages where only?.contains(name) ?? true {
            robot.state.destination = page
            await robot.settle(0.8)
            check("\(name)-1")
            robot.state.setStudioRightPanelVisible(true)
            await robot.settle(0.8)
            check("\(name)-2-panel")
            robot.state.setStudioRightPanelVisible(false)
            await robot.settle(0.6)
            check("\(name)-3-closed")
        }
    }
}
