import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Several CUE tracks can share one audio file. Nothing may treat that file as if each track owned it.
final class SharedAudioFileTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "SharedAudio")
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    private func cueTracks(count: Int, fingerprint: String? = nil) -> [Track] {
        let audio = tempDir.appendingPathComponent("Concert.flac").path
        let sheet = tempDir.appendingPathComponent("Concert.cue").path
        return (1...count).map { number in
            Track(
                filePath: audio,
                audioFingerprint: fingerprint,
                durationSeconds: 60,
                cueSheetPath: sheet,
                cueTrackNumber: number,
                cueStartSeconds: Double(number - 1) * 60,
                cueEndSeconds: Double(number) * 60,
                title: "Part \(number)",
                artists: ["Keith Jarrett"],
                album: "The Concert",
                albumArtists: ["Keith Jarrett"],
                trackNumber: number
            )
        }
    }

    func testOrganizePlanMovesASharedFileOnceAndKeepsItsName() throws {
        let root = tempDir.appendingPathComponent("Library", isDirectory: true)
        let plan = FileOrganizer.previewOrganizePlan(
            tracks: cueTracks(count: 4),
            rootDirectory: root,
            pattern: "%albumartist%/%album%/%track:02d% %title%"
        )
        let item = try XCTUnwrap(plan.first)
        XCTAssertEqual(plan.count, 1)
        // The sheet finds its audio by file name, so only the folder may change.
        XCTAssertEqual(
            item.destinationPath,
            root.standardizedFileURL.appendingPathComponent("Keith Jarrett/The Concert/Concert.flac").path
        )
    }

    func testTracksOfOneImageAreNotFingerprintDuplicates() {
        let fingerprint = "AQADtEmUaEkSRZEG"
        let image = cueTracks(count: 3, fingerprint: fingerprint)
        XCTAssertTrue(DuplicateFinder.findDuplicates(tracks: image, method: .audioFingerprint).isEmpty)

        let copies = [1, 2].map { Track(filePath: "/music/\($0).flac", audioFingerprint: fingerprint, durationSeconds: 60, title: "Same") }
        let groups = DuplicateFinder.findDuplicates(tracks: image + copies, method: .audioFingerprint)
        XCTAssertEqual(groups.map { Set($0.trackIDs) }, [Set(copies.map(\.id))])
    }

    func testSheetBesideTaggedTrackFilesIsNotAnImage() throws {
        let sheetURL = tempDir.appendingPathComponent("Album.cue")
        let names = ["01.wav", "02.wav"]
        for name in names {
            try TestAudioFixtures.writeSineWAV(to: tempDir.appendingPathComponent(name), durationSeconds: 0.2)
        }
        let text = """
        PERFORMER "Sheet Artist"
        TITLE "Sheet Album"
        FILE "01.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
        FILE "02.wav" WAVE
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:00:00
        """
        let sheet = try CueSheetEngine.parse(text: text, sheetPath: sheetURL.path)
        let files = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: sheetURL)
        XCTAssertEqual(files.map(\.lastPathComponent), names)
        XCTAssertFalse(CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: files), "Untagged files still need the sheet")

        var first = try MetadataIO.readTrack(at: files[0]).track
        first.title = "One"
        first.artists = ["File Artist"]
        first.album = "File Album"
        _ = try SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snapshots"))
            .writeTrack(first, policy: .canWriteTags, operationName: "Tag")
        XCTAssertTrue(CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: files))
    }

    func testSheetForOneImageIsNeverTakenForSeparateFiles() throws {
        let audio = tempDir.appendingPathComponent("Image.wav")
        try TestAudioFixtures.writeSineWAV(to: audio, durationSeconds: 0.2)
        var track = try MetadataIO.readTrack(at: audio).track
        track.artists = ["Artist"]
        track.album = "Album"
        _ = try SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snapshots"))
            .writeTrack(track, policy: .canWriteTags, operationName: "Tag")

        let sheet = CueSheet(audioFileName: "Image.wav", tracks: [
            CueTrack(number: 1, title: "One", index01Seconds: 0),
            CueTrack(number: 2, title: "Two", index01Seconds: 0.1)
        ])
        XCTAssertFalse(CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: [audio]))
    }
}
