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
            "flac", "alac", "mp3", "aac", "m4a", "wav", "wave", "aiff", "aif", "aifc",
            "dsf", "dff", "ogg", "oga", "opus", "wv", "ape"
        ]
        // Other endings of formats that play in both builds: songs with them were left out here without a word.
        for ext in ["wave", "aifc", "oga"] {
            XCTAssertTrue(AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: true), ext)
        }

        #if MAC_APP_STORE
        XCTAssertTrue(AppDistribution.isMacAppStore)
        XCTAssertEqual(AudioFormat.supportedExtensions, masExtensions)
        XCTAssertFalse(AudioFormat.supportedExtensions.contains("wma"))
        #else
        XCTAssertFalse(AppDistribution.isMacAppStore)
        for ext in masExtensions {
            XCTAssertTrue(AudioFormat.supportedExtensions.contains(ext))
        }
        XCTAssertTrue(AudioFormat.supportedExtensions.contains("wma"))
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
        XCTAssertTrue(report.contains("Distribution: Mac App Store (13 native formats)"))
        XCTAssertFalse(report.contains("FFmpeg Configured:"))
        #else
        XCTAssertTrue(report.contains("FFmpeg Configured:"))
        #endif
    }

    /// App Review refuses other phone platforms by name and pages that only announce something (2.3.10 and 2.1).
    func testNoTextNamesAnotherPhonePlatformOrPromisesSomethingForLater() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for catalog in ["Sources/SonoKeepApp/Resources/Localizable.xcstrings", "iOS/Sources/Resources/Localizable.xcstrings"] {
            let texts = try String(contentsOf: root.appendingPathComponent(catalog), encoding: .utf8)
            for words in ["Android", "coming soon"] {
                XCTAssertNil(texts.range(of: words, options: .caseInsensitive), "\(words) in \(catalog)")
            }
        }
    }

    /// "Check Another Server" in Settings is for servers at home. They answer at http://192.168.…, which macOS refused in Apple's
    /// words about a "security policy" that nobody can change. The iPhone app has the same key.
    func testServersOnTheLocalNetworkMayBeAskedWithoutEncryption() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/package-app.sh"), encoding: .utf8)
        let start = try XCTUnwrap(script.range(of: "<key>NSAppTransportSecurity</key>"))
        let end = try XCTUnwrap(script.range(of: "<key>NSAppleScriptEnabled</key>"))
        let transport = script[start.upperBound..<end.lowerBound]
        XCTAssertNotNil(transport.range(of: #"<key>NSAllowsLocalNetworking</key>\s*<true/>"#, options: .regularExpression))
        XCTAssertNil(transport.range(of: "NSAllowsArbitraryLoads"), "Everything else stays encrypted")
    }

    /// macOS ends an app that opens the Music library without this text, and the text is what people read before they allow it.
    func testMusicLibraryPermissionTextIsPackagedInEveryLanguage() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/package-app.sh"), encoding: .utf8)
        let data = try Data(contentsOf: root.appendingPathComponent("Packaging/InfoPlist.xcstrings"))
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        for key in ["NSAppleMusicUsageDescription", "NSLocalNetworkUsageDescription"] {
            XCTAssertTrue(script.contains("<key>\(key)</key>"), "\(key) is missing from Info.plist")
            let languages = try XCTUnwrap(strings[key]?["localizations"] as? [String: Any])
            XCTAssertEqual(Set(languages.keys), ["de", "en", "es", "fr", "ja", "ko", "zh-Hans"])
            let english = ((languages["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            XCTAssertTrue(script.contains("<string>\(try XCTUnwrap(english))</string>"), "\(key) says something else in Info.plist")
        }
    }
}
