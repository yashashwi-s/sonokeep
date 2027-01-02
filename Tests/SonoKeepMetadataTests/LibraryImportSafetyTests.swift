import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Bringing in a library from another player only ever adds. It never loses a rating, a play, a playlist or a song in one.
final class LibraryImportSafetyTests: XCTestCase {
    private let lastImport = Date(timeIntervalSince1970: 1_700_000_000)

    private func merge(
        _ library: ITunesImportResult,
        into tracks: [Track] = [],
        playlists: [ManualPlaylist] = [],
        smart: [SmartPlaylist] = [],
        folders: [PlaylistFolder] = [],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions()
    ) -> IncrementalImportApplyResult {
        AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: library,
            existingTracks: tracks,
            existingManualPlaylists: playlists,
            existingSmartPlaylists: smart,
            existingFolders: folders,
            options: options
        )
    }

    private func song(_ name: String, rating: Int = 0, plays: Int = 0, added: Date = Date(timeIntervalSince1970: 1_600_000_000)) -> Track {
        Track(filePath: "/Music/\(name).flac", dateAdded: added, dateModified: added, title: name, rating: rating, playCount: plays)
    }

    private func jazz(_ name: String = "Jazz", value: String = "Jazz", folderID: UUID? = nil, limit: SmartPlaylistLimit? = nil) -> SmartPlaylist {
        SmartPlaylist(
            name: name,
            folderID: folderID,
            rootGroup: SmartRuleGroup(children: [.predicate(SmartRulePredicate(field: .genre, op: .contains, value: value))]),
            limit: limit
        )
    }

    // MARK: - Songs

    /// A sample rate that is too large to double ended the app in the middle of the import.
    func testNumbersNobodyCanBelieveInALibraryFileStopNoImport() throws {
        let keys = ["Sample Rate", "Bit Rate", "Total Time", "Size", "Rating", "Play Count", "Skip Count", "Year", "BPM", "Track Number", "Bit Depth"]
        for key in keys {
            for number in [Int.max, Int.min, Int.max / 2 + 1] {
                var wave: [String: Any] = [
                    "Track ID": 1, "Name": "A", "Kind": "WAV audio file", "Sample Rate": 96_000, "Bit Rate": 4_608, "Location": "file:///Music/a.wav",
                ]
                wave[key] = number
                let file = try PropertyListSerialization.data(fromPropertyList: ["Tracks": ["1": wave]], format: .xml, options: 0)
                let tracks = try ITunesLibraryImporter.importLibrary(data: file).tracks
                XCTAssertEqual(tracks.map(\.title), ["A"], "\(key) \(number)")
                if !["Sample Rate", "Bit Rate", "Bit Depth"].contains(key) { XCTAssertEqual(tracks.map(\.bitDepth), [24], key) }
            }
        }
    }

    func testUnratedSongsInTheOtherPlayerKeepTheirRatingHere() {
        var mine = song("A", rating: 80, plays: 7)
        mine.isLoved = true
        mine.skipCount = 2
        for policy in IncrementalConflictPolicy.allCases {
            for mode in PlayCountMergeMode.allCases {
                let options = AppleMusicIncrementalOptions(conflictPolicy: policy, playCountMergeMode: mode, lastImportTimestamp: lastImport)
                let result = merge(ITunesImportResult(tracks: [song("A")]), into: [mine], options: options)
                XCTAssertEqual(result.mergedTracks.map(\.rating), [80], "\(policy) \(mode)")
                XCTAssertEqual(result.mergedTracks.map(\.playCount), [7], "\(policy) \(mode)")
                XCTAssertEqual(result.mergedTracks.map(\.skipCount), [2], "\(policy) \(mode)")
                XCTAssertEqual(result.mergedTracks.map(\.isLoved), [true], "\(policy) \(mode)")
                XCTAssertTrue(result.updatedTracks.isEmpty, "\(policy) \(mode)")
            }
        }
    }

    func testRatingGivenHereWinsOverAnOlderOneFromTheOtherPlayer() {
        var ratedHere = song("A", rating: 100)
        ratedHere.ratingUpdatedAt = lastImport.addingTimeInterval(600)
        let onlyFromTheFile = song("B", rating: 20)
        let library = ITunesImportResult(tracks: [song("A", rating: 40), song("B", rating: 60)])

        XCTAssertEqual(merge(library, into: [ratedHere, onlyFromTheFile]).mergedTracks.map(\.rating), [100, 60])

        let again = AppleMusicIncrementalOptions(lastImportTimestamp: lastImport)
        XCTAssertEqual(merge(library, into: [ratedHere, onlyFromTheFile], options: again).mergedTracks.map(\.rating), [100, 60])

        let theirs = AppleMusicIncrementalOptions(conflictPolicy: .preferIncoming, lastImportTimestamp: lastImport)
        XCTAssertEqual(merge(library, into: [ratedHere, onlyFromTheFile], options: theirs).mergedTracks.map(\.rating), [40, 60])
    }

    func testEarliestDateAddedIsKeptWhicheverPlayerHasIt() {
        let early = Date(timeIntervalSince1970: 1_300_000_000), late = Date(timeIntervalSince1970: 1_650_000_000)
        let library = ITunesImportResult(tracks: [
            song("A", added: early), song("B", added: late), song("C", added: Date(timeIntervalSince1970: 0))
        ])
        let mine = [song("A", added: late), song("B", added: early), song("C", added: early)]
        XCTAssertEqual(merge(library, into: mine).mergedTracks.map(\.dateAdded), [early, early, early])
    }

    func testMissingTagsAreFilledAndExistingOnesStay() {
        var mine = song("A")
        mine.album = "My Album"
        var theirs = song("A")
        theirs.album = "Their Album"
        theirs.genres = ["Jazz"]
        theirs.year = 1959
        let merged = merge(ITunesImportResult(tracks: [theirs]), into: [mine]).mergedTracks[0]
        XCTAssertEqual(merged.album, "My Album")
        XCTAssertEqual(merged.genres, ["Jazz"])
        XCTAssertEqual(merged.year, 1959)
    }

    func testAlbumImageWithCueSheetIsNotAddedASecondTime() {
        var first = song("Album"), second = song("Album")
        first.cueTrackNumber = 1
        second.cueTrackNumber = 2
        let image = song("Album", plays: 9)
        let list = ManualPlaylist(name: "Mix", trackIDs: [image.id])
        let result = merge(ITunesImportResult(tracks: [image], manualPlaylists: [list]), into: [first, second])
        XCTAssertTrue(result.addedTracks.isEmpty)
        XCTAssertEqual(result.mergedTracks.map(\.playCount), [0, 0])
        XCTAssertEqual(result.diff.newPlaylists.map(\.trackIDs), [[first.id]])
    }

    // MARK: - Playlists

    func testPlaylistsWithTheSameNameInDifferentFoldersBothArrive() {
        let a = song("A"), b = song("B")
        let rock = PlaylistFolder(name: "Rock"), pop = PlaylistFolder(name: "Pop")
        let library = ITunesImportResult(
            tracks: [a, b],
            manualPlaylists: [
                ManualPlaylist(name: "Best", folderID: rock.id, trackIDs: [a.id]),
                ManualPlaylist(name: "Best", folderID: pop.id, trackIDs: [b.id]),
                ManualPlaylist(name: "Best", trackIDs: [a.id, b.id]),
                ManualPlaylist(name: "Best", trackIDs: [b.id, a.id])
            ],
            smartPlaylists: [jazz(folderID: rock.id), jazz(value: "Bop", folderID: pop.id)],
            folders: [rock, pop]
        )
        let result = merge(library)
        XCTAssertEqual(result.mergedManualPlaylists.map(\.trackIDs), [[a.id], [b.id], [a.id, b.id], [b.id, a.id]])
        XCTAssertEqual(result.mergedSmartPlaylists.count, 2)
        XCTAssertEqual(Set(result.mergedFolders.map(\.name)), ["Rock", "Pop"])
    }

    func testSecondImportOfTheSameLibraryChangesNothing() {
        let a = song("A", rating: 80, plays: 3), b = song("B")
        let outer = PlaylistFolder(name: "Rock"), inner = PlaylistFolder(name: "Live", parentFolderID: outer.id)
        func library() -> ITunesImportResult {
            // Every reading of a file makes new identifiers.
            let songs = [a, b].map { track in
                Track(filePath: track.filePath, dateAdded: track.dateAdded, dateModified: track.dateModified,
                      title: track.title, rating: track.rating, playCount: track.playCount)
            }
            let top = PlaylistFolder(name: outer.name), sub = PlaylistFolder(name: inner.name, parentFolderID: top.id)
            return ITunesImportResult(
                tracks: songs,
                manualPlaylists: [
                    ManualPlaylist(name: "Best", folderID: sub.id, trackIDs: songs.map(\.id)),
                    ManualPlaylist(name: "Best", trackIDs: [songs[1].id])
                ],
                smartPlaylists: [jazz(folderID: sub.id)],
                folders: [sub, top]
            )
        }
        let first = merge(library())
        XCTAssertEqual(first.mergedFolders.count, 2)
        let live = first.mergedFolders.first { $0.name == "Live" }
        XCTAssertEqual(first.mergedFolders.first { $0.id == live?.parentFolderID }?.name, "Rock")

        for policy in IncrementalConflictPolicy.allCases {
            for last in [nil, first.diff.computedAt] {
                let second = merge(
                    library(), into: first.mergedTracks, playlists: first.mergedManualPlaylists, smart: first.mergedSmartPlaylists,
                    folders: first.mergedFolders, options: AppleMusicIncrementalOptions(conflictPolicy: policy, lastImportTimestamp: last)
                )
                XCTAssertTrue(second.addedTracks.isEmpty && second.updatedTracks.isEmpty)
                XCTAssertEqual(second.mergedManualPlaylists, first.mergedManualPlaylists)
                XCTAssertEqual(second.mergedSmartPlaylists, first.mergedSmartPlaylists)
                XCTAssertEqual(second.mergedFolders, first.mergedFolders)
                XCTAssertTrue(second.diff.warnings.isEmpty)
            }
        }
    }

    func testSongsAndOrderTheUserChoseInAPlaylistStay() {
        let a = song("A"), b = song("B"), c = song("C"), d = song("D")
        let theirs = ManualPlaylist(name: "Mix", trackIDs: [a.id, b.id, c.id])
        let library = ITunesImportResult(tracks: [a, b, c], manualPlaylists: [theirs])
        let options = AppleMusicIncrementalOptions(lastImportTimestamp: lastImport)
        func result(_ songs: [Track], changed: TimeInterval) -> [UUID] {
            let mine = ManualPlaylist(name: "mix", trackIDs: songs.map(\.id), dateModified: lastImport.addingTimeInterval(changed))
            return merge(library, into: [a, b, c, d], playlists: [mine], options: options).mergedManualPlaylists[0].trackIDs
        }
        XCTAssertEqual(result([d, b], changed: 60), [d.id, b.id, a.id, c.id])
        XCTAssertEqual(result([d, b], changed: -60), [d.id, b.id, a.id, c.id])
        XCTAssertEqual(result([c, b, a], changed: 60), [c.id, b.id, a.id], "Sorted here since the last import")
        XCTAssertEqual(result([c, b], changed: -60), [a.id, b.id, c.id], "Not touched here, so it follows the other player")
    }

    func testPlaylistMovedToAnotherFolderIsNotImportedAgain() {
        let a = song("A"), b = song("B"), c = song("C")
        let mine = PlaylistFolder(name: "Mine")
        let moved = ManualPlaylist(name: "Mix", folderID: mine.id, trackIDs: [a.id, b.id])
        let library = ITunesImportResult(tracks: [a, b, c], manualPlaylists: [ManualPlaylist(name: "Mix", trackIDs: [a.id, b.id, c.id])])
        let result = merge(library, into: [a, b, c], playlists: [moved], folders: [mine])
        XCTAssertEqual(result.mergedManualPlaylists.count, 1)
        XCTAssertEqual(result.mergedManualPlaylists[0].folderID, mine.id)
        XCTAssertEqual(result.mergedManualPlaylists[0].trackIDs, [a.id, b.id, c.id])

        let other = ManualPlaylist(name: "Mix", folderID: mine.id, trackIDs: [c.id])
        let unrelated = ITunesImportResult(tracks: [a, b], manualPlaylists: [ManualPlaylist(name: "Mix", trackIDs: [a.id, b.id])])
        XCTAssertEqual(merge(unrelated, into: [a, b, c], playlists: [other], folders: [mine]).mergedManualPlaylists.count, 2)
    }

    func testFoldersInsideEachOtherDoNotHang() {
        let one = UUID(), two = UUID(), a = song("A")
        let library = ITunesImportResult(
            tracks: [a],
            manualPlaylists: [ManualPlaylist(name: "Mix", folderID: one, trackIDs: [a.id])],
            folders: [PlaylistFolder(id: one, name: "One", parentFolderID: two), PlaylistFolder(id: two, name: "Two", parentFolderID: one)]
        )
        let result = merge(library)
        XCTAssertEqual(result.mergedManualPlaylists[0].folderID, one)
        XCTAssertTrue(result.mergedFolders.contains { $0.id == one && $0.parentFolderID == nil })
    }

    // MARK: - Smart playlists

    func testSmartPlaylistsCutTo25SongsByTheFirstVersionAreRepaired() {
        let cut = jazz(limit: SmartPlaylistLimit(amount: 25, unit: .tracks))
        let result = merge(ITunesImportResult(smartPlaylists: [jazz()]), smart: [cut])
        XCTAssertEqual(result.mergedSmartPlaylists.map(\.id), [cut.id])
        XCTAssertNil(result.mergedSmartPlaylists[0].limit)
        XCTAssertEqual(result.diff.updatedSmartPlaylists.count, 1)

        let ownRules = jazz(value: "Bossa Nova")
        let kept = merge(ITunesImportResult(smartPlaylists: [jazz()]), smart: [ownRules])
        XCTAssertEqual(kept.mergedSmartPlaylists, [ownRules])
        XCTAssertEqual(kept.diff.warnings.count, 1)
    }

    /// The first bytes of the "Smart Info" that iTunes itself writes for a playlist without a limit.
    func testRealSmartInfoWithoutALimitIsReadAsNoLimit() throws {
        let start = try XCTUnwrap(Data(base64Encoded: "AQEAAwAAAAIAAAAZAAAAAAAAAAcAAAAA"))
        let playlist = ITunesLibraryImporter.decodeSmartPlaylist(name: "All", criteriaData: Data(), infoData: start).playlist
        XCTAssertNil(playlist.limit)

        var limited = start
        limited[limited.startIndex + 2] = 1
        let cut = ITunesLibraryImporter.decodeSmartPlaylist(name: "All", criteriaData: Data(), infoData: limited).playlist
        XCTAssertEqual(cut.limit, SmartPlaylistLimit(amount: 25, unit: .tracks))
        XCTAssertEqual(cut.sortBy, .random)
    }

    // MARK: - Reading the file

    private func readLibrary(_ tracks: [[String: Any]], playlists: [[String: Any]] = [], mapping: [(from: String, to: String)] = []) throws -> ITunesImportResult {
        let entries = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { index, track in
            ("\(index + 1)", track.merging(["Track ID": index + 1]) { first, _ in first })
        })
        let data = try PropertyListSerialization.data(fromPropertyList: ["Tracks": entries, "Playlists": playlists], format: .xml, options: 0)
        return try ITunesLibraryImporter.importLibrary(data: data, pathRemappings: mapping)
    }

    func testCopyProtectedSongsAndStreamingPlaylistsAreLeftOutWithANote() throws {
        let library = try readLibrary([
            ["Name": "Mine", "Kind": "Apple Lossless audio file", "Location": "file:///Music/Mine.m4a"],
            ["Name": "Rented", "Kind": "Apple Music AAC audio file", "Apple Music": true, "Location": "file:///Music/Rented.m4p"],
            ["Name": "Old purchase", "Kind": "Protected AAC audio file", "Protected": true, "Location": "file:///Music/Old.m4p"],
            ["Name": "Cloud only", "Kind": "Apple Music AAC audio file", "Apple Music": true]
        ], playlists: [
            ["Name": "Both", "Playlist Items": [["Track ID": 1], ["Track ID": 2]]],
            ["Name": "Streaming", "Playlist Items": [["Track ID": 2], ["Track ID": 4]]],
            ["Name": "Empty"]
        ])
        XCTAssertEqual(library.tracks.map(\.title), ["Mine"])
        XCTAssertEqual(library.manualPlaylists.map(\.name), ["Both", "Empty"])
        XCTAssertEqual(library.warnings.count, 2)
    }

    func testMovedLibraryFolderOnlyChangesThatFolder() throws {
        let library = try readLibrary([
            ["Name": "A", "Location": "file:///Volumes/Music/A.mp3"],
            ["Name": "B", "Location": "file:///Volumes/Music2/B.mp3"]
        ], mapping: [(from: "/Volumes/Music", to: "/Volumes/Music SSD")])
        XCTAssertEqual(library.tracks.map(\.filePath), ["/Volumes/Music SSD/A.mp3", "/Volumes/Music2/B.mp3"])
    }

    func testPlayCountsNoSongCanHaveAreLeftOut() throws {
        let library = try readLibrary([
            ["Name": "Song 1", "Play Count": 2_967_994_880, "Skip Count": 3, "Location": "file:///C:/Music/1.mp3"],
            ["Name": "Song 2", "Play Count": 27, "Skip Count": 2_967_994_880, "Location": "file:///C:/Music/2.mp3"],
            ["Name": "Song 3", "Play Count": -4, "Skip Count": -1, "Location": "file:///C:/Music/3.mp3"]
        ])
        let tracks = library.tracks.sorted { $0.title < $1.title }
        XCTAssertEqual(tracks.map(\.playCount), [0, 27, 0])
        XCTAssertEqual(tracks.map(\.skipCount), [3, 0, 0])
    }
}
