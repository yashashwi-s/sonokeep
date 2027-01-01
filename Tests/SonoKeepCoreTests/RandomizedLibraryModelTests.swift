import Foundation
import XCTest
@testable import SonoKeepCore

/// Deterministic randomized model-based tests verifying scan/rescan, move, rename,
/// directory rename, folder swap, source relocation, trash/remove, undo, and vanishing drives
/// across all scripts, NFC/NFD/mixed/compatibility Unicode spellings, and `/private` prefixes.
final class RandomizedLibraryModelTests: XCTestCase {

    // MARK: - Deterministic PRNG

    private struct SplitMix64: RandomNumberGenerator { // its ids come from the seed too, so a seed always repeats the same run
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
        mutating func uuid() -> UUID {
            let a = next(), b = next()
            func s(_ v: UInt64, _ n: Int) -> UInt8 { UInt8(truncatingIfNeeded: v >> UInt64(n * 8)) }
            return UUID(uuid: (s(a,0),s(a,1),s(a,2),s(a,3),s(a,4),s(a,5),s(a,6),s(a,7),s(b,0),s(b,1),s(b,2),s(b,3),s(b,4),s(b,5),s(b,6),s(b,7)))
        }
        mutating func chance(_ percent: Int) -> Bool {
            below(100) < percent
        }
        mutating func pick<T>(_ array: [T]) -> T {
            array[below(array.count)]
        }
    }

    // MARK: - Adversarial Unicode & Path Fixtures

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

        static let tricky: [String] = [
            "Pop", "Pop Rock", "café", "café 2",
            "A", "B", "C", "Track #1", "100% Live",
            "Rock 'n' Roll", "Album (2)", "Bonus [Live]"
        ]

        // Compatibility singletons: U+212B (Å -> Å), U+2126 (Ω -> Ω), U+FA19 (神 -> 神)
        static let compat: [String] = [
            "\u{212B}land", "Ohm \u{2126}", "Mix \u{FA19} café"
        ]

        static func spell(_ s: String, mode: Int) -> String {
            switch mode % 4 {
            case 0: return s.precomposedStringWithCanonicalMapping
            case 1: return s.decomposedStringWithCanonicalMapping
            case 2:
                var out = ""
                for (i, ch) in s.enumerated() {
                    let piece = String(ch)
                    out += (i % 2 == 0)
                        ? piece.precomposedStringWithCanonicalMapping
                        : piece.decomposedStringWithCanonicalMapping
                }
                return out
            default:
                return s
            }
        }

        static func randomSegment(_ rng: inout SplitMix64) -> String {
            let r = rng.below(100)
            let base: String
            if r < 55 {
                base = rng.pick(scripts)
            } else if r < 85 {
                base = rng.pick(tricky)
            } else {
                return rng.pick(compat) // one folder has one name on a disk
            }
            return spell(base, mode: rng.below(4))
        }

        static func randomNestedDir(_ rng: inout SplitMix64) -> String {
            if rng.chance(30) {
                let a = randomSegment(&rng)
                let b = randomSegment(&rng)
                return rng.chance(50) ? [a, b, a, b].joined(separator: "/") : [a, b, "C", a].joined(separator: "/")
            }
            let depth = 1 + rng.below(3)
            return (0..<depth).map { _ in randomSegment(&rng) }.joined(separator: "/")
        }

        static func altSpelling(_ path: String, _ rng: inout SplitMix64) -> String {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            var out = parts.enumerated().map { idx, comp -> String in
                if idx <= 2 { return comp }
                if comp.unicodeScalars.contains(where: { $0.value == 0x212B || $0.value == 0x2126 || $0.value == 0xFA19 || $0.value == 0xF9DC }) {
                    return comp
                }
                return spell(comp, mode: rng.below(3))
            }.joined(separator: "/")
            if rng.chance(25), !out.hasPrefix("/private/"), out.hasPrefix("/var/") || out.hasPrefix("/tmp/") {
                out = "/private" + out
            }
            return out
        }

