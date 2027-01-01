# Part D: tags and covers for whole albums

Branch `claude/all-wip-album-tags`, joined with claude/all 82f6dddb (the forty-ninth version). **For the next version. Nothing here is meant for 1.1.**

## What it does
- Auto-Tag has a switch: Albums or Songs. With several songs chosen it starts with Albums. Also new: "Auto-Tag Album…" in the menu of an album.
- It sorts the songs into albums by folder, tags and lengths. Two disc folders are one album; an MP3 and a FLAC copy are two.
- For each album it finds the release that fits all songs: number of songs, lengths, order, disc, names. In the tests an album needs two requests.
- Every old and new value is shown first. Another release can be chosen, a value corrected, a field or a song left out.
- Albums that fit well are ticked. The others wait until somebody has looked at them.
- Everything ticked is written in one step, and one Undo takes it back. Read-only stays the standard.
- Covers go to songs without one. Covers that are there stay, unless the listener ticks it.
- A search can be cancelled and goes on later. After three albums in a row without an answer it stops and says so.
- A genre the song has stays unless it is ticked, in the window for single songs too.

## How it was proven
| What | Where | Result |
|---|---|---|
| Finding the release and the plan: 37 tests (25 of them in the green check), among them one song missing, two discs, a compilation, wrong titles, Japanese and Cyrillic, 300 albums, service busy, cancelled | on Linux, the real code | green |
| The search of the window: 8 tests (7 of them in the green check) | on Linux, with stand-ins for SwiftUI and the app | green |
| The 32 tests that existed then, and writing real files with one Undo (2 tests) | on a real Mac, commit 5a1c3a4d | green |
| The iPhone tests | on the same commit | green |
| The window itself | it builds on the Mac | **never shown to anybody, no picture taken** |

The answers in the tests have the form of MusicBrainz' answers but were written by hand. Nobody has tried it against the real service.

## The check
The first check (fca45d84) was red: one expression in a test was too long for the Mac's compiler. That is repaired.
**The newest check, 5a1c3a4d on claude/all-wip-try-album, is green on the Mac and the iPhone.**
What came after it was tested on Linux only: claude/all joined in, and the evening's repairs below. Before this branch is joined it needs one more check.

## The second reader
Somebody who had not written it tried to disprove it, and proved faults that are repaired now, each with a test that failed before:
- a space typed behind a year or a number erased the old one
- a field shown without a tick was still written to some of the songs
- a song that is not on the release got the title of another one, already ticked
- an album tagged "(Disc 1)" lost its original year to a newer edition
- a release picked during a search was replaced by the search, and one that failed to load could not be picked again
- "Greatest Hits" of two artists in one folder was taken for one album

Repaired, but only read: a cover added after the search is not replaced. Found right by reading only: one Undo for everything, no file touched in read-only mode.

## The evening of 1 January (after the green check)
- A new search during the download of a cover left the album without any cover, and its button stayed grey. Repaired, with a test that failed before.
- Seven sentences in German, Spanish, French and Chinese read better now.
- The column with the new values was called "create new" in Korean and nearly so in Japanese. It has its own words now, in all three windows that have it. An album that was written says "Saved".

- A third reader found seven more faults. Each has a test that failed before and passes now, on Linux:
  - another take of a song, minutes longer, was ticked as the one on the release
  - a corrected year did not reach the release date, and a file keeps the date
  - a title edited elsewhere after the search was overwritten
  - a corrected album name reached only the songs that were wrong before, so the album fell apart
  - in a collection, a song without a year got the year of another song
  - "1959" replaced "1959-08-17", in the window for single songs too
  - a recording that is twice on a release could get the wrong number

- A fourth reader tried to disprove those seven repairs and found four gaps, now closed with five more tests:
  - a longer take could get the title of another song, already ticked
  - a corrected year shortened a whole date to the year
  - a corrected date did not reach the year
  - a year edited elsewhere after the search could still be replaced by the date of the release
- Decided: whoever corrects the release date also gets the year ticked, because a file keeps only one of them. The window shows it.

The commits after 5a1c3a4d have not run on a Mac. The older tests for single songs pass on Linux too, except two checks of a picture's size that need Apple's parts.

## Open
- After an Undo the window shows no differences until the songs are loaded again. Only read.
- Thousands of loose songs in one folder take long to compare with a release (5,000 songs: 14 seconds in a slow test build), and Cancel waits for it.
- Only MusicBrainz is asked for whole albums. Discogs and AcoustID stay in the window for single songs.
- A song that was paired with the wrong place on the release can be left out or corrected by hand, but not moved to another place.
- It is on the Mac only, as Auto-Tag always was.
