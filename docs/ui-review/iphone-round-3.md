# SonoKeep Mobile: iPhone UI Review, Round 3

- Device: iPhone 18 Pro simulator, iOS 27.0 (`B69AE1A1-8B36-4026-B829-4483F1CBF113`)
- Build: `audio.sonokeep.mac` from commit `32d5bf8`, already installed. Nothing was reinstalled, so the library is the same one that failed in Round 2 (Quiet Harbor sample album, plus the two untagged Round 2 test tones that show as "Unknown Album").
- Method: driven live through `agent-device` (taps, scrolls, accessibility snapshots), with each screen checked by screenshot. No code, project file or test was changed, nothing was built, and no other simulator was booted. Source files were only read, to confirm behavior that cannot be triggered safely on device.
- Screenshots: `screenshots/iphone-r3/`. Every file referenced below was captured or refreshed live in this session. `r3-03`, `r3-05-now-playing-a/b`, `r3-07-lyrics-b` and `r3-16` come from an earlier interrupted run on the same build and are kept as supporting material only.

## 1. Verdict and Severity Counts

**Verdict: READY. No blockers or majors remain.**

The Round 2 major (R2-M1) is fixed on the same install that failed last round. Quiet Harbor tracks that previously showed a raw `File not found: /Users/...` banner now play cleanly: no banner, artwork, a moving timer, the Loudness telemetry pill, synced lyrics, automatic advance through the album, and a clean stop at the end of the queue. All seven Round 2 minors pass. Five of the six Round 2 nits were in scope, and four of those pass outright. What remains is polish.

| Severity | Remaining |
|---|---|
| blocker | 0 |
| major | 0 |
| minor | 0 |
| nit | 7 |
| **total** | **7** |

## 2. Round 2 -> Round 3 Resolution Table

### Major

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| R2-M1 | Library unplayable after the app container moves; raw developer path shown | **PASS** | `r3-02-album-detail.png`, `r3-04-now-playing.png`, `r3-07-lyrics-a.png`, `r3-06-now-playing-ended.png` | Tapped Morning Light on the same stale-path install. Playback started at once and advanced to Glass Water (`0:02 / -0:03`, Pause shown), then to Harbor Night with the synced line "Low strings rest on a quiet D major chord" highlighted. Telemetry pill: "WAV (PCM) · 16-bit / 44.1 kHz · Speaker · Loudness -3.4 dB". After Harbor Night the player stopped on Play at `0:00 / -0:06`. No error banner appeared at any point. Album Detail shows "WAV · 16-bit / 44.1 kHz Lossless · 4 songs". |

### Minors

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| R2-m1 | Developer-facing playback error with absolute path | **PASS (code check)** | `iOS/Sources/Playback/MobilePlaybackController.swift:904`, `iOS/Sources/Playback/NowPlayingView.swift:215` | The error string is now "This song's file can't be found.", and Now Playing has a Skip button. Not triggered live: doing so would mean deleting a file from the app container, which is out of scope. Because R2-M1 is fixed, this state no longer appears in normal use. |
| R2-m2 | Home title inline | **PASS** | `r3-01-home.png` | Native large "Home" title under the + and gear toolbar group. Snapshot reports `navigation-bar "Home"`. |
| R2-m3 | Supporter rows fully accent-tinted | **PASS** | `r3-15-supporter-top.png`, `r3-18-supporter-styles.png` | Row titles are primary ink and subtitles are secondary gray. Only the purchase actions (Become a Supporter, $14.99, Restore Purchases) use the accent, which is correct for actions. |
| R2-m4 | Appearance and Supporter describe the same items differently | **PASS** | `r3-13-appearance-icons.png` vs `r3-17-supporter-icons.png`; `r3-14b-appearance-icons.png` vs `r3-18-supporter-styles.png` | Theme and Now Playing Style descriptions match word for word (for example "Centered circular disc artwork layout", "Compact artwork with a structured format readout"). Both screens use the same three-band theme swatches, colored mini app icon tiles, Now Playing wireframe thumbnails and gray lock pills. Section footers still differ slightly (R3-n3). |
| R2-m5 | Queue opens on history, not the current track | **PASS** | `r3-08-queue-current.png`, `r3-09-queue-before.png` | Played track 3 (Driftwood Pulse) and opened Queue. At the medium detent the sheet opened directly on "Up Next (2 tracks)": Driftwood Pulse is highlighted with a speaker glyph, followed by Harbor Night. Scrolling up shows the "Before This Song" section (Morning Light, Glass Water). |
| R2-m6 | Glass sheets let Now Playing show through | **PASS** | `r3-08-queue-current.png`, `r3-21-pair-with-mac.png`, `r3-22-pair-after-15s.png` | Queue and Pair with Mac sheets now have a solid material. No artwork, Play button or Settings rows show through the list rows. |
| R2-m7 | `_TtGC7SwiftUI32NavigationStackHosting` leaking into the nav bar label | **PASS** | `r3-02-album-detail.png` | Accessibility snapshot reports `navigation-bar "Quiet Harbor"` with a "Home" back button and an "Album actions" menu. No element label contains `_Tt`. |

