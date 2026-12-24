# Progress of the cloud runs (sound-library)

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change.

**About the checks on GitHub (24 December, 14:50):** a push no longer stops the check that is running. It is finished, and of all pushes made meanwhile only the newest one is checked next. So look for results under older commits too: `git ls-remote origin 'refs/cloud-results/*'`. Only five Mac jobs run at once for the whole project: push finished pieces, not every small step, and put `[skip ci]` into the message when a push only saves notes or is a sign of life.

## The owner's newest wish (24 December, 14:47; newer than the task text, and it wins where the two differ)
1. **Obvious things that are missing may be added now.** Test for "obvious": somebody coming from another good player looks for it in the first hour and wonders why it is not there. Write the candidates with a reason into this file first, then take the most useful and smallest ones. Each must be finished, tested and translated in one go, work with what the app already stores (no change of the database format), and need no new permission, account, service or outside code. No streaming services. Nothing half-built, nothing hidden behind a switch, no decoration. One commit each (`feat: …`), so that it can be taken out again. After 25 December 12:00 no more new things, only repairs and polish.
2. **Better design and handling is wanted, not only repairs:** fewer clicks for daily things, clearer words, better empty pages, calmer spacing and alignment, menus in the order people need them, small answers to every click. Always in the app's own style: native controls, system fonts, one accent, no decoration. Prove it with a picture or a test where possible.
3. **Everything has to feel instant and fluid.** Every click, tap and key shows an answer in the next frame, the finished result within 100 ms where the work allows it; scrolling, resizing, sheets and looks without a dropped frame, also with 50,000 songs; no work on the main thread that does not have to be there; pictures decoded away from it and at the size they are shown; no layout that is computed twice. Measure before and after, write the numbers down.
4. **Where waiting cannot be avoided, it is shown clearly:** anything that can take longer than 0.3 seconds (scanning, importing, analysing, syncing, copying, exporting, downloading, moving files, large edits, opening a sleeping drive) says at once what is happening, shows a real progress bar with numbers when the amount is known (a spinner only when it is not), can be stopped, and says at the end what was done or what went wrong. The rest of the app stays usable meanwhile. Nothing flickers: what is ready within 0.3 seconds shows no progress at all.

For this branch: Sound, library and syncing: here this means above all speed (scan, search, sort, start of a song, seek, tag writing, sync) and honest progress numbers that the pages can show; new things only where the library itself lacks something obvious.

Written on 24 December by a helper on the owner's Mac (last state 14:40). Its lab and its files other than these commits are not reachable from the cloud. The cloud run takes over from here: add your own part above this line and keep the file short.


Worktree `(local copy)`, branch `t3/audio-library-fuzz-audit`, base 31ab854.
Everything is committed locally. Nothing was ever pushed to or started on GitHub.

## LAB 3 of 30438de, 14:37: everything BUILDS. (The words "NOT BUILT" in the table below are out of date.)
Logs: `lab3.txt` here, full lists in `$SP/t/lab-sound-library-<Bundle>.log`.
- Existing tests all pass: QueueAndAutoDJTests, CoreSafetyFixesTests, TagPreservationTests, FormatCodecTests, all of SonoKeepAudioTests except my new class.
- 8f10ec8 (duplicates in the queue): the bug is gone. Still failing in `QueueRandomOrderTests`: only the test rule "nothing plays, but place 0 is marked" after shuffling an idle queue. That state is on purpose, the rule is too strict.
- f04a77d (short song in a crossfade): the short song is now heard at full level. The test only fails on the exact length (206 frames more, a fade starts at a block border of 1024 frames): needs that tolerance.
- 30438de (ID3v2.2): v2.2 frames are kept now. Left over: "releaseDate expected nothing, found the year" when date and year are edited together (v2.2, v2.3, v2.4), to be judged.
- `RandomTagTests.testAnyEditChangesOnlyWhatWasEdited`: writing FLAC in Ogg is refused (safe), the test must skip that sample.
- `RandomSearchTests`: ordinary searches agree; the same search as a SMART PLAYLIST rule gives other songs (format:lossless 0 instead of 297, has:booklet 313 instead of 79, cue:yes 0 instead of 26 ...). To be judged: `RandomSearchTests.swift`, SmartPlaylist rules in SonoKeepCore.
- `PlayerStateMachineTests`: clicks of 0.11 to 0.47 in every random round, and the first 1102 frames (25 ms) of songs 2, 4, 5 of an album are not bit exact. Not known yet whether the player or the test does that. `testEffectsAndCrossfadesNeverClick` passes.

