# Part C: the open list (1 January)

Branch `claude/all-wip-open`, based on claude/all 92dbad20. Nothing here has been built for Mac or iPhone yet, no test of the app has run.
A check was started by mistake on 71ac1c41 at 15:04 and stopped within a minute; it says nothing. The one real check comes when the points are joined.

| Point | Commit | Proof so far | For 1.1 |
|---|---|---|---|
| Message after a scan: "added or updated", a song that is back counts once | 0738954d | only read, test written | yes, once green |
| iPhone: songs of a music server are in the queue after a restart | db4ec67e | restore functions ran on Linux; fetching a lost file on Play is only read | see below |
| iPhone: share a copy of a library that does not open | 71ac1c41 | copying ran on Linux, the page is only read | yes, once green |
| iPhone: a next song that could not be opened is tried once more | ce08050e | a model on Linux; the cause of the one red test is NOT proven | once green |
| Songs copied in while the app was closed | being worked on | | |
| Window hesitates during a first scan | being worked on | | |
| The Mac forgets queue, shuffle, repeat, volume, output | being worked on | | |
| Twice after pairing; two phones, one field; playlist above 37,000 | being worked on | | |

db4ec67e is a new function with a new path in the player. My advice: next version, unless the owner wants it.
