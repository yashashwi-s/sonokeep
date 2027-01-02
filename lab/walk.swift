// Opens the packaged Mac app and uses it the way a person does: real mouse clicks, real keys, the real menu bar.
// Only for a throwaway machine (GitHub): it takes over the mouse and presses everything it finds.
// usage: walk <SonoKeep.app> <steps file> <output folder> <music folder>
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count == 5 else { print("usage: walk <app> <steps> <out> <music>"); exit(2) }
let appURL = URL(fileURLWithPath: arguments[1]), stepsFile = arguments[2], out = URL(fileURLWithPath: arguments[3]), music = arguments[4]
let bundleID = Bundle(url: appURL)!.bundleIdentifier!
let started = Date()
var failures = 0, crashes = 0, pictures = 0
var slow: [(Double, String)] = []

func say(_ text: String) { print(String(format: "[WALK] %6.1f ", Date().timeIntervalSince(started)) + text) }
func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

// MARK: The app

var pid: pid_t = 0
var app: AXUIElement { AXUIElementCreateApplication(pid) }
func alive() -> Bool { pid != 0 && kill(pid, 0) == 0 }

func launch(_ language: String = "en") {
    let options = NSWorkspace.OpenConfiguration()
    options.activates = true
    options.createsNewApplicationInstance = true
    options.environment = ["SONOKEEP_DEMO_LIBRARY": "1"]
    let region = ["en": "en_US", "de": "de_DE", "es": "es_ES", "fr": "fr_FR", "ja": "ja_JP", "ko": "ko_KR", "zh-Hans": "zh_CN"][language] ?? "en_US"
    options.arguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", region]
    var opened: NSRunningApplication?, problem: Error?, done = false
    NSWorkspace.shared.openApplication(at: appURL, configuration: options) { running, error in opened = running; problem = error; done = true }
    let limit = Date().addingTimeInterval(60)
    while !done, Date() < limit { pause(0.1) }
    guard let opened else { say("FAIL the app did not open: \(problem.map { "\($0)" } ?? "no answer")"); exit(1) }
    pid = opened.processIdentifier
    AXUIElementSetMessagingTimeout(app, 20)
    let shown = Date().addingTimeInterval(60)
    while windows().isEmpty, Date() < shown { pause(0.2) }
    say("app open, process \(pid), \(windows().count) window(s)")
}

func quit() {
    guard alive() else { return }
    key("cmd+q"); let limit = Date().addingTimeInterval(15)
    while alive(), Date() < limit { pause(0.2) }
    if alive() { say("FAIL the app does not quit within 15 seconds"); failures += 1; kill(pid, SIGKILL); pause(1) }
}

/// Returns false (after opening the app again) when the last thing pressed closed the app.
@discardableResult func survived(_ what: String) -> Bool {
    if alive() { return true }
    crashes += 1; say("CRASH after: \(what)"); shot("crash \(crashes)"); pause(4); launch(); pause(3)
    return false
}

/// How long the app takes to answer a simple question. A busy main thread answers late: that is what feels like lag.
func answerTime(_ what: String) {
    let begin = Date(); var value: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
    let took = Date().timeIntervalSince(begin)
    if took > 0.25 { slow.append((took, what)); say(String(format: "SLOW %.2f s without an answer after: ", took) + what) }
}

// MARK: Looking at the screen

