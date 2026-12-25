// Uses the packaged Mac app the way a person does (real pointer, real keys) and records its window. It takes over the mouse.
// usage: person <SonoKeep.app> <steps file> <output folder> <work folder>     make.sh starts it.
// The app never sees the library of the person whose Mac this is: it is always opened with --data-dir inside the work folder,
// with a home folder of its own, and this program stops at once when no library appears there.
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
if arguments.count == 2, arguments[1] == "--screen" { Screen.keep() }   // holds the sharp screen for all clips, until it is stopped
guard arguments.count == 5 else { print("usage: person <app> <steps> <out> <work>"); exit(2) }
let appURL = URL(fileURLWithPath: arguments[1]), stepsFile = arguments[2], out = URL(fileURLWithPath: arguments[3]), work = URL(fileURLWithPath: arguments[4])
let language = ProcessInfo.processInfo.environment["STORE_LANGUAGE"] ?? "en"
let bundleID = Bundle(url: appURL)!.bundleIdentifier!
let started = Date()
var failures = 0, crashes = 0, pictures = 0
var slow: [(Double, String)] = []

func say(_ text: String) { print(String(format: "[CLIP] %6.1f ", Date().timeIntervalSince(started)) + text) }
func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

// MARK: The app

var pid: pid_t = 0
var app: AXUIElement { AXUIElementCreateApplication(pid) }
func alive() -> Bool { pid != 0 && kill(pid, 0) == 0 }

var library = "library", scanned: String?   // the words after "launch"; the app is opened with them, again after a crash
func launch() {
    let options = NSWorkspace.OpenConfiguration()
    options.activates = true
    options.createsNewApplicationInstance = true
    let data = work.appendingPathComponent("data-" + library), home = work.appendingPathComponent("home")
    for folder in [data, home.appendingPathComponent("Library/Application Support"), home.appendingPathComponent("Library/Preferences")] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    options.arguments = ["--data-dir", data.path, "-AppleLanguages", "(\(language))"]
        + (scanned.map { ["--scan-folder", work.appendingPathComponent($0).path] } ?? [])
    options.environment = ["CFFIXED_USER_HOME": home.path, "SONOKEEP_SUPPRESS_ONBOARDING": "1"]
    var opened: NSRunningApplication?, problem: Error?, done = false
    NSWorkspace.shared.openApplication(at: appURL, configuration: options) { running, error in opened = running; problem = error; done = true }
    let limit = Date().addingTimeInterval(60)
    while !done, Date() < limit { pause(0.1) }
    guard let opened else { say("FAIL the app did not open: \(problem.map { "\($0)" } ?? "no answer")"); exit(1) }
    pid = opened.processIdentifier
    AXUIElementSetMessagingTimeout(app, 20)
    let shown = Date().addingTimeInterval(60)
    while windows().isEmpty, Date() < shown { pause(0.2) }
    let database = data.appendingPathComponent("library.sqlite").path
    while !FileManager.default.fileExists(atPath: database), Date() < shown { pause(0.2) }
    guard FileManager.default.fileExists(atPath: database) else {
        say("FAIL no library in \(data.path): the app may be using another one, so it is stopped"); kill(pid, SIGKILL); exit(5)
    }
    say("app open, process \(pid), \(windows().count) window(s), library \(database)")
}

func quit() {
    guard alive() else { return }
    NSRunningApplication(processIdentifier: pid)?.terminate(); let limit = Date().addingTimeInterval(15)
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
/// One question for all names instead of six: each question to the app costs some milliseconds.
func labels(_ element: AXUIElement) -> [String] {
    let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute]
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success else { return [] }
    return ((values as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
}
func frame(_ element: AXUIElement) -> CGRect? {
    var place: CFTypeRef?, extent: CFTypeRef?, point = CGPoint.zero, size = CGSize.zero
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &place) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &extent) == .success,
          AXValueGetValue(place as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size),
          [point.x, point.y, size.width, size.height].allSatisfy({ abs($0) < 100_000 }) else { return nil } // some report an endless size
    return CGRect(origin: point, size: size)
}

