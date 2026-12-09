# SonoKeep Mobile: iPad UI Review, Round 1

- Device: iPad Air 11-inch (M4) simulator, iOS 27.0, bundle `audio.sonokeep.mac`
- Orientation: the app opened in **portrait** with the sidebar hidden. Rotated once to landscape-left (screens 26, 27, 27b) and back.
- Method: cold empty state, then the sample album import, then every sidebar destination, sheet and Now Playing panel, driven through `agent-device` with screenshots and accessibility snapshots. Source files were only read, to point at the views involved. Nothing was edited.
- Screenshots: `screenshots/ipad-r1/` (55 PNGs, 820x1180 points in portrait, 1180x820 in landscape).
- Cross-reference: `iphone-round-1.md`. Every item in the fix list is tagged `[iPad-specific]` or `[Shared with iPhone]`, and every iPad screen was checked on the iPad itself.

## 1. Summary and Verdict

**Verdict: not ready to ship on iPad. Two blockers and nine majors need fixing first.**

The shell is a real iPad app, not a stretched phone app:

- A native `NavigationSplitView` sidebar with Library and Sync & Import sections. It collapses and expands cleanly.
- A docked mini player that grows in landscape to show previous, play, next, lyrics and queue, plus a format line.
- A side-by-side Now Playing (artwork and transport on the left, a live Up Next / Saved Queues / Lyrics panel on the right).
- A separate Now Playing window from the Window options menu.
- Form-sheet editors sized for iPad.

The iPhone blocker B1 (Settings rows doing nothing because Settings is itself a sheet) **does not reproduce on iPad** for Settings rows. On iPad, Settings is a sidebar destination, so Pair with Mac, Scope & Space Limit, Wi-Fi Transfer, Per-Output EQ, Sleep Timer, Supporter and the locked Appearance accents all open cleanly. "Sync from your Mac" on Add Music also works.

The same root-level sheet design breaks somewhere else on iPad, though, and the library content inside the shell is still mostly phone layouts:

- **The mini player dock and the "Open Now Playing" button disappear on every pushed screen** (Album Detail, Wi-Fi Transfer, Appearance, Playback, Storage). Pressing Play on Album Detail, the most common way to start music, gives no visible sign that anything is playing.
- **EQ and Sleep in the iPad Now Playing sheet do nothing, then pop up unasked after the sheet closes.** This is the same root cause as iPhone B1.
- The Now Playing sheet has no close button. Its Up Next panel embeds the whole iPhone queue sheet, which adds a second navigation bar, a second segmented control, a stray "Done" and three Save buttons.
- There is no Shuffle or Repeat anywhere in Now Playing. The play state gets stuck on Pause after the queue ends. The Love heart does not fill after you love the playing track, even though the song shows up under Home > Loved.
- Songs, Artists, Genres, Composers, Album Detail and Artist Detail are single-column phone lists, stretched across up to 1,180 points.
- While music plays, the whole app re-renders at the playback tick rate. This rebuilds the iPad main menu about ten times a second (seen in the system log) and stalled the UI test runner's main thread twice.

| Severity | Count |
|---|---|
| blocker | 2 |
| major | 9 |
| minor | 15 |
| nit | 6 |

What already works well and should be kept:

- **Sidebar and iPad shell:** the sidebar shell itself.
- **Landscape dock:** the docked mini player in landscape (`26-ipad-landscape-home.png`).
- **Split Now Playing:** the side-by-side Now Playing in portrait.
- **Now Playing window:** the cleaner Up Next panel in the separate window (`28-ipad-now-playing-window.png`), with working EQ.
- **Sheets:** form sheets for the Tag Editor, Smart Playlist, Scope and EQ.
- **Locked accents:** a locked accent opens the Supporter sheet.
- **Search:** single-word typo search (`harbr`) finds Harbor Night and its album.
- **Copy:** calm, honest wording throughout.

## 2. Interaction Graph

