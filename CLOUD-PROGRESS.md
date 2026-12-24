# Progress of the cloud runs (mac-app)

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the app: one per page or topic, one that only writes and repairs tests, one that reads finished changes and looks for faults.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change.

## Cloud run 3 (25 December, from 00:42)
**Check of d41580d (04:00): iPhone green, Mac five tests red.** Proved now: radio answers to Pause, Stop, unplugged headphones; stations; drive gone; Bandcamp (it was chance). Then written, not checked: (1) panel at 900: the parts need 859 points, the split view still takes 920, so pages below 440 points show list and songs without a split view (`ListAndSongs`); (2) a panel closed while it slides in stayed on the screen although the slots were empty: it now slides in and is closed right after (`panelStillSlidesIn`); (3) the album test's folder had no scan date, so the new start scan (R-61) found its made-up songs missing: test repaired; (4) dead undo steps only in a group the test opened by hand: test repaired.
Helpers: claude/mac-app-wip-pagespeed (radio, discover, equalizer, workbench), claude/mac-app-wip-gaps (undo for renamed playlists and folders, Finder files on the queue, Undo Filing after a library switch, Close All).
**Check of 83ca0b8 (03:15): the first full run. iPhone green; Mac: ten tests red, all others green,** so `TagEditFaultTests`, `FolderFaultTests`, `LargeLibraryWorkTests`, `FailedUndoTests`, `AlbumNotesFollowTests`, `PlaceInRecordingTests`, the drop, menu and playlist tests are proved (some skip without an audio output or menu). Measured: rating 701 to 232 ms, inspector with 50,000 selected 2,116 to 496 ms, radio page 798 to 874 ms (seed), discover 1,995.
Repaired after it, not checked: `putBack` with all stations deleted; stations in `RadioAnswersFirstTests` need https; the drive test moves its folder; German names are looked up in the catalogue (`OtherLanguage` has no effect on that machine, also not in the pictures); **after Undo the right panel was open again** (slots 1), probably because SwiftUI writes `true` into the binding while the panel still slides in, so only `false` is taken now.
Still red or unclear, next: (1) panel at 900: still 20 points too wide, also Genres now, the test prints the parts; (2) `testNoDeadStepsStayBehind` line 89: after 22 edits and 20 undos something is left in Edit > Undo; (3) `VirtualizedAllDestinationsTests` line 90: 0 albums instead of 25, new, timing or real? (4) `testInboxScanBandcampZip...`: the group was not recognised as Bandcamp, code untouched, perhaps chance; (5) cover size and cover lines change nothing in the 1,024 point wide window, perhaps only because of the open panel.
**Check of b2b99f5 (02:24): everything of the night builds, iPhone green.** The Mac's tests ran only up to `LargeLibraryWorkTests` (a new test read the songs before they were there and crashed the run); `testNoWindowKeepsTheFiltersOfTheLibraryBefore` opened a library that did not exist. Both tests repaired. Commit 4441d91 holds the repairs of R-77, 78, 79, 81 and 82, its message names only the first.
**Check of fb3e02d (01:10), iPhone green, Mac two tests red.** Proved: queue page 1,330 to 420 ms (`RowOrStack`), the sidebar's cover (it always worked). Not in that commit and so not proved: the list's share in small windows (de75cce) and everything after it. Red: (1) panel at 900: list and songs together may ask for 350 points, not 400, so 180 for the songs now; (2) after undoing a panel its 300 points stay open, seen in a window that was not on the screen; the test now shows it and prints the slots. The radio page costs 951 ms even with 200 songs and nothing in it, cause unknown, `ZZZPagePartsTests` measures its modes.
**REVIEW.md, the Mac's faults R-35 to R-72: all were real, all repaired and read, nothing built yet.** Tags, scans, moves: R-35 to 39, 41, 42, 45, 50, 54, 56, 57, 59, 61, 64, 66 (`TagEditFaultTests`, `FolderFaultTests`). Playback, queue, radio: R-40, 51, 52, 53, 55, 58, 60, 67, 70, 72 (`PlaceInRecordingTests`, `RadioAnswersFirstTests`, `PlaylistUndoWithTwoWindowsTests`, `QueueUndoWithTwoWindowsTests`, `UnsavedEditsQuestionTests`). Only `timeOfTagEdit` (R-45) will meet sound-library's `tagEditTime` when the branches come together.
If the build fails look first at: `CloseButtonQuestion` (SonoKeepAppMain), `applyQueueEdit`, `secondaryWindowInFront`, `readKeptRowsAgain` (AppState), `restoredInLibrary` and `isLibraryOnly` (undo).
R-77 (stations gone after a bookmark) and R-78 (a waiting phone edit of another field lost) came in with tonight's repairs; repaired with R-79, 80, 81, 82, not built yet. `fetchTagEditTimes` reads from the stored edits when each field was last changed, `mergeTagEdit(history:)` uses it. R-91 (sync listener that dies later) is open.
By hand on a real Mac: red button and Command-W on a second window with unsaved tags; the link to the privacy settings; radio and headphones.
A preview in Tag Workbench, Genre Cleanup or Library Health is applied to the songs as they are now (`ontoRowsNow`), not built yet.
Open: "Undo Filing" after a library switch; "Close All" with unsaved tags; the "◔ left" badge in large libraries.
Written, waiting for the checks of fb3e02d and 16dd23f and of the commits after them (nothing here is proved yet):
- Artists, Genres, Folders at 900 points: the song side has a width of its own (240); the list at the left takes at most 36 % of the page (`ListPaneWidth`).
- Queue and equalizer: `RowOrStack` instead of `ViewThatFits` with a row and a stack, so each control is built once. `ZZZPagePartsTests` prints what the parts of slow pages cost.
- The sidebar's cover cannot be seen in `cacheDisplay` pictures; `testTheSidebarCoverShowsAndGoes` looks at the screen. What stays behind after undoing a panel is printed as `LEFT` (cause still unknown).
- R-32, the Mac's half (8ed6972, a4054c5): place kept after a read error, the music waits while the folder is gone. The iPhone's half belongs to the iPhone run.
- Doubts of REVIEW.md: a failed undo emptied the undo list (eccb14e); Execute Moves on an old plan (eccb14e); album notes lost with a new album name (`AppState+AlbumNotes.swift`). All three were real.
- Merged, not built yet: claude/mac-app-wip-drops (drops on playlists, menus of album covers, length of the selection, exact undo for playlists and queues). `AlbumMenuTests` skips itself when macOS builds no menu items: look whether it ran. Left out: several albums selected at once, Finder files on the queue, undo for renaming a playlist or making a folder.
- 1507e55: progress for the health check (Stop), duplicates to the Trash (Stop), imports and playlist files.
- Merged and read, neither built nor measured: claude/mac-app-wip-speed2 (`tracksByID` changed in place, `SelectionTagValues`, `SongTableRows`, bookmarks away from the main thread, `LargeLibraryWorkTests`). If the build fails look first at `_modify` on `tracksByID` and the closure tables in `SelectionTagValues.swift`. Not in the check of 2fde591.
- Open for speed: the full queue page, "next song" (223 ms), saving one edit to 50,000 songs.

