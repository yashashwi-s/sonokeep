# Notes for undo, works and moving-in

Read from the source and tried on Linux as far as it runs there. None of the three has been recorded yet.

## 3 undo
- Seen: eight songs of one album, five spellings of its name and four of the artist, beside the Finder with `track01.flac` to `track08.flac` and dates of 2011. All are selected, artist and album are typed once in the Inspector, the app asks where to keep the edit, the list falls into place. One undo, and the old state is back.
- True: a new library is read-only, so an edit goes into the app and no file is written (`Sources/SonoKeepCore/Models/LayoutAndPreferences.swift:1383`, `Sources/SonoKeepUI/State/AppState+TagWritingAndSnapshots.swift:393`). The question on the screen says the same (`Sources/SonoKeepUI/Chrome/FirstTagEditPolicyPromptSheet.swift:42`).
- True: one edit of many songs is one step of undo (`AppState+TagWritingAndSnapshots.swift:698`), taken back without touching a file (line 880).
- Not to be said: that tags were written into the files and taken out again. That is the other answer to the question ("Turn On Safe Tag Writing"); it changes the dates and is not in this clip. Song titles are not corrected either, they were right.
- Uncertain: whether the undo key reaches the list while the cursor is still in a text field; whether the Finder takes the size, the two columns and the date column; whether both fields are in view without scrolling; the length (about 29 seconds). The screen must be at least 1240 by 737 points. Letters of the Inspector do not grow with the app's text size.

## 7 moving-in
- Seen: the list with every song added today, no stars, no plays. The preview of the import shows old and new values of one song, then the options, then the list again: stars, plays and dates, the oldest from 8 March 2009, scrolled towards the newer ones.
- True: rating, play count, last played and date added are read from the library file (`Sources/SonoKeepMetadata/Importers/ITunesLibraryImporter.swift`, `parseTrackDict`); the earlier date and the higher count win (`Sources/SonoKeepMetadata/Importers/AppleMusicIncrementalImporter.swift:954` and `:967`); the preview comes before anything is changed (`Sources/SonoKeepUI/Workbench/ImportWizardSheet.swift`, `runDryRun`).
- Say openly: the library file is made up by `prepare/files.py` in the usual XML form for these made-up songs. It is no export of a real person. The preview writes ratings from 0 to 100 (80 is four stars).
- Cut out: choosing the file and the moment of writing, because those pages name other players and show the path of the Mac. The joins are dissolves, the clip must not be called one uncut take.
- Uncertain: the menu on the headings that shows and hides columns, the row "Nevermore, Then" that is opened, the button in the file window, the place of the caption. It needs a new library: a second take on the same library has nothing left to bring back.

## 8 works
- Seen: a plain list in which the rows of one symphony read almost the same. In Classical it is one work with two recordings; one click changes from the conductor of 1958 to the one of 2014, with the length of every movement. Then Brahms.
- True: songs are put together by composer, work, conductor and album from the tags (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:2962`, `buildClassicalWorks`); conductor and orchestra are the heading of a recording (`Sources/SonoKeepUI/Browser/ClassicalBrowserView.swift:423`).
- Not to be said: that Classical has a field for the year. It has none; the year is seen because it is part of the album's name (line 431), as on many real records. Nor that it guesses missing tags: songs need Composer and Work, otherwise they stay under the album.
- Real: composers and works, all long in the public domain. Made up: conductors, orchestras, players and the lengths; the files are silent.
- Uncertain: how much of the conductor's name fits with the largest letters, and which part of the long titles the list cuts off. If the numbers I to IV are still readable there, the first picture says less.
