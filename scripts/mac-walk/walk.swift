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

func launch() {
    let options = NSWorkspace.OpenConfiguration()
    options.activates = true
    options.createsNewApplicationInstance = true
    options.environment = ["SONOKEEP_STUDIO_PREVIEW_ALLOW": "1"]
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

func shot(_ name: String) {
    pictures += 1
    let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").prefix(70)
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
        let letters = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down); event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: letters.count, unicodeString: letters); event?.post(tap: .cghidEventTap)
        }
        pause(0.03)
    }
}
func toFront() {
    guard let running = NSRunningApplication(processIdentifier: pid), !running.isActive else { return }
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue); running.activate(); pause(0.4)
}

// MARK: Pressing everything

let leaveAlone = ["Quit", "Hide SonoKeep", "Hide Others", "Show All", "Log Out", "Restart", "Shut Down", "Minimize", "Services", "Enter Full Screen", "Exit Full Screen", "Start Dictation", "AutoFill", "Emoji", "Writing Tools"]
let harmful = ["delete", "remove", "reset", "trash", "erase", "start over", "restore", "buy", "forget", "uninstall", "clear"]

/// Closes whatever the last press opened, until only the main window is left.
func tidy() {
    for _ in 0..<4 {
        let open = windows(); let sheets = open.contains { children($0).contains { role($0) == kAXSheetRole } }
        if open.count <= 1, !sheets { break }
        key("escape"); pause(0.3)
        for window in windows().dropLast(windows().count > 1 ? 0 : 1) {
            let title: String = attribute(window, kAXTitleAttribute) ?? "", kind: String = attribute(window, kAXSubroleAttribute) ?? ""
            if windows().count > 1, title != mainTitle || kind == kAXDialogSubrole, let button: AXUIElement = attribute(window, kAXCloseButtonAttribute) {
                AXUIElementPerformAction(button, kAXPressAction as CFString); pause(0.3)
            }
        }
    }
    NSWorkspace.shared.runningApplications.filter { ["com.apple.Safari", "com.apple.finder.Open", "com.apple.TextEdit"].contains($0.bundleIdentifier ?? "") }.forEach { $0.forceTerminate() }
}
var mainTitle = ""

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
    let all = entries(bar, []); say("menu bar: \(all.count) entries")
    var pressed = 0, grey = 0
    for path in all {
        guard let item = menuItem(path) else { continue } // some entries change their name after a press
        guard attribute(item, kAXEnabledAttribute, as: Bool.self) ?? false else { grey += 1; continue }
        let name = path.joined(separator: " > ")
        toFront(); AXUIElementPerformAction(item, kAXPressAction as CFString); pressed += 1
        pause(0.15); answerTime("menu \(name)"); pause(0.9); shot("menu \(name)")
        if survived("menu \(name)") { tidy(); survived("closing what \(name) opened") }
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

/// Presses every control on the page that is open now, each one once.
var known = Set<String>()
func pressAll(_ page: String, seconds: Double) {
    let limit = Date().addingTimeInterval(seconds); var count = 0
    while Date() < limit {
        let area = windows().first.flatMap(frame) ?? .zero
        let next = everything(limit: 5000).first { element in
            let kind = role(element)
            guard [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole, "AXSwitch", "AXLink"].contains(kind),
                  attribute(element, kAXSubroleAttribute, as: String.self).map({ ![kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, "AXFullScreenButton"].contains($0) }) ?? true,
                  let box = frame(element), box.width > 4, box.height > 4, area.contains(CGPoint(x: box.midX, y: box.midY)) else { return false }
            let name = label(element), place = "\(page)|\(kind)|\(name.isEmpty ? "\(Int(box.minX)),\(Int(box.minY))" : name)"
            return !harmful.contains { name.localizedCaseInsensitiveContains($0) } && !known.contains(place)
        }
        guard let next, let box = frame(next) else { break }
        let name = label(next), what = "\(page): \(role(next).dropFirst(2)) “\(name)”"
        known.insert("\(page)|\(role(next))|\(name.isEmpty ? "\(Int(box.minX)),\(Int(box.minY))" : name)")
        if name.isEmpty { say("NAMELESS \(what) at \(Int(box.midX)),\(Int(box.midY))") }
        guard attribute(next, kAXEnabledAttribute, as: Bool.self) ?? true else { continue }
        toFront(); click(CGPoint(x: box.midX, y: box.midY)); count += 1
        pause(0.1); answerTime(what); pause(0.5); shot(what)
        guard survived(what) else { break }
        key("escape"); pause(0.2); tidy()
        guard survived("closing \(what)") else { break }
    }
    say("\(page): \(count) controls pressed")
}

/// Goes through the sidebar from top to bottom and presses everything on each page.
func crawl(secondsPerPage: Double) {
    func rows() -> [AXUIElement] {
        guard let list = everything(limit: 5000).first(where: { role($0) == kAXOutlineRole || (role($0) == kAXListRole) }) else { return [] }
        return children(list).filter { role($0) == kAXRowRole || role($0) == kAXGroupRole }
    }
    let total = rows().count; say("sidebar: \(total) rows")
    for index in 0..<total {
        let now = rows(); guard index < now.count else { break }
        AXUIElementPerformAction(now[index], "AXScrollToVisible" as CFString); pause(0.2)
        var inside = [now[index]], step = 0; while step < inside.count, inside.count < 60 { inside += children(inside[step]); step += 1 }
        let name = inside.map(label).first { !$0.isEmpty } ?? "row \(index)"
        guard let box = frame(now[index]), box.height > 4 else { continue }
        toFront(); click(CGPoint(x: box.midX, y: box.midY)); pause(0.1); answerTime("page \(name)"); pause(1.2); shot("page \(name)")
        guard survived("page \(name)") else { continue }
        pressAll(name, seconds: secondsPerPage)
    }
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
for line in try! String(contentsOfFile: stepsFile, encoding: .utf8).split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init), verb = parts[0], rest = parts.count > 1 ? parts[1] : ""
    var fine = true
    switch verb {
    case "launch": quit(); launch()
    case "quit": quit()
    case "main": mainTitle = windows().first.flatMap { attribute($0, kAXTitleAttribute) } ?? ""; say("main window: \(mainTitle)")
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
    case "key": toFront(); key(rest)
    case "type": type(rest)
    case "folder": key("cmd+shift+g"); pause(1.2); type(rest == "music" ? music : rest); pause(0.8); key("return"); pause(1.5); key("return")
    case "menu":
        let path = rest.components(separatedBy: " > ")
        if let item = menuItem(path) { toFront(); AXUIElementPerformAction(item, kAXPressAction as CFString) } else { fine = false }
    case "wait":
        let two = rest.split(separator: " ", maxSplits: 1).map(String.init), limit = Date().addingTimeInterval(Double(two[0])!)
        fine = false; while !fine, Date() < limit { fine = find(two[1], loose: true) != nil; if !fine { pause(0.5) } }
    case "sleep": pause(Double(rest)!)
    case "shot": shot(rest)
    case "tidy": tidy()
    case "tree":
        let text = everything().map { "\(role($0)) \(labels($0).joined(separator: " | ")) \(frame($0).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "")" }
        try? text.joined(separator: "\n").write(to: out.appendingPathComponent("tree \(rest).txt"), atomically: true, encoding: .utf8)
    case "menus": menuSweep()
    case "press": let two = rest.split(separator: " ", maxSplits: 1).map(String.init); pressAll(two[1], seconds: Double(two[0])!)
    case "crawl": crawl(secondsPerPage: Double(rest)!)
    default: say("FAIL unknown step \(line)"); failures += 1
    }
    if !["sleep", "shot", "tree", "wait", "quit"].contains(verb), alive() { pause(0.15); answerTime(line) }
    if verb != "quit" { survived(line) }
    if fine { say("ok   \(line)") } else { failures += 1; say("FAIL \(line)"); shot("fail \(line)") }
}
say("\(pictures) pictures, \(failures) failed steps, \(crashes) crashes, \(slow.count) slow answers")
for (took, what) in slow.sorted(by: { $0.0 > $1.0 }).prefix(40) { print(String(format: "       %.2f s  ", took) + what) }
exit(crashes > 0 ? 3 : 0)
