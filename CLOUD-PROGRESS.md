# Progress of the cloud runs (mac-app)

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the app: one per page or topic, one that only writes and repairs tests, one that reads finished changes and looks for faults.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change.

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

Pushed, waiting for its check (each with a test unless noted):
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

Known limits: deleting a playlist or smart playlist asks but cannot be undone.

Point A, cause: macOS 26 swaps its solid `NSHardPocketView` below the table header for a soft `PocketMask`, which erases 28 points in `cacheDisplay` pictures, as soon as a header cell of ours overrides `draw(withFrame:in:)`. A cell that overrides only `drawInterior` keeps it: 0 see-through fields, light and dark (check of ddceede). 91c05b1 uses that and fills its own field. The real window was right all along. The sidebar's glass is empty in such pictures with either header, that is the system. `SongTableHeaderLook.kindForSearch` (kinds 7 and 8 try to colour the empty rest of the header) is for the search only and has to go.

Searching tests that print `zprobe: error:` lines into the result: `AASongListPictureTests`, `ZZPictureTests`, `ZZZClickSpeedTests`, `ZZZZCustomizeEffectTests`. Turn them into real tests or remove them before the merge.

Decided: ⌘F stays "search the library" on Artists, Genres, Folders and Classical, as its name in the shortcut list says.
Decided: this file and `scripts/board/README.md` ask for new features, for orders from comments in a release and for pushes to other branches. The task text a run is started with forbids that, and a note in a file does not change the task. None of it was done. If it is wanted, the routine's own text has to say so.

**About the checks on GitHub (24 December, 14:50):** a push no longer stops the check that is running. It is finished, and of all pushes made meanwhile only the newest one is checked next. So look for results under older commits too: `git ls-remote origin 'refs/cloud-results/*'`. Only five Mac jobs run at once for the whole project: push finished pieces, not every small step, and put `[skip ci]` into the message when a push only saves notes or is a sign of life.

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

For this branch: The Mac app.

Written on 24 December by a helper on the owner's Mac (last state 14:41). Its lab and its files other than these commits are not reachable from the cloud. The cloud run takes over from here: add your own part above this line and keep the file short. MacRobot.press now sends plain keys straight to the window (throughApp: true sends them through the app, in: names another window).


Branch `t3/mac-interaction-polish`, base 31ab854, worktree (local copy).
Local commits only. Nothing pushed, no branch, run or pull request of mine on GitHub.

**Lab, 24 Dec 14:41: 9555b7b compiles. VirtualizedTrackStoreTests 5 of 5 green. PageKeyboardTests 4 of 10 green, 6 red. Do not merge yet.**
Reasons for the red ones: the robot sent letters through the app, which drops them for a window that is not on screen (so the search, typed names and
albums tests never got their keys), and the Albums page really did not take the keyboard on opening. a938435 changes both; result below when known.

## Commits (oldest first)
1. 14508df "the songs and albums get the keyboard back…" Proved BEFORE the fix with a robot test (lab run, loose commit 38c5c95): after Esc in the
   search and after closing ⌘K nobody had the keyboard and ↓ did nothing; Return and ↓ in the search did nothing; ⌘F from Artists opened
   All Tracks without the keyboard in the field; the Albums page did not answer the arrows until a click. The fix is not proved.
   New: `Sources/SonoKeepUI/Chrome/PageKeyboard.swift`, `Tests/SonoKeepUITests/MacRobot.swift` (uses the real main window without showing it),
   `Tests/SonoKeepUITests/PageKeyboardTests.swift` (10 tests, never run).
   Also from reading only: typing a name in a library over 10,000 songs found only loaded pages (now asked from the database:
   `LibraryDatabase.firstLine`), a space inside a typed name started or stopped the music.
2. 8d839bf "Edit > Undo names its step…" 17 undo names were English in every language (`AppState+PlaylistsAndLayouts.swift`), translated in all seven.
   Playlists could be made in a folder but never moved into one: "Move to Folder" in the sidebar's right-click menu, with undo and redo.
3. dbcfe0a "the queue answers the keyboard…" Side panel and queue page: a click gives the list the keyboard, ↑ ↓ Return ⌫ work, ⌫ selects the next song,
   the highlight follows its song. Songs and albums can be dropped on the queue (go to the end). Redo after undoing a queue edit.
   Albums can be dropped on an empty playlist (`DroppedSongs` in `WorkspaceHelpers.swift`).
