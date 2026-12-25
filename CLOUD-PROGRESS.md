# Progress of the cloud runs (iphone-ipad)

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the app: one per page or topic, one that only writes and repairs tests, one that reads finished changes and looks for faults.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change.

**About the checks on GitHub (25 December):** a new push without `[skip ci]` CANCELS the running check of the same branch (cancel-in-progress is true; seen on 0fc9ac1). So collect finished pieces, push once, and until its result is there push only with `[skip ci]` in the newest commit. Results of older commits: `git ls-remote origin 'refs/cloud-results/*'`.

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

For this branch: The iPhone and iPad app.

## Two teams (25 December, 12:05)

The branches claude/neon-* work on speed, bugs, sync, sound and safety; this branch keeps design, handling and words. Look at their branches before a repair.
Already repaired here, so that nobody does it twice: the rows of the iPad queue (12ded4ae), playlists and Add to Playlist (89e9da11, c8fc271b), the page of loved songs (319af15a), music that arrives late (8c0e3b70). Part of NIO-5 is done by 12ded4ae; the bridge itself still holds the queue.

## State (25 December, 17:45, tenth cloud run)

IOS-113 (the commit before dec358ec): "… is not in range" goes away when that Mac is seen again, also with automatic sync off (`handleDiscoveredMacsUpdate`); test testNotInRangeGoesAwayWhenThatMacIsBack (MobileConnectTests). GREEN on both, everything: 47eba945 (547 iPhone tests; all Mac tests), with IOS-113 and IOS-114.
IOS-114: a single server download that fails after its page was left says so, with the song's name as title (MobileOpenSubsonicView). No test of its own, only built and read; the message itself was not seen.
IOS-115: the same for saving a playlist in Sonic Discover and in Years & Formats, and for removing a physical copy on the shelf; one helper for all of them, `PagePresence.say(_:title:onPage:)`, which IOS-114 uses too. Test testAProblemIsSaidByTheWindowWhenItsPageWasLeft (MobileRound9ActionsTests). GREEN on both, everything: 1a82bf9a (548 iPhone tests; all Mac tests). The test covers the helper; that each page calls it is by reading. Nothing waits for a check, and this round left no wip branch.

## State (25 December, 17:45, end of the ninth cloud run)

GREEN on both, everything: 231b3b23 (546 iPhone tests, 2 skipped; all Mac tests), with IOS-100 to IOS-112. Nothing waits for a check; everything in the wip branches is merged. After it only notes were pushed.

