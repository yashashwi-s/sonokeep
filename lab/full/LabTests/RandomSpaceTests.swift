import BackgroundTasks
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepSync
@testable import SonoKeepIntegrations
@testable import SonoKeep

struct D { var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ p: Int) -> Bool { below(100) < p } }
final class Box: @unchecked Sendable { let l = NSLock(); var d: D; var trouble = 0; var chunks = 0; var covers = 0; var capacity: Int64 = 1 << 50
    var during: (@Sendable () -> Void)?
    init(_ s: UInt64) { d = D(s: s) }
    func below(_ n: Int) -> Int { l.withLock { d.below(n) } }
    func chance(_ p: Int) -> Bool { l.withLock { d.chance(p) } }
    func breaks(_ t: SyncMessageType) -> Bool { l.withLock { if t == .fileChunkReq { chunks += 1 }; if t == .artworkReq { covers += 1 }; return trouble > 0 && d.below(1000) < trouble } } }
final class Forward: SyncServerHandler, @unchecked Sendable { let m: MacCompanionSyncServer; init(_ m: MacCompanionSyncServer) { self.m = m }
    var serverPeerID: String { "mac" }; var serverDisplayName: String { "Mac" }; var serverDeviceModel: String { "Mac" }
    func handleHello(_ r: SyncHelloMessage, fromPeerID p: String) async throws -> SyncHelloMessage { try await m.handleHello(r, fromPeerID: p) }
    func handleScopeGet(_ r: SyncScopeGetMessage, fromPeerID p: String) async throws -> SyncScopeResponseMessage { try await m.handleScopeGet(r, fromPeerID: p) }
    func handleScopeUpdate(_ r: SyncScopeUpdateMessage, fromPeerID p: String) async throws -> SyncScopeResponseMessage { try await m.handleScopeUpdate(r, fromPeerID: p) }
    func handleChangeLog(_ r: SyncChangeLogRequestMessage, fromPeerID p: String) async throws -> SyncChangeLogResponseMessage { try await m.handleChangeLog(r, fromPeerID: p) }
    func handleMutationPush(_ r: SyncMutationPushMessage, fromPeerID p: String) async throws -> SyncMutationAckMessage { try await m.handleMutationPush(r, fromPeerID: p) }
    func handleFileChunk(_ r: SyncFileChunkRequestMessage, fromPeerID p: String) async throws -> SyncFileChunkResponseMessage { try await m.handleFileChunk(r, fromPeerID: p) }
    func handleArtwork(_ r: SyncArtworkRequestMessage, fromPeerID p: String) async throws -> SyncArtworkResponseMessage { try await m.handleArtwork(r, fromPeerID: p) }
    func handleStorageFull(_ n: SyncStorageFullMessage, fromPeerID p: String) async { await m.handleStorageFull(n, fromPeerID: p) }
    func didPairPeer(_ r: SyncPairingResult) async { await m.didPairPeer(r) }
    func handleSidecarSync(_ b: SKS3SidecarBundle, fromPeerID p: String) async throws -> SKS3SidecarBundle { try await m.handleSidecarSync(b, fromPeerID: p) }
}
@MainActor final class Idle: MobileIdleTimerControlling { var isIdleTimerDisabled = false }
final class Sub: MobileBGTaskSubmitting, @unchecked Sendable { func submit(_ r: BGTaskRequest) async throws {}; func cancel(identifier: String) {} }

