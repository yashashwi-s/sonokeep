# Clips of the iPhone and iPad app

    Clips/ipad/make.sh ipad-wide            records and cuts          (clip 5)
    Clips/ipad/make.sh across               the same for clip 11, see the end
    ... --record | --edit                   only one half

Needs a Mac with Xcode, `brew install ffmpeg flac xcodegen`, `pip3 install numpy scipy pillow`. `--edit` also runs on Linux, in a copy
with the recordings in `clips-out/NAME`. On GitHub: `.github/workflows/clips-ipad.yml`, started by a change of
`record-ipad-now.txt` (one name in each line) on claude/clips. It shares the waiting line of clips.yml. GitHub keeps only one waiting
job in a line and cancels an older one that still waits, so push the next one only when nothing waits.

**Everything here is recorded in Apple's simulator on a Mac. It is not a real iPad or iPhone, and no text may say so.**
The app itself is built from this working copy, unchanged.

- `pages/NAME.txt`: what the person does. `Robot.swift` does it, `record.py` records it, `cut.py` cuts it after `cuts/*.json`.
- The robot does everything once without recording and remembers the places. So nothing has to be looked for in the clip.
- `steps.tsv`: when each step happened. `touches.tsv`: where the finger was. `*.txt`: everything on the screen with its label.

## Clip 5, ipad-wide: what is seen

About 18 seconds, one piece, real speed, one fixed view, no title. iPad mini on its side, the largest normal text size of iPadOS.
1. A song plays. The sidebar, a wall with five covers in each row, the player at the bottom. A finger pushes the wall up twice.
2. A tap opens an album in the same place. Sidebar and player stay.
3. Option-Command-I on an attached keyboard: the queue opens beside the album. The pressed keys are shown small.
4. Command-Right: the next song. The mark in the queue and the player change together.
5. The finger holds a song of the album, carries it over into the queue and lets go. The queue is one song longer.
6. A tap on that song: it plays, and album, queue and player all show it.

Other versions from the same recording: `take-2` (the same again: `cut.py ipad-wide clips-out/ipad-wide --take take-2`),
`ipad-wide-cover` (a whole album is carried from the wall into the queue, 5 seconds) and `ipad-wide-slow`, see below.
No square version: song and queue would not both fit. No sound: the made-up songs are silent, and a simulator recording has none.

### True, and where it stands (iOS/Sources)
- Three columns from 1024 points on; an iPad mini on its side has 1133: `Design/MobileDesignTokens.swift:62-75`.
- The player bar is outside of the pages, so it stays: `iPad/IPadWorkspaceView.swift:260`.
- Real keyboard commands: `iPad/MobileKeyboardCommands.swift:667` (queue column), `:462` (next song), attached to the app in
  `App/SonoKeepMobileApp.swift:488`.
- A song can be dragged from an album: `Library/AlbumDetailView.swift:985`; a whole album from the wall: `Library/AlbumsGridView.swift:644`;
  the queue takes them and adds them at its end: `iPad/IPadWorkspaceView.swift:1338-1342`.
- Nothing of this asks for StudioPass. The look is one of the four that everybody has. `make.sh` and `record.py` remove
  SONOKEEP_STUDIO_PREVIEW_ALLOW from the environment.

### What is drawn afterwards
- The grey circle. A simulator recording shows no finger. The circle is at the place and time the robot really touched, from
  `touches.tsv`. The robot only knows when it gave the order, so it can be some hundredths of a second early or late (`finger.lead`).
- The pressed keys. They are drawn only if the robot has seen that the keys really worked. If they do not work in the simulator, the
  robot uses the finger instead, and no keys are drawn. Then say nothing about a keyboard.
- The picture is cut: the status bar, the row of buttons and the title at the top are outside, because an iPad is not as wide as a film.
  `...-whole-screen.jpg` shows all of it.