func attribute<T>(_ element: AXUIElement, _ name: String, as type: T.Type = T.self) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
    return value as? T
}
func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute, as: [AXUIElement].self) ?? [] }
func role(_ element: AXUIElement) -> String { attribute(element, kAXRoleAttribute) ?? "" }
func windows() -> [AXUIElement] { attribute(app, kAXWindowsAttribute, as: [AXUIElement].self) ?? [] }
func label(_ element: AXUIElement) -> String {
    for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute] {
        if let text: String = attribute(element, name), !text.isEmpty { return text }
    }
    return ""
}
func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute]
        .compactMap { attribute(element, $0, as: String.self) }.filter { !$0.isEmpty }
}
func frame(_ element: AXUIElement) -> CGRect? {
    var place: CFTypeRef?, extent: CFTypeRef?, point = CGPoint.zero, size = CGSize.zero
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &place) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &extent) == .success,
          AXValueGetValue(place as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

/// Everything in the open windows, front window first.
func everything(limit: Int = 9000) -> [AXUIElement] {
    var queue = windows(), index = 0
    if let front: AXUIElement = attribute(app, kAXFocusedWindowAttribute) { queue.insert(front, at: 0) }
    while index < queue.count, queue.count < limit { queue += children(queue[index]); index += 1 }
    return queue
}

func find(_ text: String, loose: Bool) -> AXUIElement? {
    let screen = NSScreen.main!.frame
    var second: AXUIElement?
    for element in everything() {
        let hit = labels(element).contains { loose ? $0.localizedCaseInsensitiveContains(text) : $0 == text }
        guard hit, let box = frame(element), box.width > 2, box.height > 2, box.midX > 0, box.midX < screen.width, box.midY > 0, box.midY < screen.height else { continue }
        if [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXTextFieldRole, "AXLink"].contains(role(element)) { return element }
        if second == nil, ![kAXWindowRole, kAXGroupRole, kAXScrollAreaRole].contains(role(element)) { second = element }
    }
    return second
}

var prefix = ""
func shot(_ name: String) {
    let name = prefix + " " + name
    pictures += 1
    let safe = String(name.map { "/:<>|*?\"\\\r\n".contains($0) ? "-" : $0 }.prefix(70)) // GitHub refuses files with these
    let file = out.appendingPathComponent(String(format: "%03d ", pictures) + safe + ".jpg").path
    let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = ["-x", "-t", "jpg", file]
    try? task.run(); task.waitUntilExit()
}

// MARK: Mouse and keys

let source = CGEventSource(stateID: .hidSystemState)
func click(_ point: CGPoint, button: CGMouseButton = .left, times: Int = 1) {
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap); pause(0.08)
    for turn in 1...times {
        for type in button == .left ? [CGEventType.leftMouseDown, .leftMouseUp] : [.rightMouseDown, .rightMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(turn)); event?.post(tap: .cghidEventTap); pause(0.03)
        }
    }
}
let codes: [String: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
    "l": 37, "j": 38, "k": 40, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126]
func key(_ combination: String) {
    var flags: CGEventFlags = [], code: CGKeyCode?
    for part in combination.split(separator: "+").map(String.init) {
        switch part {
        case "cmd": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt": flags.insert(.maskAlternate)
        case "ctrl": flags.insert(.maskControl)
        default: code = codes[part]
        }
    }
    guard let code else { say("FAIL unknown key \(combination)"); failures += 1; return }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down); event?.flags = flags; event?.post(tap: .cghidEventTap); pause(0.03)
    }
}
func type(_ text: String) {
    for character in text {
        if let code = character == " " ? 49 : codes[String(character)] { // the same events a keyboard sends
            for down in [true, false] { let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down); event?.flags = []; event?.post(tap: .cghidEventTap); pause(0.02) }
            continue
        }
        let letters = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down); event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: letters.count, unicodeString: letters); event?.post(tap: .cghidEventTap)
        }
        pause(0.03)
    }
}
func paste(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); key("cmd+v") }

/// The machine starts with a small screen; most people have a bigger one.
func biggerScreen() {
    let display = CGMainDisplayID(), modes = (CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode]) ?? []
    if let best = modes.filter({ $0.width <= 1920 && $0.height <= 1200 }).max(by: { $0.width * $0.height < $1.width * $1.height }) { CGDisplaySetDisplayMode(display, best, nil); pause(2) }
    say("screen \(CGDisplayPixelsWide(display))×\(CGDisplayPixelsHigh(display)), \(modes.count) sizes possible")
}
func toFront() {
    guard let running = NSRunningApplication(processIdentifier: pid), !running.isActive else { return }
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue); running.activate(); pause(0.4)
}

