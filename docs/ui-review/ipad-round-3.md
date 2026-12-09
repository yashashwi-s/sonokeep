# SonoKeep Mobile: iPad UI Review, Round 3

- Device: iPad Air 11-inch (M4) simulator, iOS 27.0 (`EE9C8D3F-C6BC-41AC-BE61-D9E9ED756AD1`), already booted.
- Build: `audio.sonokeep.mac` with the Round 2 fix pass (B1, N-M1, N-m1, N-m2, N-n1, N-n2, N-n3, N-n5), installed on top of the Round 2 install. The Quiet Harbor sample album was still in the library.
- Method: driven live through `agent-device` (taps, swipes, text entry, orientation changes in portrait, landscape-left and landscape-right, accessibility snapshots) and checked by screenshot. No code, project file or test was changed, nothing was built, and no other simulator was booted. Source files were only read, to point at a likely cause for the new issue.
- Screenshots: `screenshots/ipad-r3/` (portrait 1640x2360 px, landscape 2360x1640 px, both at 2x).
- Environment notes:
  - Repeat was set to "Repeat queue" early in the session so the 6 second sample tracks kept playing through every check. Playback was paused at the end of the session.
  - On pushed screens XCUITest exposes the toolbar waveform as both an `[other]` wrapper and a `[button]` with the label "Open Now Playing". Only one button is drawn and it works, so this is treated as a toolbar hosting detail, not an app issue.

## 1. Verdict and Severity Counts

**Verdict: NOT READY. Zero blockers, one major.**

Every Round 2 item in the fix list passes on device. B1 is fixed: the dock and the toolbar Open Now Playing button stay on every pushed screen, including Album Detail when playback starts from Album Detail itself. N-M1 and N-m2 are fixed: Now Playing is a full-screen cover that fills the screen in both orientations, on first presentation and after any number of rotations, with every control above the fold.

The B1 fix introduced one new problem. Because the dock now sits under the whole split view, **in landscape it covers the last sidebar row (Settings), and the sidebar cannot scroll it into view.** Tapping where Settings sits opens Now Playing instead. While any track is loaded, Settings is unreachable from the sidebar in landscape. That is a primary destination lost in a primary orientation, so it is rated major (R3-M1).

| Severity | Remaining |
|---|---|
| blocker | 0 |
| major | 1 |
| minor | 0 |
| nit | 5 |
| **total** | **6** |

## 2. Round 2 -> Round 3 Resolution Table

### Blocker

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| B1 | Dock and Open Now Playing disappear on pushed screens | **PASS** | `01`, `02`, `03`, `05`, `06`, `07`, `08`, `09-b1-settings-Appearance-dock.png`, `09-b1-settings-Playback-dock.png`, `10`, `11`, `12`, `13` | Album Detail idle shows no dock (`01`, correct, nothing loaded). Tapping Morning Light on Album Detail starts playback and the dock appears on that same screen at once, with artwork, title, Previous, Pause, Next, Lyrics, Queue and the accent progress hairline. The toolbar waveform appears top right at the same moment (`02`). Both stay on Artist Detail (`07`), Settings > Appearance (`09`), Settings > Playback (`09`), Settings > Storage and Privacy (`10`) and Add Music > Wi-Fi Transfer (`12`, and `13` in landscape). From pushed screens, tapping the dock (`03`), the dock Queue button (`08`) and the toolbar button (`05`, `11`) each open Now Playing cleanly, and Done returns to the same pushed screen. The dock spans the full width under the sidebar when the sidebar is shown (`06`, `07`). See R3-M1 for the side effect in landscape. |

### Major

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| N-M1 | Landscape Now Playing laid out at about 60% height, grey band, clipped controls | **PASS** | `16-nm1-landscape-now-playing-full.png`, `24-landscape-lyrics-panel.png`, `25-landscape-saved-queues-panel.png` | Opened from the dock while already in landscape (first presentation, the case that failed in Round 2). The cover fills the full screen on one white background with no band. The artwork scales to about 290 pt, and the title, Love heart, telemetry pill, scrubber, Shuffle, Previous, Play/Pause, Next, Repeat and the Speaker, EQ and Sleep row all fit above the fold with room to spare. The right panel runs the full height: Up Next lists all 4 tracks, Lyrics shows the bold active line with the rest dimmed, and the Saved Queues empty state is centered in the full panel. |

