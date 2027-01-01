# SonoKeep 1.1 Fact Sheet

## Overview

- **Product Name:** SonoKeep
- **Title:** SonoKeep: Music Player
- **Headline:** Your music. Yours to keep.
- **Intro:** Play the music you own across Mac, iPhone, and iPad, as a wall of albums or a fast song list. Bring your playlists, ratings, and play counts from the app you use now, and sync directly over local Wi-Fi without a cloud account. No subscription, and your files stay untouched unless you say so.
- **Category:** Music / Audio (macOS, iOS, iPadOS)
- **Developer:** Yashashwi Singhania (`https://yashashwi.me`)
- **Version:** `1.1.0`
- **Price:** Free on Mac, iPhone, and iPad. No account and no subscription.
- **Availability:** Version 1.0 is on the Mac App Store. Version 1.1 for Mac, iPhone, and iPad is coming January 18, 2027.
- **Platforms & Minimum OS:**
  - macOS 14.0 Sonoma or later (Apple Silicon and Intel)
  - iPhone & iPad: iOS 17.0 / iPadOS 17.0 or later
- **License:** Apache-2.0 (open source; trademark rights to the SonoKeep name and icon are reserved)
- **Bundle Identifier:** `audio.sonokeep.mac` (macOS, iOS & iPadOS)
- **Closing Line:** It's your music. Keep it.

## What's New in 1.1.0

- **iPhone and iPad apps (iOS and iPadOS 17.0 or later):** The same library on all three devices. Arrange the Home screen, save queues, follow synced lyrics, set a 10-band EQ for each output and edit tags. Search finds the song even with a typo. There are Home Screen widgets, and the iPad has a split layout that keeps the playback controls in view.
- **Direct Wi-Fi sync:** Mac, iPhone and iPad sync over an encrypted connection on your own Wi-Fi, without a cloud account. Send original files or smaller AAC copies and set a limit of up to 512 GB. Tags, play counts and playlists sync both ways. The protocol, `SKS2`, is open (`docs/SKS2_PROTOCOL.md`).
- **Mac Settings and themes:** Search all settings with `⌘F`. The four themes (Paper, Graphite Dark, Studio, Studio Mono) and 5 accents look the same on all three devices.
- **Digital Mixtape:** Turn a playlist into a folder you can hand to someone, with the music, the cover and liner notes.
- **Streaming Playlist Matcher:** Open a playlist exported from a streaming service (CSV, TXT, M3U, M3U8) and find the songs you already own. You review the matches.
- **Local Album Notes:** Write your own liner notes for an album on Mac, iPhone or iPad. They stay private and can be exported as Markdown text.
- **First start and browsing:** Set up on one screen and play the first songs while SonoKeep reads the rest. Save your own layouts, or switch between the 4 built-in ones with `⌃⌘1` to `⌃⌘4`.

## Size and Speed

- **Size on the Mac (version 1.0):** `12 MB` to download, `41 MB` installed.
- **Built with:** Swift and Apple's own frameworks, with an SQLite library on your disk. No third-party code packages, no helper programs.
- **Sandbox:** SonoKeep runs in the macOS App Sandbox and only sees the folders you choose. Sync, Remote Control and the local music server are off until you turn them on.
- **Speed with 500,000 tracks (Apple M2, 8 GB):** The library opens in `20.1 ms`, a broad search typically takes `0.55 ms` (95 of 100 finish within `2.28 ms`) and the song list needs `18.8 MiB` of memory. Measured on the library itself, without the app window.

## Key Capabilities

- **Sound:** Bit-perfect playback to a USB DAC in Exclusive Mode, with the sample rate set to match each track, up to 384 kHz. DSD64 and DSD128 over DoP, with Exclusive Mode and DSD over PCM switched on; EQ and ReplayGain have no effect then. For everything else there is a graphic and a parametric EQ, AutoEQ headphone profiles, crossfeed and ReplayGain 2.0. Signal Path shows what happens to the sound. Leave it all alone and it just plays.
- **Your files:** SonoKeep reads your folders where they are and does not change them. Edited tags and covers stay in SonoKeep. If you switch on Safe Tag Writing, it saves a `.sktagbak` backup before it writes to a file, so you can undo the edit. Edits to the tracks of a CUE sheet always stay in SonoKeep.
- **Your history:** Bring playlists, ratings, play counts and Date Added from Apple Music, MusicBee, foobar2000 (`.fpl` and `foo_playcount`) and Swinsian 3, with a preview first. What carries over depends on what your old app can share.
- **Finding music:** Column Browser (`⇧⌘B`), a view for classical works and movements, CUE sheets, and Sonic Radio, which plays songs that sound alike.
- **Looking after it:** New Music Inbox for downloads, with undo; Tag Workbench for editing many tags at once; a spectrogram (`⇧⌘Y`) that helps you spot fake lossless files; duplicate search that ranks the better copy first; and checks for CD rips with AccurateRip (if you switch it on) or EAC and XLD `.log` files.
- **Dynamic Range:** An open-source score compatible with DR14. It uses the Pleasurize Music Foundation algorithm, is not certified by PMF or MAAT Digital, and does not use the trademarked DR logo.
- **Looking back:** Year in Review, Collection Insights and PDF booklets (`⌥⌘B`), all on your own Mac.
- **Music to go:** Portable Sync copies playlists or the whole library to portable players, SD cards, USB drives, car drives and Rockbox iPods. iPhone and iPad sync over Wi-Fi.

## Supported Formats on the Mac

- **12 built-in formats:** FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack and Monkey's Audio (APE). Nothing else to install.
- **Playlists and disc sheets:** M3U, M3U8, PLS, XSPF and CUE sheets, for one file or several.

## Privacy Summary

- Offline by default. No account, no analytics, no ads, no crash reporting.
- The library, playlists, ratings, play counts and tag backups stay on the user's own devices. Sync copies what the user chooses between paired devices over the local network.
- Everything that uses the internet or looks for other devices is off by default or runs only when you ask, for example scrobbling to Last.fm and ListenBrainz, lookups at MusicBrainz, Discogs, Cover Art Archive and LRCLIB, AccurateRip, and the search for AirPlay, OpenHome and Cast speakers.

## Links

- **Website:** `https://sonokeep.com`
- **Changelog:** `https://sonokeep.com/changelog`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **GitHub:** `https://github.com/yashashwi-s/sonokeep`
- **Contact:** `yashashwisinghania@gmail.com` / `https://yashashwi.me`
