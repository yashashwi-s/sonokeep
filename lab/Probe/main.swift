import Foundation
@testable import SonoKeepCore
let db = try LibraryDatabase.inMemory()
let id = UUID()
// 1. A song in the library. The scan reads its changed file now (existing row fetched, file values merged in).
try await db.upsertTracks([Track(id: id, filePath: "/m/a.flac", title: "Old title")])
var scanned = try await db.fetchTrack(id: id)!
scanned.title = "Title from the file"
// 2. Meanwhile the user edits the title. commitTagEditsInternal (library-only, the default) sets userEditedFields, never tagsUpdatedAt.
var edited = try await db.fetchTrack(id: id)!
edited.title = "Typed by hand"; edited.userEditedFields = ["title"]
try await db.upsertTracks([edited])
// 3. The scan saves its batch.
try await db.upsertScannedTracks([scanned])
let after = try await db.fetchTrack(id: id)!
print("EDIT  expected 'Typed by hand' [title], got '\(after.title)' \(after.userEditedFields)")
// Second: rating. 'scanned' is also what AppState shows afterwards (pendingUIPublishTracks gets the unmerged batch).
var shown = try await db.fetchTrack(id: id)!; let batch = [shown]
try await db.setRating(trackID: id, rating: 80)
try await db.upsertScannedTracks(batch); shown = batch[0]
let stored = try await db.fetchTrack(id: id)!
print("RATING stored \(stored.rating), shown by the app \(shown.rating)")
// Next tag edit starts from the shown row; AppState+TagWritingAndSnapshots.swift:527-530
var next = shown; next.genres = ["Jazz"]
next.ratingUpdatedAt = [next.ratingUpdatedAt, stored.ratingUpdatedAt].compactMap { $0 }.max()
if stored.rating != next.rating { next.ratingUpdatedAt = Date() }
try await db.upsertTracks([next])
print("RATING after the next tag edit: \(try await db.fetchTrack(id: id)!.rating) (user gave 80)")
