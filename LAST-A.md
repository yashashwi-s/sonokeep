# Part A: the version for Apple (1 January)

The finished version is still the forty-ninth, 5b638639 on `claude/all`, green on the Mac and the iPhone. It can go to Apple as it is.

Here are small repairs on top of it. They were collected on `claude/all-wip-last-ready`, and the same state goes to `claude/all-wip-last` for one full check.

**For the run at 20:45:** read the check of the newest commit on `claude/all-wip-last` that has no [skip ci]. Green on the Mac AND the iPhone: merge it into `claude/all` (keep the BOARD.json there), write the new number into CLOUD-REPORT.md and ticket LAST-1, and take the repairs below out of "Ready, but not in". If only the speed test `ZZZClickSpeedTests` is red, a busy test machine is likely but not proven: `claude/all` stays as it is. Anything else red: it stays too.

| Repair | Proof so far |
|---|---|
| Undo of a move or a filing while a drive is away, and of two albums filed together (six commits) | most were green on other branches, tests included; second reader found no lost song |
| Undo that cannot go back no longer calls a song missing that is there | new test, never run |
| Library that the app before still has open; bookmarks with accents; damaged notes file; iTunes file with an absurd number | green on other branches; second reader found no fault |
| The same absurd number, read from the Music app directly | only read, one line |
| Shortcut from version 1.0 on German and French keyboards | read by a second reader, the mapping tried with 200,000 random keyboards in Python; never built |
| Album gain of the Mac's own loudness scan, up to 3 dB too much before (f09ba469) | measured on Linux, built on the Mac inside another branch whose run was red for another test |
| iPhone: Previous on a widget while the radio plays | see its commit |
| iPhone: a long album note was cut off without a word; now Save waits until it fits | only read |

## Left out on purpose
- e409e05c (end of the last song with a linear-phase room correction file): while nothing plays, the page would show the delay of the old file after a new one is chosen. It needs `(nextKernel ?? kernel)?.framesToPeak` first. Next version.
- iPhone, next version: a heart or star that cannot be saved gives only a vibration on album and artist pages, no words. After the last music of an artist is removed, the page stays as "Artist Not Found".
- A shortcut chosen on one keyboard layout and updated while another one is in use can land on another key. Version 1.0 did not store the layout.
