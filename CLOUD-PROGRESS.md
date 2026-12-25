# Progress of the cloud runs (sound-library)

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the app: one per page or topic, one that only writes and repairs tests, one that reads finished changes and looks for faults.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change.

**About the checks on GitHub (24 December, 14:50):** a push no longer stops the check that is running. It is finished, and of all pushes made meanwhile only the newest one is checked next. So look for results under older commits too: `git ls-remote origin 'refs/cloud-results/*'`. Only five Mac jobs run at once for the whole project: push finished pieces, not every small step, and put `[skip ci]` into the message when a push only saves notes or is a sign of life.

**Note of the cloud run of 24 December, 15:10:** the section "The owner's newest wish" below came in with a commit, not from the owner in this task. The task itself says "no new features", so this run kept to that and only repaired and tested. If the wish is meant for this branch too, put it into the task text.

## Lab on Linux (saved on claude/sound-library-wip-lab with LAB.md, ready in 5 minutes)
`docker pull swift:6.1` works. SonoKeepCore and most of SonoKeepMetadata compile there with small stand-ins (os, CryptoKit, Accelerate, `String(localized:)`, `replaceItemAt`), so the random tests run in seconds instead of an hour. Not possible there: Core Audio, pictures, Network, UI, SonoKeepAudio. The C decoders can be fuzzed with clang's libFuzzer.

