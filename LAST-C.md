# Part C: the open list (1 January)

Branch `claude/all-wip-open`. The forty-ninth version (claude/all 82f6dddb) is joined since 18:55, by merge; the syntax of the changed files and all texts were checked, **this mixture was not built on a Mac**. **The one check ran on 0ac309df, before that, based on 92dbad20.**
- iPhone (15:54): it builds; 800 tests, 3 of them red. No commit of the list for 1.1 has a red test of its own there.
  - `testSongsOfARemovedServerAreLeftOutOfTheQueue`, `testASongWithoutItsFileIsFetchedWhenItIsPlayed`: the fault was in the two tests: they let go of the server at once, and the player holds it only weakly. The app keeps it (`let openSubsonicStore` in `MobileAppContainer`), and the third test, which keeps it too, is green. Repaired after the check, **not run again**.
  - `testLoudnessBGTaskBatchExpirationCompletesOnceAndGuardsRescheduling`: the fault is in the test. It gave work of the lowest priority 30 seconds, and the limit came first. A model with the real function gives the same single red check when the work starts 31 seconds late. Repaired in 37aadfd2, **not run again**. That the machine was so late is inferred, not measured.
- **Mac: green, build and all tests.** With that the commits of the list for 1.1 are green on the Mac and have no red test on the iPhone. That was on this branch; on another one they need their own check.
(A first check was started by mistake on 71ac1c41 at 15:04 and stopped within a minute. It says nothing.)
Every repair marked "doubted" was read by a second reader who tried to disprove it.

## Small enough for 1.1, once the check is green (in this order of worth)

| Point | Commits | Proof so far |
|---|---|---|
| iPhone: a library that does not open can be shared as a copy | 71ac1c41 | copying ran on Linux, the page is only read; doubted |
| The same copy also holds the old files that were kept at a repair (needs the line above) | 6bb3e76a and 739abcb5 only together | the real code on Linux, before: three files left out, after: all there; doubted, one fault found (an unreadable old file stopped the whole copy) and repaired. Not built for the iPhone, came after the check |
| Two phones change the same tag: the newest edit stays | bc42f017 | both tests failed before and pass on Linux; 5,400 random rounds without a loss; doubted with three phones, 300 histories: 0 wrong, 48 without the repair |
| A playlist above about 35,000 songs syncs, old phones and old Macs as before | 124eea1c | 37,000, 60,000 and 200,000 songs on Linux; doubted with 142 cut pushes, nothing lost |
| Message after a scan: "added or updated", a song that is back counts once (**is in the forty-ninth version**) | 0738954d | the real scan on Linux: 6 before, 5 after; doubted |
| Albums page above 5,000 songs is made once for each part of a scan, not twice | 7d842627 | only read; doubted |
| iPhone: a next song that could not be opened is tried once more | ce08050e | a model with the real functions; doubted. The cause of the one red test is **not** proven |

## For the next version (new functions, or too close to the scan)

| Point | Commits | Proof so far |
|---|---|---|
| The Mac remembers shuffle, repeat, volume, mute, output | db84e123 and 9ece47c3 | logic on Linux; doubted, one fault found and repaired. An output never used before starts at half the slider |
| The Mac remembers queue, song and place, paused | a51ebede and afe0817c (need the line above), then eec5a27e | the first two are green on the Mac; doubted, one rare fault (the queue of a second library whose drive was away at the start) repaired in the last commit, shown on Linux, not built for the Mac |
| Songs copied in while the app was closed; a renamed song stays the same song | c3f5305f, 0e3660fc and 202638ff only together | random changes compared with Rescan on Linux; doubted, three faults found and repaired |
| A removed song that comes back with a Rescan does not take the stars of a deleted one as large and as old | d836f2fb | 40,000 random sequences on Linux: without renames 8,699 wrong before, 0 after; with renames 5,403 before, 4,479 after, and no renamed song lost its row. With a clock wrong by about 23 days 396 did, when the title was changed too. Doubted, holds. Known: after an import from foobar with "prefer incoming" that gives a song a newer date of adding, a song renamed on another Mac in between could lose its row. Not built for the Mac, **run FolderFaultTests first** |
| During a scan new songs leave the window to a click for a second | 65fa98b3 | green on the Mac, but it helps little: longest standstill after four clicks 996, 673, 1216, 905 ms before and 970, 575, 1128, 776 ms after, measured once. Doubted, holds: constant clicking delays new songs by 4 seconds at most. A click while the next songs are being read is missed, as before |
| iPhone: songs of a music server are in the queue after a restart | db4ec67e, 7944c3ac, caa6942f and 6458b28c only together | the main test is green on the iPhone; two tests were wrong themselves, repaired but not run again. Doubted: two faults found and repaired in the last two commits (a library that does not open lost the library songs of the queue; skipped songs were loaded to the end); these two were doubted as well and hold, not built for the iPhone. Known: of a long album only the next 12 or so songs are kept; queues saved by name still leave out server songs; from about 170 server songs the queue shows only after the library |
| iPhone: offers to remove music that is no longer chosen | 959a1a04 and c4265e1f only together | the first one is green on the iPhone; doubted. The second one, after the check and only parsed, offers nothing when a smart playlist, "most played" or "recently added" is chosen |
| Songs twice after pairing become one | 19fe3e3d and 7f37bee6 only together | the real library and server code on Linux: plays 7 and 3 give 10 on both sides, 12 doubtful cases stay two rows; doubted with 250 random histories, one fault found and repaired (a removal could take the listener's own file). The iPhone part is only parsed |
| Putting files in order changes the capitals of a folder | c3647e43 and d8505888 only together | c3647e43 is green on the Mac; doubted, one fault on case-sensitive drives repaired after the check (tested on Linux) |

## First thing to do next

One check on real Macs for this branch. Nothing after 0ac309df was built, neither the later repairs of this list nor the repaired tests nor the forty-ninth version joined in. A reader looked for compile errors in the state of 18:58 and found none.

## Still open

- **The window hesitates during a first scan.** The two commits above are only a part. What remains is macOS drawing each part, and a click that reads an album waits for the scan's saving (up to 0.19 s here).
- **The cause of the iPhone test that was once red** (next song after a jump) is not found. Jumping itself is ruled out as far as a model with the real functions can show (5,000 rounds). Two causes are left: opening the song failed once, which ce08050e repairs, or opening it took more than 30 seconds, which it does not. If it comes back, let the test print the error and the time of opening.
- iPhone: a damaged library can be saved, but not repaired on the phone, because the phone makes no regular backups.
- iPhone: the page of a library that does not open says the file was not changed. On Linux, with a damaged beginning, the failed opening wrote the latest changes from the file beside it into the library. Seen once with plain SQLite, not with the app.
- A removed song comes back at a Rescan the user asks for. That looks intended: the alert says its file stays on disk. With files of equal size and date it can still take the row of a deleted song when a date is in doubt, for example when a library was copied and added on the same day.
