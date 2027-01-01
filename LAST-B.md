# Part B: the second team's unread work

Branch `claude/next`, based on `claude/all` 92dbad20. State: 1 January, 15:18 Indian time.

## Safe for 1.1, for part A

Each commit can be taken alone with `git cherry-pick`, except that the third needs the first. The most important first. **The check on the Mac and the iPhone runs since 15:18** for the commit that holds this file; until it is green, nothing here is proven on a Mac.

| Commit | What the user gets | Proof so far |
|---|---|---|
| 72d7379a | iPhone: the app ended when memory got short, the cover cache was emptied or a cover came from the Mac while another cover was being read. **Take this one.** | The real cache code ran on Linux with stand-ins: the old one ends in all four cases, the new one in none, also not in 107,000 random calls. A second reader could not disprove it. |
| 3c62e6c3 | Undo of a filing from the Inbox while the library drive is away no longer drops the songs with plays and ratings. | Linux: 5 checks failed before, none after |
| 9d7d8994 | iPhone: an old cover no longer stays when the new one arrives at the same moment. Rare, not urgent. | Linux, old against new |
| 39ad0727 | Undo of a move no longer takes another file for the song while the drive is away. | Linux: 3 checks failed before, none after |
| 919cc47a | The library opens when the app before is still quitting. | Linux: "database is locked" before, opens after |
| e075a9fb | Bookmarks and loops stay with a song whose accents are written another way. | Linux: 4 checks failed before, none after |
| adc553f2 | One damaged byte in the album notes no longer ends the app. | test ends the old code, passes now (Linux) |
| a83bd3a4 | An iTunes file with an absurd number no longer ends the import. | test ends the old code, passes now (Linux) |
| 993ceb52 | iPhone: an unlinked folder does not come back. Rare, not urgent. | the real file on Linux with imitated bookmarks: 4 of 5 checks failed before, none now |

The repairs of the library, the album notes and the import were not yet read by a second reader who tries to disprove them. That comes after 18:50.

## Read and left out

- `neon-safety`: nearly all guards against too large numbers. The library already limits these numbers when it saves them, so nobody can meet the fault. The "lost plays" there are only such sums; no play was really lost. One change (lines of lyrics with many times) could have lost word times.
- `neon-mobile`: the repairs of the sync are in `claude/all` already, in a better form. Shuffle and "Play Next" in the background are left out: a tap that comes too early would throw the shuffle away or add songs after the queue was emptied.
- `neon-library`: the longer wait during the update, the lock against a second start during the update (60 lines in the most delicate place, and no way for a user to get there), and the refusal of library files of 1 to 99 bytes (could refuse a new library on some drives).
- `MobileArtworkCache.swift` of both branches: they do not fit together, the two small repairs above replace them.

## Still to come, for the next version

- Ready and waiting: seven changes for speed on the iPhone (`claude/next-wip-mobile`, `claude/next-wip-mobile2`).
- `neon-speed` and the new scan of `neon-library` are being read.
- Undo of removed duplicates on a server without a Trash: the fault is real, the repair needs a smaller form.
