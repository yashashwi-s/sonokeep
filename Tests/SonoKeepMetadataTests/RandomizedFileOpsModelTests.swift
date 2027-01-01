import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Deterministic randomized model-based tests for file organization, inbox filing, sidecars,
/// collisions, mid-move aborts, vanished drives, and undo across all scripts and Unicode spellings.
final class RandomizedFileOpsModelTests: XCTestCase {

    // MARK: - Deterministic PRNG

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) {
            self.state = seed &* 0xD134_2543_DE82_EF95 &+ 1
        }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int {
            guard n > 1 else { return 0 }
            return Int(next() % UInt64(n))
        }
        mutating func chance(_ percent: Int) -> Bool {
            below(100) < percent
        }
        mutating func pick<T>(_ array: [T]) -> T {
            array[below(array.count)]
        }
    }

    private enum Names {
        static let scripts: [String] = [
            "café", "naïve", "Über", "Ångström", "Été", "São Paulo",
            "음악", "가나다", "별빛 노래",
            "音楽", "ドラえもん", "がっこう", "ポップス",
            "Музыка", "Ёлка", "Песня",
            "موسيقى", "أغنية",
            "Μουσική", "Τραγούδι",
            "מוזיקה", "שיר",
            "संगीत", "गीत",
            "ดนตรี", "เพลง",
            "🎵🔥", "🎧🎹"
        ]

        static func spell(_ s: String, mode: Int) -> String {
            switch mode % 3 {
            case 0: return s.precomposedStringWithCanonicalMapping
            case 1: return s.decomposedStringWithCanonicalMapping
            default:
                var out = ""
                for (i, ch) in s.enumerated() {
                    let piece = String(ch)
                    out += (i % 2 == 0)
                        ? piece.precomposedStringWithCanonicalMapping
                        : piece.decomposedStringWithCanonicalMapping
                }
                return out
            }
        }
    }

    private func listTokens(in dir: URL) -> [String: String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path),
              let subs = try? fm.subpathsOfDirectory(atPath: dir.path) else { return [:] }
        var out: [String: String] = [:]
        for rel in subs {
            let u = dir.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: u.path, isDirectory: &isDir)
            if !isDir.boolValue, let data = try? Data(contentsOf: u) {
                out[rel] = String(data: data, encoding: .utf8) ?? "bytes:\(data.count)"
            }
        }
        return out
    }

    // MARK: - 1. FileOrganizer Randomized Model (Moves, Sidecars, Abort Rollback, Undo, Read-Only)

    func testRandomizedFileOrganizerMovesSidecarsAbortsAndUndo() throws {
        let fm = FileManager.default
        let base = try TestAudioFixtures.makeTempDirectory(prefix: "RandOrganizeModel")
        defer { try? fm.removeItem(at: base) }

        for seed: UInt64 in [3001, 3002, 3003] {
            var rng = SplitMix64(seed: seed)
            for round in 0..<8 {
                let libRoot = base.appendingPathComponent("s\(seed)-r\(round)", isDirectory: true)
                try fm.createDirectory(at: libRoot, withIntermediateDirectories: true)

                var expectedTokens: Set<String> = []
                var tracks: [Track] = []
                let albumCount = 1 + rng.below(2)

                for a in 0..<albumCount {
                    let artist = Names.spell(rng.pick(Names.scripts), mode: rng.below(3))
                    let album = Names.spell(rng.pick(Names.scripts), mode: rng.below(3)) + " \(a)"
                    let srcDir = libRoot.appendingPathComponent("Raw_\(a)/\(artist)/\(album)", isDirectory: true)
                    try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

                    let trackCount = 1 + rng.below(3)
                    for t in 1...trackCount {
                        let title = Names.spell(rng.pick(Names.scripts), mode: rng.below(3)) + " \(t)"
                        let stem = "\(String(format: "%02d", t)) \(title)_\(seed)_\(round)_\(a)_\(t)"
                        let songURL = srcDir.appendingPathComponent("\(stem).mp3")
                        let songTok = "AUDIO-\(seed)-\(round)-\(a)-\(t)"
                        try songTok.write(to: songURL, atomically: true, encoding: .utf8)
                        expectedTokens.insert(songTok)

                        if rng.chance(50) {
                            let lrcTok = "LRC-\(seed)-\(round)-\(a)-\(t)"
                            try lrcTok.write(to: srcDir.appendingPathComponent("\(stem).lrc"), atomically: true, encoding: .utf8)
                            expectedTokens.insert(lrcTok)
                        }

                        tracks.append(Track(
                            filePath: songURL.path,
                            format: .mp3,
                            durationSeconds: 180,
                            title: title,
                            artists: [artist],
                            album: album,
                            albumArtists: [artist],
                            trackNumber: t
                        ))
                    }
                    if rng.chance(50) {
                        let covTok = "COVER-\(seed)-\(round)-\(a)"
                        try covTok.write(to: srcDir.appendingPathComponent("cover.jpg"), atomically: true, encoding: .utf8)
                        expectedTokens.insert(covTok)
                    }
                }

                let pattern = rng.pick([
                    "%albumartist%/%album%/%track:02d% %title%",
                    "Sorted_\(round)/%artist%/%title%"
                ])
                let before = listTokens(in: libRoot)
                let moves = FileOrganizer.previewOrganize(tracks: tracks, rootDirectory: libRoot, pattern: pattern)
                guard !moves.isEmpty else { continue }

                // Read-only policy must always refuse without touching any file!
                XCTAssertThrowsError(try FileOrganizer.executeMoves(moves, policy: .neverModifyFiles))
                XCTAssertEqual(listTokens(in: libRoot).values.sorted(), expectedTokens.sorted())

                if rng.chance(35) {
                    // Abort partway through -> rollback must restore every single audio & sidecar file!
                    struct Abort: Error {}
                    let stopAt = 1 + rng.below(moves.count)
                    XCTAssertThrowsError(
                        try FileOrganizer.executeMoves(moves, removeEmptySourceDirs: true) { done, _ in
                            if done >= stopAt { throw Abort() }
                        }
                    )
                    XCTAssertEqual(
                        listTokens(in: libRoot).values.sorted(),
                        expectedTokens.sorted(),
                        "seed=\(seed) round=\(round) aborted organize lost or duplicated tokens"
                    )
                    XCTAssertEqual(listTokens(in: libRoot), before, "every file back in its place, seed=\(seed) round=\(round) abort")
                } else {
                    let completed = try FileOrganizer.executeMoves(moves, removeEmptySourceDirs: rng.chance(50))
                    XCTAssertEqual(
                        listTokens(in: libRoot).values.sorted(),
                        expectedTokens.sorted(),
                        "seed=\(seed) round=\(round) organize lost tokens"
                    )

                    // Undo must refuse in read-only mode
                    XCTAssertThrowsError(try FileOrganizer.undoMoves(completed, policy: .neverModifyFiles))

                    // Undo moves everything back with zero loss
                    _ = try FileOrganizer.undoMoves(completed)
                    XCTAssertEqual(
                        listTokens(in: libRoot).values.sorted(),
                        expectedTokens.sorted(),
                        "seed=\(seed) round=\(round) undoOrganize lost tokens"
                    )
                    XCTAssertEqual(listTokens(in: libRoot), before, "every file back in its place, seed=\(seed) round=\(round) undo")
                }
            }
        }
    }

    // MARK: - 2. NewMusicInboxService Randomized Model (Scan, Filing, Collisions, Vanished Drives, Journal Relaunch, Undo)

    func testRandomizedInboxFilingCollisionsVanishedDrivesAndUndo() throws {
        let fm = FileManager.default
        let base = try TestAudioFixtures.makeTempDirectory(prefix: "RandInboxModel")
        defer { try? fm.removeItem(at: base) }

        for seed: UInt64 in [4001, 4002, 4003] {
            var rng = SplitMix64(seed: seed)
            for round in 0..<6 {
                let home = base.appendingPathComponent("s\(seed)-r\(round)", isDirectory: true)
                let inbox = home.appendingPathComponent("Inbox_\(Names.spell(rng.pick(Names.scripts), mode: rng.below(3)))", isDirectory: true)
                let library = home.appendingPathComponent("Lib_\(Names.spell(rng.pick(Names.scripts), mode: rng.below(3)))", isDirectory: true)
                let hiddenLib = home.appendingPathComponent(".HiddenLib", isDirectory: true)
                try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
                try fm.createDirectory(at: library, withIntermediateDirectories: true)

                var expectedTokens: Set<String> = []
                let albumCount = 1 + rng.below(2)
                for a in 0..<albumCount {
                    let artist = Names.spell(rng.pick(Names.scripts), mode: rng.below(3))
                    let album = Names.spell(rng.pick(Names.scripts), mode: rng.below(3)) + " \(a)"
                    let albumDir = inbox.appendingPathComponent("Batch_\(a)/\(album)", isDirectory: true)
                    try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

                    let songCount = 1 + rng.below(2)
                    for s in 1...songCount {
                        let title = Names.spell(rng.pick(Names.scripts), mode: rng.below(3))
                        let stem = "\(artist) - \(album) - \(String(format: "%02d", s)) \(title)"
                        let tok = "SONG-\(seed)-\(round)-\(a)-\(s)"
                        try tok.write(to: albumDir.appendingPathComponent("\(stem).mp3"), atomically: true, encoding: .utf8)
                        expectedTokens.insert(tok)

                        if rng.chance(50) {
                            let lrcTok = "LRC-\(seed)-\(round)-\(a)-\(s)"
                            try lrcTok.write(to: albumDir.appendingPathComponent("\(stem).lrc"), atomically: true, encoding: .utf8)
                            expectedTokens.insert(lrcTok)
                        }
                    }
                    if rng.chance(40) {
                        let covTok = "COVER-\(seed)-\(round)-\(a)"
                        try covTok.write(to: albumDir.appendingPathComponent("cover.jpg"), atomically: true, encoding: .utf8)
                        expectedTokens.insert(covTok)
                    }
                }

                let before = listTokens(in: inbox)
                let journalURL = home.appendingPathComponent("journal.json")
                let service = NewMusicInboxService(journalURL: journalURL)
                let pattern = "%albumartist%/%album%/%track:02d% %title%"
                let scanRes = try service.scan(watchFolders: [inbox], libraryRoot: library, organizePattern: pattern)
                guard !scanRes.albumGroups.isEmpty else { continue }

                let filed = try service.fileIntoLibrary(groups: scanRes.albumGroups, libraryRoot: library, organizePattern: pattern)
                let afterFile = (Array(listTokens(in: inbox).values) + Array(listTokens(in: library).values)).sorted()
                XCTAssertEqual(afterFile, expectedTokens.sorted(), "seed=\(seed) round=\(round) filing lost tokens")

                switch round % 6 {
                case 0:
                    // Collision at original Inbox path before undo
                    if let first = filed.first?.trackMoves.first {
                        let srcURL = URL(fileURLWithPath: first.sourcePath)
                        try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let colTok = "COLLIDER-\(seed)-\(round)"
                        try colTok.write(to: srcURL, atomically: true, encoding: .utf8)
                        expectedTokens.insert(colTok)
                    }
                    _ = try service.undoLastFiling()
                case 1:
                    // Vanished drive -> undo must throw & preserve stack -> drive returns -> undo succeeds
                    try fm.moveItem(at: library, to: hiddenLib)
                    XCTAssertThrowsError(try service.undoLastFiling())
                    XCTAssertEqual(service.undoStackCount, 1)
                    try fm.moveItem(at: hiddenLib, to: library)
                    _ = try service.undoLastFiling()
                case 2:
                    // Vanished drive + colliding new file at every original Inbox path -> must throw & keep stack -> return & restore side-by-side!
                    try fm.moveItem(at: library, to: hiddenLib)
                    for tx in filed {
                        for m in tx.trackMoves {
                            let srcURL = URL(fileURLWithPath: m.sourcePath)
                            try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            let colTok = "VANISHED-COL-\(seed)-\(round)-\(UUID().uuidString)"
                            try colTok.write(to: srcURL, atomically: true, encoding: .utf8)
                            expectedTokens.insert(colTok)
                        }
                    }
                    XCTAssertThrowsError(try service.undoLastFiling())
                    XCTAssertEqual(service.undoStackCount, 1)
                    try fm.moveItem(at: hiddenLib, to: library)
                    _ = try service.undoLastFiling()
                case 3:
                    // One filed song deleted by user -> remaining files still undo cleanly
                    if let first = filed.first?.trackMoves.first, fm.fileExists(atPath: first.destinationPath) {
                        let removed = try String(contentsOfFile: first.destinationPath, encoding: .utf8)
                        try fm.removeItem(atPath: first.destinationPath)
                        expectedTokens.remove(removed)
                    }
                    _ = try service.undoLastFiling()
                case 4:
                    // Undo specific transaction by ID with collision
                    if let tx = filed.first {
                        if let first = tx.trackMoves.first {
                            let srcURL = URL(fileURLWithPath: first.sourcePath)
                            try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            let colTok = "TX-COL-\(seed)-\(round)"
                            try colTok.write(to: srcURL, atomically: true, encoding: .utf8)
                            expectedTokens.insert(colTok)
                        }
                        _ = try service.undoTransaction(id: tx.id)
                    }
                default:
                    // Journal relaunch persistence + undo
                    let relaunched = NewMusicInboxService(journalURL: journalURL)
                    XCTAssertGreaterThan(relaunched.undoStackCount, 0)
                    _ = try relaunched.undoLastFiling()
                }

                let afterUndo = (Array(listTokens(in: inbox).values) + Array(listTokens(in: library).values)).sorted()
                if round % 6 == 1 || round % 6 == 5 { XCTAssertEqual(listTokens(in: inbox), before, "every file back in its place, seed=\(seed) round=\(round) inbox undo") }
                XCTAssertEqual(afterUndo, expectedTokens.sorted(), "seed=\(seed) round=\(round) undo lost tokens")
            }
        }
    }
}
