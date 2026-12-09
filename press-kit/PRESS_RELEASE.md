# SonoKeep 1.1: Your Music Library, Back on Your Mac

**STATUS:** Coming to the Mac App Store (Version 1.0 in App Store Review; Version 1.1 prepared as the first update)

**SonoKeep 1.1.0** is a free, native macOS music player and library manager for the music you already own. Play the music you own, as a wall of albums or a fast song list. Bring your playlists, ratings and play counts from the app you use now. No subscription, and your files stay untouched unless you say so.

Built in native Swift, AppKit, SwiftUI, CoreAudio HAL, and SQLite FTS5 with zero third-party SwiftPM packages and zero external binaries, SonoKeep ships as a Universal binary (`arm64` Apple Silicon + `x86_64` Intel) for macOS 14.0 Sonoma or later at `41 MB` installed (`17 MB` download).

### A Home for the Music You Already Have

CDs you ripped, albums you bought, files you have kept for years. All in one place, on your own Mac.

Tell SonoKeep where your music is. You can start playing while it finds the rest. SonoKeep 1.1 introduces a clean one-screen setup with an Albums/Songs picker and opens where you left off.

Import playlists, ratings, play counts and Date Added from Apple Music, MusicBee, foobar2000 and Swinsian 3. What carries over depends on what your old app can share.

### Albums or Songs. Your Call. Make It Yours.

Flip through covers, narrow things down by genre and artist, or type a few letters and jump to the song. SonoKeep 1.1 adds keyboard arrow navigation in the Album Grid and SQLite-backed Album scaling across 50,000 and 200,000-track libraries, alongside its virtualized 500,000-track catalog (`20.1 ms` cold open, `0.55 ms` median search, `18.8 MiB` catalog-store RAM on Apple M2 8 GB).

Choose what's in the sidebar, how dense the list is, which columns you see and what sits beside your music. Save it as a layout and switch any time. In 1.1, you can show, hide, and reorder sidebar items (Folders is visible by default), pick Compact, Standard, or Comfortable row density, configure columns per layout, set the right side panel to Queue, Lyrics, Artwork/Inspector, or None, and Save, Rename, Duplicate, Delete, or Reset named layouts (`^⌘1` to `^⌘4` for the 4 built-ins).

### Find the Missing Covers. Your Files Stay Yours.

See the matches before you choose one. In read-only mode, covers are saved in SonoKeep and not in your files.

SonoKeep reads your folders where they are and does not change them. Edited tags and covers stay in SonoKeep through rescans and file changes. If you choose to write tags, it saves a `.sktagbak` backup first so you can undo the edit.

### Serious Sound When You Want It

Exclusive Mode for USB DACs, automatic sample-rate switching, DSD64/128, parametric EQ and headphone profiles. Leave them alone and it just plays.

The Mac App Store edition decodes 12 built-in formats in-process inside the sandbox with zero external binaries (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE). Additional tools include New Music Inbox with tracked undo, an in-process FFT spectrogram (`⇧⌘Y`) to spot upsamples and lossy transcodes, Classical Works and Movements, single and multi-file CUE sheets, private local Year in Review, on-device Sonic Radio, and Portable Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods.

### What's Next & Price

iPhone sync. Take your albums and playlists with you, without a streaming subscription. It is not in SonoKeep yet. I will give a date when it works.

Free. No subscription, no account. Every feature in 1.1 is free, including all 5 accents (System, Vermilion, Slate Blue, Forest, and Graphite). Source code is available under Apache-2.0 on GitHub.

It's your music. Keep it.

- **Website:** `https://sonokeep.com`
- **Changelog:** `https://sonokeep.com/changelog`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`

### Media Contact

Yashashwi Singhania
Email: `yashashwisinghania@gmail.com`
Website: `https://yashashwi.me`
Press assets (1024x1024 app icon, screenshots, and 1.1 fact sheet): `press-kit/`
