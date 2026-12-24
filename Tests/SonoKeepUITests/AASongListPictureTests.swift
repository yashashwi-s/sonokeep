import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

private final class PlainHeader: NSTableHeaderView {}
private final class ClippedHeader: NSTableHeaderView {
    override var clipsToBounds: Bool { get { true } set { } }
}
private final class DrawingHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) { super.draw(dirtyRect) }
}
private final class SilentCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {}
}
private final class PassingCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) { super.draw(withFrame: frame, in: view) }
}
private final class InteriorCell: NSTableHeaderCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        NSAttributedString(string: stringValue, attributes: [.foregroundColor: NSColor.red]).draw(in: frame)
    }
}
private final class FillingCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {
        NSColor.red.setFill()
        frame.fill()
    }
}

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

    func testRealWindow() async throws {
        for full in [true, false] {
            let robot = try await MacRobot(size: NSSize(width: 1_240, height: 800), tracks: MacRobot.songs(60)) { $0.destination = .allTracks }
            let window = robot.window
            if full {
                window.styleMask.insert(.fullSizeContentView)
                window.titlebarAppearsTransparent = true
                window.setContentSize(NSSize(width: 1_240, height: 800))
            }
            window.orderFrontRegardless()
            await robot.settle(1.5)
            if let picture = robot.picture() {
                say("real \(full) drawn: \(grid(picture))")
                if full { send(picture, "drawn") }
            }
            if let picture = onScreen(window) {
                say("real \(full) on screen \(picture.pixelsWide)x\(picture.pixelsHigh): \(grid(picture))")
                send(picture, "screen\(full)")
            } else { say("real \(full): no picture from the window server") }
            window.orderOut(nil)
            robot.close()
        }
    }

    func testSearch() async throws {
        let variants: [(String, ((NSTableView) -> Void)?)] = [
            ("as it is", nil),
            ("system header, system cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = NSTableHeaderCell(textCell: $0.title) } }),
            ("empty subclass, system cells", { t in t.headerView = PlainHeader(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = NSTableHeaderCell(textCell: $0.title) } }),
            ("drawing subclass, system cells", { t in t.headerView = DrawingHeader(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = NSTableHeaderCell(textCell: $0.title) } }),
            ("clipped subclass, system cells", { t in t.headerView = ClippedHeader(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = NSTableHeaderCell(textCell: $0.title) } }),
            ("our header, system cells", { t in t.tableColumns.forEach { $0.headerCell = NSTableHeaderCell(textCell: $0.title) } }),
            ("system header, our cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame) }),
            ("system header, passing cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = PassingCell(textCell: $0.title) } }),
            ("system header, silent cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = SilentCell(textCell: $0.title) } }),
            ("system header, interior cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = InteriorCell(textCell: $0.title) } }),
            ("system header, filling cells", { t in t.headerView = NSTableHeaderView(frame: t.headerView!.frame); t.tableColumns.forEach { $0.headerCell = FillingCell(textCell: $0.title) } }),
            ("no header", { t in t.headerView = nil }),
        ]
        for (number, (name, change)) in variants.enumerated() {
            for full in number < 2 ? [true, false] : [true] {
                let robot = try await MacRobot(size: NSSize(width: 1_240, height: 800), tracks: MacRobot.songs(60)) { $0.destination = .allTracks }
                let window = robot.window
                if full {
                    (window.contentView as? any PicturedHost)?.fillWindow()
                    window.styleMask.insert(.fullSizeContentView)
                    window.titlebarAppearsTransparent = true
                    window.titleVisibility = .hidden
                    window.setContentSize(NSSize(width: 1_240, height: 800))
                }
                await robot.settle(0.6)
                if let table = robot.table, let change {
                    change(table)
                    table.enclosingScrollView?.tile()
                }
                await robot.settle(0.8)
                guard let picture = robot.picture() else { say("\(number) no picture"); continue }
                if number == 0, full { send(picture, "asItIs") }
                say("\(number)\(full ? "F" : "N") \(name): \(grid(picture))")
                if number < 2, full {
                    if let scroll = robot.table?.enclosingScrollView { say("\(number) tree list \(outline(scroll))") }
                    if let side = robot.views(NSScrollView.self).first(where: { !($0.documentView is NSTableView) }) { say("\(number) tree side \(outline(side))") }
                    var up: [String] = [], view: NSView? = robot.table
                    while let v = view { up.append("\(String(describing: type(of: v)).prefix(30))\(v.isOpaque ? "+" : "")\(v.clipsToBounds ? "c" : "")"); view = v.superview }
                    say("\(number) up \(up.joined(separator: "<"))")
                }
                robot.close()
            }
        }
    }
}

@MainActor private protocol PicturedHost { func fillWindow() }
extension NSHostingView: PicturedHost {
    fileprivate func fillWindow() { sizingOptions = []; safeAreaRegions = [] }
}
