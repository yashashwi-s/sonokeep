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
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return AudioIntegrityVerifier.verify(track: try MetadataIO.readTrack(at: url).track).status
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

    /// Healthy songs were called damaged because of what their file begins with.
    func testAnID3TagInFrontOrAnMP4AroundTheSoundIsNoDamage() throws {
        let tag = ID3TagCodec.buildID3v2(from: Track(filePath: "", title: "Title"), artworks: [])
        XCTAssertEqual(try check(tag + decoded(LosslessCodecAccuracyTests.monkeys24), "tagged.ape"), .verified)
        XCTAssertEqual(try check(tag + decoded(LosslessCodecAccuracyTests.loud16), "tagged.wv"), .verified)

        let flac = try decoded(Self.flacInMP4), url = folder.appendingPathComponent("flac.m4a")
        try flac.write(to: url)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.format, .flac)
        guard (try? AVAudioFile(forReading: url)) != nil else { throw XCTSkip("This system does not play FLAC in an MP4") }
        XCTAssertEqual(try check(flac, "flac.m4a"), .verified)
    }

    /// 0.08 seconds of a tone.
    private static let flacInMP4 = """
        AAAAHGZ0eXBpc29tAAACAGlzb21pc28ybXA0MQAAAAhmcmVlAAAD0m1kYXT/+HkIAA3H004AAAEAAf8C/QP4BO4F4AbM5qwXD6/ks7R/cm+bQRICBYAJ
        JOZDMkkk5DKScyHQzhpMySaZk+c5J5PDyGeTk8k5JLmTSZNIZJzJzmZmTCcyZkzmSbIZOZJzJmGZhyTyHMmQ0mTOZkvMsknyT5zMk8k5ykIaTPDMkySZ
        JmaZJOHIcwnJlMmkzPMsyUmSckyZw+STknMmcknOc5MzOcpJpJnkyZM5kzkmQ5kmUhmZhzJPk5yZkkk5k5nmWTyH5JzOTPMOeTJ5JzPJMk5kyZOSckpz
        JmnPk5nMk+SSdITJzJMw5zmczycySZzIZk8zMzJyUkzmE5PM+cnMn5Mk8kzMh5NwnmZJ8yc5n4bM8zzmZyTyZ5OTJMwzDLJnOYeTPOYZ5mZPDyTknMkm
        eZJoSSfDPJJmckyTZJmTJNMmZk0knzJPQyZmZnMPPknySTw5nk5M5CfhnnOHkyUhyZM5JPIaSTSHmTJmZJPOSZPk+cyTOTmSmHkM5OSSyGczM5DPIeSE
        zkMk5MMnPJPOczknmSZkmSkk5kmUyZDmcnknMychnMJyTnJJmZJM5yczyZMyk8MM88mYZmZznOGkzMPMyZmTTkyTznJLJyUyeeZPMnkknTJM5JlJk5KG
        Yech5MpM5mZnJJOE6STOYZmSZMhnkkuHM5mH8maSZzJyZlmfhkpJk5MmTnM5Mmk8mckzTJnTJnJMkmTM5zJychyzPJmZyScmZzM8h+TyUmSknPmnMyTM
        yeSTZyTJOTMmTyZnMJ8nIZoZkmSZzMzk8lMmmSTlCTPJNCTnnMzCyUyc5C5JPJM5pJPkzMk5mcyZKSTmQzJJJOQyknMh0M4aTMkmmZPnOSeTw8hnk5KG
        ScklzJpMmkMk5k5zMzJhOZMyZzJNkMnMk5kzDMw5J5DmTIaTJnMyXmWST5J85mSeSc5SENJnhmSZJMkzNMknDkOYTkymTSZnmWZKTJOSZM4fJJyTmTOS
        TnOcmZnOUPSTPJkyZzJnJMhzJMpDMzDmSfJzkzJJJzJzPMsnKT8nM5M8w55MnknM8kyTmTJk5JySnMmac+TmcyT5JJ0hMnMkzDnOZzPJzJJnMhmTzMzM
        nJSTOYTk8z5ycyfkyTyTMyHk3CeZknzJzmfhszzPOZnJPJnk5MkzDMMsmc5h5M85hnmZk8PJOScySZ5kmhJJ8M8kmZyTJNkmZMk0yZmTSSfMk9DJmZmc
        w8+SfJJPDk+TkzkJ+Gec4eTJSHJkzkk8hpJNIeZMmZkk85Jk+T5zJM5OZKYeQzk5JLIZzMzkM2KCAAACqG1vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAA
        A+gAAABQAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIA
        AAH3dHJhawAAAFx0a2hkAAAAAwAAAAAAAAAAAAAAAQAAAAAAAABQAAAAAAAAAAAAAAABAQAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAA
        QAAAAAAAAAAAAAAAAAAAJGVkdHMAAAAcZWxzdAAAAAAAAAABAAAAUAAAAAAAAQAAAAABb21kaWEAAAAgbWRoZAAAAAAAAAAAAAAAAAAArEQAAA3IVcQA
        AAAAAC1oZGxyAAAAAAAAAABzb3VuAAAAAAAAAAAAAAAAU291bmRIYW5kbGVyAAAAARptaW5mAAAAEHNtaGQAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYA
        AAAAAAAAAQAAAAx1cmwgAAAAAQAAAN5zdGJsAAAAenN0c2QAAAAAAAAAAQAAAGpmTGFDAAAAAAAAAAEAAAAAAAAAAAABABAAAAAArEQAAAAAADJkZkxh
        AAAAAIAAACISABIAAAPKAAPKCsRA8AAADcgCoDvvY8yu1wh0eeEm3EiYAAAAFGJ0cnQAAAAAAAH0AAABeugAAAAYc3R0cwAAAAAAAAABAAAAAQAADcgA
        AAAcc3RzYwAAAAAAAAABAAAAAQAAAAEAAAABAAAAFHN0c3oAAAAAAAADygAAAAEAAAAUc3RjbwAAAAAAAAABAAAALAAAAD11ZHRhAAAANW1ldGEAAAAA
        AAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAACGlsc3Q=
        """
}