```mermaid
flowchart TD
    N1["N1 Empty state (Add your music)"]
    N2["N2 Home with sidebar"]
    N3["N3 Sidebar collapsed"]
    N4["N4 Customize Home sheet"]
    N5["N5 Albums grid"]
    N6["N6 Albums sort menu"]
    N7["N7 Album Detail (no dock)"]
    N8["N8 Album actions menu"]
    N9["N9 Tag Editor sheet (Edit 4 Songs)"]
    N10["N10 Artists"]
    N11["N11 Artist Detail"]
    N12["N12 Songs"]
    N13["N13 Playlists (empty)"]
    N14["N14 New Smart Playlist sheet"]
    N15["N15 Genres"]
    N16["N16 Folders"]
    N17["N17 Composers"]
    N18["N18 Docked mini player"]
    N19["N19 Now Playing sheet: Up Next"]
    N20["N20 Now Playing: Saved Queues panel"]
    N21["N21 Now Playing: Lyrics panel"]
    N22["N22 Equalizer sheet"]
    N23["N23 Sleep Timer sheet"]
    N24["N24 Window options menu"]
    N25["N25 Now Playing window (separate scene)"]
    N26["N26 Search (empty)"]
    N27["N27 Search results (typo harbr)"]
    N28["N28 Add Music"]
    N29["N29 Pair with Mac sheet"]
    N30["N30 Wi-Fi Transfer (pushed, no dock)"]
    N31["N31 Mac Sync"]
    N33["N33 Settings"]
    N34["N34 Appearance (pushed)"]
    N35["N35 Appearance and Supporter sheet"]
    N36["N36 Playback settings (pushed)"]
    N37["N37 Sync Scope sheet"]
    N38["N38 Wi-Fi Transfer sheet (from Settings)"]
    N39["N39 Storage and Privacy (pushed)"]
    N40["N40 Landscape Home with wide dock"]
    N41["N41 Landscape Now Playing sheet"]

    N1 -->|"Show Sidebar"| N2
    N1 -->|"Try sample music"| N2
    N2 -->|"Hide Sidebar"| N3
    N3 -->|"Show Sidebar"| N2
    N2 -->|"Customize Home sections"| N4
    N4 -->|"Cancel"| N2
    N2 -->|"sidebar Albums"| N5
    N5 -->|"Sort albums"| N6
    N5 -->|"tap album"| N7
    N7 -->|"More (...)"| N8
    N8 -->|"Edit Album Tags"| N9
    N9 -->|"Cancel"| N7
    N7 -->|"Play / Shuffle / track (dock hidden)"| N7
    N7 -->|"back to Albums"| N18
    N2 -->|"sidebar Artists"| N10
    N10 -->|"tap artist"| N11
    N2 -->|"sidebar Songs"| N12
    N2 -->|"sidebar Playlists"| N13
    N13 -->|"New Smart Playlist"| N14
    N14 -->|"Cancel"| N13
    N2 -->|"sidebar Genres"| N15
    N2 -->|"sidebar Folders"| N16
    N2 -->|"sidebar Composers"| N17
    N18 -->|"tap dock"| N19
    N2 -->|"Open Now Playing (toolbar)"| N19
    N19 -->|"segment Saved Queues"| N20
    N19 -->|"segment Lyrics"| N21
    N19 -->|"EQ (dead)"| N19
    N19 -->|"Sleep (dead)"| N19
    N19 -->|"swipe down, then queued sheet fires"| N23
    N2 -->|"Window options"| N24
    N24 -->|"New Now Playing Window"| N25
    N19 -->|"Open in Window"| N25
    N25 -->|"EQ (works)"| N22
    N2 -->|"sidebar Search"| N26
    N26 -->|"type harbr"| N27
    N2 -->|"sidebar Import Music"| N28
    N28 -->|"Sync from your Mac"| N29
    N28 -->|"Transfer from Web Browser"| N30
    N2 -->|"sidebar Mac Sync"| N31
    N31 -->|"Pair with Mac or +"| N29
    N2 -->|"sidebar Settings"| N33
    N33 -->|"Pair with Mac"| N29
    N33 -->|"Scope and Space Limit"| N37
    N33 -->|"Browser Wi-Fi Transfer"| N38
    N33 -->|"SonoKeep Supporter"| N35
    N33 -->|"Appearance"| N34
    N34 -->|"locked accent (Amber)"| N35
    N33 -->|"Playback"| N36
    N36 -->|"Per-Output EQ"| N22
    N36 -->|"Sleep Timer"| N23
    N33 -->|"Storage and Privacy"| N39
    N2 -->|"rotate landscape"| N40
    N40 -->|"Open Now Playing"| N41
```

## 3. Screen-by-Screen Audit

Taps from Launch assume a relaunch into portrait with the library loaded and the sidebar hidden (the state the app opened in). Opening any sidebar destination therefore costs 2 taps: Show Sidebar, then the row.

