# Progress of the cloud runs (mac-app)

Written on 24 December by a helper on the owner's Mac, who had to stop because that Mac went offline. Its lab, its folders and its files other than these commits are not reachable from the cloud: the first cloud run takes over here. The commits below are on this branch; the check on GitHub is their first build. Repair what is red first, then review them with a critical eye, then go on.


Branch `t3/mac-interaction-polish`, base 31ab854, worktree (local copy).
Local commits only. Nothing pushed, no branch, run or pull request of mine on GitHub.

**The four commits below have never been compiled. Do not merge before a build and the tests are green.**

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