### Minors

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| N-m1 | Songs Table titles truncated in portrait with sidebar, faint secondary ink | **PASS** | `30-nm1-songs-portrait-sidebar.png`, `33-songs-landscape.png` | With the sidebar open in portrait, every title reads in full (Driftwood Pulse, Glass Water, Harbor Night, Morning Light). Artist and Album use a readable secondary grey. Artist truncates to "SonoKeep S..." in that layout, which is acceptable because the title has priority. In landscape all four columns read in full. |
| N-m2 | Portrait Now Playing changes size after rotation | **PASS** | `04`, `21`, `22`, `23`, `27`, `28` | Now Playing opened in landscape, then rotated portrait, landscape-right, portrait, landscape-left and portrait again. It stayed full screen in each step, with the header at the same position and no change in height. Closed and reopened in portrait (`27`), then rotated to landscape (`28`): the layout matches the first landscape presentation exactly. |

### Nits

| ID | Round 2 issue | Status | Evidence | Notes |
|---|---|---|---|---|
| N-n1 | Songs has two sort controls | **PASS** | `30`, `33` | The toolbar shows Filter, Select, Open Now Playing and Window options. Sorting lives only in the column headers (Title with a chevron, Artist, Album, Time). |
| N-n2 | "Reset Speaker to Flat" active while EQ is off and flat | **PASS** | `17-nn2-eq-over-np-landscape.png`, `18-nn2-eq-reset-disabled.png` | EQ opened as a sheet over landscape Now Playing. With EQ off and every band at 0.0 dB, the button is grey and reported `[disabled]`. Done returned to Now Playing (`19`). |
| N-n3 | Composers truncates "SonoKeep Stud..." | **PASS in portrait, still open in landscape** | `31-nn3-composers-portrait.png`, `32-r3m1-landscape-sidebar-settings-hidden-root.png` | Portrait wraps cleanly to "SonoKeep / Studio Ensemble" with "1 album · 4 songs". In landscape the same tile is narrower and reads "SonoKeep / Studio En..." and "1 album · 4 son...", with most of the row empty. Carried as N-n3 below. |
| N-n4 | Search "harbr" lists songs that only match by album | **Partly improved, still open** | `34-nn4-search-harbr.png` | Not in the fix list. Harbor Night now ranks first under Songs, but Glass Water, Driftwood Pulse and Morning Light are still listed even though only their album matches and the album is already shown. |
| N-n5 | Landscape dock repeats "Speaker" | **PASS** | `13-landscape-wifi-transfer-dock.png`, `33` | The subtitle reads "SonoKeep Studio Ensemble · WAV (PCM) · 16-bit / 44.1 kHz". |

### Neighboring flows re-checked

| Flow | Status | Evidence | Notes |
|---|---|---|---|
| Sleep sheet over full-screen Now Playing | PASS | `20-sleep-over-np-landscape.png` | Form sheet with grabber, "Sleep Timer" title and Done. Done returns to Now Playing. |
| No stray sheets after closing Now Playing | PASS | `26`, `29-no-stray-sheet-after-dismiss.png` | After EQ, Sleep, panel switches and four rotations, Done returns to Wi-Fi Transfer with no sheet, and the snapshot shows no Equalizer or Sleep Timer nodes. |
| Repeat and transport state shared between cover and dock | PASS | `04`, `13`, `16` | "Repeat queue" set in the cover shows as an accent Repeat button in the landscape dock. Pause state agrees everywhere. |
| Love heart | PASS | `04`, `22` | Filled on Harbor Night, outline on Morning Light, matching the library. |

## 3. Current Verified Interaction Graph

Tap counts are from a launch into Home in portrait with the sidebar hidden, so each sidebar destination costs 2 taps (Show Sidebar, then the row). Once the sidebar is shown it stays shown, so later destinations cost 1 tap. The dock and the toolbar button exist on every node below once a track is loaded. The one failing edge is R3-M1.

