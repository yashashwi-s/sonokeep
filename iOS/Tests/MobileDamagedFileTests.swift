import Foundation
import Network
import XCTest
import SonoKeepCore
import SonoKeepIntegrations
@testable import SonoKeep

/// Damaged or odd data from outside must never stop or freeze the app.
final class MobileDamagedFileTests: XCTestCase {

    // MARK: - Wi-Fi transfer

    /// Sends one request as raw bytes, closes the sending side and returns the status code of the answer.
    private func status(ofRequest request: Data, port: UInt16) async -> Int {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let answer: Data? = await withCheckedContinuation { continuation in
            connection.start(queue: DispatchQueue(label: "test.damaged.upload"))
            connection.send(content: request, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 12, maximumLength: 4_096) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        let words = String(decoding: answer ?? Data(), as: UTF8.self).split(separator: " ")
        return words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    /// The second part says it is as large as the largest number there is. Added to the first five bytes it overflowed.
    func testAnUploadWithAnImpossiblePartSizeIsRefused() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DamagedUpload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = WiFiBrowserTransferServer(
            stagingDirectory: folder,
            availableBytesProvider: { 2 * 1_073_741_824 },
            onFileReceived: { _, _ in .imported(title: "None", artist: "None") }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        let head = [
            "POST /upload?filename=Odd.flac HTTP/1.1", "Host: 127.0.0.1", "Content-Type: application/octet-stream",
            "X-SonoKeep-PIN: \(info.sessionPIN)", "Transfer-Encoding: chunked", "Connection: close", "", ""
        ].joined(separator: "\r\n")
        for size in ["7fffffffffffffff", "-5", "ffffffffffffffffffff"] {
            let request = Data((head + "5\r\nhello\r\n" + size + "\r\nx").utf8)
            let code = await status(ofRequest: request, port: info.port)
            XCTAssertTrue((400..<600).contains(code), "\(size): \(code)")
        }
        XCTAssertTrue(server.isRunning)
    }

    // MARK: - Equalizer files

    /// Every point is compared with every other one, so a line with 100,000 points kept the page busy for hours.
    func testAnEqualizerLineWithTooManyPointsIsReadAtOnce() {
        let points = (0..<100_000).map { "\(20 + Double($0) * 0.19) 3" }.joined(separator: "; ")
        let start = Date()
        let profile = EqualizerAPOCodec.parse("GraphicEQ: " + points)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertGreaterThan(profile.bands.count, 100)
        XCTAssertLessThanOrEqual(profile.bands.count, 182)
        // The whole line is still covered, up to the treble.
        XCTAssertLessThan(profile.bands.map(\.frequencyHz).min() ?? 0, 21)
        XCTAssertGreaterThan(profile.bands.map(\.frequencyHz).max() ?? 0, 18_000)
        XCTAssertEqual(profile.preampDb, -3, accuracy: 0.001)
    }

    func testAnEqualizerLineWithImpossibleFrequenciesGivesNoBrokenBands() {
        let profile = EqualizerAPOCodec.parse("GraphicEQ: 1e-320 1; 25 -1.2; 1000 2; 1e308 3")
        XCTAssertEqual(profile.bands.count, 2)
        XCTAssertTrue(profile.bands.allSatisfy { $0.q.isFinite && $0.gainDb.isFinite })
    }
}
