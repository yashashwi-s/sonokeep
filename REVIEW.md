# Second pair of eyes: what the other runs broke or missed

**Last green commit of claude/all: none yet.** The first combined version is in its first check.

How to use this file: the runs read it and repair their own area; this branch checks the repair afterwards.
States: open, fixed in <commit>, wrong (looked like a fault and is none).

## Faults
| nr | area | commit | file and line | what the user sees | proof | state |
|---|---|---|---|---|---|---|
| R-1 | ios | 5ccdc7c | iOS/Tests/MobileConnectTests.swift:412 | nothing (all iPhone tests failed to build) | check of 88f68ef: "cannot find 'MobileAudioEngine' in scope", the import of SonoKeepAudio was missing | fixed in 649a490, its check is still to come |
| R-2 | mac | 851a12b | Sources/SonoKeepUI/State/AppState.swift, `commitRoutedEQEdit`, near line 8635 | After dragging an equalizer slider with short pauses, Command-Z takes back pieces of the slider movement before the edit made earlier | The line used the function's own parameter `undoManager`; now it uses `undoManagerInFront`, so the `nil` that EQAndDSPView.swift:1806 passes on purpose (`registerUndo: false`) is ignored. `WaveKWorkspaceTests.testM4AndH2RoutedDeviceAndGenrePresetEditsPersistUndoAndRespectProtection` passes its own manager and expects `canUndo`: it must turn red. Repair: `let manager = undoManager` again, and pass `undoManager: undoManagerInFront` in `persistLiveEqualizerSettings` (AppState+Wave4.swift:126) | open |
| R-3 | mac | 4dead57 | Sources/SonoKeepUI/Studio/StudioState.swift:1484 | "Undo" in Customize can delete a saved layout for good, though only a small change should have been undone | 1. On Songs keep a setup: layout L1 is made. 2. Back to Songs with the palette. 3. In Customize change something of the layout (show the filters). 4. To L1 with the palette. 5. Undo in Customize: the entry belongs to Songs, but `left` is L1 and L1 is in `layoutsMadeByCustomize`, so L1 is deleted; no Redo is recorded on this way. Repair: keep the id of the created layout in the undo entry and delete only that one | open |
| R-4 | mac | 8712998 | Sources/SonoKeepUI/Browser/Wave2PowerViews.swift:1517 | In a second window the bookmark strip disappears while its new name is being typed | Command-D in a second window, Rename, type for 6 seconds. The timer lives in the first window's state, Rename cancels the second window's own task, which is always nil there. Repair: use `appState.musicRoot` for the task, and for clearing the strip with the cross | open |
| R-5 | mac | 4dead57 | Sources/SonoKeepUI/Studio/StudioState.swift:1485 | A setup that was undone comes back into the list of layouts | Keep a setup in a second window, choose its layout in the first window, Command-Z in the second, change the sorting in the first: it writes the deleted layout back. `deleteLayout` moves other windows away from the layout for this reason, the undo does not. Repair: the same loop over `otherWindows` | open |

## Put together
| state of claude/all | mac-app | iphone-ipad | sound-library | audiophile | check |
|---|---|---|---|---|---|
| first combined version | 869898a | 649a490 | 7dfcb0b | cc53541 (same code as sound-library) | running |

- Only the board's files collided; they come from main. The files that two branches changed were compared by hand
  (iPhone sound engine, saving songs, transfer from the Mac, start of the database): both sides are complete.
- Every Swift file passes the syntax check. No text is lost and every key has all seven languages in both catalogs.

## Read
- **mac-app up to 869898a:** all app code is read (the newest sixteen commits most thoroughly). Not read: tests only, d1970be 9d5ecbc 7240242 6e8dbc0 bdf52b7 d28e4f6 d87bba6 0e23eb7 78ee7a3.
  Still to read: 05dc481 5ed0ca7 e48e388 e52705b and what follows.
- iphone-ipad (up to c586ba1) and sound-library (up to 7dfcb0b): readers are at work.
- Doubts without proof, worth a look: 07c0c3e, album notes on compilations where only some songs carry the mark (large library); 80cda35 and 851a12b, a popover of the second window as the key window.

## Unfinished work
claude/all-wip-merge: only a workshop for merging, nothing is kept there.
