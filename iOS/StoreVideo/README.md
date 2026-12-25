# App Store videos

One command makes one video, from an empty simulator to the finished file:

    iOS/StoreVideo/make.sh PAGE DEVICE LANGUAGE

PAGE is a name in `pages/` (main, own-your-music, equalizer, lyrics, classical, hires-dac, mac-sync), DEVICE is `iphone` or
`ipad`, LANGUAGE is en, de, es, fr, ja, ko or zh-Hans. `all` works for each of them. The result is
`store-videos/PAGE-DEVICE-LANGUAGE.mp4`. Needs a Mac with Xcode, `brew install ffmpeg flac xcodegen`, `pip3 install pillow numpy`
and `gh` signed in as the owner (the words of the App Store pages and the music are in a private place, never here).

- `make.sh … --cut` only cuts again, from the recordings that are there. `--stills` makes pictures instead of a video.
- The app comes from this working copy. After a change of the app: `rm -rf walk-app`.

On the owner's Mac, from the top folder of this repository:

    iOS/StoreVideo/make.sh main iphone en                  # one video, about ten minutes
    iOS/StoreVideo/make.sh all iphone all                  # everything for the iPhone: a night
    iOS/StoreVideo/mac-app/make.sh en                      # the Mac app's own video, see mac-app/README.md

- iPhone videos are 886 by 1920. iPad videos are 1600 by 1200, lying on their side like the iPad's pictures in the store: Apple
  shows a video of another shape apart from the pictures.
- Do not use the simulator while it records. If a page says FAIL, make that one page again: the machine was too slow once.
- Before an upload look at each video once from start to end. Never may be seen: a date (the iPad's status bar is cut off, the
  Mac Sync page shows one below the name of the Mac), other platforms (the help text of the browser transfer names some, so
  only the list is shown), or anything that is not included in the app from the start.

How it works
1. `app.sh` builds the app, unchanged. `collection.sh` makes the sample collection: silent files, made-up artists, old paintings.
2. `record.py` starts a clean simulator, brings the music in, and records while `Robot.swift` follows `pages/PAGE.txt`.
   `only iphone`, `only ipad` and `all` are for steps that differ; tabs and the sidebar are exchanged by themselves.
   `{Words in braces}` are translated with the app's own texts. Slow clips are recorded with the simulator's slow animations and
   played ten times faster, because a simulator drops pictures at full speed.
3. `cut.py` follows `cuts/PAGE.json`: which clip, from which mark, how long, which caption, which ground colour. Captions are in
   `captions.json`; `ref` points to a caption of the App Store pictures. The cuts lie on the bars of the song.

On GitHub: change `record-now.txt` on the branch claude/store (see `.github/workflows/store-video.yml`).
Mac Sync needs a second device to sync with: `mac-side/`.

What can be said in `cuts/PAGE.json`: `from` a mark, plus or minus seconds; `to` a second mark for scrolls, whose pictures are laid
on an even path; `wait` lets the screen rest first; `arrival` starts when something new appears on the screen, `fit` plays slow
arrivals faster; `view` and `move` for a slow zoom; `ipad` for what is different there; `stills` for `--stills`.
