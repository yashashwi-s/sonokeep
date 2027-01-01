# Part B: the second team's unread work

Branch `claude/next`, based on `claude/all` 92dbad20. State: 1 January, 19:10 Indian time, finished. **Everything on this branch is green on the Mac and the iPhone** (acb9c207; after it only this file changed).

**For part A and the owner** (18:57): `claude/all`, the forty-ninth version, has the most important repair, the crash of the iPhone's covers (72d7379a). The other repairs of the table are not in it. They were in `claude/all-wip-last` d2a29fc1, whose check is red: clicks were too slow on the Mac in `ZZZClickSpeedTests`, and one iPhone test failed (`testShareInboxIngestionAndAppleMusicFiltering`). The same repairs were green twice on this branch, so they alone are not the cause; why it is red was not looked into here.

Newer than that: at 19:08 part A had a new candidate, 7f534a67 (`claude/all-wip-last` 6b853512 has the same files), whose check was still running when this part ended. What it holds is in `CLOUD-REPORT.md` on `claude/all`.

If the others shall still come into 1.1: all of them fit on the forty-ninth version one by one. 3c62e6c3 only together with bcb970f4, and 39ad0727 only together with e9844c44. Otherwise they come with the next version; all are rare.

## Safe for 1.1, for part A

Each line can be taken alone with `git cherry-pick`, all of them also fit on `claude/all` e77ae5f8, where 72d7379a is in already. **Where a line has two commits, take both.** The most important first. Check of 5aa5e436 (everything except the two corrections bcb970f4 and e9844c44): **green on the Mac and the iPhone.** The second check, acb9c207, has the two corrections and everything below: **green on both as well.**

| Commit | What the user gets | Proof so far |
|---|---|---|
| 72d7379a | iPhone: the app ended when memory got short, the cover cache was emptied or a cover came from the Mac while another cover was being read. **Take this one.** | The real cache code ran on Linux with stand-ins: the old one ends in all four cases, the new one in none, also not in 107,000 random calls. A second reader could not disprove it. |
| 3c62e6c3 + bcb970f4 | Undo of a filing from the Inbox while the library drive is away no longer drops the songs with plays and ratings. | Linux: 5 checks failed before, none after |
| 9d7d8994 | iPhone: an old cover no longer stays when the new one arrives at the same moment. Rare, not urgent. | Linux, old against new |
| 39ad0727 + e9844c44 | Undo of a move no longer takes another file for the song while the drive is away. | Linux: 3 checks failed before, none after |
| 919cc47a | The library opens when the app before is still quitting. | Linux: "database is locked" before, opens after |
| e075a9fb | Bookmarks and loops stay with a song whose accents are written another way. | Linux: 4 checks failed before, none after |
| adc553f2 | One damaged byte in the album notes no longer ends the app. | test ends the old code, passes now (Linux) |
| a83bd3a4 | An iTunes file with an absurd number no longer ends the import. | test ends the old code, passes now (Linux) |
| 993ceb52 | iPhone: an unlinked folder does not come back. Rare, not urgent. | the real file on Linux with imitated bookmarks: 4 of 5 checks failed before, none now |

A second reader tried to disprove them with tests of their own, except 9d7d8994, which only its maker tested. Two had a fault of their own, which bcb970f4 and e9844c44 repair; the others held. One change stays and is meant: if somebody puts all songs back by hand and then deletes the library folder, Undo of that filing says that the folder is missing, because that looks the same as a drive that is away.

## Read and left out

- `neon-safety`: nearly all guards against too large numbers. The library already limits these numbers when it saves them, so nobody can meet the fault. The "lost plays" there are only such sums; no play was really lost. One change (lines of lyrics with many times) could have lost word times.
- `neon-mobile`: the repairs of the sync are in `claude/all` already, in a better form. Shuffle and "Play Next" in the background are left out: a tap that comes too early would throw the shuffle away or add songs after the queue was emptied.
- `neon-library`: the longer wait during the update, the lock against a second start during the update (60 lines in the most delicate place, and no way for a user to get there), and the refusal of library files of 1 to 99 bytes (could refuse a new library on some drives).
- `MobileArtworkCache.swift` of both branches: they do not fit together, the two small repairs above replace them.

## Still to come, for the next version

On this branch, **not for 1.1**, tried on Linux as far as it has no Apple parts first, then green on the Mac and the iPhone with the rest of this branch. The times are from Linux:

| Commit | What the user gets | Measured with 50,000 songs on Linux |
|---|---|---|
| aafb595b | iPhone: removing a large linked folder no longer stands still | 11.2 s, now 0.9 s |
| 561c4254 | iPhone: looking for new songs in the Music app | 300 songs 58 s, now 50,000 in 0.2 s |
| 8efdfe30 | CarPlay: genres with thousands of songs | 8,000 songs 12.8 s, now 0.01 s |
| 4cd54a2b | Siri and CarPlay find one album | 2.0 s, now 0.03 s; the same album in 12 random libraries |
| 8e7ec1f2 | iPhone: album page, other editions | 0.94 s, now 0.07 s; the same song in 1,500 random libraries |
| 4811861f | iPhone: checking songs for damage | 62 ms, now under 1 ms; iOS line only read |
| b49e2421 | iPhone: names of musicians sorted in the background | 22 ms for 12,000 names; only read |
| 4cd33ac8 | Mac: Undo of duplicates on a server without a Trash keeps plays, stars and heart | no speed: 10 plays after Undo before, now 15 as it should be; Linux with the real pieces |
| a7109a2f | Mac: playlist files with "Ä" or "É" in the paths of a large library | 10,000 paths 0.60 s, now 0.19 s; all found instead of three quarters |
| 88911392 | songs of one album in a large library | 144 ms, now 20 ms |
| 86b3d511 | covers in the column browser | 139 ms, now about 100 ms |
| b4e8506f | the folder page of a large library | 555 ms, now 239 ms |
| eaba85b9 | album or album artist sorted from Z to A, far down the list | 113 ms, now 2.4 ms |
| 82fcbbe9 | the first scan saves songs faster: names with plain letters are compared without the system | 24,000 songs 7.5 s, now 5.2 s; the same order in 502,000 pairs in each of 23 languages on Linux. A second reader found one language (Greenlandic) where it was wrong, repaired in b87ec09e. The Mac check asked the system itself in 32 languages: green |
| 176654f3 | the first scan asks a short question for each new file | 0.17 ms a file, now 0.03 ms |
| f3de6bbe | a damaged byte in one of the app's own files no longer ends the app at every start | no speed; the notes about edited tags on Linux, the rest only read |
| 2e9b4f23 | Undo of "Organize by Pattern" in a scan gives each song its own file again | no speed; before, two songs pointed at one file, with plays and playlists of the wrong one. Linux. Small and safe for 1.1 too, but rare |

