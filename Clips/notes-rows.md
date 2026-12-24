# Notes for half-a-million and rows

Read from the source and tried on Linux as far as it runs there. Neither has been recorded yet, and the app has never opened a prepared library.

## The prepared library (both clips)
- True: the app itself has the option `--data-dir FOLDER` (`Sources/SonoKeepUI/State/AppState.swift:30`) and then opens `library.sqlite` in that folder (line 1932). The app is not changed, and the library of the user is not touched. `--suppress-onboarding` leaves out the first questions.
- True: `prepare/library.py` makes the tables with the words of the recorded version (`Sources/SonoKeepCore/Database/LibraryDatabase.swift:523`) and fills songs, search index and artists in portions of 500, as the app does (`LibraryDatabase+Tracks.swift:404`). The indexes and the numbers of the status bar are made by the app at the first opening, because `library_stats_totals` is missing. That happens in the preparation, not in the clip.
- Say openly: the songs are made up and exist only in the library file, there are no 500,000 sound files. The names are put together from lists; that no real person or band has one of them by chance was not checked.
- True: the app does not look for each file when it shows the list. A song is grey only if it is marked offline, and that is decided by its music folder as a whole (`AppState.swift:8146`, `Sources/SonoKeepMetadata/Watcher/FolderWatcher.swift:195`). The folder `Music/Clips-library` exists and is empty, and watching is off. Do not play a song, edit one or scan the folder in these clips.
- Measured on Linux with 500,000 songs: 34 seconds, 800 MB before the app adds its indexes; 16,643 artists, 45,455 albums and 148,348 different titles (a few words of the lists were changed after that). With 20,000 songs 33 MB, and 54 MB with the indexes for songs, artists and changes. So about 1.3 GB for 500,000, and as much again for the app's first backup.
- Unproven: how long the app needs to finish 500,000 songs. The script waits up to 25 minutes and prints the time. The window stays away or stands still until then.

## 9 half-a-million
- Seen: the list, five strong flicks downwards and one back, then "silver har" typed letter by letter while the list follows.
- Not to be said: "half a million" about a recording with 20,000 songs. The number is the one in the status bar of that very recording. Nor that adding 500,000 songs is this fast, or that the clip goes through the whole list: the flicks pass some 40,000 points, perhaps one or two thousand rows.
- Not to be said: that it never stutters, unless `log.txt` and the recording show it.
- Uncertain: whether `View > Hide Column Browser` is found, how many rows stay in the window with the largest letters, whether the number of songs is in view. The pictures and trees of the take show it. The clip should be about 17 seconds.

## 10 rows
- Seen: the same list, and beside it a Terminal window that prints a number once a second while the list is flicked through.
- True: the number is asked from macOS at that moment. `heap` looks at the running app from outside and counts its objects by class; the class is `SonoKeepTableRowView` (`Sources/SonoKeepUI/Browser/TrackTableView.swift:1182`), and only the song list uses it. The app uses old rows again (line 3905). `row-views.py` prints a question mark when it does not understand the answer, and writes every line of `heap` it counted to `MUSIC-FOLDER-rows/log.txt`.
- Not taken: accessibility tells how many rows the list has or shows, not how many views exist; `footprint` tells only memory.
- Not to be said: "only the visible rows". Rows kept for reuse are counted too, so the number is higher than the rows one can count. Nor that the number never changes, or any number at all before the recording. It says nothing about the memory of the whole app.
- Say openly if asked: `heap` probably stops the app for a moment at every look. If the list jerks in this clip, that can be the reason, so do not use this clip to show smoothness. The log says how long each look took; a look longer than a second makes the lines come more slowly.
- Unproven: that `heap` may look into the app (it is signed without the hardened runtime, which should allow it; on GitHub's Mac the script uses sudo, on an own Mac `sudo DevToolsSecurity -enable` may be needed once), how `heap` writes the name of the class, that the window takes its look, title and place from the prepared settings, and that macOS opens them without a question. No user name should be visible: look at the title of the window in every recording.
- On an own Mac: the window in which make.sh runs is asked to go to the Dock. Check that it does, and close all others: a strip of the desk can be seen between the two windows. The settings "rows" stay in Terminal afterwards and can be deleted there.
- The clip should be about 19 seconds. The screen must be at least 1240 by 737 points.

## The recorder
No new verb. `launch` takes words now, which the app is opened with; `MUSIC` stands for the music folder. Without words it does what it did.
