import Combine
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata
@testable import SonoKeepUI

@MainActor
final class Section6BreakItAndUpgradeTests: XCTestCase {
    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        cancellables.removeAll()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-Section6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        cancellables.removeAll()
        if let tempDir {
            restoreWritablePermissionsRecursively(at: tempDir)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Shared Helpers

    private func restoreWritablePermissionsRecursively(at root: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        _ = chmod(root.path, 0o755)
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            var urls: [URL] = []
            for case let url as URL in enumerator {
                urls.append(url)
            }
            for url in urls {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                    _ = chmod(url.path, isDir.boolValue ? 0o755 : 0o644)
                }
            }
        }
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSolidPNG(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Failed to create CGContext")
        }
        ctx.setFillColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Add a small geometric detail so larger PNGs stay reasonably sized and unique.
        ctx.setFillColor(red: CGFloat(255 - Int(r)) / 255.0, green: CGFloat(g) / 255.0, blue: 0.25, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: max(1, width / 3), height: max(1, height / 3)))
        guard let image = ctx.makeImage() else {
            throw XCTSkip("Failed to render CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw XCTSkip("Failed to create CGImageDestination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func writeTaggedWAV(
        to url: URL,
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        albumArtist: String? = nil,
        genre: String = "Jazz",
        year: Int? = 1959,
        comment: String? = nil,
        trackNumber: Int? = 1,
        durationSeconds: Double = 0.25,
        artworks: [EmbeddedArtwork] = []
    ) throws {
        let sampleRate = 44_100
        let channels = 2
        let bitDepth = 16
        let frameCount = max(4_410, Int(Double(sampleRate) * durationSeconds))
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

        var pcm = Data(capacity: dataSize)
        for n in 0..<frameCount {
            let t = Double(n) / Double(sampleRate)
            let sample = Int16((0.35 * sin(2.0 * .pi * 440.0 * t) * 32767.0).rounded())
            let lo = UInt8(truncatingIfNeeded: sample)
            let hi = UInt8(truncatingIfNeeded: sample >> 8)
            pcm.append(lo)
            pcm.append(hi)
            pcm.append(lo)
            pcm.append(hi)
        }

        var wav = Data(capacity: 44 + dataSize)
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * blockAlign))
        appendU16(UInt16(blockAlign))
        appendU16(UInt16(bitDepth))
        wav.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        wav.append(pcm)

        let resolvedAlbumArtist = albumArtist ?? artist
        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            durationSeconds: Double(frameCount) / Double(sampleRate),
            isLossless: true,
            title: title,
            artists: artist.isEmpty ? [] : [artist],
            album: album,
            albumArtists: resolvedAlbumArtist.isEmpty ? [] : [resolvedAlbumArtist],
            genres: genre.isEmpty ? [] : [genre],
            trackNumber: trackNumber,
            discNumber: 1,
            year: year,
            comment: comment
        )
        let tagged = try MetadataIO.serializeUpdatedFile(
            originalData: wav,
            fileExtension: "wav",
            track: track,
            artworks: artworks
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tagged.write(to: url, options: .atomic)
    }

    private static func registerTestLocalizedCollation(_ db: OpaquePointer) {
        let callback: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int32, UnsafeRawPointer?) -> Int32 = { _, len1, ptr1, len2, ptr2 in
            let s1: String = (ptr1 != nil && len1 > 0)
                ? String(decoding: UnsafeBufferPointer(start: ptr1!.assumingMemoryBound(to: UInt8.self), count: Int(len1)), as: UTF8.self)
                : ""
            let s2: String = (ptr2 != nil && len2 > 0)
                ? String(decoding: UnsafeBufferPointer(start: ptr2!.assumingMemoryBound(to: UInt8.self), count: Int(len2)), as: UTF8.self)
                : ""
            switch s1.localizedStandardCompare(s2) {
            case .orderedAscending: return -1
            case .orderedSame: return 0
            case .orderedDescending: return 1
            }
        }
        sqlite3_create_collation_v2(db, "MAC_LOCALIZED", SQLITE_UTF8, nil, callback, nil)
    }

    private func rawSQLiteQuickCheck(at dbURL: URL) throws -> (passed: Bool, rows: [String]) {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed (\(rc))"
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "Section6SQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close_v2(db) }
        Self.registerTestLocalizedCollation(db)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw NSError(domain: "Section6SQLite", code: 2, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        defer { sqlite3_finalize(s) }

        var rows: [String] = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(s, 0) {
                rows.append(String(cString: ptr))
            }
        }
        return (rows.count == 1 && rows[0].lowercased() == "ok", rows)
    }

    private func rawSQLiteScalarInt(at dbURL: URL, sql: String) throws -> Int? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "Section6SQLite", code: 3)
        }
        defer { sqlite3_close_v2(db) }
        Self.registerTestLocalizedCollation(db)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw NSError(domain: "Section6SQLite", code: 4, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        defer { sqlite3_finalize(s) }

        guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(s, 0))
    }

    private func rawSQLiteExec(at dbURL: URL, sql: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "Section6SQLite", code: 5)
        }
        defer { sqlite3_close_v2(db) }
        Self.registerTestLocalizedCollation(db)

        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errPtr)
            throw NSError(domain: "Section6SQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func encodeLegacyLayoutJSON(
        id: UUID,
        name: String,
        showColumnBrowser: Bool,
        panes: [BrowserPaneField],
        showInspector: Bool,
        defaultViewMode: String,
        groupByField: String? = nil,
        sortColumnID: String = "album",
        sortAscending: Bool = true,
        columns: [TableColumnConfig] = TableColumnConfig.defaults,
        isBuiltIn: Bool
    ) throws -> String {
        struct LegacyPayload: Encodable {
            let id: UUID
            let name: String
            let showColumnBrowser: Bool
            let columnBrowserPanes: [BrowserPaneField]
            let showInspector: Bool
            let defaultViewMode: String
            let groupByField: String?
            let sortColumnID: String
            let sortAscending: Bool
            let columns: [TableColumnConfig]
            let isBuiltIn: Bool
        }
        let payload = LegacyPayload(
            id: id,
            name: name,
            showColumnBrowser: showColumnBrowser,
            columnBrowserPanes: panes,
            showInspector: showInspector,
            defaultViewMode: defaultViewMode,
            groupByField: groupByField,
            sortColumnID: sortColumnID,
            sortAscending: sortAscending,
            columns: columns,
            isBuiltIn: isBuiltIn
        )
        let data = try JSONEncoder().encode(payload)
        return String(data: data, encoding: .utf8)!
    }

    private struct Build4FixtureIDs {
        let trackIDs: [UUID] // 5 tracks with ratings 1..5 stars (20..100)
        let rootFolderID: UUID
        let childFolderID: UUID
        let manualPlaylistID: UUID
        let orderedPlaylistTrackIDs: [UUID]
        let smartPlaylistID: UUID
        let customLayoutID: UUID
        let readOnlyTxID: UUID
        let coverHash: String
        let coverData: Data
    }

    /// Creates an authentic Build 4 (schema v4) SQLite database on disk with zero v5 columns.
    private func createFullBuild4Database(at dbURL: URL) throws -> Build4FixtureIDs {
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let trackIDs = (0..<5).map { _ in UUID() }
        let rootFolderID = UUID()
        let childFolderID = UUID()
        let manualPlaylistID = UUID()
        let orderedPlaylistTrackIDs = [trackIDs[3], trackIDs[0], trackIDs[4], trackIDs[1], trackIDs[2]]
        let smartPlaylistID = UUID()
        let customLayoutID = UUID()
        let readOnlyTxID = UUID()

        let coverData = try makeSolidPNG(width: 240, height: 240, r: 28, g: 92, b: 168)
        let coverInfo = try XCTUnwrap(ArtworkManager.inspectImage(coverData))

        // Build 4 read-only snapshot (pre-edit title & comment for trackIDs[0])
        let preEditTrack0 = Track(
            id: trackIDs[0],
            filePath: "/Music/Jazz/01 So What.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            bitrateKbps: 2850,
            durationSeconds: 562.0,
            isLossless: true,
            isHiRes: true,
            title: "So What (Original Rip)",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            trackNumber: 1,
            discNumber: 1,
            year: 1959,
            comment: "Original disk comment",
            customFields: ["ENGINEER": ["Fred Plaut"], "PRESSING": ["1959 6-Eye Mono"]]
        )
        let prevTrackJSON = String(data: try JSONEncoder().encode(preEditTrack0), encoding: .utf8)!

        let smartPlaylist = SmartPlaylist(
            id: smartPlaylistID,
            name: "High Rated Loved Jazz",
            folderID: rootFolderID,
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [
                    .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80")),
                    .predicate(SmartRulePredicate(field: .isLoved, op: .isTrue))
                ]
            ),
            sortBy: .rating,
            sortAscending: false
        )
        let smartPlaylistJSON = String(data: try JSONEncoder().encode(smartPlaylist), encoding: .utf8)!

        // Legacy saved_layouts: modified Standard Browser, modified Classical Collector, untouched Album Gallery & Tag Workbench, + custom user layout
        var modifiedStandardCols = TableColumnConfig.defaults
        if let titleIdx = modifiedStandardCols.firstIndex(where: { $0.id == "title" }) {
            modifiedStandardCols[titleIdx].width = 333
        }
        let modifiedStandardBrowserJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.songsID,
            name: "Standard Browser",
            showColumnBrowser: true,
            panes: [.artist, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            columns: modifiedStandardCols,
            isBuiltIn: true
        )
        let modifiedClassicalJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.legacyClassicalCollectorID,
            name: "Classical Collector",
            showColumnBrowser: true,
            panes: [.composer, .work, .album],
            showInspector: false,
            defaultViewMode: "tracks",
            groupByField: "composer",
            sortColumnID: "composer",
            columns: WorkspaceLayout.legacyClassicalCollectorDefault.columns,
            isBuiltIn: true
        )
        let untouchedGalleryJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.albumsID,
            name: "Album Gallery",
            showColumnBrowser: false,
            panes: [.decade, .genre, .albumArtist],
            showInspector: false,
            defaultViewMode: "albums",
            isBuiltIn: true
        )
        let untouchedWorkbenchJSON = try encodeLegacyLayoutJSON(
            id: WorkspaceLayout.legacyTagWorkbenchID,
            name: "Tag Workbench",
            showColumnBrowser: false,
            panes: [.format, .albumArtist, .album],
            showInspector: true,
            defaultViewMode: "workbench",
            columns: WorkspaceLayout.legacyTagWorkbenchDefault.columns,
            isBuiltIn: true
        )
        let customLayoutJSON = try encodeLegacyLayoutJSON(
            id: customLayoutID,
            name: "Vinyl Mastering Desk",
            showColumnBrowser: false,
            panes: [.format, .albumArtist],
            showInspector: true,
            defaultViewMode: "tracks",
            sortColumnID: "dynamicRange",
            sortAscending: false,
            isBuiltIn: false
        )

        // Build 4 app_preferences JSON with activeLayoutPreset: "focus" and tagWritePolicy: "neverModifyFiles"
        let build4PrefsJSON = """
        {
            "hasCompletedOnboarding": true,
            "activeLayoutID": "\(WorkspaceLayout.songsID.uuidString)",
            "activeLayoutPreset": "focus",
            "tagWritePolicy": "neverModifyFiles",
            "themePreset": "braunPaper"
        }
        """

        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "Section6Build4", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close_v2(db) }

        let v4DDL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version(version, applied_at) VALUES (4, 1700000000);

        CREATE TABLE tracks (
            id TEXT PRIMARY KEY,
            source_id TEXT,
            file_path TEXT NOT NULL,
            volume_uuid TEXT,
            relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            file_hash TEXT,
            audio_fingerprint TEXT,
            date_added REAL NOT NULL,
            date_modified REAL NOT NULL,
            is_corrupt INTEGER NOT NULL DEFAULT 0,
            corruption_reason TEXT,
            format TEXT NOT NULL,
            tag_types_json TEXT NOT NULL,
            codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100,
            bit_depth INTEGER NOT NULL DEFAULT 16,
            channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0,
            is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            cue_start_seconds REAL,
            cue_end_seconds REAL,
            replaygain_track_db REAL,
            replaygain_track_peak REAL,
            replaygain_album_db REAL,
            replaygain_album_peak REAL,
            dynamic_range_dr INTEGER,
            peak_to_loudness_ratio REAL,
            waveform_blob BLOB,
            artwork_hash TEXT,
            artwork_width INTEGER NOT NULL DEFAULT 0,
            artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0,
            has_back_cover INTEGER NOT NULL DEFAULT 0,
            has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT,
            lyrics_synced_lrc TEXT,
            title TEXT NOT NULL,
            artists_json TEXT NOT NULL,
            album TEXT NOT NULL,
            album_artists_json TEXT NOT NULL,
            genres_json TEXT NOT NULL,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            year INTEGER,
            original_year INTEGER,
            release_date TEXT,
            comment TEXT,
            grouping TEXT,
            copyright TEXT,
            isrc TEXT,
            barcode TEXT,
            catalog_number TEXT,
            record_label TEXT,
            bpm INTEGER,
            musical_key TEXT,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT,
            sort_artist TEXT,
            sort_album TEXT,
            sort_album_artist TEXT,
            sort_composer TEXT,
            composers_json TEXT NOT NULL,
            work TEXT,
            movement TEXT,
            movement_number INTEGER,
            movement_total INTEGER,
            conductors_json TEXT NOT NULL,
            performers_json TEXT NOT NULL,
            orchestra TEXT,
            moods_json TEXT NOT NULL,
            styles_json TEXT NOT NULL,
            custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT,
            mb_recording_id TEXT,
            mb_release_id TEXT,
            mb_artist_id TEXT,
            discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL,
            album_artist_display TEXT NOT NULL,
            genre_display TEXT NOT NULL,
            composer_display TEXT NOT NULL,
            effective_sort_title TEXT NOT NULL,
            effective_sort_album TEXT NOT NULL,
            effective_sort_artist TEXT NOT NULL,
            effective_sort_album_artist TEXT NOT NULL,
            effective_sort_composer TEXT NOT NULL,
            spectral_verdict TEXT,
            effective_cutoff_hz REAL,
            resume_position_seconds REAL,
            album_type TEXT
        );

        CREATE TABLE track_custom_fields (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            key TEXT NOT NULL,
            value TEXT NOT NULL
        );

        CREATE TABLE playlist_folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            parent_folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            sort_order INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE manual_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL,
            description TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE manual_playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES manual_playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            track_id TEXT NOT NULL,
            PRIMARY KEY (playlist_id, position)
        );

        CREATE TABLE smart_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            definition_json TEXT NOT NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL
        );

        CREATE TABLE artwork_cache (
            hash TEXT PRIMARY KEY,
            mime_type TEXT NOT NULL,
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0,
            data BLOB NOT NULL,
            cached_at REAL NOT NULL
        );

        CREATE TABLE tag_transactions (
            id TEXT PRIMARY KEY,
            operation_name TEXT NOT NULL,
            created_at REAL NOT NULL,
            file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0,
            write_policy_at_commit TEXT NOT NULL DEFAULT 'neverModifyFiles',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE tag_snapshots (
            id TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            created_at REAL NOT NULL,
            operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL,
            raw_tag_backup_path TEXT
        );

        CREATE TABLE saved_layouts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            layout_json TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE app_preferences (
            key TEXT PRIMARY KEY,
            value_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """

        var errPtr: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, v4DDL, nil, nil, &errPtr) != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errPtr)
            throw NSError(domain: "Section6Build4", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
            sqlite3_bind_text(stmt, idx, value, -1, transient)
        }
        func bindOptionalText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
            if let value {
                sqlite3_bind_text(stmt, idx, value, -1, transient)
            } else {
                sqlite3_bind_null(stmt, idx)
            }
        }

        // Insert 5 tracks spanning ratings 1..5 stars (20, 40, 60, 80, 100)
        struct SeedTrack {
            let id: UUID
            let filePath: String
            let title: String
            let artist: String
            let album: String
            let comment: String?
            let customFields: [String: [String]]
            let rating: Int
            let playCount: Int
            let skipCount: Int
            let isLoved: Bool
            let hasCover: Bool
        }

        let seeds: [SeedTrack] = [
            SeedTrack(
                id: trackIDs[0],
                filePath: "/Music/Jazz/01 So What.flac",
                title: "So What (Read-Only Edited)",
                artist: "Miles Davis",
                album: "Kind of Blue",
                comment: "Curated Build 4 read-only note",
                customFields: ["ENGINEER": ["Fred Plaut"], "PRESSING": ["1959 6-Eye Mono"]],
                rating: 100, // 5 stars
                playCount: 42,
                skipCount: 1,
                isLoved: true,
                hasCover: true
            ),
            SeedTrack(
                id: trackIDs[1],
                filePath: "/Music/Jazz/02 Freddie Freeloader.flac",
                title: "Freddie Freeloader",
                artist: "Miles Davis",
                album: "Kind of Blue",
                comment: nil,
                customFields: ["MASTERING": ["Mark Wilder"]],
                rating: 80, // 4 stars
                playCount: 19,
                skipCount: 2,
                isLoved: true,
                hasCover: false
            ),
            SeedTrack(
                id: trackIDs[2],
                filePath: "/Music/Jazz/03 Blue in Green.flac",
                title: "Blue in Green",
                artist: "Miles Davis",
                album: "Kind of Blue",
                comment: nil,
                customFields: [:],
                rating: 60, // 3 stars
                playCount: 11,
                skipCount: 0,
                isLoved: false,
                hasCover: false
            ),
            SeedTrack(
                id: trackIDs[3],
                filePath: "/Music/Jazz/04 All Blues.flac",
                title: "All Blues",
                artist: "Miles Davis",
                album: "Kind of Blue",
                comment: nil,
                customFields: ["STUDIO": ["Columbia 30th Street"]],
                rating: 40, // 2 stars
                playCount: 6,
                skipCount: 3,
                isLoved: false,
                hasCover: false
            ),
            SeedTrack(
                id: trackIDs[4],
                filePath: "/Music/Jazz/05 Flamenco Sketches.flac",
                title: "Flamenco Sketches",
                artist: "Miles Davis",
                album: "Kind of Blue",
                comment: nil,
                customFields: [:],
                rating: 20, // 1 star
                playCount: 2,
                skipCount: 5,
                isLoved: true,
                hasCover: false
            )
        ]

        let trackSQL = """
        INSERT INTO tracks (
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, track_number, disc_number, year, comment,
            is_compilation, is_gapless, composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer
        ) VALUES (?, ?, 0, 50000000, 1700000000, 1700000000, 0,
                  'flac', '["vorbis"]', 'FLAC', 96000, 24, 2, 2850, 320.0,
                  1, 1, ?, ?, ?, ?, 0, 0,
                  ?, ?, ?, ?, '["Jazz"]', ?, 1, 1959, ?,
                  0, 0, '[]', '[]', '[]', '[]', '[]', ?,
                  ?, ?, ?, ?,
                  ?, ?, 'Jazz', '',
                  ?, ?, ?, ?, '');
        """
        var trackStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, trackSQL, -1, &trackStmt, nil), SQLITE_OK)
        let ts = try XCTUnwrap(trackStmt)
        defer { sqlite3_finalize(ts) }

        var cfStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO track_custom_fields (track_id, key, value) VALUES (?, ?, ?);", -1, &cfStmt, nil), SQLITE_OK)
        let cfs = try XCTUnwrap(cfStmt)
        defer { sqlite3_finalize(cfs) }

        for (idx, seed) in seeds.enumerated() {
            sqlite3_reset(ts)
            sqlite3_clear_bindings(ts)
            let artistsJSON = String(data: try JSONEncoder().encode([seed.artist]), encoding: .utf8)!
            let customJSON = String(data: try JSONEncoder().encode(seed.customFields), encoding: .utf8)!

            bindText(ts, 1, seed.id.uuidString)
            bindText(ts, 2, seed.filePath)
            bindOptionalText(ts, 3, seed.hasCover ? coverInfo.sha256 : nil)
            sqlite3_bind_int(ts, 4, seed.hasCover ? Int32(coverInfo.width) : 0)
            sqlite3_bind_int(ts, 5, seed.hasCover ? Int32(coverInfo.height) : 0)
            sqlite3_bind_int(ts, 6, seed.hasCover ? 1 : 0)
            bindText(ts, 7, seed.title)
            bindText(ts, 8, artistsJSON)
            bindText(ts, 9, seed.album)
            bindText(ts, 10, artistsJSON)
            sqlite3_bind_int(ts, 11, Int32(idx + 1))
            bindOptionalText(ts, 12, seed.comment)
            bindText(ts, 13, customJSON)
            sqlite3_bind_int(ts, 14, Int32(seed.rating))
            sqlite3_bind_int(ts, 15, Int32(seed.playCount))
            sqlite3_bind_int(ts, 16, Int32(seed.skipCount))
            sqlite3_bind_int(ts, 17, seed.isLoved ? 1 : 0)
            bindText(ts, 18, seed.artist)
            bindText(ts, 19, seed.artist)
            bindText(ts, 20, seed.title)
            bindText(ts, 21, seed.album)
            bindText(ts, 22, seed.artist)
            bindText(ts, 23, seed.artist)
            XCTAssertEqual(sqlite3_step(ts), SQLITE_DONE)

            for (key, values) in seed.customFields {
                for value in values {
                    sqlite3_reset(cfs)
                    sqlite3_clear_bindings(cfs)
                    bindText(cfs, 1, seed.id.uuidString)
                    bindText(cfs, 2, key)
                    bindText(cfs, 3, value)
                    XCTAssertEqual(sqlite3_step(cfs), SQLITE_DONE)
                }
            }
        }

        // Insert read-only cover in artwork_cache
        var artStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(
                db,
                "INSERT INTO artwork_cache (hash, mime_type, width, height, data, cached_at) VALUES (?, ?, ?, ?, ?, 1700000000);",
                -1,
                &artStmt,
                nil
            ),
            SQLITE_OK
        )
        let arts = try XCTUnwrap(artStmt)
        defer { sqlite3_finalize(arts) }
        bindText(arts, 1, coverInfo.sha256)
        bindText(arts, 2, coverInfo.mimeType)
        sqlite3_bind_int(arts, 3, Int32(coverInfo.width))
        sqlite3_bind_int(arts, 4, Int32(coverInfo.height))
        _ = coverData.withUnsafeBytes { raw in
            sqlite3_bind_blob(arts, 5, raw.baseAddress, Int32(coverData.count), transient)
        }
        XCTAssertEqual(sqlite3_step(arts), SQLITE_DONE)

        // Insert Build 4 read-only tag_transactions + tag_snapshots row
        var txStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(
                db,
                "INSERT INTO tag_transactions (id, operation_name, created_at, file_moves_json, is_restored, write_policy_at_commit, modified_files_on_disk) VALUES (?, 'Build 4 Read-Only Edit', 1700000100, '[]', 0, 'neverModifyFiles', 0);",
                -1,
                &txStmt,
                nil
            ),
            SQLITE_OK
        )
        let txs = try XCTUnwrap(txStmt)
        defer { sqlite3_finalize(txs) }
        bindText(txs, 1, readOnlyTxID.uuidString)
        XCTAssertEqual(sqlite3_step(txs), SQLITE_DONE)

        var snapStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(
                db,
                "INSERT INTO tag_snapshots (id, transaction_id, track_id, file_path, created_at, operation_name, previous_track_json, raw_tag_backup_path) VALUES (?, ?, ?, ?, 1700000100, 'Build 4 Read-Only Edit', ?, NULL);",
                -1,
                &snapStmt,
                nil
            ),
            SQLITE_OK
        )
        let ss = try XCTUnwrap(snapStmt)
        defer { sqlite3_finalize(ss) }
        bindText(ss, 1, UUID().uuidString)
        bindText(ss, 2, readOnlyTxID.uuidString)
        bindText(ss, 3, trackIDs[0].uuidString)
        bindText(ss, 4, "/Music/Jazz/01 So What.flac")
        bindText(ss, 5, prevTrackJSON)
        XCTAssertEqual(sqlite3_step(ss), SQLITE_DONE)

        // Insert playlist folders (root + nested child)
        var folderStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO playlist_folders (id, name, parent_folder_id, sort_order) VALUES (?, ?, ?, ?);", -1, &folderStmt, nil),
            SQLITE_OK
        )
        let fs = try XCTUnwrap(folderStmt)
        defer { sqlite3_finalize(fs) }
        bindText(fs, 1, rootFolderID.uuidString)
        bindText(fs, 2, "Jazz Archive")
        bindOptionalText(fs, 3, nil)
        sqlite3_bind_int(fs, 4, 0)
        XCTAssertEqual(sqlite3_step(fs), SQLITE_DONE)

        sqlite3_reset(fs)
        sqlite3_clear_bindings(fs)
        bindText(fs, 1, childFolderID.uuidString)
        bindText(fs, 2, "Miles Sessions")
        bindOptionalText(fs, 3, rootFolderID.uuidString)
        sqlite3_bind_int(fs, 4, 1)
        XCTAssertEqual(sqlite3_step(fs), SQLITE_DONE)

        // Insert manual playlist + exact non-alphabetical track order
        var plStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO manual_playlists (id, name, folder_id, date_created, date_modified, description) VALUES (?, ?, ?, 1700000000, 1700000200, ?);", -1, &plStmt, nil),
            SQLITE_OK
        )
        let pls = try XCTUnwrap(plStmt)
        defer { sqlite3_finalize(pls) }
        bindText(pls, 1, manualPlaylistID.uuidString)
        bindText(pls, 2, "Late Night Vinyl Sequence")
        bindOptionalText(pls, 3, childFolderID.uuidString)
        bindText(pls, 4, "Exact listening order from Build 4")
        XCTAssertEqual(sqlite3_step(pls), SQLITE_DONE)

        var pltStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO manual_playlist_tracks (playlist_id, position, track_id) VALUES (?, ?, ?);", -1, &pltStmt, nil),
            SQLITE_OK
        )
        let plts = try XCTUnwrap(pltStmt)
        defer { sqlite3_finalize(plts) }
        for (pos, tid) in orderedPlaylistTrackIDs.enumerated() {
            sqlite3_reset(plts)
            sqlite3_clear_bindings(plts)
            bindText(plts, 1, manualPlaylistID.uuidString)
            sqlite3_bind_int(plts, 2, Int32(pos))
            bindText(plts, 3, tid.uuidString)
            XCTAssertEqual(sqlite3_step(plts), SQLITE_DONE)
        }

        // Insert smart playlist
        var spStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO smart_playlists (id, name, folder_id, definition_json, date_created, date_modified) VALUES (?, ?, ?, ?, 1700000000, 1700000200);", -1, &spStmt, nil),
            SQLITE_OK
        )
        let sps = try XCTUnwrap(spStmt)
        defer { sqlite3_finalize(sps) }
        bindText(sps, 1, smartPlaylistID.uuidString)
        bindText(sps, 2, smartPlaylist.name)
        bindOptionalText(sps, 3, rootFolderID.uuidString)
        bindText(sps, 4, smartPlaylistJSON)
        XCTAssertEqual(sqlite3_step(sps), SQLITE_DONE)

        // Insert legacy saved_layouts
        var layStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO saved_layouts (id, name, layout_json, is_built_in) VALUES (?, ?, ?, ?);", -1, &layStmt, nil),
            SQLITE_OK
        )
        let ls = try XCTUnwrap(layStmt)
        defer { sqlite3_finalize(ls) }
        let layoutRows: [(String, String, String, Int32)] = [
            (WorkspaceLayout.songsID.uuidString, "Standard Browser", modifiedStandardBrowserJSON, 1),
            (WorkspaceLayout.legacyClassicalCollectorID.uuidString, "Classical Collector", modifiedClassicalJSON, 1),
            (WorkspaceLayout.albumsID.uuidString, "Album Gallery", untouchedGalleryJSON, 1),
            (WorkspaceLayout.legacyTagWorkbenchID.uuidString, "Tag Workbench", untouchedWorkbenchJSON, 1),
            (customLayoutID.uuidString, "Vinyl Mastering Desk", customLayoutJSON, 0)
        ]
        for row in layoutRows {
            sqlite3_reset(ls)
            sqlite3_clear_bindings(ls)
            bindText(ls, 1, row.0)
            bindText(ls, 2, row.1)
            bindText(ls, 3, row.2)
            sqlite3_bind_int(ls, 4, row.3)
            XCTAssertEqual(sqlite3_step(ls), SQLITE_DONE)
        }

        // Insert Build 4 app_preferences
        var prefStmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "INSERT INTO app_preferences (key, value_json, updated_at) VALUES ('app_preferences', ?, 1700000300);", -1, &prefStmt, nil),
            SQLITE_OK
        )
        let ps = try XCTUnwrap(prefStmt)
        defer { sqlite3_finalize(ps) }
        bindText(ps, 1, build4PrefsJSON)
        XCTAssertEqual(sqlite3_step(ps), SQLITE_DONE)

        return Build4FixtureIDs(
            trackIDs: trackIDs,
            rootFolderID: rootFolderID,
            childFolderID: childFolderID,
            manualPlaylistID: manualPlaylistID,
            orderedPlaylistTrackIDs: orderedPlaylistTrackIDs,
            smartPlaylistID: smartPlaylistID,
            customLayoutID: customLayoutID,
            readOnlyTxID: readOnlyTxID,
            coverHash: coverInfo.sha256,
            coverData: coverData
        )
    }

    private func runProcess(_ executable: String, arguments: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }

    private func detachDMG(at mountPoint: URL) {
        for _ in 0..<3 {
            let res = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force", "-quiet"])
            if res?.exitCode == 0 {
                return
            }
            usleep(200_000)
        }
    }

    // MARK: - Section 6.1: Full Build 4 (Schema v4) -> v5 Upgrade (Zero Data Loss)

    func testFullBuild4SchemaV4ToV5UpgradeZeroDataLossAndFocusExit() async throws {
        let appDataDir = tempDir.appendingPathComponent("Build4UpgradeAppData", isDirectory: true)
        let dbURL = appDataDir.appendingPathComponent("library.sqlite")
        let fixture = try createFullBuild4Database(at: dbURL)

        let expectedBackupURL = LibraryDatabase.preMigrationBackupURL(for: dbURL, targetVersion: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedBackupURL.path))

        // 1. Open directly via LibraryDatabase(url:) to perform the v4 -> v5 upgrade
        do {
            let upgradedDB = try LibraryDatabase(url: dbURL)
            defer { upgradedDB.closeSynchronously() }
            let healthy = try await upgradedDB.checkIntegrity(full: true)
            XCTAssertTrue(healthy, "Upgraded v5 database must pass PRAGMA integrity_check")
        }

        // 2. Verify pre-migration backup exists on disk, passes PRAGMA quick_check, and is an intact v4 snapshot
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: expectedBackupURL.path),
            "Pre-migration backup must exist at \(expectedBackupURL.path)"
        )
        let backupCheck = try rawSQLiteQuickCheck(at: expectedBackupURL)
        XCTAssertTrue(backupCheck.passed, "Pre-migration backup must pass PRAGMA quick_check, got: \(backupCheck.rows)")
        XCTAssertEqual(
            try rawSQLiteScalarInt(at: expectedBackupURL, sql: "SELECT MAX(version) FROM schema_version;"),
            4,
            "Pre-migration backup must preserve the original schema v4 state"
        )
        XCTAssertEqual(
            try rawSQLiteScalarInt(at: expectedBackupURL, sql: "SELECT COUNT(*) FROM tracks;"),
            5
        )
        XCTAssertEqual(
            try rawSQLiteScalarInt(at: dbURL, sql: "SELECT MAX(version) FROM schema_version;"),
            5,
            "Live database must be upgraded to schema v5"
        )

        // 3. Open with AppState and bootstrap end-to-end
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        // 4. Verify Focus preset exit (never trapped in Now Playing!) + preserved tagWritePolicy
        XCTAssertFalse(state.isInNowPlaying, "Build 4 activeLayoutPreset == 'focus' must reopen in normal library view, NOT Now Playing")
        XCTAssertNotEqual(state.preferences.activeLayoutPreset, .focus)
        XCTAssertNotEqual(state.preferences.activeLayoutID, WorkspaceLayout.nowPlayingID)
        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles, "Build 4 read-only tagWritePolicy must survive upgrade")
        XCTAssertEqual(state.preferences.accentColor, .vermilion, "Build 4 braunPaper theme should map cleanly to default Vermilion accent")

        // 5. Verify all 5 tracks, ratings (1-5 stars), play counts, skip counts, loved flags, custom tags, edited tags & legacy guard
        let tracks = try await state.database.fetchAllTracks()
        XCTAssertEqual(tracks.count, 5)
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })

        let t0 = try XCTUnwrap(byID[fixture.trackIDs[0]])
        XCTAssertEqual(t0.rating, 100)
        XCTAssertEqual(t0.playCount, 42)
        XCTAssertEqual(t0.skipCount, 1)
        XCTAssertTrue(t0.isLoved)
        XCTAssertEqual(t0.title, "So What (Read-Only Edited)")
        XCTAssertEqual(t0.comment, "Curated Build 4 read-only note")
        XCTAssertEqual(t0.customFields["ENGINEER"], ["Fred Plaut"])
        XCTAssertEqual(t0.customFields["PRESSING"], ["1959 6-Eye Mono"])
        XCTAssertTrue(t0.hasLegacyMetadataGuard, "Upgraded v4 tracks must receive legacy_metadata_guard = 1")
        XCTAssertTrue(
            t0.userEditedFields.contains(TrackMetadataField.title.rawValue),
            "Build 4 read-only edited title must be backfilled into userEditedFields"
        )
        XCTAssertTrue(
            t0.userEditedFields.contains(TrackMetadataField.comment.rawValue),
            "Build 4 read-only edited comment must be backfilled into userEditedFields"
        )
        XCTAssertEqual(t0.artworkHash, fixture.coverHash)
        XCTAssertTrue(t0.hasFrontCover)

        let t1 = try XCTUnwrap(byID[fixture.trackIDs[1]])
        XCTAssertEqual(t1.rating, 80)
        XCTAssertEqual(t1.playCount, 19)
        XCTAssertEqual(t1.skipCount, 2)
        XCTAssertTrue(t1.isLoved)
        XCTAssertEqual(t1.customFields["MASTERING"], ["Mark Wilder"])

        let t2 = try XCTUnwrap(byID[fixture.trackIDs[2]])
        XCTAssertEqual(t2.rating, 60)
        XCTAssertEqual(t2.playCount, 11)
        XCTAssertEqual(t2.skipCount, 0)
        XCTAssertFalse(t2.isLoved)

        let t3 = try XCTUnwrap(byID[fixture.trackIDs[3]])
        XCTAssertEqual(t3.rating, 40)
        XCTAssertEqual(t3.playCount, 6)
        XCTAssertEqual(t3.skipCount, 3)
        XCTAssertFalse(t3.isLoved)
        XCTAssertEqual(t3.customFields["STUDIO"], ["Columbia 30th Street"])

        let t4 = try XCTUnwrap(byID[fixture.trackIDs[4]])
        XCTAssertEqual(t4.rating, 20)
        XCTAssertEqual(t4.playCount, 2)
        XCTAssertEqual(t4.skipCount, 5)
        XCTAssertTrue(t4.isLoved)

        // 6. Verify read-only cover survived intact in artwork_cache
        let fetchedArt = try await state.database.fetchArtwork(hash: fixture.coverHash)
        let cachedArt = try XCTUnwrap(fetchedArt)
        XCTAssertEqual(cachedArt.data, fixture.coverData)
        XCTAssertEqual(cachedArt.width, 240)
        XCTAssertEqual(cachedArt.height, 240)

        // 7. Verify playlist folders, manual playlists + exact track order, and smart playlists
        XCTAssertEqual(state.playlistFolders.count, 2)
        let rootFolder = try XCTUnwrap(state.playlistFolders.first(where: { $0.id == fixture.rootFolderID }))
        let childFolder = try XCTUnwrap(state.playlistFolders.first(where: { $0.id == fixture.childFolderID }))
        XCTAssertEqual(rootFolder.name, "Jazz Archive")
        XCTAssertNil(rootFolder.parentFolderID)
        XCTAssertEqual(childFolder.name, "Miles Sessions")
        XCTAssertEqual(childFolder.parentFolderID, fixture.rootFolderID)

        let manualPL = try XCTUnwrap(state.manualPlaylists.first(where: { $0.id == fixture.manualPlaylistID }))
        XCTAssertEqual(manualPL.name, "Late Night Vinyl Sequence")
        XCTAssertEqual(manualPL.folderID, fixture.childFolderID)
        XCTAssertEqual(
            manualPL.trackIDs,
            fixture.orderedPlaylistTrackIDs,
            "Manual playlist must preserve exact non-alphabetical track order across v4 -> v5 migration"
        )

        let smartPL = try XCTUnwrap(state.smartPlaylists.first(where: { $0.id == fixture.smartPlaylistID }))
        XCTAssertEqual(smartPL.name, "High Rated Loved Jazz")
        XCTAssertEqual(smartPL.folderID, fixture.rootFolderID)
        let smartMatches = SmartPlaylistEvaluator().evaluate(smartPL, tracks: tracks)
        XCTAssertEqual(smartMatches.map(\.id), [fixture.trackIDs[0], fixture.trackIDs[1]])

        // 8. Verify legacy saved_layouts migration: custom layout, modified Standard Browser, modified Classical Collector
        let builtIns = state.savedLayouts.filter(\.isBuiltIn)
        let userLayouts = state.savedLayouts.filter { !$0.isBuiltIn }

        XCTAssertEqual(builtIns.map(\.builtInKind), [.classic, .songs, .albums, .nowPlaying])

        let songsLayout = try XCTUnwrap(builtIns.first(where: { $0.id == WorkspaceLayout.songsID }))
        XCTAssertEqual(songsLayout.name, "Songs")
        XCTAssertEqual(songsLayout.columnBrowserPanes, [.artist, .album])
        XCTAssertEqual(songsLayout.columns.first(where: { $0.id == "title" })?.width, 333)

        let classicalUser = try XCTUnwrap(userLayouts.first(where: { $0.id == WorkspaceLayout.legacyClassicalCollectorID }))
        XCTAssertFalse(classicalUser.isBuiltIn, "Modified Classical Collector must migrate to a user-owned layout")
        XCTAssertEqual(classicalUser.columnBrowserPanes, [.composer, .work, .album])

        let customLayout = try XCTUnwrap(userLayouts.first(where: { $0.id == fixture.customLayoutID }))
        XCTAssertEqual(customLayout.name, "Vinyl Mastering Desk")
        XCTAssertEqual(customLayout.rightPanel, .artworkInspector)
        XCTAssertEqual(customLayout.sortColumnID, "dynamicRange")
        XCTAssertFalse(customLayout.sortAscending)

        XCTAssertFalse(
            state.savedLayouts.contains(where: { $0.id == WorkspaceLayout.legacyTagWorkbenchID }),
            "Untouched inactive legacy Tag Workbench should be retired cleanly"
        )
    }

    // MARK: - Section 6.2: Crash / Force-Quit Simulation

    func testCrashDuringTagWriteRestoresByteForByteFromSktagbakAndWAL() throws {
        let musicDir = tempDir.appendingPathComponent("CrashTagWriteMusic", isDirectory: true)
        let snapDir = tempDir.appendingPathComponent("CrashTagWriteSnaps", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        // Part A: Simulated mid-batch crash leaving .sktagbak + uncompacted snapshots.wal.jsonl on disk
        let wav1URL = musicDir.appendingPathComponent("01_OriginalAudio.wav")
        try writeTaggedWAV(
            to: wav1URL,
            title: "Original Acoustic Title",
            artist: "Bill Evans",
            album: "Waltz for Debby",
            comment: "Pre-crash metadata"
        )
        let originalBytes1 = try Data(contentsOf: wav1URL)
        let originalHash1 = try sha256Hex(of: wav1URL)

        var (track1, _) = try MetadataIO.readTrack(at: wav1URL, sourceID: nil)
        let writer1 = SafeTagWriter(snapshotDirectory: snapDir, backupMode: .tagRegionOnly)
        let crashTxID = UUID()

        // Persist an empty initial manifest (exactly what writeTracks does before writing files)
        let emptyInitialTx = TagEditTransaction(
            id: crashTxID,
            operationName: "Simulated Crash Batch",
            snapshots: [],
            fileMoves: [],
            isRestored: false,
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: true
        )
        try writer1.persistTransactionManifest(emptyInitialTx)

        // Write modified tags to disk -> creates .sktagbak tag-region backup
        track1.title = "Mutated Before Force-Quit"
        track1.comment = "Written right before SIGKILL"
        let snap1 = try writer1.writeTrack(
            track1,
            policy: .canWriteTags,
            operationName: "Simulated Crash Batch",
            transactionID: crashTxID
        )

        let backupPath = try XCTUnwrap(snap1.rawTagBackupPath)
        XCTAssertTrue(backupPath.hasSuffix(".sktagbak"), "Tag-region backup must use .sktagbak extension")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath))
        let backupHeader = try Data(contentsOf: URL(fileURLWithPath: backupPath)).prefix(4)
        XCTAssertEqual(backupHeader, Data("SKTB".utf8), ".sktagbak must begin with SKTB magic")

        // Write uncompacted WAL record as if app crashed before compacting transaction.json
        let walURL = writer1.transactionWALURL(for: crashTxID)
        var walLine = try JSONEncoder().encode(snap1)
        walLine.append(0x0A)
        try walLine.write(to: walURL, options: .atomic)

        XCTAssertNotEqual(try Data(contentsOf: wav1URL), originalBytes1, "Audio file on disk should reflect the mutated tags prior to recovery")

        // Simulate fresh relaunch after force-quit with a brand-new SafeTagWriter instance
        let relaunchedWriter = SafeTagWriter(snapshotDirectory: snapDir, backupMode: .tagRegionOnly)
        let recoveredTx = try XCTUnwrap(relaunchedWriter.loadPersistedTransaction(id: crashTxID))
        XCTAssertEqual(recoveredTx.snapshots.count, 1, "WAL recovery must reconstruct the in-flight snapshot")
        XCTAssertEqual(recoveredTx.snapshots.first?.rawTagBackupPath, backupPath)

        _ = try relaunchedWriter.restoreTransaction(recoveredTx, policy: .canWriteTags)
        let restoredBytes1 = try Data(contentsOf: wav1URL)
        XCTAssertEqual(restoredBytes1, originalBytes1, ".sktagbak restore must recover exact byte-for-byte original audio file")
        XCTAssertEqual(try sha256Hex(of: wav1URL), originalHash1)

        // Part B: Mid-batch write failure (track 1 succeeds, track 2 fails -> auto-rollback restores track 1 byte-for-byte)
        let wav2URL = musicDir.appendingPathComponent("02_BatchTrack.wav")
        try writeTaggedWAV(to: wav2URL, title: "Batch Safe Track", artist: "Bill Evans", album: "Sunday at the Village Vanguard")
        let originalBytes2 = try Data(contentsOf: wav2URL)

        var (batchTrack1, _) = try MetadataIO.readTrack(at: wav2URL, sourceID: nil)
        batchTrack1.title = "Should Auto-Rollback"
        let missingTrack2 = Track(
            filePath: musicDir.appendingPathComponent("99_DoesNotExist.wav").path,
            format: .wav,
            title: "Missing File"
        )

        XCTAssertThrowsError(
            try relaunchedWriter.writeTracks(
                [batchTrack1, missingTrack2],
                policy: .canWriteTags,
                operationName: "Failing Batch"
            )
        )
        XCTAssertEqual(
            try Data(contentsOf: wav2URL),
            originalBytes2,
            "Failed batch write must automatically roll back already-written files byte-for-byte via .sktagbak"
        )
    }

    func testCrashOrPartialFailureDuringUndoPreservesDatabaseAndTracks() async throws {
        let appDataDir = tempDir.appendingPathComponent("UndoFailureAppData", isDirectory: true)
        let musicDir = tempDir.appendingPathComponent("UndoFailureMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)

        let wavA = musicDir.appendingPathComponent("01_TrackA.wav")
        let wavB = musicDir.appendingPathComponent("02_TrackB.wav")
        try writeTaggedWAV(to: wavA, title: "Original A", artist: "Keith Jarrett", album: "The Koln Concert", trackNumber: 1)
        try writeTaggedWAV(to: wavB, title: "Original B", artist: "Keith Jarrett", album: "The Koln Concert", trackNumber: 2)
        let origBytesA = try Data(contentsOf: wavA)

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        let source = LibrarySource(name: "UndoSource", rootPath: musicDir.path, isOnline: true)
        try await state.database.upsertSource(source)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(source)

        state.preferences.tagWritePolicy = .canWriteTags

        // Commit a 2-track batch edit
        var editedTracks = try await state.database.fetchAllTracks().sorted { $0.filePath < $1.filePath }
        XCTAssertEqual(editedTracks.count, 2)
        editedTracks[0].title = "Edited A"
        editedTracks[1].title = "Edited B"
        let committed = await state.commitTagEdits(updatedTracks: editedTracks, operationName: "Batch Edit Before Undo Crash")
        XCTAssertTrue(committed)

        let batchTx = try XCTUnwrap(state.tagTransactions.first)

        // Subcase 1: File B disappears before undo -> restoreTagTransaction handles missing file without corrupting DB or losing tracks
        try FileManager.default.removeItem(at: wavB)
        let missingUndoOK = await state.restoreTagTransaction(batchTx)
        XCTAssertFalse(missingUndoOK, "Undo with missing file must fail cleanly instead of claiming full success")
        XCTAssertEqual(state.toast?.title, "Restore Failed")
        XCTAssertEqual(state.toast?.isError, true)
        let dbHealthyAfterMissingUndo = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterMissingUndo, "SQLite must remain 100% healthy after failed undo")

        let tracksAfterMissingUndo = try await state.database.fetchAllTracks()
        XCTAssertEqual(tracksAfterMissingUndo.count, 2, "Zero track records may be lost on partial undo failure")
        // Track A on disk was still restored cleanly before Track B errored
        XCTAssertEqual(try Data(contentsOf: wavA), origBytesA, "Other track in batch should still restore cleanly on disk")

        // Subcase 2: Single read-only file/folder during undo -> fails cleanly, preserves DB, and succeeds once writable again
        let roDir = tempDir.appendingPathComponent("UndoReadOnlySubdir", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        let wavC = roDir.appendingPathComponent("03_TrackC.wav")
        try writeTaggedWAV(to: wavC, title: "Original C", artist: "Keith Jarrett", album: "Sun Bear", trackNumber: 1)
        let origBytesC = try Data(contentsOf: wavC)

        let roSource = LibrarySource(name: "UndoROSource", rootPath: roDir.path, isOnline: true)
        try await state.database.upsertSource(roSource)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(roSource)

        let allTracksBeforeC = try await state.database.fetchAllTracks()
        var trackC = try XCTUnwrap(allTracksBeforeC.first(where: { $0.filePath == wavC.path }))
        trackC.title = "Edited C"
        let editCOK = await state.commitTagEdits(updatedTracks: [trackC], operationName: "Edit C")
        XCTAssertTrue(editCOK)
        let txC = try XCTUnwrap(state.tagTransactions.first(where: { $0.operationName == "Edit C" }))
        let editedBytesC = try Data(contentsOf: wavC)

        XCTAssertEqual(chmod(wavC.path, 0o444), 0)
        XCTAssertEqual(chmod(roDir.path, 0o555), 0)
        defer {
            _ = chmod(roDir.path, 0o755)
            _ = chmod(wavC.path, 0o644)
        }

        let roUndoOK = await state.restoreTagTransaction(txC)
        XCTAssertFalse(roUndoOK, "Undo onto a read-only file/directory must fail cleanly")
        XCTAssertEqual(state.toast?.title, "Restore Failed")
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(try Data(contentsOf: wavC), editedBytesC, "Failed undo must leave audio file bytes untouched")
        let dbHealthyAfterROUndo = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterROUndo)
        let trackCountAfterROUndo = try await state.database.fetchAllTracks().count
        XCTAssertEqual(trackCountAfterROUndo, 3, "All 3 track records must remain intact in SQLite")

        // Restore write permissions and retry undo -> cleanly restores original bytes & DB metadata
        XCTAssertEqual(chmod(roDir.path, 0o755), 0)
        XCTAssertEqual(chmod(wavC.path, 0o644), 0)
        let retryOK = await state.restoreTagTransaction(txC)
        XCTAssertTrue(retryOK, "Retrying restoreTagTransaction after restoring write permissions must succeed")
        XCTAssertEqual(try Data(contentsOf: wavC), origBytesC)
        let fetchedRestoredC = try await state.database.fetchTrack(id: trackC.id)
        let restoredC = try XCTUnwrap(fetchedRestoredC)
        XCTAssertEqual(restoredC.title, "Original C")
    }

    func testCrashOrFailureDuringNewMusicInboxMovePreservesOriginalsAndTracks() async throws {
        let appDataDir = tempDir.appendingPathComponent("InboxFailureAppData", isDirectory: true)
        let inboxDir = tempDir.appendingPathComponent("InboxWatch", isDirectory: true)
        let unwritableLibDir = tempDir.appendingPathComponent("UnwritableLibraryRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unwritableLibDir, withIntermediateDirectories: true)

        let inboxFile1 = inboxDir.appendingPathComponent("01_IncomingAlpha.wav")
        let inboxFile2 = inboxDir.appendingPathComponent("02_IncomingBeta.wav")
        try writeTaggedWAV(to: inboxFile1, title: "Incoming Alpha", artist: "ArtistOne", album: "Debut LP", year: 2024, trackNumber: 1)
        try writeTaggedWAV(to: inboxFile2, title: "Incoming Beta", artist: "ArtistTwo", album: "Second LP", year: 2025, trackNumber: 2)
        let origHash1 = try sha256Hex(of: inboxFile1)
        let origHash2 = try sha256Hex(of: inboxFile2)

        // Part A: AppState.promoteInboxTracks onto an unwritable (chmod 555) destination source
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        let inboxSource = LibrarySource(name: "Inbox", rootPath: inboxDir.path, isOnline: true, isInbox: true)
        let destSource = LibrarySource(name: "LockedLibrary", rootPath: unwritableLibDir.path, isOnline: true, isInbox: false)
        try await state.database.upsertSource(inboxSource)
        try await state.database.upsertSource(destSource)
        state.sources = try await state.database.fetchSources()

        await state.scanSource(inboxSource)
        let stagedTracks = try await state.database.fetchAllTracks()
        XCTAssertEqual(stagedTracks.count, 2)

        state.preferences.tagWritePolicy = .canWriteTags

        XCTAssertEqual(chmod(unwritableLibDir.path, 0o555), 0)
        defer { _ = chmod(unwritableLibDir.path, 0o755) }

        let promoted = await state.promoteInboxTracks(stagedTracks, to: destSource)
        XCTAssertFalse(promoted, "Promoting into an unwritable library root must fail cleanly")
        XCTAssertEqual(state.toast?.title, "Inbox Promote Failed")
        XCTAssertEqual(state.toast?.isError, true)

        // Both original files stay byte-for-byte intact in Inbox, and zero tracks are lost in SQLite
        XCTAssertTrue(FileManager.default.fileExists(atPath: inboxFile1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inboxFile2.path))
        XCTAssertEqual(try sha256Hex(of: inboxFile1), origHash1)
        XCTAssertEqual(try sha256Hex(of: inboxFile2), origHash2)

        let tracksAfterFailure = try await state.database.fetchAllTracks()
        XCTAssertEqual(tracksAfterFailure.count, 2, "Zero tracks may be lost when Inbox promote fails")
        XCTAssertTrue(tracksAfterFailure.allSatisfy { $0.sourceID == inboxSource.id })
        let dbHealthyAfterInboxFail = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterInboxFail)

        // Part B: NewMusicInboxService.fileIntoLibrary mid-batch collision failure rolls back Group 1 atomically
        let collidingLibDir = tempDir.appendingPathComponent("CollidingLibraryRoot", isDirectory: true)
        let album1Dir = inboxDir.appendingPathComponent("Album1", isDirectory: true)
        let album2Dir = inboxDir.appendingPathComponent("Album2", isDirectory: true)
        try FileManager.default.createDirectory(at: collidingLibDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: album1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: album2Dir, withIntermediateDirectories: true)

        let svcFile1 = album1Dir.appendingPathComponent("01_First.wav")
        let svcFile2 = album2Dir.appendingPathComponent("01_Second.wav")
        try writeTaggedWAV(to: svcFile1, title: "First Song", artist: "AlphaBand", album: "AlphaAlbum", year: 2024, trackNumber: 1)
        try writeTaggedWAV(to: svcFile2, title: "Second Song", artist: "ZetaBand", album: "ZetaAlbum", year: 2024, trackNumber: 1)
        let svcHash1 = try sha256Hex(of: svcFile1)
        let svcHash2 = try sha256Hex(of: svcFile2)

        // Plant a regular file at collidingLibDir/ZetaBand so creating directory ZetaBand/2024 - ZetaAlbum fails mid-batch AFTER AlphaBand moves!
        let blockerFile = collidingLibDir.appendingPathComponent("ZetaBand")
        try Data("existing non-directory blocker".utf8).write(to: blockerFile)

        let inboxService = NewMusicInboxService()
        let scanResult = try inboxService.scan(
            watchFolders: [album1Dir, album2Dir],
            libraryRoot: collidingLibDir,
            autoExtractZips: false
        )
        let sortedGroups = scanResult.albumGroups.sorted { $0.artist < $1.artist }
        XCTAssertEqual(sortedGroups.count, 2)

        XCTAssertThrowsError(
            try inboxService.fileIntoLibrary(
                groups: sortedGroups,
                libraryRoot: collidingLibDir,
                policy: .canWriteTags
            )
        )

        // Verify atomic rollback: AlphaBand's file is back in its original inbox location, byte-for-byte intact, and ZetaBand never moved!
        XCTAssertTrue(FileManager.default.fileExists(atPath: svcFile1.path), "First group must roll back to original inbox path on mid-batch failure")
        XCTAssertTrue(FileManager.default.fileExists(atPath: svcFile2.path), "Second group must stay intact in inbox on collision failure")
        XCTAssertEqual(try sha256Hex(of: svcFile1), svcHash1)
        XCTAssertEqual(try sha256Hex(of: svcFile2), svcHash2)
        XCTAssertEqual(try String(contentsOf: blockerFile), "existing non-directory blocker", "Existing blocker file must never be overwritten")
    }

    func testCrashDuringSQLiteMigrationLeavesValidPreMigrationBackupAndCleanRecovery() async throws {
        // Subcase A: Simulated mid-migration abort AFTER pre-migration backup is created
        let crashDir = tempDir.appendingPathComponent("MigrationCrashRecovery", isDirectory: true)
        let dbURL = crashDir.appendingPathComponent("library.sqlite")
        let fixture = try createFullBuild4Database(at: dbURL)

        // Install a deterministic fault trigger that aborts right when v5 schema_version is stamped inside the migration transaction
        try rawSQLiteExec(
            at: dbURL,
            sql: """
            CREATE TRIGGER abort_v5_migration_for_test
            BEFORE INSERT ON schema_version
            WHEN NEW.version = 5
            BEGIN
                SELECT RAISE(ABORT, 'Simulated power loss during v5 migration');
            END;
            """
        )

        let backupURL = LibraryDatabase.preMigrationBackupURL(for: dbURL, targetVersion: 5)
        XCTAssertThrowsError(try LibraryDatabase(url: dbURL)) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("Simulated power loss"),
                "Expected simulated migration failure error, got: \(error.localizedDescription)"
            )
        }

        // Pre-migration backup must exist on disk and pass PRAGMA quick_check
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path), "Pre-migration backup must survive migration failure")
        let backupCheck = try rawSQLiteQuickCheck(at: backupURL)
        XCTAssertTrue(backupCheck.passed, "Pre-migration backup must pass PRAGMA quick_check: \(backupCheck.rows)")
        XCTAssertEqual(try rawSQLiteScalarInt(at: backupURL, sql: "SELECT MAX(version) FROM schema_version;"), 4)
        XCTAssertEqual(try rawSQLiteScalarInt(at: backupURL, sql: "SELECT COUNT(*) FROM tracks;"), 5)

        // Live DB must have rolled back cleanly (still v4, not half-migrated)
        let liveCheck = try rawSQLiteQuickCheck(at: dbURL)
        XCTAssertTrue(liveCheck.passed, "Rolled-back live DB must still pass PRAGMA quick_check")
        XCTAssertEqual(try rawSQLiteScalarInt(at: dbURL, sql: "SELECT MAX(version) FROM schema_version;"), 4)

        // Simulate catastrophic interrupted write on the live DB file, then recover cleanly from pre-migration backup
        let fm = FileManager.default
        try Data("CORRUPTED_INTERRUPTED_WRITE".utf8).write(to: dbURL, options: .atomic)
        try? fm.removeItem(atPath: dbURL.path + "-wal")
        try? fm.removeItem(atPath: dbURL.path + "-shm")

        let recoveredURL = crashDir.appendingPathComponent("recovered-library.sqlite")
        try fm.copyItem(at: backupURL, to: recoveredURL)
        try rawSQLiteExec(at: recoveredURL, sql: "DROP TRIGGER IF EXISTS abort_v5_migration_for_test;")

        let recoveredDB = try LibraryDatabase(url: recoveredURL)
        defer { recoveredDB.closeSynchronously() }
        let recoveredHealthy = try await recoveredDB.checkIntegrity(full: true)
        XCTAssertTrue(recoveredHealthy)
        let recoveredTracks = try await recoveredDB.fetchAllTracks()
        XCTAssertEqual(recoveredTracks.count, 5, "Recovering from pre-migration backup must preserve all 5 tracks")
        let fetchedRecoveredPL = try await recoveredDB.fetchManualPlaylist(id: fixture.manualPlaylistID)
        let recoveredPL = try XCTUnwrap(fetchedRecoveredPL)
        XCTAssertEqual(recoveredPL.trackIDs, fixture.orderedPlaylistTrackIDs)

        // Subcase B: Read-only v4 DB file cannot be migrated while locked, stays uncorrupted, and upgrades cleanly once writable
        let roDir = tempDir.appendingPathComponent("MigrationReadOnlyDB", isDirectory: true)
        let roDBURL = roDir.appendingPathComponent("ro-v4.sqlite")
        _ = try createFullBuild4Database(at: roDBURL)
        // Checkpoint and remove WAL sidecars before locking read-only
        try rawSQLiteExec(at: roDBURL, sql: "PRAGMA journal_mode = DELETE;")

        XCTAssertEqual(chmod(roDBURL.path, 0o444), 0)
        defer { _ = chmod(roDBURL.path, 0o644) }

        XCTAssertThrowsError(try LibraryDatabase(url: roDBURL), "Opening a read-only v4 DB for v5 migration must fail cleanly")
        let roCheck = try rawSQLiteQuickCheck(at: roDBURL)
        XCTAssertTrue(roCheck.passed, "Read-only v4 DB must remain completely uncorrupted after failed open")
        XCTAssertEqual(try rawSQLiteScalarInt(at: roDBURL, sql: "SELECT MAX(version) FROM schema_version;"), 4)

        XCTAssertEqual(chmod(roDBURL.path, 0o644), 0)
        let reopenedRO = try LibraryDatabase(url: roDBURL)
        defer { reopenedRO.closeSynchronously() }
        let reopenedHealthy = try await reopenedRO.checkIntegrity(full: true)
        XCTAssertTrue(reopenedHealthy)
        let reopenedTrackCount = try await reopenedRO.fetchAllTracks().count
        XCTAssertEqual(reopenedTrackCount, 5)
        let roBackupURL = LibraryDatabase.preMigrationBackupURL(for: roDBURL, targetVersion: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: roBackupURL.path))
        XCTAssertTrue(try rawSQLiteQuickCheck(at: roBackupURL).passed)
    }

    // MARK: - Section 6.3: Full Disk (ENOSPC), Read-Only/Network Share & Drive Unplugged Mid-Scan

    func testFullDiskENOSPCOnRealTinyDMGPreventsAudioAndDBCorruption() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") else {
            throw XCTSkip("hdiutil is not available in this environment")
        }

        let dmgURL = tempDir.appendingPathComponent("tiny-enospc.dmg")
        let mountPoint = tempDir.appendingPathComponent("tiny-enospc-mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let createRes = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["create", "-size", "2m", "-fs", "HFS+", "-volname", "SKFullDiskTest", dmgURL.path, "-quiet"]
        )
        guard createRes.exitCode == 0 else {
            throw XCTSkip("hdiutil create failed (\(createRes.exitCode)): \(createRes.stderr)")
        }

        let attachRes = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-mountpoint", mountPoint.path, "-nobrowse", "-quiet"]
        )
        guard attachRes.exitCode == 0 else {
            throw XCTSkip("hdiutil attach failed (\(attachRes.exitCode)): \(attachRes.stderr)")
        }

        defer {
            // Always detach cleanly so zero mounted DMGs are left behind even if assertions fail.
            self.detachDMG(at: mountPoint)
        }

        // 1. Place a valid tagged audio file onto the tiny volume while space is available
        let dmgAudioURL = mountPoint.appendingPathComponent("01_FullDiskTrack.wav")
        try writeTaggedWAV(
            to: dmgAudioURL,
            title: "Original DMG Track",
            artist: "Herbie Hancock",
            album: "Maiden Voyage",
            durationSeconds: 0.4
        )
        let originalBytes = try Data(contentsOf: dmgAudioURL)
        let originalHash = try sha256Hex(of: dmgAudioURL)

        // Also prepare a separate ~350 KB source track on the host temp dir for Portable Folder Sync ENOSPC test
        let hostSyncSrcDir = tempDir.appendingPathComponent("HostSyncSrc", isDirectory: true)
        let hostSyncAudioURL = hostSyncSrcDir.appendingPathComponent("01_SyncPayload.wav")
        try writeTaggedWAV(
            to: hostSyncAudioURL,
            title: "Large Sync Payload",
            artist: "Herbie Hancock",
            album: "Head Hunters",
            durationSeconds: 2.0
        )
        let hostSyncOrigHash = try sha256Hex(of: hostSyncAudioURL)

        // 2. Index the DMG file into AppState (SQLite DB lives in appDataDir on host disk)
        let appDataDir = tempDir.appendingPathComponent("FullDiskAppData", isDirectory: true)
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        let dmgSource = LibrarySource(name: "TinyDMG", rootPath: mountPoint.path, isExternal: true, isOnline: true)
        try await state.database.upsertSource(dmgSource)
        state.sources = try await state.database.fetchSources()
        await state.scanSource(dmgSource)

        let dmgAllTracks = try await state.database.fetchAllTracks()
        let indexedTrack = try XCTUnwrap(dmgAllTracks.first(where: { $0.filePath == dmgAudioURL.path }))

        // 3. Fill remaining free space on the 2 MB DMG until the kernel returns ENOSPC
        let fillerURL = mountPoint.appendingPathComponent("enospc_filler.bin")
        FileManager.default.createFile(atPath: fillerURL.path, contents: nil)
        let fillerHandle = try FileHandle(forWritingTo: fillerURL)
        var hitENOSPC = false
        for chunkSize in [262_144, 65_536, 16_384, 4_096, 1_024, 512] {
            let chunk = Data(repeating: 0xAA, count: chunkSize)
            while true {
                do {
                    try fillerHandle.write(contentsOf: chunk)
                } catch {
                    hitENOSPC = true
                    break
                }
            }
        }
        try? fillerHandle.close()
        XCTAssertTrue(hitENOSPC, "Expected tiny HFS+ DMG to hit real ENOSPC while filling")

        // 4. Test Safe Tag Write onto the full DMG (atomicReplace temp file lives on the full volume -> ENOSPC!)
        state.preferences.tagWritePolicy = .canWriteTags
        var editedTrack = indexedTrack
        editedTrack.title = "Title That Cannot Fit On Full Disk"
        editedTrack.comment = String(repeating: "ENOSPC_TEST_PADDING_", count: 2_000)

        let writeSucceeded = await state.commitTagEdits(updatedTracks: [editedTrack], operationName: "Write Onto Full DMG")
        XCTAssertFalse(writeSucceeded, "Safe Tag Write onto a full (ENOSPC) volume must fail cleanly")
        XCTAssertEqual(state.toast?.title, "Tag Write Failed")
        XCTAssertEqual(state.toast?.isError, true)

        // Original audio file on the full DMG must remain 100% uncorrupted byte-for-byte
        XCTAssertEqual(try Data(contentsOf: dmgAudioURL), originalBytes, "Original audio file on full DMG must NOT be corrupted on ENOSPC")
        XCTAssertEqual(try sha256Hex(of: dmgAudioURL), originalHash)

        // SQLite DB must stay healthy and preserve original track title
        let dbHealthyAfterENOSPC = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterENOSPC)
        let fetchedPersistedTrack = try await state.database.fetchTrack(id: indexedTrack.id)
        let persistedTrack = try XCTUnwrap(fetchedPersistedTrack)
        XCTAssertEqual(persistedTrack.title, "Original DMG Track")

        // 5. Test Portable Folder Sync onto the full DMG
        let (syncTrack, _) = try MetadataIO.readTrack(at: hostSyncAudioURL, sourceID: nil)
        let syncEngine = PortableFolderSyncEngine()
        let syncProfile = PortableSyncProfile.defaultProfile(
            for: .usbDrive,
            name: "FullTinyDMG",
            destinationURL: mountPoint
        )
        let syncPlan = syncEngine.planSync(
            profile: syncProfile,
            tracks: [syncTrack],
            playlists: [],
            destinationURL: mountPoint
        )
        XCTAssertTrue(syncPlan.exceedsCapacity, "PortableSyncPlan must flag exceedsCapacity on a full DMG")

        let syncReport = try await syncEngine.executeSync(
            plan: syncPlan,
            profile: syncProfile,
            destinationURL: mountPoint
        )
        XCTAssertFalse(syncReport.warnings.isEmpty, "Portable sync onto full DMG must report ENOSPC failure in warnings")
        XCTAssertEqual(syncReport.bytesWritten, 0, "Failed ENOSPC copy must not report written bytes")
        XCTAssertEqual(try sha256Hex(of: hostSyncAudioURL), hostSyncOrigHash, "Source audio file must stay untouched")

        // Verify zero leftover .sksync.tmp.* files anywhere on the DMG
        if let enumerator = FileManager.default.enumerator(atPath: mountPoint.path) {
            while let rel = enumerator.nextObject() as? String {
                let name = (rel as NSString).lastPathComponent
                XCTAssertFalse(name.hasPrefix(".sksync.tmp."), "No partial .sksync.tmp.* file may remain after ENOSPC: \(rel)")
            }
        }
    }

    func testReadOnlyNetworkStyleShareIndexingPlaybackEditsAndSafeWriteFailure() async throws {
        let appDataDir = tempDir.appendingPathComponent("ReadOnlyShareAppData", isDirectory: true)
        let shareDir = tempDir.appendingPathComponent("ReadOnlyNASShare", isDirectory: true)
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)

        let wavURL = shareDir.appendingPathComponent("01_NetworkTrack.wav")
        try writeTaggedWAV(
            to: wavURL,
            title: "NAS Read-Only Track",
            artist: "Chick Corea",
            album: "Return to Forever",
            year: 1972,
            durationSeconds: 0.5
        )
        let originalBytes = try Data(contentsOf: wavURL)
        let originalHash = try sha256Hex(of: wavURL)

        // Lock file (0444) and directory (0555) to simulate a read-only SMB/NFS share
        XCTAssertEqual(chmod(wavURL.path, 0o444), 0)
        XCTAssertEqual(chmod(shareDir.path, 0o555), 0)
        defer {
            _ = chmod(shareDir.path, 0o755)
            _ = chmod(wavURL.path, 0o644)
        }

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        let nasSource = LibrarySource(
            name: "StudioNAS (Read-Only)",
            rootPath: shareDir.path,
            isNetwork: true,
            isOnline: true
        )
        try await state.database.upsertSource(nasSource)
        state.sources = try await state.database.fetchSources()

        // 1. Indexing read-only share succeeds
        await state.scanSource(nasSource)
        XCTAssertEqual(state.toast?.title, "Scan Complete")
        XCTAssertEqual(state.toast?.isError, false)

        let nasAllTracks = try await state.database.fetchAllTracks()
        let indexed = try XCTUnwrap(nasAllTracks.first(where: { $0.filePath == wavURL.path }))
        XCTAssertEqual(indexed.title, "NAS Read-Only Track")

        // 2. Read-only audio playback decoding succeeds cleanly via ExtAudioFileDecoder
        let decoder = try ExtAudioFileDecoder(url: wavURL)
        defer { decoder.close() }
        var pcmBuffer = [Float](repeating: 0, count: 2048 * decoder.format.channels)
        let framesRead = try pcmBuffer.withUnsafeMutableBufferPointer { buf in
            try decoder.readFrames(into: buf.baseAddress!, maxFrames: 2048)
        }
        XCTAssertGreaterThan(framesRead, 0, "Playback decoder must decode PCM frames from a chmod 444/555 read-only audio file")

        // 3. Read-only tag edit & read-only cover edit succeed strictly in SQLite without touching disk
        XCTAssertEqual(state.preferences.tagWritePolicy, .neverModifyFiles)
        var roEdited = indexed
        roEdited.title = "NAS Library-Only Override"
        roEdited.comment = "Saved only in SQLite"
        let roTagOK = await state.commitTagEdits(updatedTracks: [roEdited], operationName: "Read-Only NAS Tag Edit")
        XCTAssertTrue(roTagOK)

        let pngData = try makeSolidPNG(width: 200, height: 200, r: 210, g: 75, b: 40)
        let pngInfo = try XCTUnwrap(ArtworkManager.inspectImage(pngData))
        let coverCandidate = CoverMatchCandidate(
            id: "nas-ro-cover",
            source: .localFile,
            albumTitle: "Return to Forever",
            artistName: "Chick Corea",
            width: pngInfo.width,
            height: pngInfo.height,
            mimeType: pngInfo.mimeType,
            imageData: pngData,
            sha256: pngInfo.sha256
        )
        let coverTx = await state.applyCoverCandidate(coverCandidate, scope: .tracks([indexed.id]), embedIntoFiles: false)
        XCTAssertNotNil(coverTx)

        let fetchedAfterRO = try await state.database.fetchTrack(id: indexed.id)
        let afterRO = try XCTUnwrap(fetchedAfterRO)
        XCTAssertEqual(afterRO.title, "NAS Library-Only Override")
        XCTAssertTrue(afterRO.userEditedFields.contains(TrackMetadataField.title.rawValue))
        XCTAssertTrue(afterRO.userEditedFields.contains(TrackMetadataField.artwork.rawValue))
        XCTAssertEqual(afterRO.artworkHash, pngInfo.sha256)
        let cachedNASCover = try await state.database.fetchArtwork(hash: pngInfo.sha256)
        XCTAssertNotNil(cachedNASCover)
        XCTAssertEqual(try sha256Hex(of: wavURL), originalHash, "Read-only edits must never touch disk")

        // 4. Attempting Safe Tag Writing on the read-only file fails cleanly without corrupting file or DB
        state.preferences.tagWritePolicy = .canWriteTags
        var diskWriteAttempt = afterRO
        diskWriteAttempt.title = "Should Fail On Read-Only Share"
        let safeWriteOK = await state.commitTagEdits(updatedTracks: [diskWriteAttempt], operationName: "Attempt Disk Write On Read-Only NAS")
        XCTAssertFalse(safeWriteOK, "Safe Tag Writing onto a chmod 444/555 share must fail cleanly")
        XCTAssertEqual(state.toast?.title, "Tag Write Failed")
        XCTAssertEqual(state.toast?.isError, true)

        XCTAssertEqual(try Data(contentsOf: wavURL), originalBytes, "Read-only audio file must stay byte-for-byte uncorrupted")
        XCTAssertEqual(try sha256Hex(of: wavURL), originalHash)
        let dbHealthyAfterNASFail = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterNASFail)
        let fetchedAfterFailedWrite = try await state.database.fetchTrack(id: indexed.id)
        let afterFailedWrite = try XCTUnwrap(fetchedAfterFailedWrite)
        XCTAssertEqual(afterFailedWrite.title, "NAS Library-Only Override", "Failed disk write must not clobber existing DB metadata")
    }

    func testDriveUnpluggedMidScanMarksSourceOfflinePreservesTracksAndShowsToast() async throws {
        let appDataDir = tempDir.appendingPathComponent("DriveUnplugAppData", isDirectory: true)
        let driveDir = tempDir.appendingPathComponent("ExternalThunderboltDrive", isDirectory: true)
        try FileManager.default.createDirectory(at: driveDir, withIntermediateDirectories: true)

        for i in 1...5 {
            let wav = driveDir.appendingPathComponent("\(String(format: "%02d", i))_Baseline.wav")
            try writeTaggedWAV(to: wav, title: "Baseline \(i)", trackNumber: i)
        }

        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        let externalSource = LibrarySource(
            name: "ExternalSSD",
            rootPath: driveDir.path,
            isExternal: true,
            isOnline: true
        )
        try await state.database.upsertSource(externalSource)
        state.sources = try await state.database.fetchSources()

        await state.scanSource(externalSource)
        XCTAssertEqual(state.toast?.title, "Scan Complete")
        let baselineTracks = try await state.database.fetchAllTracks()
        XCTAssertEqual(baselineTracks.count, 5)
        XCTAssertTrue(baselineTracks.allSatisfy { !$0.isOffline })

        // Add 5 more tracks so a rescan emits streaming batches while traversing the drive
        for i in 6...10 {
            let wav = driveDir.appendingPathComponent("\(String(format: "%02d", i))_Added.wav")
            try writeTaggedWAV(to: wav, title: "Added \(i)", trackNumber: i)
        }

        // Remove the source root directory mid-scan as soon as the first batch publishes
        var unplugged = false
        state.$libraryDataRevision
            .dropFirst()
            .sink { _ in
                if !unplugged {
                    unplugged = true
                    try? FileManager.default.removeItem(at: driveDir)
                }
            }
            .store(in: &cancellables)

        let fastStream = ScanStreamingConfiguration(
            firstBatchSize: 1,
            subsequentBatchSize: 1,
            uiRefreshThrottleSeconds: 0.0
        )
        await state.scanSource(
            externalSource,
            isMacAppStore: AppDistribution.isMacAppStore,
            streamingConfig: fastStream
        )

        XCTAssertTrue(unplugged, "Drive directory should have been removed mid-scan")
        XCTAssertEqual(state.toast?.title, "Drive Disconnected")
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertNotEqual(state.toast?.title, "Scan Complete")

        let allSourcesAfterDisconnect = try await state.database.fetchSources()
        let persistedSource = try XCTUnwrap(allSourcesAfterDisconnect.first(where: { $0.id == externalSource.id }))
        XCTAssertFalse(persistedSource.isOnline, "Mid-scan disconnect must mark source offline")

        let tracksAfterDisconnect = try await state.database.fetchAllTracks()
        let baselineIDs = Set(baselineTracks.map(\.id))
        let survivingBaseline = tracksAfterDisconnect.filter { baselineIDs.contains($0.id) }
        XCTAssertEqual(survivingBaseline.count, 5, "All 5 existing tracks must be preserved")
        XCTAssertTrue(
            survivingBaseline.allSatisfy { !$0.isOffline },
            "Mid-scan drive disappearance must NOT drop existing tracks offline"
        )
        let dbHealthyAfterDisconnect = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterDisconnect)
    }

    // MARK: - Section 6.4: Apple Music Importer Clean State & Permission Denied

    private struct StubAppleMusicProvider: AppleMusicLibraryProvider {
        let result: Result<AppleMusicLibrarySnapshot, Error>

        func loadSnapshot() throws -> AppleMusicLibrarySnapshot {
            try result.get()
        }
    }

    func testAppleMusicImporterCleanEmptyLibraryAndPermissionDeniedError() async throws {
        let appDataDir = tempDir.appendingPathComponent("AppleMusicImporterAppData", isDirectory: true)
        let state = AppState(
            appDataDirectory: appDataDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        defer { state.database.closeSynchronously() }

        // 1. Clean empty Apple Music library -> clear user-facing summary, zero crash, clean empty DB
        let emptyProvider = StubAppleMusicProvider(
            result: .success(AppleMusicLibrarySnapshot(
                applicationVersion: "1.5.2",
                mediaFolderLocation: nil,
                items: [],
                playlists: []
            ))
        )
        let emptyPreview = try AppleMusicDirectLibraryImporter.inspectDirect(provider: emptyProvider)
        XCTAssertFalse(emptyPreview.usedXMLFallback)
        XCTAssertTrue(emptyPreview.importResult.tracks.isEmpty)
        XCTAssertTrue(emptyPreview.importResult.manualPlaylists.isEmpty)
        XCTAssertTrue(emptyPreview.importResult.folders.isEmpty)
        XCTAssertEqual(emptyPreview.breakdown.playableLocalCount, 0)
        XCTAssertEqual(emptyPreview.breakdown.plainSummary, "No local songs found in Apple Music.")

        let emptySummary = try await state.applyAppleMusicDirectImport(emptyPreview)
        XCTAssertEqual(emptySummary.addedNewCount, 0)
        XCTAssertEqual(emptySummary.mergedExistingCount, 0)
        XCTAssertEqual(emptySummary.manualPlaylistCount, 0)
        XCTAssertEqual(emptySummary.folderCount, 0)
        let emptyDBTracks = try await state.database.fetchAllTracks()
        XCTAssertTrue(emptyDBTracks.isEmpty)
        let emptyDBHealthy = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(emptyDBHealthy)

        // 2. Seed one existing track, then simulate ITLibrary permission-denied / unavailable error
        let existingTrack = Track(
            filePath: "/Music/Existing/01_Untouched.flac",
            format: .flac,
            title: "Existing Untouched Track",
            artists: ["Pat Metheny"],
            album: "Bright Size Life"
        )
        try await state.database.upsertTrack(existingTrack)
        await state.reloadTracksFromDatabase()
        XCTAssertEqual(state.allTracks.count, 1)

        let permissionDeniedError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError,
            userInfo: [
                NSLocalizedDescriptionKey: "Permission denied: SonoKeep does not have access to the Apple Music library."
            ]
        )
        let deniedProvider = StubAppleMusicProvider(result: .failure(permissionDeniedError))

        do {
            _ = try AppleMusicDirectLibraryImporter.inspectDirect(provider: deniedProvider)
            XCTFail("inspectDirect must throw when ITLibrary access is denied")
        } catch {
            XCTAssertFalse(error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertTrue(
                error.localizedDescription.localizedCaseInsensitiveContains("permission denied"),
                "User-facing error must explain permission denial clearly: \(error.localizedDescription)"
            )
        }

        do {
            _ = try AppleMusicDirectLibraryImporter.importWithXMLFallback(
                provider: deniedProvider,
                fallbackXMLURL: nil
            )
            XCTFail("importWithXMLFallback with nil fallback must rethrow permission-denied error cleanly")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("permission denied"))
        }

        // Verify zero partial/corrupt DB state after denied import attempt
        let dbHealthyAfterDenied = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterDenied)
        let tracksAfterDenied = try await state.database.fetchAllTracks()
        XCTAssertEqual(tracksAfterDenied.count, 1)
        XCTAssertEqual(tracksAfterDenied.first?.id, existingTrack.id)
        let playlistsAfterDenied = try await state.database.fetchManualPlaylists()
        XCTAssertTrue(playlistsAfterDenied.isEmpty)

        // 3. Verify clean XML fallback when direct ITLibrary is denied and user supplies Library.xml
        let fallbackXMLURL = tempDir.appendingPathComponent("FallbackLibrary.xml")
        let xmlString = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Tracks</key>
            <dict>
                <key>1</key>
                <dict>
                    <key>Track ID</key><integer>1</integer>
                    <key>Name</key><string>Sirabhorn</string>
                    <key>Artist</key><string>Pat Metheny</string>
                    <key>Album</key><string>Bright Size Life</string>
                    <key>Kind</key><string>Apple Lossless audio file</string>
                    <key>Location</key><string>file:///Music/Existing/02%20Sirabhorn.m4a</string>
                    <key>Play Count</key><integer>8</integer>
                    <key>Rating</key><integer>80</integer>
                </dict>
            </dict>
            <key>Playlists</key>
            <array>
                <dict>
                    <key>Name</key><string>ECM Favorites</string>
                    <key>Playlist Items</key>
                    <array>
                        <dict><key>Track ID</key><integer>1</integer></dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """
        try Data(xmlString.utf8).write(to: fallbackXMLURL, options: .atomic)

        let fallbackPreview = try AppleMusicDirectLibraryImporter.importWithXMLFallback(
            provider: deniedProvider,
            fallbackXMLURL: fallbackXMLURL
        )
        XCTAssertTrue(fallbackPreview.usedXMLFallback)
        XCTAssertEqual(fallbackPreview.breakdown.playableLocalCount, 1)

        let fallbackSummary = try await state.applyAppleMusicDirectImport(fallbackPreview)
        XCTAssertEqual(fallbackSummary.addedNewCount, 1)
        XCTAssertEqual(fallbackSummary.manualPlaylistCount, 1)
        let tracksAfterFallbackCount = try await state.database.fetchAllTracks().count
        XCTAssertEqual(tracksAfterFallbackCount, 2)
        let dbHealthyAfterFallback = try await state.database.checkIntegrity(full: true)
        XCTAssertTrue(dbHealthyAfterFallback)
    }
}
