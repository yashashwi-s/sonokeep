# SonoKeep Mobile: iPad UI Review, Round 2

- Device: iPad Air 11-inch (M4) simulator, iOS 27.0 (`EE9C8D3F-C6BC-41AC-BE61-D9E9ED756AD1`)
- Build: `audio.sonokeep.mac` from commit `32d5bf8`, installed on top of the Round 1 iPad install. Nothing was reinstalled, so the Quiet Harbor sample album from Round 1 was still in the library. Opening it exercised the container path healing (R2-M1).
- Method: driven live through `agent-device` (taps, swipes, text entry, orientation changes, accessibility snapshots) and checked by screenshot in portrait, landscape-left and landscape-right. No code, project file or test was changed, nothing was built, and no other simulator was booted. Source files were only read, to confirm behavior that cannot be triggered on this device (Esc shortcut, sheets that only appear once a Mac is paired) and to point at likely causes.
- Screenshots: `screenshots/ipad-r2/` (portrait 1640x2360 px, landscape 2360x1640 px, both at 2x).
- Environment notes:
  - The app relaunched into the Now Playing window scene left over from Round 1 (`01-now-playing-window-show-library.png`). The first tap on its "Show Library" button coincided with a `backboardd` abort in the simulator (a system process, crash report `backboardd-2026-12-10-023752.ips`), which took the app down. After relaunch the same button opened the library window normally. This is treated as a simulator fault, not an app bug.
  - While the hidden Now Playing window scene stays alive, XCUITest exposes its controls next to the active window's, so label selectors such as "Play" or "Sleep timer" match twice. Taps in this review used fresh refs or coordinates. VoiceOver only reads the foreground scene, so this is not reported as an app issue.

## 1. Verdict and Severity Counts

**Verdict: NOT READY. One blocker and one major remain.**

Most of Round 1 is fixed and the fixes hold up live. The container relocation fix (R2-M1) works on the stale Round 1 install. EQ and Sleep now open on top of Now Playing and close back to it cleanly. Now Playing has Done, Shuffle, Repeat, a working Love heart, a clean single-picker side panel, and a correct reset to Play at `0:00` when the queue ends. Library screens are genuinely iPad layouts. Playback no longer rebuilds the main menu ten times a second.

Two things still block sign-off:

1. **B1 is not fixed.** The dock and the toolbar Open Now Playing button still vanish on every pushed screen (Album Detail, Artist Detail, Appearance, Playback, Storage and Privacy, Wi-Fi Transfer). Starting an album from Album Detail still gives no visible sign that anything is playing.
2. **Opening Now Playing in landscape lays it out at about 60% of the sheet's height** (Round 1 m10, now escalated). A flat grey band fills the bottom of the sheet, and the left column is clipped, so Speaker, EQ and Sleep are only reachable by scrolling inside that column.

| Severity | Remaining |
|---|---|
| blocker | 1 |
| major | 1 |
| minor | 2 |
| nit | 5 |
| **total** | **9** |

## 2. Round 1 -> Round 2 Resolution Table

### Container relocation (carried from the iPhone review)

| ID | Issue | Status | Evidence | Notes |
|---|---|---|---|---|
| R2-M1 | Library unplayable after the app container moves | **PASS** | `04-album-detail-playing-no-dock.png`, `14-now-playing-sheet-portrait-ended.png`, `20-lyrics-panel-playing.png` | Tapped Morning Light on the stale Round 1 install. It played straight through Glass Water, Driftwood Pulse and Harbor Night (play counts rose from 26 to 30). No `File not found` banner at any point. Artwork renders. The timer advanced (`0:02 / -0:03`). The telemetry pill reads "WAV (PCM) · 16-bit / 44.1 kHz · Speaker · Loudness -3.4 dB". Synced lyrics highlight line by line. |

### Blockers