| Node | Screen | Screenshot | Taps from Launch | Verdict | Notes |
|---|---|---|---|---|---|
| N1 | Empty state | `screenshots/ipad-r1/01-ipad-empty-state.png`, `screenshots/ipad-r1/01b-ipad-empty-sidebar.png` | 0 | keep | Three clear sources in one inset card, and good copy. In portrait, 60% of the screen below the card is empty. The sidebar shows seven Library rows that all lead to empty screens. |
| N2 | Home with sidebar | `screenshots/ipad-r1/02-ipad-home-sidebar.png` | 1 | fix | Recently Added and Albums show the same single tile. Fixed 132pt tiles in one row leave about 70% of the width empty. Four empty sections show placeholder text only. |
| N3 | Sidebar collapsed | `screenshots/ipad-r1/03-ipad-sidebar-collapsed.png` | 1 | keep | Collapses and expands cleanly. The content reflows without clipping. |
| N4 | Customize Home | `screenshots/ipad-r1/02c-ipad-customize-home.png` | 2 | fix | Saved Queues row has no icon (invalid symbol). Remove, toggle and drag on every row is redundant. "Add Smart Playlist Section" is black and disabled with no reason given, while "Add Genre Section" is blue. |
| N5 | Albums grid | `screenshots/ipad-r1/04-ipad-albums.png` | 2 | keep | An adaptive grid, not a single phone column. Filter chips fit in one row on iPad. The artist name truncates ("SonoKeep Studio E...") next to the year. The title switches between inline and large on different visits. |
| N6 | Albums sort menu | `screenshots/ipad-r1/04b-ipad-albums-sort.png` | 3 | keep | Native popover menu. |
| N7 | Album Detail | `screenshots/ipad-r1/05-ipad-album-detail.png`, `screenshots/ipad-r1/11b-ipad-album-detail-no-dock.png` | 3 | fix | Phone layout: centered art stacked above the list instead of an iPad side-by-side header. A stray hairline starts mid-width under the toolbar. **The dock and Open Now Playing disappear here, so Play gives no feedback (B1).** The playing row has no indicator. |
| N8 | Album actions menu | `screenshots/ipad-r1/05b-ipad-album-menu.png` | 4 | keep | Clear grouping, and Delete is separated in red. |
| N9 | Tag Editor | `screenshots/ipad-r1/06-ipad-tag-editor.png` | 5 | simplify | A good iPad form sheet. Opened from "Edit Album Tags", it is titled "Edit 4 Songs". The sheet height cuts off below Year with no scroll hint. |
| N10 | Artists | `screenshots/ipad-r1/07-ipad-artists.png` | 2 | fix | A single-column phone list stretched across 560pt with a chevron on every row. It uses album art instead of an artist image, and has no sort or index. |
| N11 | Artist Detail | `screenshots/ipad-r1/07b-ipad-artist-detail.png` | 3 | fix | Play All and Shuffle sit inside an extra card. Albums show as a list row, not a grid. Song rows have no "..." menu, unlike Album Detail. |
| N12 | Songs | `screenshots/ipad-r1/08-ipad-songs.png` | 2 | fix | A one-column list. On iPad this should be a sortable `Table` (Title, Artist, Album, Time). No row menu and no now-playing indicator. |
| N13 | Playlists (empty) | `screenshots/ipad-r1/09-ipad-playlists.png` | 2 | keep | Good empty state with two clear actions. |
| N14 | Smart Playlist editor | `screenshots/ipad-r1/09b-ipad-smart-playlist-editor.png` | 3 | fix | Field and Condition are stacked with no divider, and there is no delete control on the rule. |
| N15 | Genres | `screenshots/ipad-r1/10-ipad-browse.png` | 2 | simplify | A phone list on iPad. A two- or three-column tile grid would use the space. |
| N16 | Folders | `screenshots/ipad-r1/10b-ipad-folders.png` | 2 | keep | Fine for a file tree. |
| N17 | Composers | `screenshots/ipad-r1/10c-ipad-composers.png` | 2 | simplify | Same phone list as Artists. |
| N18 | Docked mini player | `screenshots/ipad-r1/11-ipad-mini-player.png`, `screenshots/ipad-r1/26-ipad-landscape-home.png` | 4 (via Album, then back) | fix | Good native bar that does not overlap content. In portrait it only has play and next, with no progress, lyrics or queue (landscape has all of them). Hidden on pushed screens (B1). |
| N19 | Now Playing sheet: Up Next | `screenshots/ipad-r1/12-ipad-now-playing.png`, `screenshots/ipad-r1/12d-ipad-now-playing-stuck-pause.png` | 3 | fix | A real side-by-side split. No close button. The right panel embeds the iPhone queue sheet: a second nav bar (Edit, Queue, Save, Done) and a second Up Next / Saved Queues control. No Shuffle or Repeat. Stuck on Pause at `0:06 / -0:00`. The queue row shows pause bars while the transport shows Play. |
| N20 | Saved Queues panel | `screenshots/ipad-r1/13-ipad-now-playing-saved-queues.png` | 4 | fix | Two segmented controls stacked. Save appears three times. The empty-state icon is blank (invalid symbol). |
| N21 | Lyrics panel | `screenshots/ipad-r1/14-ipad-now-playing-lyrics.png` | 4 | keep | Synced highlighting works. The type is phone-sized for an 11-inch panel. |
| N22 | Equalizer | `screenshots/ipad-r1/15-ipad-eq.png`, `screenshots/ipad-r1/28b-ipad-now-playing-window-eq.png` | 4 (via Settings) | fix | **Dead from the Now Playing sheet (B2).** Works from Settings > Playback and from the Now Playing window. Ten horizontal sliders stacked in a small form sheet. The sliders look active while the EQ is off. |
| N23 | Sleep Timer | `screenshots/ipad-r1/16-ipad-sleep-timer.png`, `screenshots/ipad-r1/23b-ipad-playback-sleep-timer.png` | 4 (via Settings) | fix | **Dead from the Now Playing sheet, then appears unasked over Albums once the sheet is swiped away (B2).** The sheet itself is clear. |
| N24 | Window options menu | `screenshots/ipad-r1/12b-ipad-window-options.png` | 1 | keep | Native multi-window affordance. "New Now Playing Window" wraps onto two lines. |
| N25 | Now Playing window | `screenshots/ipad-r1/28-ipad-now-playing-window.png` | 2 | keep | The best Now Playing in the app: a clean Up Next with Save Queue and Reorder, a labelled "Speaker" route button, and working EQ. Still no Shuffle or Repeat, and no way back to the library window from inside it. |
| N26 | Search | `screenshots/ipad-r1/17-ipad-search.png` | 2 | keep | Clear promise card. |
| N27 | Search results | `screenshots/ipad-r1/17b-ipad-search-typo.png` | 3 + typing | simplify | `harbr` finds the song, the album and lyric matches. Results are one stacked column on a wide canvas, with no Artists group. The iPhone two-word typo case (iPhone M4) was not re-run because text entry timed out on this run. |
| N28 | Add Music | `screenshots/ipad-r1/18-ipad-add-music.png` | 2 | simplify | Complete and honest. The sidebar label "Import Music" does not match the page title "Add Music". "Add Sample Lossless Album" is still offered after import. |
| N29 | Pair with Mac sheet | `screenshots/ipad-r1/18b-ipad-add-music-sync-from-mac.png`, `screenshots/ipad-r1/20b-ipad-mac-sync-pair.png`, `screenshots/ipad-r1/21b-ipad-settings-pair.png` | 3 | keep | Opens from all three entry points on iPad. There is a large empty area under the status card. |
| N30 | Wi-Fi Transfer (pushed) | `screenshots/ipad-r1/19-ipad-wifi-transfer.png` | 3 | fix | Copy Address has a blank leading area (the icon does not render), so the label is off-center. The dock is hidden (B1). |
| N31 | Mac Sync | `screenshots/ipad-r1/20-ipad-mac-sync.png` | 2 | simplify | The toolbar "+" duplicates the in-page "Pair with Mac" button, and sits after the window button. |
| N33 | Settings | `screenshots/ipad-r1/21-ipad-settings.png`, `screenshots/ipad-r1/21d-ipad-settings-bottom.png` | 2 | simplify | A single column on iPad. It repeats sidebar destinations (Import from Files, Pair with Mac, Wi-Fi Transfer). Every row opened correctly. |
| N34 | Appearance | `screenshots/ipad-r1/22-ipad-appearance.png`, `screenshots/ipad-r1/22b-ipad-appearance-locked-tap.png` | 3 | keep | Locked accents are shown at full color with a "Supporter" lock badge, and tapping one opens Supporter. This is the right pattern, and it contradicts the greyed-out style in N35. |
| N35 | Appearance and Supporter sheet | `screenshots/ipad-r1/25-ipad-supporter.png`, `screenshots/ipad-r1/25b-ipad-supporter-locked-accent.png`, `screenshots/ipad-r1/25c-ipad-supporter-locked-items.png` | 3 | fix | No Done button. Locked themes, icons and styles are grey, low-contrast text with no preview. After picking a free accent, the sheet's own tint stays blue while the app behind it turns vermilion. |
| N36 | Playback settings | `screenshots/ipad-r1/23-ipad-playback-settings.png` | 3 | keep | Per-Output EQ and Sleep Timer both open on iPad. The dock is hidden (B1). |
| N37 | Sync Scope sheet | `screenshots/ipad-r1/21c-ipad-settings-scope.png` | 3 | fix | Save but no Cancel. Leaving without saving needs a swipe. |
| N38 | Wi-Fi Transfer sheet (Settings) | `screenshots/ipad-r1/19b-ipad-settings-wifi-transfer.png` | 3 | fix | No Done button. Same off-center Copy Address. The Settings row behind it shows a truncated address. |
| N39 | Storage and Privacy | `screenshots/ipad-r1/24-ipad-storage.png` | 3 | keep | Clear and honest. The dock is hidden (B1). |
| N40 | Landscape Home | `screenshots/ipad-r1/26-ipad-landscape-home.png` | rotate | keep | The wide dock with full transport, lyrics and queue is excellent. Nothing is clipped or overlapping. |
| N41 | Landscape Now Playing | `screenshots/ipad-r1/27-ipad-landscape-now-playing.png`, `screenshots/ipad-r1/27b-ipad-landscape-now-playing-upnext.png` | rotate + 1 | fix | A grey band behind the transport makes the left column two-toned. In Lyrics mode the band runs across the right panel too. The artwork shrinks to about 220pt while space is wasted. The heart stays empty for a Loved track. |

