import XCTest

/// Follows the steps in WALK_STEPS and saves a picture of each screen in WALK_OUT.
/// A step that finds nothing is written down and the walk goes on, so one run shows every problem.
///
/// Steps, one per line ("#" starts a comment):
///   launch [arguments] | quit | home | open <web address>
///   tap <text> | tap~ <part of text> | hold <text> | wait <seconds> <text> | gone <seconds> <text>
///   type <text> | key return | swipe up|down|left|right | find <text> (scrolls down to it)
///   tab <name> (scrolls up until the tab bar is back) | look dark|light
///   side <name> (scrolls the iPad sidebar until the row is there and taps it)
///   sample <name> (saves what the app is busy with for 3 seconds)
///   back | rotate left|portrait | point <x> <y> (0 to 1) | drag <x1> <y1> <x2> <y2>
///   sleep <seconds> | shot <name> | tree <name> | allow | upload <folder>
///   audit <name> (Apple's accessibility check of the screen, written to audit.txt with a picture)
final class Walk: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "audio.sonokeep.mac")
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WALK_OUT"] ?? "/tmp/walk")
    private var log = ""
    private var number = 0
    private let clock: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss"
        return format
    }()

    override func setUp() {
        continueAfterFailure = true
    }

    func testWalk() throws {
        let stepsPath = try XCTUnwrap(ProcessInfo.processInfo.environment["WALK_STEPS"])
        let steps = try String(contentsOfFile: stepsPath, encoding: .utf8)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for raw in steps.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let start = Date()
            let result = run(parts[0], parts.count > 1 ? parts[1] : "")
            note(clock.string(from: start) + String(format: " %@ [%.1f s] %@", result == nil ? "ok  " : "FAIL", Date().timeIntervalSince(start), line)
                + (result.map { " -> " + $0 } ?? ""))
            if let result {
                shot("FAIL")
                tree("FAIL")
                XCTFail("\(line): \(result)")
            }
            if parts[0] != "quit", parts[0] != "home", number > 0, app.state == .notRunning {
                note("CRASH the app is no longer running after: \(line)")
                XCTFail("The app stopped after: \(line)")
                app.launch()
            }
        }
    }

    private func note(_ text: String) {
        log += text + "\n"
        print("[WALK] " + text)
        try? log.write(to: out.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }

    private func shot(_ name: String) {
        number += 1
        let image = XCUIScreen.main.screenshot().image
        let file = String(format: "%03d %@.jpg", number, name)
        try? image.jpegData(compressionQuality: 0.7)?.write(to: out.appendingPathComponent(file))
    }

    private func tree(_ name: String) {
        let file = String(format: "%03d %@.txt", number, name)
        try? app.debugDescription.write(to: out.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    /// The best match on screen: something that can be pressed first, plain text last.
    private func element(_ text: String, partly: Bool = false) -> XCUIElement? {
        let predicate = partly
            ? NSPredicate(format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@", text, text)
            : NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@ OR placeholderValue ==[c] %@", text, text, text)
        let screen = app.frame
        for type in [XCUIElement.ElementType.button, .cell, .switch, .slider, .searchField, .textField, .tab, .menuItem, .link, .staticText, .any] {
            let matches = app.descendants(matching: type).matching(predicate)
            for index in 0..<min(matches.count, 6) {
                let candidate = matches.element(boundBy: index)
                // Asking isHittable about something without a place on screen (mid-animation) ends the whole walk.
                guard candidate.exists else { continue }
                let place = candidate.frame
                guard place.width > 1, place.height > 1, screen.contains(CGPoint(x: place.midX, y: place.midY)) else { continue }
                if candidate.isHittable { return candidate }
            }
        }
        return nil
    }

    private func waitFor(_ text: String, partly: Bool = false, seconds: Double) -> XCUIElement? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let found = element(text, partly: partly) { return found }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < end
        return nil
    }

    /// walk.sh does the things that only the Mac can do and removes the file when it is done.
    private func ask(_ request: String) -> String? {
        let file = out.appendingPathComponent("ask")
        guard (try? (request + "\n").write(to: file, atomically: true, encoding: .utf8)) != nil else { return "could not ask" }
        let end = Date().addingTimeInterval(120)
        while FileManager.default.fileExists(atPath: file.path) {
            if Date() > end { return "no answer from walk.sh" }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    private func numbers(_ text: String) -> [Double] {
        text.split(separator: " ").compactMap { Double($0) }
    }

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// Returns what went wrong, or nil.
    private func run(_ verb: String, _ rest: String) -> String? {
        switch verb {
        case "launch":
            app.launchArguments = rest.split(separator: " ").map(String.init)
            app.launch()
            return app.wait(for: .runningForeground, timeout: 60) ? nil : "the app did not open"
        case "quit": app.terminate()
        case "home": XCUIDevice.shared.press(.home)
        case "activate": app.activate()
        case "open":
            guard let url = URL(string: rest) else { return "not a web address" }
            app.open(url)
        case "tap", "tap~", "hold":
            guard let found = waitFor(rest, partly: verb == "tap~", seconds: 6) else { return "not on screen" }
            verb == "hold" ? found.press(forDuration: 1.0) : found.tap()
        case "wait", "gone":
            let split = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard split.count == 2, let seconds = Double(split[0]) else { return "bad step" }
            if verb == "wait" { return waitFor(split[1], partly: true, seconds: seconds) == nil ? "did not appear" : nil }
            let end = Date().addingTimeInterval(seconds)
            while element(split[1], partly: true) != nil {
                if Date() > end { return "still on screen" }
                Thread.sleep(forTimeInterval: 0.5)
            }
        case "find":
            for _ in 0..<12 {
                if element(rest, partly: true) != nil { return nil }
                app.swipeUp()
            }
            return "not found after scrolling"
        case "type": app.typeText(rest)
        case "key": app.typeText(rest == "return" ? "\n" : rest)
        case "swipe":
            switch rest {
            case "up": app.swipeUp()
            case "down": app.swipeDown()
            case "left": app.swipeLeft()
            default: app.swipeRight()
            }
        case "point":
            let n = numbers(rest)
            guard n.count == 2 else { return "bad step" }
            at(n[0], n[1]).tap()
        case "drag":
            let n = numbers(rest)
            guard n.count == 4 else { return "bad step" }
            at(n[0], n[1]).press(forDuration: 0.1, thenDragTo: at(n[2], n[3]))
        case "tab":
            for _ in 0..<3 {
                if let found = waitFor(rest, seconds: 2) { found.tap(); return nil }
                app.swipeDown()
            }
            return "no such tab"
        case "look", "sample": return ask(verb + " " + rest)
        case "side":
            // The iPad's sidebar is long: scroll it down, then back up, until the row is there.
            for turn in 0..<16 {
                let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", rest))
                for index in 0..<min(matches.count, 6) {
                    let row = matches.element(boundBy: index)
                    if row.exists, row.isHittable, row.frame.midX < app.frame.width * 0.25 { row.tap(); return nil }
                }
                let down = turn < 8
                at(0.12, down ? 0.75 : 0.4).press(forDuration: 0.05, thenDragTo: at(0.12, down ? 0.4 : 0.75))
            }
            return "not in the sidebar"
        case "back":
            let button = app.navigationBars.buttons.firstMatch
            guard button.exists, button.isHittable else { return "no back button" }
            button.tap()
        case "rotate": XCUIDevice.shared.orientation = rest == "left" ? .landscapeLeft : .portrait
        case "sleep": Thread.sleep(forTimeInterval: Double(rest) ?? 1)
        case "shot": shot(rest)
        case "tree": tree(rest)
        case "audit": return audit(rest)
        case "allow":
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for name in ["Allow", "OK", "Allow While Using App"] {
                let button = springboard.buttons[name]
                if button.waitForExistence(timeout: 2) { button.tap(); break }
            }
        case "upload": return upload(folder: rest)
        default: return "unknown step"
        }
        return nil
    }

    /// Labels, contrast, tap sizes, cut-off text and growing text, as Apple's own check sees them.
    private func audit(_ name: String) -> String? {
        shot(name)
        var found: [String] = []
        let kinds: [(XCUIAccessibilityAuditType, String)] = [
            (.contrast, "contrast"), (.dynamicType, "text size"), (.textClipped, "cut off"), (.hitRegion, "small target"),
            (.sufficientElementDescription, "label"), (.elementDetection, "not reachable"), (.trait, "trait"),
        ]
        for (kind, title) in kinds {
            do {
                try app.performAccessibilityAudit(for: kind) { issue in
                    let element = issue.element
                    let place = element.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-"
                    let label = element.map { $0.label.isEmpty ? $0.identifier : $0.label } ?? "-"
                    found.append("\(title) | \(label.prefix(80)) | \(element?.elementType.rawValue ?? 0) | \(place) | \(issue.compactDescription)")
                    return true
                }
            } catch { found.append("\(title) | the check itself failed: \(error.localizedDescription)") }
        }
        let text = (["== \(String(format: "%03d", number)) \(name): \(found.count)"] + found).joined(separator: "\n") + "\n"
        let file = out.appendingPathComponent("audit.txt")
        let before = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (before + text).write(to: file, atomically: true, encoding: .utf8)
        note("     \(found.count) accessibility findings")
        return nil
    }

    /// Sends every file in a folder through the app's own "Transfer from Web Browser" page.
    private func upload(folder: String) -> String? {
        guard let address = waitFor("Wi-Fi transfer address", partly: true, seconds: 15)?.label,
              let code = waitFor("Session PIN ", partly: true, seconds: 5)?.label,
              let port = address.split(separator: ":").last.flatMap({ Int($0.filter(\.isNumber)) }) else {
            return "no address or PIN on screen"
        }
        let pin = code.filter(\.isNumber)
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WALK_MUSIC"] ?? "/tmp/walk-music")
            .appendingPathComponent(folder == "all" ? "" : folder)
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { !$0.hasDirectoryPath }.sorted { $0.path < $1.path }
        var failures: [String] = []
        for file in files {
            var parts = URLComponents(string: "http://127.0.0.1:\(port)/upload")!
            parts.queryItems = [URLQueryItem(name: "filename", value: file.lastPathComponent)]
            var request = URLRequest(url: parts.url!)
            request.httpMethod = "POST"
            request.setValue(pin, forHTTPHeaderField: "X-SonoKeep-PIN")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let finished = expectation(description: file.lastPathComponent)
            URLSession.shared.uploadTask(with: request, fromFile: file) { data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 {
                    failures.append("\(file.lastPathComponent): \(status) \(error?.localizedDescription ?? "") \(String(decoding: (data ?? Data()).prefix(120), as: UTF8.self))")
                }
                finished.fulfill()
            }.resume()
            wait(for: [finished], timeout: 60)
        }
        note("     sent \(files.count) files, \(failures.count) failed")
        return failures.isEmpty ? nil : failures.prefix(5).joined(separator: "; ")
    }
}