| ID | Round 1 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| B1 | Dock and Open Now Playing disappear on pushed screens | **FAIL** | `04`, `06`, `08`, `10`, `11`, `12`, `13`, `30` (no dock) vs `05`, `07`, `09`, `31`, `32`, `33` (root screens with dock) | The dock now has Lyrics, Queue and a progress hairline in portrait, and it shows on every root destination. It is still missing on every pushed screen: Album Detail, Artist Detail, Settings > Appearance, Settings > Playback, Settings > Storage and Privacy, and Add Music > Wi-Fi Transfer. The toolbar Open Now Playing button also drops off on each push. `12-b1-storage-push-covers-dock.png` is a frame captured mid-push: the new page slides in over the dock itself. That suggests the push replaces the whole detail column, not only the inner `NavigationStack`. See section 4. |
| B2 | EQ and Sleep dead inside Now Playing, then fire after dismissal | **PASS** | `15-b2-eq-over-now-playing.png`, `17-b2-back-to-now-playing-after-eq.png`, `18-b2-sleep-over-now-playing.png`, `25-b2-after-dismiss-no-stray-sheet.png` | EQ opens as a page sheet on top of Now Playing. With EQ off, Preset, Preamp and all ten bands are dimmed and disabled, and the bands sit in a 2-column grid. Done returns to Now Playing. Sleep opens as a form sheet over Now Playing, and Done returns to it. After closing Now Playing with Done, no stray sheet appeared over Settings. |

### Majors

| ID | Round 1 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| M1 | Now Playing sheet has no close control | **PASS** | `14-now-playing-sheet-portrait-ended.png`, `01-now-playing-window-show-library.png` | A "Done" button with a chevron sits at the leading edge of the header, and it dismisses the sheet. Esc is bound with `.keyboardShortcut(.cancelAction)` (`iPad/IPadNowPlayingSplitView.swift:294`, code check only, because the simulator had no hardware keyboard attached). The separate Now Playing window has a "Show Library" button, which opened the library window (`02-home-portrait.png`). |
| M2 | Right panel embeds the iPhone queue sheet | **PASS** | `14`, `19-m2-saved-queues-panel.png`, `20-lyrics-panel-playing.png` | One segmented control (Up Next, Saved Queues, Lyrics). Up Next shows "4 tracks in queue" with Save Queue and Reorder. Saved Queues shows "0 saved" with a single "Save Current Queue". There is no nested navigation bar, no second picker and no stray Done. |
| M3 | No Shuffle or Repeat | **PASS** | `24-m3-shuffle-repeat-on.png`, `35-landscape-home-dock.png`, `36-m6-search-landscape.png` | The sheet transport reads Shuffle, Previous, Play, Next, Repeat. Shuffle toggles on and off (accent tint, "Shuffle on" [selected]). Repeat cycles off, queue, one song. The landscape dock carries the same Shuffle and Repeat buttons, and they share state with the sheet. |
| M4 | Play state stuck on Pause after the queue ends | **PASS** | `21-m4-queue-end-reset.png`, `14`, `42-landscape-now-playing-reopened.png` | After Harbor Night (the last track) finished, the transport reset to Play at `0:00 / -0:06` in portrait and in landscape. Tapping Play restarted playback (`0:02 / -0:03`, Pause shown, lyric highlight moving). The row indicator agrees with the transport: an animated waveform while playing (`45-portrait-dock-progress-hairline.png`, `04`) and a static speaker glyph when stopped (`06`, `14`). |
| M5 | Love heart does not reflect loved state | **PASS** | `22-m5-unloved.png`, `23-m5-loved-again.png` | Tapping the heart switched it to an outline at once ("Love track"). Tapping again filled it ("Remove love"). The hidden Now Playing window updated in the same step, and Album Detail and Songs show the heart on Harbor Night. |
| M6 | Library content is stretched phone layouts | **PASS** | `03-album-detail-portrait.png`, `07-artists-grid-sidebar-dock.png`, `08-b1-artist-detail-no-dock.png`, `31`, `37-m6-songs-table-landscape.png`, `32-m6-genres.png`, `33-m6-composers.png`, `34-m6-search-results-portrait.png`, `36` | Songs is a native `Table` with sortable Title, Artist, Album and Time headers. Album Detail has the side-by-side header (about 240 pt artwork, title, metadata, Play and Shuffle), with no stray hairline. Artists is a grid of circular tiles. Artist Detail has Play All and Shuffle inline, plus an album tile grid. Genres and Composers are 2-column tile grids. Search shows Top Result, Songs, Albums and Lyrics in two columns. See N-m1 for Songs column widths in portrait. |
| M7 | Whole app re-renders at the playback tick rate | **PASS** | System log sample while playing | During 5 s of playback the system log showed 3 main menu update bursts, at play start and at a state change. Round 1 showed one roughly every 100 ms (about 50 in 5 s). Accessibility snapshots returned in about 0.5 s during playback, and the UI test runner never hit a main thread timeout. |
| M8 | Invalid SF Symbol renders blank | **PASS** | `19-m2-saved-queues-panel.png`, `50-m8-customize-home.png`, `45` | The Saved Queues empty state shows its list icon. Customize Home shows an icon on every row, including Saved Queues. Dock, toolbar (waveform, window options, sort) and sidebar icons all render. |
| M9 | Sheet dismissals and Supporter/Appearance parity | **PASS** | `26-m9-supporter-sheet.png`, `27-m9-supporter-locked-items.png`, `10-b1-appearance-no-dock.png`, `09-settings-portrait-dock.png`, `30-b1-wifi-transfer-pushed.png` | The Supporter sheet has a centered "Supporter" title and a Done button with clear space between them. Row titles use primary ink and subtitles secondary grey. Locked accents and themes show full color swatches with grey "Supporter" lock pills, matching Appearance word for word. Settings > About has "Star on GitHub" and "Privacy Policy". Unpaired Mac Sync shows a single "Pair with Mac / Not paired" row. The sidebar reads "Add Music". Root titles are large. Wi-Fi Transfer now centers Copy Address with its icon. The Wi-Fi Transfer sheet Done (`Import/WiFiBrowserTransferView.swift:136`) and the Sync Scope Cancel and Save (`Sync/MobileSyncScopeEditorView.swift:50`, `:56`) are code checks only: on iPad, Wi-Fi Transfer is now only reachable as a pushed page, and Sync Scope only appears once a Mac is paired. |