## 4. Graph Simplification Proposals

| ID | Proposal | Before -> After |
|---|---|---|
| S1 | Keep the docked mini player and the Open Now Playing toolbar item on every pushed screen, so Album Detail shows the dock as soon as Play is pressed. | Pause right after starting an album from Album Detail: 2 (Back, dock Pause), and no feedback before that -> 1 (dock Pause in place). Open Now Playing from Album Detail: 2 -> 1. |
| S2 | Present EQ and Sleep Timer from inside the Now Playing sheet, not from the app root. | Open EQ while in Now Playing: impossible from the sheet. Workaround: swipe down, Settings, Playback, Per-Output EQ = 4 plus a swipe -> 1. Sleep Timer: same 4 plus a swipe -> 1. |
| S3 | Add Shuffle and Repeat to the Now Playing transport (sheet and window). | Turn on shuffle mid-playback: 4 (dismiss, Albums, album, Shuffle, which restarts the queue) -> 1. Repeat: not possible -> 1. |
| S4 | Replace the embedded `QueueAndSavedQueuesSheet` in the right panel with the panels the Now Playing window already uses (`IPadDefaultUpNextPanel`, `IPadDefaultSavedQueuesPanel`). | Controls in the panel header: 9 (outer segmented 3, Edit, Save, Done, inner segmented 2, Clear) -> 5 (segmented 3, Save Queue, Reorder). Save the current queue: 3 entry points -> 1. |
| S5 | Add a Done button and Esc support to the Now Playing sheet, Supporter, Wi-Fi Transfer (Settings) and Sync Scope. | Close Now Playing with a pointer or keyboard: not possible (swipe only) -> 1 click or Esc. |
| S6 | Add lyrics and queue buttons and a progress hairline to the portrait dock, matching landscape. | Show lyrics from any screen in portrait: 2 (dock, Lyrics segment) -> 1. Show the queue: 2 -> 1. |
| S7 | Make Songs a `Table` with sortable column headers on iPad. | Sort songs by album: 2 (sort button, menu item) -> 1 (column header). |
| S8 | Make Settings two-column on iPad (categories on the left, detail on the right), and drop rows that duplicate sidebar items. | Move from Appearance to Playback: 2 (Back, Playback) -> 1. Settings rows: 14 -> 9. |
| S9 | Rename the sidebar "Import Music" to "Add Music", and hide "Try Sample Music" / "Add Sample Lossless Album" once the sample is imported. | Import entry points with different names: 3 (sidebar, Settings Library & Import, empty state) -> 1 name in 2 places. Taps unchanged (2). |
| S10 | Hide empty Home sections until they have content, and hide Albums while it mirrors Recently Added. | Scroll needed to see all Home content on a new library: about 1.5 screens -> 1. |