## Cloud run 2 (24 December, from 19:25)
Task text of the routine now names this file, the board and `send.sh` itself, so they are followed. (Run 1 had not.)
- REVIEW.md: R-2 to R-5 proved by the check of 3fb9adc. R-9 to R-16, R-20, R-25, R-27, R-31, R-33 are written (72524c7 to db563c7), check of 1cf712a green. With tests: R-11, R-12, R-14, R-27, R-31. Without, from reading: R-9, R-10, R-13, R-15, R-16, R-20, R-25, R-33.
- **Crash with two windows, the real cause** (seen in the check of 3fb9adc): opening the right panel adds an item to the toolbar, AppKit repeats that in all toolbars of the same name, also of closed windows, and SwiftUI does it there too. `ToolbarName` gives every window its own (4f2f684, `ZZZZASecondWindowTests`). b44cd36 alone was not enough.
- Point A: the header view must also say `allowsVibrancy` false, otherwise its ground is too light in dark pictures (404346 instead of 222528). b346346, `SongListPictureTests`. `kindForSearch` is gone.
- `MacRobot` turns exceptions in a layout into a failed test with the reason.
- Five helpers, all merged (their branches `claude/mac-app-wip-*` hold nothing more, they could not be deleted from here):
  - lists: undo for deleted playlists, smart playlists and folders; keyboard in the sidebar; menus of player, queue, folders; sort a playlist for good, remove duplicates (`PlaylistsInTheSidebarTests`).
  - progress: `RunningWork` and its strip at the bottom of the window; Stop for scans, tag edits, moves, converter, sync, duplicates, exports; empty states while loading (`RunningWorkTests`).
  - customize: every option in one table, relaunch, second window, reset, export and import (`CustomizeOptionsTests`, `ZZZZCustomizeEffectTests`).
  - windows: right panel inside windows below 1238 points, no cut words in switches, headers for small windows (`NarrowWindowTests`, pictures in `ZZPictureTests`).
  - speed: long lists sorted and freed away from the main thread, lower parts of long pages one frame later (`LongListTests`, `ZZZClickSpeedTests`).