Ready, proven on Linux only, waits for a check on a Mac: an Undo of such an order that is run a second time after an error no longer moves files that are back already (2c676eb0 on `claude/next-wip-undo-twice`). 97e180c5 there closes a gap of 2e9b4f23 that nothing in the app can reach today (tags and a chain of moves in one step). Both went through 11 cases of a second reader, each file checked by its sound.

Also ready and waiting for a Mac, on `claude/next-wip-random-tests`: the second team's random tests of the library and of file operations, repaired (fixed seeds, short failure texts), and the one real fault they found: songs in a renamed folder stay at the old place when its name has a rare sign such as the Ohm sign and an accent (fcb2f613, one line). 150 random libraries gave 6 failures without it and none with it, on Linux. The tests need fcb2f613 before them.

A second reader with a compiler tried to disprove f3de6bbe, 2e9b4f23 and 9d7d8994: they hold for everything a user can do today. Covers: 3,000 new covers in the middle of loading and 99,000 random calls, no old cover, none missing, nothing stuck. Still open from there: if a moved song was deleted on a connected drive and another file has its old name, Undo points the song at that file, as before.

This branch joined with `claude/all` e77ae5f8: no conflicts, 66 of 67 tests of the Core pass on Linux; the last one fails there without these changes too (a file function that Linux has not).

Older faults seen on the way, not repaired: a damaged list of linked folders or libraries counts as empty and is written over; a server song of a long playlist with Repeat All can be gone from the cache in the second round.

Read and decided:
- `neon-library`, the new way of reading folders: left out. A second drive that goes away in the middle could look like an empty folder, and its songs as missing. The second team's faster comparison is refused: in Croatian, Bosnian and Serbian it sorts "lj" differently, and the library would then be called damaged. Our own form (above) asks the system which letters count as one.
- `neon-speed`: most of it gains nothing in a library with 50,000 songs that are not alike; its long sorter and search are left out.

## The second run, 1 January, from 18:52

This run had no Swift compiler, so nothing here was built. It is reading, the merge itself and the results of older checks.

**For part A: the repairs of the table "Safe for 1.1" fit on the forty-ninth version.** Taken with `git cherry-pick` one after the other on `claude/all` 48c8c6fd, all without a conflict, in this order: 3c62e6c3, bcb970f4, 39ad0727, e9844c44, 919cc47a, e075a9fb, adc553f2, a83bd3a4, 9d7d8994, 993ceb52, f3de6bbe, 2e9b4f23. In this combination they were **not built and not tested**, a check has to say it. Of the table only 72d7379a is in the forty-ninth version so far. `claude/all-wip-last` d2a29fc1 has six more of them, still without bcb970f4 and e9844c44.

- **This whole branch and `claude/all`** join without a conflict too. Both changed the Inbox service, `AppState.swift` and the cover cache. In the joined Inbox service both changes stand side by side, and the cover cache is the one of this branch. Only read.
- **Read once more by a stranger to the code, no fault found:** f3de6bbe, 2e9b4f23, 9d7d8994, and of the speed changes 176654f3, eaba85b9, a7109a2f and 88911392. Looked for: songs without an album at the end of a list from Z to A (the column is never empty), paths with letters that grow or shrink when made small, a standstill in the cover cache, several songs of one file in Undo.
- **Also read, no fault found:** the changes for which the table says "only read" (4811861f, b49e2421), further 82fcbbe9 with b87ec09e, 86b3d511, b4e8506f, aafb595b, 561c4254, 8efdfe30, 4cd54a2b, 8e7ec1f2 and 993ceb52. b49e2421 and 4811861f are still only read for what the user sees; they were built and the tests around them were green.
- **The try branch f175f494 was red on the Mac, green on the iPhone.** One test failed: `testColouredWaveformAndLettersShow`, "Letters beside the albums stays after Undo". acb9c207, which holds everything of f175f494 and a little more, passed the same test. Two Mac checks of 25 December failed at the same step in another way (nothing seen at all). That speaks for a page that was not ready yet when the test took its picture, not for a fault of this part. It is not proven, and the test was not changed.
- **Why the iPhone check of `claude/all-wip-last` d2a29fc1 was red:** not because of these repairs. `testShareInboxIngestionAndAppleMusicFiltering`, line 954, expected a curved apostrophe in "There isn't enough storage space". 5b638639 put the straight one back, and `claude/all` has that. The clicks that were too slow in the Mac check of d2a29fc1 are not explained. This branch, with the same repairs, passed that test twice.