## 5. Ranked Fix List

### Blocker

**B1. The mini player dock and the Open Now Playing button disappear on every pushed screen** `[iPad-specific]`
- Where: N7 Album Detail, N30 Wi-Fi Transfer, N34 Appearance, N36 Playback, N39 Storage. Screenshots: `screenshots/ipad-r1/11b-ipad-album-detail-no-dock.png`, `screenshots/ipad-r1/19-ipad-wifi-transfer.png`, `screenshots/ipad-r1/24-ipad-storage.png`. For comparison, the Albums root shows the dock: `screenshots/ipad-r1/11-ipad-mini-player.png`.
- What is wrong:
  - Pressing Play, Shuffle or a track on Album Detail starts audio (play counts rose to 19 and the dock appeared after going back), but the screen shows nothing.
  - There is no dock, no now-playing row indicator and no toolbar Now Playing button.
  - The user cannot pause or open Now Playing without first leaving the screen.
- Expected fix:
  - In `iPad/IPadWorkspaceView.swift:173`, move `IPadMiniPlayerDockBar` out of the `NavigationStack`'s `.safeAreaInset`, so it no longer depends on the root destination. Attach it to the `NavigationSplitView` detail column (outside the stack), or as a split-level bottom inset.
  - Move `workspaceToolbar` so the Now Playing item stays on pushed views too: give pushed destinations the same toolbar item, or use a stack-level toolbar.
  - Add a now-playing indicator (speaker glyph and accent title) to the current row in `Library/AlbumDetailView.swift` and `Library/SongsListView.swift`.

**B2. EQ and Sleep in the iPad Now Playing sheet do nothing, then fire after the sheet closes** `[iPad-specific]` (same root cause as iPhone B1)
- Where: N19 and N41. Screenshots: `screenshots/ipad-r1/12d-ipad-now-playing-stuck-pause.png` (after tapping EQ, then Sleep: no change), `screenshots/ipad-r1/16-ipad-sleep-timer.png` (the Sleep Timer that appeared over Albums after the swipe-down). The AirPlay tap also produced no picker (`screenshots/ipad-r1/16b-ipad-airplay.png`), but that may only be the simulator having no routes.
- What is wrong:
  - `onOpenEQ` and `onOpenSleepTimer` set `container.activeSheet`. That value is presented by the root `.sheet(item: $container.activeSheet)` at `App/SonoKeepMobileApp.swift:462`.
  - The root sheet cannot present while the Now Playing sheet (`iPad/IPadWorkspaceView.swift:199`) is already up.
  - The request stays queued and fires once Now Playing is dismissed, so a sheet appears that the user did not just ask for.
  - The same buttons work in the separate Now Playing window (`screenshots/ipad-r1/28b-ipad-now-playing-window-eq.png`).
- Expected fix:
  - Give `IPadNowPlayingSplitView` (`iPad/IPadNowPlayingSplitView.swift:649`, `:665`) its own local `@State` sheet item, and present `PerRouteEQSheet` and the Sleep Timer from inside the Now Playing sheet.
  - Never route sheet requests from a presented sheet through `container.activeSheet`.
  - Clear any queued `activeSheet` when the presenting sheet goes away.

### Major

**M1. The Now Playing sheet has no close control** `[iPad-specific]`
- Where: N19, N41. Screenshot: `screenshots/ipad-r1/12-ipad-now-playing.png`.
- What is wrong:
  - The header has only "Open in Window". The only way out is a swipe-down on the header, which pointer and keyboard users cannot discover.
  - The only "Done" on screen belongs to the embedded queue sheet in the right panel, and does not dismiss Now Playing.
  - `IPadNowPlayingSplitView.topBar` already supports `actions.onDismiss`, but the iPad builder in `App/SonoKeepMobileApp.swift` (the `iPadNowPlaying:` closure) never sets it.
- Expected fix: pass `onDismiss` from `IPadWorkspaceView` to set `isPresentingNowPlaying = false`. Show a "Done" or chevron button at the leading edge of the header, and bind Esc with `.keyboardShortcut(.cancelAction)`.

