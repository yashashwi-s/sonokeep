# Report of the cloud runs for SonoKeep 1.1

Branch `claude/all`. **Green on Mac and iPhone: 5b638639, the forty-ninth version (1 January).** After it only this report and the board changed.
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
- *Every text of both apps* was read in all seven languages, and corrected where it was wrong, stiff or said something the app does not do.
- *New in the forty-ninth version, iPhone:* the app no longer ends when memory gets short, the cover cache is emptied or a cover comes from the Mac while another one is being read. Add Music has one file picker, and Play Next in the queue moves the right song.
- *iPad:* keys leave the page behind an open window alone, lyrics being timed are not lost, Command-F works again after Return, an upload survives a wider window, and deleting a playlist cannot close the window.
- *Mac:* a dropped ZIP gets an answer, covers are found for albums with "CD 2" in the name, a bookmark no longer goes to the song that was paused for the radio, and an album filed with version 1.0 can be taken back. The queue and Library Health open on the page the menu asked for only once. The message after a scan is right, and the spectrogram no longer shows levels 4.3 dB too high.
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
- The Mac app forgets the queue, shuffle, repeat, its volume and the chosen output when it is quit, as in 1.0.1.
- iPhone: songs from a music server are gone from the queue after a restart. Songs that were on the phone before pairing can show twice. Choosing less music does not offer to remove what is there.
- If two phones change the same field of a song between two syncs, one change is lost. A playlist above about 37,000 songs does not sync.
- iPhone: One iPhone test was red once in three runs of the same code: the next song was not ready within 30 seconds after a jump. It did not come back in 150 tries, also with the machine fully busy (0.4 seconds at worst). The cause is not proven; at worst there would be a gap before the next song.
- Putting files in order does not change only the capitals of a folder.
- iPhone: a library that cannot be opened offers no backup. The Mac does.
- A second team handed in more on the morning of 31 December, from all five of its parts: speed, iPhone, library, sound, safety. They were read in part on 1 January. Only the repair of the cover crash is in so far. `NEON-CHECK.md` on `claude/neon-check` says what is in each and which to read first.
- *Ready, but not in:* small repairs that came too late for a full test today. None of them is needed to send the forty-ninth version.
  - `claude/all-wip-last-ready`: nine, for undo while a drive is away, a library that is still locked, bookmarks of songs with accents, a damaged notes file, a damaged iTunes file and old shortcuts on German and French keyboards. Five more came on top, among them the album gain from the next line. A full check of them, 7f534a67, started at 18:57 on 1 January; its result was not known when this was written. `LAST-A.md` there says what is in it and what came later.
  - `claude/all-wip-sound-last`: the Mac gives an album with quiet songs 1.4 to 3 dB too much album gain (f09ba469). `LAST-G.md` there names the order and what is not proven.
  - `claude/all-wip-open`: two phones that change the same tag, playlists above 37,000 songs, a copy of a library that does not open on the iPhone. See `LAST-C.md`.
  - d2a29fc1 on `claude/all-wip-last` was red: one iPhone test expected other words, and on the Mac the window stood still for 0.9 to 2.5 seconds after some clicks in the speed test with a large library. Two versions checked shortly before it (95077346 and 5b638639) passed that test, so a busy test machine is likely, but not proven.

**A decision for the owner:** on the Mac, ReplayGain "Auto" always uses the level of the album, on the iPhone a song on its own uses its own level. The matching change for the Mac is ready (61272b98) but would change the loudness for everybody, so it is not in.

## Risky

- About 150 repairs came in between the evening of 30 December and the morning of the 31st. Nearly all were read by a second reader who tried to disprove them, but nobody has lived with them.
- The parts touched most: the scan, the import, drives that come and go, the queue on the Mac, the sync.
- The forty-ninth version has about 18 more repairs and some thousand changed texts. It was built and tested, but nobody has seen the new texts on a screen. Look at the length in Sound & EQ, Workbench ▸ Duplicates, Travel Vault and the Studio on the iPhone.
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
8. iPhone simulator: Add Music, press each of the three buttons for files and folders. One file picker too many was taken out, but nobody has pressed them.
9. iPad simulator: open a playlist from the sidebar and delete it. The window has to stay open.
10. Mac: change a ListenBrainz token that 1.0.1 saved, start again, and see whether the new one is there.

Nothing here needs an iPhone in the hand. Pairing, the first sync and pulled-out headphones on the phone were tried only with the simulator and stand-ins. Somebody with an iPhone could try them before the launch.

## Other keys and habits than in 1.0.1

- ⌥⌘R plays a random album, radio from the selection is ⌥⇧⌘R. ⌃⌘4 opens Now Playing.
- Pulling out the headphones pauses. The Mac stays awake while music plays.
- The app speaks the language of the Mac. The built-in equalizer curves have other levels.
- On drives and players, albums with several discs get new file names and are copied once more.
- Version 1.0.1 opens a library of 1.1 without a warning. Nothing was harmed when this was tried on Linux, but the settings of 1.1 are then reset.
