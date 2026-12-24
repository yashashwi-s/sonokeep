# Tall clips of the app

    Clips/make.sh CLIP            records and cuts one clip (needs a Mac with Xcode, see iOS/StoreVideo/README.md)
    Clips/make.sh CLIP --cut      only cuts again, from the recordings that are there
    Clips/make.sh CLIP --stills   some pictures instead of the clip

`plans/CLIP.json` says which recordings are used, from which mark, what is written above them, and where the song begins. The robot's
steps are in `iOS/StoreVideo/pages/`. The robot also notes where its finger was, so the round mark is drawn exactly there.
Everything is a real recording of the real app in a simulator; slow recordings are played at their real speed.
Recordings, songs and finished clips lie in `store-videos/` and are never part of the repository.
