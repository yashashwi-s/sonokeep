# SonoKeep Mobile: iPhone UI Review, Round 2

- Device: iPhone 18 Pro simulator, iOS 27.0 (`B69AE1A1-8B36-4026-B829-4483F1CBF113`)
- Build: installed `audio.sonokeep.mac` 1.2.0 (the updated build). The library was already populated with the Quiet Harbor sample album from an earlier install.
- Method: driven by hand through `agent-device` (taps, scrolls, text entry), and every fixed screen was checked by screenshot. No code was changed, nothing was built, and no other simulator was booted.
- Screenshots: 38 PNGs in `screenshots/iphone-r2/`
- Test data note: the sample album could not play on this install (see R2-M1). To verify M3 and the telemetry pill, two 7-second test tones (`R2 Tone A`, `R2 Tone B`) were generated in a scratch folder and uploaded through the app's own Wi-Fi Transfer screen (`POST /upload`). They are now in the simulator library.

## 1. Verdict and Severity Counts

**Verdict: NOT READY. One new major remains. Every Round 1 blocker and major is fixed.**

All of B1 and M1 to M7 now pass on device. Sheet routing works from inside Settings, Appearance, Playback and Add Music, and nothing pops up after Settings closes. The changes went beyond the minimum. Now Playing has a proper transport row, search handles multi-word typos and has a Top Result, the Supporter sheet shows real previews, and the EQ, Tag Editor, Home, Albums, Songs and Smart Playlist screens all improved.

The remaining major is new to this round. It was hidden in Round 1 because that session started from a fresh install. The library stores absolute file paths into the app's data container. After a reinstall the container path changes, and every sample track then fails with a raw `File not found: /Users/.../CoreSimulator/...` banner. On a real iPhone the same thing will happen after a reinstall or a restore to a new device.

| Severity | Remaining |
|---|---|
| blocker | 0 |
| major | 1 |
| minor | 7 |
| nit | 6 |
| **total** | **14** |

## 2. Round 1 -> Round 2 Resolution Table

### Blocker and majors

| ID | Round 1 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| B1 | Root sheet actions dead inside Settings, Appearance, Playback, Add Music; queued sheet pops up later | **PASS** | `r2-01-supporter.png`, `r2-19-appearance-locked-tap.png`, `r2-02-eq-from-settings.png`, `r2-03-sleep-from-settings.png`, `r2-04-pair-from-settings.png`, `r2-05-wifi-from-settings.png`, `r2-23-add-music-sync-mac.png`, `r2-21-after-settings-close.png` | All of these open on top of the parent sheet and close back to it: Supporter, a locked accent (Cobalt), a locked icon (Studio Dial), Per-Output EQ, Sleep Timer, Pair with Mac, Wi-Fi Transfer, and Add Music "Sync from your Mac". Closing Settings with Done returned to Home with no stray sheet after 3 s. |
| M1 | Invalid SF Symbol `list.bullet.rectangle.stack` | **PASS** | `r2-07-now-playing.png`, `r2-09-saved-queues.png`, `r2-14-customize-home.png` | Queue icon visible in the Now Playing bottom row, Saved Queues empty state and Customize Home. |
| M2 | No Shuffle; Sleep Timer and Queue duplicated | **PASS** | `r2-07-now-playing.png`, `r2-07b-now-playing-menu.png` | Transport: Shuffle, Previous, Play/Pause, Next, Repeat. Bottom row: Lyrics, AirPlay, EQ, Sleep Timer, Queue, each once. Top right `...` menu has Edit Tags and Love. |
| M3 | Stuck on Pause at `0:06 / -0:00` after queue ends | **PASS** | `r2-25-now-playing-ended.png`, `r2-07-now-playing.png` | After the last test tone ended, Now Playing showed Play at `0:00 / -0:07` and the mini player showed Play. Tapping Play restarted the track (Pause shown, progress moving). |
| M4 | Two-word typos fail; unrelated lyric snippet | **PASS** | `r2-10-search-harbr-nite.png` | `harbr nite`: Top Result is Harbor Night. The Lyrics row quotes the matching line ("Four slow chords open the quiet harbor"), not line 1. |
| M5 | Supporter: no Done, title overlaps, no previews | **PASS** | `r2-01-supporter.png`, `r2-11-supporter-scrolled.png`, `r2-11b-supporter-icons.png` | Trailing Done. The title bar has a solid scroll-edge background. Theme swatches, mini app icon tiles, Now Playing layout thumbnails, and a "Supporter" lock pill on each locked row. See R2-m3 for the remaining tint issue. |
| M6 | Tag Editor Track and Disc unlabeled | **PASS** | `r2-12b-tag-editor-numbers.png`, `r2-12d-album-tag-editor-numbers.png` | "Track [1] of [4]" and "Disc [1] of [1]" under a "Track & Disc" header. |
| M7 | EQ sliders look active while EQ is off | **PASS** | `r2-02-eq-from-settings.png`, `r2-02b-eq-bottom.png` | Preset, Preamp and all 10 bands are dimmed and disabled while "Enable Equalizer for Speaker" is off. |