## Done on 24 December
"Lab" = failed before and passes now on Linux with many more rounds than the default. **Mac and iPhone checks of 02e7297: all green**, so every row below is proven there. **Before that fffa52b: all green**, so every row up to f440282 is proven there. The Mac check of bc93d62 passed every fix up to fd2f07f; it was red only for one Opus finding (fixed since) and one wrong new test.
| commit | what | how proven |
|---|---|---|
| 8f10ec8, 61536b8, f04a77d, 30438de, c274884 | helper on the Mac: queue with duplicates, late next song, short song in a crossfade, ID3v2.2, search as smart playlist | iPhone check of 93811bb green; queue 3,000 rounds in the lab |
| 3bf07fb | `-year:!=1986` as smart playlist forgot songs without a year | lab, RandomSearchTests |
| a2a6655 | ID3v2.3: catalogue number, barcode, work, orchestra were cut at a semicolon; AIFF texts ended in a zero byte | lab, FormatCodecTests, RandomTagTests |
| 4240e1a | iPhone: crossfade longer than a short next song | own test, iPhone check |
| 178bd82 | Mac: seek and skip waited 14 ms for a fade that large buffers begin later; fade-in ran on while the disk was late; a next song ready late lost gapless | own tests, Mac check; before, every round of the random player test had clicks of 0.1 to 0.5 |
| ea5ed60 | playlists and CUE: quotation marks, leading spaces, line breaks, control characters; unreadable start time; repeated song numbers | lab, RandomPlaylistTests, 1,500 rounds |
| bf2fa02 | app killed in its first start or an upgrade: built-in layouts, virtual tags and tag tools stayed missing | lab, KilledUpgradeTests: a kill after every single commit, new library and upgrade from schema 4 |
| 690b667 | removed folder left its lyrics in the search (row numbers are used again); notes, editions and saved queues were lost when an entry is replaced | lab, RandomLibraryTests, 54,000 changes |
| f0d2662 | undo of moves stopped at the first blocked file and could not be repeated | lab, RandomOrganizeTests, 3,000 rounds |
| ea69bc1 | an edit of a WAV, AIFF or MP3 with a damaged header threw the song away; undo not exact for DSF, WavPack | lab, RandomTagTests, 7,200 damaged files |
| 73f3d20 | Mac: click when Next, Stop or a seek followed Pause at once, and when music went on after a seek in pause | own tests, Mac check; PlayerStateMachineTests finds no click any more |
| 7bd6206 | drive sync: wrong song under a name ("Song (2)"), very long Japanese titles not copied, songs taken off the list stayed | lab, RandomDriveSyncTests, 4,800 syncs with cancels |
| f440282 | a scan took back ratings, plays and edits made while it read the file | own test |
| 0d6aadf | Mac: click when Next was pressed twice quickly, or Stop right after it | own test, check still running when this was written |
| 6c00551 | inbox: every album with "eac" in its path (The Beach Boys, Peace) was called a rip | own test; found by a check that failed by chance |
| 2440b62 | inbox: filing several albums from one folder, or one album from several folders, was refused completely; lyrics went to the wrong album | RandomInboxTests, lab 3,000 rounds |
| f0bdac6 | phone sync: a half-loaded file longer than the song blocked that song for good; a file cut during the transfer could be asked for without end | own test, check still running when this was written |
| 14fef86 | inbox: a damaged ZIP with huge sizes crashed the app at every scan of the folder | RandomInboxTests, lab 100,000 damaged archives |
| 6a7e655 | DSD played as normal sound: a tick (drop to zero, error 0.5 on a tone at half volume) at every join of a continuous album and after every seek | lab: error now exactly 0 for DSF and DFF at all three rates; own test compares every sample; 3,000 damaged DSD files |
| fd2f07f | other apps on the network (OpenSubsonic): a song from a CUE sheet arrived as the whole album file, so every song started the album | own test compares every sample; check still running when this was written |
| 8e338f3 | (no bug found) strange names and numbers through mixes, radio, search, insights, albums, database | StrangeSongsTests, lab 600 rounds |
| (no change) | jumps in Vorbis and WavPack files | lab: 3,000 random jumps, every sample the same as playing through |
| aea36ed | drive sync: when the list of songs on the drive was damaged (drive pulled out too early), the next sync copied every song again as "Song (2)" | RandomDriveSyncTests now damages the list; lab 250 rounds |
| 32eda7e | Opus: some jumps were off by up to 0.05 for a moment | SeekAccuracyTests (every kind of file against playing straight through; all others were exact: FLAC, ALAC, MP3, AAC, AIFF, WAV, WavPack, also as CUE sheet) |
| 82377d3 | large library: Next pressed twice quickly could play the earlier song while the later one was shown in the queue | own test, check still running when this was written |
| c180db9 | precaution: tag edits, moves to another drive and drive syncs wait until the data has reached the drive before the old file goes | a real power cut cannot be tested; old tests stay green in the lab |
| (no change) | full disk | lab, on a real tiny disk: 900 tag edits and their undo (file complete or untouched to the byte), 60 drive syncs, 300 moves to another drive and back, a library with 556 refused writes; nothing lost, half-written or doubled |
| (no change) | 700 damaged library files opened, read and written | lab: no crash, none lost; 285 refused with a message |
| (no change) | tag readers: 78,000 damaged files; importers for playlists, CSV, lyrics, equalizer, iTunes, foobar2000: 160,000 damaged files; memory and open files over 4,500 tag edits and 150 libraries | lab: no crash, slowest 0.08 s, no growth |
| (no change) | C decoders for Vorbis, WavPack, Monkey's Audio: 1.5 million damaged files, no memory error, no hang | libFuzzer with address and undefined-behaviour checks |
| 1320225 | review R-7 and R-8: ratings, hearts and edits made during a scan vanished from the screen or the library; also tags written into a file after the scan had read it, and edits taken back | lab: failed before, pass now; app test `testRatingsGivenDuringAScanStayOnScreen` green on the Mac |
| 70c7f7d | Mac: after losing or changing the output the song went on up to 0.25 s too early (a stale position; it was the red test of the check of f6ff0ef) | `PlayerEnduranceTests` now allows 600 samples, not 15,000; green on the Mac |
| b32e68c, 84535c1, d3a9ade | phone sync, playlists: removed songs came back, new names were undone, deleting a song from the phone took it out of the Mac's playlist | RandomPhoneSyncTests, PhoneSyncRuleTests; lab 500 of 500 rounds (before: 22 of 60 failed). Lab uses the real merge rules and Mac server, the phone is a model; Mac and iPhone check green |
| bc6df64, 6254a4d | phone sync, tags: the phone could miss a Mac edit for good; an older phone edit beat a newer Mac one; library-only lyrics were missing from the first sync | the same |
| b8f2bc1 | phone sync, notes, loops, queues, copies, bookmarks, smart playlists: edits or deletions made on a slower clock were undone; copies deleted on the phone always came back | the same |
| c133d0b, f889603, 0e1c4ef, 0f60488 | speed with 50,000 songs (lab on Linux, ms before -> after, median of 3): smart playlists sorted by album artist 3141 -> 409, by album 1857 -> 632, by year 1567 -> 806, genre is Jazz 223 -> 72; folder tree 826 -> 434; covers of the column browser 1145 -> 336; grouping all albums 2931 -> 1805; search without a hit 1076 -> 882 | QuickAnswerTests: same answers as the slow way; same output for 50,000 songs (album grouping: only 10,000 random texts through its helpers). Not measured on a Mac |
| f045166 | sorting a list (10,000 songs, lab, ms before -> after): album 561 -> 80, artist 701 -> 185, album artist 737 -> 183, genre 1080 -> 447, title 588 -> 420, calculated tags 1675 -> 563; numbers unchanged | QuickAnswerTests; lab: same order as the old code in every column, 6 random libraries. App built and tested on the Mac |
| fc6652b | review R-19: stopping a drive sync while playlists are written deleted the ones not reached | own test, green on the Mac |
| 8d5379a | review R-24, R-28: the phone never got songs of a drive that was away at the first sync, and never heard of a removed music folder | own test, lab; the change log keeps one entry per song however often a drive comes and goes |
| b9bece3 | review R-29: a bookmark renamed on the Mac kept its old name on the phone. The new name renews `createdAt`, the newer date wins; no database change, `AppState` untouched | PhoneSyncRuleTests, lab: failed before, passes now |
| cd39628 | speed effect: with the pitch following the speed every change clicked (up to 0.4 on a tone of 0.75), also at the end of a fast song; at 88.2 kHz and more samples could be lost; iPhone: the last 80 ms of the last song were missing, the next song was marked too early | RandomSpeedTests, lab: 134 of 400 rounds with a click before, 0 of 1,000 now; player tests for Mac and iPhone |
| a31ace9 | Mac: a new speed was heard behind the 2 to 3 seconds that are buffered | own test |
| b2deb42 | ID3v2.4: a compressed or encrypted frame of a tag-wide unsynchronised tag was unreadable after an edit | own test, lab: failed before, passes now |
| 8c6a027 | crossfade, Mac and iPhone: when the ending file is shorter than it says, the next song jumped to full level in the middle of its fade | own tests |
| 752cf1f | sync to a drive: the progress counted songs that are already there, so the bar ran to 99 % and stood still | own test |
| (no change) | equalizer, stereo controls, crossfeed, loudness, limiter, night mode together: random changes, any block size | lab: 60 rounds here and 100 with the version of claude/audiophile: never above the limit, the same for every block size, the file's own samples again when all is off |
| 82e968d | Mac: at another speed the next song was shown, and got its own loudness, up to 80 ms of music too early | own test |
| efe2b30 | Mac: after clearing an A-B loop the buffered repeats played on for up to 3 s | own test |
| d3a892e | phone sync, Mac side: a batch sent twice at once, or the app ending between two steps, counted plays twice; ratings, plays, edits and playlist changes made on the Mac during a push were overwritten | PhonePushTests, lab: failed before, pass now |
| 0c1218b | phone sync, phone side: the same for what is done on the phone while it takes over the Mac's songs | RandomPhoneSyncTests, lab |
| 5037f89 | review R-76: iPhone and iPad refused every DSD file (`#if os(iOS)` in `AudioDecoder.openDecoder`) although all pages promise them | own test plays a DSF tone; the file itself is checked in the lab |
| 9225127 | search for text reads only the text columns: no hit 396 -> 79 ms, inside a word 356 -> 92, `title:` 329 -> 39, `searchTracks` without a hit 574 -> 322 (50,000 songs, lab, medians) | 13,836 random searches with the old and the new program: the same answers; 164 more could not be compared, because Foundation on Linux crashes there (NUL signs; not known whether a Mac does) |
| 10be4a9 | scan manifest 260 -> 207 ms | same output for two libraries, one with many CUE songs |
| 7c21989 | a file reached through a link was counted and listed twice; the search for files and for duplicates can report numbers and be stopped (`onFound`, `onProgress`) | HonestProgressTests, functions tried in the lab |
| f167486, d40ee2c | list pages: a search with signs or a phrase trusted the word index, which drops signs and spaces (`album:C/` listed "Café", `love-blue` also "Love Blue"); only single words of letters and digits skip the second look now | RandomSearchTests now demands the same songs from the list and the search; lab: failed before, 40,000 random searches: one gap found in the first version (a space at the end inside quotation marks), closed; green on Mac and iPhone; page of the list with 50,000 songs (lab): phrase with 10,000 hits 66 ms (one plain word 6), word with a sign and 1,000 hits 19 ms (12) |
| 9ba96f2 | an impossible dynamic range (phone sync, damaged library; not from tags of files) overflowed when added up and ended the app (`CreditsGraphEngine.swift:211`, `PressingForensicsView.swift:720`); it is removed when a song is stored, as with all other numbers | own test, lab: failed before; 17,000 rounds of StrangeSongsTests pass; rows already in a library keep the value until they are stored again; green on Mac and iPhone |
| aad299e | Mac: Play after "Add to Queue" or "Play Next" with nothing played yet replaced the queue by the list on the screen (`continueStoppedQueue` gave up without a current song, and the songs just added were still selected) | two tests in EverydayUseRegressionTests, Mac check to come |
| 8d0f5ee | (no bug found) both loudness meters: the ten signals of EBU Tech 3341 and 3342 at up to 4 sample rates at most 0.04 LU off; 60 random signals against ffmpeg `ebur128` | lab; LoudnessReferenceSignalsTests, Mac check to come. Known: the loudness range takes the lower rank (`floor`) where Tech 3342 rounds, up to 0.7 LU from ffmpeg on short or very uneven clips; under 400 ms the player's meter shows nothing while ReplayGain measures the clip as one block |
| (no change) | when a play is counted (`AppState`, `checkScrobbleThresholdIfNeeded`, `handleTrackDidFinish`) | read only, no fault found |
| ce4cee4, 245a83e | large library: pages sorted or searched by a custom tag stayed old after the tag was edited, or after a rating, heart, play or skip that the tag looks at | RandomListChangesTests (23 sort orders, two stores, changes while pages are read), lab: failed before, 300 rounds pass; Mac check to come |
| 92d1884, ad4abaf, 783566f, fed3073 | a smart playlist saved from a search differed: songs without a title, patterns across two fields, `source:` matching a hidden UUID, `custom:` numbers with `-` and `!=` | RandomSmartPlaylistTests, lab: 1,800 rounds; Mac check to come |
| bd487b2 | column browser before the library is read whole: album artists missing, a DSD row that finds nothing, 10 before 9, genres twice, covers missing; years now upwards as after the full read | QuickAnswerTests, lab; Mac check to come |
| ef549e0, 58c0fab | 50,000 songs, release build in the lab, ms: all songs by album 654 -> 520, by title 839 -> 708; album names 369 -> 137; album page by artist 349 -> 128, by year 243 -> 127; songs of one album 238 -> 179. (The "1482 -> 482" in the message of ef549e0 is misleading: it was mostly a slowdown of bd487b2 itself) | same output for 50,000 songs and 6,246 albums; Mac check to come |