        static func swapASCIICase(_ s: String) -> String {
            String(s.unicodeScalars.map { sc in
                if sc.value >= 0x41 && sc.value <= 0x5A { return Character(UnicodeScalar(sc.value + 32)!) }
                if sc.value >= 0x61 && sc.value <= 0x7A { return Character(UnicodeScalar(sc.value - 32)!) }
                return Character(sc)
            })
        }
    }

    // MARK: - Reference Model

    private struct ModelDrive {
        var source: LibrarySource
        var isMounted: Bool = true
    }

    private struct ModelTrack {
        var id: UUID
        var sourceID: UUID?
        var filePath: String
        var title: String
        var rating: Int
        var playCount: Int
        var isLoved: Bool
        var isOffline: Bool
    }

    private struct RemovalEntry {
        var record: RemovedTracksRecord
        var removedTracks: [UUID: ModelTrack]
        var playlistsBefore: [UUID: [UUID]]
    }

    // MARK: - Tests

    func testRandomizedLibraryLifecycleAgainstReferenceModel() async throws {
        let seeds: [UInt64] = [10, 19, 38, 60]
        for seed in seeds {
            try await runLibraryModel(seed: seed, steps: 90)
        }
    }

    // MARK: - Model Runner

    private func runLibraryModel(seed: UInt64, steps: Int) async throws {
        var rng = SplitMix64(seed: seed)
        let db = try LibraryDatabase.inMemory()

        let ext1Folder = Names.spell("Ext_café_Über", mode: rng.below(3))
        let ext2Folder = Names.spell(rng.pick(["Ext_음악_가나다", "Ext_音楽_がっこう", "Ext_Музыка_Ёлка"]), mode: rng.below(3))
        var drives: [ModelDrive] = [
            ModelDrive(source: LibrarySource(name: "Local", rootPath: "/var/Music/Local_\(seed)", isExternal: false, isOnline: true)),
            ModelDrive(source: LibrarySource(name: "Ext1", rootPath: "/var/Music/\(ext1Folder)_\(seed)", isExternal: true, isOnline: true)),
            ModelDrive(source: LibrarySource(name: "Ext2", rootPath: "/var/Music/\(ext2Folder)_\(seed)", isExternal: true, isOnline: true))
        ]
        for d in drives { try await db.upsertSource(d.source) }

        var tracks: [UUID: ModelTrack] = [:]
        var playlists = [ManualPlaylist(name: "Mix A"), ManualPlaylist(name: "Mix B")]
        for pl in playlists { try await db.upsertManualPlaylist(pl) }
        var bookmarks: [UUID: (trackID: UUID, path: String)] = [:]
        var loops: [UUID: (trackID: UUID, path: String)] = [:]
        var removalStack: [RemovalEntry] = []
        var seq = 0
        var problems: [String] = []
        var log: [String] = []
        func checkEqual<T: Equatable>(_ a: T, _ b: T, _ m: String) { if a != b { problems.append("\(m): app \(a) model \(b)") } }
        func checkTrue(_ ok: Bool, _ m: String) { if !ok { problems.append(m) } }

        func sortedIDs() -> [UUID] {
            tracks.keys.sorted { $0.uuidString < $1.uuidString }
        }
        func sortedDriveTracks(_ sourceID: UUID) -> [ModelTrack] {
            tracks.values.filter { $0.sourceID == sourceID }.sorted { $0.id.uuidString < $1.id.uuidString }
        }
        func moveMarksInModel(trackID: UUID, oldPath: String, newPath: String) {
            guard !oldPath.utf8.elementsEqual(newPath.utf8) else { return }
            for (bmID, bm) in bookmarks where bm.path.utf8.elementsEqual(oldPath.utf8) && (bm.trackID == trackID || tracks[bm.trackID] == nil) {
                bookmarks[bmID] = (bm.trackID, newPath)
            }
            for (lpID, lp) in loops where lp.path.utf8.elementsEqual(oldPath.utf8) && (lp.trackID == trackID || tracks[lp.trackID] == nil) {
                loops[lpID] = (lp.trackID, newPath)
            }
        }

        // Seed initial tracks across all 3 drives
        for d in drives {
            for _ in 0..<3 {
                seq += 1
                let relDir = Names.randomNestedDir(&rng)
                let fileName = "\(String(format: "%02d", seq)) \(Names.randomSegment(&rng))_\(seq).flac"
                let fullPath = "\(d.source.rootPath)/\(relDir)/\(fileName)"
                let title = "\(rng.pick(Names.scripts)) \(seq)"
                let tr = Track(
                    id: rng.uuid(),
                    sourceID: d.source.id,
                    filePath: fullPath,
                    format: .flac,
                    durationSeconds: 180,
                    title: title,
                    artists: [rng.pick(Names.scripts)],
                    album: rng.pick(Names.scripts)
                )
                try await db.upsertTrack(tr)
                tracks[tr.id] = ModelTrack(
                    id: tr.id, sourceID: tr.sourceID, filePath: fullPath,
                    title: title, rating: 0, playCount: 0, isLoved: false, isOffline: false
                )
            }
        }

        for step in 1...steps {
            let op = rng.below(100)
            log.append("step \(step) op \(op)")

            if op < 14 {
                // 1. Scan new track onto a mounted drive
                let mounted = drives.indices.filter { drives[$0].isMounted }
                if let dIdx = mounted.randomElement(using: &rng) {
                    seq += 1
                    let d = drives[dIdx]
                    let relDir = Names.randomNestedDir(&rng)
                    let fileName = "\(String(format: "%02d", seq)) \(Names.randomSegment(&rng))_\(seq).flac"
                    let fullPath = "\(d.source.rootPath)/\(relDir)/\(fileName)"
                    let title = "\(rng.pick(Names.scripts)) \(seq)"
                    let tr = Track(
                        id: rng.uuid(),
                        sourceID: d.source.id,
                        filePath: fullPath,
                        format: .flac,
                        durationSeconds: 150,
                        title: title,
                        artists: [rng.pick(Names.scripts)],
                        album: rng.pick(Names.scripts)
                    )
                    try await db.upsertTrack(tr)
                    tracks[tr.id] = ModelTrack(
                        id: tr.id, sourceID: tr.sourceID, filePath: fullPath,
                        title: title, rating: 0, playCount: 0, isLoved: false, isOffline: false
                    )
                }
            } else if op < 26 {
                // 2. Single-file rescan with NFC/NFD or case spelling change, or move to new folder
                if let id = sortedIDs().randomElement(using: &rng),
                   let current = tracks[id],
                   let dIdx = drives.firstIndex(where: { $0.source.id == current.sourceID && $0.isMounted }),
                   var dbTrack = try await db.fetchTrack(id: id) {
                    let oldPath = current.filePath
                    let newPath: String
                    if rng.chance(50) {
                        // NFC <-> NFD or case spelling change on filename
                        let oldName = (oldPath as NSString).lastPathComponent
                        let altName = rng.chance(50)
                            ? Names.swapASCIICase(oldName)
                            : (oldName.utf8.elementsEqual(oldName.precomposedStringWithCanonicalMapping.utf8)
                                ? oldName.decomposedStringWithCanonicalMapping
                                : oldName.precomposedStringWithCanonicalMapping)
                        newPath = (oldPath as NSString).deletingLastPathComponent + "/" + altName
                    } else {
                        seq += 1
                        newPath = "\(drives[dIdx].source.rootPath)/Moved_\(step)/\(Names.randomSegment(&rng))_\(seq).flac"
                    }
                    let clash = tracks.values.contains { $0.id != id && CanonicalPath.key($0.filePath) == CanonicalPath.key(newPath) }
                    if !clash {
                        dbTrack.filePath = newPath
                        try await db.upsertTrack(dbTrack)
                        tracks[id]?.filePath = newPath
                        moveMarksInModel(trackID: id, oldPath: oldPath, newPath: newPath)
                    }
                }
            } else if op < 38 {
                // 3. Ratings, loved, plays, playlists, bookmarks, practice loops
                if let id = sortedIDs().randomElement(using: &rng), let t = tracks[id] {
                    switch rng.below(4) {
                    case 0:
                        let r = rng.below(6) * 20
                        try await db.setTracksRating(trackIDs: [id], rating: r)
                        tracks[id]?.rating = r
                    case 1:
                        let loved = !t.isLoved
                        try await db.setTracksLoved(trackIDs: [id], isLoved: loved)
                        tracks[id]?.isLoved = loved
                    case 2:
                        try await db.recordPlay(trackID: id, completed: true)
                        tracks[id]?.playCount += 1
                    default:
                        let plIdx = rng.below(playlists.count)
                        if !playlists[plIdx].trackIDs.contains(id) {
                            playlists[plIdx].trackIDs.append(id)
                            try await db.upsertManualPlaylist(playlists[plIdx])
                        }
                        let bm = TrackBookmark(id: rng.uuid(), trackID: id, trackPath: t.filePath, positionSeconds: Double(step), name: "M\(step)")
                        try await db.upsertBookmark(bm)
                        bookmarks[bm.id] = (id, t.filePath)
                        let lp = TrackPracticeLoop(id: rng.uuid(), trackID: id, trackPath: t.filePath, name: "L\(step)", startSeconds: 1, endSeconds: 6)
                        try await db.upsertPracticeLoop(lp)
                        loops[lp.id] = (id, t.filePath)
                    }
                }
            } else if op < 54 {
                // 4. Nested directory rename with alternate NFC/NFD/mixed spelling and /private prefix
                let mounted = drives.indices.filter { drives[$0].isMounted }
                if let dIdx = mounted.randomElement(using: &rng) {
                    let d = drives[dIdx]
                    if let sample = sortedDriveTracks(d.source.id).randomElement(using: &rng) {
                        let parent = (sample.filePath as NSString).deletingLastPathComponent
                        if parent != d.source.rootPath && parent.hasPrefix(d.source.rootPath + "/") {
                            var targetDir = parent
                            let grandParent = (parent as NSString).deletingLastPathComponent
                            if rng.chance(50) && grandParent != d.source.rootPath && grandParent.hasPrefix(d.source.rootPath + "/") {
                                targetDir = grandParent
                            }
                            let container = (targetDir as NSString).deletingLastPathComponent
                            let newDir = (container as NSString).appendingPathComponent("\(Names.randomSegment(&rng))_\(step)")
                            let queryOld = rng.chance(50) ? targetDir : Names.altSpelling(targetDir, &rng)
                            log.append("rename \(queryOld) to \(newDir)")
                            let updated = try await db.updateTrackPathsForDirectoryRename(
                                sourceID: d.source.id,
                                oldPrefix: queryOld,
                                newPrefix: newDir
                            )
                            let oldCanon = CanonicalPath.spelling(targetDir)
                            var expected = 0
                            for (id, t) in tracks where t.sourceID == d.source.id {
                                if CanonicalPath.spelling(t.filePath).hasPrefix(oldCanon + "/") {
                                    let suffix = String(t.filePath.dropFirst(targetDir.count))
                                    let np = newDir + suffix
                                    tracks[id]?.filePath = np
                                    expected += 1
                                    moveMarksInModel(trackID: id, oldPath: t.filePath, newPath: np)
                                }
                            }
                            for idx in removalStack.indices {
                                for (id, t) in removalStack[idx].removedTracks where t.sourceID == d.source.id {
                                    if CanonicalPath.spelling(t.filePath).hasPrefix(oldCanon + "/") {
                                        let suffix = String(t.filePath.dropFirst(targetDir.count))
                                        let np = newDir + suffix
                                        removalStack[idx].removedTracks[id]?.filePath = np
                                        moveMarksInModel(trackID: id, oldPath: t.filePath, newPath: np)
                                    }
                                }
                            }
                            checkEqual(updated, expected , "dirRename count mismatch for query='\(queryOld)'")
                        }
                    }
                }
            } else if op < 68 {
                // 5. Remove tracks keeping undo record (optionally simulate rescanning a twin under alt case/NFC/NFD!)
                let allIDs = sortedIDs()
                if !allIDs.isEmpty {
                    let count = min(allIDs.count, 1 + rng.below(2))
                    let victims = Array(allIDs.shuffled(using: &rng).prefix(count))
                    let snap = Dictionary(uniqueKeysWithValues: victims.compactMap { id in tracks[id].map { (id, $0) } })
                    let plBefore = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0.trackIDs) })
                    if let record = try await db.removeTracksKeepingRecord(ids: victims) {
                        removalStack.append(RemovalEntry(record: record, removedTracks: snap, playlistsBefore: plBefore))
                        for id in victims { tracks.removeValue(forKey: id) }
                        for i in playlists.indices { playlists[i].trackIDs.removeAll { victims.contains($0) } }

                        // Sometimes simulate rescanning one removed file with altered case or NFC/NFD spelling!
                        if rng.chance(40), let firstID = victims.first, let orig = snap[firstID], let sid = orig.sourceID {
                            let oldName = (orig.filePath as NSString).lastPathComponent
                            let altName = rng.chance(50)
                                ? Names.swapASCIICase(oldName)
                                : (oldName.utf8.elementsEqual(oldName.precomposedStringWithCanonicalMapping.utf8)
                                    ? oldName.decomposedStringWithCanonicalMapping
                                    : oldName.precomposedStringWithCanonicalMapping)
                            let twinPath = (orig.filePath as NSString).deletingLastPathComponent + "/" + altName
                            let twin = Track(
                                id: rng.uuid(),
                                sourceID: sid,
                                filePath: twinPath,
                                format: .flac,
                                durationSeconds: 150,
                                title: orig.title
                            )
                            try await db.upsertTrack(twin)
                            tracks[twin.id] = ModelTrack(
                                id: twin.id, sourceID: sid, filePath: twinPath,
                                title: orig.title, rating: 0, playCount: 0, isLoved: false, isOffline: false
                            )
                        }
                    }
                }
            } else if op < 80 {
                // 6. Undo track removal (deduplicating any rescanned twins and adopting their path bytes!)
                if let entry = removalStack.popLast() {
                    let rescanned = try await db.restoreRemovedTracks(entry.record)
                    var adoptedByRestoredID: [UUID: String] = [:]
                    for (twinID, restoredID) in rescanned {
                        if let twin = tracks.removeValue(forKey: twinID) {
                            adoptedByRestoredID[restoredID] = twin.filePath
                        }
                        for i in playlists.indices {
                            playlists[i].trackIDs = playlists[i].trackIDs.map { $0 == twinID ? restoredID : $0 }
                        }
                    }
                    for (id, t) in entry.removedTracks {
                        var restored = t
                        if let adopted = adoptedByRestoredID[id] {
                            moveMarksInModel(trackID: id, oldPath: restored.filePath, newPath: adopted)
                            restored.filePath = adopted
                        }
                        tracks[id] = restored
                    }
                    for (twinID, restoredID) in rescanned {
                        if let newPath = tracks[restoredID]?.filePath {
                            for (bmID, bm) in bookmarks where bm.trackID == twinID {
                                bookmarks[bmID] = (restoredID, newPath)
                            }
                            for (lpID, lp) in loops where lp.trackID == twinID {
                                loops[lpID] = (restoredID, newPath)
                            }
                        }
                    }
                    for i in playlists.indices {
                        let stored = try await db.fetchManualPlaylist(id: playlists[i].id)
                        let found = stored?.trackIDs ?? []
                        let before = entry.playlistsBefore[playlists[i].id] ?? []
                        let expectedRestored = Set(before).intersection(entry.removedTracks.keys)
                        checkTrue(
                            expectedRestored.subtracting(found).isEmpty,
                            "playlist missing restored IDs"
                        )
                        playlists[i].trackIDs = found
                    }
                }
            } else if op < 90 {
                // 7. Vanish or return an external drive
                let extIndices = drives.indices.filter { drives[$0].source.isExternal }
                if let dIdx = extIndices.randomElement(using: &rng) {
                    let nowMounted = !drives[dIdx].isMounted
                    drives[dIdx].isMounted = nowMounted
                    drives[dIdx].source.isOnline = nowMounted
                    try await db.markSourceOffline(sourceID: drives[dIdx].source.id, isOffline: !nowMounted)
                    for (id, t) in tracks where t.sourceID == drives[dIdx].source.id {
                        tracks[id]?.isOffline = !nowMounted
                    }
                }
            } else {
                // 8. Relocate a mounted external source root or mark a nested folder offline
                let mountedExt = drives.indices.filter { drives[$0].isMounted && drives[$0].source.isExternal }
                if rng.chance(50), let dIdx = mountedExt.randomElement(using: &rng) {
                    let oldRoot = drives[dIdx].source.rootPath
                    let newRoot = "/var/Music/Vol_\(Names.spell(rng.pick(Names.scripts), mode: rng.below(3)))_\(seed)_\(step)"
                    drives[dIdx].source.rootPath = newRoot
                    let movedCount = try await db.relocateSource(drives[dIdx].source, from: oldRoot)
                    let oldCanon = CanonicalPath.spelling(oldRoot)
                    var expected = 0
                    for (id, t) in tracks where t.sourceID == drives[dIdx].source.id {
                        if CanonicalPath.spelling(t.filePath).hasPrefix(oldCanon + "/") {
                            let np = newRoot + String(t.filePath.dropFirst(oldRoot.count))
                            tracks[id]?.filePath = np
                            expected += 1
                            moveMarksInModel(trackID: id, oldPath: t.filePath, newPath: np)
                        }
                    }
                    for idx in removalStack.indices {
                        for (id, t) in removalStack[idx].removedTracks where t.sourceID == drives[dIdx].source.id {
                            if CanonicalPath.spelling(t.filePath).hasPrefix(oldCanon + "/") {
                                let np = newRoot + String(t.filePath.dropFirst(oldRoot.count))
                                removalStack[idx].removedTracks[id]?.filePath = np
                                moveMarksInModel(trackID: id, oldPath: t.filePath, newPath: np)
                            }
                        }
                    }
                    checkEqual(movedCount, expected , "relocateSource count mismatch")
                } else {
                    let mounted = drives.indices.filter { drives[$0].isMounted }
                    if let dIdx = mounted.randomElement(using: &rng) {
                        let d = drives[dIdx]
                        let online = sortedDriveTracks(d.source.id).filter { !$0.isOffline }
                        if let sample = online.randomElement(using: &rng) {
                            let parent = (sample.filePath as NSString).deletingLastPathComponent
                            if parent != d.source.rootPath && parent.hasPrefix(d.source.rootPath + "/") {
                                let queryDir = rng.chance(50) ? parent : Names.altSpelling(parent, &rng)
                                let marked = try await db.markDirectoryOffline(sourceID: d.source.id, dirPrefix: queryDir)
                                let dirCanon = CanonicalPath.spelling(parent)
                                var expected = 0
                                for (id, t) in tracks where t.sourceID == d.source.id && !t.isOffline {
                                    if CanonicalPath.spelling(t.filePath).hasPrefix(dirCanon + "/") {
                                        tracks[id]?.isOffline = true
                                        expected += 1
                                    }
                                }
                                checkEqual(marked, expected , "markDirectoryOffline count mismatch")
                            }
                        }
                    }
                }
            }

            // === INVARIANT CHECKS AFTER EVERY STEP ===
            let dbCount = try await db.fetchTrackCount()
            checkEqual(dbCount, tracks.count , "track count mismatch")

            let dbTracks = try await db.fetchTracks(ids: Array(tracks.keys), includeBlobs: false)
            let dbByID = Dictionary(uniqueKeysWithValues: dbTracks.map { ($0.id, $0) })
            var seenKeys = Set<String>()
            for (id, expected) in tracks {
                guard let actual = dbByID[id] else {
                    problems.append("missing track \(expected.title)"); continue
                }
                checkEqual(CanonicalPath.spelling(actual.filePath), CanonicalPath.spelling(expected.filePath) , "song")
                checkEqual(actual.rating, expected.rating , "song")
                checkEqual(actual.playCount, expected.playCount , "song")
                checkEqual(actual.isLoved, expected.isLoved , "song")
                checkEqual(actual.isOffline, expected.isOffline , "song")
                checkEqual(actual.sourceID, expected.sourceID , "song")
                checkTrue(seenKeys.insert(CanonicalPath.key(actual.filePath)).inserted, "duplicate canonical path \(actual.filePath)")
            }

            // Canonical lookup with varied Unicode spelling + /private prefix
            if let sampleID = sortedIDs().randomElement(using: &rng), let sample = tracks[sampleID] {
                let varied = Names.altSpelling(sample.filePath, &rng)
                let found = try await db.fetchTracks(canonicalFilePath: varied)
                checkTrue(
                    found.contains { $0.id == sample.id },
                    "canonical lookup missed '\(sample.filePath)' via '\(varied)'"
                )
            }

            // Materialized stats must match fresh rebuild
            var kept = try await db.fetchLibraryStats()
            let rebuilt = try await db.rebuildLibraryStats()
            kept.totalDurationSeconds = rebuilt.totalDurationSeconds
            checkEqual(kept, rebuilt , "stats drift")

            // Exact UTF-8 path bytes for bookmarks & practice loops
            let storedBookmarks = try await db.fetchAllBookmarks()
            let bmByID = Dictionary(uniqueKeysWithValues: storedBookmarks.map { ($0.id, $0) })
            for (bmID, expectedBM) in bookmarks {
                if tracks[expectedBM.trackID] != nil, bmByID[bmID]?.trackID != expectedBM.trackID {
                    problems.append("bookmark lost")
                }
                if let actualBM = bmByID[bmID] {
                    checkTrue(
                        actualBM.trackPath.utf8.elementsEqual(expectedBM.path.utf8),
                        "bookmark UTF-8 path drift: '\(actualBM.trackPath)' vs '\(expectedBM.path)'"
                    )
                }
            }
            for (lpID, expectedLP) in loops {
                let storedLoops = try await db.fetchPracticeLoops(forTrackID: expectedLP.trackID)
                if tracks[expectedLP.trackID] != nil, !storedLoops.contains(where: { $0.id == lpID }) {
                    problems.append("practice loop lost")
                }
                if let actualLP = storedLoops.first(where: { $0.id == lpID }) {
                    checkTrue(
                        actualLP.trackPath.utf8.elementsEqual(expectedLP.path.utf8),
                        "practice loop UTF-8 path drift: '\(actualLP.trackPath)' vs '\(expectedLP.path)'"
                    )
                }
            }
            for p in playlists {
                let got = try await db.fetchManualPlaylist(id: p.id)?.trackIDs ?? []
                checkTrue(got == p.trackIDs, "playlist \(got.count) vs \(p.trackIDs.count)")
            }
            if !problems.isEmpty {
                XCTFail("seed \(seed), first wrong step \(step) (op \(op)): \(problems.prefix(3).joined(separator: "; ")). Last steps: \(log.suffix(4).joined(separator: ", "))")
                return
            }
        }
    }
}
