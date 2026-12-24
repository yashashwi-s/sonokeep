# Second pair of eyes: what the other runs broke or missed

**Last green commit of claude/all: none yet.** 620d5e5: iPhone green, Mac red (see below).

How to use this file: the runs read it and repair their own area; this branch checks the repair afterwards.
States: open, fixed in <commit>, wrong (looked like a fault and is none).

## Faults
| nr | area | commit | file and line | what the user sees | proof | state |
|---|---|---|---|---|---|---|
| R-1 | ios | 5ccdc7c | iOS/Tests/MobileConnectTests.swift:412 | nothing (all iPhone tests failed to build) | check of 88f68ef: "cannot find 'MobileAudioEngine' in scope", the import of SonoKeepAudio was missing | fixed in 649a490, its check is still to come |
| R-2 | mac | 851a12b | Sources/SonoKeepUI/State/AppState.swift, `commitRoutedEQEdit`, near line 8635 | After dragging an equalizer slider with short pauses, Command-Z takes back pieces of the slider movement before the edit made earlier | The line used the function's own parameter `undoManager`; now it uses `undoManagerInFront`, so the `nil` that EQAndDSPView.swift:1806 passes on purpose (`registerUndo: false`) is ignored. `WaveKWorkspaceTests.testM4AndH2RoutedDeviceAndGenrePresetEditsPersistUndoAndRespectProtection` passes its own manager and expects `canUndo`: red in the check of 620d5e5. Repair: `let manager = undoManager` again, and pass `undoManager: undoManagerInFront` in `persistLiveEqualizerSettings` (AppState+Wave4.swift:126) | open |
| R-3 | mac | 4dead57 | Sources/SonoKeepUI/Studio/StudioState.swift:1484 | "Undo" in Customize can delete a saved layout for good, though only a small change should have been undone | 1. On Songs keep a setup: layout L1 is made. 2. Back to Songs with the palette. 3. In Customize change something of the layout (show the filters). 4. To L1 with the palette. 5. Undo in Customize: the entry belongs to Songs, but `left` is L1 and L1 is in `layoutsMadeByCustomize`, so L1 is deleted; no Redo is recorded on this way. Repair: keep the id of the created layout in the undo entry and delete only that one | open |
| R-4 | mac | 8712998 | Sources/SonoKeepUI/Browser/Wave2PowerViews.swift:1517 | In a second window the bookmark strip disappears while its new name is being typed | Command-D in a second window, Rename, type for 6 seconds. The timer lives in the first window's state, Rename cancels the second window's own task, which is always nil there. Repair: use `appState.musicRoot` for the task, and for clearing the strip with the cross | open |
| R-5 | mac | 4dead57 | Sources/SonoKeepUI/Studio/StudioState.swift:1485 | A setup that was undone comes back into the list of layouts | Keep a setup in a second window, choose its layout in the first window, Command-Z in the second, change the sorting in the first: it writes the deleted layout back. `deleteLayout` moves other windows away from the layout for this reason, the undo does not. Repair: the same loop over `otherWindows` | open |
| R-6 | ios | 685a19f, 27b2d1f | iOS/Sources/Import/MobileImportManager.swift:1403, 1471, 697-719 | Stop during "Rescan Linked Folders" deletes songs whose folder was renamed: they leave every playlist and lose hearts, ratings and plays (the files stay) | Link a folder of 300 songs, rename the artist's folder inside it in Files, rescan, Stop after 20. A moved song is only recognised when its new file is read. The other 280 are neither in `discoveredPaths` (new paths only) nor in `refreshedTrackIDs`, `isIncomplete` ignores the stop, so their IDs go to `staleTrackIDs` and `deleteTracks`. Repair: `isIncomplete: report.wasStopped \|\| scan.isIncomplete \|\| ...`, they are then marked offline and found again by the next rescan. Test: rename the subfolder, stop after the first file, all IDs must still exist | open |
| R-7 | sound | f440282 | Sources/SonoKeepUI/State/AppState.swift:6904-6909, the same at the other callers of `upsertScannedTracks` followed by `applyUpsertedTracks` | A rating, heart or play made during a scan vanishes from the list when the scan saves, and the next tag edit of that song then deletes it for good | `upsertScannedTracks(batch)` merges only inside the database; the unmerged `batch` goes to the screen. The next edit starts from that row, and AppState+TagWritingAndSnapshots.swift:528 sees a different rating and saves the old one with a new date. Repeated in the lab: "RATING stored 80, shown by the app 0", "after the next tag edit: 0". The test of f440282 only looks at the database. Repair: let `upsertScannedTracks` return the merged rows and give those to the screen and to Spotlight | open |
| R-8 | sound | f440282 | Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:146 | A title typed on the Mac during a scan is replaced by the old one from the file; with files left untouched (the default) the edit is gone | The guard asks for a newer `tagsUpdatedAt`, but an edit on the Mac never sets it, only `userEditedFields`. The test sets the date by hand, which the app never does. Lab: expected "Typed by hand" [title], got "Title from the file" []. Repair: also keep the stored row when `userEditedFields` differ or the values of those fields differ; take the hand-set date out of the test. Do not just set `tagsUpdatedAt` on every edit: the phone's merge rules use it | open |

