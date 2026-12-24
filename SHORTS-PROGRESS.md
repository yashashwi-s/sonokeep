# Tall clips of the app: where the work is

- 24 Dec 18:05 IST: branch made. The robot of iOS/StoreVideo is the base; workflow clips-tall.yml starts when record-now.txt changes.
- First recording (scout-look, scout-files) looks at every screen the clips may use. It arrives as short-rec-*.zip in the private store.
- The first look is done: all screens are known. Second recording: tall-looks, tall-curve, tall-wall (then tall-line, tall-files, tall-stars together).
- Decision: the app is never changed for a clip; only the looks and tools everybody has are shown.
- Decision: letters of their own choice are not something everybody has, so the looks differ only by theme, light or dark, and accent. The page with the looks is never shown.
- Decision: the wall ends exactly where it began (letter A, two covers in a row), so it goes round without opening an album. An iPhone shows at most three covers in a row, so nobody says "hundreds".
- Helpers work in shorts-tags (files, stars) and shorts-sound (song borders, equalizer sound, covers of the films).
- 24 Dec 19:50 IST: SHORT-12 (Clips/film-part.sh) and the covers of the films are on the board. Songs and good borders: Clips/songs.json; loops need a sound from jumpsound.py --loop and "edge": 0.0001.
- Dropped: home screen (only the plain standard screen in a simulator). Put aside: from the desk (needs the real Mac app beside the simulator).
- Waiting for the Mac: third batch (run 51605681365): curve, line, looks, wall, minute, files, stars; then the two files (record-mac.txt, only when nothing else waits).
- Critic, first round: looks 5 of 10 (too slow, only colours change, nothing alive) -> new recording with the words of the song running through all six, 12 s, a change every 2 s, and "looks" instead of "players". Film part 7 of 10 (no ending, camera cut off) -> now eight bars, starts with the whole sentence, ends calmly and runs into the first picture.
- 24 Dec 22:00 IST, third batch is here (all recordings in the private store as short-rec-tall-*.zip). Cut automatically, not judged yet:
  - curve, wall, stars: the recordings are right. Wall: hardly anything happens in its second half -> end it when the letters are back at A and give the flick more room. Stars: check the travel of the view.
  - line and looks: searching for the line takes the robot 4 seconds and more, the page has moved on by then -> touch fixed places instead (the active line and the lines above it stand at known heights), and seek with the slider first.
  - files: the title field did not open the keyboard (see "one song" and "keyboard"). minute: "Open" and what follows did not work in the file picker (see its pictures).
- Next in the new window: judge curve, wall and stars (critic), send them; mend line, looks, files, minute and record them again.
- 25 Dec 01:15 IST, new round: the mended pages (line, looks, wall, files, minute) are being recorded (run 51653815796), after them the two files on the Mac (51653820111).
- Found: the simulator plays slow finger paths faster than asked. Clips/follow.py reads the real way of the finger from the dot on the equalizer (seen.tsv). The robot now leaves out moves of less than a point; tall-curve waits for a new recording with slower drags (not proved yet).
