import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

@MainActor
final class MacAppStoreGatingTests: XCTestCase {
    func testDistributionFlagAndSupportedAudioExtensions() {
        let masExtensions: Set<String> = [
            "flac", "alac", "mp3", "aac", "m4a", "wav", "aiff", "aif", "dsf", "dff"
        ]
        let excludedExtensions: Set<String> = ["ogg", "oga", "opus", "wv", "ape", "wma"]

        #if MAC_APP_STORE
        XCTAssertTrue(AppDistribution.isMacAppStore)
        XCTAssertEqual(AudioFormat.supportedExtensions, masExtensions)
        for ext in excludedExtensions {
            XCTAssertFalse(
                AudioFormat.supportedExtensions.contains(ext),
                "Mac App Store build must exclude external-codec extension .\(ext)"
            )
        }
        #else
        XCTAssertFalse(AppDistribution.isMacAppStore)
        for ext in masExtensions {
            XCTAssertTrue(AudioFormat.supportedExtensions.contains(ext))
        }
        for ext in ["ogg", "opus", "wv", "ape", "wma"] {
            XCTAssertTrue(AudioFormat.supportedExtensions.contains(ext))
        }
        #endif
    }

    func testExternalBinaryLocatorsDisabledInMacAppStoreBuild() throws {
        #if MAC_APP_STORE
        XCTAssertNil(ExternalToolLocator.ffmpegURL)
        XCTAssertNil(ExternalToolLocator.ffprobeURL)
        XCTAssertNil(ExternalToolLocator.fpcalcURL)
        XCTAssertNil(ExternalToolLocator.locate("ffmpeg"))
        XCTAssertNil(ExternalToolLocator.locate("fpcalc"))
        XCTAssertNil(FFmpegPipeDecoder.locateBinary(named: "ffmpeg"))
        XCTAssertNil(FFmpegPipeDecoder.locateBinary(named: "ffprobe"))
        XCTAssertNil(CDRipperService.locateFFmpeg())
        XCTAssertFalse(CDRipperService.isAvailableInCurrentEnvironment)

        let dummyURL = URL(fileURLWithPath: "/tmp/nonexistent-mas-test.ogg")
        XCTAssertThrowsError(try FFmpegPipeDecoder(url: dummyURL)) { error in
            if case SonoKeepError.unsupportedFormat = error {
                // expected
            } else {
                XCTFail("Expected SonoKeepError.unsupportedFormat, got \(error)")
            }
        }
        #else
        XCTAssertFalse(AppDistribution.isMacAppStore)
        #endif
    }

    func testDiscordPresenceRemainsDisconnectedInMacAppStoreBuild() async {
        #if MAC_APP_STORE
        let client = DiscordPresenceClient(isEnabled: true)
        await client.setEnabled(true)
        let didConnect = await client.connect()
        XCTAssertFalse(didConnect)
        let connected = await client.isConnectedToDiscord()
        XCTAssertFalse(connected)

        let sampleTrack = Track(filePath: "/tmp/test.flac", format: .flac, title: "Test", artists: ["Artist"])
        await client.updatePresence(track: sampleTrack, elapsedSeconds: 5.0, isPlaying: true)
        let stillConnected = await client.isConnectedToDiscord()
        XCTAssertFalse(stillConnected)
        await client.clearPresence()
        await client.disconnect()
        #else
        XCTAssertFalse(AppDistribution.isMacAppStore)
        #endif
    }

    func testDiagnosticsReportShowsMacAppStoreDistribution() async {
        let appState = AppState(inMemory: true)
        await appState.ensureBootstrapped()
        let report = DiagnosticsExporter.buildReport(from: appState)

        #if MAC_APP_STORE
        XCTAssertTrue(report.contains("Distribution: Mac App Store (8 native formats)"))
        XCTAssertFalse(report.contains("FFmpeg Configured:"))
        #else
        XCTAssertTrue(report.contains("FFmpeg Configured:"))
        #endif
    }
}
