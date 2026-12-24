import Foundation
@testable import SonoKeepCore
func wire<T: Codable>(_ v: T) throws -> T { let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return try d.decode(T.self, from: e.encode(v)) }

// 1. TAGS
var stuck = 0, macLost = 0, n = 200
for _ in 0..<n {
  let macID = UUID().uuidString, phoneID = UUID().uuidString
  let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory()
  let id = UUID()
  let base = Track(id: id, filePath: "/m/a.flac", title: "Orignal")
  try await mac.upsertTracks([base]); try await phone.upsertTracks([base])
  // phone edit (MobileTagUndo.commitMobileTagEdit)
  var p = try await phone.fetchTrack(id: id)!
  p.title = "Phone title"; p.userEditedFields = ["title"]
  p.tagsUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: p.tagsUpdatedAt)
  try await phone.upsertTracks([p])
  func push() async throws {
    let t = try await phone.fetchTrack(id: id)!
    let edit = try wire(SyncTrackTagEdit(trackID: id, userEditedFields: t.userEditedFields, updatedAt: t.tagsUpdatedAt ?? t.dateModified, originDeviceID: phoneID, title: t.title, genres: t.genres))
    let o = SyncMergeEngine.mergeTagEdit(local: try await mac.fetchTrack(id: id)!, localOriginDeviceID: macID, incoming: edit, writePolicy: .neverModifyFiles)
    if o.didChange { try await mac.upsertTracks([o.mergedTrack]) }
  }
  func pull() async throws {
    let r = try wire(try await mac.fetchTrack(id: id)!)
    try await phone.upsertTracks([Phone.mergeRemoteTrackIntoLocal(local: try await phone.fetchTrack(id: id)!, remote: r, remoteOrigin: macID, localPeerID: phoneID)])
  }
  try await push(); try await pull()
  // Mac corrects the title (commitTagEditsInternal, library only: no tagsUpdatedAt)
  var m = try await mac.fetchTrack(id: id)!
  m.title = "Mac correction"; m.userEditedFields.insert("title"); try await mac.upsertTracks([m])
  try await pull()
  if try await phone.fetchTrack(id: id)!.title != "Mac correction" { stuck += 1 }
  // Later the phone only changes the genre
  var q = try await phone.fetchTrack(id: id)!
  q.genres = ["Jazz"]; q.userEditedFields.insert("genre"); q.tagsUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: q.tagsUpdatedAt)
  try await phone.upsertTracks([q]); try await push()
  if try await mac.fetchTrack(id: id)!.title != "Mac correction" { macLost += 1 }
}
print("TAGS of \(n) pairs of devices: Mac correction never reaches phone \(stuck); Mac's own title replaced after a genre edit on the phone \(macLost)")
// 1b older phone edit against newer Mac edit
do {
  let t0 = Date().addingTimeInterval(-86400)
  var m = Track(filePath: "/m/b.flac", title: "Newer Mac title"); m.userEditedFields = ["title"]
  let o = SyncMergeEngine.mergeTagEdit(local: m, localOriginDeviceID: "m", incoming: SyncTrackTagEdit(trackID: m.id, userEditedFields: ["title"], updatedAt: t0, originDeviceID: "p", title: "Yesterday on phone"), writePolicy: .neverModifyFiles)
  print("TAGS Mac edit today, phone edit yesterday, synced now: Mac shows '\(o.mergedTrack.title)'")
}
// 2. PLAYLIST
do {
  let phone = try LibraryDatabase.inMemory(), mac = try LibraryDatabase.inMemory()
  let songs = (1...4).map { Track(filePath: "/m/\($0).flac", title: "\($0)") }
  try await phone.upsertTracks(songs); try await mac.upsertTracks(songs)
  let pl = ManualPlaylist(name: "Road trip", trackIDs: songs.map(\.id), dateCreated: Date().addingTimeInterval(-999), dateModified: Date().addingTimeInterval(-900))
  try await mac.upsertManualPlaylist(pl); try await phone.upsertManualPlaylist(pl)
  let synced = SyncPlaylistSnapshot(playlistID: pl.id, name: pl.name, metadataUpdatedAt: pl.dateModified, originDeviceID: "mac", entries: pl.trackIDs.enumerated().map { SyncPlaylistEntry(trackID: $1, orderKey: Double($0 + 1) * 1000, addedAt: pl.dateCreated, updatedAt: pl.dateModified, originDeviceID: "mac") })
  _ = try await phone.deleteMobileTracks(ids: [songs[0].id, songs[1].id], managedDirectory: nil)   // free space on the phone
  var edited = try await phone.fetchManualPlaylist(id: pl.id)!
  print("PLAYLIST on phone after deleting 2 songs: \(edited.trackIDs.count); change log playlist rows: \(try await phone.fetchChangeLog(afterSeq: 0).filter { $0.entityType == .manualPlaylist }.count)")
  edited.name = "Road trip 2026"; edited.dateModified = Date(); try await phone.upsertManualPlaylist(edited) // editMobilePlaylist
  let sent = try wire(synced.reconciled(with: try await phone.fetchManualPlaylist(id: pl.id)!, originDeviceID: "phone"))
  let merged = SyncMergeEngine.mergePlaylist(local: synced.reconciled(with: try await mac.fetchManualPlaylist(id: pl.id)!, originDeviceID: "mac"), remote: sent)
  try await mac.upsertManualPlaylist(merged.toManualPlaylist())
  print("PLAYLIST on Mac after renaming it on the phone: \(try await mac.fetchManualPlaylist(id: pl.id)!.trackIDs.count) of 4 songs")
}
// 3. BOOKMARK rename / undo
do {
  let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory(); let t = Track(filePath: "/m/a.flac")
  try await mac.upsertTracks([t]); try await phone.upsertTracks([t])
  var b = TrackBookmark(trackID: t.id, trackPath: "/m/a.flac", positionSeconds: 60, name: "Bookmark 1")
  try await mac.upsertBookmark(b); try await phone.upsertBookmark(b)
  func sync() async throws {
    let p = try await phone.fetchLocalSidecarBundle(originDeviceID: "p"), m = try await mac.fetchLocalSidecarBundle(originDeviceID: "m")
    let r = SidecarMergeEngine.merge(local: m, incoming: p); try await mac.applyMergedSidecarBundle(r)
    try await phone.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: p, incoming: r))
  }
  b.name = "Guitar solo"; try await mac.upsertBookmark(b); try await sync()
  print("BOOKMARK renamed on Mac; phone: \(try await phone.fetchAllBookmarks().map(\.name)) mac: \(try await mac.fetchAllBookmarks().map(\.name))")
}
// 4. DRIVE away during the first sync
do {
  let mac = try LibraryDatabase.inMemory(); let src = LibrarySource(name: "Drive", rootPath: "/Volumes/Music")
  try await mac.upsertSource(src)
  try await mac.upsertTracks((1...3).map { Track(sourceID: src.id, filePath: "/Volumes/Music/\($0).flac") } + [Track(filePath: "/m/in.flac")])
  try await mac.markSourceOffline(sourceID: src.id, isOffline: true)
  let sent = try await mac.fetchAllTracks().filter { !$0.isOffline }.count, seq = try await mac.latestChangeLogSeq()
  try await mac.markSourceOffline(sourceID: src.id, isOffline: false)
  let manifestOffline = try await mac.fetchScanManifest(sourceID: src.id).values.flatMap { $0 }.filter(\.isOffline).count
  print("DRIVE first sync sends \(sent) of 4 songs; drive back: \(try await mac.fetchAllTracks().filter { !$0.isOffline }.count) online, change log rows after the phone's position: \(try await mac.fetchChangeLog(afterSeq: seq).count); rows the scan would still see as offline: \(manifestOffline)")
  let p = ManualPlaylist(name: "P", trackIDs: [(try await mac.fetchAllTracks()).first { $0.sourceID == src.id }!.id]); try await mac.upsertManualPlaylist(p)
  let s2 = try await mac.latestChangeLogSeq()
  try await mac.deleteSource(id: src.id, deleteTracks: true)
  print("REMOVE FOLDER with songs: change log rows \(try await mac.fetchChangeLog(afterSeq: s2).count), songs left \(try await mac.fetchAllTracks().count)")
}
// 5. BOOKMARK / RECORD deleted on the phone's lists (database call only, no deletion mark), and undo on Mac
do {
  let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory(); let t = Track(filePath: "/m/a.flac")
  try await mac.upsertTracks([t]); try await phone.upsertTracks([t])
  let b = TrackBookmark(trackID: t.id, trackPath: "/m/a.flac", positionSeconds: 60, name: "B"), e = PhysicalEdition(artist: "A", title: "LP", format: .lp12)
  try await mac.upsertBookmark(b); try await mac.upsertPhysicalEdition(e)
  func sync() async throws {
    let p = try await phone.fetchLocalSidecarBundle(originDeviceID: "p"), m = try await mac.fetchLocalSidecarBundle(originDeviceID: "m")
    let r = SidecarMergeEngine.merge(local: m, incoming: p); try await mac.applyMergedSidecarBundle(r)
    try await phone.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: p, incoming: r))
  }
  try await sync()
  try await phone.deleteBookmark(id: b.id); try await phone.deletePhysicalEdition(id: e.id)
  try await sync()
  print("DELETED on phone, after next sync: bookmarks \(try await phone.fetchAllBookmarks().count), records \(try await phone.fetchAllPhysicalEditions().count)")
  let q = SavedQueue(name: "Q", trackIDs: [t.id]); try await mac.upsertSavedQueue(q); try await sync()
  try await mac.deleteBookmark(id: b.id); try await mac.upsertSidecarTombstone(SidecarTombstone(entityKind: "bookmark", entityID: b.id.uuidString, deletedAt: Date(), trackID: t.id))
  try await mac.deleteSavedQueue(id: q.id); try await mac.upsertSidecarTombstone(SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.savedQueue, entityID: q.id.uuidString, deletedAt: Date()))
  try await sync()
  try await mac.deleteSidecarTombstone(entityKind: "bookmark", entityID: b.id.uuidString); try await mac.upsertBookmark(b)
  try await mac.deleteSidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.savedQueue, entityID: q.id.uuidString); try await mac.upsertSavedQueue(q)
  let before = (try await mac.fetchAllBookmarks().count, try await mac.fetchSavedQueues().count)
  try await sync()
  print("UNDO on Mac after a sync: bookmarks/sessions \(before), after the next sync (\(try await mac.fetchAllBookmarks().count), \(try await mac.fetchSavedQueues().count))")
}
// 6. BACKUP restored on the Mac
do {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let a = dir.appendingPathComponent("a.sqlite"), b = dir.appendingPathComponent("b.sqlite")
  let mac = try LibraryDatabase(url: a); let songs = (1...50).map { Track(filePath: "/m/\($0).flac", title: "\($0)") }
  try await mac.upsertTracks(Array(songs.prefix(20))); try await mac.upsertSyncPeer(SyncPeerRecord(peerID: "phone", displayName: "iPhone", deviceModel: "x"))
  try await mac.execBackup(to: b.path)
  try await mac.upsertTracks(songs); let phoneAt = try await mac.latestChangeLogSeq()
  let restored = try LibraryDatabase(url: b)
  for s in songs.prefix(20) { try await restored.setRating(trackID: s.id, rating: 100) }
  print("RESTORED BACKUP: phone paired in it: \(try await restored.fetchSyncPeers().count), 20 new ratings on the Mac, rows sent to the phone: \(try await restored.fetchChangeLog(afterSeq: phoneAt).count)")
}
