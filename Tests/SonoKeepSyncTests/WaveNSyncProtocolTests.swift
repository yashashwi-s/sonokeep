import Foundation
import Network
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepSync

private actor PaginatedSidecarMockHandler: SyncServerHandler {
    let serverPeerID = "mac-waven-test"
    let serverDisplayName = "WaveN Test Mac"
    let serverDeviceModel = "Mac15,10"

    var serverBundle: SKS3SidecarBundle
    var observedSidecarPeers: [String] = []
    var receivedUploadPlayEventsCount: Int = 0

    init(serverBundle: SKS3SidecarBundle) {
        self.serverBundle = serverBundle
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: SyncScopeConfiguration(syncEntireLibrary: true))
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(entries: [], latestSeq: 0, hasMore: false)
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 0)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        throw SyncErrorMessage(code: .fileNotFound, message: "Not used")
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "Not used")
    }

    func handleSidecarSync(_ bundle: SKS3SidecarBundle, fromPeerID: String) async throws -> SKS3SidecarBundle {
        observedSidecarPeers.append(fromPeerID)
        receivedUploadPlayEventsCount += bundle.playEvents.count
        serverBundle = SidecarMergeEngine.merge(local: serverBundle, incoming: bundle)
        serverBundle.originDeviceID = serverPeerID
        return serverBundle
    }
}

final class WaveNSyncProtocolTests: XCTestCase {