**M2. The right panel embeds the whole iPhone queue sheet** `[iPad-specific]`
- Where: N19, N20. Screenshots: `screenshots/ipad-r1/12-ipad-now-playing.png`, `screenshots/ipad-r1/13-ipad-now-playing-saved-queues.png`.
- What is wrong:
  - Below the panel's own "Up Next / Saved Queues / Lyrics" control there is a second navigation bar (Edit, Queue, Save icon, Done) and a second "Up Next / Saved Queues" control.
  - Save appears three times on the Saved Queues tab.
  - The cause is `upNext:` and `savedQueues:` in `App/SonoKeepMobileApp.swift`, which pass `QueueAndSavedQueuesSheet(controller:initialTab:)`.
- Expected fix: use `IPadDefaultUpNextPanel` and `IPadDefaultSavedQueuesPanel` (`iPad/IPadNowPlayingSplitView.swift:762`, `:882`), which the Now Playing window already renders cleanly (`screenshots/ipad-r1/28-ipad-now-playing-window.png`). Alternatively, give `QueueAndSavedQueuesSheet` an `embedded` mode with no navigation bar, no tab picker and no Done button.

**M3. No Shuffle or Repeat in iPad Now Playing** `[Shared with iPhone]` (iPhone M2)
- Where: N19, N25, N41.
- What is wrong:
  - The transport is previous, play, next. The secondary row is AirPlay, EQ, Sleep.
  - There is no shuffle or repeat toggle in the sheet, the separate window or the dock.
- Expected fix: in `iPad/IPadNowPlayingSplitView.swift` around the transport (`:588` to `:613`), use shuffle, previous, play/pause, next, repeat, with toggled states shown in the accent color. Add the same pair to `IPadMiniPlayerDockBar` in landscape.

**M4. Play state gets stuck on Pause after the queue ends, and the queue row disagrees with the transport** `[Shared with iPhone]` (iPhone M3)
- Where: N19. Screenshots: `screenshots/ipad-r1/12-ipad-now-playing.png` (transport shows Play, but the Harbor Night row shows pause bars), `screenshots/ipad-r1/12d-ipad-now-playing-stuck-pause.png` (Pause at `0:06 / -0:00` after the last track ended).
- Expected fix: in `Playback/MobilePlaybackController.swift`, when the queue is exhausted, set `isPlaying = false` and seek the last item to 0. Have the queue row indicator read the same `isPlaying` value as the transport.

**M5. The Love heart does not reflect loved state** `[iPad-specific]` (iPhone reported that Love works)
- Where: N19, N41. Screenshot: `screenshots/ipad-r1/27-ipad-landscape-now-playing.png`. The heart is empty, yet Harbor Night is listed under Home > Loved in `screenshots/ipad-r1/26-ipad-landscape-home.png`.
- What is wrong:
  - `onToggleLove` updates `libraryStore` (`App/SonoKeepMobileApp.swift:136`).
  - The heart reads `state.currentTrack.isLoved`, a copy of `playback.currentTrack` that is never refreshed (`iPad/IPadNowPlayingSplitView.swift:488`).
  - The first tap seems to do nothing, so users tap again and toggle Love off.
- Expected fix: after `toggleLoved`, update `playback.currentTrack` (or look up `isLoved` from the store by track ID) so `IPadNowPlayingState` publishes the new value. Animate the fill.

**M6. Library content is mostly stretched phone layouts** `[iPad-specific]`
- Where: N7, N10, N11, N12, N15, N17. Screenshots: `screenshots/ipad-r1/05-ipad-album-detail.png`, `screenshots/ipad-r1/07-ipad-artists.png`, `screenshots/ipad-r1/07b-ipad-artist-detail.png`, `screenshots/ipad-r1/08-ipad-songs.png`, `screenshots/ipad-r1/10-ipad-browse.png`.
- What is wrong:
  - Songs is a one-column list.
  - Artists, Genres and Composers are chevron lists at full width.
  - Album Detail stacks centered art above the track list.
  - Artist Detail shows albums as a single list row and wraps Play All in a card.
  - Only the Albums grid and the shell feel native to iPad.
- Expected fix:
  - `Library/SongsListView.swift`: use `Table` with sortable Title, Artist, Album and Time columns when `horizontalSizeClass == .regular`.
  - `Library/AlbumDetailView.swift`: in regular width, put the artwork (about 280pt) on the left, with title, metadata, Play and Shuffle on the right, and the track list below at full width.
  - `Library/ArtistsListView.swift` (`ArtistDetailView`): show albums as a `LazyVGrid` of tiles and remove the card around Play All.
  - `Library/GenresAndComposersView.swift`, `Library/ArtistsListView.swift`: use an adaptive tile grid, or a list with a section index, in regular width.

**M7. The whole app re-renders at the playback tick rate and rebuilds the iPad main menu about ten times a second** `[iPad-specific]`
- Where: any screen during playback. Evidence: the system log showed `_UIMainMenuBaseMenuRequestAction` / `_UIBaseMenuDidInvalidateNotificationAction` pairs every ~100 ms while a track played. The UI test runner hit "main thread execution timed out" twice on Search.
- What is wrong:
  - `SonoKeepMobileApp`'s root body reads `IPadNowPlayingState(from: playback)` (`App/SonoKeepMobileApp.swift:228`), including `currentTime`.
  - The result feeds `keyboardCommandActions`, which is published with `focusedSceneValue` (`iPad/MobileKeyboardCommands.swift:320`).
  - Every time tick therefore invalidates the root view tree and the `MobileKeyboardCommands` menu.
  - This costs battery and scroll smoothness on iPad, and makes keyboard menus flicker.
