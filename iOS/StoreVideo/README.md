# App Store videos

One command makes one video, from an empty simulator to the finished file:

    iOS/StoreVideo/make.sh PAGE DEVICE LANGUAGE

PAGE is a name in `pages/` (main, own-your-music, equalizer, lyrics, classical, hires-dac, mac-sync), DEVICE is `iphone` or
`ipad`, LANGUAGE is en, de, es, fr, ja, ko or zh-Hans. `all` works for each of them. The result is
`store-videos/PAGE-DEVICE-LANGUAGE.mp4`. Needs a Mac with Xcode, `brew install ffmpeg flac xcodegen`, `pip3 install pillow numpy`
and `gh` signed in as the owner (the words of the App Store pages and the music are in a private place, never here).

- `make.sh … --cut` only cuts again, from the recordings that are there. `--stills` makes pictures instead of a video.
- The app comes from this working copy. After a change of the app: `rm -rf walk-app`.

How it works
1. `app.sh` builds the app, unchanged. `collection.sh` makes the sample collection: silent files, made-up artists, old paintings.
2. `record.py` starts a clean simulator, brings the music in, and records while `Robot.swift` follows `pages/PAGE.txt`.
   `{Words in braces}` are translated with the app's own texts. Slow clips are recorded with the simulator's slow animations and
   played ten times faster, because a simulator drops pictures at full speed.
3. `cut.py` follows `cuts/PAGE.json`: which clip, from which mark, how long, which caption, which ground colour. Captions are in
   `captions.json`; `ref` points to a caption of the App Store pictures. The cuts lie on the bars of the song.

On GitHub: change `record-now.txt` on the branch claude/store (see `.github/workflows/store-video.yml`).
Mac Sync needs a second device to sync with: `mac-side/`.