/// The part of an element that can be seen: of a long list only the rows on the screen. The hidden ones are thousands.
func seen(_ element: AXUIElement) -> [AXUIElement] {
    if [kAXTableRole, kAXOutlineRole, kAXListRole].contains(role(element)), let rows = attribute(element, kAXVisibleRowsAttribute, as: [AXUIElement].self), !rows.isEmpty {
        return (attribute(element, kAXHeaderAttribute, as: AXUIElement.self).map { [$0] } ?? []) + rows
    }
    return children(element)
}
/// Visits what can be seen in the open windows, front window and its sheet first, until `visit` says true.
func walk(limit: Int = 4000, _ visit: (AXUIElement) -> Bool) {
    var queue = windows(), index = 0
    if let front: AXUIElement = attribute(app, kAXFocusedWindowAttribute) { queue.removeAll { CFEqual($0, front) }; queue.insert(front, at: 0) }
    while index < queue.count, index < limit {
        let element = queue[index]; index += 1
        if visit(element) { return }
        queue += seen(element)
    }
}
func everything(limit: Int = 4000) -> [AXUIElement] { var all: [AXUIElement] = []; walk(limit: limit) { all.append($0); return false }; return all }

func find(_ text: String, loose: Bool) -> AXUIElement? {
    let screen = NSScreen.main!.frame
    var first: AXUIElement?, second: AXUIElement?
    walk { element in
        let hit = labels(element).contains { loose ? $0.localizedCaseInsensitiveContains(text) : $0 == text }
        guard hit, let box = frame(element), box.width > 2, box.height > 2, box.midX > 0, box.midX < screen.width, box.midY > 0, box.midY < screen.height else { return false }
        if [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXTextFieldRole, "AXLink"].contains(role(element)) { first = element; return true }
        if second == nil, ![kAXWindowRole, kAXGroupRole, kAXScrollAreaRole].contains(role(element)) { second = element }
        return false
    }
    return first ?? second
}

func shot(_ name: String) {
    pictures += 1
    let safe = String(name.map { "/:<>|*?\"\\\r\n".contains($0) ? "-" : $0 }.prefix(70)) // GitHub refuses files with these
    let file = out.appendingPathComponent(String(format: "%03d ", pictures) + safe + ".jpg").path
    let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = ["-x", "-t", "jpg", file]
    try? task.run(); task.waitUntilExit()
}

// MARK: Keys

let source = CGEventSource(stateID: .hidSystemState)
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
    note("key", combination)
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

func toFront() {
    guard let running = NSRunningApplication(processIdentifier: pid), !running.isActive else { return }
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue); running.activate(); pause(0.4)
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

// MARK: Around the app

/// prefs LIBRARY {json}: writes settings into a library of the work folder while the app is closed.
func settings(_ rest: String) -> Bool {
    let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
    guard words.count == 2, !alive(), let new = try? JSONSerialization.jsonObject(with: Data(words[1].utf8)) as? [String: Any] else { return false }
    let file = work.appendingPathComponent("data-" + words[0]).appendingPathComponent("library.sqlite").path
    func ask(_ sql: String) -> String? {
        let task = Process(), pipe = Pipe(); task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        task.arguments = ["-cmd", ".timeout 5000", file, sql]; task.standardOutput = pipe
        guard (try? task.run()) != nil else { return nil }
        let answer = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        return task.terminationStatus == 0 ? String(data: answer, encoding: .utf8) : nil
    }
    guard let old = ask("SELECT value_json FROM app_preferences WHERE key='app_preferences';") else { return false }
    var all = (try? JSONSerialization.jsonObject(with: Data(old.utf8))) as? [String: Any] ?? [:]
    all.merge(new) { _, b in b }
    guard let data = try? JSONSerialization.data(withJSONObject: all), let text = String(data: data, encoding: .utf8) else { return false }
    return ask("INSERT OR REPLACE INTO app_preferences (key, value_json, updated_at) VALUES ('app_preferences', '"
        + text.replacingOccurrences(of: "'", with: "''") + "', strftime('%s','now'));") != nil
}

/// scheme dark, scheme light: the appearance of the whole Mac, as in System Settings. The app follows it at once.
let darkBefore = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
func scheme(_ name: String) -> Bool {
    typealias Setter = @convention(c) (Bool) -> Void
    guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY), let symbol = dlsym(lib, "SLSSetAppearanceThemeLegacy") else { return false }
    unsafeBitCast(symbol, to: Setter.self)(name == "dark"); return true
}

/// arrive SECONDS: puts the waiting albums into the watched folder, one after the other, while the steps go on.
func arrive(_ every: Double) -> Bool {
    let from = work.appendingPathComponent("waiting"), to = work.appendingPathComponent("arriving")
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: from.path).filter({ !$0.hasPrefix(".") }).sorted(), !names.isEmpty else { return false }
    Thread.detachNewThread {
        for name in names { try? FileManager.default.moveItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name)); Thread.sleep(forTimeInterval: every) }
    }
    return true
}

// MARK: A hand on the mouse

