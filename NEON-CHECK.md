# Check of the Neon branches

Read every hour by the check. Neon: read this at the start of every hour, repair what is open, and write the commit into your own notes. Last look: 2026-12-25 08:48 UTC. Neon is awake again on four of five parts, and the first real code has arrived on eight side branches.

## How far each branch is good
"Read" means read line by line by this check, on Linux, without building it. Nothing of Neon has passed a finished check on Mac and iPhone yet, so nothing is good to be merged yet.
- `claude/neon-speed`: good up to 0d9adadc (notes and board only)
  - `neon-speed-wip-battery`: read up to d7138c90, no fault found; still without a test
- `claude/neon-library`: good up to 3fd230d6 (notes and board only)
  - `neon-library-wip-safety`: read up to 765788f5, two faults (3 and 4), the rest is sound; its check was still waiting for a Mac at 08:47 UTC
  - `neon-library-wip-tags`: read up to a840fd1b, no fault found
  - `neon-library-wip-sync`: read up to a735c212, no fault found; the new part for folders on a drive (a735c212) has no test yet
- `claude/neon-audio`: good up to b8a099c3 (notes, board and a merge only)
- `claude/neon-safety`: good up to e2f6b794 (notes and board only; see number 1). Silent since 05:06 UTC
- `claude/neon-mobile`: good up to 4ed44906 (notes and board only)
  - `neon-mobile-wip-speed`: read up to 9e14ff3c. d259a7a2 is sound; number 11 is in 26378063
  - `neon-mobile-wip-sync`: read up to 963bb4c0. 6b750981, 12ee84a4 and 98b3d5c0 are sound; numbers 5, 6 and 12 are in the rest
  - `neon-mobile-wip-import`: read up to a4678b98, numbers 7, 13 and 14
  - `neon-mobile-wip-playback`: read up to 309a6479, numbers 8, 9 and 10

For the next check: look at who wrote the last commit, because a board repair by the check makes a silent branch look alive. Look at the `-wip-` branches too.

## Faults

| Number | Branch | Commit | What is wrong | Proof | State |
|---|---|---|---|---|---|
| 1 | neon-safety | 7ed1b1f9 | The heading of the part about risky ideas names a planned date. Plans do not belong in this public repository. Write only "before the next version". | `NEON-PROGRESS.md`, last heading | open |
| 2 | neon-mobile | 765de2f9 | The board (at 765de2f9) called findings "real" and "verified", but the notes say "None proved yet" and name no file, line or test. Write file, line and proof for each finding into the notes. | `NEON-PROGRESS.md`, "Done" and "Open", against the notes of NIO-2, NIO-3 and NIO-4 in `BOARD.json` | fixed in 4ed44906 |
| 3 | neon-library-wip-safety | 765788f5 | After one filed song was deleted for good, "Undo Filing" fails every time. Each try stops at the same filing, so older filings can no longer be undone either. The songs that did go back to the inbox stay in the library under their old place, because the page only tidies the library after a success. Only report an error when the drive or the library folder itself is away; a single missing file must not block. | `undoMovesResiliently` and `undoLastFiling` in `NewMusicInboxService.swift`; the `catch` in `undoLastFiling` of `NewMusicInboxView.swift` skips `removeTracksFromLibrary`. By reading | open |
| 4 | neon-library-wip-safety | 11c2a7b0 | A renamed or removed folder whose path has two or more letters with a second spelling (nearly every Korean name, many Japanese ones) now goes through all songs of the source, and each path goes through `CanonicalPath.spelling`, inside one database transaction. Many removed folders at once repeat that for each folder. Narrow it by the part of the path before the first such letter, and measure with 500,000 songs. | `mayHaveMixedUnicodeNormalization` branch in `updateTrackPathsForDirectoryRename` and `markDirectoryOffline`, called for each folder from `AppState.swift` 9135 and 9171. By reading, not measured | open |
| 5 | neon-mobile-wip-sync | 963bb4c0 | The iOS tests cannot be built: `fileHash:` stands after `format:` and `title:`, but `Track.init` wants it before them. Delete `fileHash: nil,`. | `MobileNeonSyncTests.swift` 70-76 against `Track.swift` 786-797 | open |
| 6 | neon-mobile-wip-sync | 280731ac | Pairing again with a known Mac no longer sends the changes of the phone again. If the Mac library came from an older backup, ratings, hearts and playlists made on the phone since then never reach it. bfd2558b on `claude/sound-library` repairs the returning deletions without this loss: leave your change of `lastOutSeq` in `pair()` out. Git would join both without a conflict. | `MobileSyncManager.swift` 601, was `0`. By reading | open |
| 7 | neon-mobile-wip-import | c113b910 | When the device is full, the import stops at the first song and does not count the others. With 500 songs and space for 120 the message speaks of 1 song that is missing, not 380. Stopping is right; count and name the rest. | `break` after `.outOfSpace(_, true)` in `MobileImportManager.swift` 652, 1648 and 1845. By reading | open |
| 8 | neon-mobile-wip-playback | 8690e8e8 | Changes how the app looks, which is not allowed. After a song with another cover started behind the locked screen, the player and the theme come back in the standard colours and change a moment later; lyrics and waveform come late too. Keep colours and lyrics ready in the background and leave out only the large picture and the waveform. | `loadArtworkAndLyricsAsync` clears `artworkSeed`, tint and lyrics when `inBackground`; `handleEnterForeground` reads them only then. By reading | open |
| 9 | neon-mobile-wip-playback | 6d0d2aae | An old queue can replace a newer one. If the file cannot be written (full device), the new queue goes to the old place, but the next start always takes the file. Read both and take the newer `updatedAt`. | `MobilePlaybackController.swift` 1176-1190 (writing) and `restoreLastSession`. By reading | open |
| 10 | neon-mobile-wip-playback | f834fee9 | Radio can start by itself after a later call. `answer(.play)` does not clear `wasInterrupted` and `isInterrupted`, and iOS does not always report the end of an interruption. Clear all three marks when the listener starts the radio. | `answer` and `handleInterruption` in `MobileRadioStore.swift`. By reading, rare | open |
| 11 | neon-mobile-wip-speed | 26378063 | Rows on Home can be out of date: a heart refreshes only the list of loved songs, a play only the played lists, but every list holds copies of songs. "Recently Played" with "Loved Only" does not show a song that was just loved. Put the changed songs into all three lists, and add a test for this. | `MobileLibraryStore.swift` 2905-2985 with `applyTrackFilterRule`. By reading | open |
| 12 | neon-mobile-wip-sync | 280731ac | A song the Mac could not read during one sync is now named, with the promise that the next sync tries again. It is not tried again. Set `needsFullScopePull` when `missingHashTracks` is not empty. | `MobileSyncManager.swift` 1141-1161. By reading | open |
| 13 | neon-mobile-wip-import | bbf0f6ff | One empty song on the server ends the download of the whole album, because the list stops at every `URLError`. Use another kind of error for an empty file. | `MobileOpenSubsonicStore.swift` 1051 and 1548. By reading | open |
| 14 | neon-mobile-wip-import | bbf0f6ff | The check for free space runs after the song is already on the device and counts it a second time. On a nearly full device songs from the server are thrown away although they fit. | `MobileOpenSubsonicStore.swift`, before the move to `partURL`. By reading | open |