### Minors

| ID | Round 1 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| m1 | Home wastes width and repeats content | PASS | `02-home-portrait.png` | Albums no longer mirrors Recently Added, and empty sections stay hidden. |
| m2 | Album Detail hairline | PASS | `03` | No partial hairline under the toolbar. |
| m3 | Titles switch between inline and large | PASS | `02`, `07`, `09`, `31` | Root destinations use large titles before and after playback. |
| m4 | Tag Editor title and height | Not re-tested | | Out of this checklist. |
| m5 | Smart Playlist rule rows | Not re-tested | | Out of this checklist. |
| m6 | Customize Home rows | PASS | `50` | Remove buttons are gone (toggle and drag remain). A footer explains that empty sections stay hidden. The disabled "Add Smart Playlist Section" is grey. |
| m7 | Mac Sync toolbar "+" duplicate | PASS | `47-mac-sync.png` | The toolbar "+" is gone while unpaired. |
| m8 | Settings repeats sidebar items | PASS | `09` | Import from Files, the duplicate Pair with Mac and Browser Wi-Fi Transfer rows are gone. Settings is still one column, which is acceptable now that it has 9 rows. |
| m9 | Copy Address off-center | PASS | `30` | The icon renders and the label is centered. |
| m10 | Landscape Now Playing two-toned, small artwork | **FAIL, escalated** | `39`, `40`, `41`, `42` | Now N-M1 (major). |
| m11 | Secondary controls inconsistent | PASS | `14` | AirPlay is a labelled "Speaker" pill like EQ and Sleep. The gain is labelled "Loudness -3.4 dB". |
| m12 | Lyrics use phone-sized type | PASS | `20` | The active line is bold, and the type is larger with more spacing. |
| m13 | Portrait dock thinner than landscape | PASS | `45-portrait-dock-progress-hairline.png` | The portrait dock now has Previous, Play, Next, Lyrics, Queue and a 2 pt accent progress hairline. |
| m14 | EQ sheet is a phone layout | PASS | `15` | Page sheet, 2-column band grid, bands disabled while EQ is off. |
| m15 | Search does not use the width | PASS | `34`, `36` | Two columns with a Top Result. |

### Nits