**Mac and iPhone checks of effb3f2: both green, nothing is waiting for a check.** claude/sound-library-wip-signs is merged.

**Mac and iPhone checks of 4781fed: both green, so every row up to 7c21989 is proven there** (speed figures only in the lab). No unfinished work: claude/sound-library-wip-sync, -wip-library and -wip-speed are merged or outdated, -wip-lab is the lab.

Also tried with new seeds on 25 December, nothing found: 4,060 rounds of library changes, 4,000 of the queue.

Next ideas: `FileOrganizer.executeMoves`, the inbox and the importers have no progress numbers; the lab can build the real Mac server (lab/sync) for more random phone syncs.

## Speed, still slow (50,000 songs, lab, ms)
Loading all songs 750 to 1170; a search that mixes text OR other rules still builds every song; classical works 338; scan manifest 366; column browser labels 457; jump to the end by album artist 203; saving 200 scanned songs 208. Reading the tags of a file takes 1 to 3 ms, writing 10 ms (8 MB MP3) to 54 ms (30 MB WAV), nearly all of it copying the file.

## For the pages of the Mac app (claude/mac-app), honest numbers of a scan
In `AppState.performScan` (lines of this branch): 6996 the number is sent every 25 files, so it ends below the total; 6728 pass `onFound` for "n found so far"; 6882 CUE sheets are not counted; 7021 skipped files with CUE rows are missing from the final total (`skippedUnchangedCount += existingFPs.count`); 6732 a scan cannot be stopped (when it is: write `pendingBatch` and `pendingMoves` first and never go on to "mark missing songs offline"); 6695 two sources share one text. `AudioIntegrityVerifierView.swift:184`: the number can go back, use `max`. `DuplicateQualityMatrixView.swift:1123` can pass `onProgress`.

