# SonoKeep Mobile: iPad UI Review, Round 4 (Final Sign-off)

- Device: iPad Air 11-inch (M4) simulator, iOS 27.0 (`EE9C8D3F-C6BC-41AC-BE61-D9E9ED756AD1`), already booted.
- Build: `audio.sonokeep.mac` with the Round 3 fix pass (R3-M1, R3-n1, R3-n2, N-n3) already installed. The Quiet Harbor sample album was still in the library.
- Method: driven live through `agent-device` (coordinate taps, swipes, orientation changes, accessibility snapshots) and checked by screenshot. No code, project file or test was changed, nothing was built, and no other simulator was booted. Two source files were read only, to explain the two items that did not fully land.
- Screenshots: `screenshots/ipad-r4/` (landscape 2360x1640 px, portrait 1640x2360 px, both at 2x).
- Environment notes:
  - The XCTest accessibility channel could not set a screen origin for refs this session, so every tap used point coordinates taken from screenshots. Every tap landed where intended.
  - Repeat was set to "Repeat queue" from the dock so the 6 second tracks kept playing. Playback was paused at the end.
  - The "2 Hidden Windows" pill in `00` is iPadOS system UI from earlier multi-window sessions, not app UI.

## 1. Verdict and Severity Counts

**Verdict: READY. Zero blockers, zero majors.**

The one Round 3 major, R3-M1, is fixed. With a track loaded in landscape, the split view now ends at the top edge of the dock. The sidebar scrolls so Settings sits fully above the dock, and tapping it opens Settings, not Now Playing. B1 and N-M1 still pass: the dock and the toolbar Open Now Playing button stay on pushed Settings and Album Detail screens, and Now Playing fills the whole screen in landscape. R3-n2 is fixed.

Two cosmetic items did not fully land. The Speaker pill is taller than before but still 14 pt shorter than EQ and Sleep (R3-n1). The Composers tile still truncates in landscape with the sidebar open (N-n3). Both are nits and do not block release.

| Severity | Remaining |
|---|---|
| blocker | 0 |
| major | 0 |
| minor | 0 |
| nit | 4 |
| **total** | **4** |

The 4 nits are R3-n1 (partial), N-n3 (landscape only), and the carried N-n4 and R3-n3, which were not in this fix pass and were not retested.

## 2. Round 3 -> Round 4 Resolution Table

| ID | Round 3 issue | Severity | Status | Evidence | Notes |
|---|---|---|---|---|---|
| R3-M1 | Dock covers sidebar Settings in landscape; tap opens Now Playing | major | **PASS** | `01-r3m1-landscape-sidebar-dock.png`, `02-r3m1-landscape-sidebar-scrolled-settings-visible.png`, `03-r3m1-landscape-settings-opens.png` | In `01` the sidebar is cut off cleanly at the dock's top edge (Add Music partly visible), so nothing draws behind the dock. After one swipe (`02`) the sidebar ends with Settings fully visible, with clear space between it and the dock. Tapping Settings (`03`) selects the Settings row and opens Settings in the detail column. The dock stays below, unchanged. |
| B1 (non-regression) | Dock and Open Now Playing on pushed screens | blocker (closed R3) | **PASS** | `04-b1-landscape-appearance-dock.png`, `05-nm1-r3n1-landscape-now-playing-from-appearance-dock.png`, `06-b1-done-returns-to-appearance.png`, `08-b1-landscape-album-detail-dock.png`, `09-b1-album-detail-toolbar-opens-now-playing.png` | Settings > Appearance (`04`) shows the back button, the toolbar waveform top right and the full dock. Tapping the dock (`05`) opens Now Playing and Done (`06`) returns to Appearance. Albums > Quiet Harbor (`08`) shows the dock, the toolbar waveform and the More button, with the playing row in accent. The toolbar waveform (`09`) opens Now Playing cleanly. |
| N-M1 (non-regression) | Landscape Now Playing grey band and clipped controls | major (closed R3) | **PASS** | `05`, `09` | Both presentations (from the dock and from the toolbar) fill the screen on one white background, with no band. Every transport control and the Speaker, EQ and Sleep row sit above the fold. |
| R3-n1 | Speaker pill shorter than EQ and Sleep | nit | **PARTIAL, still open** | `05b-r3n1-pill-heights-crop.png`, `05` | The accessibility frames read Speaker 44 pt tall, EQ 58 pt and Sleep 58 pt, all at the same row. Speaker grew from about 29 pt to 44 pt, but still does not match. See section 4. |
| R3-n2 | Songs table playing row loses its artwork | nit | **PASS** | `10-r3n2-songs-landscape-playing-row.png` | Glass Water (playing) keeps its 32 pt thumbnail with a white waveform badge centered on it. Its title starts at the same x as Driftwood Pulse, Harbor Night and Morning Light, and its separator inset matches the other rows. |
| N-n3 | Composers tile truncates in landscape | nit | **FAIL in landscape, PASS in portrait** | `11-nn3-composers-landscape.png`, `12-portrait-composers-sidebar-dock.png` | Landscape with the sidebar still reads "SonoKeep / Studio En..." and "1 album · 4 son...". Portrait with the sidebar reads "SonoKeep / Studio Ensemble" and "1 album · 4 songs". See section 4. |

