import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Temporary search for the cause.
@MainActor
final class AASongListPictureTests: XCTestCase {
    private func say(_ text: String) { print("zprobe: error: \(text)") }

    /// Ten steps from 0 (all there) to 9 (all see-through) for every field of a 16 by 10 grid.
    private func grid(_ bitmap: NSBitmapImageRep) -> String {
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        return (0..<10).map { row in
            (0..<16).map { col in
                var clear = 0, all = 0
                for y in stride(from: row * h / 10, to: (row + 1) * h / 10, by: 5) {
                    for x in stride(from: col * w / 16, to: (col + 1) * w / 16, by: 5) {
                        all += 1
                        if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) < 0.5 { clear += 1 }
                    }
                }
                return String(clear * 9 / max(1, all))
            }.joined()
        }.joined(separator: "|")
    }

    private func outline(_ view: NSView, _ depth: Int = 0) -> String {
        let name = String(describing: type(of: view)).prefix(38)
        let frame = view.frame
        let me = "\(name)[\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))\(view.isHidden ? " hid" : "")\(view.clipsToBounds ? " clip" : "")\(view.layer == nil ? " nolayer" : "")\(view.canDrawSubviewsIntoLayer ? " into" : "")]"
        guard depth < 3 else { return me }
        return me + (view.subviews.isEmpty ? "" : "{" + view.subviews.prefix(6).map { outline($0, depth + 1) }.joined(separator: ";") + "}")
    }

    private func send(_ bitmap: NSBitmapImageRep, _ name: String, quality: Double = 0.35) {
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { return }
        say("PIC \(name) \(data.base64EncodedString())")
    }

    /// What the window server shows of the window.
    private func onScreen(_ window: NSWindow) -> NSBitmapImageRep? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let grab = unsafeBitCast(symbol, to: Grab.self)
        return grab(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0).map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    /// The window the store pictures are drawn from.
    private final class ShotWindow: NSWindow {
        nonisolated(unsafe) static var scale: CGFloat = 1
        override var backingScaleFactor: CGFloat { Self.scale }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc(hasKeyAppearance) func shotKey() -> Bool { true }
        @objc(hasMainAppearance) func shotMain() -> Bool { true }
        @objc(_hasActiveAppearance) func shotActive() -> Bool { true }
        @objc(_hasActiveControls) func shotControls() -> Bool { true }
    }

    private func songList(in view: NSView) -> NSScrollView? {
        if let table = view as? SonoKeepNSTableView { return table.enclosingScrollView }
        return view.subviews.lazy.compactMap { self.songList(in: $0) }.first
    }

    func testStorePictures() async throws {
        _ = NSApplication.shared
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true
        try await state.database.upsertTracks(MacRobot.songs(60))
        await state.reloadTracksFromDatabase()
        state.currentTrack = state.allTracks.first
        for kind in [0, 1, 2, 3, 10] {
            for (scale, dark) in [(1, false), (1, true)] {
                SongTableHeaderLook.kindForSearch = kind
                ShotWindow.scale = CGFloat(scale)
                state.destination = .allTracks
                state.editDetails { $0.patch.appearance = StudioAppearancePreferences(skin: dark ? .graphite : .paper, scheme: dark ? .dark : .light) }
                let size = NSSize(width: 1_240, height: 800)
                let palette = SKTokens.palette(appearance: state.studioAppearance, dark: dark, seed: nil, increaseContrast: false)
                let host = NSHostingView(rootView: AnyView(MainWindowView()
                    .environmentObject(state)
                    .environment(\.skPalette, palette)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.controlActiveState, .key)
                    .tint(palette.accentText)
                    .frame(width: size.width, height: size.height)))
                host.sizingOptions = []
                host.safeAreaRegions = []
                host.frame = NSRect(origin: .zero, size: size)
                let window = ShotWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                window.layoutIfNeeded()
                window.setContentSize(size)
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(100))
                    window.layoutIfNeeded()
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                }
                let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                bitmap.size = host.bounds.size
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let name = "store kind\(kind)\(dark ? "dark" : "")"
                say("\(name): \(grid(bitmap))")
                // Smaller, on red where the picture is see-through.
                let small = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 930, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
                                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
                NSColor.red.setFill()
                NSRect(x: 0, y: 0, width: 930, height: 600).fill()
                bitmap.draw(in: NSRect(x: 0, y: 0, width: 930, height: 600), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                if (kind == 0) || (kind == 2 && dark) { send(small, name.replacingOccurrences(of: " ", with: "-"), quality: 0.3) }
                if let scroll = songList(in: host), let table = scroll.documentView as? NSTableView, let header = table.headerView {
                    func colour(_ point: NSPoint, _ view: NSView, _ picture: NSBitmapImageRep, _ height: CGFloat) -> String {
                        let place = view.convert(point, to: nil), factor = CGFloat(picture.pixelsHigh) / height
                        guard let c = picture.colorAt(x: Int(place.x * factor), y: Int((height - place.y) * factor))?.usingColorSpace(.sRGB) else { return "none" }
                        return String(format: "%02X%02X%02X/%.1f", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255), c.alphaComponent)
                    }
                    let title = header.headerRect(ofColumn: 1), last = header.headerRect(ofColumn: table.numberOfColumns - 1).maxX
                    let places = [("title", NSPoint(x: title.maxX - 30, y: 5), header as NSView), ("end", NSPoint(x: last + 6, y: 5), header),
                                  ("corner", NSPoint(x: header.bounds.maxX + 4, y: 5), header), ("row", NSPoint(x: title.maxX - 30, y: 4), table)]
                    let wanted = SKTokens.palette(appearance: state.studioAppearance, dark: dark, seed: nil, increaseContrast: false).surfaceNSColor.usingColorSpace(.sRGB)
                    say("\(name) hard pocket \(scroll.subviews.map { outline($0, 1) }.joined().contains("NSHardPocketView[0,0,0,0")) vibrant \(header.allowsVibrancy) \(header.effectiveAppearance.name.rawValue) wanted \(wanted.map { "\($0)" } ?? "")")
                    say("\(name) drawn " + places.map { "\($0.0) \(colour($0.1, $0.2, bitmap, size.height))" }.joined(separator: ", "))
                    window.orderFrontRegardless()
                    try await Task.sleep(for: .milliseconds(500))
                    if let seen = onScreen(window) {
                        say("\(name) screen " + places.map { "\($0.0) \(colour($0.1, $0.2, seen, size.height))" }.joined(separator: ", "))
                    }
                }
                window.contentView = nil
                window.close()
            }
        }
        SongTableHeaderLook.kindForSearch = 0
    }
}

@MainActor private protocol PicturedHost { func fillWindow() }
extension NSHostingView: PicturedHost {
    fileprivate func fillWindow() { sizingOptions = []; safeAreaRegions = [] }
}
