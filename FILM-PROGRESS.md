# One song, five machines

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the films: one per film and format, one for sound, one that only looks at finished pictures and criticises; drawing pictures shares the same four processor cores, so never start more than two drawings at once.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change. **`gh release upload` does not work in the cloud (tested). Save finished films, previews and the archives of the sources with `scripts/board/send.sh film FILE "caption"`, otherwise they are lost when the run ends.** Send the first stills and a rough preview as early as you can, so that the owner can say something while it can still be changed.

Working notes for the launch film. The film's source and pictures are not in this repository; they are in the owner's draft release (film-source.tar.gz).

## The owner's newest wish (24 December, 14:44; newer than the task text)
- Five films are wanted now, each new and completely different, each in vertical (1080 by 1920) AND landscape (1920 by 1080). This one is film 1. Films 2 and 3 are made on claude/films-b (typography; an endless zoom), films 4 and 5 on claude/films-c (the app's controls as a band; an unfolding cassette inlay card).
- So this film also needs a landscape version. It is composed anew for the wide picture (camera path, distances, places of the words), not cropped. Plan the room so that both work. Vertical first.
- File names in the draft release: film-1-vertical.mp4, film-1-landscape.mp4, previews with -preview.
- music.tar in the draft release holds twelve complete licensed songs (the ones in extra.tar are only 30 seconds long). "Simon Says" and "Disco Ain't Old School" were used in earlier films, better take another one. Write the choice here at once, so that the other films take different ones.


## Decisions
- Landscape: the tower of boxes stands on the left, the words get the wall on the right; the way down is the same, the distances are new.
- Song: "Funky Martian" (one of the six, full length version from music.tar, jazz funk, 116 bpm). One unbroken stretch, song second 42.41 to 97.4, no edit at all. The drums stop for two seconds and come back at 64.13: that is where SonoKeep starts (film second 21.72). The band's own last chord ends the film. It also fits the songs in the app's pictures (funk, 1976).
- One tall piece of furniture instead of a long one: the picture is vertical, so time runs from top to bottom. Four wall boxes, one per decade, and below them the sideboard with today's machines. The last picture shows all of it at once.
- The thread: a copy of the turning record lifts off, sinks to the next shelf and becomes the reel of the cassette, then the CD, then goes into the computer, then into the Mac. The camera follows this disc, it never stops turning. The older machines keep playing, so in the last picture everything turns.

## Storyboard (seconds; one bar is 2.069 s, changes are on bar lines)
| from | what | words |
|---|---|---|
| 0.0 | very close on the turning record, slowly back until the box of 1976 is seen | 1976 / You bought this song. |
| 6.0 | the copy lifts off and sinks to the next shelf; 7.24 it is the cassette's reel | 1986 / You taped it for the car. |
| 10.2 | the reel comes out, grows into a disc; 11.38 it lies in the portable player | 1995 / You bought it again. |
| 14.4 | the disc goes into the beige computer 15.52; a messy folder of files | 2004 / Then it was just a file. |
| 19.7 | the drums stop, everything holds its breath, the disc sinks to the dark Mac | |
| 21.72 | the Mac lights up, the full sound, the files become covers | SonoKeep plays the music files you own. |
| 25.9 | search, letter by letter | Find any song as you type. |
| 30.0 | equalizer, the whole curve moves | Shape the sound. |
| 34.1 | the player takes the shape of the machines: record, cassette, tape reels, disc; each opens as a circle out of the turning part of the one before | Choose how it looks. |
| 40.3 | iPhone, close | On your iPhone. |
| 44.5 | iPad, its cover lights the wall | On your iPad. |
| 47.6 | far back: all machines, all playing | |
| 50.7 | end card on the wall above | icon, SonoKeep, The music player for the music you own., Mac, iPhone, iPad |

## How the pieces are handed over
- Working sessions in the cloud can read the draft release but not write to it. The owner allowed (24 December, in the session) to send the film, its preview and film-source.tar.gz with `scripts/board/send.sh film FILE "caption"`. The board's job puts them into the draft; a push without [skip ci] starts that job.
- When it is there, a push that changes render-now.txt draws the film on Macs (.github/workflows/film.yml, two at a time) and puts it into the draft. The first line is for example: `draw tall 1080 60 24 14 8 film-1-vertical.mp4` (shape, width, pictures a second, exposures, crf, parts, name).
- To continue by hand: unpack film-source.tar.gz, source.tar.aa+ab, assets.tar and music.tar from the draft; put vendor/ and fonts/ from source.tar into film/, link film/media to Source/media and film/assets to Source/assets; single pictures with `ARGS=scene=take PLAYWRIGHT=... node lib/render.mjs still out/ tall 540 4.4,22 8`.

## State
- 24 Dec 2026, run 1: the whole take can be drawn in both shapes, first second to end card: room, machines, the travelling disc, files that become covers, search, equalizer, three looks, iPhone, iPad, all machines, end card. Camera checked by numbers (tools/smooth.py): no jumps. Sound mixed: minus 15 LUFS, true peak minus 3 dB, also after AAC.
- Small moving preview seen and repaired. The full vertical preview (540 by 960, 30 pictures a second) is being drawn since 09:46 UTC in the session of run 1. Seconds 0 to 15 are checked: no jumps, no repeated pictures.
- Run 1, 10:55 UTC: source sent. Next: one part measured on a Mac, then vertical, then landscape.
- Run 1, 11:15 UTC: measured, 0.9 s a picture on a Mac at 1080 by 1920, 24 exposures. Final source sent; vertical (film-1-vertical.mp4) is drawn first, then landscape (film-1-landscape.mp4), 14 parts each. If it stops: push render-now.txt again, finished parts are kept.
- Run 2, 24 Dec, 14:25 UTC: both full films of version 1 are in the draft (checked: 3300 pictures each). Version 2 of the source is sent. Changed: words stand below the screens, never on them; whole iPhone and iPad; four looks, light ones too; the circle out of the disc instead of melting pictures; key letters dimmed behind the words; in landscape the words for iPhone and iPad stand beside the device. Camera numbers checked, no jumps. Next: preview from the Macs (540 wide), check motion, then `draw tall 1080 60 24 14 14 film-1-vertical.mp4`, then `draw wide 1920 60 24 14 14 film-1-landscape.mp4`.
- Run 2, 15:22 UTC: the newer source (0e38f1c2) was sent as claude/files-film-20261224145635-4185 or -145512-774 and waits for a stuck Board job. As soon as film-source.tar.gz in the draft has that checksum, the run pushes render-now.txt itself.
- Run 2, 15:00 UTC: no preview (Macs are scarce), the full vertical film is drawn from source 0e38f1c2. Also cured: the disc appeared from nothing on the iPhone (43.4 s) and vanished at once when it landed; it now grows out of the player and shrinks into the next screen. The melting to the search page flickered in steps. Look at the parts in the draft as they come (names film-1-part-0e38f1c2-tall-...), compare neighbouring pictures. When film-1-vertical.mp4 is new: `draw wide 1920 60 24 14 14 film-1-landscape.mp4`, then make small previews and send them under film-1-vertical-preview.mp4 and film-1-landscape-preview.mp4. Covers are sent.
- Run 3, 24 Dec, 19:25 UTC: version 2 vertical is in the draft and checked (3300 pictures, none repeated or black, minus 15.1 LUFS, true peak minus 2.8 dB); its preview is sent. Version 3 of the source, small repairs: search words come when typing has shortened the list, in landscape the equalizer words get a darker ground, iPhone and iPad keep clear of the top edge. film.yml now lists more than 100 files of the draft (92 are there already). Next: findings of a critic, then send the source, then draw landscape first, vertical after it.
- Run 3, 19:32 UTC: version 3 of the source (6cec32b4) is in the draft. Besides the above: tonearm lifts and swings aside (4.1 to 7.1 s), flying CD is satin (no white flash), reel grows out of the cassette window, discs land where the new screen opens, search opens as a circle out of the search field and the equalizer out of its button, lyrics scroll in .6 s, iPhone clock only forward, Mac recordings start behind picture 7 (controls hide there), monitor corners, more air under the last line. Changed passages checked for jumps: none. Being drawn: landscape, then vertical (two pushes of render-now.txt). When each is there: check it, make a 60 pictures a second preview with ffmpeg and send it as film-1-landscape-preview.mp4 / film-1-vertical-preview.mp4, then the covers. Do not send another source before both are drawn, the parts are named after its checksum.
- Run 3, 22:55 UTC: film-1-landscape.mp4, version 3, is in the draft and checked (3300 pictures, none repeated or black, no jumps, minus 15.1 LUFS, true peak minus 2.8 dB); preview and cover sent. Vertical, version 3: run 51653435951, 14 parts, waits for free Macs. When film-1-vertical.mp4 is newer than 24 Dec 19:32 UTC: check, send preview and cover (last picture at 53.5 s), then only the owner's comments are open.
- Run 3, 25 Dec, 00:00 UTC: film-1-vertical.mp4, version 3, is in the draft and checked (3300 pictures, none repeated or black, no jumps, minus 15.1 LUFS, true peak minus 2.8 dB); preview and cover sent. Both shapes are finished. Open: only the owner's review. Known: playing times on Mac (2:41 long), iPhone and iPad (about 2:26 long) differ, they come from separate recordings. Do not draw again without a comment or a fault that is really seen.
