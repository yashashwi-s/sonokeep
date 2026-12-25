import Foundation
import Network
import XCTest
@testable import SonoKeepSync

/// Pairing with codes that are wrong, old, used twice and by two phones, clocks that jump, and messages that are lost or
/// come again. `SONOKEEP_SYNC_ROUNDS` sets the number of rounds, `SONOKEEP_SYNC_SEED` the first one.
final class RandomPairingTests: XCTestCase {
    func testAKeyIsOnlyGivenForTheRightCodeAndOnce() throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(UInt64.init) ?? 40
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + rounds) {
            var dice = Dice(state: seed &* 7919)
            let macKeys = InMemorySyncPSKStore(), manager = SyncPairingManager(pskStore: macKeys)
            let phones = [InMemorySyncPSKStore(), InMemorySyncPSKStore()]
            var now = Date(timeIntervalSince1970: 1_790_000_000)
            var codes = ["000000"], expiry = Date.distantPast, isUsed = true, wrongTries = 0
            var sent: [(SyncPairInitMessage, String)] = []

            for _ in 0..<40 {
                switch dice.below(10) {
                case 0, 1:
                    let session = manager.beginPairingSession(now: now, ttlSeconds: 180)
                    XCTAssertNotNil(manager.currentEphemeralPairingPSK(now: now), "seed \(seed)")
                    codes.append(session.code)
                    (expiry, isUsed, wrongTries) = (session.expiresAt, false, 0)
                case 2: now += Double(dice.below(100))
                case 3: now += Double(dice.below(40_000) - 20_000)
                case 4:
                    let who = dice.below(2)
                    try macKeys.deletePSK(forPeerID: "phone\(who)")
                    XCTAssertFalse(try macKeys.allCredentials().contains { $0.identity == "phone\(who)" }, "seed \(seed)")
                default:
                    let who = dice.below(2)
                    let code = dice.chance(60) ? codes.last! : codes[dice.below(codes.count)]
                    let handshake = SyncPairingManager.ClientHandshake(
                        sixDigitCode: dice.chance(20) ? " \(code)\n" : code, clientPeerID: "phone\(who)",
                        clientDisplayName: "Phone", clientDeviceModel: "iPhone"
                    )
                    var message = handshake.makePairInitMessage(), usedCode = code
                    var isDamaged = false
                    if dice.chance(20), !sent.isEmpty {
                        (message, usedCode) = sent[dice.below(sent.count)] // The same message again.
                    } else if dice.chance(20) {
                        isDamaged = true
                        message = SyncPairInitMessage(
                            clientPeerID: dice.chance(50) ? "phone\(1 - who)" : message.clientPeerID, clientDisplayName: "",
                            clientDeviceModel: "", clientEphemeralPublicKey: message.clientEphemeralPublicKey,
                            clientNonce: message.clientNonce, codeProof: dice.chance(50) ? message.codeProof.dropLast() : Data()
                        )
                    } else {
                        sent.append((message, code))
                    }
                    let before = try macKeys.allCredentials()
                    let isRight = usedCode == codes.last! && !isDamaged && !isUsed && now <= expiry && wrongTries < 5
                    do {
                        let (answer, result) = try manager.handlePairInit(
                            message, serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac", syncPort: 1, now: now
                        )
                        XCTAssertTrue(isRight, "seed \(seed): a key for a code that is wrong, old or used")
                        isUsed = true
                        XCTAssertEqual(try macKeys.loadPSK(forPeerID: message.clientPeerID), result.persistentPSK, "seed \(seed)")
                        if message == handshake.makePairInitMessage(), dice.chance(70) {
                            let key = try handshake.complete(with: answer, pskStore: phones[who]).persistentPSK
                            XCTAssertEqual(key, result.persistentPSK, "seed \(seed)")
                            XCTAssertEqual(try phones[who].loadPSK(forPeerID: "mac"), key, "seed \(seed)")
                        } else {
                            // Another phone cannot use an answer that is not for it.
                            let known = try phones[1 - who].loadPSK(forPeerID: "mac")
                            let other = SyncPairingManager.ClientHandshake(
                                sixDigitCode: code, clientPeerID: "phone\(1 - who)", clientDisplayName: "", clientDeviceModel: ""
                            )
                            XCTAssertThrowsError(try other.complete(with: answer, pskStore: phones[1 - who]), "seed \(seed)")
                            XCTAssertEqual(try phones[1 - who].loadPSK(forPeerID: "mac"), known, "seed \(seed)")
                        }
                    } catch is SyncPairingError {
                        XCTAssertFalse(isRight, "seed \(seed): the right code was refused")
                        XCTAssertEqual(try macKeys.allCredentials(), before, "seed \(seed)")
                        if !isUsed, now <= expiry { wrongTries += 1 } else { isUsed = true }
                    }
                }
            }
        }
    }

    /// "New Code" clicked twice left the first window open for good. It went on under the same name in the network, and a
    /// phone that found it could not pair with any later code.
    func testTwoNewCodesAtOnceLeaveOneWindowOpen() async throws {
        let server = SyncServerListener(handler: SilentMac(), pskStore: InMemorySyncPSKStore())
        _ = try await server.startSyncListener(advertiseBonjour: false)
        async let one = server.startPairingWindow()
        async let two = server.startPairingWindow()
        let windows = try await [one, two]
        let active = await server.pairingManager.activeSessionSnapshot()?.sessionID
        let current = try XCTUnwrap(windows.first { $0.session.sessionID == active })
        let old = try XCTUnwrap(windows.first { $0.session.sessionID != active })
        let port = await server.pairingPort
        XCTAssertEqual(port, current.pairingPort)
        XCTAssertTrue(Self.isListening(current.pairingPort))
        for _ in 0..<40 where Self.isListening(old.pairingPort) { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(Self.isListening(old.pairingPort), "the first window is still open")

        let phone = InMemorySyncPSKStore()
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: current.pairingPort)))
        _ = try await SyncClientSession.pair(
            with: endpoint, sixDigitCode: current.session.code, clientPeerID: "phone", clientDisplayName: "Phone",
            clientDeviceModel: "iPhone", pskStore: phone
        )
        XCTAssertNotNil(try phone.loadPSK(forPeerID: "mac"))
        await server.stopAll()
    }

    /// Whether a program answers at this port of this computer.
    private static func isListening(_ port: UInt16) -> Bool {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(handle) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}

private struct Dice {
    var state: UInt64
    mutating func below(_ n: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(n))
    }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
}

private struct SilentMac: SyncServerHandler {
    let serverPeerID = "mac", serverDisplayName = "Mac", serverDeviceModel = "Mac"
    private var nothing: SyncErrorMessage { SyncErrorMessage(code: .internalError, message: "") }
    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage { hello }
    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw nothing }
    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw nothing }
    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage { throw nothing }
    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage { throw nothing }
    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage { throw nothing }
    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage { throw nothing }
}
