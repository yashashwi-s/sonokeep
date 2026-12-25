# The App Store video of the Mac app

    iOS/StoreVideo/mac-app/make.sh en        (or de es fr ja ko zh-Hans, or all)

Result: `store-videos/main-mac-LANGUAGE.mp4`, 1920 by 1080. `probe` instead of the video only proves that recording works and leaves
pictures of each page in `recordings/mac-app-LANGUAGE`. `--cut` cuts again, `--stills` makes pictures instead of the video.

- **Your own library is never opened.** A copy of the app with another bundle identifier is started with `--data-dir` in
  `store-videos/mac-work` and a home folder of its own. The recorder stops the app when no library appears there, and `make.sh`
  refuses to start while SonoKeep is open and checks afterwards that nothing changed in your real one.
- It takes over mouse and keyboard. Terminal needs Accessibility and Screen Recording (System Settings, Privacy & Security).
- The Mac turns dark for some seconds and goes back to what it was.
- Needs Xcode, `brew install ffmpeg flac`, `pip3 install pillow numpy`, and once `iOS/StoreVideo/make.sh main iphone en --stills`
  for the private words, the music and the letters. After a change of the app: `rm -rf mac-video-app`.

`steps/` is what the hand does (only shortcuts and names of songs, so it works in every language), `recorder/` moves the mouse and
records the window with ScreenCaptureKit (it comes from the clips of claude/clips), `log.txt` says how many pictures really
changed, `cuts/main.json` is the cut, `captions.json` the words, `arriving.txt` the albums that land in the watched folder.

In `cuts/main.json`, `view` shows only a part of the window (left, top and width in its points). The large player is always shown
that way: only cover, title and controls, never the row of buttons above them. Its shot starts when the cover is there.
