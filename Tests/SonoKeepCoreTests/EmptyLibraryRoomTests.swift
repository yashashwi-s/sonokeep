import Foundation
import XCTest
@testable import SonoKeepCore

/// Somebody removes every song from the phone to get the room back.
final class EmptyLibraryRoomTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EmptyLibraryRoom-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func sizeOnDisk(_ file: URL) throws -> Int {
        try [file.path, file.path + "-wal"].reduce(0) { sum, path in
            guard FileManager.default.fileExists(atPath: path) else { return sum }
            return sum + (try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)).intValue
        }
    }

    func testTheCoversOfRemovedSongsTakeNoRoomInAnEmptyLibrary() async throws {
        let file = folder.appendingPathComponent("library.sqlite")
        let database = try LibraryDatabase(url: file)
        var songs: [Track] = []
        for number in 1...6 {
            let hash = "cover\(number)"
            try await database.saveArtwork(
                hash: hash, mimeType: "image/jpeg", width: 1000, height: 1000, data: Data(repeating: UInt8(number), count: 1_000_000)
            )
            songs.append(Track(filePath: "/Music/\(number).flac", artworkHash: hash, title: "Song \(number)", album: "Album \(number)"))
        }
        try await database.upsertTracks(songs)

        _ = try await database.deleteMobileTracks(ids: songs.dropLast().map(\.id), managedDirectory: folder)
        let whileOneIsLeft = try await database.giveBackRoomOfEmptyLibrary()
        XCTAssertFalse(whileOneIsLeft)
        let coverOfTheLast = try await database.hasArtwork(hash: "cover6")
        XCTAssertTrue(coverOfTheLast)

        _ = try await database.deleteMobileTracks(ids: songs.map(\.id), managedDirectory: folder)
        XCTAssertGreaterThan(try sizeOnDisk(file), 6_000_000)

        let isDone = try await database.giveBackRoomOfEmptyLibrary()
        XCTAssertTrue(isDone)
        XCTAssertLessThan(try sizeOnDisk(file), 2_000_000)

        // The library goes on as before.
        try await database.upsertTracks([songs[0]])
        let found = try await database.fetchTracks(ids: [songs[0].id]).map(\.title)
        XCTAssertEqual(found, ["Song 1"])
        let isIntact = try await database.checkIntegrity(full: true)
        XCTAssertTrue(isIntact)
        await database.close()
    }
}
