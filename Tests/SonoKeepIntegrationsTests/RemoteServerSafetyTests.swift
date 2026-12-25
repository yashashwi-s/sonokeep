import Foundation
import XCTest
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class RemoteServerSafetyTests: XCTestCase {

    // MARK: - Living-Room Display LRC Parser

    private func extractParseLRCScript(
        from html: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String? {
        guard let start = html.range(of: "function parseLRC(lrcText)"),
              let end = html.range(of: "function renderLyrics(", range: start.upperBound..<html.endIndex) else {
            XCTFail("Could not locate parseLRC function in LivingRoomDisplayPage HTML", file: file, line: line)
            return nil
        }
        return String(html[start.lowerBound..<end.lowerBound])
    }

    func testLivingRoomDisplayLRCScriptAppliesNegativeOffsetSignPrePassAndEnhancedTagStripping() {
        let html = LivingRoomDisplayPage.renderStaticHTML()
        guard let script = extractParseLRCScript(from: html) else { return }

        // Positive [offset:ms] shifts lyrics earlier (subtracted from timestamps)
        XCTAssertTrue(script.contains("offsetSec = -(parseInt(offsetMatch[1], 10) || 0) / 1000;"))
        // Enhanced LRC inline word timestamp tags (<mm:ss.xx>) are stripped
        XCTAssertTrue(script.contains("wordTagRegex"))
        XCTAssertTrue(script.contains(".replace(wordTagRegex, '')"))
        // Pre-pass runs before the timestamp loop so trailing [offset:] applies to all lines
        if let offsetAssign = script.range(of: "offsetSec = -"),
           let tsExec = script.range(of: "tsRegex.exec") {
            XCTAssertLessThan(offsetAssign.lowerBound, tsExec.lowerBound)
        } else {
            XCTFail("Expected offset pre-pass before timestamp extraction loop")
        }

        #if canImport(JavaScriptCore)
        guard let ctx = JSContext() else {
            XCTFail("Failed to create JSContext")
            return
        }
        ctx.evaluateScript(script)
        guard let parseLRC = ctx.objectForKeyedSubscript("parseLRC") else {
            XCTFail("parseLRC function missing from JSContext")
            return
        }

        // Leading positive [offset:500] shifts 10.0s -> 9.5s
        let leading = parseLRC.call(withArguments: ["[offset:500]\n[00:10.00]Hello"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(leading?.count, 1)
        XCTAssertEqual((leading?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 9.5, accuracy: 0.001)
        XCTAssertEqual(leading?.first?["text"] as? String, "Hello")

        // Trailing [offset:+1500] applies to preceding lines
        let trailing = parseLRC.call(withArguments: ["[00:10.00]First\n[00:20.00]Second\n[offset:+1500]"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(trailing?.count, 2)
        XCTAssertEqual((trailing?[0]["time"] as? NSNumber)?.doubleValue ?? -1, 8.5, accuracy: 0.001)
        XCTAssertEqual((trailing?[1]["time"] as? NSNumber)?.doubleValue ?? -1, 18.5, accuracy: 0.001)

        // Negative [offset:-500] shifts 10.0s -> 10.5s
        let negative = parseLRC.call(withArguments: ["[offset:-500]\n[00:10.00]Later"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(negative?.count, 1)
        XCTAssertEqual((negative?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 10.5, accuracy: 0.001)

        // Positive offset clamps at 0.0s
        let clamped = parseLRC.call(withArguments: ["[offset:5000]\n[00:02.00]Early"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(clamped?.count, 1)
        XCTAssertEqual((clamped?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 0.0, accuracy: 0.001)

        // Enhanced LRC inline word tags stripped cleanly
        let enhanced = parseLRC.call(withArguments: [
            "[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:12.00]Hel<00:12.250>lo <00:12:50>there"
        ])?.toArray() as? [[String: Any]]
        XCTAssertEqual(enhanced?.count, 2)
        XCTAssertEqual(enhanced?[0]["text"] as? String, "Hello world")
        XCTAssertEqual(enhanced?[1]["text"] as? String, "Hello there")
        #endif
    }
}