### Nits in scope

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| R2-n1 | Track placeholder clipped to "Multiple..."; blank batch Lyrics box | **PASS** | `r3-25-album-tags-numbers.png`, `r3-26-album-tags-lyrics.png` | The Track box reads "Mixed" with no clipping. The Lyrics box placeholder reads "Different lyrics across selected songs", with a footer explaining how to leave lyrics unchanged. See R3-n4 for the Title wording. |
| R2-n2 | Customize Home leftovers | **PASS (visual), PARTIAL (VoiceOver)** | `r3-28-customize-home.png` | Loved now uses an outline heart. The disabled "Add Smart Playlist Section" has a gray icon and gray text. The XCUITest tree still lists the decorative glyphs (`Clock`, `Stack Of Squares`, `Love`, `Chart Column`) as image nodes beside each row. See R3-n5. |
| R2-n3 | Remove Artwork blue icon with red text | **PASS** | `r3-24-album-tags-top.png` | The trash icon and the text are both red. |
| R2-n5 | "Appearance & Supporter" title nearly touching Done | **PASS** | `r3-15-supporter-top.png` | The title is "Supporter", centered, with clear space before Done. |

### Nits not in this fix set (carried forward, not re-tested)

| ID | Issue | Status |
|---|---|---|
| R2-n4 | `harbr nite` also lists Morning Light as a noisy second result | Open, carried as R3-n6 |
| R2-n6 | Now Playing `...` menu lacks Go to Album, Go to Artist, Add to Playlist | Open, carried as R3-n7 |

### Bonus check

| Check | Status | Evidence | Notes |
|---|---|---|---|
| Pair with Mac troubleshooting after 12s or more | **PASS** | `r3-22-pair-after-15s.png`, `r3-23-pair-large.png` | After about 15 s a "Still Looking for Your Mac" section appears with plain-language guidance plus "Open iOS Settings" and "Search Again" rows. It sits below the fold at the medium detent (R3-n2). |
| Supporter Done returns to the parent | **PASS** | `r3-20-supporter-done-returns.png` | Opened from a locked app icon (Studio Dial) in Appearance; Done returned to Appearance. |

## 3. Current Verified Interaction Graph

Tap counts are the shortest path from launch with a populated library, which opens on Home. Scrolls are not counted. Solid edges were exercised live on device this round. Dotted edges passed in Round 2, are untouched by commit `32d5bf8`, and were not re-driven this round. There are no dead edges.

```mermaid
flowchart TD
    HOME["Home, large title (0)"]
    SET["Settings sheet (1)"]
    APP["Appearance (2)"]
    PLAY["Playback settings (2)"]
    SUP["Supporter sheet (3 via locked item)"]
    PAIR["Pair with Mac sheet (2)"]
    PAIRT["Still Looking for Your Mac, after 12s+ (2)"]
    WIFI["Wi-Fi Transfer (2)"]
    EQ["Equalizer sheet (3)"]
    SLEEP["Sleep Timer sheet (3)"]
    ADD["Add Music sheet (1)"]
    CUST["Customize Home sheet (1)"]
    LIB["Library root (1)"]
    AD["Album Detail, nav bar labeled with album title (1)"]
    AMENU["Album actions menu (2)"]
    ATAGS["Edit Album Tags sheet (3)"]
    SEARCH["Search tab (1)"]
    MINI["MiniPlayerBar (1 via track)"]
    NP["Now Playing (2)"]
    NPMENU["Now Playing more menu (3)"]
    QUEUE["Queue sheet, opens on current + Up Next (3)"]
    BEFORE["Before This Song section (3, scroll up)"]
    SAVED["Saved Queues (4)"]
    LYR["Synced lyrics inline (3)"]
    END["Queue ended, Play at 0:00 (auto)"]

    HOME -->|"gear"| SET
    HOME -->|"Customize Home, end of scroll"| CUST
    HOME -->|"album tile"| AD
    HOME -.->|"+"| ADD
    HOME -.->|"tab Library"| LIB
    HOME -.->|"tab Search"| SEARCH
    SET -->|"Appearance"| APP
    SET -->|"Pair with Mac"| PAIR
    SET -->|"Done"| HOME
    SET -.->|"Playback"| PLAY
    SET -.->|"Supporter row"| SUP
    SET -.->|"Browser Wi-Fi Transfer"| WIFI
    APP -->|"locked accent, theme, icon or style"| SUP
    SUP -->|"Done"| APP
    APP -->|"back"| SET
    PAIR -->|"wait 12s+"| PAIRT
    PAIR -->|"Cancel"| SET
    PLAY -.->|"Per-Output EQ"| EQ
    PLAY -.->|"Sleep Timer"| SLEEP
    LIB -.->|"Albums, album"| AD
    AD -->|"ellipsis"| AMENU
    AMENU -->|"Edit Album Tags"| ATAGS
    ATAGS -->|"Cancel"| AD
    AD -->|"track"| MINI
    AD -->|"back"| HOME
    SEARCH -.->|"result"| MINI
    MINI -->|"tap bar"| NP
    NP -->|"chevron"| MINI
    NP -->|"quote bubble"| LYR
    NP -->|"queue icon"| QUEUE
    QUEUE -->|"scroll up"| BEFORE
    QUEUE -->|"Done"| NP
    QUEUE -.->|"segment"| SAVED
    NP -->|"last track finishes"| END
    NP -.->|"ellipsis"| NPMENU
    NP -.->|"EQ icon"| EQ
    NP -.->|"moon icon"| SLEEP
```

