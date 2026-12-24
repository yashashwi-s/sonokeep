# Films 4 and 5

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the films: one per film and format, one for sound, one that only looks at finished pictures and criticises; drawing pictures shares the same four processor cores, so never start more than two drawings at once.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change. **`gh release upload` does not work in the cloud (tested). Save finished films, previews and the archives of the sources with `scripts/board/send.sh film FILE "caption"`, otherwise they are lost when the run ends.** Send the first stills and a rough preview as early as you can, so that the owner can say something while it can still be changed.

Working notes for two launch films: 4 "The band is the app", 5 "Side A". The films, their source, music and pictures are not in this repository; they are in the private draft release.

## State
- 24 Dec 2026, run 1: branch started, material read, songs chosen.
- Film 4: finished in both formats and handed over in the session (2370 pictures each, -15.7 LUFS, true peak -2.4 dB after AAC, no black or repeated pictures).
- Film 5: finished in both formats (24 December, 16:27 UTC; 2640 pictures each, -15.7 LUFS, true peak -2.2 dB after AAC, no black or repeated pictures). The rim of the tea set is no longer touched: only the spots where the hidden plants stand are closed. Film 4 was looked at again and left as it is. Both wait for the owner's reviews.
- 25 December, 01:40 IST: both films were looked at once more with fresh eyes and three faults were repaired. Film 4 vertical: the last line touched the screen below it. Film 5, both formats: "nice" looked underlined, now it is clearly crossed out. Film 5 landscape: the word "files" ran under the photo. Only those stretches were drawn again; everything else and the sound are the same bit for bit, the joins were measured. This look is done: from now on only the owner's comments need work.
- To change a part of a finished film, see the end of README.txt in films-c-source.tar.gz (draws only a stretch and puts it in).

## Files
The owner allowed `scripts/board/send.sh film` for the films, previews and sources (in the session, 24 December). It encrypts the files and the job on GitHub puts them into the draft. films-c-source.tar.gz holds the programs for both films; README.txt inside says how to go on.

## Music (taken, please choose others)
- Film 4: "Keep the Funk ON" (97 bpm). It begins with a snare alone on two and four, then a riff, then the bass, then the whole band, so the parts of the app can come in one by one without any trick.
- Film 5: "Thanks for another day" (115 bpm). It starts small and opens up in the ninth bar.

## Film 4, plan (decided 24 December)
Idea: a stage in the rust red of the app. Every member of the band is a tile, a real part of a real screen. Each time one joins, the tiles rearrange on the bar line. Bar 12 pulls every tile back to its complete screen: Mac, iPad and iPhone, all playing. Length 39.5 s (2370 pictures).
Song edit in bars of "Keep the Funk ON": 0 to 11, 16 to 18, 24 to 25, 43 to the end. One bar is 240/97 s.

| bar | second | who joins | words |
|---|---|---|---|
| 0 | 0.0 | covers, turned by the snare | These are music files you own. |
| 1 | 2.5 | waveform | This is SonoKeep playing them. |
| 2 | 4.9 | | The snare turns the covers. |
| 3 | 7.4 | | The riff draws the waveform. |
| 4.5 | 11.1 | equalizer | The bass moves the equalizer. |
| 6 | 14.8 | meters | The level swings the meters. |
| 7 | 17.3 | track list | The hi-hat runs down the list. |
| 8 | 19.8 | reels | The tape keeps the time. |
| 9 | 22.3 | lyrics | The lead lights the lyrics. |
| 12 | 29.7 | all complete screens | The band is the app. |
| 14 | 34.6 | end card, the band plays its last chord and comes to rest | icon, SonoKeep, the line, Mac, iPhone, iPad |

Tools: skia-python for drawing, numpy and ffmpeg. No source separation model can be loaded here (network), so the instruments are separated with band filters, harmonic and percussive parts and onsets per band.

## Film 5, plan (decided 24 December)
Length 44.0 s (2640 pictures). Song edit in bars of "Thanks for another day" (one bar is 240/115 s): 0 to 13, 36 to 41, 57 to the end.
A folded card lies on an oak table in window light. A packet walks end over end along the table and leaves an unfolded strip behind, panel by panel, always landing on a bar line, while the camera glides along. Vertical: downwards. Landscape: sideways, with wider panels.

| bar | what lands | written by hand |
|---|---|---|
| 0 | the cover | SonoKeep, a player for the music files you own |
| 2 | panel 1, albums, scrolling | 1. every song you own |
| 4 | panel 2, the note "Files won't change", circled by the pen | 2. nothing gets changed unless you say so |
| 7 | panel 3, the search, typed letter by letter | 3. find it in one word |
| 9 | panel 4, three players, record and reels turning | 4. make it look like yours (a word crossed out first) |
| 11 | panel 5, iPhone and iPad | 5. take it with you |
| 13 | last panel | that was side A, turn it over |
| 15 | the whole strip has turned over: side B, the player as a cassette, playing | name, line, Mac, iPhone, iPad |

The table is baked once in Blender (Cycles, sun and sky apart) with Poly Haven wood, plants and a cup; the paper is drawn live on top with the same light. The handwriting is made of pen strokes, every letter bent anew, with pressure and speed.
