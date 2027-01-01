# Part C: the open list (1 January)

Branch `claude/all-wip-open`, based on claude/all 92dbad20. **One check for everything together runs since 15:31 on the commit that brought this file. Until it is green, nothing here has been built for Mac or iPhone.**
(A first check was started by mistake on 71ac1c41 at 15:04 and stopped within a minute. It says nothing.)
Every repair marked "doubted" was read by a second reader who tried to disprove it.

## Small enough for 1.1, once the check is green (in this order of worth)

| Point | Commits | Proof so far |
|---|---|---|
| iPhone: a library that does not open can be shared as a copy | 71ac1c41 | copying ran on Linux, the page is only read; doubted |
| Two phones change the same tag: the newest edit stays | bc42f017 | both tests failed before and pass on Linux; 5,400 random rounds without a loss; doubted with three phones, 300 histories: 0 wrong, 48 without the repair |
| A playlist above about 35,000 songs syncs, old phones and old Macs as before | 124eea1c | 37,000, 60,000 and 200,000 songs on Linux; doubted with 142 cut pushes, nothing lost |
| Message after a scan: "added or updated", a song that is back counts once | 0738954d | the real scan on Linux: 6 before, 5 after; doubted |
| Albums page above 5,000 songs is made once for each part of a scan, not twice | 7d842627 | only read; doubted |
| iPhone: a next song that could not be opened is tried once more | ce08050e | a model with the real functions; doubted. The cause of the one red test is **not** proven |

## For the next version (new functions, or too close to the scan)

| Point | Commits | Proof so far |
|---|---|---|
| The Mac remembers shuffle, repeat, volume, mute, output | db84e123 and 9ece47c3 | logic on Linux; doubted, one fault found and repaired. An output never used before starts at half the slider |
| The Mac remembers queue, song and place, paused | a51ebede and afe0817c (need the line above) | 16 tests and the real file with stand-ins on Linux |
| Songs copied in while the app was closed; a renamed song stays the same song | c3f5305f, 0e3660fc and 202638ff only together | random changes compared with Rescan on Linux; doubted, three faults found and repaired |
| During a scan new songs leave the window to a click for a second | 65fa98b3 | timing logic on Linux; the check prints the times of a real window |
| iPhone: songs of a music server are in the queue after a restart | db4ec67e | restore on Linux, fetching a lost file only read; doubted |
| iPhone: offers to remove music that is no longer chosen | 959a1a04 | the rule on Linux, the rest only read |
| Putting files in order changes the capitals of a folder | c3647e43 | test on a stand-in drive that ignores capitals |

## Still open

- **The window hesitates during a first scan.** The two commits above are only a part. What remains is macOS drawing each part, and a click that reads an album waits for the scan's saving (up to 0.19 s here).
- **Songs twice after pairing.** Cause found by reading: the phone had exactly the same file, the sync uses it, but saves a second row for it. Joining the rows is possible without deleting a file, but must first be proven for plays and the queue. Next version.
- The cause of the iPhone test that was once red.
- iPhone: a damaged library can be saved, but not repaired on the phone, because the phone makes no regular backups.
- With files of equal size and date a removed song can come back at a Rescan, as today.
