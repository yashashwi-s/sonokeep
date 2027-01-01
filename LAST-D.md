# Part D: tags and covers for whole albums

Branch `claude/all-wip-album-tags`, made from claude/all 92dbad20. **For the next version. Nothing here is meant for 1.1.**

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
| Finding the release: 20 tests, among them one song missing, two discs, a compilation, wrong titles, Japanese and Cyrillic, 300 albums, service busy, cancelled | on Linux, the real code | green |
| The search of the window: 6 tests | on Linux, with stand-ins for SwiftUI and the app | green |
| Writing with real files and one Undo: 2 tests | needs a Mac | see "The check" |
| The window itself | only its types were checked on Linux | see "The check" |

The answers in the tests have the form of MusicBrainz' answers but were written by hand. Nobody has tried it against the real service.

## The check
Started with the commit that adds this file. Its result will be written here.

## Open
- Only MusicBrainz is asked for whole albums. Discogs and AcoustID stay in the window for single songs.
- A song that was paired with the wrong place on the release can be left out or corrected by hand, but not moved to another place.
- It is on the Mac only, as Auto-Tag always was.
