# Studio Mac

The Mac that the iPhone syncs with in the App Store video about Mac Sync. It is a command line program around the Mac
app's own `MacCompanionSyncServer`: the same library, Bonjour service (`_sonokeep-sync._tcp`), 6-digit pairing,
encryption and file transfer. Only the Mac app's windows are missing. The iPhone app is not changed.

    iOS/StoreVideo/mac-side/run.sh SONGS_FOLDER STATE_FOLDER

- Builds, starts in the background and returns when `STATE_FOLDER/code.txt` has the code. `log.txt` tells what happens,
  `bonjour.txt` whether this Mac sees the service itself.
- Songs: the folder from `collection.sh`. Ratings, plays and playlists come from `SONGS_FOLDER-library.sqlite` next to it.
- Every start is a new Mac that nobody has paired with. Start it again before each recording, with the same
  `STATE_FOLDER`, which also ends the one before. `code.txt` goes away once an iPhone has paired.
- `CODE=482915` sets the code, so the robot can type it. `MAC_CHOOSES=1` lets the Mac choose the entire library after
  pairing; without it the iPhone chooses, as in `pages/mac-sync.txt`.

Differences from the Mac app: a code is valid for an hour instead of three minutes, the keys stay in memory instead of
the keychain, the model name is that of a Mac Studio, and on GitHub's Macs the program runs as root, because macOS asks root no
question about the local network and nobody is there to answer it.
