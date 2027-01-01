# Part C: the open list (1 January)

Branch `claude/all-wip-open`, based on claude/all 92dbad20. Nothing here has been built for Mac or iPhone yet, no test of the app has run.
A check was started by mistake on 71ac1c41 at 15:04 and stopped within a minute; it says nothing. The one real check comes when the points are joined.

| Point | Commit | Proof so far | For 1.1 |
|---|---|---|---|
| Message after a scan: "added or updated", a song that is back counts once | 0738954d | only read, test written | yes, once green |
| iPhone: songs of a music server are in the queue after a restart | db4ec67e | restore functions ran on Linux; fetching a lost file on Play is only read | see below |
| iPhone: share a copy of a library that does not open | 71ac1c41 | copying ran on Linux, the page is only read | yes, once green |
| iPhone: a next song that could not be opened is tried once more | ce08050e | a model on Linux; the cause of the one red test is NOT proven | once green |
| Songs copied in while the app was closed (renamed songs stay the same song) | c3f5305f | the real scan, look and library code ran on Linux: new, renamed, moved, deleted, drive away, not watched, nothing changed | no, next version |
| Window hesitates during a first scan: with more than 5,000 songs the Albums page is no longer made twice for each batch | newest `perf:`/`fix:` about Albums | only read, test written. A small part only, **the point stays open** | yes, once green |
| The Mac remembers shuffle, repeat, volume, mute and output | db84e123 | the rules ran on Linux (6 tests), the app part is only read | next version: an output never used before starts at half the slider, people will notice |
| The Mac remembers the queue, the song and its place, paused (needs a51ebede and db84e123) | afe0817c | 16 tests of the logic and the real app file with stand-ins ran on Linux, nothing built for the Mac | no, next version: a new function |
| A playlist above 35,000 songs syncs, old phone and old Mac go on as before | 124eea1c | the real server and message code ran on Linux with 37,000, 60,000 and 200,000 songs | once green; the sync itself changed little, but next version is the careful choice |
| Putting files in order changes the capitals of a folder | c3647e43 | see its report | next version |
| iPhone: after less music was chosen, the phone offers to remove the rest | 959a1a04 | the rule ran on Linux, the whole way is only read | no, next version |
| Window hesitates: songs of a scan leave the window to a click for a second | 65fa98b3 | the timing logic ran on Linux; how it feels must be measured on a Mac | next version, unless the Mac's numbers are clearly better |
| Songs twice after pairing; two phones, one field | being worked on | | |

db4ec67e is a new function with a new path in the player. My advice: next version, unless the owner wants it.
