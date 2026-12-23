import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class AppleMusicIncrementalImporterTests: XCTestCase {

    private func makeAppleMusicXML(tracks: [(id: Int, name: String, artist: String, album: String, path: String, rating: Int, plays: Int)], playlists: [(name: String, trackIDs: [Int])]) -> String {
        var tracksXML = ""
        for t in tracks {
            let encoded = URL(fileURLWithPath: t.path).absoluteString
            tracksXML += """
                <key>\(t.id)</key>
                <dict>
                    <key>Track ID</key><integer>\(t.id)</integer>
                    <key>Name</key><string>\(t.name)</string>
                    <key>Artist</key><string>\(t.artist)</string>
                    <key>Album</key><string>\(t.album)</string>
                    <key>Total Time</key><integer>240000</integer>
                    <key>Rating</key><integer>\(t.rating)</integer>
                    <key>Play Count</key><integer>\(t.plays)</integer>
                    <key>Location</key><string>\(encoded)</string>
                </dict>

            """
        }

        var playlistsXML = ""
        for pl in playlists {
            var items = ""
            for tid in pl.trackIDs {
                items += "<dict><key>Track ID</key><integer>\(tid)</integer></dict>\n"
            }
            playlistsXML += """
                <dict>
                    <key>Name</key><string>\(pl.name)</string>
                    <key>Playlist Items</key>
                    <array>
                        \(items)
                    </array>
                </dict>

            """
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Tracks</key>
            <dict>
                \(tracksXML)
            </dict>
            <key>Playlists</key>
            <array>
                \(playlistsXML)
            </array>
        </dict>
        </plist>
        """
    }

    func testIncrementalDiffDetectsNewTracksUpdatedPlaylistsChangedStatsAndLocalConflicts() throws {
        let lastImport = Date(timeIntervalSince1970: 1_700_000_000)

        let existingTrack1 = Track(
            filePath: "/Users/alex/Music/Track1.flac",
            dateModified: lastImport.addingTimeInterval(-600), // not locally modified
            title: "Track One",
            artists: ["Artist A"],
            album: "Album A",
            rating: 60,
            playCount: 5
        )
        let locallyEditedTrack2 = Track(
            filePath: "/Users/alex/Music/Track2.flac",
            dateModified: lastImport.addingTimeInterval(3600), // edited locally AFTER last import!
            title: "Track Two (My Local Fix)",
            artists: ["Artist A"],
            album: "Album A",
            rating: 100,
            playCount: 10
        )

        let existingPlaylist = ManualPlaylist(
            name: "Road Trip",
            trackIDs: [existingTrack1.id]
        )

        let freshXML = makeAppleMusicXML(
            tracks: [
                (1, "Track One", "Artist A", "Album A", "/Users/alex/Music/Track1.flac", 80, 12),
                (2, "Track Two", "Artist A", "Album A", "/Users/alex/Music/Track2.flac", 40, 11),
                (3, "Brand New Track", "Artist B", "Album B", "/Users/alex/Music/Track3.flac", 100, 1)
            ],
            playlists: [
                ("Road Trip", [1, 3]),       // updated playlist (added track 3!)
                ("Chill Mix", [2, 3])        // brand new playlist!
            ]
        )

        let options = AppleMusicIncrementalOptions(
            conflictPolicy: .preserveLocal,
            lastImportTimestamp: lastImport
        )
        // Verify strict artwork consent defaults to false
        XCTAssertFalse(options.overwriteArtworkConsent)

        let diff = try AppleMusicIncrementalImporter.computeDiff(
            xmlData: Data(freshXML.utf8),
            existingTracks: [existingTrack1, locallyEditedTrack2],
            existingManualPlaylists: [existingPlaylist],
            options: options
        )

        XCTAssertEqual(diff.newTracks.count, 1)
        XCTAssertEqual(diff.newTracks[0].title, "Brand New Track")

        // The song edited in SonoKeep keeps its rating, but the extra play in Music still counts.
        XCTAssertEqual(diff.changedRatingsAndPlayCounts.count, 2)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[1].trackID, locallyEditedTrack2.id)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[1].newRating, 100)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[1].newPlayCount, 11)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[0].trackID, existingTrack1.id)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[0].oldRating, 60)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[0].newRating, 80)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[0].oldPlayCount, 5)
        XCTAssertEqual(diff.changedRatingsAndPlayCounts[0].newPlayCount, 12)

        XCTAssertEqual(diff.skippedLocalConflicts.count, 1)
        XCTAssertEqual(diff.skippedLocalConflicts[0].trackID, locallyEditedTrack2.id)
        XCTAssertTrue(diff.skippedLocalConflicts[0].conflictingFields.contains("title"))
        XCTAssertTrue(diff.skippedLocalConflicts[0].conflictingFields.contains("rating"))

        XCTAssertEqual(diff.updatedPlaylists.count, 1)
        XCTAssertEqual(diff.updatedPlaylists[0].playlistName, "Road Trip")
        XCTAssertEqual(diff.updatedPlaylists[0].addedTrackIDs.count, 1)
        XCTAssertEqual(diff.updatedPlaylists[0].resultingPlaylist.trackIDs.count, 2)

        XCTAssertEqual(diff.newPlaylists.count, 1)
        XCTAssertEqual(diff.newPlaylists[0].name, "Chill Mix")
        XCTAssertEqual(diff.newPlaylists[0].trackIDs.count, 2)
    }

    func testStrictArtworkConsentRuleNeverOverwritesExistingArtworkUnlessConsented() throws {
        let existingArtBytes = try TestAudioFixtures.makeTestImage(width: 600, height: 600, red: 0.9, green: 0.1, blue: 0.1)
        let incomingArtBytes = try TestAudioFixtures.makeTestImage(width: 800, height: 800, red: 0.1, green: 0.2, blue: 0.9)
        let incomingArtwork = EmbeddedArtwork(kind: .frontCover, mimeType: "image/jpeg", width: 800, height: 800, data: incomingArtBytes)

        var trackWithExistingArt = Track(
            filePath: "/Users/alex/Music/WithArt.flac",
            artworkHash: ImageInspectHelper.sha256Hex(existingArtBytes),
            artworkWidth: 600,
            artworkHeight: 600,
            hasFrontCover: true,
            title: "With Art",
            rating: 60,
            playCount: 3
        )
        let originalArtworkHash = trackWithExistingArt.artworkHash

        let trackWithoutArt = Track(
            filePath: "/Users/alex/Music/NoArt.flac",
            title: "No Art",
            rating: 40,
            playCount: 1
        )

        let imported = ITunesImportResult(tracks: [
            Track(filePath: "/Users/alex/Music/WithArt.flac", title: "With Art", rating: 80, playCount: 7),
            Track(filePath: "/Users/alex/Music/NoArt.flac", title: "No Art", rating: 80, playCount: 4)
        ])

        let incomingArtMap: [String: EmbeddedArtwork] = [
            "/Users/alex/Music/WithArt.flac": incomingArtwork,
            "/Users/alex/Music/NoArt.flac": incomingArtwork
        ]

        // 1. Default overwriteArtworkConsent == false (even with .preferIncoming conflict policy!)
        let protectedResult = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: imported,
            existingTracks: [trackWithExistingArt, trackWithoutArt],
            incomingArtworksByPath: incomingArtMap,
            options: AppleMusicIncrementalOptions(conflictPolicy: .preferIncoming)
        )

        XCTAssertEqual(protectedResult.artworkOverwritesPerformed, 0)
        XCTAssertEqual(protectedResult.artworkProtectionsEnforced, 1)
        XCTAssertEqual(protectedResult.diff.protectedArtworkTrackIDs, [trackWithExistingArt.id])

        // Existing artwork MUST remain untouched
        XCTAssertEqual(protectedResult.mergedTracks[0].artworkHash, originalArtworkHash)
        XCTAssertEqual(protectedResult.mergedTracks[0].artworkWidth, 600)
        // While ratings & play counts still merged cleanly!
        XCTAssertEqual(protectedResult.mergedTracks[0].rating, 80)
        XCTAssertEqual(protectedResult.mergedTracks[0].playCount, 7)

        // Track that had NO artwork gets populated cleanly
        XCTAssertEqual(protectedResult.mergedTracks[1].artworkHash, ImageInspectHelper.sha256Hex(incomingArtBytes))
        XCTAssertTrue(protectedResult.mergedTracks[1].hasFrontCover)

        // 2. Explicit overwriteArtworkConsent == true allows updating existing artwork
        trackWithExistingArt.rating = 60
        let consentedResult = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: imported,
            existingTracks: [trackWithExistingArt],
            incomingArtworksByPath: incomingArtMap,
            options: AppleMusicIncrementalOptions(overwriteArtworkConsent: true)
        )

        XCTAssertEqual(consentedResult.artworkOverwritesPerformed, 1)
        XCTAssertEqual(consentedResult.artworkProtectionsEnforced, 0)
        XCTAssertEqual(consentedResult.mergedTracks[0].artworkHash, ImageInspectHelper.sha256Hex(incomingArtBytes))
        XCTAssertEqual(consentedResult.mergedTracks[0].artworkWidth, 800)
    }

    func testOneClickBookmarkPersistenceAndReimportChanges() throws {
        let dir = try TestAudioFixtures.makeTempDirectory(prefix: "AppleMusicBookmarkTests")
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "audio.sonokeep.tests.applemusic"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppleMusicImportBookmarkStore(defaults: defaults, keyPrefix: "test.am")
        let xmlURL = dir.appendingPathComponent("Library.xml")

        // Initial export with 1 track
        let xmlV1 = makeAppleMusicXML(
            tracks: [(1, "Intro", "Artist X", "Debut", "/Users/alex/Music/Intro.flac", 60, 2)],
            playlists: [("Favorites", [1])]
        )
        try xmlV1.write(to: xmlURL, atomically: true, encoding: .utf8)

        let firstPass = try AppleMusicIncrementalImporter.reimportChanges(
            from: xmlURL,
            existingTracks: [],
            bookmarkStore: store
        )
        XCTAssertEqual(firstPass.mergedTracks.count, 1)
        XCTAssertEqual(firstPass.mergedManualPlaylists.count, 1)

        let savedState = store.loadState()
        XCTAssertNotNil(savedState)
        XCTAssertEqual(savedState?.lastImportTrackCount, 1)
        XCTAssertNotNil(savedState?.lastImportXMLSHA256)

        // User adds a track and updates rating/play count in Music.app, re-exports XML to same file
        let xmlV2 = makeAppleMusicXML(
            tracks: [
                (1, "Intro", "Artist X", "Debut", "/Users/alex/Music/Intro.flac", 100, 9),
                (2, "Track Two", "Artist X", "Debut", "/Users/alex/Music/TrackTwo.flac", 80, 3)
            ],
            playlists: [("Favorites", [1, 2])]
        )
        try xmlV2.write(to: xmlURL, atomically: true, encoding: .utf8)

        // 1-click refresh from saved bookmark (no XML path passed!)
        var tracksAfterV1 = firstPass.mergedTracks
        // Ensure track modification time is <= savedState.lastImportedAt (not locally edited)
        tracksAfterV1[0].dateModified = (savedState?.lastImportedAt ?? Date()).addingTimeInterval(-10)

        let secondPass = try AppleMusicIncrementalImporter.reimportChangesFromSavedBookmark(
            existingTracks: tracksAfterV1,
            existingManualPlaylists: firstPass.mergedManualPlaylists,
            bookmarkStore: store
        )

        XCTAssertEqual(secondPass.diff.newTracks.count, 1)
        XCTAssertEqual(secondPass.diff.changedRatingsAndPlayCounts.count, 1)
        XCTAssertEqual(secondPass.diff.updatedPlaylists.count, 1)
        XCTAssertEqual(secondPass.mergedTracks.count, 2)
        XCTAssertEqual(secondPass.mergedTracks[0].rating, 100)
        XCTAssertEqual(secondPass.mergedTracks[0].playCount, 9)
        XCTAssertEqual(store.loadState()?.lastImportTrackCount, 2)
    }

    func testIncrementalMergePreservesHistoricalDateAddedPlaySkipAndRating() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sk_am_dateadded_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let xmlURL = dir.appendingPathComponent("Library.xml")

        // Simulated track already scanned from disk today (recent dateAdded, 0 plays/skips/rating)
        let scannedToday = Date()
        let historicalAdded = ISO8601DateFormatter().date(from: "2011-05-14T18:30:00Z")!
        let existing = Track(
            filePath: "/Users/alex/Music/Classic.flac",
            fileSize: 20_000_000,
            dateAdded: scannedToday,
            dateModified: scannedToday,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: true,
            title: "Classic",
            artists: ["Old Band"],
            album: "Archive",
            rating: 0,
            playCount: 0,
            skipCount: 0
        )

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Tracks</key>
          <dict>
            <key>101</key>
            <dict>
              <key>Track ID</key><integer>101</integer>
              <key>Name</key><string>Classic</string>
              <key>Artist</key><string>Old Band</string>
              <key>Album</key><string>Archive</string>
              <key>Rating</key><integer>80</integer>
              <key>Play Count</key><integer>42</integer>
              <key>Skip Count</key><integer>3</integer>
              <key>Date Added</key><date>2011-05-14T18:30:00Z</date>
              <key>Location</key><string>file:///Users/alex/Music/Classic.flac</string>
            </dict>
          </dict>
        </dict>
        </plist>
        """
        try xml.write(to: xmlURL, atomically: true, encoding: .utf8)

        let outcome = try AppleMusicIncrementalImporter.reimportChanges(
            from: xmlURL,
            existingTracks: [existing]
        )
        XCTAssertEqual(outcome.mergedTracks.count, 1)
        let merged = outcome.mergedTracks[0]
        XCTAssertEqual(merged.rating, 80)
        XCTAssertEqual(merged.playCount, 42)
        XCTAssertEqual(merged.skipCount, 3)
        XCTAssertEqual(merged.dateAdded.timeIntervalSince1970, historicalAdded.timeIntervalSince1970, accuracy: 1.0)
    }
}
