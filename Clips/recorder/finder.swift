// More things a hand does: a Finder window beside the app, and fields, columns and files of the app that have no label of their own.
import AppKit
import ApplicationServices

/// The verbs of this file. main.swift hands them over.
func more(_ verb: String, _ rest: String) -> Bool {
    switch verb {
    case "finder": return finder(rest)
    case "field": return field(rest)
    case "column": return column(rest)
    case "pick": key("cmd+shift+g"); pause(1.5); key("cmd+a"); paste(music + rest); pause(1); key("return"); pause(1.5); key("return"); return true
    default: return false
    }
}

/// finder FOLDER x y width height: shows a folder of the music as a plain list. Leaves the app in front.
/// The two windows must not touch, or a click into the app hides the Finder.
private func finder(_ rest: String) -> Bool {
    let words = rest.components(separatedBy: " "), n = words.suffix(4).compactMap { Double($0) }
    guard n.count == 4, words.count > 4 else { return false }
    let folder = URL(fileURLWithPath: music).appendingPathComponent(words.dropLast(4).joined(separator: " "), isDirectory: true)
    guard FileManager.default.fileExists(atPath: folder.path), NSWorkspace.shared.open(folder) else { return false }
    pause(2.5)
    guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return false }
    let own = pid; defer { pid = own; toFront() }
    pid = other.processIdentifier; other.activate(); pause(0.6)   // from here on menus and windows are the Finder's
    for path in [["View", "as List"], ["View", "Hide Toolbar"], ["View", "Hide Sidebar"], ["View", "Hide Status Bar"], ["View", "Hide Path Bar"]] {
        if let item = menuItem(path) { AXUIElementPerformAction(item, kAXPressAction as CFString); pause(0.5) }
    }
    guard let window = windows().first(where: { label($0) == folder.lastPathComponent }) ?? windows().first else { return false }
    var at = CGPoint(x: n[0], y: n[1]), size = CGSize(width: n[2], height: n[3])
    for _ in 0..<2 {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &at)!)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!); pause(0.3)
    }
    let shown = frame(window) ?? .zero
    say("Finder window is now \(shown), asked for \(CGRect(origin: at, size: size))")
    return abs(shown.width - size.width) < 2 && abs(shown.height - size.height) < 2
}

/// field NAME: clicks into the text field below a small heading in the right half of the window. The Inspector's fields have no label.
private func field(_ name: String) -> Bool {
    guard let window = windows().first.flatMap({ frame($0) }) else { return false }
    let found = everything().first { element in
        guard role(element) == kAXStaticTextRole, labels(element).contains(name), let box = frame(element) else { return false }
        return box.minX > window.midX && box.height > 2
    }
    guard let heading = found, let box = frame(heading) else { return false }
    toFront(); click(CGPoint(x: box.minX + 70, y: box.maxY + 13)); return true
}

/// column NAME: shows or hides a column of the list, in the menu that opens on the heading.
private func column(_ name: String) -> Bool {
    guard press("Title", loose: false, button: .right) else { return false }
    pause(0.8); type(name); pause(0.6); key("return"); pause(0.6); return true
}
