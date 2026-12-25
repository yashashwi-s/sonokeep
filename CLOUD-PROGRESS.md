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

## State (25 December, fourth cloud run, since 00:42)

R-32 (phone's half): 8c96e7e, a song that breaks off keeps its place (MobilePlaybackEdgeTests). R-22: 0fc9ac1, the same rule as bc6df64 on claude/sound-library (MobileSyncedDeletionTests). Both are built and tested in f09ea33, with MobileToolScreenSizeTests and the servers.
Read again by a second helper and repaired: 7b30a77 a281bde ee33a19 37ffb89 35242e3 5f8fb14 (MobileReviewedPlaybackTests, MobileReviewedSyncTests), and f09ea33 (servers, MobileConnectTests). a70b678: MobileToolScreenSizeTests opens player, settings and tools in five sizes. 
A reviewer's day (wt4-journey, MobileJourneyTests): 1110b14 8362d8e 8969fff 3f9725a 3d039c8 0f34259 084687f 4cd2c07 eff9804 59987b8 c6fd109, and f2fdb6b. Green on both in e3c87ac. New rule: never read a song, work, and save it later; use `database.changeMobileTracks(ids) { song in ... }` (SongChanges.swift).
Still small and open from there: the app killed while sample songs are added leaves WAV files in Music/ListeningRoom-v1; a song deleted while a rescan reads its changed file can come back as a new song.
Widgets, iPad, touch (wt4-touch, MobileTouchAndWindowsTests): a18f1d7 1465628 90b5192 8427def 0810d6d, and 6f39234 (a repeating passage renews the Live Activity). Green on both in e3c87ac.
Small, open from there: with two iPad windows, "Couldn't Resume Queue" and "Import Failed" show in both (SavedQueueResumeFeedback), and Stop beside "Contacting server" works only in the window that asked. Widgets ask for a refresh every 30 minutes, on purpose (they recover after a restart).
A day offline, permissions, Siri, tools (wt4-offline, MobileOfflineDayTests): a459334 d816e8a a16bb4c ed3d20c 2727873 e2e862f, and efb177b (loudness scan). Green on both in e3c87ac.
Decision: "Pause SonoKeep" and "Resume SonoKeep" both run Play or Pause and stay so. Separate actions need two more App Shortcuts, and all ten allowed ones are used.
REVIEW.md, 25 December (MobileSecondReaderLibraryTests, MobilePlayerSecondReaderTests; green on both in e3c87ac): R-76 (DSD, taken from claude/sound-library), R-47 34e85eb, R-65 1ef8abd, R-44 6fd1df4, R-73 fe74823, R-46 43d26e4, R-75 0558300 (no test), R-67 e2a31c3 (`shownName`, only where names are shown), R-62 4236e5c, R-74 192b53d, R-48 b2e95e8, R-71 2b944fd, R-43 87d9502, R-49 59b972b. R-34 R-63 R-68 R-69 were repaired here before.
When claude/sound-library comes in: the body of `mobileLook(keeping:)` (MobileAppearanceCoordinator.swift) becomes `toAppearancePreferences(keeping: current)`.
The widget shows the station while the radio plays: c79d30d. "Various Artists" is translated on screen: 19e3362, green in 3174b06.
68aea5b: built, all iPhone tests passed except MobileReviewedSyncTests.testTheNightTaskRuns... (it used iOS's real task planner, which throws in tests; the app registers its tasks at launch). Corrected. A test with MobileSyncBackgroundTasks always needs its own `taskSubmitter`.
REVIEW.md, second round (green on both in e3c87ac): R-87 7d4bbc4, R-90 0208f0c and dbe65fd, R-83 R-84 R-85 R-89 dbe65fd (the Live Activity ends while a station is on, the system shows the station itself). R-88 stays, it errs on the safe side. R-86 left open: a song taken out of a playlist by hand and deleted from the phone while a sync runs stays in the Mac's playlist; making up for it later needs a note that survives the deletion.
Small features, 25 December morning (MobileFirstHourTests; wait for a check): c71500b order of Songs and Albums remembered, 4cb5630 marked songs to the queue, 8ddbe51 playlist shown by title, artist, album (only the page, stored order untouched), 4f31af8 recently used playlists; polish 5a238c1 47340f5 cdd8b18.
Left out, with reason: marking several songs in playlists, albums and folders (second selection mode on several pages, after the launch); search field inside Songs and Artists (crowds the iPad's toolbar, nobody can look); sorting a playlist for good (cannot be undone); "Recently added" as playlist order (only the date in the library is known); remembering Albums' Archive or Rack view (the owner could decide).
Memory for 50,000 songs (wt6-large, MobileMemoryTests; waits for a check): 66adbe0 17108dd 6e8853a 20c5da2 21304f5 40069a4 f7a6fa2 3d2164f 346a6b2 6b1ef79 97ec45b 2c362da ece80b0, and a97f615. Estimates from the size of a Track (1,312 bytes without texts, measured on Linux): steady 630 to 320 MB, while reading again 1.4 to 0.8 GB. Not measured on a device.
Rules since then: artists, genres, folders and smart playlists hold `SharedSong` (Library/SharedSongs.swift); use `.songs` for rows and counts, `.tracks` copies every song. `queue` in the player is not @Published any more, objectWillChange still fires.
Left for after the launch: a copy-on-write box in Track.swift (shared with the Mac), AlbumGrouper.swift:302 (about 150 MB for a moment), the search index (about 65 MB), the saved queue in a file of its own (2.3 MB in UserDefaults at 50,000 songs), the queue in the iPad's shell.
Left until after the launch, with R-30: a Mac restored from a backup does not get the phone's older ratings, hearts and playlist edits again (pushOutboundMutations, lastOutSeq), and its new plays reach the phone only once they pass the old count (mergePulledTrack). Sending everything again could count plays twice.
Small, open: AudioDecoder.swift:260 has an English message that shows for about two seconds.
When claude/sound-library comes in: MobileSyncManager already uses SyncMergeEngine.mergePulledTrack; take its tests for it from there.
wip branches: nothing in them is missing here; they can't be deleted from the cloud.
Syntax check on Linux: `docker run --rm -v "$PWD":/w:ro -w /w swift:6.2-noble swiftc -frontend -parse FILES` (start dockerd first).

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
- Importing the same Discogs file again overwrites grades, notes and hand-made links of those copies (DiscogsCollectionCSVImporter.swift:294): needs a decision how to merge.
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