```mermaid
flowchart TD
    L["Launch: Home, sidebar hidden (0)"]
    SB["Sidebar shown (1)"]
    AL["Albums grid (2)"]
    AD["Album Detail (3), dock + toolbar PASS"]
    AR["Artists grid (2)"]
    ARD["Artist Detail (3), dock + toolbar PASS"]
    SO["Songs Table, Filter only (2)"]
    GE["Genres grid (2)"]
    CO["Composers grid (2)"]
    SE["Search (2)"]
    SER["Search results, 2 columns (2 + typing)"]
    MS["Mac Sync (2)"]
    AM["Add Music (2)"]
    WT["Wi-Fi Transfer (3), dock + toolbar PASS"]
    ST["Settings (2)"]
    AP["Appearance (3), dock + toolbar PASS"]
    PB["Playback (3), dock + toolbar PASS"]
    SP["Storage and Privacy (3), dock + toolbar PASS"]
    SBL["Sidebar in landscape, Settings row under dock"]
    DK["Dock (every screen once a track is loaded)"]
    TB["Toolbar Open Now Playing (every screen once a track is loaded)"]
    NP["Now Playing full-screen cover: Up Next"]
    NPS["Saved Queues panel"]
    NPL["Lyrics panel"]
    EQ["Equalizer sheet, Reset disabled when flat"]
    SL["Sleep Timer sheet"]
    NPR["Now Playing after any rotation, same full-height layout"]

    L -->|"Show Sidebar"| SB
    L -->|"Recently Added tile"| AD
    SB -->|"Albums"| AL
    AL -->|"album tile"| AD
    SB -->|"Artists"| AR
    AR -->|"artist tile"| ARD
    ARD -->|"album tile"| AD
    SB -->|"Songs"| SO
    SB -->|"Genres"| GE
    SB -->|"Composers"| CO
    SB -->|"Search"| SE
    SE -->|"type harbr"| SER
    SB -->|"Mac Sync"| MS
    SB -->|"Add Music"| AM
    AM -->|"Transfer from Web Browser"| WT
    SB -->|"Settings (portrait)"| ST
    SBL -.->|"FAIL R3-M1: tap lands on dock"| NP
    ST -->|"Appearance"| AP
    ST -->|"Playback"| PB
    ST -->|"Storage and Privacy"| SP
    AD -->|"tap track row, playback starts, dock appears"| DK
    ARD --> DK
    AP --> DK
    PB --> DK
    SP --> DK
    WT --> DK
    AD --> TB
    SP --> TB
    DK -->|"tap dock (1)"| NP
    DK -->|"dock Queue (1)"| NP
    DK -->|"dock Lyrics (1)"| NPL
    TB -->|"tap (1)"| NP
    NP -->|"Saved Queues"| NPS
    NP -->|"Lyrics"| NPL
    NP -->|"EQ"| EQ
    EQ -->|"Done"| NP
    NP -->|"Sleep"| SL
    SL -->|"Done"| NP
    NP -->|"rotate, any direction"| NPR
    NPR -->|"rotate back"| NP
    NP -->|"Done, returns to the same screen"| DK
```

## 4. Remaining Issues

### Major

**R3-M1. In landscape the dock covers the sidebar's Settings row, and Settings cannot be reached from the sidebar** `[iPad-specific, introduced by the B1 fix]`
- Where: `13-landscape-wifi-transfer-dock.png`, `14-landscape-sidebar-scrolled.png`, `15-landscape-settings-row-tap-hits-dock.png`, `32-r3m1-landscape-sidebar-settings-hidden-root.png`. Reproduced on a pushed screen (Wi-Fi Transfer) and on a root screen (Composers).
- What happens:
  - In landscape (820 pt tall) with a track loaded, the dock occupies the bottom 83 pt across the full width, including under the sidebar.
  - The sidebar list does not get that inset. Scrolled to its end, it stops with Add Music just above the dock. The accessibility frame for the Settings row is y 738 to 790, which is entirely under the dock (top edge at about 737).
  - Tapping where Settings sits (`15`) opens Now Playing, because the tap lands on the dock.
  - Settings is still reachable in portrait, so the only workaround is to rotate. In narrower windows (Stage Manager, Split View) more rows would likely be hidden. Not tested here.
