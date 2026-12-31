# Report of the cloud runs for SonoKeep 1.1

Branch `claude/all`. **Green on Mac and iPhone: f9f67e2e, the forty-eighth version (1 January).** After it only this report and the board changed.
Every line under "Proven" was built and run. What was only read says so.

## What changed for the user

**New since the version in the store**
- An app for iPhone and iPad: plays on its own (files, music server, radio, Wi-Fi upload) or syncs with the Mac.
- On the Mac: a theater, radio, more than one library, saved queues, bookmarks and seven languages.

**Repaired in the last days, the most important first**
- *Scanning no longer ends the app.* One song with an impossible number in its tags was enough.
- *A library always opens* as long as its rows can be read. Damaged search, totals or sort lists are made anew. The old file is kept.
- *German names:* macOS sorts "Groß a", "Große" and "Grosser" in a circle. In a sorted list as the store version makes it, that looked like a damaged file. The order has no contradictions any more.
- *Switching over* from Apple Music, MusicBee, Swinsian or foobar: songs no longer come in twice, and stars and playlists reach the songs that play, also from a PC, an old Mac or a replaced drive.
- *External drives and servers:* stars, plays and playlists stay with the songs when a drive is renamed, replaced or away.
- *Mac and iPhone together:* a gap in the Wi-Fi no longer ends the first sync, and Cancel, Sync Now and a full phone do what one expects.
- *Undo* also works after a music folder was removed. CUE sheets and lyrics files go along when songs are moved.
- *Covers and Auto-Tag:* a busy MusicBrainz is no longer called "no covers", and a well known song gets its original album first, not the year of a new pressing.
- *During the first scan* the song list stays at its beginning.
- *Paused,* the player wakes the Mac 4 to 5 times a second instead of 66 (measured in the lab, not on a Mac).

## What was proven, and how

| What | How | Result |
|---|---|---|
| All tests, Mac and iPhone | GitHub's Mac and iPhone simulator | green, see above |
| Update from the store version | see below | nothing lost |
| Update cut off or disk full | 450 rounds (393 killed), 110 full disks | 0 lost |
| Odd and damaged libraries | 361 opened, then about 2,000 starts with failing reads, writes and kills | all opened, no row lost |
| Phone sync | 6,368 random rounds against the real server code | the same rare losses as before, see "Open" |
| Drives | 800 rounds with 3,849 pulls, and about 2,300 random months | no star, play or list entry lost |
| Edits, moves, Undo | about 900 random sequences | no file lost |
| Tags | 5,000 files, checked by an independent reader | all right |
| Sound with everything off | 40 albums | bit-identical |
| Damaged files | 3.7 million altered files, 527,000 altered inputs for the decoders | no crash |
| Speed, 200,000 songs | 132 measurements | 38 s in all, store version 71 s |
| First scan, 12,000 songs, real Mac | next to the store version | 163 s instead of 526 s |

Most random tests run the real code on Linux with stand-ins for Apple's parts. The full tests ran on real Macs.

**How the update was tried.** On a real Mac, version 1.0.1 as Apple has it (c3ca917e) filled a library of 15,584 songs with stars, hearts, playlists, edits, covers, layouts and an equalizer. The new version then opened it. All rows were compared and nothing was missing or double. None of 15,100 music files had changed. The first start shows a small window for about 6 seconds, later starts take about 2.

## Open

- During a first scan the window hesitates for a quarter to three quarters of a second when you click, longer on a slow Mac.
- Songs copied into a folder while SonoKeep is closed are found with Rescan, as in 1.0.1. A first solution called renamed songs missing and was taken out.
- The message after a scan says "updated" for new songs in English, and counts the songs of a drive that came back twice. Only the message is wrong, not the library.
- The Mac app forgets the queue, shuffle, repeat, its volume and the chosen output when it is quit, as in 1.0.1.
- iPhone: songs from a music server are gone from the queue after a restart. Songs that were on the phone before pairing can show twice. Choosing less music does not offer to remove what is there.
- If two phones change the same field of a song between two syncs, one change is lost. A playlist above about 37,000 songs does not sync.
- iPhone: One iPhone test was red once in three runs of the same code: the next song was not ready within 30 seconds after a jump. It did not come back in 150 tries, also with the machine fully busy (0.4 seconds at worst). The cause is not proven; at worst there would be a gap before the next song.
- Putting files in order does not change only the capitals of a folder.
- iPhone: a library that cannot be opened offers no backup. The Mac does.
- A second team handed in more on the morning of 31 December, from all five of its parts: speed, iPhone, library, sound, safety. All five are green on Mac and iPhone but unread, so they wait for the next version. `NEON-CHECK.md` on `claude/neon-check` says what is in each and which to read first.

**A decision for the owner:** on the Mac, ReplayGain "Auto" always uses the level of the album, on the iPhone a song on its own uses its own level. The matching change for the Mac is ready (61272b98) but would change the loudness for everybody, so it is not in.

## Risky

- About 150 repairs came in between the evening of 30 December and the morning of the 31st. Nearly all were read by a second reader who tried to disprove them, but nobody has lived with them.
- The parts touched most: the scan, the import, drives that come and go, the queue on the Mac, the sync.
- Four repairs came in on 1 January, after the release builds below: covers, Auto-Tag, the song list, and the album page, which did not build with Xcode 27.3 on the owner's Mac. The test machines have an older Xcode, so only a build on that Mac proves the last one.
- The release build of the Mac app for the store was made on 31 December for both kinds of Mac, with the store's sandbox. It opened its window and ran for 20 seconds without a crash, nothing more was tried with it.
- The release build of the iPhone app for real devices, with widgets and the share sheet, was built on 31 December. It was not started anywhere.
- Never made in the cloud: the signed App Store packages, the finished direct download (its release build was too slow for the test machine), anything on a real iPhone.
- Never tried: a real car, real AirPlay, real Bluetooth headphones, a real server going away.

## Please look at in person

1. The first start with a copy of your own library from 1.0.1.
2. An import from Apple Music, once before and once after the music folder is added.
3. An external drive: pull it, rename it, connect it again.
4. Headphones pulled out of the Mac while a song plays.
5. App Store build: drop one single song on the window, quit, start, play it.
6. The theater: jog disc while playing and paused, radio, messages over it, output menu.
7. Two windows while the library is switched. Year in Review on 1 January.

Nothing here needs an iPhone. Pairing, the first sync and pulled-out headphones on the phone were tried only with the simulator and stand-ins. Somebody with an iPhone could try them before the launch.

## Other keys and habits than in 1.0.1

- ⌥⌘R plays a random album, radio from the selection is ⌥⇧⌘R. ⌃⌘4 opens Now Playing.
- Pulling out the headphones pauses. The Mac stays awake while music plays.
- The app speaks the language of the Mac. The built-in equalizer curves have other levels.
- On drives and players, albums with several discs get new file names and are copied once more.
- Version 1.0.1 opens a library of 1.1 without a warning. Nothing was harmed when this was tried on Linux, but the settings of 1.1 are then reset.