@MainActor final class RandomSpaceTests: XCTestCase {
    func testNoHash() async throws {
        let w = try await W(1); try await w.add(); await w.sync()
        var t = Track(id: UUID(), filePath: w.songs.appendingPathComponent("x.mp3").path, format: .mp3, title: "X"); let d = w.bytes(); w.fit(&t, d)
        try await w.mac.upsertTracks([t]); await w.sync(); w.log.append("summary \(w.man.failedTransferSummary ?? "none")")
        try d.write(to: URL(fileURLWithPath: t.filePath)); for _ in 0..<3 { await w.sync() }
        let r = try await w.phone.fetchTrack(id: t.id); XCTAssertNotNil(r, "\(w.log)")
    }
    func testLeftOut() async throws {
        let w = try await W(1); for i in 0..<2 { var t = Track(id: UUID(), filePath: w.songs.appendingPathComponent("x\(i).mp3").path, format: .mp3, title: "X\(i)"); let d = w.bytes(); w.fit(&t, d); t.isLoved = i == 0; t.contentSHA256 = SyncSHA256.hashData(d); try d.write(to: URL(fileURLWithPath: t.filePath)); try await w.mac.upsertTracks([t]) }
        await w.man.updateScope(SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: try await w.mac.fetchAllTracks().first { $0.title == "X0" }!.fileSize + 10_000), forPeerID: "mac")
        await w.sync(); w.log.append("-- play the song left out")
        var t = try await w.mac.fetchAllTracks().first { $0.title == "X1" }!; t.playCount += 1; try await w.mac.upsertTracks([t])
        for _ in 0..<3 { await w.sync() }
        XCTFail("\(w.log)")
    }
    func testRandom() async throws {
        let e = ProcessInfo.processInfo.environment, first = UInt64(e["SONOKEEP_SYNC_SEED"] ?? "1")!, n = UInt64(e["SONOKEEP_SYNC_ROUNDS"] ?? "3")!
        for seed in first..<(first + n) {
            let w = try await W(seed); var p = try await w.run(); w.clean()
            if let i = p.firstIndex(where: { $0.hasPrefix("add") }) { p = Array(p[..<i].prefix(6)) + p[i...] }
            XCTAssertEqual(p, [], "seed \(seed)")
        }
    }
}
func dsize(_ u: URL) -> Int64 { ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: u.path + "/" + $1))?[.size] as? NSNumber)?.int64Value ?? 0) } }
@MainActor final class W {
    let dir: URL, box: Box, mac: LibraryDatabase, phone: LibraryDatabase, server: MacCompanionSyncServer, make: () -> MobileSyncManager; var man: MobileSyncManager
    var ep: NWEndpoint!; var log: [String] = []; var n = 0; var removed = Set<UUID>()
    let songs: URL, music: URL, staging: URL
    init(_ seed: UInt64) async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("RS-\(UUID().uuidString)"); songs = dir.appendingPathComponent("songs"); music = dir.appendingPathComponent("Music"); staging = dir.appendingPathComponent("Staging")
        for d in [songs, music, staging] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        box = Box(seed &* 7919); mac = try .inMemory(); phone = try .inMemory()
        server = MacCompanionSyncServer(database: mac, pskStore: InMemorySyncPSKStore(), transcodeCache: MacSyncTranscodeCache(cacheDirectory: dir.appendingPathComponent("cache")), stateDirectory: dir.appendingPathComponent("state"), serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac")
        let b = box, m = music, s = staging
        let sch = MobileSyncScheduler(database: phone, musicDirectoryURL: music, stagingDirectoryURL: staging, artworkCacheDirectoryURL: dir.appendingPathComponent("art"), transportMode: .tcpPool(lanes: 2), chunkSize: 32 * 1024, safetyReserveBytes: 0, availableBytesProvider: { b.capacity - dsize(m) - dsize(s) }, notificationCenter: NotificationCenter())
        let keys = InMemorySyncPSKStore(); make = { [phone, dir] in MobileSyncManager(database: phone, pskStore: keys, scheduler: sch, backgroundTasks: MobileSyncBackgroundTasks(idleTimer: Idle(), checkpointStore: MobileSyncCheckpointStore(checkpointURL: dir.appendingPathComponent("cp.json")), taskSubmitter: Sub()), stateDirectoryURL: dir, localPeerID: "phone", localDisplayName: "P", localDeviceModel: "P", notificationCenter: NotificationCenter(), observeAppLifecycle: false) }
        man = make()
        LabNet.shared.breaks = nil
        let port = LabNet.shared.add(Forward(server)); ep = .hostPort(host: .ipv4(.loopback), port: .init(rawValue: port)!)
        try await man.pair(with: SyncDiscoveredMac(peerID: "mac", displayName: "Mac", endpoint: ep, txtRecords: ["pair": "1"]), sixDigitCode: "123456")
        LabNet.shared.breaks = { b.breaks($0) }
        await man.updateScope(SyncScopeConfiguration(syncEntireLibrary: true), forPeerID: "mac")
    }
    func clean() { LabNet.shared.breaks = nil; try? FileManager.default.removeItem(at: dir) }
    func bytes() -> Data { let c = 60_000 + box.below(300_000); var d = D(s: UInt64(box.below(1 << 40))); var out = Data(capacity: c + 8); while out.count < c { withUnsafeBytes(of: d.next()) { out.append(contentsOf: $0) } }; return out }
    func add() async throws {
        n += 1; let f: AudioFormat = [.flac, .flac, .wav, .mp3, .mp3, .dsf][box.below(6)]
        var t = Track(id: UUID(), filePath: songs.appendingPathComponent("\(n).\(f.defaultFileExtension)").path, format: f, title: "T\(n)")
        t.album = "A\(box.below(3))"; t.isLossless = f.isLossless
        var data = bytes()
        if box.chance(25), let o = try await mac.fetchAllTracks().sorted(by: { $0.title < $1.title }).first(where: { $0.format == f }), let old = try? Data(contentsOf: URL(fileURLWithPath: o.filePath)) { data = old }
        try data.write(to: URL(fileURLWithPath: t.filePath)); fit(&t, data)
        if box.chance(70) { t.contentSHA256 = SyncSHA256.hashData(data) }
        if box.chance(30) { t.isLoved = true; t.lovedUpdatedAt = Date() }
        try await mac.upsertTracks([t]); log.append("add \(t.title) \(f) \(data.count)")
    }
    func fit(_ t: inout Track, _ d: Data) { t.fileSize = Int64(d.count); t.durationSeconds = max(0.1, (Double(d.count) / 3 - 96_000) / 32_000 * (0.7 + Double(box.below(60)) / 100)) }
    func pick(_ db: LibraryDatabase) async throws -> Track? { let a = try await db.fetchAllTracks().sorted { $0.title < $1.title }; return a.isEmpty ? nil : a[box.below(a.count)] }
    func op() async throws {
        switch box.below(ProcessInfo.processInfo.environment["OLD"] == nil ? 14 : 12) {
        case 12: man = make(); man.setDirectEndpoint(ep, forPeerID: "mac"); try await man.reloadPairedPeers(); log.append("restart")
        case 13: if var t = try await pick(mac) { let away = t.filePath + ".away"; if t.isOffline { try FileManager.default.moveItem(atPath: away, toPath: t.filePath) } else { try FileManager.default.moveItem(atPath: t.filePath, toPath: away) }; t.isOffline.toggle(); try await mac.upsertTracks([t]); log.append("away \(t.isOffline) \(t.title)") }
        case 0, 1, 2: try await add()
        case 3: if let t = try await pick(mac), !t.isOffline { try await mac.deleteTracks(ids: [t.id]); try? FileManager.default.removeItem(atPath: t.filePath); log.append("macdel \(t.title)") }
        case 4: if var t = try await pick(mac), !t.isOffline { let d = bytes(); try d.write(to: URL(fileURLWithPath: t.filePath)); fit(&t, d); t.contentSHA256 = SyncSHA256.hashData(d); t.comment = "\(n)"; try await mac.upsertTracks([t]); log.append("retag \(t.title)") }
        case 5: if var t = try await pick(mac) { let d = Data("cover\(box.below(1000))".utf8), h = SyncSHA256.hashData(d); try await mac.saveArtwork(hash: h, mimeType: "image/png", width: 1, height: 1, data: d); t.artworkHash = h; t.hasFrontCover = true; try await mac.upsertTracks([t]); log.append("cover \(t.title)") }
        case 6: if var t = try await pick(mac) { t.playCount += 1; try await mac.upsertTracks([t]); log.append("play \(t.title)") }
        case 7: if let t = try await pick(phone) { try await phoneDelete(t) }
        case 8, 9, 10: await scope()
        default: box.capacity = box.chance(40) ? 1 << 50 : Int64(200_000 + box.below(1_500_000)); log.append("disk \(box.capacity)")
        }
    }
    func phoneDelete(_ t: Track) async throws { _ = try await phone.deleteMobileTracks(ids: [t.id], managedDirectory: music); man.noteTracksRemovedOnDevice([t.id]); removed.insert(t.id); log.append("phonedel \(t.title)") }
    func scope() async {
        var s = man.scope(forPeerID: "mac")
        if box.chance(50) { s.saveSpaceTranscodeAAC256.toggle() } else { s.spaceLimitBytes = box.chance(30) ? nil : Int64(200_000 + box.below(1_500_000)) }
        if s != man.scope(forPeerID: "mac") { removed = [] }; log.append("scope \(s.spaceLimitBytes ?? 0) \(s.saveSpaceTranscodeAAC256) was \(man.scope(forPeerID: "mac").spaceLimitBytes ?? 0) \(man.scope(forPeerID: "mac").saveSpaceTranscodeAAC256) \(box.trouble)")
        await man.updateScope(s, forPeerID: "mac")
    }
    @discardableResult func sync() async -> Bool {
        do { let r = try await man.syncWithPeer(peerID: "mac", endpoint: ep); log.append("sync \(r.downloadedAudioCount)/\(r.deduplicatedAudioCount) f\(r.failedTrackCount) \(man.failedTransferSummary ?? "")"); return true } catch { log.append("sync ! \(error)"); return false }
    }
    func check(_ p: inout [String], _ where_: String) async throws {
        for t in try await phone.fetchAllTracks() {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: t.filePath)) else { p.append("\(where_): \(t.title) has no file"); continue }
            if t.filePath.hasSuffix("-aac256.m4a") { if d.prefix(3) != Data("AAC".utf8) || t.format != .aac { p.append("\(where_): \(t.title) \(t.format) is no AAC") } }
            else if SyncSHA256.hashData(d) != t.contentSHA256 { p.append("\(where_): \(t.title) other audio") }
        }
    }
    func run() async throws -> [String] {
        var p: [String] = []
        for _ in 0..<(2 + box.below(6)) { try await add() }
        for _ in 0..<(3 + box.below(6)) {
            for _ in 0..<box.below(4) { try await op() }
            box.trouble = box.chance(50) ? 0 : 5 + box.below(60)
            let before = dsize(music) + dsize(staging)
            var task: Task<Void, Error>?
            if box.chance(25) { task = Task { for _ in 0..<self.box.below(60) { await Task.yield() }; if self.box.chance(50) { await self.scope() } else if let t = try await self.pick(self.phone) { try await self.phoneDelete(t) } } }
            let limit = man.scope(forPeerID: "mac").spaceLimitBytes ?? 0, cap = box.capacity
            await sync(); box.trouble = 0; log.append(" size \(before) \(dsize(music))+\(dsize(staging)) mac \(try await mac.fetchSyncPeer(peerID: "phone")!.scope.spaceLimitBytes ?? 0)")
            let after = dsize(music) + dsize(staging)
            if limit > 0, task == nil, after > max(before, limit) { p.append("limit \(limit) but \(before) -> \(after)") }
            if after > max(before, cap) { p.append("disk \(cap) but \(before) -> \(after)") }
            _ = try await task?.value
            try await check(&p, "sync")
            if !p.isEmpty { return p + log }
        }
        box.capacity = 1 << 50
        if box.chance(50) {
            for _ in 0..<4 { await sync() }
            let c = box.chunks, v = box.covers; await sync()
            if box.chunks != c || box.covers != v { p.append("with its limit it still loads \(box.chunks - c) chunks, \(box.covers - v) covers") }
        }
        var s = man.scope(forPeerID: "mac"); s.spaceLimitBytes = nil; log.append("no limit"); await man.updateScope(s, forPeerID: "mac")
        let limitWas = log.contains { $0.hasPrefix("scope") }
        _ = limitWas
        for _ in 0..<3 { if await !sync() { p.append("calm sync failed") } }
        try await check(&p, "end")
        let here = Dictionary(uniqueKeysWithValues: try await phone.fetchAllTracks().map { ($0.id, $0) })
        for m in try await mac.fetchAllTracks() where !m.isOffline {
            guard let t = here[m.id] else { if !removed.contains(m.id) { p.append("\(m.title) never came") }; continue }
            if t.contentSHA256 != m.contentSHA256 { p.append("\(m.title) is old") }
            if !s.saveSpaceTranscodeAAC256, t.format != m.format { p.append("\(m.title) is \(t.format), not \(m.format)") }
            if t.artworkHash != m.artworkHash, m.artworkHash != nil { p.append("\(m.title) old cover") }
            if let h = t.artworkHash, try await phone.fetchArtwork(hash: h) == nil { p.append("\(m.title) no cover") }
        }
        let used = Set(here.values.map { URL(fileURLWithPath: $0.filePath).lastPathComponent })
        for f in try FileManager.default.contentsOfDirectory(atPath: music.path) where f.hasSuffix("m4a") && !used.contains(f) { p.append("nobody's copy \(f.prefix(6))") }
        if dsize(staging) > 0 { p.append("half files stay") }
        let c = box.chunks, v = box.covers; await sync()
        if box.chunks != c || box.covers != v { p.append("still loads \(box.chunks - c) chunks \(box.covers - v) covers") }
        if let f = man.failedTransferSummary { p.append(f) }
        if !p.isEmpty { let m = man.persistedState.peerMetadata["mac"]!; log.append("STATE removed \(m.removedOnDeviceTrackIDs.count) full \(m.needsFullScopePull) unpushed \(m.hasUnpushedScopeChange) retry \(m.tracksToRetry.map(\.title)) resolved \(try await server.resolveScopedLibrary(scope: s).tracks.map(\.title)) offline \(try await mac.fetchAllTracks().filter(\.isOffline).map(\.title))") }; return p.isEmpty ? [] : p + log
    }
}