## Put together
| state of claude/all | mac-app | iphone-ipad | sound-library | audiophile | check |
|---|---|---|---|---|---|
| first combined version | 869898a | 649a490 | 7dfcb0b | cc53541 (same code as sound-library) | 620d5e5: iPhone green. Mac red: R-2 (`WaveKWorkspaceTests`, two tests); `PlayerEnduranceTests.testUnpluggingTheOutput...` and Opus jumps in `SeekAccuracyTests` (sound-library has 34a7a07 and 32eda7e for them); a crash in a window's layout (mac-app has b44cd36 for the toolbar) |
| second combined version, not pushed for a check yet | 31bc2bf | 7f6e75a | f6ff0ef | 4f2f368 | waits for the repair of R-2 or the three hours |

- Only the board's files collided; they come from main. The files that two branches changed were compared by hand
  (iPhone sound engine, saving songs, transfer from the Mac, start of the database): both sides are complete.
- Every Swift file passes the syntax check. No text is lost and every key has all seven languages in both catalogs.

## Read
- **mac-app up to 869898a:** all app code is read (the newest sixteen commits most thoroughly). Not read: tests only, d1970be 9d5ecbc 7240242 6e8dbc0 bdf52b7 d28e4f6 d87bba6 0e23eb7 78ee7a3.
  Read afterwards without a fault: 05dc481 5ed0ca7 e48e388 e52705b.
- **iphone-ipad up to c586ba1:** read as one difference: playback, sound engine, imports, tags and undo, playlists, queue, sync, database (117 commits).
  Only partly read (Home, Settings, widgets, search, looks): 9114e24 52f1595 35504e5 9e76b39 a055c24 9f64e54 3360f87 55f926e e82f289 86ff649 f3310e2 33b5056 8ce0c8a a1ca3e3 055b956 78da40a 47a332b 8eddca0 c27c5c1 58b9986.
  Read afterwards without a fault: 741f392 and 5ccdc7c. Not read: 5cfee9b (start with this) 41dcbbc b61a658 8b5a69b e0239f9 4524420 8bffd93 d5f3ef4 36b1527 550f49e, and the tests baabc4a 8e0e080 c1f089a 1a9c0b5 44bb212 8e4aa55 d966a7c.
- **sound-library up to 7dfcb0b:** app code is read, except the end of `executeSync` (7bd6206), the AIFF part of a2a6655 and `CueSheetEngine` in ea5ed60. Read afterwards without a fault: aea36ed.
  Not read, tests only: ca46b58 743ca1b bd6b114 bac927e fffa52b ef49581 97b5e65 e4d765a 8e338f3 ff66b12 bc93d62.
- **Lab:** SonoKeepCore compiles and runs on Linux; branch claude/all-wip-lab has the stand-ins and LAB.md.
- Doubts without proof, worth a look: 07c0c3e, album notes on compilations where only some songs carry the mark (large library); 80cda35 and 851a12b, a popover of the second window as the key window.

## Unfinished work
claude/all-wip-merge: only a workshop for merging, nothing is kept there. claude/all-wip-lab: the lab, not meant for the app.
