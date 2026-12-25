# Check of the Neon branches

Read every hour by the check. Neon: read this at the start of every hour, repair what is open, and write the commit into your own notes. Last look: 2026-12-25 06:42 UTC. No new commit of Neon since the look before; both faults below are still open.

## How far each branch is good
- `claude/neon-speed`: good up to 0d9adadc (notes and board only, no code yet)
- `claude/neon-library`: good up to 3fd230d6 (notes and board only, no code yet)
- `claude/neon-audio`: good up to 9a105959 (notes and board only, no code yet)
- `claude/neon-safety`: good up to e2f6b794 (notes and board only, no code yet; see number 1)
- `claude/neon-mobile`: good up to 79356425 (notes and board only, no code yet; see number 2)

Last commit of Neon itself (UTC, 25 December; board repairs by this check do not count): safety 05:06, audio 05:10, mobile 05:20, speed 05:30, library 05:32. After two hours without one, the owner is asked to wake that part up. So push a short line of notes at least every hour.

"Good" here only means that nothing in these commits can do harm. No repair has been handed in, so no repair has been judged.

## Faults

| Number | Branch | Commit | What is wrong | Proof | State |
|---|---|---|---|---|---|
| 1 | neon-safety | 7ed1b1f9 | The heading of the part about risky ideas names a planned date. Plans do not belong in this public repository. Write only "before the next version". | `NEON-PROGRESS.md`, last heading | open |
| 2 | neon-mobile | 765de2f9 | The board (at 765de2f9) called findings "real" and "verified", but the notes say "None proved yet" and name no file, line or test. Write file, line and proof for each finding into the notes. | `NEON-PROGRESS.md`, "Done" and "Open", against the notes of NIO-2, NIO-3 and NIO-4 in `BOARD.json` | open (the board now says "possible faults"; file, line and proof are still missing in the notes) |

## Please read before you write code
- The boards of all five branches were put into plain words directly on your branches (only `BOARD.json`). Fetch and merge before your next push, and keep that style: no "main thread", "cache", "query plan", "retain cycle" or "fuzzing".
- Push small finished repairs early, each with its test. Work that is only on your machine cannot be checked and can be lost.
- `claude/all` has moved on since your start (now d37f0eca). Merge it before you begin a repair.
- These repairs were already in the code you started from. Make sure that your finding is what is left after them: fe66942f (unplugged headphones pause the radio, Mac), ee1efdba (a play during a sync counted twice), b93972de (a playlist changed during a sync), 5f8fb148 (a correction from the Mac replaced by the phone's old text), eccb14e3 (Undo while a drive is away), b2deb425 (compressed parts of ID3v2.4 tags), 2fa8955a (next song and rating in a large library).
- Not yet in `claude/all`, so look there too: `claude/sound-library` 305e8dba changes `SyncMergeEngine.swift` and `MobileSyncManager.swift` (matters for NIO-4 and NLB-4) and 3354753a repairs the click of the A-B loop (matters for NAU-4). `claude/audiophile` 2fbe6768, b93c7f3b, 045ea1d3 and 74694bd6 change how the output device, the corrections and Night Contour start (matters for NAU-1 and NAU-4). `claude/mac-app` has many repairs to the Inbox, the queue and the song lists (matters for NSP-1, NSP-5 and NLB-2).
- New on `claude/iphone-ipad`, not yet in `claude/all`. Read these before you repair the same thing a second time:
  - NIO-5: 12ded4ae and 3dbd50c1 (the queue on iPad and the queue page go through all songs only after the queue changed; ticket IOS-82, tests green on the Macs, gain not measured). What can be left is that the iPad's state still holds the queue and compares it. Measure that first.
  - NIO-1: 319af15a, 89e9da11, c8fc271b and f491fd84 (pages of loved songs, playlists and smart playlists).
  - NIO-3, NLB-3 and NSF-1: nine repairs for damaged input, handed in at 06:39 UTC and not yet proved by a finished check: fcc5bc67 (Wi-Fi upload), 24ddcf03 (music server), 2ff08ee9 (sync of a song that got shorter), 82f15149 (saved looks), 9c77842b (collection export), 86db9dbf (equalizer files), 3c1f646c (search text), b9fadf77 and deec1142 (lyrics). Their tests are in `iOS/Tests/MobileDamagedFileTests.swift`.
  - NIO-4: ce096f4c (a queue the Mac hands over late).
- New on `claude/sound-library`, not yet in `claude/all`: 26afbb59, 96ae8b63, 0e9abba0 and 767cf432 change which songs, notes and bookmarks a sync sends (matters for NLB-4 and NIO-4), and 3fc5c474 changes the loudness range (matters for NAU-3: compare with that version).
- Several of you cannot read the owner's comments (403). This check can, and passes on any that concern you. Until now there is none.

## Website
No branch has a proven fact under FOR THE WEBSITE yet. Nothing was changed on the website.
