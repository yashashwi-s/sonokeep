import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Shared fixture generators, async wait helpers, and raw SQLite/v4 schema utilities for `SonoKeepUITests`.
enum TestFixtures {

    // MARK: - Async Polling

    @MainActor
    static func waitUntil(
        timeoutSeconds: Double = 5.0,
        pollIntervalNanoseconds: UInt64 = 10_000_000,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }

    // MARK: - PNG Artwork Generation

    static func makeSolidPNG(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        accentCorner: Bool = false
    ) throws -> Data {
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
        if accentCorner {
            ctx.setFillColor(red: CGFloat(255 - Int(r)) / 255.0, green: CGFloat(g) / 255.0, blue: 0.25, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: max(1, width / 3), height: max(1, height / 3)))
        }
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

    // MARK: - WAV Generation

    static func buildRawWAVData(
        sampleRate: Int = 44_100,
        channels: Int = 2,
        bitDepth: Int = 16,
        frameCount: Int = 4_410,
        sineHz: Double? = nil
    ) -> Data {
        let blockAlign = channels * (bitDepth / 8)
        let dataSize = frameCount * blockAlign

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

        if let freq = sineHz, bitDepth == 16, channels == 2 {
            var pcm = Data(count: dataSize)
            pcm.withUnsafeMutableBytes { raw in
                guard let dst = raw.bindMemory(to: Int16.self).baseAddress else { return }
                let omega = 2.0 * Double.pi * freq / Double(sampleRate)
                for n in 0..<frameCount {
                    let s = Int16((0.35 * sin(omega * Double(n)) * 32767.0).rounded()).littleEndian
                    dst[n * 2] = s
                    dst[n * 2 + 1] = s
                }
            }
            wav.append(pcm)
        } else {
            wav.append(Data(count: dataSize))
        }
        return wav
    }

    @discardableResult
    static func writeSilentWAV(to url: URL, durationSeconds: Double = 0.01) throws -> Int64 {
        let frameCount = max(441, Int((44_100.0 * durationSeconds).rounded()))
        let wav = buildRawWAVData(frameCount: frameCount)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wav.write(to: url, options: .atomic)
        return Int64(wav.count)
    }