| ID | Round 1 issue | Status | Evidence |
|---|---|---|---|
| n1 | Import naming | PASS | `07`: the sidebar says "Add Music". "Add Sample Lossless Album" is no longer offered after import (`29-add-music.png`). |
| n2 | Album tile truncation | Not re-tested | |
| n3 | Duplicate setting names | PASS | `10`: the theme is now "Graphite Dark". |
| n4 | Window menu label wraps; window has no way back | PASS | `49-window-options-menu.png` ("Now Playing Window" on one line), `01` ("Show Library"). |
| n5 | Empty space in Pair with Mac sheet | PASS | `48-pair-with-mac-sheet.png`: solid material, plus a "How Pairing Works" section. |
| n6 | Supporter tint lags chosen accent | Not re-tested | Accent changes were avoided so the build's state was not altered. |

## 3. Current Verified Interaction Graph

Tap counts are from a launch into the library window in portrait with the sidebar hidden (the state the app opened in), so every sidebar destination costs 2 taps: Show Sidebar, then the row. Edges marked FAIL are where the dock is lost.

```mermaid
flowchart TD
    L["Launch: Home, sidebar hidden (0)"]
    W["Restored Now Playing window (0)"]
    SB["Sidebar shown (1)"]
    AL["Albums grid (2)"]
    AD["Album Detail, side-by-side header (3), FAIL: no dock"]
    AR["Artists grid (2)"]
    ARD["Artist Detail, album grid (3), FAIL: no dock"]
    SO["Songs Table (2)"]
    GE["Genres grid (2)"]
    CO["Composers grid (2)"]
    SE["Search (2)"]
    SER["Search results, 2 columns (2 + typing)"]
    MS["Mac Sync (2)"]
    PM["Pair with Mac sheet (3)"]
    AM["Add Music (2)"]
    WT["Wi-Fi Transfer, pushed (3), FAIL: no dock"]
    ST["Settings (2)"]
    AP["Appearance (3), FAIL: no dock"]
    PB["Playback (3), FAIL: no dock"]
    SP["Storage and Privacy (3), FAIL: no dock"]
    SU["Supporter sheet (3)"]
    CH["Customize Home sheet (1)"]
    WO["Window options menu (1)"]
    DK["Dock on root screens (visible once a track is loaded)"]
    NP["Now Playing sheet: Up Next (1 from dock or toolbar)"]
    NPS["Saved Queues panel (2)"]
    NPL["Lyrics panel (2, or 1 via dock Lyrics)"]
    EQ["Equalizer sheet over Now Playing (2)"]
    SL["Sleep Timer sheet over Now Playing (2)"]
    NPW["Now Playing window (2)"]
    NPLS["Landscape Now Playing (rotate + 1), N-M1: clipped"]

    W -->|"Show Library"| L
    L -->|"Show Sidebar"| SB
    SB -->|"Albums"| AL
    AL -->|"album tile"| AD
    L -->|"Recently Added tile"| AD
    SB -->|"Artists"| AR
    AR -->|"artist tile"| ARD
    ARD -->|"album tile"| AD
    SB -->|"Songs"| SO
    SB -->|"Genres"| GE
    SB -->|"Composers"| CO
    SB -->|"Search"| SE
    SE -->|"type harbr"| SER
    SB -->|"Mac Sync"| MS
    MS -->|"Pair with Mac"| PM
    PM -->|"Cancel"| MS
    SB -->|"Add Music"| AM
    AM -->|"Transfer from Web Browser"| WT
    SB -->|"Settings"| ST
    ST -->|"Appearance"| AP
    ST -->|"Playback"| PB
    ST -->|"Storage and Privacy"| SP
    ST -->|"SonoKeep Supporter"| SU
    SU -->|"Done"| ST
    L -->|"Customize Home"| CH
    CH -->|"Cancel or Done"| L
    L -->|"Window options"| WO
    WO -->|"Now Playing Window"| NPW
    NPW -->|"Show Library"| L
    DK -->|"tap dock"| NP
    DK -->|"dock Lyrics"| NPL
    DK -->|"dock Queue"| NP
    L -->|"Open Now Playing (toolbar)"| NP
    NP -->|"Saved Queues"| NPS
    NP -->|"Lyrics"| NPL
    NP -->|"EQ"| EQ
    EQ -->|"Done"| NP
    NP -->|"Sleep"| SL
    SL -->|"Done"| NP
    NP -->|"Open in Window"| NPW
    NP -->|"Done or Esc"| DK
    DK -->|"rotate landscape, tap dock"| NPLS
    NPLS -->|"Done"| DK
```

