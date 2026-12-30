import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// The check of a library for damaged songs: what it calls healthy has to be healthy, and the other way round.
final class IntegrityCheckTruthTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "IntegrityCheck") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func decoded(_ text: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: text, options: .ignoreUnknownCharacters))
    }

    private func check(_ data: Data, _ name: String) throws -> IntegrityCheckStatus {
        try result(data, name).status
    }

    private func result(_ data: Data, _ name: String) throws -> AudioIntegrityResult {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return AudioIntegrityVerifier.verify(track: try MetadataIO.readTrack(at: url).track)
    }

    /// One wrong bit in the sound of an Ogg file was "decoded cleanly".
    func testOneWrongBitInAnOggFileIsFound() throws {
        for (kind, text) in [("ogg", SongFileBytesTests.vorbisSecond), ("opus", UnusualOggTests.opusTone)] {
            var data = try decoded(text)
            XCTAssertEqual(try check(data, "whole.\(kind)"), .verified, kind)
            data[data.count * 2 / 3] ^= 0x10
            XCTAssertEqual(try check(data, "damaged.\(kind)"), .corrupt, kind)
        }
    }

    /// The first bytes of a song that cannot be read, because its drive is gone or it is a folder now, ended the app.
    func testASongThatCannotBeReadDoesNotEndTheApp() throws {
        for (name, format) in [("song.flac", AudioFormat.flac), ("song.wav", .wav), ("song.ogg", .ogg), ("song.dsf", .dsf)] {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try Data("x".utf8).write(to: url.appendingPathComponent("inside"))
            let found = AudioIntegrityVerifier.verify(track: Track(filePath: url.path, format: format))
            XCTAssertEqual(found.status, .corrupt, name)
        }
    }

    /// Healthy songs were called damaged because of what their file begins with.
    func testAnID3TagInFrontOrAnMP4AroundTheSoundIsNoDamage() throws {
        let tag = ID3TagCodec.buildID3v2(from: Track(filePath: "", title: "Title"), artworks: [])
        XCTAssertEqual(try check(tag + decoded(LosslessCodecAccuracyTests.monkeys24), "tagged.ape"), .verified)
        XCTAssertEqual(try check(tag + decoded(LosslessCodecAccuracyTests.loud16), "tagged.wv"), .verified)

        let flac = try decoded(Self.flacInMP4), url = folder.appendingPathComponent("flac.m4a")
        try flac.write(to: url)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.format, .flac)
        guard (try? AVAudioFile(forReading: url)) != nil else { throw XCTSkip("This system does not play FLAC in an MP4") }
        let found = try result(flac, "flac.m4a")
        XCTAssertEqual(found.status, .verified, found.detail)
        XCTAssertEqual(found.decodedDurationSeconds, 0.3, accuracy: 0.1, found.detail)
    }

    /// 0.3 seconds of a tone from ffmpeg: three blocks of 4096 samples and a short one, as every song ends.
    private static let flacInMP4 = """
        AAAAHGZ0eXBpc29tAAACAGlzb21pc28ybXA0MQAAAAhmcmVlAAANQm1kYXT/+MkIAJUV9zbuxkB//h//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H
        //h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH
        //h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+cREQAA
        AFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//
        4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//
        4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZER
        EREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H
        //nAAAAZEREREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAAXEB//4f/+H
        //h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nERERERERAAAA
        XEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//4f/+H//nER
        ERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+cREQAAAFxEREREQH//h//4f/+H//h//5xEREREAAABkRERAf/+H//h//
        4f/+H//nERERERERAAAAXEB//4f/+H//h//4f/+H//nAAAAZEREREREREB//4f/+H//h//4f/+DAp//4yQgBkhWIFhCGQcRAAAAXERERERAf/+H//h//4f/+
        H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+
        H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAX
        ERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h/
        /5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h/
        /4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkRERE
        REREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+
        cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQH//h//4f/+
        H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cREREREREAAABcQ
        H//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h//4f/+cRERE
        REREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//nEREREQAAAGREREB//4f/+H//h/
        /4f/+cREREREREAAABcQH//h//4f/+H//h//4f/+cAAABkREREREREQH//h//4f/+H//h//5xERAAAAXERERERAf/+H//h//4f/+H//g+SD/+MkIApsV+J7w
        4kHERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/
        +H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcRE
        REREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//n
        EREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h
        //4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERER
        ERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wA
        AAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/+H//h//4f/
        +H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xEREREREQAAAFxAf/
        +H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h//5xERERER
        EQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h//4f/+H//h
        //5xEREREREQAAAFxAf/+H//h//4f/+H//h//5wAAAGRERERERERAf/+H//h//4f/+H//nEREAAABcREREREB//4f/+H//h//4f/+cRERERAAAAZEREQH//h
        //4f/+H//h//4LJ2//h5CAMDrakVhq4NtgB/8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAH////////////////gAAAAAAAAAAAAAAAAAAAAAAAAAAAAAf//////
        /////////+AAAAAAAAAAAAAAAAAAAAAAAAAAAAAD////////////////wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP////////////////AAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAB////////////////4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAH////////////////gAAAAAAAAAAAAAAAAAAAAAAAAAAAAA//////////////
        //8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAD////////////////wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAf///////////////+AAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAB////87rAAAAsBtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAABLAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA
        AAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACD3RyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAABLAAAAAAAAAAAAAAAAQEA
        AAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAASwAAAAAAAEAAAAAAYdtZGlh
        AAAAIG1kaGQAAAAAAAAAAAAAAAAAAKxEAAAzrlXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAEybWluZgAAABBz
        bWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAD2c3RibAAAAHpzdHNkAAAAAAAAAAEAAABqZkxhQwAAAAAAAAABAAAA
        AAAAAAAAAQAQAAAAAKxEAAAAAAAyZGZMYQAAAACAAAAiEAAQAAABZgAD9ArEQPAAADOus2afRGvPVkSSn6vdHA6YZAAAABRidHJ0AAAAAAAB9AAAAWC1AAAA
        IHN0dHMAAAAAAAAAAgAAAAMAABAAAAAAAQAAA64AAAAcc3RzYwAAAAAAAAABAAAAAQAAAAQAAAABAAAAJHN0c3oAAAAAAAAAAAAAAAQAAAPsAAAD9AAAA/QA
        AAFmAAAAFHN0Y28AAAAAAAAAAQAAACwAAAA9dWR0YQAAADVtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAAhpbHN0
        """
}
