# Progress of the cloud runs (mac-app)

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
