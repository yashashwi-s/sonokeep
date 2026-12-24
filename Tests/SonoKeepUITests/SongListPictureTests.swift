import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Pictures of the whole window, taken like those for the App Store. On macOS 26 they had holes where the song list is as soon as
/// a header cell of ours drew itself completely.
@MainActor
final class SongListPictureTests: XCTestCase {
    /// The window the store pictures are drawn from.
    private final class ShotWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 1 }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private func songTable(in view: NSView) -> SonoKeepNSTableView? {
        (view as? SonoKeepNSTableView) ?? view.subviews.lazy.compactMap { self.songTable(in: $0) }.first
    }

    func testTheSongListIsWholeInAPictureOfTheWindow() async throws {
        _ = NSApplication.shared
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true
        try await state.database.upsertTracks(MacRobot.songs(60))
        await state.reloadTracksFromDatabase()
        state.destination = .allTracks
        let size = NSSize(width: 1_240, height: 800)
        for dark in [false, true] {
            state.editDetails { $0.patch.appearance = StudioAppearancePreferences(skin: dark ? .graphite : .paper, scheme: dark ? .dark : .light) }
            let palette = SKTokens.palette(appearance: state.studioAppearance, dark: dark, seed: nil, increaseContrast: false)
            let host = NSHostingView(rootView: MainWindowView()
                .environmentObject(state)
                .environment(\.skPalette, palette)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.controlActiveState, .key)
                .frame(width: size.width, height: size.height))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.frame = NSRect(origin: .zero, size: size)
            let window = ShotWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(size)
            defer {
                window.contentView = nil
                window.close()
            }
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(100))
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            let picture = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            picture.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: picture)

            let table = try XCTUnwrap(songTable(in: host))
            let header = try XCTUnwrap(table.headerView)
            let shown = try XCTUnwrap(table.enclosingScrollView)
            let list = shown.convert(shown.bounds, to: nil)
            var holes = 0
            for x in stride(from: list.minX + 2, to: list.maxX - 2, by: 9) {
                for y in stride(from: list.minY + 2, to: list.maxY - 2, by: 9)
                where (picture.colorAt(x: Int(x), y: Int(size.height - y))?.alphaComponent ?? 0) < 0.5 { holes += 1 }
            }
            XCTAssertEqual(holes, 0, "see-through places in the list, dark: \(dark)")

            let wanted = try XCTUnwrap(palette.surfaceNSColor.usingColorSpace(.sRGB))
            let title = header.headerRect(ofColumn: 1), last = header.headerRect(ofColumn: table.numberOfColumns - 1).maxX
            var places = [("title", NSPoint(x: title.maxX - 30, y: 5))]
            if header.bounds.maxX > last + 8 { places.append(("end", NSPoint(x: last + 6, y: 5))) }
            for (name, point) in places {
                let place = header.convert(point, to: nil)
                let seen = try XCTUnwrap(picture.colorAt(x: Int(place.x), y: Int(size.height - place.y))?.usingColorSpace(.sRGB))
                let difference = max(abs(seen.redComponent - wanted.redComponent), abs(seen.greenComponent - wanted.greenComponent),
                                     abs(seen.blueComponent - wanted.blueComponent))
                XCTAssertLessThan(difference, 0.03, "\(name) of the header, dark: \(dark), \(seen) instead of \(wanted)")
            }
        }
    }
}
