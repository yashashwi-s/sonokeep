import Foundation
@testable import SonoKeepCore
func sync(_ here: LibraryDatabase, _ there: LibraryDatabase) async throws {
  let l = try await here.fetchLocalSidecarBundle(), i = try await there.fetchLocalSidecarBundle()
  let m = SidecarMergeEngine.merge(local: l, incoming: i)
  try await here.applyMergedSidecarBundle(m); try await there.applyMergedSidecarBundle(m)
}
let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory()
let song = Track(filePath: "/m/a.flac", format: .flac, title: "A")
try await mac.upsertTracks([song]); try await phone.upsertTracks([song])
let note = TrackMarginalia(trackID: song.id, timestampSeconds: 1, note: "Listen", createdAt: Date(timeIntervalSinceNow: -3600))
let kind = SidecarMergeEngine.EntityKind.marginalia
try await mac.upsertTrackMarginalia(note)
try await sync(mac, phone)
// deleteTrackMarginalia
try await mac.deleteTrackMarginalia(id: note.id)
try await mac.upsertSidecarTombstone(SidecarTombstone(entityKind: kind, entityID: note.id.uuidString, deletedAt: Date(), trackID: song.id))
try await sync(mac, phone)
// the undo of ebe0171
try await mac.deleteSidecarTombstone(entityKind: kind, entityID: note.id.uuidString)
try await mac.upsertTrackMarginalia(note)
print("after undo:", try await mac.fetchTrackMarginalia(trackID: song.id).count)
try await sync(mac, phone)
print("after next sync, mac:", try await mac.fetchTrackMarginalia(trackID: song.id).count, "phone:", try await phone.fetchTrackMarginalia(trackID: song.id).count)
// repaired: newer updatedAt
var again = note; again.updatedAt = Date()
try await mac.deleteSidecarTombstone(entityKind: kind, entityID: note.id.uuidString)
try await mac.upsertTrackMarginalia(again)
try await sync(mac, phone)
print("with updatedAt = now, mac:", try await mac.fetchTrackMarginalia(trackID: song.id).count, "phone:", try await phone.fetchTrackMarginalia(trackID: song.id).count)
// a song of a folder removed meanwhile
var t = Track(filePath: "/x/b.flac", format: .flac, title: "B"); t.sourceID = UUID()
do { try await mac.upsertTracks([t]); print("removed folder: song saved") } catch { print("removed folder:", error) }
