# Report of the cloud runs for SonoKeep 1.1

Branch `claude/all`. **Green on Mac and iPhone: 760d02fe, the fiftieth version (1 January, evening).** It is merged here; after it only this report and the board changed. The forty-ninth, 5b638639, was green too and is the one to go back to.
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
- *New in the fiftieth version, fourteen small repairs:*
  - Undo of a move or a filing keeps the songs when their drive is away, names the place that is missing and does not take another file for the song.
  - Opening a library waits while the app that had it open is still quitting. Bookmarks and loops stay with songs whose names have accents.
  - A damaged album note, or an iTunes or Music library with an impossible number, no longer ends the app.
  - A shortcut chosen in version 1.0 stays on its key on German, French and other keyboards.
  - Albums measured by the Mac's own loudness scan no longer play 1.4 to 3 dB too loud.
  - iPhone: Previous on a widget leaves the paused song alone while the radio plays.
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

## What the parts left for the next version (1 January, 22:40)

"Green" means built and tested on the Mac and the iPhone. None of this is in the finished version unless it says so.

| Part | Branch | What is there | State |
|---|---|---|---|
| B, the second team's work | `claude/next` | faster removal of large folders, the Music app's new songs, CarPlay, Siri and album pages on the iPhone; rare repairs of Undo | **green** (acb9c207), only notes came after it |
| B, later | `claude/next-wip-undo-twice`, `claude/next-wip-random-tests` | Undo run a second time after an error; songs in a renamed folder with a rare sign in its name | untested on a Mac, tried on Linux |
| C, the open list | `claude/all-wip-open` | two phones that change the same tag, playlists above 37,000 songs, a copy of a library that does not open on the iPhone; the Mac remembers queue and volume; songs copied in while the app was closed | 0ac309df: **green on the Mac, red on the iPhone** by three tests. The faults were in the tests and are repaired, not run again. The newest state is untested |
| D, tags for whole albums | `claude/all-wip-album-tags` | Auto-Tag for an album or a selection, with one Undo | 5a1c3a4d **green**. About a dozen repairs after it are untested on a Mac. Nobody has seen the window |
| E, every word | `claude/all-wip-words` | about 2,050 more corrections in the translations; the first round is in the finished version | untested, only the texts were checked by script |
| F, the website | `claude/website` | all pages rewritten and checked against the app | builds, and its own check passes. Not live, waits for the owner's yes |
| G, sound | `claude/all-wip-sound-last` | rare clicks, the end of a song lost when the output runs much faster, 6.1 and 7.1 loudness, repeat from A to B, a faster equalizer | d842ec6b: **red on the Mac** because a new test found the lost end of a song, green on the iPhone. The repair came after it and is untested |
| A, what came too late | `claude/all-wip-last-ready`, `claude/all-wip-last-search` | search with other apostrophes and quotation marks, a sync that ended at a file the Mac cannot send, long album notes; Undo for the equalizer's sliders | untested |

Each branch has a file `LAST-` with its letter (`claude/all-wip-words` also `LAST-E-NEXT.md`) that names the commits. What the second team handed in is listed in `NEON-CHECK.md` on `claude/neon-check`. Two earlier checks of the same repairs were red: d2a29fc1 in the speed test for clicks on the Mac, and 7f534a67 in one iPhone test for a download. That test gave a lost connection a fixed 0.4 seconds to arrive; it now waits for the loss itself, and 760d02fe passed both.

**Look at this before the website goes live:** versions 1.0 and 1.0.1 can remove lyrics stored inside a song file when they write its tags (read in the code, not tried on a Mac). 1.1 writes only what changed. The guide for leaving SonoKeep that is already on main says to turn that writing on and has no warning; the new pages have one.

**A decision for the owner:** on the Mac, ReplayGain "Auto" always uses the level of the album, on the iPhone a song on its own uses its own level. The matching change for the Mac is ready (61272b98) but would change the loudness for everybody, so it is not in.

## Risky

- About 150 repairs came in between the evening of 30 December and the morning of the 31st. Nearly all were read by a second reader who tried to disprove them, but nobody has lived with them.
- The parts touched most: the scan, the import, drives that come and go, the queue on the Mac, the sync.
- The fiftieth version has fourteen more repairs. Every one was read by a second reader and the whole was built and tested, but nobody has used it. The keyboard shortcuts were not tried on a real German or French keyboard.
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