### Minors

| ID | Round 1 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| m1 | Home header inline and crowded | **FAIL (partial)** | `r2-13-home.png`, `r2-13b-home-bottom.png` | The toolbar is down to + and gear, and Customize Home moved to the bottom. The title is still inline, not large. See R2-m2. |
| m2 | Redundant and empty Home sections | **PASS** | `r2-13-home.png` | Albums (duplicate) and empty sections are hidden. Shuffle Library and Customize Home sit at the end of the scroll. |
| m3 | Customize Home rows | **PASS** | `r2-14-customize-home.png` | No red remove buttons. Full "This Time Last Year". Footer explains the disabled Smart Playlist row. Leftovers are in nit R2-n2. |
| m4 | Albums chips and truncation | **PASS** | `r2-15-albums.png` | "Full Albums" chip. Artist and year on separate lines. The chip row bleeds off the right edge, which reads as scrollable. |
| m5 | Album Detail hairlines; Songs row actions; playing indicator | **PASS** | `r2-06-album-detail.png`, `r2-16-songs.png` | No stray header hairlines. A speaker glyph marks the active row in both lists, and Songs rows have `...` menus. |
| m6 | Smart Playlist rule rows | **PASS** | `r2-17-smart-playlist.png` | Field and Condition menus sit side by side on one row. Toggles read "Include whole albums" and "Only songs stored on this device". |
| m7 | Queue title, double Save, history mixed into Up Next | **PASS** | `r2-08-queue.png`, `r2-08b-queue-playing.png`, `r2-08c-queue-current.png` | Fixed "Queue" title, one toolbar Save, and separate "Played Earlier" and "Up Next" sections. See R2-m5 for the new scroll position issue. |
| m8 | EQ route shown 3 times; headphone rows on Speaker; "parametric" copy | **PASS** | `r2-02-eq-from-settings.png`, `r2-02b-eq-bottom.png`, `r2-20-playback-settings.png` | One Output Route row. No Headphone Compensation or Crossfeed on Speaker. Playback settings now says "10-band equalizer". |
| m9 | Unlabeled gain in telemetry pill | **PASS** | `r2-25-now-playing-ended.png` | "WAV (PCM) · 16-bit / 44.1 kHz · Speaker · Loudness -4.0 dB", single separators. |
| m10 | Sleep Timer subtitles in accent blue | **PASS** | `r2-03-sleep-from-settings.png` | Subtitles are secondary gray. |
| m11 | Wi-Fi Copy Address icon missing, text off-center | **PASS** | `r2-05-wifi-from-settings.png` | `doc.on.doc` icon visible and the label is centered. Idle-timer behavior cannot be checked visually. |
| m12 | Import entry points repeated | **PASS** | `r2-00-settings.png`, `r2-22-add-music.png` | Settings has one Add Music row plus Rescan and Browser Wi-Fi Transfer. Add Music no longer offers the sample album once imported. |
| m13 | Settings contents | **PASS** | `r2-00-settings.png`, `r2-00b-settings-about.png` | Sync toggles hidden while "Not paired". "Optional" trailing value. Wi-Fi row has a chevron. About has Star on GitHub, Privacy Policy and Version. |
| m14 | Pairing sheet has no recovery path | **PASS (partial check)** | `r2-04-pair-from-settings.png` | Medium detent with a "How Pairing Works" section. The 15-second troubleshooting state was not observed. |
| m15 | No Top Result | **PASS** | `r2-10b-search-quiet-harbr.png` | `quiet harbr`: the Quiet Harbor album is the Top Result. |
| m16 | Artwork buttons under 44pt | **PASS** | `r2-12-tag-editor.png` | Choose from Photos, Choose from Files and Remove Artwork are full-height list rows. |