4. 9555b7b "dragging one copy of a song…" Song twice in a playlist: a drag moved both copies (`Coordinator.reordered` in `TrackTableView.swift`).
   ⌫ in the song table selects the next song. In a library over 10,000 songs a drag of an unselected row had no file for the Finder
   (`TrackRowSummary.filePath`, one more column in the page query).

## To do first
- `lab.sh mac-use <HEAD> SonoKeepUITests:PageKeyboardTests SonoKeepCoreTests:VirtualizedTrackStoreTests`, then all of SonoKeepUITests.
- Tests still to write: `reordered` (copies, hidden songs, last row), `firstLine` (accents, "The …", other sort columns, search), moving a playlist
  with undo and redo, queue undo and redo through UndoManager, `DroppedSongs`, next song after ⌫.
- Watch for: `.onSubmit` of the search field may also fire on Tab; `.focusable()` around the side panel's List may disturb dragging to reorder;
  the page query is a little wider, so measure 200,000 songs again. Drops on the queue were never tried with a real drag.
- The robot's clicks: a window that is not on screen drops them, so they now go straight to the view under the pointer. Not run yet.
  Exploration test to copy from: `ProbeTests.swift` in this folder.

## Found, not changed
- ⌘F on Artists, Genres, Folders and Classical leaves the page for All Tracks although these pages have their own filter field
  (`MainWindowView.swift`, handler of `audio.sonokeep.focusSearch`; field in `ArtistsAndGenresView.swift` ~123).
- ⌥⌘M (mini player, `SonoKeepAppMain.swift:1836`) is also the system's "Minimize All" in the Window menu. Not checked which one wins.
- The queue's own Undo button (`AutoDJAndQueueView.swift` ~860) does not use up the step in Edit > Undo, so ⌘Z later undoes an older queue edit.
- "Replace Queue" can be undone but not redone (`AppState.swift`, `recordQueueReplacementUndoIfNeeded`).
- Songs dragged over a side panel light it up as a target for panel tabs, although it refuses them (`RightSidePanelView.swift`, `dropDestination(for: String.self)`).
- Dropping files from the Finder on a sidebar playlist looks them up in `allTracks`, empty over 10,000 songs; it then goes through
  `importDroppedURLs`, which finds them by exact path (`SidebarView.swift`, `handleDrop`). Slower, looks correct.
- The sidebar has no arrow keys (plain buttons in a `LazyVStack`).
- Return in the name sheets has both `.onSubmit` and a default button (`MainWindowView.swift` NewPlaylistPromptSheet, `SidebarView.swift` RenameItemSheet):
  test that one Return does not make two playlists.

## Not started
Customisation, windows and sizes, states, speed with 50,000 songs, pictures.

## Notes from the work on the keyboard, the queue and dragging (24 December, 14:47)
The commits named here are all on this branch already. Take the three red tests before new things.

### Last lab result (a938435, 24 Dec 14:45)
Compiles. PageKeyboardTests: 7 of 10 green, 3 red. VirtualizedTrackStoreTests 5 of 5 green (run on 9555b7b).
- Green, so proved: Esc in the search gives the songs the keyboard; Return and ↓ in the search select the first song found; ⌘F from Artists and
  Inbox opens All Tracks and types into the field; ⌘F leaves the theater; closing ⌘K gives the keyboard back; ⌘K does not type into the search below;
  a space right after a typed letter does not toggle the music.
- Red, `testTypingANameFindsTheSong` and `…FarDownInALargeLibrary`: "track 0012" and "track 1099" stop at row 0. The letters arrive and the first match is
  selected, then it does not go on. NOT EXAMINED. Guess: the table drops the space, so "0012" starts a new search; try
  `tableView(_:shouldTypeSelectFor:withCurrentSearch:)` in `TrackTableView.swift` next to `nextTypeSelectMatchFromRow`. So typed names are NOT proved,
  in small and in large libraries. My own `nextTypeSelectMatchFromRow` replaced the system's search in small libraries too: check it made nothing worse.
- Red, `testTheAlbumsAnswerTheArrowKeysAtOnce`, only its first check: the Albums page still has no keyboard when the window opens on it. The rest of the
  test is green: after ⌘K, ↓ and Return work and play. Guess: `NSApp.keyWindow` is still nil in `onAppear` (`AlbumGridView.swift`), so `giveBack` ends at once.
  Coming to Albums from another page was not tested.