- **Check of 1cf712a: builds, no crash, three tests red, all others green** (so the helpers' work, `ToolbarName`, the header and the tested R-numbers are proved):
  1. `NarrowWindowTests.testTheRightPanelIsInsideASmallWindow`: Artists and Folders with the panel at 900 are 20 points too wide (-20 to 900).
  2. `ZZZZCustomizeEffectTests`: sidebar compact and sleeve change nothing (is the song in the test without a cover, or is the option dead?); undoing panels, albums, albums and songs leaves 92,210 pixels different, always the same number, so one and the same thing stays (the column browser or the panel?).
  3. `ZZZClickSpeedTests`: the empty queue page stands still for 1,330 ms on the second visit, too; radio 953, equalizer 695, workbench 731. Time goes to SwiftUI building views, not to our functions.
- German pictures: only `String(localized:)` follows `OtherLanguage`, SwiftUI's own texts stay English.
- Speed numbers there cannot be compared with the older ones: slower machine, and first visits of a page were counted. `ZZZClickSpeedTests` now measures the second visit.

Open: length of the selected songs (`MainWindowView.swift` ~817); album cards without Add to Playlist, Go to Artist, Finder (`AlbumGridView.swift` ~1759); no numbers or Stop for the health check, trashing duplicates, playlist files, import wizard, library restore; a folder dropped on a playlist goes to the library only (`importDroppedURLs`); launch with a sleeping drive still resolves bookmarks on the main thread; rating a song copies the whole list with 50,000 songs (`applyUpsertedTracks`); grouped tables build all rows on the main thread; the iPhone's look import replaces saved colours (`MobileAppearanceSettingsView.swift:808`).

## Cloud run 1 (24 December, from 14:36)
Proved by the check of 78ee7a3 (all Mac tests ran, iPhone green), each with a test in `EverydayUseRegressionTests` unless another is named:
- 97354f3 queue Undo button and ⌘Z mean the same edit; ⌥⌘M always the mini player; ⌥ and ⌃ shortcuts leave typing alone; star ratings in the menu bar translated (no test).
- 845868b deleted playlists and folders leave no empty page in other tabs and windows; renamed ones get their new name there; a deleted listening session can be undone.
- "typing a song's name works with spaces in it" (`PageKeyboardTests`, also with 12,000 songs): the table reads typed names itself, `allowsTypeSelect` is off.
- All of `SongHandlingTests` (order of a playlist, names, folder and queue undo and redo, drops).
- Found covers are decoded away from the main thread at the size they are shown (`CoverDataImage`).
- Songs dragged across the side panel no longer light it up.
- Removing a song from an opened album asks like the song list does; its rating uses the chosen signs (signs: no test).
- A folder removed from a library over 10,000 songs takes its songs out of the queue, the selection and Spotlight.
- A song that starts no longer writes its waveform into the whole song list (two copies of the library and a redraw of every page).
- Selecting songs wrote a Quick Look page to disk for every selected FLAC, with the panel closed. Select All with 9,000 songs: 3,595 ms before, 150 ms after; one song 114 ms before, 70 ms after (debug build on GitHub's Mac, `ZZZClickSpeedTests`).

Proved by the checks of 56d85df and c8ca412 (no test failed, iPhone green): Auto-Tag, the Classical row and the Inbox number in a large library; the Albums page has the keyboard when a window opens on it; ↓ in the search selects the first song found; all 18 sheets close with Esc, name fields have the keyboard, one Return makes one playlist, the keyboard goes back to the songs.

Not proved: e3ed50b Return and Esc in the radio station sheet; bfa63c4 price button of Studio Pass translated (App Store build only); long words in the peak meter and small table headers (measured, not seen).

Proved by the check of 31bc2bf, except the toolbar (that run stopped in `ZZPictureTests`, before its test):
- b44cd36 pinning or removing a toolbar button, or a scan starting, ended the app with two windows open: AppKit repeats every added or removed item in all toolbars, SwiftUI does it too. Now nothing is added or removed; the spinner and pinned buttons live inside items that are always there (`ZZZZASecondWindowTests`; the first try 9ebf728, one name per window, did not help).
- Looks, saved looks and layouts changed in a second window were lost; a layout deleted or renamed there came back; undoing a setup left its layout in the list.
- An imported setup or look shows at once and can be undone.
- Above 10,000 songs: Discogs import, album notes and Pressing Forensics found nothing; a song played from ⌘K, lyrics or spectrogram during a search started another song; the listening journal had no covers (covers: no test).
- Second window: shows saved sessions, keys, records, running analyses and the library check, and can stop them; messages and ⌘Z belong to the window in front; raw tags and Audio Units open where they were asked for; "File into Library" and "Trash Other Copies" from ⌘K happen in one window only (they ran in both).
- Undo for what was deleted without a question: notes, practice loops, physical editions, equalizer presets and rules, Audio Units, radio stations; also for calm/studio mode.
- "Unknown Artist", "Off" and the certainty of a key are translated.
- Speed: 3806cc4 the song table and the inspector no longer copy every song (before, 50,000 songs, debug build: Formats 1,195 ms, Years 955 ms, inspector with all selected 2,540 ms); sorting moves places, not songs; genre clean-up, Home's mixes and repairs work away from the main thread; the key dial counted the library 48 times per drawing; the queue page built a column for every song in the queue, now 100 around the one playing.
- ce779cc a page still being read said "No Matching Tracks" or "Empty Playlist" for a moment (over 2,500 songs).
- a38342c a drive unplugged or plugged in while SonoKeep was closed was shown the wrong way round until the next launch; scanning a missing folder said nothing.
- 91b24d9 words that stayed English ("(empty)", "ON", "System", "Single"), with a test that reads the sources.
- 3879d53 file patterns of a music folder: "*.flac" matched nothing and the next scan lost every song (`testFilePatternsOfAFolderWork`).
- The import preview called songs "Removed" that stay; opening another CUE sheet lost unsaved edits without asking.
- Away from the main thread: song pickers of radio and journey, Tag Workbench previews, Last.fm matching, files added to the converter, Trash copies of duplicates (App Store).
- Covers and booklet pages are decoded away from the main thread (c20ab8a).

Point A, first part of the cause: macOS 26 swaps its solid `NSHardPocketView` below the table header for a soft `PocketMask`, which erases 28 points in `cacheDisplay` pictures, as soon as a header cell of ours overrides `draw(withFrame:in:)`. A cell that overrides only `drawInterior` keeps it: 0 see-through fields, light and dark (check of ddceede). 91c05b1 uses that and fills its own field. The real window was right all along. The sidebar's glass is empty in such pictures with either header, that is the system.

Before the merge: take the `zprobe: error:` lines out of `ZZPictureTests`, `ZZZClickSpeedTests` and `ZZZZCustomizeEffectTests`.

Decided: ⌘F stays "search the library" on Artists, Genres, Folders and Classical, as its name in the shortcut list says.

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

## Still true from the first notes
- Watch for: `.onSubmit` of the search field may also fire on Tab; drops on the queue were never tried with a real drag; the page query is one column wider, measure 200,000 songs again.
- Checks: a running one is finished, of later pushes only the newest waits (about 20 to 35 minutes). `git ls-remote origin 'refs/cloud-results/*'`. Notes only: `[skip ci]`.