### Nits checked

| ID | Round 1 issue | Status | Evidence |
|---|---|---|---|
| n1 | "Multiple Values" vs "Mixed" | **PASS** | `r2-12d-album-tag-editor-numbers.png` (Title and Track both use "Multiple Values") |
| n3 | VoiceOver "1 items" | **PASS** | Library accessibility labels read "Albums, 1 item", "Songs, 4 items" |
| n7 | Done in leading slot | **PASS** | `r2-00-settings.png`, `r2-22-add-music.png` (trailing Done) |
| n9 | "Levelling" spelling | **PASS** | `r2-20-playback-settings.png` ("Loudness Leveling") |
| n11 | Pause glyph on the current Queue row | **PASS** | `r2-08-queue.png` (static speaker while paused) |
| n12 | Technical style exclusivity | **PASS** | `r2-25-now-playing-ended.png` (the free Standard pill shows format, bit depth, rate, route and loudness) |

## 3. Updated Interaction Graph

Tap counts are the shortest path from launch with a populated library, which opens on Home. Scrolls are not counted. All edges were exercised on device this round, and there are no dead edges.

```mermaid
flowchart TD
    HOME["Home (0)"]
    SET["Settings sheet (1)"]
    APP["Appearance (2)"]
    PLAY["Playback settings (2)"]
    STOR["Storage and Privacy (2)"]
    SUP["Supporter sheet (2)"]
    PAIR["Pair with Mac sheet (2)"]
    WIFI["Wi-Fi Transfer (2)"]
    EQ["Equalizer sheet (3 via Settings, 3 via Now Playing)"]
    SLEEP["Sleep Timer sheet (3)"]
    ADD["Add Music sheet (1)"]
    FILES["System file importer (2)"]
    CUST["Customize Home sheet (1)"]
    LIB["Library root (1)"]
    ALB["Albums grid (2)"]
    AD["Album Detail (1 via Home tile, 3 via Library)"]
    AMENU["Album actions menu (2)"]
    ATAGS["Edit Album Tags sheet (3)"]
    SONGS["Songs (2)"]
    PL["Playlists (2)"]
    SMART["New Smart Playlist sheet (3)"]
    SEARCH["Search tab (1)"]
    MINI["MiniPlayerBar (1 via Home song row)"]
    NP["Now Playing (2)"]
    NPMENU["Now Playing more menu (3)"]
    TAGS["Edit Tags sheet (4)"]
    QUEUE["Queue sheet: Up Next (3)"]
    SAVED["Queue sheet: Saved Queues (4)"]
    LYR["Lyrics inline (3)"]

    HOME -->|"gear"| SET
    HOME -->|"+"| ADD
    HOME -->|"Customize Home, end of scroll"| CUST
    HOME -->|"album tile"| AD
    HOME -->|"song row"| MINI
    HOME -->|"tab Library"| LIB
    HOME -->|"tab Search"| SEARCH
    SET -->|"Appearance"| APP
    SET -->|"Playback"| PLAY
    SET -->|"Storage and Privacy"| STOR
    SET -->|"SonoKeep Supporter"| SUP
    SET -->|"Pair with Mac"| PAIR
    SET -->|"Browser Wi-Fi Transfer"| WIFI
    SET -->|"Add Music"| ADD
    SET -->|"Done, no stray sheet"| HOME
    APP -->|"locked accent, icon, theme or style"| SUP
    SUP -->|"Done"| SET
    PLAY -->|"Per-Output EQ"| EQ
    PLAY -->|"Sleep Timer"| SLEEP
    PAIR -->|"Cancel"| SET
    WIFI -->|"Done"| SET
    ADD -->|"Sync from your Mac"| PAIR
    ADD -->|"Transfer from Web Browser"| WIFI
    ADD -->|"Import Audio Files or Folder rows"| FILES
    LIB -->|"Albums"| ALB
    LIB -->|"Songs"| SONGS
    LIB -->|"Playlists"| PL
    ALB -->|"album"| AD
    AD -->|"ellipsis"| AMENU
    AMENU -->|"Edit Album Tags"| ATAGS
    AD -->|"track or Play"| MINI
    SONGS -->|"track or Play"| MINI
    PL -->|"New Smart Playlist"| SMART
    SEARCH -->|"result"| MINI
    MINI -->|"tap bar"| NP
    NP -->|"chevron"| MINI
    NP -->|"ellipsis"| NPMENU
    NPMENU -->|"Edit Tags"| TAGS
    NP -->|"queue icon"| QUEUE
    QUEUE -->|"segment"| SAVED
    NP -->|"EQ icon"| EQ
    NP -->|"moon icon"| SLEEP
    NP -->|"quote bubble"| LYR
```