var pointer = CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)
func post(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, state: Int64 = 0) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    event?.flags = [] // otherwise the click still carries the keys of the last shortcut
    if state > 0 { event?.setIntegerValueField(.mouseEventClickState, value: state) }
    event?.post(tap: .cghidEventTap)
}
/// Slow at both ends, on a slightly bent way, as long as a hand needs for this distance.
func glide(to end: CGPoint, seconds: Double? = nil, dragging: Bool = false, straight: Bool = false) {
    let begin = pointer, dx = end.x - begin.x, dy = end.y - begin.y, distance = hypot(dx, dy)
    guard distance > 1 else { return }
    let time = seconds ?? min(1.5, 0.38 + 0.17 * log2(1 + distance / 24)), bend = straight ? 0 : min(34, distance * 0.07), start = Date()
    while true {
        let t = min(1, Date().timeIntervalSince(start) / time), s = t * t * t * (10 - 15 * t + 6 * t * t), side = sin(.pi * s) * bend
        pointer = CGPoint(x: begin.x + dx * s - dy / distance * side, y: begin.y + dy * s + dx / distance * side)
        post(dragging ? .leftMouseDragged : .mouseMoved, pointer)
        if t >= 1 { break }
        usleep(8000)
    }
}
func click(_ point: CGPoint, button: CGMouseButton = .left, times: Int = 1) {
    glide(to: point); pause(0.22); note("click", "\(Int(point.x)),\(Int(point.y))")
    for turn in 1...times {
        post(button == .left ? .leftMouseDown : .rightMouseDown, point, button, state: Int64(turn)); pause(0.07)
        post(button == .left ? .leftMouseUp : .rightMouseUp, point, button, state: Int64(turn)); pause(0.09)
    }
}
/// Like two fingers on a trackpad: gets going, runs, comes to rest. `amount` in points, down is positive.
func scroll(_ amount: Double, seconds: Double) {
    let start = Date(); var sent = 0.0
    while true {
        let t = min(1, Date().timeIntervalSince(start) / seconds), s = t * t * t * (10 - 15 * t + 6 * t * t)
        let step = (amount * s - sent).rounded(.towardZero); sent += step
        if step != 0 {
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: Int32(-step), wheel2: 0, wheel3: 0)
            event?.flags = []; event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1); event?.post(tap: .cghidEventTap)
        }
        if t >= 1 { break }
        usleep(8000)
    }
}

// MARK: The steps

func place(_ rest: String) -> CGPoint? {
    let n = rest.split(separator: " ").compactMap { Double($0) }; guard n.count >= 2 else { return nil }
    return CGPoint(x: n[0], y: n[1])
}
func press(_ text: String, loose: Bool, button: CGMouseButton = .left, times: Int = 1, only: Bool = false) -> Bool {
    let limit = Date().addingTimeInterval(8)
    while Date() < limit {
        if let element = find(text, loose: loose), let box = frame(element) {
            toFront(); let middle = CGPoint(x: box.midX, y: box.midY)
            if only { glide(to: middle) } else { click(middle, button: button, times: times) }
            return true
        }
        pause(0.4)
    }
    return false
}