- 6d7dd54 (`SongHandlingTests`) has never been built or run. Commits 8d839bf, dbcfe0a and 9555b7b compile, but nothing in them is proved.

### Commits (oldest first)
1. 14508df "the songs and albums get the keyboard back…" Proved BEFORE the fix with a robot test (lab run, loose commit 38c5c95): after Esc in the
   search and after closing ⌘K nobody had the keyboard and ↓ did nothing; Return and ↓ in the search did nothing; ⌘F from Artists opened
   All Tracks without the keyboard in the field; the Albums page did not answer the arrows until a click. For the fix see the lab result above.
   New: `Sources/SonoKeepUI/Chrome/PageKeyboard.swift`, `Tests/SonoKeepUITests/MacRobot.swift` (uses the real main window without showing it),
   `Tests/SonoKeepUITests/PageKeyboardTests.swift` (10 tests).
   Also from reading only: typing a name in a library over 10,000 songs found only loaded pages (now asked from the database:
   `LibraryDatabase.firstLine`), a space inside a typed name started or stopped the music.
2. 8d839bf "Edit > Undo names its step…" 17 undo names were English in every language (`AppState+PlaylistsAndLayouts.swift`), translated in all seven.
   Playlists could be made in a folder but never moved into one: "Move to Folder" in the sidebar's right-click menu, with undo and redo.
3. dbcfe0a "the queue answers the keyboard…" Side panel and queue page: a click gives the list the keyboard, ↑ ↓ Return ⌫ work, ⌫ selects the next song,
   the highlight follows its song. Songs and albums can be dropped on the queue (go to the end). Redo after undoing a queue edit.
   Albums can be dropped on an empty playlist (`DroppedSongs` in `WorkspaceHelpers.swift`).
4. 9555b7b "dragging one copy of a song…" Song twice in a playlist: a drag moved both copies (`Coordinator.reordered` in `TrackTableView.swift`).
   ⌫ in the song table selects the next song. In a library over 10,000 songs a drag of an unselected row had no file for the Finder
   (`TrackRowSummary.filePath`, one more column in the page query).

5. a938435 Albums page asks for the keyboard on opening (not enough, see above); the robot types into the window itself.
6. 6d7dd54 `Tests/SonoKeepUITests/SongHandlingTests.swift`: playlist order, names in large libraries, folder and queue undo and redo, drops.

### To do first
- Repair the two causes above, then run `SonoKeepUITests:PageKeyboardTests,SongHandlingTests`, then all of SonoKeepUITests and SonoKeepCoreTests.
- Still without a test: the keys and the highlight in the queue (side panel and queue page), the next song after ⌫, the translated undo names.
- Watch for: `.onSubmit` of the search field may also fire on Tab; `.focusable()` around the side panel's List may disturb dragging to reorder;
  the page query is a little wider, so measure 200,000 songs again. Drops on the queue were never tried with a real drag.
- The robot's clicks: a window that is not on screen drops them, so they now go straight to the view under the pointer. No test clicks yet.

### Found, not changed
- ⌘F on Artists, Genres, Folders and Classical leaves the page for All Tracks although these pages have their own filter field
  (`MainWindowView.swift`, handler of `audio.sonokeep.focusSearch`; field in `ArtistsAndGenresView.swift` ~123).
- ⌥⌘M (mini player, `SonoKeepAppMain.swift:1836`) is also the system's "Minimize All" in the Window menu. Not checked which one wins.
- The queue's own Undo button (`AutoDJAndQueueView.swift` ~860) does not use up the step in Edit > Undo, so ⌘Z later undoes an older queue edit.
- "Replace Queue" can be undone but not redone (`AppState.swift`, `recordQueueReplacementUndoIfNeeded`).
- Songs dragged over a side panel light it up as a target for panel tabs, although it refuses them (`RightSidePanelView.swift`, `dropDestination(for: String.self)`).
- Dropping files from the Finder on a sidebar playlist looks them up in `allTracks`, empty over 10,000 songs; it then goes through
  `importDroppedURLs`, which finds them by exact path (`SidebarView.swift`, `handleDrop`). Slower, looks correct.
- The sidebar has no arrow keys (plain buttons in a `LazyVStack`).
- Return in the name sheets has both `.onSubmit` and a default button (`MainWindowView.swift` NewPlaylistPromptSheet, `SidebarView.swift` RenameItemSheet):
  test that one Return does not make two playlists.

### Not started
Customisation, windows and sizes, states, speed with 50,000 songs, pictures.