## Commits (oldest first)
| commit | what | proof so far |
|---|---|---|
| ca46b58 | Tests: player buttons in random order, heard sample by sample; queue in random order. Adds a test-only offline output to `AudioPlaybackEngine` (`offlineOutputRateForTesting`, `renderOfflineForTesting`). | Built. The queue test ran and found the bug fixed in 8f10ec8. The first player test failed because of the test itself (-4 dB for songs without loudness tags; now switched off in the test). The two random player tests have never run. |
| 743ca1b | Tests: random tag edits in all formats, ID3 tags of other programs (`RandomTagTests`), random searches (`RandomSearchTests`) | NEVER BUILT OR RUN |
| 8f10ec8 | Fix `PlayQueueManager`: (1) Play Next / Play Now with the same song twice in the queue put it at the wrong place in the order without shuffle; (2) shuffle after the playing song was removed from the first place skipped a song | (1) shown by the failing test, (2) found by reading. Fix NOT BUILT |
| 61536b8 | Fix `AudioPlaybackEngine.preloadNext`: a next song that cannot be opened threw out the one chosen after it (gap instead of gapless) | found by reading, no own test, NOT BUILT |
| f04a77d | Fix `GaplessStreamFeeder.readStereoFrames`: a crossfade takes at most half of either song. Before, a 3 s song in a 12 s fade never got louder than about 0.38 | own test `testAShortSongIsHeardInFullLevelInsideALongCrossfade`, NOT BUILT OR RUN |
| 30438de | Fix `ID3TagCodec` (3 places): unsynchronised ID3v2.2 tags. Frames behind a cover were not read and were lost by an edit | covered by `testTagsOfOtherProgramsAreReadAndKept`, NOT BUILT OR RUN |

## First thing to do
A lab run of 30438de (HEAD, all fixes) has been waiting in line since 14:34; its result goes to `lab3.txt` in this folder, if it gets its turn. If not, build HEAD and run:
`SonoKeepCoreTests:QueueRandomOrderTests,QueueAndAutoDJTests,CoreSafetyFixesTests,RandomSearchTests`
`SonoKeepMetadataTests:RandomTagTests,TagPreservationTests,FormatCodecTests,DamagedFileTests`
`SonoKeepAudioTests` (all: the crossfade limit touches the shared feeder)
Failures of the new tests can be mistakes in the tests. Look at each one before changing the app.
More rounds: SONOKEEP_PLAYER_ROUNDS, SONOKEEP_QUEUE_ROUNDS, SONOKEEP_TAG_ROUNDS, SONOKEEP_SEARCH_ROUNDS (and _START for all but the queue).

## Found by reading, not proven, not fixed
1. `Sources/SonoKeepAudio/Engine/AudioPlaybackEngine.swift`, `AudioRenderState.prepareRenderChunk` (volume and fade loop, about line 2345): the fade-in runs on while the reader delivers nothing, so after a slow start the music can begin at full level = click. Idea: do not raise the fade for frames the ring buffer did not deliver; fading out must still go on. Test with `OfflinePlayer.waitsForTheReader = false`.
2. `Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift`, `MobileGaplessDecoderStream`: probably the same crossfade problem with short songs as f04a77d. Not checked, not changed: cannot be built here.
3. Same file as 1, crossfade part of `readStereoFrames`: a short read of the next song in the middle of a fade (error recovery) is filled with zeros = small gap. If `totalFrames` is too high (MP3 without a length header), the fade ends early with a jump in level. Rare.
4. `Sources/SonoKeepUI/State/AppState.swift:4953` `continueStoppedQueue` (UI, not my area): with nothing playing, "Add to Queue" leaves no current song (`currentTrackID` nil), so Play starts the selected or first listed song through `playTrack` instead of the queue. Check whether that replaces the added songs. Idea: fall back to `queueManager.queue.first`.
5. `AppState.startPlaybackOfCurrentQueueTrack` (UI): waits for `resolveFullTrack` between two quick presses of Next, so the starts may come out of order.
6. ID3v2.4 with the tag-wide unsync flag and a compressed or encrypted frame: `ID3TagCodec.storedFrames` (about line 829) keeps the bytes still unsynchronised but the new tag has no such flag. Very rare.
7. Songs whose sample rate differs from the device: each song has its own converter, so a join can be off by up to 0.086 for under 1 ms (measured earlier). Risky to change before launch.

## Not started
- Player: device lost and back, broken file in the middle, app level check of shown song and play counts (test in `Tests/SonoKeepUITests` with `state.playbackEngine.offlineOutputRateForTesting = 0`; plays count from 5 s on).
- Files: CUE with errors, .m3u8 with strange paths, odd lengths/rates/channels, good and bad files in one folder.
- Library: files changing during a scan, two scans, app killed in a scan, tag write or upgrade 4 to 8 (scan code: `AppState.performScan`, AppState.swift:6756; start from `DataSafetyRegressionTests`).
- Syncing with cuts, full disk, wrong clock, names in different case.
- Memory, threads and file handles over minutes; locks and allocations on the audio thread.
