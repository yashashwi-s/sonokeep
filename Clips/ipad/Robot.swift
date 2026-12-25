import XCTest

/// Uses the app like a person and tells record.py when to record. Steps, one per line ("#" starts a comment):
///   launch | quit | sleep <seconds> | rotate left|portrait
///   clip <name> [slow]     starts a recording. "slow": the simulator's slow animations are on and the finger moves ten
///                          times slower; cut.py plays it ten times faster. Without it everything happens at its real speed
///   end                    ends the recording
///   mark <name>            notes the moment, so that the cut finds it again
///   mac <request>          asks record.py for something only the Mac can do
/// A robot that looks for a button needs a second or two. So everything is tried once without recording, and the
/// places are remembered:
///   learn <name> <part of what>              remembers where it is
///   learncarry <name> <to> <part of what>    tries how long a finger has to rest before a song can be carried
///   keytest <part of what>                   it should be there now. If not, keys do not work here (see "nokeys")
/// What a hand does:
///   tap <what> | tap~ <part of what>         looks for it first
///   until <what> | <proof>                  touches it again until the proof is seen
///   touch @<name> | touch <x> <y>            at once. Places are parts of the screen, 0 to 1
///   slide <x1> <y1> <x2> <y2> <seconds>      a finger that starts and stops softly
///   flick <x1> <y1> <x2> <y2> <seconds>      a finger that leaves while it moves, the page runs on
///   carry @<name> @<to> <seconds>            rests, lifts it, and carries it there in a slight curve
///   key <alt+cmd+i>                          keys of an attached keyboard
///   nokeys <step>                            only if keys do not work here
///   typecode                                 the pairing code the Mac app shows, asked for with "mac code"
/// To look:   see <seconds> <part of what> | find <part of what> | shot <name> | tree <name> | allow
/// A step that starts with ? may fail.
final class Robot: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "audio.sonokeep.mac")
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROBOT_OUT"] ?? "/tmp/robot")
    private let arguments = (ProcessInfo.processInfo.environment["ROBOT_ARGUMENTS"] ?? "").split(separator: " ").map(String.init)
    private var log = "", touches = ""
    private var number = 0
    private var slow = 1.0
    private var orientation = 1
    private var size = CGSize.zero                 // asked for once, because every question takes time
    private var places: [String: CGPoint] = [:]
    private var hold = 0.55                        // before something can be carried, see learncarry
    private var keysWork = true

    func testRobot() throws {
        continueAfterFailure = true
        let steps = try String(contentsOfFile: try XCTUnwrap(ProcessInfo.processInfo.environment["ROBOT_STEPS"]), encoding: .utf8)
        for raw in steps.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let optional = line.hasPrefix("?")
            if optional { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("nokeys ") {
                if keysWork { continue }
                line = String(line.dropFirst(7))
            }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let start = Date().timeIntervalSince1970
            let result = run(parts[0], parts.count > 1 ? parts[1] : "")
            let end = Date().timeIntervalSince1970
            log += String(format: "%.3f\t%.3f\t%@\t%@\t%@\n", start, end, result == nil ? "ok" : (optional ? "skipped" : "FAIL"), line, result ?? "")
            try? log.write(to: out.appendingPathComponent("steps.tsv"), atomically: true, encoding: .utf8)
            if let result, !optional { shot("FAIL"); tree("FAIL"); XCTFail("\(line): \(result)") }
        }
    }

    // MARK: Looking

    private func shot(_ name: String) {
        number += 1
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.85)?
            .write(to: out.appendingPathComponent(String(format: "%03d %@.jpg", number, name)))
    }

    private func tree(_ name: String) {
        try? app.debugDescription.write(to: out.appendingPathComponent(String(format: "%03d %@.txt", number, name)), atomically: true, encoding: .utf8)
    }

    private func element(_ wanted: String, partly: Bool) -> XCUIElement? {
        let screen = CGRect(origin: .zero, size: size == .zero ? app.frame.size : size)
        let predicate = partly
            ? NSPredicate(format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@", wanted, wanted)
            : NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", wanted, wanted)
        for type in [XCUIElement.ElementType.button, .cell, .staticText, .any] {
            let matches = app.descendants(matching: type).matching(predicate)
            for index in 0..<min(matches.count, 6) {
                let candidate = matches.element(boundBy: index)
                guard candidate.exists else { continue }
                let place = candidate.frame
                guard place.width > 1, place.height > 1, screen.contains(CGPoint(x: place.midX, y: place.midY)) else { continue }
                // Not isHittable: for a cover at the edge it ends the whole test with an error. The player covers the lowest 85 points;
                // covers and songs are looked for by a part of their name, the buttons of the player by their whole name.
                if partly, place.midY > screen.height - 85 { continue }
                return candidate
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

    // MARK: The hand

    private func numbers(_ text: String) -> [Double] { text.split(separator: " ").compactMap { Double($0) } }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        if size == .zero { size = app.frame.size }
        return CGPoint(x: size.width * x, y: size.height * y)
    }

    /// Every touch is written down, so that cut.py can draw where the finger really was.
    private func follow(_ points: [CGPoint], _ times: [Double], lift: Double) -> String? {
        let start = Date().timeIntervalSince1970
        // The simulator takes points as if the iPad stood upright, also when it is turned. So they are turned here, with the size of
        // the app: the test itself believes it runs on a screen of 768 points, and every touch was 24 points too high.
        if size == .zero { size = app.frame.size }
        let upright = orientation == 3 ? points.map { CGPoint(x: size.height - $0.y, y: $0.x) } : points
        let result = Finger.follow(upright.map { NSValue(cgPoint: $0) }, times: times.map { NSNumber(value: $0) }, lift: lift, orientation: orientation == 3 ? 1 : orientation)
        let end = Date().timeIntervalSince1970
        let path = zip(points, times).map { String(format: "%.3f,%.1f,%.1f", $1, $0.x, $0.y) }.joined(separator: " ")
        touches += String(format: "%.3f\t%.3f\t%.3f\t%@\n", start, end, lift, path)
        try? touches.write(to: out.appendingPathComponent("touches.tsv"), atomically: true, encoding: .utf8)
        return result
    }

    private func touch(_ p: CGPoint) -> String? { follow([p], [0], lift: 0.16) }

    /// soft: starts and stops like a hand. Otherwise the finger leaves the glass at full speed. curve: how far the
    /// path leaves the straight line, as part of its length. wait: how long the finger rests before it moves.
    private func move(_ a: CGPoint, _ b: CGPoint, _ seconds: Double, wait: Double = 0.06, stay: Double = 0.1, curve: Double = 0.012, soft: Bool = true) -> String? {
        let length = seconds * slow, count = max(8, Int(length * 60))
        var points = [a], times = [0.0], from = a, before = wait
        if slow > 1 {
            // A slow finger that rests is a long press. So it sets off at once, just far enough to count as a movement.
            let far = max(1, hypot(b.x - a.x, b.y - a.y))
            from = CGPoint(x: a.x + (b.x - a.x) / far * 14, y: a.y + (b.y - a.y) / far * 14)
            before = 0.06
        }
        points.append(from) // at its real speed it stays where it is until it moves
        times.append(before)
        for i in 1...count {
            let t = Double(i) / Double(count)
            let s = soft ? t * t * t * (t * (6 * t - 15) + 10) : t * t * (0.5 * t + 0.5)
            let side = sin(.pi * s) * curve
            let dx = b.x - from.x, dy = b.y - from.y
            points.append(CGPoint(x: from.x + dx * s + dy * side, y: from.y + dy * s - dx * side))
            times.append(before + length * t)
        }
        return follow(points, times, lift: before + length + (soft ? stay * slow : 0.001))
    }

    private func place(_ name: String) -> CGPoint? { places[name.hasPrefix("@") ? String(name.dropFirst()) : name] }

    private func key(_ text: String) -> String? {
        var flags: UInt = 0, name = ""
        for part in text.lowercased().split(separator: "+") {
            switch part {
            case "shift": flags |= 1 << 1
            case "ctrl": flags |= 1 << 2
            case "alt": flags |= 1 << 3
            case "cmd": flags |= 1 << 4
            case "right": name = "\u{F703}"
            case "left": name = "\u{F702}"
            case "up": name = "\u{F700}"
            case "down": name = "\u{F701}"
            case "space": name = " "
            case "return": name = "\r"
            default: name = String(part)
            }
        }
        return Finger.press(name, flags: flags, in: app)
    }

    /// Returns what went wrong, or nil.
    private func run(_ verb: String, _ rest: String) -> String? {
        let words = rest.split(separator: " ").map(String.init)
        switch verb {
        case "launch":
            let look = (try? String(contentsOf: out.appendingPathComponent("look"), encoding: .utf8)) ?? ""
            app.launchArguments = arguments + look.split(separator: " ").map(String.init)
            app.launch()
            guard app.wait(for: .runningForeground, timeout: 60) else { return "the app did not open" }
            size = app.frame.size
        case "quit": app.terminate()
        case "rotate":
            XCUIDevice.shared.orientation = rest == "left" ? .landscapeLeft : .portrait
            orientation = rest == "left" ? 3 : 1
            Thread.sleep(forTimeInterval: 2)
            size = app.exists ? app.frame.size : .zero
            if rest == "left", size != .zero, size.width < size.height { return "the screen did not turn" }
        case "sleep": Thread.sleep(forTimeInterval: (Double(rest) ?? 1) * slow)
        case "clip":
            shot(words[0]) // cut.py uses it to see which way up the recording is
            if rest.hasSuffix(" slow") { slow = 10 }
            return ask("clip " + rest)
        case "end":
            slow = 1
            return ask("end")
        case "mark": break
        case "mac": return ask(rest)
        case "tap", "tap~":
            guard let found = waitFor(rest, partly: verb == "tap~", seconds: 8) else { return "not on screen" }
            return touch(CGPoint(x: found.frame.midX, y: found.frame.midY))
        case "until": // until WHAT | PROOF: touches it again until the proof is on the screen. Parts of names are enough. Only before the clip
            let two = rest.components(separatedBy: " | ")
            guard two.count == 2 else { return "until WHAT | PROOF" }
            for _ in 0..<6 {
                if (element(two[1], partly: false) ?? element(two[1], partly: true)) != nil { return nil }
                if let found = element(two[0], partly: false) ?? element(two[0], partly: true) { _ = touch(CGPoint(x: found.frame.midX, y: found.frame.midY)) }
                if (waitFor(two[1], partly: false, seconds: 4) ?? waitFor(two[1], partly: true, seconds: 1)) != nil { return nil }
            }
            return "never appeared"
        case "touch":
            if let known = place(rest) { return touch(known) }
            let n = numbers(rest)
            return n.count == 2 ? touch(point(n[0], n[1])) : "nothing learned about it"
        case "slide", "flick":
            let n = numbers(rest)
            guard n.count == 5 else { return "bad step" }
            return move(point(n[0], n[1]), point(n[2], n[3]), n[4], stay: verb == "slide" ? 0.3 : 0.1, soft: verb == "slide") // rests at the end, so nothing rolls on
        case "learn":
            guard words.count > 1, let found = waitFor(words.dropFirst().joined(separator: " "), partly: false, seconds: 1)
                ?? waitFor(words.dropFirst().joined(separator: " "), partly: true, seconds: 8) else { return "not on screen" }
            places[words[0]] = CGPoint(x: found.frame.midX, y: found.frame.midY)
        case "learncarry":
            guard words.count > 2, let from = place(words[0]), let to = place(words[1]) else { return "nothing learned about it" }
            let proof = words.dropFirst(2).joined(separator: " ")
            for wait in [0.55, 0.75, 1.0, 0.4] {
                self.hold = wait
                if let wrong = move(from, to, 1.2, wait: wait, stay: 0.4, curve: 0.08) { return wrong }
                if waitFor(proof, partly: true, seconds: 3) != nil {
                    log += String(format: "0\t0\tnote\ta finger has to rest %.2f s\t\n", wait)
                    return nil
                }
                shot("not carried \(wait)")
                _ = touch(point(0.6, 0.02)) // closes a menu that may have opened, and hits nothing else
                Thread.sleep(forTimeInterval: 1)
            }
            return "it could not be carried"
        case "carry":
            guard words.count == 3, let from = place(words[0]), let to = place(words[1]), let seconds = Double(words[2]) else { return "nothing learned about it" }
            return move(from, to, seconds, wait: self.hold, stay: 0.4, curve: 0.08)
        case "key": return keysWork ? key(rest) : nil
        case "keytest":
            keysWork = waitFor(rest, partly: true, seconds: 4) != nil
            log += "0\t0\tnote\tkeys work: \(keysWork)\t\n"
        case "typecode": // one digit after the other, like somebody who reads it from the other screen
            guard let code = try? String(contentsOf: out.appendingPathComponent("code"), encoding: .utf8) else { return "no code" }
            for digit in code {
                app.typeText(String(digit))
                Thread.sleep(forTimeInterval: 0.15)
            }
        case "see":
            guard words.count > 1, let seconds = Double(words[0]) else { return "bad step" }
            return waitFor(words.dropFirst().joined(separator: " "), partly: true, seconds: seconds) == nil ? "did not appear" : nil
        case "find":
            for _ in 0..<14 {
                if element(rest, partly: true) != nil { return nil }
                _ = move(point(0.5, 0.7), point(0.5, 0.35), 0.4)
            }
            return "not found after scrolling"
        case "shot": shot(rest)
        case "tree": tree(rest)
        case "allow":
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for name in ["Allow", "OK"] where springboard.buttons[name].waitForExistence(timeout: 2) {
                springboard.buttons[name].tap()
                break
            }
        default: return "unknown step"
        }
        return nil
    }
}
