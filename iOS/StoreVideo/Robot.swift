import XCTest

/// Follows the steps of one page and tells record.py when to record. Steps, one per line ("#" starts a comment):
///   launch [arguments] | quit | sleep <seconds>
///   clip <name> [slow]     starts a recording. "slow": the simulator's slow animations are on and every finger
///                          moves ten times slower; cut.py plays the recording back ten times faster
///   end                    ends the recording
///   mark <name>            notes the moment, so that the cut finds it again in every language
///   mac <request>          asks record.py for something only the Mac can do (see there)
///   tap <what> | tap~ <part of it> | touch <x> <y> | hold <seconds> <what> | see <seconds> <part of it>
///   switch <part of it>       flips a switch by its knob
///   slide <x1> <y1> <x2> <y2> <seconds> [<rest in seconds>]      a finger that starts and stops softly
///   drag~ <seconds> <dx> <dy> <part of it>       takes hold of something and moves it by part of the screen
///   scroll <x> <y1> <y2> <pictures> <in|on|out|both>   for slow clips: one small step for each picture of the finished
///                          video, with a rest until it is drawn. in, on, out: starts softly, goes on evenly, stops softly
///   flick <x1> <y1> <x2> <y2> <seconds>          a finger that leaves while it moves, the page runs on
///   upload <pause> <Album|Album>    sends albums through "Transfer from Web Browser" while the robot goes on
///   type <text> | back | shot <name> | tree <name> | allow | rotate left|portrait
///   find <part of it>      scrolls down until it is there
/// "what" is a label or an identifier. Several with | between them: the first that is on the screen (for languages).
/// A step that starts with ? may fail.
final class Robot: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "audio.sonokeep.mac")
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROBOT_OUT"] ?? "/tmp/robot")
    private let arguments = (ProcessInfo.processInfo.environment["ROBOT_ARGUMENTS"] ?? "").split(separator: " ").map(String.init)
    private var log = ""
    private var number = 0
    private var slow = 1.0

    func testRobot() throws {
        continueAfterFailure = true
        let steps = try String(contentsOfFile: try XCTUnwrap(ProcessInfo.processInfo.environment["ROBOT_STEPS"]), encoding: .utf8)
        for raw in steps.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let optional = line.hasPrefix("?")
            if optional { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let start = Date().timeIntervalSince1970
            let result = run(parts[0], parts.count > 1 ? parts[1] : "")
            let end = Date().timeIntervalSince1970
            log += String(format: "%.3f\t%.3f\t%@\t%@\t%@\n", start, end, result == nil ? "ok" : (optional ? "skipped" : "FAIL"), line, result ?? "")
            try? log.write(to: out.appendingPathComponent("steps.tsv"), atomically: true, encoding: .utf8)
            if let result, !optional { shot("FAIL"); tree("FAIL"); XCTFail("\(line): \(result)") }
        }
    }

    private func shot(_ name: String) {
        number += 1
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.8)?
            .write(to: out.appendingPathComponent(String(format: "%03d %@.jpg", number, name)))
    }

    private func tree(_ name: String) {
        try? app.debugDescription.write(to: out.appendingPathComponent(String(format: "%03d %@.txt", number, name)), atomically: true, encoding: .utf8)
    }

    private func element(_ text: String, partly: Bool) -> XCUIElement? {
        let screen = app.frame
        for wanted in text.components(separatedBy: "|") {
            let predicate = partly
                ? NSPredicate(format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@", wanted, wanted)
                : NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@ OR placeholderValue ==[c] %@", wanted, wanted, wanted)
            for type in [XCUIElement.ElementType.button, .cell, .switch, .slider, .searchField, .textField, .staticText, .any] {
                let matches = app.descendants(matching: type).matching(predicate)
                for index in 0..<min(matches.count, 6) {
                    let candidate = matches.element(boundBy: index)
                    guard candidate.exists else { continue }
                    let place = candidate.frame
                    guard place.width > 1, place.height > 1, screen.contains(CGPoint(x: place.midX, y: place.midY)), candidate.isHittable else { continue }
                    return candidate
                }
            }
        }
        return nil
    }

    private func waitFor(_ text: String, partly: Bool, seconds: Double) -> XCUIElement? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let found = element(text, partly: partly) { return found }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < end
        return nil
    }

    private func ask(_ request: String) -> String? {
        let file = out.appendingPathComponent("ask"), draft = out.appendingPathComponent("ask.part"), answer = out.appendingPathComponent("answer")
        try? FileManager.default.removeItem(at: answer)
        guard (try? request.write(to: draft, atomically: false, encoding: .utf8)) != nil,
              (try? FileManager.default.moveItem(at: draft, to: file)) != nil else { return "could not ask" }
        let end = Date().addingTimeInterval(240)
        while !FileManager.default.fileExists(atPath: answer.path) {
            if Date() > end { return "no answer from record.py" }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let text = (try? String(contentsOf: answer, encoding: .utf8)) ?? ""
        return text == "ok" ? nil : text
    }

    /// The same curve as part() in cut.py.
    private static func part(_ t: Double, _ shape: String) -> Double {
        let r = 0.45
        switch shape {
        case "in": return (t < r ? t * t / (2 * r) : t - r / 2) / (1 - r / 2)
        case "out": return 1 - part(1 - t, "in")
        case "both": return t < 0.5 ? part(2 * t, "in") / 2 : 0.5 + part(2 * t - 1, "out") / 2
        default: return t
        }
    }

    private func numbers(_ text: String) -> [Double] { text.split(separator: " ").compactMap { Double($0) } }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: app.frame.minX + app.frame.width * x, y: app.frame.minY + app.frame.height * y)
    }

    /// soft: starts and stops like a hand. Otherwise the finger leaves the glass at full speed.
    private func move(_ a: CGPoint, _ b: CGPoint, _ seconds: Double, press: Double = 0.08, rest: Double = 0.12, soft: Bool = true) -> String? {
        let length = seconds * slow, count = max(8, Int(length * 60))
        var points = [NSValue(cgPoint: a)], times = [NSNumber(value: 0.0)]
        var a = a, before = press * slow
        if slow > 1 {
            // A slow finger that rests is a long press. So it sets off at once, just far enough to count as a movement.
            let far = max(1, hypot(b.x - a.x, b.y - a.y))
            a = CGPoint(x: a.x + (b.x - a.x) / far * 14, y: a.y + (b.y - a.y) / far * 14)
            before = 0.06
            points.append(NSValue(cgPoint: a))
            times.append(NSNumber(value: before))
        }
        for i in 1...count {
            let t = Double(i) / Double(count)
            let s = soft ? t * t * t * (t * (6 * t - 15) + 10) : t * t * (0.5 * t + 0.5)
            points.append(NSValue(cgPoint: CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)))
            times.append(NSNumber(value: before + length * t))
        }
        return Finger.follow(points, times: times, lift: before + length + (soft ? rest * slow : 0.001),
                             orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
    }

    /// Returns what went wrong, or nil.
    private func run(_ verb: String, _ rest: String) -> String? {
        switch verb {
        case "launch":
            let look = (try? String(contentsOf: out.appendingPathComponent("look"), encoding: .utf8)) ?? ""
            app.launchArguments = arguments + look.split(separator: " ").map(String.init) + rest.split(separator: " ").map(String.init)
            app.launch()
            defer { Finger.width = min(app.frame.width, app.frame.height) }
            return app.wait(for: .runningForeground, timeout: 60) ? nil : "the app did not open"
        case "quit": app.terminate()
        case "sleep": Thread.sleep(forTimeInterval: (Double(rest) ?? 1) * slow)
        case "clip":
            if rest.hasSuffix(" slow") { slow = 10 }
            return ask("clip " + rest)
        case "end":
            slow = 1
            return ask("end")
        case "mark": break
        case "mac": return ask(rest)
        case "tap", "tap~":
            guard let found = waitFor(rest, partly: verb == "tap~", seconds: 6) else { return "not on screen" }
            let place = found.frame, middle = CGPoint(x: place.midX, y: place.midY)
            return Finger.follow([NSValue(cgPoint: middle)], times: [0], lift: 0.07, orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
        case "switch": // the knob at the end of the row; the words beside it do nothing
            guard let found = waitFor(rest, partly: true, seconds: 6) else { return "not on screen" }
            return Finger.follow([NSValue(cgPoint: CGPoint(x: found.frame.maxX - 45, y: found.frame.midY))], times: [0], lift: 0.07,
                                 orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
        case "touch":
            let n = numbers(rest)
            guard n.count == 2 else { return "bad step" }
            return Finger.follow([NSValue(cgPoint: point(n[0], n[1]))], times: [0], lift: 0.07, orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
        case "hold":
            let split = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard split.count == 2, let seconds = Double(split[0]), let found = waitFor(split[1], partly: true, seconds: 6) else { return "not on screen" }
            found.press(forDuration: seconds)
        case "see":
            let split = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard split.count == 2, let seconds = Double(split[0]) else { return "bad step" }
            return waitFor(split[1], partly: true, seconds: seconds) == nil ? "did not appear" : nil
        case "slide", "flick":
            let n = numbers(rest)
            guard n.count >= 5 else { return "bad step" }
            return move(point(n[0], n[1]), point(n[2], n[3]), n[4], rest: n.count > 5 ? n[5] : 0.12, soft: verb == "slide")
        case "scroll":
            let words = rest.split(separator: " ").map(String.init), n = numbers(rest)
            guard n.count == 4, words.count == 5 else { return "bad step" }
            let from = point(n[0], n[1]), to = point(n[0], n[2]), count = Int(n[3]), up = to.y < from.y ? -1.0 : 1.0
            var points = [NSValue(cgPoint: from)], times = [NSNumber(value: 0.0)], place = CGPoint(x: from.x, y: from.y + 11 * up), now = 0.05
            points.append(NSValue(cgPoint: place)) // at once, or iOS takes the finger for a long press
            times.append(NSNumber(value: now))
            let way = to.y - place.y
            for k in 1...count {
                now += 0.42 // long enough for a slow machine to draw the page
                points.append(NSValue(cgPoint: place))
                times.append(NSNumber(value: now))
                place.y = from.y + 11 * up + way * Robot.part(Double(k) / Double(count), words[4])
                points.append(NSValue(cgPoint: place))
                times.append(NSNumber(value: now + 0.02))
            }
            return Finger.follow(points, times: times, lift: now + 0.9, orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
        case "drag~":
            let split = rest.split(separator: " ", maxSplits: 3).map(String.init)
            guard split.count == 4, let seconds = Double(split[0]), let dx = Double(split[1]), let dy = Double(split[2]),
                  let found = waitFor(split[3], partly: true, seconds: 6) else { return "not on screen" }
            let from = CGPoint(x: found.frame.midX, y: found.frame.midY)
            return move(from, CGPoint(x: from.x + app.frame.width * dx, y: from.y + app.frame.height * dy), seconds, press: 0.25)
        case "find":
            var last = -1.0
            for _ in 0..<14 {
                if element(rest, partly: true) != nil {
                    Thread.sleep(forTimeInterval: 0.8) // until the page rests. Under the bars a tap would hit the bar.
                    if let found = element(rest, partly: true)?.frame.midY {
                        let place = (found - app.frame.minY) / app.frame.height
                        // At the end of a page it cannot move any further, then it is good where it is.
                        if place > 0.2 && place < 0.84 || abs(place - last) < 0.01 { return nil }
                        last = place
                        _ = move(point(0.5, 0.5), point(0.5, place > 0.5 ? 0.25 : 0.75), 0.5)
                        continue
                    }
                }
                _ = move(point(0.5, 0.7), point(0.5, 0.35), 0.4)
            }
            return "not found after scrolling"
        case "upload":
            // The address and the PIN are on the screen; record.py sends the files like a browser does.
            guard let address = waitFor("http://", partly: true, seconds: 15)?.label,
                  let port = address.components(separatedBy: ":").last?.filter(\.isNumber) else { return "no address on screen" }
            let texts = app.staticTexts.allElementsBoundByIndex.map(\.label)
            guard let pin = texts.first(where: { let d = $0.filter(\.isNumber); return d.count == 6 && !$0.contains("http") }) else { return "no PIN on screen" }
            return ask("upload \(port) \(pin.filter(\.isNumber)) \(rest)")
        case "type": // a missing text field would end the whole test
            guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else { return "no keyboard" }
            app.typeText(rest)
        case "back":
            let button = app.navigationBars.buttons.firstMatch
            guard button.exists, button.isHittable else { return "no back button" }
            button.tap()
        case "rotate": XCUIDevice.shared.orientation = rest == "left" ? .landscapeLeft : .portrait
        case "shot": shot(rest)
        case "tree": tree(rest)
        case "allow":
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for name in ["Allow", "OK", "Allow While Using App"] where springboard.buttons[name].waitForExistence(timeout: 2) {
                springboard.buttons[name].tap()
                break
            }
        default: return "unknown step"
        }
        return nil
    }
}
