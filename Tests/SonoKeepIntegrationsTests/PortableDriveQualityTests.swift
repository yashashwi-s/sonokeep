import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// What ends up on a player, a card or a car stick: how good it sounds, and that nothing else is left there.
final class PortableDriveQualityTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_drive_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Sound

    func testAACHasTheChosenBitrate() async throws {
        let source = folder.appendingPathComponent("noise.wav")
        var random = SystemRandomNumberGenerator()
        try writeWAV(to: source, sampleRate: 44_100, bits: 16, seconds: 10) { _ in Double.random(in: -0.4...0.4, using: &random) }
        for kbps in [256, 320] {
            let file = try await synced(song(source, rate: 44_100, bits: 16, seconds: 10), rule: .transcodeLosslessToAAC(bitrateKbps: kbps))
            let bytes = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            XCTAssertGreaterThan(Double(bytes) * 8 / 10 / 1000, Double(kbps) * 0.9, "Asked for \(kbps) kbps")
        }
    }

    func testHiResIsConvertedCleanly() async throws {
        // 24 kHz can't be heard, and at 44.1 kHz it can't be stored. A coarse conversion folds it back to 20.1 kHz.
        let ultrasonic = folder.appendingPathComponent("ultrasonic.wav")
        try writeWAV(to: ultrasonic, sampleRate: 96_000, bits: 24, seconds: 3) { 0.7 * sin(2 * .pi * 24_000 * $0) }
        let treble = folder.appendingPathComponent("treble.wav")
        try writeWAV(to: treble, sampleRate: 96_000, bits: 24, seconds: 3) { 0.7 * sin(2 * .pi * 20_000 * $0) }
        let preset = ConversionPreset(id: "t", name: "t", targetFormat: .alac, targetSampleRate: 44_100)

        for (name, source) in [("ultrasonic", ultrasonic), ("treble", treble)] {
            let track = song(source, rate: 96_000, bits: 24, seconds: 3)
            let onDrive = try await synced(track, rule: .transcodeHiResToALAC16_44)
            let converted = folder.appendingPathComponent("\(name)-converted.m4a")
            _ = try await FormatConverter.convert(track: track, outputURL: converted, preset: preset)
            for file in [onDrive, converted] {
                let level = try levelInDecibels(of: file)
                if name == "ultrasonic" {
                    XCTAssertLessThan(level, -85, "\(file.lastPathComponent): the inaudible tone came back as an audible one")
                } else {
                    XCTAssertEqual(level, 20 * log10(0.7 / 2.0.squareRoot()), accuracy: 0.2, "\(file.lastPathComponent): 20 kHz lost level")
                }
            }
            XCTAssertEqual(try AVAudioFile(forReading: converted).length, 132_300, "\(name) must keep its length")
        }
    }

    func testSamplesThatNeedNoChangeStayExactlyTheSame() async throws {
        let source = folder.appendingPathComponent("cd.wav")
        try writeWAV(to: source, sampleRate: 44_100, bits: 16, seconds: 1) { 0.3 * sin(2 * .pi * 997 * $0) }
        let original = try samples(of: source)
        let copy = folder.appendingPathComponent("cd.m4a")
        _ = try await FormatConverter.convert(
            track: song(source, rate: 44_100, bits: 16, seconds: 1), outputURL: copy,
            preset: ConversionPreset(id: "t", name: "t", targetFormat: .alac)
        )
        XCTAssertEqual(try samples(of: copy), original)
    }

    // MARK: - Nothing extra on the drive

    func testNoHiddenTwinsOnAFAT32Drive() async throws {
        let image = folder.appendingPathComponent("card.dmg").path
        let mount = folder.appendingPathComponent("card", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try XCTSkipUnless(
            hdiutil(["create", "-quiet", "-size", "40m", "-fs", "MS-DOS FAT32", "-volname", "SKTEST", "-layout", "MBRSPUD", image])
                && hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image]),
            "No FAT32 test disk on this Mac"
        )
        defer { _ = hdiutil(["detach", "-quiet", "-force", mount.path]) }

        var songs: [Track] = []
        for index in 1...3 {
            let source = folder.appendingPathComponent("\(index).wav")
            try writeWAV(to: source, sampleRate: 44_100, bits: 16, seconds: 0.3) { 0.3 * sin(2 * .pi * 440 * $0) }
            try Data("https://example.com".utf8).withUnsafeBytes {
                guard setxattr(source.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0) == 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            songs.append(song(source, title: "Song \(index)", number: index, rate: 44_100, bits: 16, seconds: 0.3))
        }
        try picture().write(to: folder.appendingPathComponent("cover.jpg"))

        let engine = PortableFolderSyncEngine()
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: mount)
        for rule in [PortableTranscodeRule.keepOriginal, .transcodeLosslessToAAC(bitrateKbps: 256)] {
            profile.transcodeRule = rule
            let plan = engine.planSync(
                profile: profile, tracks: songs, playlists: [.init(name: "Mix", trackIDs: songs.map(\.id))], destinationURL: mount
            )
            let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: mount)
            XCTAssertEqual(report.failedCount, 0, report.warnings.joined(separator: "\n"))
            let names = try FileManager.default.subpathsOfDirectory(atPath: mount.path)
            XCTAssertTrue(names.contains("Music/Artist/Album/cover.jpg"), "\(names)")
            XCTAssertTrue(names.contains("Playlists/Mix.m3u8"), "\(names)")
            XCTAssertEqual(names.filter { ($0 as NSString).lastPathComponent.hasPrefix("._") && !$0.hasPrefix(".") }, [])
            XCTAssertEqual(names.filter { $0.contains(".sksync.") || $0.contains(".skpl.") }, [])
        }
    }

    func testFilesNamedLikeATwinAreKeptOnAMacDrive() throws {
        let twin = folder.appendingPathComponent("._Song.flac")
        try Data("made by someone".utf8).write(to: twin)
        let cleaner = CompanionFileCleaner(destination: folder)
        XCTAssertFalse(cleaner.isNeeded)
        cleaner.removeCompanion(of: folder.appendingPathComponent("Song.flac"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: twin.path))
    }

    // MARK: - Planning

    func testALibraryBuiltAgainDoesNotCopyEverythingAgain() async throws {
        let source = folder.appendingPathComponent("a.wav")
        try writeWAV(to: source, sampleRate: 44_100, bits: 16, seconds: 0.2) { 0.3 * sin(2 * .pi * 440 * $0) }
        let drive = folder.appendingPathComponent("drive", isDirectory: true)
        let engine = PortableFolderSyncEngine()
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.pruneRemovedSonoKeepFiles = true
        var track = song(source, rate: 44_100, bits: 16, seconds: 0.2)
        _ = try await engine.executeSync(
            plan: engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive), profile: profile, destinationURL: drive
        )

        track.id = UUID()
        let again = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        XCTAssertEqual([again.skipCount, again.copyCount, again.removeCount], [1, 0, 0])
        _ = try await engine.executeSync(plan: again, profile: profile, destinationURL: drive)

        // The file still belongs to the song, so a new title moves it instead of leaving the old one behind.
        track.title = "Renamed"
        let renamed = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        _ = try await engine.executeSync(plan: renamed, profile: profile, destinationURL: drive)
        let songs = try FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("Music/Artist/Album").path)
        XCTAssertEqual(songs.filter { $0.hasSuffix(".wav") }, ["01 Renamed.wav"])
    }

    func testPlaylistsPointToTheirSongs() {
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "Music/A/B/1.flac", fromFolder: "Playlists"), "../Music/A/B/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "MUSIC/A/B/1.flac", fromFolder: "MUSIC"), "A/B/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "Music/A/1.flac", fromFolder: "Music/Lists"), "../A/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "A/1.flac", fromFolder: "Lists/Mine"), "../../A/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "A/1.flac", fromFolder: ""), "A/1.flac")
        // A line that starts with "#" is a comment in a playlist
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "#1 Hits/1.flac", fromFolder: ""), "./#1 Hits/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "#\u{FE0F}\u{20E3} Hits/1.flac", fromFolder: ""), "./#\u{FE0F}\u{20E3} Hits/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "MUSIC/#1 Hits/1.flac", fromFolder: "MUSIC"), "./#1 Hits/1.flac")
        XCTAssertEqual(PortableFolderSyncEngine.path(to: "Music/#1 Hits/1.flac", fromFolder: "Playlists"), "../Music/#1 Hits/1.flac")
    }

    func testDriveNamesAreReadAsWords() {
        let kinds: [(String, PortableDeviceKind)] = [
            ("Samsung SSD", .usbDrive), ("Oscar", .usbDrive), ("Autumn", .usbDrive), ("SD Card", .sdCard), ("MicroSD 256", .sdCard),
            ("CAR", .carDrive), ("My Car USB", .carDrive), ("Rockbox", .rockboxIPod)
        ]
        for (name, kind) in kinds {
            XCTAssertEqual(PortableFolderSyncEngine.detectSuggestedDeviceKind(at: URL(fileURLWithPath: "/Volumes/\(name)")), kind, name)
        }
    }

    // MARK: - Helpers

    private func song(
        _ file: URL, title: String = "Song", number: Int = 1, rate: Int, bits: Int, seconds: Double
    ) -> Track {
        Track(
            filePath: file.path, format: .wav, sampleRate: rate, bitDepth: bits, durationSeconds: seconds, isLossless: true,
            title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"], trackNumber: number
        )
    }

    private func synced(_ track: Track, rule: PortableTranscodeRule) async throws -> URL {
        let drive = folder.appendingPathComponent("drive-\(UUID().uuidString)", isDirectory: true)
        var profile = PortableSyncProfile.defaultProfile(for: .usbDrive, destinationURL: drive)
        profile.transcodeRule = rule
        let engine = PortableFolderSyncEngine()
        let plan = engine.planSync(profile: profile, tracks: [track], playlists: [], destinationURL: drive)
        let report = try await engine.executeSync(plan: plan, profile: profile, destinationURL: drive)
        XCTAssertEqual(report.transcodedCount, 1, report.warnings.joined(separator: "\n"))
        return drive.appendingPathComponent(try XCTUnwrap(plan.trackRelativePathsByID[track.id]))
    }

    private func writeWAV(to url: URL, sampleRate: Double, bits: Int, seconds: Double, _ value: (Double) -> Double) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = AVAudioFrameCount(sampleRate * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        for frame in 0..<Int(count) {
            let sample = Float(value(Double(frame) / sampleRate))
            buffer.floatChannelData![0][frame] = sample
            buffer.floatChannelData![1][frame] = sample
        }
        try file.write(from: buffer)
    }

    private func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// The loudness of the middle of a file, away from the edges where a tone starts and stops.
    private func levelInDecibels(of url: URL) throws -> Double {
        let all = try samples(of: url)
        let middle = all.dropFirst(all.count / 4).prefix(all.count / 2)
        let power = middle.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(middle.count)
        return 10 * log10(power + 1e-20)
    }

    private func picture() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