- Likely cause: `.safeAreaInset(edge: .bottom, spacing: 0)` is attached to the `NavigationSplitView` (`iPad/IPadWorkspaceView.swift:184`). The detail column honors the inset, but the sidebar `List` (`:227`, `.listStyle(.sidebar)` at `:285`) keeps its own bottom content inset, so its last row ends behind the dock.
- Expected fix:
  - Give the sidebar list matching bottom room while the dock is shown, for example `.contentMargins(.bottom, dockHeight, for: .scrollContent)` or its own `.safeAreaInset(edge: .bottom) { Color.clear.frame(height: dockHeight) }` on `sidebarList`.
  - Or limit the dock to the detail column's width when the sidebar is side by side, so it never overlaps sidebar rows.
  - Add a UI test that loads a track, rotates to landscape, and asserts that the sidebar "Settings" cell is hittable and opens Settings.

### Nits

**N-n3 (still open in landscape). Composers tile still truncates in landscape** (`32`). The adaptive grid (`Library/GenresAndComposersView.swift:122`, `GridItem(.adaptive(minimum: 200, maximum: 280))`) packs more, narrower columns into the wider landscape detail, so the two-line name truncates to "Studio En..." and the subtitle to "4 son...", while most of the row is empty. Raise the minimum tile width, or let the subtitle wrap too.

**N-n4 (carried). Search lists songs that only match through the album name** (`34`). Title matches now rank first, which helps. Dropping album-only song matches when the album itself is already shown would finish this.

**R3-n1. The Speaker pill is shorter than the EQ and Sleep pills** (`04`, `16`). Speaker is a grey capsule about 58 px tall, while EQ and Sleep are tinted capsules about 96 px tall. Round 2 m11 unified their style and label. Their heights should match too.

**R3-n2. In the Songs table the now playing row loses its artwork thumbnail** (`30`, `33`). The waveform indicator replaces the artwork rather than overlaying it, so the playing title starts about 12 pt further left than the other titles, and its separator starts at a different inset. Overlay the indicator on the thumbnail, or reserve the same leading width.

**R3-n3. Portrait Now Playing leaves the bottom third of the left column empty** (`04`, `23`). The left column ends under Speaker, EQ and Sleep at about 1390 of 2000 display px, with blank space below, while the artwork stays at about 290 pt. Now that the height-aware sizing exists, portrait could use a larger artwork, or center the column vertically.

## 5. Design Discipline Checklist

| Check | Result | Notes |
|---|---|---|
| Native iPad shell (split view sidebar, large titles, multi-window) | Pass | Sidebar, large root titles, Window options, Open in Window. |
| Persistent playback control on every screen | Pass | Dock and toolbar button on every root and pushed screen checked (B1). |
| Primary navigation reachable in every orientation | **Fail** | R3-M1: sidebar Settings row hidden under the dock in landscape. |
| Modal hygiene (clear close, nested sheets stack, nothing fires late) | Pass | Now Playing Done; EQ and Sleep stack over the cover and return to it; no stray sheets after dismissal. |
| Layout uses iPad width (no stretched phone lists) | Pass | Songs Table, Album Detail header, Artist grid, 2-column EQ and Search. Composers tile width in landscape is a nit (N-n3). |
| Orientation robustness (portrait and landscape both complete) | Pass with one exception | Now Playing is stable through every rotation (N-M1, N-m2). The exception is R3-M1 in the sidebar. |
| One source of truth for playback state | Pass | Transport, Repeat, dock, row indicators and Love heart agree. |
| Icon validity (no blank SF Symbols) | Pass | All dock, toolbar, sidebar and Now Playing icons render. |
| Typography and contrast | Pass | Songs secondary ink is readable. Lyrics active line is bold. |
| Consistency between related screens and controls | Pass with notes | Speaker pill height differs from EQ and Sleep (R3-n1). Songs playing row alignment (R3-n2). |
| Copy (plain, honest, consistent naming) | Pass | Dock subtitle no longer repeats the route. |
| Accessibility labels | Pass | Clear labels and states ("Repeat queue" [selected], "Reset Speaker to Flat" [disabled], "Close Now Playing", "Now Playing: <title>"). |
