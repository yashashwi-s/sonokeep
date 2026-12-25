# Clips of the app

Short wide recordings of the real Mac app at real speed. One command makes one clip:

    CLIPS_FRESH_USER=yes Clips/make.sh two-files

It needs a Mac with Xcode, `brew install ffmpeg flac vorbis-tools opus-tools` and `pip3 install numpy scipy pillow mutagen`. **Use a new user account on the Mac**: the app keeps one
library for each user, and the recorder adds a made-up collection to it. It takes over mouse and keyboard; do not touch
them. Terminal needs Accessibility and Screen Recording in System Settings > Privacy & Security.

- `steps/CLIP.txt`: what the person does. `prepare/CLIP.sh`: extra files for this clip.
- `recorder/`: moves the pointer like a hand, types, and records the screen with the pointer and the sound. `log.txt` says how
  many pictures really changed; nothing is added to make it smoother.
- `prepare/files.py`: made-up files for undo, works and moving-in. `recorder/finder.swift`: a Finder window beside the app, and fields and columns.
- `collection.sh`: the made-up collection (silent files, old paintings as covers). `song.py`: our own small piece of music.
- `joins.py`: measures in the recording of seven-files whether the music runs on over the joins: `python3 Clips/joins.py clips-out/seven-files/whole.wav clips-out/seven-files/seven-files.mkv` (or .mov).
- `edit.py CLIP FOLDER`: the cut. `--record` and `--edit` do only one half.
- `half-a-million` and `rows` open a prepared library with `CLIPS_SONGS` songs (20000 if it is not set): `CLIPS_SONGS=500000 CLIPS_FRESH_USER=yes Clips/make.sh half-a-million`. See `notes-rows.md`.
- On GitHub: write the name of the clip into `record-now.txt` and push.