IOS-100 (205f36b4, c2567691, bffe20f5, 819a8801): the small points named under "Next" below; test testStudioLinkSaysThatItConnectsAndCanBeStopped (MobileConnectTests); its check is running.
IOS-101 (2a5346b2, 3405d43f): bookmarks and loops that the library could not keep say so (`markProblem` in the player); test testABookmarkOrLoopThatCannotBeSavedSaysSo.
IOS-102 (4f3c8e6d): Radio and Servers, opened from the empty page, are pushed by value (`IPadSidebarDestination`), so the stack keeps them when the library replaces that page. No test; by reading.
GREEN on both, everything: 59ec950c (505 iPhone tests, 2 skipped; all Mac tests), with IOS-100 to IOS-102.
IOS-103 and IOS-104 (f393edf1 to f85ba90f), first minutes, Home and Search; tests in MobileRound9StartTests; in the check after that.
Rule: a row that can leave its list opens its page by value (`LibraryPageLink` with `opensLibraryPages`, or `IPadPageRoute`), never with a link that holds the page. That SwiftUI closes such pages is assumed, not seen.
To try on a device: an album opened from Home and from Search, and back, on iPhone and iPad, also while the iPad is turned.
IOS-105 and IOS-106 (b3d7aa47 to 8ed2e1d6), iPad and tool pages; tests in MobileRound9IpadTests; in the same check.
Rule: a layout that swaps its pages asks `workspace.layout(shown:measured:)`, so that an open sheet is not torn down.
Left: a deleted Ear-Match pin keeps its band after Apply (sound).
To try on an iPad: turn it with lyrics timing open, and with the inspector in its own column.
IOS-107 (664a0ddb to 8181423b), library pages, and IOS-108 (cf16554c to c9b8144f), player; tests in MobileRound9LibraryTests and MobileRound9PlayerTests.
Rule: rows in lists of the library open their page with `SongPageLink` or `OpeningRow` (Library/OpeningRows.swift); the page needs `opensSongPages`, or the row is dead.
For whoever merges claude/neon-mobile: PerRouteEQSheet keeps its `importEqualizerAPO`, but calls `saveImportedEQPreset` and shows `saved.name`; `unlinkFolder` is the one of this branch.
IOS-109 (8670a192 to c54b6165), widgets, Siri, share sheet, Mac Sync pages; tests in MobileRound9OutsideTests. MobileSyncManager only got `lastTriedPeerID`.
Left: after iOS ended the app with a paused station the widget shows the station, but Play starts the last song.
IOS-103 to IOS-108 were read by another helper: a wrong test, a page shown twice by Back, and rows that reacted only on their words; repaired in a4e2065f and abfae2c9. IOS-109 too: a widget could call repeating music stopped, repaired in 3d39b3c9. All of it is in one check.
IOS-110 (85e2b530 to 2a8d3fa7), small open points; tests in MobileRound9LeftTests.
Left on purpose: after a whole album was renamed and an iPad window changed its width, Back can lead to one page "not found". Left: when iOS ends the app after Stop After Current or a sleep timer, Play repeats the finished song (tests want that place).
IOS-111 (48a5c210 to b2d8ac20), actions tapped twice or left midway, in every page; tests in MobileRound9ActionsTests.
Rule: what ends after its page was left says so with `MobileIntentRouter.shared.say(_:title:)`; `PagePresence` knows whether the page is still there.
Left: errors from deleting a bookmark, or a physical copy on the page of an album, are still lost when the page is gone.
IOS-110 and IOS-111 were read by another helper: two small faults and a doubt, repaired in ae76742a.
IOS-112 (a0da55d9 to 48617050), the app starts again; tests in MobileRound9AgainTests; read by another helper, two faults repaired in ace873c3.
Left: a saved queue that held songs from a server still counts them in its row; they are missing when it is opened, as the question before saving says.
For claude/neon-mobile (MobilePlaybackController): writes to the shared settings during init, also in the stand-in player of a locked start; the heart on a server's song looks saved and is gone after a restart; a queue of server songs is not restored.
A type check on Linux with empty stand-ins for Apple's frameworks (as REVIEW.md describes it; the app in 16 parts, errors compared with those of 59ec950c) found no contradiction in anything up to IOS-112. SwiftUI itself is not checked that way.
GREEN on both, everything: 34a2fc84 (534 iPhone tests, 2 skipped; all Mac tests), with IOS-103 to IOS-109.
R-107, R-110 and R-111 of REVIEW.md only exist where this branch and others are together. R-107 and R-110 are repaired on claude/all; R-111 (a changed file whose length was read wrongly before) is rare and open there. Nothing to change here before the merge.
Decision: the filter chips stay as they are. Library pages use one kind (rounded, with a check mark), tool pages the instrument kind; making them alike changes looks nobody can see here.

## State (25 December, 14:25, end of the eighth cloud run)

GREEN on both, everything: 333320e3 (503 iPhone tests, 2 skipped; all Mac tests), with IOS-77 to IOS-99. Nothing waits for a check and there is no unfinished work in any wip branch.
Next, small: Studio Link says nothing while it connects; a plain sentence at the start of Blind ABX; filter chips are drawn in three ways; the overnight switch in Settings does not mention Background App Refresh; bookmarks in Listening Modes have Delete only as a swipe. Everything else under "Left" below.
Every batch was read by a second helper before or during its check; that found six faults. Give the reader the diff and nothing else.

## State (25 December, 09:45, eighth cloud run)

GREEN on both, everything: f1c970ed (451 iPhone tests, 2 skipped; all Mac tests), with IOS-76 and IOS-77. The page of loved songs asks `MobileLibraryStore.allLovedTracks`, a list that is thrown away whenever `allTracks` changes. Test: testThePageOfLovedSongsFollowsEveryChange (MobileLargeLibraryTests). Not measured.
The other places that go through all songs (Sound Map, Session Lines, Harmonic Dial, shelf, playlists) do so after a tap or in a task, not at every redraw: left.

## State (25 December, 09:45, end of the seventh cloud run)