### Neighboring checks

| Flow | Status | Evidence | Notes |
|---|---|---|---|
| Playback starts from Home in landscape and the dock appears | PASS | `00`, `01` | Tapping Harbor Night in Most Played added the dock and the toolbar waveform at once. |
| Dock Repeat and transport state | PASS | `03`, `04`, `05` | Repeat queue set from the dock shows as accent Repeat in the dock and in Now Playing. Play and Pause agree everywhere. |
| Sidebar selection follows navigation | PASS | `03`, `07`, `10`, `11` | Settings, Albums, Songs and Composers each highlight when chosen, and the previous row clears. |
| Portrait layout after the dock change | PASS | `12` | The sidebar shows every row from Home to Settings with room to spare. The dock spans the full width, and the home indicator sits under it. |

## 3. Current Verified Interaction Graph

Tap counts are from launch into Home with the sidebar hidden, so each sidebar destination costs 2 taps the first time and 1 tap once the sidebar is shown. Once a track is loaded, the dock and the toolbar button exist on every node in both orientations. Every edge below was verified in Round 3 or Round 4. No edge fails.

```mermaid
flowchart TD
    L["Launch: Home, sidebar hidden (0)"]
    SB["Sidebar shown, all rows reachable in both orientations (1)"]
    AL["Albums grid (2)"]
    AD["Album Detail (3)"]
    AR["Artists grid (2)"]
    ARD["Artist Detail (3)"]
    SO["Songs Table, playing row keeps artwork (2)"]
    GE["Genres grid (2)"]
    CO["Composers grid (2)"]
    SE["Search (2)"]
    SER["Search results, 2 columns (2 + typing)"]
    MS["Mac Sync (2)"]
    AM["Add Music (2)"]
    WT["Wi-Fi Transfer (3)"]
    ST["Settings (2)"]
    AP["Appearance (3)"]
    PB["Playback (3)"]
    SP["Storage and Privacy (3)"]
    DK["Dock, below the split view on every screen once a track is loaded"]
    TB["Toolbar Open Now Playing on every screen once a track is loaded"]
    NP["Now Playing full-screen cover: Up Next"]
    NPS["Saved Queues panel"]
    NPL["Lyrics panel"]
    EQ["Equalizer sheet, Reset disabled when flat"]
    SL["Sleep Timer sheet"]
    NPR["Now Playing after any rotation, same full-height layout"]

    L -->|"Show Sidebar"| SB
    L -->|"Recently Added tile"| AD
    L -->|"tap a track row, playback starts"| DK
    SB -->|"Albums"| AL
    AL -->|"album tile"| AD
    SB -->|"Artists"| AR
    AR -->|"artist tile"| ARD
    ARD -->|"album tile"| AD
    SB -->|"Songs"| SO
    SB -->|"Genres"| GE
    SB -->|"Composers"| CO
    SB -->|"Search"| SE
    SE -->|"type a query"| SER
    SB -->|"Mac Sync"| MS
    SB -->|"Add Music"| AM
    AM -->|"Transfer from Web Browser"| WT
    SB -->|"Settings, portrait and landscape"| ST
    ST -->|"Appearance"| AP
    ST -->|"Playback"| PB
    ST -->|"Storage and Privacy"| SP
    AD -->|"tap track row"| DK
    SO -->|"tap track row"| DK
    AD --> TB
    AP --> TB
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

No blockers, majors or minors remain. Nits, in priority order:

**R3-n1 (partial). The Speaker pill is 44 pt tall, while EQ and Sleep are 58 pt** (`05b`, `05`).
- The fix set `minHeight: MobileDesignTokens.minTapTarget` (44 pt) on `IPadDefaultAirPlayButton` (`iPad/IPadNowPlayingSplitView.swift:1242`). EQ and Sleep also set a 44 pt `minHeight` on their labels (`:750`, `:766`), but they then sit inside `.buttonStyle(.bordered)`, which adds its own vertical padding of about 7 pt per side, so they end up at 58 pt.
- Expected fix: match the bordered geometry. Either add the same vertical padding to the Speaker capsule, or drop the label `minHeight` on EQ and Sleep and size all three with one shared modifier, so the three pills always agree. The Speaker label is also black while EQ and Sleep are accent tinted. That may be intended, because Speaker is a route readout, but it adds to the mismatch.

**N-n3 (landscape only). Composers tile still truncates with the sidebar open in landscape** (`11`).
- In landscape the detail column is about 960 pt wide, so `GridItem(.adaptive(minimum: 200, maximum: 280))` (`Library/GenresAndComposersView.swift:122`) makes 4 columns of about 216 pt. After the 12 pt padding, the 56 pt artwork and the 14 pt gap, the text has about 122 pt, which is a little less than "Studio Ensemble" needs in `.headline`. `.fixedSize(horizontal: false, vertical: true)` lets the name use 2 lines, but `lineLimit(2)` then still truncates the second line. The subtitle has `lineLimit(1)` and truncates too. Portrait has 2 wider columns and reads in full (`12`).
- Expected fix: raise the adaptive minimum to about 260 pt, or allow the subtitle to wrap and the name to take 3 lines.

**N-n4 (carried, not retested). Search lists songs that only match through the album name.** Not in this fix pass.

**R3-n3 (carried, not retested). Portrait Now Playing leaves the bottom third of the left column empty.** Not in this fix pass.

## 5. Design Discipline Checklist

| Check | Result | Notes |
|---|---|---|
| Native iPad shell (split view sidebar, large titles, multi-window) | Pass | Sidebar, large root titles, Window options, Open in Window. |
| Persistent playback control on every screen | Pass | Dock and toolbar button on root and pushed screens (B1), now drawn below the split view. |
| Primary navigation reachable in every orientation | **Pass** | R3-M1 fixed: every sidebar row, including Settings, is reachable and tappable in landscape with the dock showing. |
| Modal hygiene (clear close, nested sheets stack, nothing fires late) | Pass | Now Playing Done returns to the same pushed screen (`06`). |
| Layout uses iPad width (no stretched phone lists) | Pass with note | Songs Table, Album Detail header, Now Playing split. Composers tile width in landscape is a nit (N-n3). |
| Orientation robustness | Pass | Now Playing full height in landscape (N-M1). Sidebar and dock correct in both orientations. |
| One source of truth for playback state | Pass | Repeat, transport, the playing row accent and the badge agree across dock, Now Playing, Album Detail and Songs. |
| Icon validity (no blank SF Symbols) | Pass | Every sidebar, dock, toolbar and Now Playing icon renders. |
| Typography and contrast | Pass | Secondary ink readable, playing row in accent. |
| Consistency between related controls | Pass with note | Speaker pill is 44 pt next to 58 pt EQ and Sleep (R3-n1). Songs playing row now aligns (R3-n2). |
| Copy (plain, honest, consistent naming) | Pass | No changes since Round 3. |
| Accessibility labels | Pass | "Audio output: Speaker", "Per-output equalizer", "Sleep timer", "Open Now Playing", "Now Playing: <title>", "Repeat queue". |
