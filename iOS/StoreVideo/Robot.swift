import XCTest

/// Follows the steps of one page and tells record.py when to record. Steps, one per line ("#" starts a comment):
///   launch [arguments] | quit | sleep <seconds>
///   clip <name> [slow]     starts a recording. "slow": the simulator's slow animations are on and every finger
///                          moves ten times slower; cut.py plays the recording back ten times faster
///   end                    ends the recording
///   mark <name>            notes the moment, so that the cut finds it again in every language
///   mac <request>          asks record.py for something only the Mac can do (see there)
///   tap <what> | tap~ <part of it> | touch <x> <y> | hold <seconds> <what> | see <seconds> <part of it>
///   slide <x1> <y1> <x2> <y2> <seconds> [<rest in seconds>]      a finger that starts and stops softly
///   drag~ <seconds> <dx> <dy> <part of it>       takes hold of something and moves it by part of the screen
///   path <x> <y> [<x> <y> <seconds>] ...       one finger from place to place without leaving the glass
///   comb <rest> <seconds> <part|part|...>      the same, from left to right and back to the first
///   sweep <rest> <seconds> <part|part|...>     one finger from thing to thing in one row, with a rest on each; others are left out
///   pinch <x> <y> <distance at first> <in the end> <seconds>     two fingers, distances in parts of the width
///   flick <x1> <y1> <x2> <y2> <seconds>          a finger that leaves while it moves, the page runs on
///   upload <pause> <Album|Album>    sends albums through "Transfer from Web Browser" while the robot goes on
///   beat <seconds> <part of it>   taps it exactly so long after the finger last set off, to stay with the song
///   beatat <seconds> <x> <y>    the same for a place on the screen
///   pick <x> <what>        taps a line of a long menu and scrolls the menu at x until the line is there
///   type <text> | erase <letters> | back | shot <name> | tree <name> | allow | rotate left|portrait
///   find <part of it>      scrolls down until it is there
/// "what" is a label or an identifier. Several with | between them: the first that is on the screen (for languages).
/// A step that starts with ? may fail.
final class Robot: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "audio.sonokeep.mac")
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROBOT_OUT"] ?? "/tmp/robot")
    private let arguments = (ProcessInfo.processInfo.environment["ROBOT_ARGUMENTS"] ?? "").split(separator: " ").map(String.init)
    private var log = ""
    private var touches = ""
    private var lastTouch = 0.0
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

    private func numbers(_ text: String) -> [Double] { text.split(separator: " ").compactMap { Double($0) } }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: app.frame.minX + app.frame.width * x, y: app.frame.minY + app.frame.height * y)
    }

    /// Moves the finger and notes where it was, so that a cut can show it: touches.tsv has the moment it set off, the
    /// moment it was over, when it left the glass, the size of the screen, and time:x:y for every place.
    private func finger(_ points: [NSValue], _ times: [NSNumber], _ lift: Double, and others: [NSValue]? = nil) -> String? {
        // A simulator drops moves of less than a point together with their time, and a slow finger becomes a fast one. So only real steps are sent.
        var points = points, times = times, others = others
        if points.count > 2 {
            var keep = [0]
            func far(_ a: Int, _ b: Int) -> Bool { hypot(points[a].cgPointValue.x - points[b].cgPointValue.x, points[a].cgPointValue.y - points[b].cgPointValue.y) >= 1.2 }
            for i in 1..<points.count where far(i, keep.last!) || i == points.count - 1 {
                if times[i].doubleValue - times[keep.last!].doubleValue > 0.2, i - 1 > keep.last! { keep.append(i - 1) }  // a rest ends where it ended
                keep.append(i)
            }
            points = keep.map { points[$0] }; times = keep.map { times[$0] }; others = others.map { o in keep.map { o[$0] } }
        }
        let start = Date().timeIntervalSince1970
        lastTouch = start
        let failed = Finger.follow(points, and: others, times: times, lift: lift, orientation: XCUIDevice.shared.orientation == .landscapeLeft ? 3 : 1)
        let end = Date().timeIntervalSince1970
        for hand in [points, others].compactMap({ $0 }) {
            let places = zip(times, hand).map { String(format: "%.3f:%.1f:%.1f", $0.doubleValue, $1.cgPointValue.x, $1.cgPointValue.y) }
            touches += String(format: "%.3f\t%.3f\t%.3f\t%.0f\t%.0f\t", start, end, lift, app.frame.width, app.frame.height)
                + places.joined(separator: " ") + "\n"
        }
        try? touches.write(to: out.appendingPathComponent("touches.tsv"), atomically: true, encoding: .utf8)
        return failed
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
        return finger(points, times, before + length + (soft ? rest * slow : 0.001))
    }

    /// Returns what went wrong, or nil.
    private func run(_ verb: String, _ rest: String) -> String? {
        switch verb {
        case "launch":
            let look = (try? String(contentsOf: out.appendingPathComponent("look"), encoding: .utf8)) ?? ""
            app.launchArguments = arguments + look.split(separator: " ").map(String.init) + rest.split(separator: " ").map(String.init)
            app.launch()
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
            return finger([NSValue(cgPoint: middle)], [0], 0.07)
        case "touch":
            let n = numbers(rest)
            guard n.count == 2 else { return "bad step" }
            return finger([NSValue(cgPoint: point(n[0], n[1]))], [0], 0.07)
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
        case "path": // path <x> <y> <x> <y> <seconds> <x> <y> <seconds> ...: one finger, soft from place to place, the same place twice is a rest
            let n = numbers(rest)
            guard n.count >= 5, (n.count - 2) % 3 == 0 else { return "bad step" }
            var here = point(n[0], n[1]), clock = 0.06 * slow
            var places = [NSValue(cgPoint: here), NSValue(cgPoint: here)], times: [NSNumber] = [0, NSNumber(value: clock)]
            for leg in stride(from: 2, to: n.count, by: 3) {
                let next = point(n[leg], n[leg + 1]), length = n[leg + 2] * slow, count = max(4, Int(length * 60))
                for i in 1...count {
                    let t = Double(i) / Double(count), s = t * t * t * (t * (6 * t - 15) + 10)
                    places.append(NSValue(cgPoint: CGPoint(x: here.x + (next.x - here.x) * s, y: here.y + (next.y - here.y) * s)))
                    times.append(NSNumber(value: clock + length * t))
                }
                here = next
                clock += length
            }
            return finger(places, times, clock + 0.05 * slow)
        case "sweep", "comb": // the things are looked for first, then the finger goes over those that stand beside the first one
            let split = rest.split(separator: " ", maxSplits: 2).map(String.init)
            guard split.count == 3, let pause = Double(split[0]), let step = Double(split[1]) else { return "bad step" }
            let found = split[2].components(separatedBy: "|").compactMap { element($0, partly: true)?.frame }
            guard let first = found.first else { return "not on screen" }
            var row = found.filter { abs($0.midY - first.midY) < 30 }.map { CGPoint(x: $0.midX, y: first.midY) }
            if verb == "comb" { row.sort { $0.x < $1.x }; row += row.dropLast().reversed() }
            guard row.count > 1 else { return "only one in this row" }
            let part = { (p: CGPoint) in String(format: "%.4f %.4f", (p.x - self.app.frame.minX) / self.app.frame.width, (p.y - self.app.frame.minY) / self.app.frame.height) }
            var way = part(row[0]) + " " + part(row[0]) + " \(max(pause, 0.77))"
            for place in row.dropFirst() { way += " " + part(place) + " \(step) " + part(place) + " \(pause)" }
            return run("path", way)
        case "pinch": // pinch <x> <y> <distance at the start> <at the end> <seconds>, distances in parts of the width
            let n = numbers(rest)
            guard n.count == 5 else { return "bad step" }
            let middle = point(n[0], n[1]), width = app.frame.width, length = n[4] * slow, count = max(8, Int(length * 60))
            var one: [NSValue] = [], two: [NSValue] = [], times: [NSNumber] = []
            for i in 0...count {
                let t = Double(i) / Double(count), s = t * t * (3 - 2 * t)
                let half = width * (n[2] + (n[3] - n[2]) * s) / 2
                one.append(NSValue(cgPoint: CGPoint(x: middle.x - half * 0.6, y: middle.y + half * 0.8)))
                two.append(NSValue(cgPoint: CGPoint(x: middle.x + half * 0.6, y: middle.y - half * 0.8)))
                times.append(NSNumber(value: length * t))
            }
            return finger(one, times, length + 0.06 * slow, and: two)
        case "drag~":
            let split = rest.split(separator: " ", maxSplits: 3).map(String.init)
            guard split.count == 4, let seconds = Double(split[0]), let dx = Double(split[1]), let dy = Double(split[2]),
                  let found = waitFor(split[3], partly: true, seconds: 6) else { return "not on screen" }
            let from = CGPoint(x: found.frame.midX, y: found.frame.midY)
            return move(from, CGPoint(x: from.x + app.frame.width * dx, y: from.y + app.frame.height * dy), seconds, press: 0.25)
        case "find":
            for _ in 0..<14 {
                if element(rest, partly: true) != nil { return nil }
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
        case "erase":
            guard let count = Int(rest), count > 0, app.keyboards.firstMatch.waitForExistence(timeout: 5) else { return "no keyboard" }
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
        case "beat": // beat <seconds> <part of it>: finds it now, and taps it exactly so long after the finger last set off
            let split = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard split.count == 2, let seconds = Double(split[0]), let found = waitFor(split[1], partly: true, seconds: 3) else { return "not on screen" }
            let place = found.frame, wait = lastTouch + seconds - Date().timeIntervalSince1970
            guard wait > 0 else { return "too late by \(-wait)" }
            Thread.sleep(forTimeInterval: wait)
            return finger([NSValue(cgPoint: CGPoint(x: place.midX, y: place.midY))], [0], 0.07)
        case "beatat": // beatat <seconds> <x> <y>: a place, so nothing has to be looked for; exactly so long after the finger last set off
            let n = numbers(rest)
            guard n.count == 3 else { return "bad step" }
            let place = point(n[1], n[2]), wait = lastTouch + n[0] * slow - Date().timeIntervalSince1970
            guard wait > 0 else { return "too late by \(-wait)" }
            Thread.sleep(forTimeInterval: wait)
            return finger([NSValue(cgPoint: place)], [0], 0.07)
        case "pick":
            let split = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard split.count == 2, let x = Double(split[0]) else { return "bad step" }
            for _ in 0..<10 {
                if let found = element(split[1], partly: false) {
                    return finger([NSValue(cgPoint: CGPoint(x: found.frame.midX, y: found.frame.midY))], [0], 0.07)
                }
                _ = move(point(x, 0.66), point(x, 0.42), 0.4)
            }
            return "not found after scrolling"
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