    func testWaveNSyncMessageTypeRawValuesAndFrameRoundTrip() throws {
        XCTAssertEqual(SyncMessageType.studioLinkControl.rawValue, 0x50)
        XCTAssertEqual(SyncMessageType.studioLinkMeters.rawValue, 0x51)
        XCTAssertEqual(SyncMessageType.studioLinkHandoff.rawValue, 0x52)
        XCTAssertEqual(SyncMessageType.sidecarSync.rawValue, 0x53)

        let cmd = StudioLinkControlCommand(action: .setVolume, doubleValue: 0.72)
        let cmdFrame = try SyncFrame.json(msgType: .studioLinkControl, streamID: 7, body: cmd)
        XCTAssertEqual(cmdFrame.header.msgType, .studioLinkControl)
        XCTAssertEqual(try cmdFrame.decodeJSON(StudioLinkControlCommand.self), cmd)

        let meters = StudioLinkMeterPayload(
            leftRMSdBFS: -18.0,
            rightRMSdBFS: -17.5,
            sampleRateHz: 48_000,
            bitDepth: 24,
            outputDeviceName: "Built-in Output",
            isBitPerfect: false,
            trackTitle: "Blue in Green",
            isPlaying: true,
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        let meterFrame = try SyncFrame.json(msgType: .studioLinkMeters, streamID: 8, body: meters)
        XCTAssertEqual(meterFrame.header.msgType, .studioLinkMeters)
        XCTAssertEqual(try meterFrame.decodeJSON(StudioLinkMeterPayload.self), meters)

        let handoff = StudioLinkHandoffPayload(
            originDeviceName: "iPhone 16 Pro",
            queueTrackIDs: [UUID()],
            currentIndex: 0,
            positionSeconds: 33.5,
            isPlaying: true,
            capturedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        let handoffFrame = try SyncFrame.json(msgType: .studioLinkHandoff, streamID: 9, body: handoff)
        XCTAssertEqual(try handoffFrame.decodeJSON(StudioLinkHandoffPayload.self), handoff)

        let bundle = SKS3SidecarBundle(
            originDeviceID: "mac-studio",
            marginalia: [
                TrackMarginalia(
                    trackID: UUID(),
                    timestampSeconds: 12.0,
                    note: "Tape hiss fades in",
                    category: .mastering,
                    createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                    updatedAt: Date(timeIntervalSince1970: 1_750_000_000)
                )
            ]
        )
        let sidecarFrame = try SyncFrame.json(msgType: .sidecarSync, streamID: 10, body: bundle)
        XCTAssertEqual(try sidecarFrame.decodeJSON(SKS3SidecarBundle.self), bundle)
    }

    func testStudioLinkControlAckEncodingDecodingAndLegacyEmptyFallback() throws {
        let trackID = UUID()

        // 1) Legacy empty payload -> default StudioLinkControlAck(accepted: true)
        let emptyControlFrame = try SyncFrame(msgType: .studioLinkMeters, payload: Data())
        let emptyAck = try SyncClientSession.decodeStudioLinkControlAck(from: emptyControlFrame)
        XCTAssertEqual(emptyAck, StudioLinkControlAck(accepted: true))

        // 2) Direct StudioLinkControlAck frame round-trip
        let rejected = StudioLinkControlAck(accepted: false, errorMessage: "Output DAC unavailable", activeTrackID: trackID)
        let directFrame = try SyncFrame.json(msgType: .studioLinkControl, body: rejected)
        XCTAssertEqual(try SyncClientSession.decodeStudioLinkControlAck(from: directFrame), rejected)

        // 3) Embedded controlAck inside StudioLinkMeterPayload & StudioLinkHandoffPayload
        let meterWithAck = StudioLinkMeterPayload(
            outputDeviceName: "Chord Hugo 2",
            availableOutputs: [StudioLinkOutputDevice(uid: "hugo2", name: "Chord Hugo 2", isActive: true)],
            currentOutputUID: "hugo2",
            isEQBypassed: true,
            volumeLinear: 0.65,
            controlAck: StudioLinkControlAck(accepted: true, errorMessage: nil, activeTrackID: trackID)
        )
        let meterAckFrame = try SyncFrame.json(msgType: .studioLinkMeters, body: meterWithAck)
        XCTAssertEqual(try SyncClientSession.decodeStudioLinkControlAck(from: meterAckFrame), meterWithAck.controlAck)

        let handoffRejected = StudioLinkHandoffPayload(
            originDeviceName: "Mac Studio",
            queueTrackIDs: [],
            currentIndex: 0,
            positionSeconds: 0,
            isPlaying: false,
            controlAck: StudioLinkControlAck(accepted: false, errorMessage: "No matching tracks in library")
        )
        let handoffFrame = try SyncFrame.json(msgType: .studioLinkHandoff, body: handoffRejected)
        XCTAssertEqual(try SyncClientSession.decodeStudioLinkControlAck(from: handoffFrame), handoffRejected.controlAck)

        // 4) Arbitrary unrelated JSON objects MUST NEVER decode as implicit accepted: true
        let arbitraryDenied = try SyncFrame(msgType: .studioLinkMeters, payload: Data("{\"error\":\"denied\"}".utf8))
        let deniedAck = try SyncClientSession.decodeStudioLinkControlAck(from: arbitraryDenied)
        XCTAssertFalse(deniedAck.accepted)
        XCTAssertEqual(deniedAck.errorMessage, "Invalid Studio Link response.")

        let arbitraryUnrelated = try SyncFrame(msgType: .studioLinkControl, payload: Data("{\"status\":\"unknown\"}".utf8))
        let unrelatedAck = try SyncClientSession.decodeStudioLinkControlAck(from: arbitraryUnrelated)
        XCTAssertFalse(unrelatedAck.accepted)

        let nonObjectJSON = try SyncFrame(msgType: .studioLinkMeters, payload: Data("[1,2,3]".utf8))
        let arrayAck = try SyncClientSession.decodeStudioLinkControlAck(from: nonObjectJSON)
        XCTAssertFalse(arrayAck.accepted)
    }

    func testTLSPSKPeerBindingHelpersAndSpoofingRejection() throws {
        let pskA = SyncPairingManager.generateRandomBytes(count: 32)
        let pskB = SyncPairingManager.generateRandomBytes(count: 32)
        let channelSecret = SyncPairingManager.generateRandomBytes(count: 32)
        let creds = [
            SyncPSKCredential(identity: "iphone-a", psk: pskA),
            SyncPSKCredential(identity: "ipad-b", psk: pskB)
        ]

        let validProofA = SyncTLSConfiguration.computePeerBindingProof(psk: pskA, peerID: "iphone-a", channelSecret: channelSecret)
        XCTAssertEqual(
            SyncTLSConfiguration.verifyPeerBindingProof(validProofA, claimedPeerID: "iphone-a", channelSecret: channelSecret, credentials: creds),
            "iphone-a"
        )
        // Wrong claimed peer ID (Peer A attempting to impersonate Peer B) -> MUST fail
        XCTAssertNil(
            SyncTLSConfiguration.verifyPeerBindingProof(validProofA, claimedPeerID: "ipad-b", channelSecret: channelSecret, credentials: creds)
        )
        // Proof computed with Peer A's PSK for claimed "ipad-b" -> MUST fail
        let forgedForB = SyncTLSConfiguration.computePeerBindingProof(psk: pskA, peerID: "ipad-b", channelSecret: channelSecret)
        XCTAssertNil(
            SyncTLSConfiguration.verifyPeerBindingProof(forgedForB, claimedPeerID: "ipad-b", channelSecret: channelSecret, credentials: creds)
        )
        // Different channel binding secret -> MUST fail
        let otherSecret = SyncPairingManager.generateRandomBytes(count: 32)
        XCTAssertNil(
            SyncTLSConfiguration.verifyPeerBindingProof(validProofA, claimedPeerID: "iphone-a", channelSecret: otherSecret, credentials: creds)
        )

        // Payload peer ID validation strictly rejects mismatched peer IDs
        XCTAssertNoThrow(try SyncTLSConfiguration.validatePayloadPeerID(nil, against: "iphone-a"))
        XCTAssertNoThrow(try SyncTLSConfiguration.validatePayloadPeerID("", against: "iphone-a"))
        XCTAssertNoThrow(try SyncTLSConfiguration.validatePayloadPeerID("iphone-a", against: "iphone-a"))
        XCTAssertThrowsError(try SyncTLSConfiguration.validatePayloadPeerID("ipad-b", against: "iphone-a")) { err in
            XCTAssertEqual((err as? SyncErrorMessage)?.code, .unauthorized)
        }
    }

    func testPaginatedSidecarResponseRoundTripAndPeerSpoofingBlockedOverLoopback() async throws {
        let trackID = UUID()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        let serverEvents = (0..<60).map { (i: Int) -> PlayEventRecord in
            PlayEventRecord(
                id: Int64(i + 1),
                trackID: trackID,
                playedAt: baseDate.addingTimeInterval(Double(i * 60)),
                durationSeconds: 180.0,
                completed: true
            )
        }
        let serverNote = TrackMarginalia(
            trackID: trackID,
            timestampSeconds: 42.0,
            note: "Server mastering note",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        let clientEvents = (60..<85).map { (i: Int) -> PlayEventRecord in
            PlayEventRecord(
                id: Int64(i + 1),
                trackID: trackID,
                playedAt: baseDate.addingTimeInterval(Double(i * 60)),
                durationSeconds: 200.0,
                completed: true
            )
        }

        let handler = PaginatedSidecarMockHandler(
            serverBundle: SKS3SidecarBundle(
                originDeviceID: "mac-waven-test",
                playEvents: serverEvents,
                marginalia: [serverNote]
            )
        )

        let macStore = InMemorySyncPSKStore()
        let pskA = SyncPairingManager.generateRandomBytes(count: 32)
        let pskB = SyncPairingManager.generateRandomBytes(count: 32)
        try macStore.savePSK(pskA, forPeerID: "iphone-a")
        try macStore.savePSK(pskB, forPeerID: "ipad-b")

        let phoneStoreA = InMemorySyncPSKStore(initial: ["mac-waven-test": pskA])

        // Small page cap (1,536 B) forces > 1 upload page AND > 1 response page via requestedResponsePageIndex
        let server = SyncServerListener(handler: handler, pskStore: macStore, maxSidecarResponsePageBytes: 1_536)
        defer { Task { await server.stopAll() } }
        let port = try await server.startSyncListener(advertiseBonjour: false)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        // 1) Spoofing test: Peer A tries to claim "ipad-b" in hello -> rejected with .unauthorized
        let spoofer = SyncClientSession(endpoint: endpoint, serverPeerID: "mac-waven-test", clientPeerID: "iphone-a", pskStore: phoneStoreA)
        try await spoofer.connect(timeoutSeconds: 5.0)
        do {
            _ = try await spoofer.hello(SyncHelloMessage(peerID: "ipad-b", displayName: "Spoof", deviceModel: "iPhone"))
            XCTFail("Expected spoofed hello peerID to be rejected")
        } catch SyncTransferError.remoteError(let err) {
            XCTAssertEqual(err.code, .unauthorized)
        }
        await spoofer.disconnect()

        // 2) Legitimate Peer A authenticates and completes multi-page upload + multi-page response download
        let clientA = SyncClientSession(endpoint: endpoint, serverPeerID: "mac-waven-test", clientPeerID: "iphone-a", pskStore: phoneStoreA)
        try await clientA.connect(timeoutSeconds: 5.0)
        defer { Task { await clientA.disconnect() } }

        _ = try await clientA.hello(SyncHelloMessage(peerID: "iphone-a", displayName: "iPhone A", deviceModel: "iPhone17,1"))

        // Spoofing originDeviceID in sidecarSync after authenticating as iphone-a MUST fail with .unauthorized
        do {
            _ = try await clientA.syncSidecarBundle(SKS3SidecarBundle(originDeviceID: "ipad-b"))
            XCTFail("Expected spoofed sidecarSync originDeviceID to be rejected")
        } catch SyncTransferError.remoteError(let err) {
            XCTAssertEqual(err.code, .unauthorized)
        }

        // Default StudioLink control/handoff hooks return accepted: false (never implicit accepted: true)
        let controlAck = try await clientA.sendStudioLinkControlAck(StudioLinkControlCommand(action: .play))
        XCTAssertFalse(controlAck.accepted)
        let handoffAck = try await clientA.sendStudioLinkHandoffAck(StudioLinkHandoffPayload(originDeviceName: "iPhone A"))
        XCTAssertFalse(handoffAck.accepted)

        // Full multi-page sidecar round-trip (upload > 1 page, server response > 1 page)
        let mergedFromServer = try await clientA.syncSidecarBundlePaginated(
            SKS3SidecarBundle(originDeviceID: "iphone-a", playEvents: clientEvents),
            maxEncodedBytes: 1_536
        )
        XCTAssertEqual(mergedFromServer.playEvents.count, 85, "All 60 server + 25 client play events must survive multi-page round-trip")
        XCTAssertEqual(mergedFromServer.marginalia.map(\.id), [serverNote.id])
        let observedPeers = await handler.observedSidecarPeers
        XCTAssertTrue(observedPeers.allSatisfy { $0 == "iphone-a" })

        // 3) Direct post-connect sidecar/StudioLink call without explicit hello() (iOS StudioLink / on-demand sidecar flow)
        let directClient = SyncClientSession(endpoint: endpoint, serverPeerID: "mac-waven-test", clientPeerID: "iphone-a", pskStore: phoneStoreA)
        try await directClient.connect(timeoutSeconds: 5.0)
        defer { Task { await directClient.disconnect() } }
        let directMeters = try await directClient.requestStudioLinkMeters()
        XCTAssertFalse(directMeters.isPlaying)
        let directSidecar = try await directClient.syncSidecarBundlePaginated(
            SKS3SidecarBundle(originDeviceID: "iphone-a"),
            maxEncodedBytes: 1_536
        )
        XCTAssertEqual(directSidecar.playEvents.count, 85)
    }
}