## 4. Remaining Issues

### Blocker

None.

### Major

**R2-M1. The whole library becomes unplayable after the app container moves, and the error shows a raw developer path**
- Where: Now Playing, Queue, and any track tap. Screenshots: `r2-07a-now-playing-initial.png`, `r2-08-queue.png`.
- What happened: tapping any Quiet Harbor track did not play. Now Playing showed "File not found: /Users/yashashwisinghania/Library/Developer/CoreSimulator/Devices/B6..." and stayed on Play at `0:00`.
- Cause, confirmed read-only on disk:
  - The audio files exist in the current container (`.../Application/B7549DF9-.../Library/Application Support/SonoKeepMobile/Music/Sample Music/...`).
  - The `tracks.file_path` rows in `sonokeep-mobile.sqlite` point at an older container (`.../Application/A3932793-...`).
  - A relative path (`Sample Music/SonoKeep Studio Ensemble - Quiet Harbor/01 Morning Light.wav`) is also stored, but playback resolves the stale absolute one.
  - `LibraryDatabase.updateTrackPathsForDirectoryRename` (`Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:1915`) exists but has no callers under `iOS/Sources`.
- Why it matters on real devices: the data container path changes on delete-and-reinstall, on restore from backup to a new iPhone, and (per Apple's guidance) can change across updates. Every copied-in song would show this error.
- Expected fix:
  - Resolve copied tracks from `relative_path` against `MobileAppGroup.musicDirectoryURL` at load or play time.
  - Or, on launch, detect that the stored music root prefix differs from the current one and rewrite paths once.
  - Add a test that relocates the music root and plays a track.

### Minor

**R2-m1. Playback error banner is developer-facing.** `r2-07a-now-playing-initial.png`. It shows "File not found:" plus a full absolute path that includes the macOS username, truncated mid-path. Use plain copy such as "This song's file can't be found" with actions (Skip, Remove from Library), and log the path instead of displaying it. The queue also did not skip ahead to the next track after the failure.

**R2-m2. Home title is still inline.** `r2-13-home.png`. Library, Albums, Songs and Settings use large titles; Home still uses a small centered title. Use `.navigationBarTitleDisplayMode(.large)` on Home (Round 1 m1, remaining part).

**R2-m3. Supporter rows are fully accent-tinted.** `r2-11-supporter-scrolled.png`, `r2-11b-supporter-icons.png`. Every row title and subtitle (Accents, Themes, App Icon, Now Playing Style) is drawn in accent blue because the rows are default-styled Buttons. The light-blue subtitles and the light-blue "Supporter" text on a gray pill are low contrast. Use `.buttonStyle(.plain)` or set the title to `.primary` and the subtitle to `.secondary`, as Appearance already does (`r2-18-appearance.png`).

**R2-m4. Appearance and Supporter describe the same items differently.** Compare `r2-18-appearance.png` with `r2-11b-supporter-icons.png`:
- Descriptions differ. Standard is "Balanced square artwork and controls" vs "Clean cover art with playback and format details". Turntable is "Circular disc artwork framing" vs "Centered circular disc layout".
- Lock treatment differs: trailing "Supporter" plus a lock outline vs a lock pill.
- Appearance uses gray glyph tiles for app icons, while Supporter uses colored mini icons.

Use one shared row component and one string table for both screens, or merge the screens (Round 1 S2).

**R2-m5. Queue opens on history, not on the current track.** `r2-08b-queue-playing.png`, `r2-08c-queue-current.png`.
- At the medium detent the sheet shows only "Played Earlier", and the current track and Up Next are off screen.
- "Played Earlier" also lists four sample tracks that never played; they were only before the start track in the Songs order.

Scroll to the current row when the sheet appears. Either label the section "Before This Song" or list only tracks that actually played.

**R2-m6. Glass sheets at the medium detent let Now Playing show through list rows.** `r2-08-queue.png`, `r2-09-saved-queues.png`, `r2-04-pair-from-settings.png`. A blurred dark Play button sits behind the "Driftwood Pulse" row and the Saved Queues empty-state text. Blurred Settings rows show behind the pairing cards. Use `.presentationBackground(.regularMaterial)` or a thicker material for list-heavy sheets (same pattern as Round 1 m10).

**R2-m7. Internal SwiftUI type names leak into navigation bar accessibility labels.** Album Detail's navigation bar is labeled `_TtGC7SwiftUI32NavigationStackHosting`, and with Now Playing open it is `_TtGC7SwiftUI29PresentationHosting`. VoiceOver can land on and read these. Give Album Detail an explicit `.navigationTitle(album.title)` with `.toolbarTitleDisplayMode(.inline)` and a hidden title view, or set an accessibility label on the bar.

### Nit

- **R2-n1.** In the album Tag Editor, the Track field clips its placeholder to "Multiple..." (`r2-12d-album-tag-editor-numbers.png`). The 4-song Lyrics box is blank with no hint that the songs have different lyrics.
- **R2-n2.** Customize Home leftovers (`r2-14-customize-home.png`):
  - The disabled "Add Smart Playlist Section" still pairs a blue icon with black text.
  - Decorative icons are still exposed to VoiceOver ("Clock", "Stack Of Squares").
  - Loved uses a filled heart while the other icons are outlines.
- **R2-n3.** Remove Artwork pairs a blue trash icon with red text (`r2-12-tag-editor.png`), the same mismatch as Round 1 n4.
- **R2-n4.** `harbr nite` also lists Morning Light under Songs (`r2-10-search-harbr-nite.png`), apparently matching "nite" to "Light" plus the album name. The ranking is right, but the second result is noise.
- **R2-n5.** The inline title "Appearance & Supporter" nearly touches the Done button on a 6.3-inch screen (`r2-01-supporter.png`). It will likely collide on smaller iPhones or at larger Dynamic Type sizes. "Supporter" alone would fit.
- **R2-n6.** The Now Playing `...` menu has only Edit Tags and Love (`r2-07b-now-playing-menu.png`). Go to Album, Go to Artist and Add to Playlist (Round 1 S5) are still missing.

## Design Discipline Checklist

| Check | Result |
|---|---|
| Native iOS 26/27 materials and controls | Pass. |
| No custom fake glass, glows or gradients | Pass. |
| No emoji in UI chrome, no exclamation marks | Pass. |
| No banned words | Pass. |
| No clipped text | Mostly pass. "Multiple..." in the Track field (R2-n1). |
| Tap targets at least 44pt | Pass. Tag Editor artwork rows and Smart Playlist pickers fixed. |
| No dead buttons | **Pass.** Every Round 1 dead edge now works. |
| MiniPlayerBar, tab bar and safe areas do not overlap | Pass. The tab bar minimizes on scroll and the end-of-scroll Home buttons stay reachable. |
| User-facing errors are plain language | **Fail.** Raw file path banner (R2-M1, R2-m1). |