// MARK: Pressing everything

let leaveAlone = ["Quit", "Hide SonoKeep", "Hide Others", "Show All", "Log Out", "Restart", "Shut Down", "Minimize", "Services", "Enter Full Screen", "Exit Full Screen", "Start Dictation", "AutoFill", "Emoji", "Writing Tools"]
let harmful = ["delete", "remove", "reset", "trash", "erase", "start over", "restore", "buy", "forget", "uninstall", "clear"]

/// Closes whatever the last press opened. Escape has to be enough for a sheet or a popover; if it is not, that is a finding.
func tidy(_ keep: [AXUIElement], after what: String) {
    func sheet() -> AXUIElement? { windows().lazy.flatMap(children).first { role($0) == kAXSheetRole } }
    func extra() -> [AXUIElement] { windows().filter { window in !keep.contains { CFEqual($0, window) } } }
    for turn in 0..<4 {
        if sheet() == nil, extra().isEmpty { break }
        toFront(); key("escape"); pause(0.45)
        if turn == 1, let sheet = sheet() {
            say("STUCK a sheet stays open after Escape: \(what)"); shot("stuck \(what)")
            var inside = [sheet], step = 0; while step < inside.count, inside.count < 3000 { inside += children(inside[step]); step += 1 }
            if let close = inside.first(where: { role($0) == kAXButtonRole && ["Cancel", "Done", "Close", "OK", "Not Now", "Don’t Save"].contains(label($0)) }) { AXUIElementPerformAction(close, kAXPressAction as CFString); pause(0.5) }
        }
        for window in extra() { if let button: AXUIElement = attribute(window, kAXCloseButtonAttribute) { AXUIElementPerformAction(button, kAXPressAction as CFString); pause(0.3) } }
    }
    for other in NSWorkspace.shared.runningApplications where other.activationPolicy == .regular && other.processIdentifier != pid && !["com.apple.finder", "com.apple.Terminal"].contains(other.bundleIdentifier ?? "") { other.forceTerminate() }
}

func menuSweep() {
    guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute) else { say("FAIL no menu bar"); failures += 1; return }
    func entries(_ element: AXUIElement, _ path: [String]) -> [[String]] {
        children(element).flatMap { child -> [[String]] in
            let name: String = attribute(child, kAXTitleAttribute) ?? ""
            if role(child) == kAXMenuRole { return entries(child, path) }
            guard !name.isEmpty, !leaveAlone.contains(where: { name.hasPrefix($0) }), name != "Apple" else { return [] }
            return children(child).isEmpty ? [path + [name]] : entries(child, path + [name])
        }
    }
    let all = entries(bar, []), keep = windows(); say("menu bar: \(all.count) entries")
    var pressed = 0, grey = 0
    for path in all {
        guard let item = menuItem(path) else { continue } // some entries change their name after a press
        guard attribute(item, kAXEnabledAttribute, as: Bool.self) ?? false else { grey += 1; continue }
        let name = path.joined(separator: " > ")
        toFront(); AXUIElementPerformAction(item, kAXPressAction as CFString); pressed += 1
        pause(0.15); answerTime("menu \(name)"); pause(0.9); shot("menu \(name)")
        if survived("menu \(name)") { tidy(keep, after: name); survived("closing what \(name) opened") }
    }
    say("menu bar: \(pressed) pressed, \(grey) grey")
}
func menuItem(_ path: [String]) -> AXUIElement? {
    guard var element: AXUIElement = attribute(app, kAXMenuBarAttribute) else { return nil }
    for name in path {
        let below = children(element).flatMap { role($0) == kAXMenuRole ? children($0) : [$0] }
        guard let next = below.first(where: { attribute($0, kAXTitleAttribute, as: String.self) == name }) else { return nil }
        element = next
    }
    return element
}

