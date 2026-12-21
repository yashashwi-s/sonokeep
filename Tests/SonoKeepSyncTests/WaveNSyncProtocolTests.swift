import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepSync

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
    }
}
