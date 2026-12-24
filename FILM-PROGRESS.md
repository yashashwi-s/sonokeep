# Films 2 and 3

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
- The board script (scripts/board/send.sh) was not used: it puts films, encrypted, into this public repository, and the task of this run forbids that. The owner decides.

## Open
- The four films and the source archive are not in the draft release yet.
- The music was chosen and cut by measurement only. Somebody has to listen once, above all to the cut at second 24 in film 2 and to the end and beginning of film 3.
- Film 2: the song names of the albums Préludes and Nocturnes were not in the material. They are the well-known titles by Debussy and Chopin, set by hand, seen for some seconds. All other names are from the material.

## Where the files go
This machine can read the draft release but not write to it (the upload is refused: only JSON bodies pass), and films or their source may not go into this public repository. Finished films and films-b-source.tar.gz are handed over in the session. The owner can put them into the draft: `gh release upload film-cloud <files> --clobber`.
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