/// Presses every control on the page that is open now, each one once. `home` brings the page back when a press leads somewhere else.
var known = Set<String>()
func sidebar() -> CGRect { everything(limit: 1500).first { role($0) == kAXScrollAreaRole && (frame($0)?.width ?? 999) < 320 }.flatMap(frame) ?? .zero }
func title() -> String { windows().first.flatMap { attribute($0, kAXTitleAttribute) } ?? "" }
func pressAll(_ page: String, seconds: Double, home: () -> Void = {}) {
    let limit = Date().addingTimeInterval(seconds), keep = windows(), side = page.hasPrefix("Settings") ? .zero : sidebar(), here = title(); var count = 0
    /// The title bar and the player at the bottom are the same on every page: once is enough.
    func place(_ element: AXUIElement, _ box: CGRect, _ area: CGRect) -> String {
        let name = label(element), shared = !page.hasPrefix("Settings") && (box.midY < area.minY + 54 || box.midY > area.maxY - 72)
        return "\(shared ? "every page" : page)|\(role(element))|\(name.isEmpty ? "\(Int(box.minX)),\(Int(box.minY))" : name)"
    }
    while Date() < limit {
        let area = windows().first.flatMap(frame) ?? .zero
        let next = everything(limit: 5000).first { element in
            guard [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole, "AXSwitch", "AXLink"].contains(role(element)),
                  attribute(element, kAXSubroleAttribute, as: String.self).map({ ![kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, "AXFullScreenButton"].contains($0) }) ?? true,
                  let box = frame(element), box.width > 4, box.height > 4, area.contains(CGPoint(x: box.midX, y: box.midY)), !side.contains(CGPoint(x: box.midX, y: box.midY)) else { return false }
            let name = label(element)
            return !harmful.contains { name.localizedCaseInsensitiveContains($0) } && !known.contains(place(element, box, area))
        }
        guard let next, let box = frame(next) else { say("\(page): everything pressed"); break }
        let name = label(next), what = "\(page): \(role(next).dropFirst(2)) “\(name)”"
        known.insert(place(next, box, area))
        if name.isEmpty { say("NAMELESS \(what) at \(Int(box.midX)),\(Int(box.midY))") }
        guard attribute(next, kAXEnabledAttribute, as: Bool.self) ?? true else { continue }
        toFront(); click(CGPoint(x: box.midX, y: box.midY)); count += 1
        pause(0.1); answerTime(what); pause(0.5); shot(what)
        guard survived(what) else { home(); break }
        key("escape"); pause(0.2); tidy(keep, after: what)
        guard survived("closing \(what)") else { home(); break }
        if title() != here { home(); pause(0.6) }
        if windows().isEmpty { say("no window left after \(what)"); break }
    }
    say("\(page): \(count) controls pressed")
}

