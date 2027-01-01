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
| Finding the release and the plan: 25 tests, among them one song missing, two discs, a compilation, wrong titles, Japanese and Cyrillic, 300 albums, service busy, cancelled | on Linux, the real code | green |
| The search of the window: 7 tests | on Linux, with stand-ins for SwiftUI and the app | green |
| The same tests, and writing real files with one Undo (2 tests) | on a real Mac, commit 5a1c3a4d | green |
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

## Open
- Only MusicBrainz is asked for whole albums. Discogs and AcoustID stay in the window for single songs.
- A song that was paired with the wrong place on the release can be left out or corrected by hand, but not moved to another place.
- It is on the Mac only, as Auto-Tag always was.