## 4. Remaining Issues

### Blocker

**B1 (still open). The dock and Open Now Playing disappear on every pushed screen** `[iPad-specific]`
- Where: Album Detail (`04-album-detail-playing-no-dock.png`, `06-b1-album-detail-no-dock-track-loaded.png`), Artist Detail (`08`), Appearance (`10`), Playback (`11`), Storage and Privacy (`13`), Wi-Fi Transfer (`30`). For comparison, the root screens all show the dock (`05`, `07`, `09`, `31`, `32`, `33`).
- What happens:
  - From Home > Quiet Harbor, tapping Morning Light played the whole album (play counts rose by 4), but Album Detail showed no dock, no toolbar Now Playing button, and no way to pause without going back. Only the row highlight moved.
  - Going back to Home brought the dock and the toolbar button back at once (`05`).
  - Pushing any detail page with a track already loaded removes them again.
- Likely cause: the fix moved `IPadMiniPlayerDockBar` out of the stack's `.safeAreaInset` and into a `VStack` under the `NavigationStack` (`iPad/IPadWorkspaceView.swift:170` to `:201`), which is correct in shape. But `12-b1-storage-push-covers-dock.png` shows the pushed page sliding over the dock, so the push lands on the split view's detail column, not on the inner stack. Pushes use `NavigationLink { destination }` (for example `Home/MobileHomeView.swift:217`), and the detail column's root is a `GeometryReader`, not the `NavigationStack`, so `NavigationSplitView` likely wraps the whole detail content in its own implicit stack.
- Expected fix:
  - Make the `NavigationStack` the direct root of `detail:` (with a path binding), register pushed screens with `navigationDestination(for:)` inside it, and attach the dock with `.safeAreaInset(edge: .bottom)` on the `NavigationSplitView` itself or on the stack.
  - Or keep the current shape but move the dock outside the split view entirely (an overlay at the scene root, inset by the sidebar width).
  - Put the Now Playing toolbar item on pushed screens too, for example through a shared modifier applied in each destination.
  - Add a UI test that pushes Album Detail with a track playing and asserts the "Now Playing: ..." dock button and "Open Now Playing" toolbar button both exist.

### Major

**N-M1. Opening Now Playing in landscape lays it out at about 60% of the sheet height** `[iPad-specific]` (Round 1 m10, escalated)
- Where: `39-m10-landscape-now-playing.png`, `40-m10-landscape-now-playing-playing.png`, `41-landscape-now-playing-scrolled.png`, `42-landscape-now-playing-reopened.png`. Reproduced 2 of 2 times by tapping the dock in landscape-left.
- What happens:
  - Both columns end about 290 pt below the header. The bottom roughly 330 pt of the sheet is an empty grey band across the full width.
  - The left column's content spills over the band, then is clipped at the sheet edge, so the Speaker, EQ and Sleep row shows only its top few points.
  - Scrolling the left column (`41`) proves its scroll area is only the top band. Reaching EQ or Sleep needs a scroll inside that strip.
  - The Lyrics panel stops at the same line, so most of its height is wasted.
  - Rotating to portrait and back while the sheet is open lays it out correctly (`44-now-playing-rotated-landscape-right.png`). So the bug is in the first layout pass of a landscape presentation, not a fixed design.
- Even in the corrected layout (`44`), the artwork (about 276 pt) is not sized from the available height, so the Play button sits on the bottom edge and EQ and Sleep fall below the fold.
- Expected fix in `iPad/IPadNowPlayingSplitView.swift` (`body` at `:236`, and the sheet in `iPad/IPadWorkspaceView.swift:206`):
  - Find why the `GeometryReader` gets a short height when the page sheet is first presented in landscape. Check for a stale bottom safe area inset (keyboard or dock), and try `.ignoresSafeArea(.keyboard)` on the sheet content, or `.presentationSizing(.page.fitted(horizontal: false, vertical: false))`.
  - Size the artwork from `min(width, availableHeight - transportBlockHeight)` so Shuffle, Play, Repeat and the Speaker, EQ and Sleep row always fit without scrolling on an 11-inch iPad in landscape.
  - Use one background for the whole sheet so no band can show through.