/// Goes through the sidebar from top to bottom and presses everything on each page.
func crawl(secondsPerPage: Double) {
    func rows() -> [AXUIElement] {
        let side = sidebar()
        return everything(limit: 3000).filter { element in role(element) == kAXButtonRole && !label(element).isEmpty && (frame(element).map { side.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false) }
    }
    for section in rows() where labels(section).contains("Collapsed") { if let box = frame(section) { toFront(); click(CGPoint(x: box.midX, y: box.midY)); pause(0.6) } }
    var names: [String] = []; for name in rows().map(label) where !name.hasSuffix("section") && !names.contains(name) { names.append(name) }
    say("sidebar: \(names.count) pages: \(names.joined(separator: ", "))")
    for name in names {
        func open() { if let row = rows().first(where: { label($0) == name }), let box = frame(row) { toFront(); click(CGPoint(x: box.midX, y: box.midY)) } else { say("FAIL the sidebar has no \(name) now"); failures += 1 } }
        open(); pause(0.1); answerTime("page \(name)"); pause(1.2); shot("page \(name)")
        guard survived("page \(name)") else { continue }
        pressAll(name, seconds: secondsPerPage, home: open)
    }
}

// MARK: A picture of every page, menu and settings tab, in the language the app runs in

func sideRows() -> [AXUIElement] {
    let side = sidebar()
    return everything(limit: 3000).filter { element in role(element) == kAXButtonRole && !label(element).isEmpty && (frame(element).map { side.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false) }
}
func hit(_ element: AXUIElement) { if let box = frame(element) { toFront(); click(CGPoint(x: box.midX, y: box.midY)) } }
/// In English only; the app remembers which sections are open.
func expand() {
    for section in sideRows() where labels(section).contains("Collapsed") { hit(section); pause(0.6) }
    say("sidebar rows: \(sideRows().map(label).joined(separator: ", "))")
}
func tour() {
    var seen = Set<String>(), number = 0
    let keep = windows()
    for name in sideRows().map(label) where seen.insert(name).inserted {
        guard let row = sideRows().first(where: { label($0) == name }) else { continue }
        // A section's own row would close the section.
        if let value: String = attribute(row, kAXValueAttribute), !value.isEmpty, value != name { continue }
        hit(row); pause(1.6); number += 1; shot("page \(number) \(name)"); _ = survived("page \(name)")
        if windows().count > keep.count || windows().first.map({ !children($0).filter { role($0) == kAXSheetRole }.isEmpty }) == true { tidy(keep, after: name) }
    }
    if let bar: AXUIElement = attribute(app, kAXMenuBarAttribute) {
        for (index, item) in children(bar).enumerated() where index > 0 { hit(item); pause(0.7); shot("menu \(index) \(label(item))"); key("escape"); pause(0.3); key("escape"); pause(0.2) }
    }
    key("cmd+,"); pause(2.5)
    if let front: AXUIElement = attribute(app, kAXFocusedWindowAttribute) {
        var tabs: [String] = [], queue = [front], index = 0
        while index < queue.count, queue.count < 4000 { queue += children(queue[index]); index += 1 }
        let left = (frame(front)?.minX ?? 0) + 230
        for element in queue where [kAXButtonRole, kAXRadioButtonRole, kAXRowRole, kAXCellRole].contains(role(element)) {
            guard let box = frame(element), box.midX < left, box.height < 60, box.height > 12 else { continue }
            let text = label(element).isEmpty ? children(element).map(label).joined() : label(element); if !text.isEmpty, !tabs.contains(text) { tabs.append(text) }
            if text.isEmpty { continue }
            hit(element); pause(1.1); shot("settings \(text)")
            // the lower half of a long page
            if let area = frame(front) { CGWarpMouseCursorPosition(CGPoint(x: area.midX + 120, y: area.midY)); CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: -1400, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); pause(0.7); shot("settings \(text) below") }
        }
        say("settings: \(tabs.joined(separator: ", "))"); key("cmd+w"); pause(0.5)
    }
    _ = survived("the tour")
}

// MARK: The steps

func press(_ text: String, loose: Bool, button: CGMouseButton = .left, times: Int = 1) -> Bool {
    let limit = Date().addingTimeInterval(8)
    while Date() < limit {
        if let element = find(text, loose: loose), let box = frame(element) { toFront(); click(CGPoint(x: box.midX, y: box.midY), button: button, times: times); return true }
        pause(0.4)
    }
    return false
}

guard AXIsProcessTrusted() else { say("FAIL this machine does not allow controlling other apps"); exit(1) }
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
biggerScreen()
for line in try! String(contentsOfFile: stepsFile, encoding: .utf8).split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init), verb = parts[0], rest = parts.count > 1 ? parts[1] : ""
    var fine = true
    switch verb {
    case "launch": quit(); launch(rest.isEmpty ? "en" : rest); prefix = rest
    case "expand": expand()
    case "tour": tour()
    case "quit": quit()
    case "size":
        let numbers = rest.split(separator: " ").compactMap { Double($0) }; var place = CGPoint(x: 40, y: 40), extent = CGSize(width: numbers[0], height: numbers[1])
        if let window = windows().first {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &place)!)
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &extent)!)
        }
    case "click": fine = press(rest, loose: false)
    case "click~": fine = press(rest, loose: true)
    case "try~": _ = press(rest, loose: true)
    case "double~": fine = press(rest, loose: true, times: 2)
    case "right~": fine = press(rest, loose: true, button: .right)
    case "rightat": // a place on the screen: 1.0 does not name the cells of its song list
        let place = rest.split(separator: " ").compactMap { Double($0) }; toFront(); click(CGPoint(x: place[0], y: place[1]), button: .right)
    case "key": toFront(); key(rest)
    case "type": type(rest)
    case "folder": key("cmd+shift+g"); pause(1.5); type(rest == "music" ? music : rest); pause(1.5); shot("the path typed"); key("return"); pause(1.5); shot("the folder in the open panel"); key("return")
    case "menu":
        let path = rest.components(separatedBy: " > ")
        if let item = menuItem(path) { toFront(); AXUIElementPerformAction(item, kAXPressAction as CFString) } else { fine = false }
    case "choose": // an entry of the open context menu
        let limit = Date().addingTimeInterval(6); fine = false
        while !fine, Date() < limit {
            var queue = children(app).filter { role($0) != kAXMenuBarRole } + windows(), index = 0
            while index < queue.count, queue.count < 9000 {
                let element = queue[index]; index += 1
                if role(element) == kAXMenuItemRole, let name: String = attribute(element, kAXTitleAttribute), name.hasPrefix(rest), let box = frame(element), box.width > 2 {
                    say("menu entry “\(name)”, usable: \(attribute(element, kAXEnabledAttribute, as: Bool.self) ?? false)")
                    click(CGPoint(x: box.midX, y: box.midY)); fine = true; break
                }
                queue += children(element)
            }
            if !fine { pause(0.4) }
        }
    case "run":
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/sh"); task.arguments = ["-c", rest]
        try? task.run(); task.waitUntilExit(); fine = task.terminationStatus == 0
    case "has": // says whether these words are on the screen; never a failure
        say("on screen “\(rest)”: \(find(rest, loose: true) != nil)")
    case "wait":
        let two = rest.split(separator: " ", maxSplits: 1).map(String.init), limit = Date().addingTimeInterval(Double(two[0])!)
        fine = false; while !fine, Date() < limit { fine = find(two[1], loose: true) != nil; if !fine { pause(0.5) } }
    case "gone": let limit = Date().addingTimeInterval(4); while find(rest, loose: true) != nil, Date() < limit { pause(0.3) }; fine = find(rest, loose: true) == nil
    case "sleep": pause(Double(rest)!)
    case "shot": shot(rest)
    case "tidy": tidy(Array(windows().prefix(1)), after: "tidy")
    case "tree":
        let text = everything().map { "\(role($0)) \(labels($0).joined(separator: " | ")) \(frame($0).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "")" }
        try? text.joined(separator: "\n").write(to: out.appendingPathComponent("tree \(rest).txt"), atomically: true, encoding: .utf8)
    case "menus": menuSweep()
    case "press": let two = rest.split(separator: " ", maxSplits: 1).map(String.init); pressAll(two[1], seconds: Double(two[0])!)
    case "crawl": crawl(secondsPerPage: Double(rest)!)
    default: say("FAIL unknown step \(line)"); failures += 1
    }
    if !["sleep", "shot", "tree", "wait", "quit", "run", "has"].contains(verb), alive() { pause(0.15); answerTime(line) }
    if verb != "quit", pid != 0 { survived(line) }
    if fine { say("ok   \(line)") } else { failures += 1; say("FAIL \(line)"); shot("fail \(line)") }
}
say("\(pictures) pictures, \(failures) failed steps, \(crashes) crashes, \(slow.count) slow answers")
for (took, what) in slow.sorted(by: { $0.0 > $1.0 }).prefix(40) { print(String(format: "       %.2f s  ", took) + what) }
exit(crashes > 0 ? 3 : 0)