GREEN on both, everything: fc3235f2 (450 iPhone tests, 2 skipped; all Mac tests), with IOS-76 (48827415), R-97 of REVIEW.md. Every page that looks for Macs now has its own number for each window (MobileRemoteControlClient `beginViewing(viewerID:)`, MobileSyncManager `beginDiscovery(for: UUID)`). Tests: two in MobileTwoWindowsTests. Two real windows on an iPad were not tried.
Read for the same fault: every `onDisappear` and the changes of a window's phase in iOS/Sources that a search finds; no other shared service is stopped by one window for the other.

Then, 10:30: IOS-78 to IOS-80 (52185693, 8b6724a2, de256658), taps that failed without a word; tests in MobileSilentFailureTests. 
Left: Set Loop B with the iPad keyboard is silent when B lies before A; a Discogs file with a heading but no rows says nothing; bookmarks and loops that a failing database can't save say nothing; "Undo tag changes" says nothing when all its songs were deleted meanwhile.
All translations were compared with the code by a script: none is missing, no placeholder is lost.

Then, 10:35: IOS-81 to IOS-83 (62e0b66c to a4f3f6ea), work at every redraw that grew with the library; tests in MobileRedrawWorkTests. Pages may keep what they worked out with `store.songsVersion` (counts every change of the songs) or `state.markOfQueue` (iPad queue). None of it was measured.
Left: a composer's page filters all songs of that composer at each redraw; every change of the queue still collects all IDs once, for Undo.
Needs a real iPad: moving and deleting rows of a playlist, dragging the whole queue.

Then, 10:40: IOS-84 and IOS-85 (0bdefad8 to e9d479b3), touch areas and cut words; tests in MobileCutOffTextTests. A segmented Picker gets `.mobileSegments()`: it becomes a menu when a name doesn't fit. A plain button needs `.contentShape(Rectangle())` inside its label. If testSegmentsBecomeAMenuWhenANameDoesNotFit is red, the segments need their own measurement.
Left: titles still too long at 375 points: Marginalia Pin and Sync Scope (es, fr).
GREEN on both, everything: 9e17da39 (470 iPhone tests, 2 skipped; all Mac tests), with IOS-78 to IOS-87.

Then, 10:50: IOS-86 (8c0e3b70, 6ecbb5a2) and IOS-87 (ba37132e); tests in MobileLateAnswerTests. Music that has to be fetched first takes `player.beginMusicRequest()` when it is tapped and plays only if `isNewest(request)` when it is there. Restoring the last session is no request.
Left: of several files opened at once only the last one plays; if that one is refused, none does.
All commits of this morning were read again by another helper: two small faults found and repaired.
R-98 of REVIEW.md (a test without `import SonoKeepAudio`, the tests would not have been built): right, repaired. A script then compared the types used in all changed files with their imports: nothing else is missing.

Then, 11:45: IOS-88 (ce096f4c, 6ef68b34), in the check after this. Two helpers work: damaged files, other calendars and number formats.

Then, 11:50: IOS-89 (fee0dd9d to 4aaef2d8), accidental loss; tests in MobileAccidentalLossTests. To try on a device: Save Preset with a taken name (a question that follows an alert).
Decision: Undo of a tag edit lasts until the app is closed; the app promises nothing else. Drafts in open editors are not kept when iOS ends the app (a new feature).

Then, 11:55: IOS-90 and IOS-91 (d2a66c52 to 62e5badb), other languages and regions; tests in MobileOtherRegionTests (d67081fa runs without them). **Shared code changed:** FuzzyLibrarySearch.swift (one line), LibraryDatabase+Entities.swift (searchLyricsMatches), ListeningJournalService.swift, YearInReviewService.swift.
Rule: a field for numbers reads `text.withPlainDigits` (Library/TypedNumbers.swift); a search field on a page uses `localizedStandardContains`.
Left: titles made only of signs or emoji are not found in Search.

