# Films 2 and 3

**More subagents (the owner, 24 December, 15:25): until 25 December, 19:30, speed counts more than saving tokens.** Split the work and give independent parts to subagents that run at the same time (Agent tool, model Opus), as many as the work really allows: three to five as a rule, more when the parts are clearly separate. Give each one its own files and its own git worktree, so that they never edit the same file, and put their work together yourself. Look at how much of the 5-hour limit is used whenever you can see it: with plenty left, start more; above about 85 %, start no new ones, save and push everything, so that nothing is lost when the limit stops the run. No subagent for something you do faster yourself. For the films: one per film and format, one for sound, one that only looks at finished pictures and criticises; drawing pictures shares the same four processor cores, so never start more than two drawings at once.

**The owner's board (24 December, 15:20): read `scripts/board/README.md` now, then go on.** The owner follows the work on the phone, sees tickets and pictures there and writes comments that come before all other work. Keep `BOARD.json` up to date from now on: the tickets in it are a first draft, correct what is wrong. Send pictures of what you change. **`gh release upload` does not work in the cloud (tested). Save finished films, previews and the archives of the sources with `scripts/board/send.sh film FILE "caption"`, otherwise they are lost when the run ends.** Send the first stills and a rough preview as early as you can, so that the owner can say something while it can still be changed.

Working notes for two launch films. The films, their source, music and pictures are not in this repository; they are in the private draft release.

## Music (chosen, please do not use elsewhere)
- Film 2: "A Special Feeling" (100 beats a minute, quiet start that builds).
- Film 3: "Under the Full Moon" (120 beats a minute, 16 bars are exactly 32 seconds, so it can loop).

## Decisions
- Film 2: the page is the app's Paper look from the first second (same ground, same ink, same red). File names are set in a typewriter face, letters turn into the serif when they find their place. Every letter in the app's album list comes from a file name on the first page.
- Film 2 lands on the real Paper album screen (skin-paper), because the same screen exists in all the other looks, pixel for pixel.
- Film 3: always inwards, never back out. The single sample in the waveform is a dot, and the dot is a record.

## State
- 24 Dec 2026, run 1: BOTH FILMS ARE FINISHED in both formats and were handed over in the session with films-b-source.tar.gz. A later run has nothing to draw unless the owner asks for a change.
- Film 2: 37.8 seconds, minus 15 LUFS, true peak minus 4.5 dB. Film 3: 40 seconds, minus 15 LUFS, true peak minus 2.7 dB. Every picture there, none repeated, no jump. The last and the first picture of film 3 fit together.
- The owner allowed sending with scripts/board/send.sh (24 December). The four films, four previews and films-b-source.tar.gz are in the draft release, checksums compared, and the previews are on the board.

- 24 Dec 2026, run 2: THE FRESH LOOK IS DONE, in both films and formats. A later run does it no more; it only answers comments.
  - Repaired: film 2 landscape, second 19.9 to 21, the title lay on the toolbar of the window. "SonoKeep makes a library." now comes at 15.6 and leaves at 19.1. Only seconds 15 to 23 were drawn again, all other pictures and the sound are the same as before.
  - Measured: no jump and no repeated picture in all four films; levels as above; the cut at second 24 of film 2 and the loop of film 3 have no click, no gap, and the beat goes on. Nobody has listened yet.
  - Song names compared with the material: all match, apart from the hand-set ones below.
  - Left as it is: film 2 vertical, about second 20.5, a thin line of the window passes behind the title, which stays readable.

## Open
- The music was chosen and cut by measurement only. Somebody has to listen once, above all to the cut at second 24 in film 2 and to the end and beginning of film 3.
- Film 2: the song names of the albums Préludes and Nocturnes were not in the material. They are the well-known titles by Debussy and Chopin, set by hand, seen for some seconds. All other names are from the material.

## Where the files go
Finished films, previews and films-b-source.tar.gz are in the draft release film-cloud. Direct uploads are refused from the cloud; the owner allowed `scripts/board/send.sh film FILE "caption"` for these.
A later run: look for films-b-source.tar.gz in the draft first. README.txt inside says how to go on.

## Film 2, seconds
| from | what | words |
|---|---|---|
| 0 | near the file names, back to a full page | These are your music files. |
| 4.8 | the drums begin, on every half beat two lines change places | Every one finds its place. |
| 14.4 | covers grow out of the gaps between the songs | SonoKeep makes a library. |
| 19.2 | the real Paper screen takes over, back to the window, five looks pass | Set it in your own colours. |
| 24.0 | search, k, o, f, i on the beat | Four letters find the song. |
| 28.8 | iPad with the queue, iPhone with the record | Play it on Mac, iPhone, iPad. |
| 33.6 | last chord, end card | icon, name, line, devices |

## Film 3, order of the zoom (40 seconds, every second the same factor of 1.84)
Mac with the wall of covers, one cover, iPad with the album, the song's row, its waveform sign, the waveform, one bar of it, the single samples, one sample is a record, on its label an iPhone, the record on the iPhone, and in its hole the Mac again.