### Minor

**N-m1. Songs table columns in portrait with the sidebar open** `[iPad-specific]`
- Where: `31-m6-songs-table-portrait.png`.
- What is wrong: with the sidebar visible (about 600 pt of content width), Title gets the same width as Artist and Album, so titles truncate to "Driftwoo...", "Glass W..." and "Harbor..." while the Album column shows "Quiet Harbor" in full. Artist and Album text uses a very light tertiary grey that is hard to read on white.
- Fix: give Title a larger ideal width (or let it flex while Artist and Album have fixed ideals), hide the Album column below about 700 pt, and use `.secondary` for Artist and Album.

**N-m2. Portrait Now Playing sheet changes size after a rotation** `[iPad-specific]`
- Where: `14-now-playing-sheet-portrait-ended.png` (opened in portrait, top edge about 32 pt) vs `43-now-playing-rotated-portrait.png` and `46-portrait-now-playing-after-rotation.png` (rotated back to portrait, top edge about 108 pt, shorter sheet).
- What is wrong: the same sheet presents at two heights depending on its orientation history. This is likely related to N-M1.
- Fix: pin the sheet sizing so it is recomputed on size class or bounds changes, and test open, rotate and close in both directions.

### Nits

**N-n1. Songs has two sort controls.** The toolbar sort button duplicates the sortable column headers (`37`). Keep the headers on iPad, and show the toolbar sort only in compact width.

**N-n2. "Reset Speaker to Flat" stays active and red while EQ is off and every band is already 0.0 dB** (`15`). Disable it when the profile is already flat.

**N-n3. Composers truncates "SonoKeep Stud..." while half the row is empty** (`33`). Let the label wrap to two lines, or widen the tile.

**N-n4. Search "harbr" lists all four album tracks under Songs** (`34`, `36`), because the album title matches. Same as iPhone R3-n6. Rank title matches first, and drop songs that only match through the album name when an album result is already shown.

**N-n5. Landscape dock format line repeats the output route.** The subtitle reads "SonoKeep Studio Ensemble · WAV (PCM) · 16-bit / 44.1 kHz · Speaker" (`36`). The route already has its own control in Now Playing. Dropping "Speaker" from the dock line keeps it short in narrower Split View or Stage Manager windows (not tested here).

## 5. Design Discipline Checklist

| Check | Result | Notes |
|---|---|---|
| Native iPad shell (split view sidebar, large titles, multi-window) | Pass | Sidebar, large root titles, Window options menu, separate Now Playing window with Show Library. |
| Persistent playback control on every screen | **Fail** | B1: dock and toolbar button lost on all pushed screens. |
| Modal hygiene (every sheet has a clear close, nested sheets stack correctly, nothing fires late) | Pass | Now Playing Done and Esc; EQ and Sleep stack on Now Playing; Supporter, Pair with Mac and Customize Home have Done or Cancel; no stray sheets. |
| Layout uses iPad width (no stretched phone lists) | Pass | Songs Table, Album Detail header, Artist and Genre grids, 2-column Search and EQ. Minor column tuning in N-m1. |
| Orientation robustness (portrait and landscape both complete) | **Fail** | N-M1: landscape Now Playing loses about 40% of its height on first presentation. |
| One source of truth for playback state | Pass | Transport, queue row indicator, dock, Love heart and the second window all agree. |
| Performance during playback (no per-tick root invalidation) | Pass | Menu updates are event-driven, not 10 per second. |
| Icon validity (no blank SF Symbols) | Pass | All checked icons render. |
| Typography and contrast | Pass with notes | Lyrics, Supporter and Settings are fixed. Songs secondary columns are too light (N-m1). |
| Consistency between related screens | Pass | Supporter and Appearance share swatches, lock pills and descriptions. AirPlay, EQ and Sleep use one pill style. |
| Copy (plain, honest, consistent naming) | Pass | "Add Music" everywhere, "Graphite Dark", "Now Playing Window", clear pairing and transfer copy. |
| Accessibility labels | Pass | Controls expose clear labels and states ("Shuffle on" [selected], "Repeat current song", "Remove love", "Close Now Playing"). |