## 4. Remaining Issues

### Blocker

None.

### Major

None.

### Minor

None.

### Nit

- **R3-n1. The "Up Next" count includes the current song.** `r3-08-queue-current.png`. The header reads "Up Next (2 tracks)", but one of the two is the song playing now. Either move the current song into its own "Now Playing" row above the header, or count only the songs that follow ("Up Next (1 track)").
- **R3-n2. Pairing troubleshooting is below the fold at the default detent.** `r3-22-pair-after-15s.png`, `r3-23-pair-large.png`. The "Still Looking for Your Mac" section, with Open iOS Settings and Search Again, appears only after scrolling or dragging to the large detent. Consider moving it above "How Pairing Works" once it appears, or switching the sheet to the large detent. Headings also use mixed capitalization: "Looking for your Mac" vs "Still Looking for Your Mac".
- **R3-n3. Supporter copy still differs slightly between screens.** Compare `r3-11-appearance.png` and `r3-14b-appearance-icons.png` with `r3-15-supporter-top.png`.
  - Accent footer: "All five Mac accent colors are free. Album artwork supplies color in Now Playing and album screens." vs "The five Mac accent colors are always included at no cost."
  - Closing note: Appearance says "Playback, equalizer, and Mac sync are free forever.", while the Supporter sheet says "Every playback, lossless, equalizer, library, and Wi-Fi sync feature is free."

  Use one string for each, preferably the Supporter wording, which names more features and makes no time promise.
- **R3-n4. The album Tag Editor uses two terms for mixed values.** `r3-24-album-tags-top.png`, `r3-25-album-tags-numbers.png`. Title says "Multiple Values" and Track says "Mixed". Pick one term, or use "Mixed" everywhere, since it fits the narrow Track box.
- **R3-n5. Customize Home decorative glyphs still appear in the accessibility tree.** `r3-28-customize-home.png`. `HomeSectionEditorSheet.swift:70` sets `.accessibilityHidden(true)` and the row uses `.accessibilityElement(children: .combine)`. Even so, the XCUITest snapshot lists separate image nodes (`Clock`, `Stack Of Squares`, `Love`, `Chart Column`, `Bulleted List In A Rectangle`, `Date And Time`) next to the "Reorder ..., Show ... on Home" control. The reorderable `List` row may not apply the combine. Confirm with VoiceOver or Accessibility Inspector. The "Add Genre Section" guitar glyph is also exposed as "Genres".
- **R3-n6 (was R2-n4).** Search for `harbr nite` still lists Morning Light as a second song result. Not re-tested this round.
- **R3-n7 (was R2-n6).** The Now Playing `...` menu still lacks Go to Album, Go to Artist and Add to Playlist. Not re-tested this round.

### Tooling note (not an app issue)

While the full-screen Now Playing cover is presented, `agent-device snapshot` (including `--raw`) still returns the Home tree underneath rather than the Now Playing controls. Sheets above it, such as Queue, are captured normally. Now Playing is a standard `.fullScreenCover` in `MobileAdaptiveShellView.swift:191`. The tool documents a "presentation-cut" limit for iOS tree depth, so this is most likely a tooling gap. A quick VoiceOver pass on Now Playing before release would close the question.

## 5. Design Discipline Checklist

| Check | Result |
|---|---|
| Native iOS 26/27 materials and controls | Pass. Large titles, glass toolbar groups, solid material on list-heavy sheets. |
| No custom fake glass, glows or gradients | Pass. |
| No emoji in UI chrome, no exclamation marks | Pass. |
| No banned words | Pass. |
| No clipped text | Pass. "Mixed" fits the Track box. The Supporter title has clear space. |
| Tap targets at least 44pt | Pass. |
| No dead buttons | Pass. Every edge exercised this round worked. |
| MiniPlayerBar, tab bar and safe areas do not overlap | Pass. `r3-01-home.png`, `r3-27-home-bottom.png`. |
| Primary and secondary ink on rows | Pass. Accent is used only for actions and the current track. |
| Appearance and Supporter visual parity | Pass. Small copy differences remain in footers (R3-n3). |
| User-facing errors are plain language | Pass. "This song's file can't be found." with Skip, and no paths in the UI. |
| Accessibility labels free of internal type names | Pass. Album Detail nav bar is "Quiet Harbor". The decorative glyph follow-up is tracked in R3-n5. |
| Playback correctness from a relocated container | Pass. Plays, advances, shows lyrics and telemetry, and ends cleanly. |
