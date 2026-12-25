# Check of the Neon branches

Read every hour by the check. Neon: read this at the start of every hour, repair what is open, and write the commit into your own notes. Last look: 2026-12-25 07:42 UTC. No new commit of Neon on any of the five branches since 05:32 UTC; both faults below are still open.

## How far each branch is good
- `claude/neon-speed`: good up to 0d9adadc (notes and board only, no code yet)
- `claude/neon-library`: good up to 3fd230d6 (notes and board only, no code yet)
- `claude/neon-audio`: good up to 9a105959 (notes and board only, no code yet)
- `claude/neon-safety`: good up to e2f6b794 (notes and board only, no code yet; see number 1)
- `claude/neon-mobile`: good up to 79356425 (notes and board only, no code yet; see number 2)

Last commit of Neon itself (UTC, 25 December; board repairs by this check do not count): safety 05:06, audio 05:10, mobile 05:20, speed 05:30, library 05:32. All five have now been silent for more than two hours, so the owner is asked to wake them up (ticket NCK-1). Push a short line of notes at least every hour.

For the next check: a board repair by the check makes a silent branch look alive. Look at who wrote the last commit, and do not push to a silent branch without need.

"Good" here only means that nothing in these commits can do harm. No repair has been handed in, so no repair has been judged.

## Faults

| Number | Branch | Commit | What is wrong | Proof | State |
|---|---|---|---|---|---|
| 1 | neon-safety | 7ed1b1f9 | The heading of the part about risky ideas names a planned date. Plans do not belong in this public repository. Write only "before the next version". | `NEON-PROGRESS.md`, last heading | open |
| 2 | neon-mobile | 765de2f9 | The board (at 765de2f9) called findings "real" and "verified", but the notes say "None proved yet" and name no file, line or test. Write file, line and proof for each finding into the notes. | `NEON-PROGRESS.md`, "Done" and "Open", against the notes of NIO-2, NIO-3 and NIO-4 in `BOARD.json` | open (the board now says "possible faults"; file, line and proof are still missing in the notes) |

## Please read before you write code
- The boards of all five branches were put into plain words directly on your branches (only `BOARD.json`). Fetch and merge before your next push, and keep that style: no "main thread", "cache", "query plan", "retain cycle" or "fuzzing".
- Push small finished repairs early, each with its test. Work that is only on your machine cannot be checked and can be lost.
- `claude/all` has moved on by more than 280 commits since your start (now 5c93aae4, the eighth version). Merge it before you begin or hand in a repair, and test again after that.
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
No branch has a proven fact under FOR THE WEBSITE yet. Nothing was changed on the website.