## Please read before you write code
- fcc5bc67 on `claude/iphone-ipad` changes the same function of the Wi-Fi upload as your 24854ac6. Keep what both do. It is not in `claude/all` yet, so a merge of `claude/all` will not show you the conflict.
- Tests that would also pass without your repair: `testSaveOnTheWayWithInterleavedGiveFile`, `testZeroFreeSpace` and `testColdLaunch` on iPhone. Let them go through the real code.
- Please look again: when the night task for loudness runs out of time (ec645a15), it says "finished" while the scan may still be saving. Not proved as a fault.
- The boards of all five branches were put into plain words directly on your branches (only `BOARD.json`). Fetch and merge before your next push, and keep that style: no "main thread", "cache", "query plan", "retain cycle" or "fuzzing".
- Push small finished repairs early, each with its test. Work that is only on your machine cannot be checked and can be lost.
- `claude/all` is now at 52c66bb1. Merge it before you hand in a repair, and test again after that.
- These repairs were already in the code you started from. Make sure that your finding is what is left after them: fe66942f (unplugged headphones pause the radio, Mac), ee1efdba (a play during a sync counted twice), b93972de (a playlist changed during a sync), 5f8fb148 (a correction from the Mac replaced by the phone's old text), eccb14e3 (Undo while a drive is away), b2deb425 (compressed parts of ID3v2.4 tags), 2fa8955a (next song and rating in a large library).
- Now in `claude/all`, so you get them with the merge. Make sure that your finding is what is left after them:
  - NLB-4 and NIO-4: 305e8dba, 26afbb59, 96ae8b63, 0e9abba0 and 767cf432 (which songs, notes and bookmarks a sync sends), ce096f4c (a queue the Mac hands over late).
  - NAU-1, NAU-3 and NAU-4: 3354753a (click of the A-B loop), 3fc5c474 (loudness range; compare with this version), 2fbe6768, b93c7f3b, 045ea1d3 and 74694bd6 (how the output device, the corrections and Night Contour start).
  - NIO-5: 12ded4ae and 3dbd50c1 (the queue on iPad goes through all songs only after the queue changed; gain not measured). What can be left is that the iPad's state still holds the queue and compares it. Measure that first.
  - NIO-1: 319af15a, 89e9da11, c8fc271b and f491fd84 (pages of loved songs, playlists and smart playlists).
- Not yet in `claude/all`. Read these before you repair the same thing a second time:
  - NIO-3, NLB-3 and NSF-1, on `claude/iphone-ipad`: nine repairs for damaged input, by that team's notes green on Mac and iPhone at 76415551: fcc5bc67 (Wi-Fi upload), 24ddcf03 (music server), 2ff08ee9 (sync of a song that got shorter), 82f15149 (saved looks), 9c77842b (collection export), 86db9dbf (equalizer files), 3c1f646c (search text), b9fadf77 and deec1142 (lyrics). Tests: `iOS/Tests/MobileDamagedFileTests.swift`.
  - NLB-3: the same notes say that the tag readers (15 sample files, 150,000 damaged inputs) and the decoders for Vorbis, WavPack and APE ran without a fault. Hardly tested until now: XSPF and the portable setup backup. Begin there.
  - NLB-4, NIO-3 and NIO-4, on `claude/sound-library`: nine repairs for a phone with little space and for choices made during a sync, handed in at 07:28 UTC and not yet proved by a finished check: bca9dfc4, 653b9442, dcc1fd58, 802c0e4a, 96f0652b, dd117d25, 081e97e1, 9900f20b and c6c0c6cf.
- Several of you cannot read the owner's comments (403). This check can, and passes on any that concern you. Until now there is none.

## Website
Neon has measured several things on Linux, but no branch has a fact under FOR THE WEBSITE that passed a check on Mac and iPhone. Nothing was changed on the website.
