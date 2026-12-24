import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// What building the pieces of the slowest pages costs, one by one. The numbers are only printed.
@MainActor
final class ZZZPagePartsTests: XCTestCase {
    private func cost<V: View>(_ state: AppState, _ name: String, @ViewBuilder _ view: () -> V) async -> String {
        var times: [Double] = []
        for _ in 0..<5 {
            let made = view()
            let start = CFAbsoluteTimeGetCurrent()
            let host = NSHostingView(rootView: made.environmentObject(state).skThemedPresentation(appState: state))
            host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 700)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            window.contentView = nil
            window.close()
            await Task.yield()
        }
        return "\(name) \(Int(times.sorted()[2]))"
    }

    func testPartsOfSlowPages() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(200)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let words = Picker("Order", selection: .constant(0)) { Text("Up Next").tag(0); Text("History").tag(1) }
        var lines: [String] = []
        lines.append(await cost(state, "nothing") { Color.clear })
        lines.append(await cost(state, "10 texts") { VStack { ForEach(0..<10, id: \.self) { Text(verbatim: "Line \($0)") } } })
        lines.append(await cost(state, "10 buttons") { VStack { ForEach(0..<10, id: \.self) { Button("Line \($0)") {}.buttonStyle(.bordered) } } })
        lines.append(await cost(state, "10 checkboxes") { VStack { ForEach(0..<10, id: \.self) { Toggle("Line \($0)", isOn: .constant(true)).toggleStyle(.checkbox) } } })
        lines.append(await cost(state, "10 menus") { VStack { ForEach(0..<10, id: \.self) { Menu("Line \($0)") { Button("One") {} } } } })
        lines.append(await cost(state, "10 sliders") { VStack { ForEach(0..<10, id: \.self) { _ in Slider(value: .constant(0.5)) } } })
        lines.append(await cost(state, "segments") { words.segmentedSwitch() })
        lines.append(await cost(state, "pop-up") { words.pickerStyle(.menu) })
        lines.append(await cost(state, "segments or menu") { words.segmentsOrMenu() })
        lines.append(await cost(state, "Auto-DJ") { AutoDJHeaderControl() })
        lines.append(await cost(state, "queue") { PlayQueueView() })
        lines.append(await cost(state, "radio") { SonicRadioView() })
        lines.append(await cost(state, "equalizer") { EQAndDSPView() })
        lines.append(await cost(state, "workbench") { TagWorkbenchView() })
        lines.append(await cost(state, "genres") { GenresView() })
        print("zprobe: error: parts: " + lines.joined(separator: ", "))
    }
}