- Expected fix:
  - Keep `currentTime` out of the root. Give the scrubber and dock their own small observed object (or a `TimelineView`).
  - Build `MobileKeyboardCommandActions` only from values that change rarely (`isPlaying`, whether a track exists), and seek using a reference that is read at call time.

**M8. The invalid SF Symbol `list.bullet.rectangle.stack` renders as nothing** `[Shared with iPhone]` (iPhone M1)
- Where: N4 (Saved Queues row has no icon, `screenshots/ipad-r1/02c-ipad-customize-home.png`), N20 (empty-state icon missing, `screenshots/ipad-r1/13-ipad-now-playing-saved-queues.png`), and the panel icon in `iPad/IPadNowPlayingSplitView.swift:24`.
- Expected fix: replace it everywhere with a symbol that exists, such as `list.bullet.rectangle` or `rectangle.stack`, and add a unit test that checks each symbol name with `UIImage(systemName:) != nil`.

**M9. Sheets without a close button, and a Supporter sheet that does not match Appearance** `[Shared with iPhone]` (iPhone M5, extended on iPad)
- Where: N35 (`screenshots/ipad-r1/25-ipad-supporter.png`, `screenshots/ipad-r1/25c-ipad-supporter-locked-items.png`), N38 (`screenshots/ipad-r1/19b-ipad-settings-wifi-transfer.png`), N37 (`screenshots/ipad-r1/21c-ipad-settings-scope.png`).
- What is wrong:
  - Appearance and Supporter has no Done button.
  - The Wi-Fi Transfer sheet opened from Settings has no Done button, even though closing it is what stops the server.
  - Sync Scope has Save but no Cancel.
  - The Supporter sheet shows locked themes, icons and styles as grey, low-contrast text. The Appearance page (`screenshots/ipad-r1/22-ipad-appearance.png`) shows the same kind of locked item at full color with a "Supporter" lock badge, so the two screens contradict each other.
- Expected fix:
  - `Store/SupporterView.swift`, `Import/WiFiBrowserTransferView.swift` and the Sync Scope view: add a `.confirmationAction` Done, or a `.cancellationAction` Cancel next to Save.
  - In `SupporterView`, render locked rows the way `Settings/MobileAppearanceSettingsView.swift` does, at full contrast with a lock badge, plus a small preview.

### Minor

**m1. Home wastes the iPad width and repeats content** `[Shared with iPhone]` (iPhone m2)
- Where: N2, `screenshots/ipad-r1/02-ipad-home-sidebar.png`.
- What is wrong: Recently Added and Albums show the same tile, the fixed-size tiles leave most of each row empty, and four empty sections show placeholder sentences.
- Fix in `Home/MobileHomeView.swift`:
  - Use an adaptive shelf with more tiles per row in regular width.
  - Hide Albums while it equals Recently Added.
  - Hide empty sections until they have content (S10).

**m2. Album Detail header hairline and inline title** `[Shared with iPhone]` (iPhone m5)
- Where: N7, `screenshots/ipad-r1/05-ipad-album-detail.png`.
- What is wrong: a hairline starts about 250pt in from the left under the toolbar.
- Fix in `Library/AlbumDetailView.swift`: remove the custom divider, or make it full width.

**m3. Navigation titles switch between inline and large** `[iPad-specific]`
- Where: N2 and N5.
- What is wrong: before playback, Home and Albums used inline titles (`screenshots/ipad-r1/02-ipad-home-sidebar.png`, `screenshots/ipad-r1/04-ipad-albums.png`). After playback, the same screens show large titles (`screenshots/ipad-r1/26-ipad-landscape-home.png`). Songs, Genres and Playlists always use large titles.
- Fix: set one `.navigationBarTitleDisplayMode` for root destinations in `iPad/IPadWorkspaceView.swift` `detailBody`.

**m4. The Tag Editor title and height** `[Shared with iPhone]`
- Where: N9, `screenshots/ipad-r1/06-ipad-tag-editor.png`.
- What is wrong: opened from "Edit Album Tags", the sheet is titled "Edit 4 Songs", and the form sheet ends at Year with no scroll hint.
- Fix: title it "Edit Album" in album context, and use `.presentationSizing(.page)` on iPad so all fields fit.

**m5. Smart Playlist rule rows** `[Shared with iPhone]` (iPhone m6)
- Where: N14, `screenshots/ipad-r1/09b-ipad-smart-playlist-editor.png`.
- What is wrong: Field and Condition are stacked with no separation, and there is no delete control.
- Fix in `Library/SmartPlaylistEditorView.swift`: in regular width, put Field, Condition and Value on one row, with a minus button to delete the rule.

**m6. Customize Home rows** `[Shared with iPhone]` (iPhone m3)
- Where: N4.
- What is wrong: remove, toggle and drag on every row is redundant, and "Add Smart Playlist Section" is disabled with no reason given.
- Fix in `Home/HomeSectionEditorSheet.swift`: drop the remove button (keep the toggle and drag), and add the footer "Create a smart playlist first."

**m7. Mac Sync toolbar duplicates Pair with Mac** `[iPad-specific]`
- Where: N31, `screenshots/ipad-r1/20-ipad-mac-sync.png`.
- What is wrong: the "+" button sits after the window button and does the same thing as the page's "Pair with Mac".
- Fix: remove the toolbar "+" while unpaired, or show it only when one Mac is already paired, as "Pair Another Mac".

