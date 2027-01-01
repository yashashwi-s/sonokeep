# Part A: the version for Apple (1 January)

The finished version is still the forty-ninth, 5b638639 on `claude/all`, green on the Mac and the iPhone. It can go to Apple as it is.

Small repairs on top of it were collected on `claude/all-wip-last-ready`. **The one check of this evening runs on 7f534a67** (started at 18:57). It has the repairs in the table. `claude/all-wip-last` has the same files as 7f534a67, so its newest commit needs no check of its own.

**For the run at 20:45:** read `refs/cloud-results/7f534a67df7b26e19b4f1e3ced736bb148f9a992/mac` and `/iphone`. Green on the Mac AND the iPhone: merge 7f534a67 (not the newer state of `claude/all-wip-last-ready`) into `claude/all`, keep the BOARD.json there, write the new number into CLOUD-REPORT.md and ticket LAST-1, and take these repairs out of "Ready, but not in". If anything is red, also if it is only the speed test `ZZZClickSpeedTests`, `claude/all` stays as it is.

| Repair | Proof so far |
|---|---|
| Undo of a move or a filing while a drive is away, and of two albums filed together (six commits) | most were green on other branches, tests included; second reader found no lost song |
| Undo that cannot go back no longer calls a song missing that is there | new test, never run |
| Library that the app before still has open; bookmarks with accents; damaged notes file; iTunes file with an absurd number | green on other branches; second reader found no fault |
| The same absurd number, read from the Music app directly | only read, one line |
| Shortcut from version 1.0 on German and French keyboards | read by a second reader, the mapping tried with 200,000 random keyboards in Python; never built |
| Album gain of the Mac's own loudness scan, up to 3 dB too much before (f09ba469) | measured on Linux, built on the Mac inside another branch whose run was red for another test |
| iPhone: Previous on a widget while the radio plays | see its commit |

**Came after the check of 7f534a67 had started, so not in it.** They wait for the next version: a search finds "Don’t" when "Don't" is typed, and a copied "Artist - Title" (43bab8f8); curly quotation marks keep words together in a search (86c7a313). Both ran on Linux with tests that failed before, never on a Mac. iPhone sync: a file the Mac cannot send, shared by 20 or more songs of a CUE album, no longer ends every sync before the music after it (ef6b3ad0; the real scheduler ran on Linux, its iPhone test never ran). iPhone: a long album note was cut off without a word, now Save waits until it fits (3db6dba3, only read).

## Left out on purpose
- e409e05c (end of the last song with a linear-phase room correction file): while nothing plays, the page would show the delay of the old file after a new one is chosen. It needs `(nextKernel ?? kernel)?.framesToPeak` first. Next version.
- iPhone, next version: a heart or star that cannot be saved gives only a vibration on album and artist pages, no words. After the last music of an artist is removed, the page stays as "Artist Not Found".
- A shortcut chosen on one keyboard layout and updated while another one is in use can land on another key. Version 1.0 did not store the layout.
- Mac search, next version: the help says `artist:` also finds album artists, it does not (`albumartist:` does). "oresund" does not find "Øresund". A lone `OR` or `()` shows the whole library.
- Mac, next version: a second built-in equalizer preset that is changed overwrites the earlier "Custom" one without a word. Dragging a tab in Customize onto the one below does nothing, the arrows work. Both only read.
- iPad, next version: ⌘← while the radio plays sends the paused song back to its beginning, as the widget did.
- iPhone sync, next version: 20 different files in a row that the Mac cannot send still end every sync there. Music that the sync found in a linked folder cannot be played after the folder is unlinked (only read).
- On `claude/all-wip-last-search`, never built: the command palette finds "Björk" when "bjork" is typed, a shortcut opens an album with a quotation mark in its name, and the sliders of the equalizer can be undone (today a slider changes the chosen preset at once and for good). Its changes to the search parser are done better in 43bab8f8.
