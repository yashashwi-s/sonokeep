# Tall clips of the app

    Clips/make.sh CLIP            records and cuts one clip (needs a Mac with Xcode, see iOS/StoreVideo/README.md)
    Clips/make.sh CLIP --cut      only cuts again, from the recordings that are there
    Clips/make.sh CLIP --stills   some pictures instead of the clip

`plans/CLIP.json` says which recordings are used, from which mark, what is written above them, and where the song begins. The robot's
steps are in `iOS/StoreVideo/pages/`. The robot also notes where its finger was, so the round mark is drawn exactly there.
Everything is a real recording of the real app in a simulator; slow recordings are played at their real speed.
Recordings, songs and finished clips lie in `store-videos/` and are never part of the repository.

`mac/` records the Mac app (`mac/record.sh`, steps in `mac/steps/`). It takes over the mouse, and the app has one library for each user, so use
a new user account: `CLIPS_FRESH_USER=yes Clips/make.sh two-files`. On GitHub: write `two-files` into `record-mac.txt` and push. In a plan, a shot with `stack` shows
parts of two such recordings one above the other (`rest`: after so many seconds the window only stands still); `crop` is left, top and width in points of the recorded window.
A plan with `open` is a draft: those lines say what has to be looked at in the first recording.

## The sound

`songs.json` has the beat, the bars and the parts of every song, and under `for` a song and a second for each clip.

    Clips/jumpsound.py SONG FROM SECONDS OUT.wav --music FOLDER --loop            a piece that goes round without a seam
    Clips/jumpsound.py SONG FROM SECONDS OUT.wav --music FOLDER --jump AT TO      at second AT the song goes to its second TO
    Clips/eqsound.py SONG FROM SECONDS GAINS.json OUT.wav --music FOLDER --loop   the app's equalizer while bands are moved
    Clips/blindsound.py SONG FROM SECONDS OUT.wav --part 0 A --part 4.8 B ...     the same bars as they are and as a small MP3
    Clips/eqsound.py --test                                                       compares it with the curve it should have

The plan of the clip then says `"music": {"file": "OUT.wav", "edge": 0.0001}`: the usual short fade at both ends would make a hole where it goes round.

The recording of `two-files` in use is the one of the wide clips (branch claude/clips, its clip two-files), because it has two pixels for each point:
put its folder's two-files.mkv and two-files.json into `store-videos/recordings/mac-two-files/`. The steps in `mac/steps/two-files.txt` stop at the
question for the starting view on a fresh Mac and are not needed for it.

`seven` uses the recording of the wide clips too (its clip seven-files): put seven-files.mkv and seven-files.json into `store-videos/recordings/mac-seven-files/`.
The picture below the list is drawn from the sound in that recording (class Heard in `tall.py`); it is not a screen of the app.

`follow.py` measures where the finger really was (equalizer, letters). `check.py` measures finished clips, `sheets.sh` makes the pictures for a critic.
