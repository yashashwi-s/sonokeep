# Tall clips of the app

    Clips/make.sh CLIP            records and cuts one clip (needs a Mac with Xcode, see iOS/StoreVideo/README.md)
    Clips/make.sh CLIP --cut      only cuts again, from the recordings that are there
    Clips/make.sh CLIP --stills   some pictures instead of the clip

`plans/CLIP.json` says which recordings are used, from which mark, what is written above them, and where the song begins. The robot's
steps are in `iOS/StoreVideo/pages/`. The robot also notes where its finger was, so the round mark is drawn exactly there.
Everything is a real recording of the real app in a simulator; slow recordings are played at their real speed.
Recordings, songs and finished clips lie in `store-videos/` and are never part of the repository.

## The sound

`songs.json` has the beat, the bars and the parts of every song, and under `for` a song and a second for each clip.

    Clips/jumpsound.py SONG FROM SECONDS OUT.wav --music FOLDER --loop            a piece that goes round without a seam
    Clips/jumpsound.py SONG FROM SECONDS OUT.wav --music FOLDER --jump AT TO      at second AT the song goes to its second TO
    Clips/eqsound.py SONG FROM SECONDS GAINS.json OUT.wav --music FOLDER --loop   the app's equalizer while bands are moved
    Clips/eqsound.py --test                                                       compares it with the curve it should have

The plan of the clip then says `"music": {"file": "OUT.wav", "edge": 0.0001}`: the usual short fade at both ends would make a hole where it goes round.