    static func writeTaggedWAV(
        to url: URL,
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        albumArtist: String? = nil,
        genre: String = "Jazz",
        year: Int? = 1959,
        comment: String? = nil,
        trackNumber: Int? = 1,
        durationSeconds: Double = 0.1,
        sineHz: Double? = nil,
        artworks: [EmbeddedArtwork] = []
    ) throws {
        let sampleRate = 44_100
        let frameCount = max(2_205, Int((Double(sampleRate) * durationSeconds).rounded()))
        let wav = buildRawWAVData(sampleRate: sampleRate, frameCount: frameCount, sineHz: sineHz)
        let resolvedAlbumArtist = albumArtist ?? (album.isEmpty ? "" : artist)
        let track = Track(
            filePath: url.path,
            format: .wav,
            sampleRate: sampleRate,
            bitDepth: 16,
            channels: 2,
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

    // MARK: - Filesystem Helpers

    static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func bumpModificationDate(at url: URL, bySeconds delta: TimeInterval) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let current = (attrs[.modificationDate] as? Date) ?? Date()
        try FileManager.default.setAttributes([.modificationDate: current.addingTimeInterval(delta)], ofItemAtPath: url.path)
    }

    static func restoreWritablePermissionsRecursively(at root: URL) {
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

    // MARK: - Raw SQLite & Schema v4 Fixture Helpers

    static func registerLocalizedCollation(_ db: OpaquePointer) {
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

    static func rawSQLiteQuickCheck(at dbURL: URL) throws -> (passed: Bool, rows: [String]) {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed (\(rc))"
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "TestFixturesSQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close_v2(db) }
        registerLocalizedCollation(db)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw NSError(domain: "TestFixturesSQLite", code: 2, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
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

    static func rawSQLiteScalarInt(at dbURL: URL, sql: String) throws -> Int? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "TestFixturesSQLite", code: 3)
        }
        defer { sqlite3_close_v2(db) }
        registerLocalizedCollation(db)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw NSError(domain: "TestFixturesSQLite", code: 4, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        defer { sqlite3_finalize(s) }

        guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(s, 0))
    }

    static func rawSQLiteExec(at dbURL: URL, sql: String, createIfMissing: Bool = false) throws {
        var handle: OpaquePointer?
        let flags = createIfMissing ? (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let handle { sqlite3_close_v2(handle) }
            throw NSError(domain: "TestFixturesSQLite", code: 5, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close_v2(db) }
        registerLocalizedCollation(db)

        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errPtr)
            throw NSError(domain: "TestFixturesSQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Authentic Build 4 (schema v4) `tracks` table DDL without v5 `user_edited_fields` / `legacy_metadata_guard` columns.
    static let v4TracksTableDDL = """
    CREATE TABLE tracks (
        id TEXT PRIMARY KEY, source_id TEXT, file_path TEXT NOT NULL, volume_uuid TEXT, relative_path TEXT,
        is_offline INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, file_hash TEXT, audio_fingerprint TEXT,
        date_added REAL NOT NULL, date_modified REAL NOT NULL, is_corrupt INTEGER NOT NULL DEFAULT 0, corruption_reason TEXT,
        format TEXT NOT NULL, tag_types_json TEXT NOT NULL, codec_name TEXT NOT NULL,
        sample_rate INTEGER NOT NULL DEFAULT 44100, bit_depth INTEGER NOT NULL DEFAULT 16, channels INTEGER NOT NULL DEFAULT 2,
        bitrate_kbps INTEGER NOT NULL DEFAULT 0, duration_seconds REAL NOT NULL DEFAULT 0,
        is_lossless INTEGER NOT NULL DEFAULT 0, is_hires INTEGER NOT NULL DEFAULT 0,
        cue_sheet_path TEXT, cue_track_number INTEGER, cue_start_seconds REAL, cue_end_seconds REAL,
        replaygain_track_db REAL, replaygain_track_peak REAL, replaygain_album_db REAL, replaygain_album_peak REAL,
        dynamic_range_dr INTEGER, peak_to_loudness_ratio REAL, waveform_blob BLOB,
        artwork_hash TEXT, artwork_width INTEGER NOT NULL DEFAULT 0, artwork_height INTEGER NOT NULL DEFAULT 0,
        has_front_cover INTEGER NOT NULL DEFAULT 0, has_back_cover INTEGER NOT NULL DEFAULT 0, has_booklet INTEGER NOT NULL DEFAULT 0,
        lyrics_plain TEXT, lyrics_synced_lrc TEXT,
        title TEXT NOT NULL, artists_json TEXT NOT NULL, album TEXT NOT NULL, album_artists_json TEXT NOT NULL, genres_json TEXT NOT NULL,
        track_number INTEGER, track_total INTEGER, disc_number INTEGER, disc_total INTEGER, year INTEGER, original_year INTEGER,
        release_date TEXT, comment TEXT, grouping TEXT, copyright TEXT, isrc TEXT, barcode TEXT, catalog_number TEXT, record_label TEXT,
        bpm INTEGER, musical_key TEXT, is_compilation INTEGER NOT NULL DEFAULT 0, is_gapless INTEGER NOT NULL DEFAULT 0,
        sort_title TEXT, sort_artist TEXT, sort_album TEXT, sort_album_artist TEXT, sort_composer TEXT,
        composers_json TEXT NOT NULL, work TEXT, movement TEXT, movement_number INTEGER, movement_total INTEGER,
        conductors_json TEXT NOT NULL, performers_json TEXT NOT NULL, orchestra TEXT,
        moods_json TEXT NOT NULL, styles_json TEXT NOT NULL, custom_fields_json TEXT NOT NULL,
        mb_track_id TEXT, mb_recording_id TEXT, mb_release_id TEXT, mb_artist_id TEXT, discogs_release_id TEXT,
        rating INTEGER NOT NULL DEFAULT 0, play_count INTEGER NOT NULL DEFAULT 0, skip_count INTEGER NOT NULL DEFAULT 0,
        last_played REAL, is_loved INTEGER NOT NULL DEFAULT 0,
        artist_display TEXT NOT NULL, album_artist_display TEXT NOT NULL, genre_display TEXT NOT NULL, composer_display TEXT NOT NULL,
        effective_sort_title TEXT NOT NULL, effective_sort_album TEXT NOT NULL, effective_sort_artist TEXT NOT NULL,
        effective_sort_album_artist TEXT NOT NULL, effective_sort_composer TEXT NOT NULL,
        spectral_verdict TEXT, effective_cutoff_hz REAL, resume_position_seconds REAL, album_type TEXT
    );
    """

    static let v4TagHistoryTablesDDL = """
    CREATE TABLE tag_transactions (
        id TEXT PRIMARY KEY, operation_name TEXT NOT NULL, created_at REAL NOT NULL, file_moves_json TEXT NOT NULL,
        is_restored INTEGER NOT NULL DEFAULT 0, write_policy_at_commit TEXT NOT NULL DEFAULT 'neverModifyFiles',
        modified_files_on_disk INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE tag_snapshots (
        id TEXT PRIMARY KEY, transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
        track_id TEXT NOT NULL, file_path TEXT NOT NULL, created_at REAL NOT NULL, operation_name TEXT NOT NULL,
        previous_track_json TEXT NOT NULL, raw_tag_backup_path TEXT
    );
    """
}