guard AXIsProcessTrusted() else { say("FAIL this machine does not allow controlling other apps"); exit(1) }
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
Screen.prepare()
DispatchQueue.global().asyncAfter(deadline: .now() + 900) { say("FAIL fifteen minutes are over"); kill(pid, SIGKILL); exit(4) } // no clip takes that long
for line in try! String(contentsOfFile: stepsFile, encoding: .utf8).split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init), verb = parts[0], rest = parts.count > 1 ? parts[1] : ""
    var fine = true
    switch verb {
    case "launch": // launch LIBRARY [FOLDER]: a library of the work folder, and a folder of it whose songs are added and watched
        let words = rest.split(separator: " ").map(String.init)
        quit(); library = words.first ?? "library"; scanned = words.count > 1 ? words[1] : nil; launch()
    case "prefs": fine = settings(rest)
    case "scheme": note("mark", rest); fine = scheme(rest)
    case "arrive": note("mark", "arrive"); fine = arrive(Double(rest) ?? 0.5)
    case "quit": quit()
    case "window": // x y width height, in points
        let n = rest.split(separator: " ").compactMap { Double($0) }; var at = CGPoint(x: n[0], y: n[1]), extent = CGSize(width: n[2], height: n[3])
        if let window = windows().first {
            for _ in 0..<2 {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &at)!)
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &extent)!); pause(0.3)
            }
            say("window is now \(frame(window).map { "\($0)" } ?? "?")")
        }
    case "record": // name x y width height, in points; without a place the whole screen
        let words = rest.split(separator: " ").map(String.init), n = words.dropFirst().compactMap { Double($0) }
        fine = Screen.record(words[0], n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil)
    case "cut": Screen.stop()
    case "mark": note("mark", rest)
    case "click": fine = press(rest, loose: false)
    case "click~": fine = press(rest, loose: true)
    case "try~": _ = press(rest, loose: true)
    case "hover~": fine = press(rest, loose: true, only: true)
    case "double~": fine = press(rest, loose: true, times: 2)
    case "play": // the row of the list with exactly this title. The search field and the column browser can hold the same words, so the lowest one counts
        if let row = everything().filter({ role($0) == kAXStaticTextRole && labels($0).contains(rest) }).compactMap({ frame($0) }).max(by: { $0.midY < $1.midY }) {
            toFront(); click(CGPoint(x: row.minX + min(60, row.width / 2), y: row.midY), times: 2)
        } else { fine = false }
    case "open~": // the small triangle at the left of a line
        if let line = find(rest, loose: true), let box = frame(line) { toFront(); click(CGPoint(x: box.width > 300 ? box.minX + 8 : box.minX - 12, y: box.midY)) } else { fine = false }
    case "right~": fine = press(rest, loose: true, button: .right)
    case "point": if let p = place(rest) { glide(to: p) }
    case "press": if let p = place(rest) { toFront(); click(p) }
    case "drag": // x y x y seconds
        let n = rest.split(separator: " ").compactMap { Double($0) }
        glide(to: CGPoint(x: n[0], y: n[1])); pause(0.25); post(.leftMouseDown, pointer, state: 1); pause(0.15)
        glide(to: CGPoint(x: n[2], y: n[3]), seconds: n[4], dragging: true, straight: true); pause(0.2); post(.leftMouseUp, pointer, state: 1)
    case "inside": // seconds x y x y name: drags inside the control with this name, places as parts of its size (0 to 1). 0 seconds: a double click at the first place
        let w = rest.split(separator: " ", maxSplits: 5).map(String.init), n = w.prefix(5).compactMap { Double($0) }
        var control: AXUIElement?, patience = 12      // while a song plays its name changes all the time, so one look can miss it
        while n.count == 5, w.count == 6, control == nil, patience > 0 { control = find(w[5], loose: true); patience -= 1; if control == nil { pause(0.25) } }
        if let element = control, let box = frame(element) {
            let a = CGPoint(x: box.minX + box.width * n[1], y: box.minY + box.height * n[2]), b = CGPoint(x: box.minX + box.width * n[3], y: box.minY + box.height * n[4])
            toFront()
            if n[0] == 0 { click(a, times: 2) } else {
                glide(to: a); pause(0.3); post(.leftMouseDown, a, state: 1); pause(0.15)
                glide(to: b, seconds: n[0], dragging: true, straight: true); pause(0.25); post(.leftMouseUp, pointer, state: 1)
            }
        } else { fine = false }
    case "scroll": let n = rest.split(separator: " ").compactMap { Double($0) }; scroll(n[0], seconds: n.count > 1 ? n[1] : 1.5)
    case "key": toFront(); key(rest)
    case "type": note("type", rest); for letter in rest { type(String(letter)); pause(0.09 + Double(letter.asciiValue ?? 0).truncatingRemainder(dividingBy: 7) * 0.012) }
    case "menu":
        let path = rest.components(separatedBy: " > ")
        if let item = menuItem(path) { toFront(); note("menu", rest); AXUIElementPerformAction(item, kAXPressAction as CFString) } else { fine = false }
    case "wait":
        let two = rest.split(separator: " ", maxSplits: 1).map(String.init), limit = Date().addingTimeInterval(Double(two[0])!)
        fine = false; while !fine, Date() < limit { fine = find(two[1], loose: true) != nil; if !fine { pause(0.3) } }
    case "sleep": pause(Double(rest)!)
    case "shot": shot(rest)
    case "tree":
        let begin = Date(); defer { say(String(format: "looked at everything in %.1f s", Date().timeIntervalSince(begin))) }
        let text = everything().map { "\(role($0)) \(labels($0).joined(separator: " | ")) \(frame($0).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "")" }
        try? text.joined(separator: "\n").write(to: out.appendingPathComponent("tree \(rest).txt"), atomically: true, encoding: .utf8)
    default: say("FAIL unknown step \(line)"); failures += 1
    }
    if verb != "quit", verb != "prefs", pid != 0 { survived(line) }
    if fine { say("ok   \(line)") } else { failures += 1; say("FAIL \(line)"); shot("fail \(line)") }
}
Screen.stop()
quit()
_ = scheme(darkBefore ? "dark" : "light")
say("\(pictures) pictures, \(failures) failed steps, \(crashes) crashes")
exit(failures + crashes > 0 ? 3 : 0)