### Speed, plainly
- **ipad-wide and ipad-wide-cover are ordinary recordings in real time.** The simulator may drop pictures. Then the picture before stays;
  nothing is calculated in between. `...-pictures.txt` counts the new pictures in every movement. If it judders, it judders: use
  the clip to judge the idea and record it again on a faster Mac.
- **ipad-wide-slow is not real time.** It is only there to compare. Recorded with the simulator's slow animations and a finger ten times
  slower, then played ten times faster. All pictures are real ones, but the time is not: movements get ten times more pictures than this
  simulator manages at full speed; the song runs ten times too fast in the progress line; everything the app has to load
  (covers, pages) seems ten times quicker than it was; and holding a song cannot be recorded like that at all, because the app measures
  the holding in real time. It must not be shown as proof of smoothness or speed.

### Must not be claimed
A real iPad; smoothness, speed or a number of pictures; Pencil, trackpad or two apps side by side (none is seen);
the size of the collection. The artists are made up, the covers are old paintings.

### Not known before the first recording
1. Whether XCTest may press Command keys on this simulator. If not: `keys work: false` in `steps.tsv`.
2. Whether the made-up finger can carry a song at all, and how long it must rest first (0.4 to 1 second are tried). If not, there is
   a FAIL at `learncarry`; end the clip after step 4 then.
3. Whether the labels are put together as the page expects ("8, First Light Backwards").
4. Whether the recording lies on its side. `cut.py` compares it with the robot's own picture and turns it.
5. The upper edge of the view (120 points): it should be just below the page title and its buttons. Change `views` if not.
6. Whether the wall has moved exactly as in the rehearsal. If the tap opens another album, it is seen in "after take 1".

### Letters in the finished clip
One point is 1.73 pixels. With the largest normal text size, song titles in the album are 23 points, 40 pixels; titles in the queue 21
points, 36 pixels; artists 18 points or so, 31 pixels. (Sizes of type, from Apple's table, not measured.) Larger text sizes of iPadOS
are possible but change the layout.

## Clip 11, across: plan and scripts, never run

Left the real Mac app, right the real iPhone app in a simulator **on the same Mac**. The real sync over the network of the
machine, with pairing code and encryption, but no radio and no second machine: never write "Wi-Fi", a distance or a speed about the
clip, and never that it works without internet. "A playlist goes from the Mac to the iPhone, no account" is what can be seen.

What is to be seen, about 25 seconds, real speed: on the Mac's page for the iPhone a playlist is ticked. A tap on "Sync Now" on the
iPhone. "Received" with the number. The page closes, the playlist is there, a tap on its first song, it plays. That song is our own
(`Clips/song.py`) and can be heard, because the simulator plays through the Mac that records its sound.

How: `across/record.sh` starts the hand on the Mac (`Clips/recorder` with `across/mac.txt`) and the hand on the iPhone (`pages/across.txt`) at
the same time. `mac until STEP` lets the iPhone wait for the Mac. The pairing code is read from the Mac's screen and typed.
Both recordings run on one clock and share "mark together"; `across/cut.py` puts them side by side after that.

True, and where it stands: the Mac's page `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:1941` (code) and `:2507` (choosing playlists); the
iPhone's `iOS/Sources/Sync/MacSyncDetailView.swift:295` (Sync Now) and `:199` (Received).

The risks, in this order:
1. macOS asks whether the app may use the local network, and nobody can answer on GitHub's Macs. The recorder can only press buttons
   of the app itself. The iPhone then never sees the Mac ("Nearby Macs" fails). **On your own Mac, allow it once and record again.** A
   program without windows that runs as root would avoid the question, but then the left half would not be the real app.
2. The Mac's keychain may ask before it keeps the key.
3. The steps before the recording (importing the playlist, finding the page) are read from the source, not tried.
4. Two apps, a simulator and two recordings are much for a small Mac. `log.txt` and the pictures tell.
5. Letters on the Mac's side are about 20 to 30 pixels high. If that is too small, make `mac.view` in `across/cut.json` smaller.
The first run is worth it for the pictures it takes (`shot`), not for the clip.