## Open: found by reading, not proven
- Phone sync, proven in the lab, not repaired: a title the Mac writes into the file gets no time (`AppState+TagWritingAndSnapshots.swift:559`), so an older phone edit wins; after a change from library-only to writing files an older phone edit of another field is dropped (`SyncMergeEngine.swift:731`, same rule at 722). Setting the time at line 559 cures the first and makes the second happen after every written edit. It needs a time per field: too risky before launch. claude/mac-app sets the time now (98035ac, R-45): the newer correction wins, and what stays is that an older, not yet synced phone edit of ANOTHER field of that song is dropped. Proven with the merge rules in the lab; accepted as the rarer case.
- Phone sync, by reading: `iOS/Sources/Sync/MobileSyncManager.swift:2304` a playlist edited on the phone between reading and saving is overwritten (short gap; `mergeManualPlaylist` fits, but `buildUpdatedPlaylistSnapshot` has to be split); `MobileSyncScheduler.swift:570` and `:687` read, then save (milliseconds; `upsertPulledTracks` fits).
- When joining claude/iphone-ipad: use `upsertPulledTracks(_:readAs:originDeviceID:)` instead of its loop with `keepNewerPhoneEdits` and the `upsertTracks` after it, which by reading still loses a play that ends in between. Keep `mergePlaylist` and the lyrics on snapshot pages of this branch.
- `AppState+TagWritingAndSnapshots.swift:343` to `:589`, a rating or play during a tag write: review R-31, repaired on claude/mac-app (83f9174).
- Review R-17 (thump up to 22 dB when the headphone correction changes) is in e88cc2c, which is only on claude/audiophile; the line does not exist here. To repair there: `if isNewSlot || typeChanged || isLargeChange`.
- For whoever joins the branches: `MobileSyncManager.swift` collides with claude/iphone-ipad; `mergeRemoteTrackIntoLocal` lives in Core now as `mergePulledTrack`.
- `AppState.performScan` (UI): two files that swap names while the app is closed (01.mp3 and 02.mp3) also swap ratings, plays and playlist places, because a row is found by its path first. Finding rows by size and time first would touch every scan; not before launch.
- Phone notes: two bookmarks set on Mac and phone at the same tenth of a second of a song stay different on both sides (`SidecarMergeEngine.merge`). Very rare, nothing is lost.
- `iOS/Sources/Sync/MobileSyncScheduler.swift` about line 699: when a song's tags change on the Mac, the phone loads the new file and keeps the old one, which nobody sees any more. Retagging a library can fill the phone. Deleting it at once can break the song that is next in the queue (the queue remembers the old path); sweeping the folder later can delete music when paths are out of date after a reinstall. Needs a decision after launch.
- Lists and smart playlists, seen while testing, left as they are: `orchestra:x` saved as a smart playlist becomes "any text contains x" (needs a new rule and a new visible text); `custom:edition:>7` saved also lists words such as "Live"; before the full read the column browser has no "(No Genre)" row; a smart playlist limited to 5 minutes is empty when its first song is longer; `CollectionFocusFilter.toSmartPlaylist` is too wide for 16-bit, but nothing calls it.
1. (fixed in 178bd82)
2. (fixed in 4240e1a)
3. (fixed, crossfade with a file that is shorter than it says)
4. (fixed in aad299e)
5. (fixed in 82377d3)
6. (fixed, compressed frame of an unsynchronised tag)
7. Songs whose sample rate differs from the device: each song has its own converter, so a join can be off by up to 0.086 for under 1 ms (measured earlier). Risky to change before launch.
8. (random tests for the inbox added in 2440b62)
9. A CUE sheet of which songs are left out is read again at every scan (`AppState.performScan`, `isUnchanged` compares with `sheet.tracks.count`). Only costs time.

## Not started
- Player: random tests of the play counts at app level (read, no fault found).
- Syncing with a phone: cuts at every step (merge rules and the retry of a cut push read and found right).

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

For this branch: Sound, library and syncing: here this means above all speed (scan, search, sort, start of a song, seek, tag writing, sync) and honest progress numbers that the pages can show; new things only where the library itself lacks something obvious.