**m8. Settings is one long column that repeats sidebar items** `[iPad-specific]`
- Where: N33, `screenshots/ipad-r1/21-ipad-settings.png`.
- What is wrong: Import from Files, Pair with Mac and Browser Wi-Fi Transfer duplicate the Import Music and Mac Sync sidebar destinations.
- Fix: S8.

**m9. Wi-Fi Transfer "Copy Address" is off-center** `[Shared with iPhone]` (iPhone m11)
- Where: N30, N38.
- What is wrong: the `doc.on.doc` icon does not render in the prominent style.
- Fix in `Import/WiFiBrowserTransferView.swift:36`: show the icon or use a text-only label, and keep the screen awake while the server runs.

**m10. Landscape Now Playing is two-toned and wastes space** `[iPad-specific]`
- Where: N41, `screenshots/ipad-r1/27-ipad-landscape-now-playing.png`.
- What is wrong: the transport sits on a grey band that does not match the top of the column, and in Lyrics mode the band runs across the right panel too. The artwork shrinks to about 220pt.
- Fix in `iPad/IPadNowPlayingSplitView.swift` (`leadingColumn`): use one background for the whole column, and size the artwork from the available height.

**m11. Now Playing secondary controls are inconsistent** `[Shared with iPhone]` (iPhone m9)
- Where: N19 vs N25.
- What is wrong:
  - In the sheet, AirPlay is a bare icon while EQ and Sleep are pills. In the window, AirPlay is a labelled "Speaker" pill.
  - The telemetry pill ends in an unlabeled, low-contrast "· -3.4 dB" with a doubled separator.
- Fix: use `IPadDefaultAirPlayButton` styling in both, and label the gain ("Loudness -3.4 dB").

**m12. Lyrics use phone-sized type on iPad** `[iPad-specific]`
- Where: N21, `screenshots/ipad-r1/14-ipad-now-playing-lyrics.png`.
- Fix in `IPadDefaultLyricsPanel` / `LyricsView`: in regular width, use `.title2` for the active line, `.title3` for the others, and more line spacing.

**m13. The portrait dock is thinner than the landscape dock** `[iPad-specific]`
- Where: N18.
- What is wrong: portrait shows only play and next, with no progress (`screenshots/ipad-r1/11-ipad-mini-player.png`). Landscape adds previous, format, lyrics and queue (`screenshots/ipad-r1/26-ipad-landscape-home.png`).
- Fix in `IPadMiniPlayerDockBar` (`iPad/IPadWorkspaceView.swift:396`): always show lyrics and queue in regular width, and add a 2pt progress line along the top edge.

**m14. The EQ sheet is a phone layout** `[Shared with iPhone]` (iPhone M7, m8)
- Where: N22, `screenshots/ipad-r1/15-ipad-eq.png`.
- What is wrong: ten horizontal sliders are stacked in a small form sheet, and they look active while the EQ is off.
- Fix in `Playback/PerRouteEQSheet.swift`: in regular width, use a row of ten vertical faders with `.presentationSizing(.page)`, and apply `.disabled(!isEnabled)` to the bands.

**m15. Search results do not use the width** `[iPad-specific]`
- Where: N27, `screenshots/ipad-r1/17b-ipad-search-typo.png`.
- What is wrong: Songs, Albums and Lyrics stack in one column, and there is no Artists group.
- Fix in `Search/MobileSearchView.swift`: in regular width, put a Top Result and Songs on the left with Albums and Artists on the right, and add an Artists section.

### Nit

**n1. Import naming** `[Shared with iPhone]` (iPhone m12)
- The sidebar says "Import Music", the page says "Add Music", and the empty state says "Add your music".
- Fix: S9.

**n2. Album tile truncation** `[Shared with iPhone]` (iPhone m4)
- Tiles truncate the artist ("SonoKeep Studio E...") next to the year (`screenshots/ipad-r1/04-ipad-albums.png`).
- Fix: put the year on its own line.

**n3. Duplicate names across different settings** `[Shared with iPhone]`
- "Graphite" is both an accent and a theme, and "Vermilion" is both an accent and an app icon.
- Fix: rename the theme to "Graphite Dark" and the icon to "Vermilion Dial".

**n4. Window options menu label** `[iPad-specific]`
- "New Now Playing Window" wraps onto two lines (`screenshots/ipad-r1/12b-ipad-window-options.png`).
- Fix: shorten it to "Now Playing Window". The separate window also has no way back to the library window. Add a "Show Library" toolbar button that calls `openWindow(id:)` for the main scene.

**n5. Empty space in the Pair with Mac sheet** `[iPad-specific]`
- The status card occupies the top third of the sheet, and the rest is empty (`screenshots/ipad-r1/18b-ipad-add-music-sync-from-mac.png`).
- Fix: use `.presentationSizing(.form)` with a content-fitted height, or add a short "How pairing works" section.

**n6. Supporter sheet tint lags the chosen accent** `[iPad-specific]`
- After picking Vermilion, the app behind turns vermilion but the sheet's own rows stay blue (`screenshots/ipad-r1/25b-ipad-supporter-locked-accent.png`).
- Fix: apply `.tint(effectiveAccent)` inside `SupporterView`.