Then, 12:10: IOS-92 (85cea1fe to e601e1f8), menus and empty pages; test in MobileDailyHandlingTests. GREEN on both, everything: d67081fa (475 iPhone tests, 2 skipped; all Mac tests), with IOS-88 and IOS-89.
Order of menus: Play, Shuffle, Play Next, Add to Queue, Add to Playlist, then the rest, Delete last behind a line.
Left as an idea, after the time for new things: a "…" menu on the pages of artists, genres, composers and folders (a6da7da4 on the local branch wip-handling was not taken; a third icon in the iPad's bar).

Then, 12:20: IOS-93 (2c3340d5 to 84484d6b), words. Words to use: Titel (de), lista and carátula (es), "saved queue" (not session), "swipe right/left", "on this device" (not local).
Left: Spanish mixes pista and canción, French piste and morceau, in more than 100 texts each. Choosing by sound in Discover needs 10,000 songs (SonicRadioService); the text says so now. Lowering it is the owner's decision.

Then, 12:30: IOS-94 (fcc5bc67 to deec1142), damaged input; tests in MobileDamagedFileTests. **Shared code changed:** EqualizerDSP.swift, EQPlotGeometry.swift, StudioDesignSystem.swift, DiscogsCollectionCSVImporter.swift, SearchQueryParser.swift, EqualizerAPOCodec.swift, OpenSubsonicModels.swift, LyricsManager.swift, SyncTransferTransport.swift (a few lines each).
For claude/neon-library (NLB-3): the tag readers (15 sample files, 150,000 damaged inputs) and the decoders for Vorbis, WavPack and APE were run on Linux without a fault. Hardly tested: XSPF, the portable setup backup.

GREEN on both, everything: 76415551 (492 iPhone tests, 2 skipped; all Mac tests), with IOS-90 to IOS-94. GREEN on both, everything: 04d44042 (498 iPhone tests, 2 skipped; all Mac tests), with IOS-95 (9fcc358a to e79e0009), first minutes and Settings, tests in MobileFirstMinutesTests; IOS-96 (16123638 to aad913bd), iPad, tests in MobilePadPolishTests.
Left: an import that finishes while Servers or Radio is open from the empty page probably closes that page; dragging a song from the queue over the queue shows "Add to Queue" although it is refused; on a German keyboard "[" is Option-5, which also rates five stars; the overnight switch in Settings does not say when Background App Refresh is off (the Mac Sync page does).
Needs a real iPad: Escape in the Living-Room Display must leave the player below it open.

Everything after 76415551 was read by another helper: four small faults, repaired in ca57ccb5 and 35957c04 (Command-U with lyrics as the stage, the words EQ On, Fine Trim, the hint for the sample albums).
Then, 12:50: IOS-97 (804008fa to 2906ba0b), the player; tests in MobilePlayerPolishTests.
To see on a real iPhone: the Lock Screen card with a running sleep timer, the queue on an iPhone SE, the format text in the opened Dynamic Island (probably cut). Left: the small widget's "Warteschlange fortsetzen" probably breaks inside the word.

Then, 13:10: IOS-98 (b5cccd8d to 6aa50073), library pages, Search and tag editor; no tests of their own. An album in a list is drawn with `AlbumListRow`.
To see on a device: Search after its keyboard closed, the "…" in the rows of movements on a small iPhone, the accent colour on changed fields of the tag editor.
Left: filter chips are drawn in three ways; bookmark groups sort É and Ä last; lyrics typed back to the old text still count as changed; bookmarks in Listening Modes have Delete only as a swipe.

Check of 71c85eee, 13:30: the Mac is green; on the iPhone 1 of 500 tests was red, testAPlayerOpenedForItsQueueStartsThere. The repair before it cleared the flag in `.task`, which runs before the inner GeometryReader has been laid out. Repaired in 3c848627: a small object keeps the reason, so the order of the two `onChange(initial: true)` no longer matters.
Rule: `.task` and `onAppear` of a page run before the content of a GeometryReader inside it is asked for the first time.

R-101 of REVIEW.md (title of the page for a new copy): the words of claude/all are taken over here, so that the branches agree.

Then, 13:50: IOS-99 (8ba161c8 to 987ff6d1), the tool pages; tests in MobileToolPolishTests. It is in one check with the repair of Command-U; 59a6e598 was replaced before its iPhone half began.
Left: Studio Link shows only a grey button while it connects ("Connecting…" exists as a string); Blind ABX has no plain sentence at its start; the button that goes on after a stopped search in Session Lines has no verb.

## State (25 December, 09:00, end of the sixth cloud run)

GREEN on both, everything: a760485f (448 iPhone tests, 2 skipped; all Mac tests), with IOS-72 to IOS-75. Tests: MobilePlayerCombinationsTests, and the disk-full test in MobileSyncClientTests. IOS-74 has none.
Decision: a timed sleep timer goes on counting after the queue has ended. Frozen, it would stop the music at some later day.
Decision: Save in the smart playlist editor wins over a change that came from the Mac while it was open: the last one who saved counts.
The changes of the fifth round in Import, Sync, Playback and MobileLibraryStore were read again: no fault found. Force unwraps, index access, main-thread assumptions, purpose strings and privacy manifests of the app were gone through once more: nothing to repair.

## State (25 December, 08:10, end of the fifth cloud run)

GREEN on both: efd0707 (all Mac tests; 446 iPhone tests, 0 failed, 2 skipped: file protection, and testANewFolderWithTheNameOfARenamedOneIsAnotherFolder, because the simulator resolves a bookmark by its path first; so 0f1eb25 is not proved). Tickets IOS-56 to IOS-71. No file of the Mac app or the shared code was changed in this round. Tests: MobileShelfImportTests, MobileToolPagesTests, MobileTwoWindowsTests, MobileHomeSearchSettingsTests, MobilePlayerCombinationsTests, MobileLibraryCombinationsTests, and one each in MobileScanSafetyTests and MobileCloudImportTests.
**Rules from this round:** changes that arrive from the Mac are merged and saved in one step on the database (`savePulledSongs`, `saveSyncedSong`, `saveMergedPlaylist`). Removed files of linked folders count for every folder (`RemovedLinkedSongs.allPaths`), because one can lie inside another.
Read completely in this round: Home, Search, Settings, Design, Store, iPad, App, Intents, Shared, Widgets, ShareExtension, Ecosystem, WaveM, WaveN, TagEditor, Remote, Playback, Artwork, Import, Sync, Library.
Decision: a Discogs file read again only fills empty fields of copies that are on the shelf (Library/ShelfImportMerge.swift). The Mac still replaces them (AppState+WaveL.swift:1833).
Decision: library windows prefer links with "sonokeep:" and "file:" (`handlesExternalEvents`, App/MobileWindowLinks.swift), as Apple describes it. If an iPad opens windows it should not, or a link goes to the wrong one, take out that one line.
Needs a real iPad: two library windows, then only the player window, each with a tap on a widget and a file from Files.
Doubts, not changed: after a refund of Studio Pass a chosen app icon stays; two USB drives with the same name and path can be taken for one folder (linkFolder, needs a real device); a second copy of a removed song elsewhere in a linked folder comes back as a new song; Save in the smart playlist editor or on the shelf overwrites what came from the Mac while it was open.

## State (25 December, 07:00, end of the fourth cloud run)

GREEN on both, everything: 6f9f2161 (404 iPhone tests, 1 skipped: file protection, needs a real device; all Mac tests). What was done stands ticket by ticket with commits in BOARD.json (IOS-32 to IOS-55).
Tests of this round: MobileReviewedPlaybackTests, MobileReviewedSyncTests, MobileJourneyTests, MobileTouchAndWindowsTests, MobileOfflineDayTests, MobileSecondReaderLibraryTests, MobilePlayerSecondReaderTests, MobileFirstHourTests, MobileMemoryTests, MobileToolScreenSizeTests.
REVIEW.md: every finding for ios up to R-90 is repaired, except R-30, R-86 and R-88 (left on purpose, reasons below).

**Rules from this round**
- Never read a song, work, and save it later: `database.changeMobileTracks(ids) { song in ... }` (Import/SongChanges.swift).
- Artists, genres, folders and smart playlists hold `SharedSong` (Library/SharedSongs.swift): `.songs` for rows and counts, `.tracks` copies every song. `queue` in the player is not @Published, objectWillChange still fires.
- Names of albums and artists are shown with `.shownName` (Library/StandInNames.swift).
- A test with MobileSyncBackgroundTasks needs its own `taskSubmitter`, iOS throws in tests otherwise.
- Syntax check on Linux: `docker run --rm -v "$PWD":/w:ro -w /w swift:6.2-noble swiftc -frontend -parse FILES` (start dockerd first). It does not see a missing `import SonoKeepCore`; look for that by hand in new files.

**When claude/sound-library comes in:** MobileSyncManager already uses SyncMergeEngine.mergePulledTrack, take its tests from there; the body of `mobileLook(keeping:)` (MobileAppearanceCoordinator.swift) becomes `toAppearancePreferences(keeping: current)`; the DSD change is the same on both.

**Open, small**
- AudioDecoder.swift:260 has an English message that shows for about two seconds.

**Left on purpose**
- R-86: a song taken out of a playlist by hand and deleted from the phone while a sync runs stays in the Mac's playlist. R-88 errs on the safe side.
- A Mac restored from a backup does not get the phone's older ratings, hearts and playlist edits again (pushOutboundMutations, lastOutSeq). Sending everything again could count plays twice (with R-30, after the launch).
- "Pause SonoKeep" and "Resume SonoKeep" both run Play or Pause: all ten App Shortcuts that Apple allows are used.
- Widgets ask for a refresh every 30 minutes: they recover that way after a restart.
- Not built: marking several songs in playlists, albums and folders (second selection mode); search field inside Songs and Artists (crowds the iPad's toolbar, nobody can look); sorting a playlist for good (cannot be undone); Albums remembering the Archive or Rack view (the owner could decide).
- Memory, after the launch: a copy-on-write box in Track.swift (shared with the Mac), AlbumGrouper.swift:302 (about 150 MB for a moment), the search index (about 65 MB), the saved queue in a file of its own (2.3 MB in UserDefaults at 50,000 songs), the queue in the iPad's shell. All numbers are estimates, none was measured on a device.

**Only a real device can prove:** IOS-7 and IOS-43 on the board, lyrics with a trackpad, the Live Activity after iOS ended the app, memory with a large library.
wip branches: nothing in them is missing here; they can't be deleted from the cloud.

### Third cloud run (24 December)

GREEN on both, everything of the night: 3174b06 (and e3c87ac (382 iPhone tests, 1 skipped: file protection, needs a real device; all Mac tests)).
Tests share the settings of the simulator: MobileAuditRegressionTests leaves "Hide Track Title on Lock Screen" on.
Third round (24 December, 19:30): five helpers, all merged and proven in 0202ee4. Three more helpers (pages2, sync2, stages: MobileStagesTests) and the repairs of R-23 and R-26 came after it and are built and tested in 2f7e83e.
R-6 of REVIEW.md: confirmed and repaired in b604ea6, together with five more ways to the same loss (MobileScanSafetyTests).
R-21: repaired in 16f7560: a song that is missing in the phone's playlist because it was deleted from the phone is put back before the playlist goes to the Mac; this covers confirmPendingDeletions too (MobileSyncClientTests).
R-23: repaired in b6adfa5: a Mac whose newest number is lower than the known one is asked for everything again (MobileSyncedDeletionTests). Not covered: the Mac has made more changes than it lost before the phone syncs.
R-26: repaired in b6adfa5 at all three places (MobileSyncedDeletionTests).
R-30 (two paired Macs count plays differently): right, but left until after the launch. A count for each Mac changes how all plays are merged, and a mistake there counts plays twice for everybody.
SWIFT_VERSION stays 5 in iOS/project.yml: with 6, main-actor closures that system frameworks call on other queues would crash on real devices.
Second run: six subagents wrote (speed, player, iPad and settings, import, library pages, sync and servers), another one read each part and repaired what it found.
What changed is in BOARD.json, ticket by ticket with commits. Tests: MobileLargeLibraryTests, MobilePlayerPagesTests, MobileIPadAndSettingsTests, MobileCloudImportTests,
MobileLibraryPagesTests, MobileConnectTests, MobileSongMenuTests, MobileScreenSizeTests.
Pictures: the store of GitHub's artifacts is blocked by the network settings of this machine, so none can be fetched or sent.
Decision: the layout of an iPad window changes only after an open sheet is closed, so that no unsaved edit is lost.
Decision: a full swipe no longer removes a song from a playlist, it takes a tap on Remove, because there is no undo for it.

### Done
| Commit | What | Test |
|---|---|---|
| 64d560d, e6056af | loudness and mastering scans stop at once and wait while the app is in the background | LoudnessBackgroundScannerTests, MobileRealDeviceTests |
| 1fa52d9, 685a19f | linked folder bookmark; imports from iCloud, saved every 25 songs, Stop button | MobileRealDeviceTests |
| cab7a1e | calls: no start on the speaker when the headphones went away, Pause counts, second try, plain words | MobileRealDeviceTests |
| 8431937 | background time for saving when the app is left; a song that went back to iCloud says so and is fetched | MobileRealDeviceTests |
| e32e798 | share sheet: plain words, says when the device is full | none (extension) |
| 56e7e10 | Open Settings when Music access is off | none |
| efded19 | library locked at launch is tried again when the app is opened | none |
| 72719ab | ProMotion and AirPlay keys in Info.plist | none, needs a real device |
| 9114e24 | widgets: language, last state, stopped when swiped away, no dead buttons | none (extension) |
| 5913fe2 | sync: background task asked for while still in front (Apple's rule), clean stop, restart; search for Macs restarts | MobileSyncClientTests |
| 8842a4c | Wi-Fi transfer address follows a change of network | MobileImportTests |
| 52f1595 | a file opened from another app is played; a refused one says why | MobileRealDeviceTests |
| 59a2014, 9fe8685 | covers not in iCloud backups; Bluetooth change during a call; heart reaches the widgets | none |
| 35504e5 | long lists no longer copy every song when another song starts (not measured) | MobileListRowTests |
| a43998a | automatic sync goes on after the Mac Sync page was closed | none |
| 795af0e | sample songs go on while Control Center is open | none |

### Open
- Only a real iPhone can prove: calls, AirPods, AirPlay, Lock Screen, continued sync on iOS 26, eviction from iCloud Drive.
- Songs lie in the app group container and are part of an iCloud backup. Left as it is: excluding them could lose imported songs.
- Songs left without a library row by versions before 4efae72 stay in the Music folder: a scan would bring back deleted songs.
- Every import, deletion and tag edit still reads the whole library again (away from the main thread). Partial updates are too risky before launch.
- iPad: at the change between narrow and wide the top page stays; lost are the Composers list's inner pages, Collection and Years & Formats opened inside Home or Library, selections, scroll place, deeper steps back.
- Links from widgets wait until an open sheet is closed; nothing on screen says so.
- A song taken out of a playlist and then deleted from the phone before the next sync stays in the Mac's playlist (chosen over losing songs).
- A heart or rating that can't be saved shows its reason only on Home and Library (MobileLibraryStore.lastErrorMessage).
- iOS 26: a background task that starts while nothing syncs and an old checkpoint is left waits until iOS ends it (MobileSyncManager, handleContinuedTaskLaunched; a test expects it).
- The widget's play button starts the last song while the radio plays. Decision: left, because the widget shows that song.
- iPhone sideways in the Living-Room Display: the play buttons cover the lower part of the cover for four seconds after a tap (MobileLivingRoomDisplayView.swift:153).
- Decision: with Awake on, the phone does not lock while music plays on a TV (a locked phone is believed to turn that picture off; needs a real device).
- A skip during the sleep timer's fade brings full loudness back until the timer ends. Left: whoever skips is awake.
- No page was seen in a picture yet; contrast of all looks is calculated in MobileLooksTests.
- Left on purpose: the system's grey for second lines is about 3.4:1 on light pages, red Delete buttons 3.5:1. Replacing the grey (style .secondaryInk) would touch 282 lines in 43 files: after the launch.

### Missing things, found in the second run (added only when small and safe)
- Song menus did not lead to the album or the artist, and a song's file could not be shared: added (9e76b39, MobileSongMenuTests).
- A long press on an artist, genre or playlist did nothing: added Play, Shuffle, Play Next, Add to Queue (no test, menus only).

- Tried and taken out (8eddca0, reverted): arrow keys and Return in library lists on iPad. The page had to take the keyboard focus by itself, and without a real iPad nobody can prove that typing and tapping stay as they are.
- Undo of a changed cover can't restore the old one on the Mac when the phone never knew its fingerprint.

### Read and fine
Route changes, media reset, linked folders and bookmarks, radio (reconnect, calls), Live Activity, widget commands, Shortcuts, Mac Remote,
Wi-Fi transfer server, privacy manifests, purpose strings, force unwraps and index access in iOS/Sources, scrubber and mini player gestures.
Like, rating and bookmark commands: iOS 16 and later no longer show them, so Previous stays on the Lock Screen.
