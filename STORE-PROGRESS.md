# App Store videos: where the work is

- 24 Dec 16:50 IST: robot and recorder written (iOS/StoreVideo), first exploring run on GitHub.
- 24 Dec 16:52 IST: editor (cut.py), captions in seven languages, a real sync partner for the Mac page (mac-side, not yet compiled). Waiting for a free Mac: five are in use by other branches.
- Artifacts cannot be fetched from the cloud machine (their server is blocked), so the workflow also sends the recordings the board's way (send.sh, .zip): they arrive in the private draft and are read from there. Cutting happens in the cloud.
- Decision: the app itself is never changed for a video. Looks are set through the app's own saved settings; only the four looks everybody has are used.
- Decision: songs about winter are left out of the collection (no season).
- 24 Dec 18:25 IST, after two recording runs (iPhone, English). Proved: the way back of the recordings, the red look, page transitions in slow motion, lyrics in real time, the phone finds Studio Mac. Next, in this order:
  1. Scrolls in slow clips move in bursts. cut.py has to choose pictures by scroll position ("glide": measure the offset of each picture, then follow an even curve). Finger twice as slow for scrolls.
  2. main.txt: after the scroll, launch again and go to Albums before `find Pink Cloud`. Songs are found by "2, Pink Cloud". Albums arrive too slowly (1.6 s each): overlap the notifications, in the order of the artists.
  3. songs.py: hero albums at 24-bit/48 kHz, because the simulator plays at 48 kHz and says "Resampled" for 96 kHz.
  4. mac-sync.txt: go in through Home, plus button, "Sync from Your Mac", never through Settings (it shows things that must not be in a video).
  5. Write own-your-music, equalizer (switch at 0.84 0.37, graph 0.18-0.89 wide, zero line at 0.586, 1 dB = 0.0043), lyrics, hires-dac.
- 24 Dec 20:15 IST: lyrics iPhone English first version is on the board (cuts/lyrics.json fits its recording store-rec-lyrics-iphone-en.zip in the private draft). Run 51606805713 records main, equalizer, own-your-music, hires-dac, classical, mac-sync. Then: get.sh = fetch store-rec-PAGE-DEVICE-LANG.zip from the draft, cut.py --stills, look, cut. Still to write: cuts for own-your-music, hires-dac, mac-sync; the "fine" scene in cuts/equalizer.json.
- 24 Dec 21:20 IST: all pages recorded (iPhone, English), scrolls are even now. Cuts exist for main, own-your-music, equalizer, lyrics, hires-dac, classical. Mac Sync: pairing works, the switch "Sync Entire Library" was missed (now at 0.87 0.205), so record that page again and write its cut. Frequency by hand in the equalizer: dropped, the drag closed the sheet.
- 24 Dec 21:20 IST, handover from the run that began at 21:02: it found the older run still working and stopped, so that only one works here. It leaves: `get.sh FOLDER [PAGE-DEVICE-LANGUAGE ...]` fetches recordings; cut.py takes pictures by their time (a clip in which nothing moves any more no longer fails, and only the needed pictures are read). An offset in `from` is multiplied by `speed`.
  Own your music: the transfer page is shown only from its list down (`card`), because the text above names other platforms, which Apple does not allow. Do the same check on the iPad and in every language. The search is played at 2.2 times, so the whole word is typed.
  Classical: "Start with the composer" stood for one second only, so it is gone; the clip "next" showed no change and is gone.
  Mac Sync: below "Paired Mac" the app shows a date, never show that part. Open: iPad, English, all pages.
- 24 Dec 21:30 IST: six videos (iPhone, English) sent to board and draft as store-PAGE-iphone-en.mp4. Next after 00:22: run 51616648968 (Mac Sync again, German, Japanese), a critic with fresh eyes, more works for each composer in songs.py, then iPad (needs its own steps: sidebar), then es fr ko zh-Hans.
- 24 Dec 21:35 IST: own-your-music cut again with the other run's plan and sent. Classical keeps the list of composers at the start (`wait`: the screen rests before the finger comes). The run that began at 16:37 goes on here.
