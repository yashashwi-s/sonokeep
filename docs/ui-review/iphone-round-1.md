# SonoKeep Mobile: iPhone UI Review, Round 1

- Device: iPhone 18 Pro simulator, iOS 27.0 (`B69AE1A1-8B36-4026-B829-4483F1CBF113`)
- Build: installed `audio.sonokeep.mac`, version 1.2.0, cold start with an empty library, then the sample album
- Method: driven by hand through `agent-device` (taps, scrolls, text entry) and checked against the SwiftUI sources in `iOS/Sources/`. No code was changed and nothing was built.
- Screenshots: 42 PNGs in `screenshots/iphone-r1/`
- Host note: the simulator was very slow during this session (slow accessibility snapshots, some taps taking seconds to register). Every "dead control" finding below was checked against the source before being reported, so none of them is a lag artifact.

## 1. Summary and Verdict

**Verdict: not ready to ship on iPhone. One blocker and several majors must be fixed first.**

The foundation is strong. The app uses native iOS 26/27 SwiftUI chrome throughout: Liquid Glass toolbars, a native tab bar with a bottom accessory mini player, inset grouped lists, system sheets and system menus. There are no fake glass effects, neon glows, gradients, emoji in the UI chrome, exclamation marks, or banned marketing words (a source grep for `seamless|powerful|elevate|reimagin` and for gradient or shadow modifiers found nothing). The copy is calm, specific and honest. The Apple Music DRM disclaimer, the privacy statement and the Supporter "every functional feature is free" wording are all good.

The main problems:

- **Sheet routing is broken while Settings is open.** Settings, Add Music and Mac Sync are shown as sheets from the tab shell. About ten actions inside them try to open a *different* root-level sheet, which iOS refuses to present on top. As a result, Supporter, Pair with Mac, Sync Scope, Wi-Fi Transfer, Per-Output EQ, Sleep Timer and every locked Supporter accent or theme do nothing when tapped. Worse, the queued sheet then pops up unexpectedly after Settings is closed. **The $14.99 Supporter purchase cannot be reached from Settings on iPhone.**
- **An invalid SF Symbol (`list.bullet.rectangle.stack`)** makes the Queue button in Now Playing invisible and leaves icons missing in Customize Home and in the Saved Queues empty state.
- **Now Playing has no Shuffle control,** while Sleep Timer and Queue each appear twice.
- **Playback can get stuck showing Pause** at `0:06 / -0:00` after the queue ends.
- **The "instant fuzzy search" fails on simple two-word typos** such as `harbr nite`.

| Severity | Count |
|---|---|
| blocker | 1 |
| major | 7 |
| minor | 16 |
| nit | 12 |
| **total** | **36** |

## 2. Interaction Graph

Tap counts are measured from launch with a populated library, which opens on Home. Empty State nodes are measured from a cold start. Red dashed edges are controls that currently do nothing.

```mermaid
flowchart TD
    N1["N1 Empty State (cold start)"]
    N2["N2 Pair with Mac sheet"]
    N3["N3 Home tab"]
    N4["N4 Customize Home sheet"]
    N5["N5 Library root"]
    N6["N6 Albums grid"]
    N7["N7 Album Detail"]
    N8["N8 Album actions menu"]
    N9["N9 Tag Editor sheet (Edit 4 Songs)"]
    N10["N10 Artists"]
    N11["N11 Songs"]
    N12["N12 Playlists (empty)"]
    N13["N13 New Smart Playlist sheet"]
    N14["N14 Genres"]
    N15["N15 Folders"]
    N16["N16 MiniPlayerBar"]
    N17["N17 Now Playing (full screen)"]
    N18["N18 Queue sheet: Up Next"]
    N19["N19 Queue sheet: Saved Queues"]
    N20["N20 Equalizer sheet"]
    N21["N21 Lyrics (inline in Now Playing)"]
    N22["N22 Sleep Timer sheet"]
    N23["N23 Search tab"]
    N24["N24 Add Music hub sheet"]
    N25["N25 Wi-Fi Transfer"]
    N26["N26 Settings sheet"]
    N27["N27 Appearance"]
    N28["N28 Playback settings"]
    N29["N29 Storage and Privacy"]
    N30["N30 Supporter sheet (Appearance and Supporter)"]
    N31["N31 Mac Sync status sheet"]

    N1 -->|"tap From your Mac"| N2
    N2 -->|"tap Cancel"| N1
    N1 -->|"tap Try sample music"| N3
    N1 -->|"tap From Files"| FILES["System file importer"]
    N3 -->|"tap sliders icon"| N4
    N4 -->|"Cancel or Done"| N3
    N3 -->|"tab Library"| N5
    N3 -->|"tab Search"| N23
    N3 -->|"toolbar +"| N24
    N3 -->|"toolbar Mac icon"| N31
    N3 -->|"toolbar gear"| N26
    N3 -->|"tap album tile"| N7
    N5 -->|"tap Albums"| N6
    N6 -->|"tap album"| N7
    N7 -->|"tap ellipsis"| N8
    N8 -->|"Edit Album Tags"| N9
    N9 -->|"Cancel"| N7
    N5 -->|"tap Artists"| N10
    N5 -->|"tap Songs"| N11
    N5 -->|"tap Playlists"| N12
    N12 -->|"New Smart Playlist"| N13
    N13 -->|"Cancel"| N12
    N5 -->|"tap Genres"| N14
    N5 -->|"tap Folders"| N15
    N11 -->|"tap a track"| N16
    N7 -->|"tap Play or a track"| N16
    N16 -->|"tap bar"| N17
    N17 -->|"chevron down"| N16
    N17 -->|"top right list icon"| N18
    N17 -.->|"bottom queue icon (invisible)"| N18
    N18 -->|"segment Saved Queues"| N19
    N19 -->|"Done"| N17
    N17 -->|"EQ icon"| N20
    N17 -->|"quote bubble"| N21
    N21 -->|"quote bubble again"| N17
    N17 -->|"moon icon"| N22
    N17 -->|"timer icon (duplicate)"| N22
    N17 -->|"heart"| N17
    N24 -->|"Transfer from Web Browser"| N25
    N24 -->|"Import Audio Files or Link or Copy Folder"| FILES
    N24 -.->|"Sync from your Mac (dead while sheet open)"| N2
    N26 -->|"Appearance"| N27
    N26 -->|"Playback"| N28
    N26 -->|"Storage and Privacy"| N29
    N26 -.->|"SonoKeep Supporter (dead)"| N30
    N26 -.->|"Pair with Mac (dead)"| N2
    N26 -.->|"Browser Wi-Fi Transfer (dead)"| N25
    N27 -.->|"tap locked accent or theme (dead)"| N30
    N28 -.->|"Per-Output EQ (dead)"| N20
    N28 -.->|"Sleep Timer (dead)"| N22
    N26 -->|"Done, then queued sheet pops up unasked"| N30
    N31 -->|"Pair with Mac or +"| N2

    classDef broken stroke:#c0392b,stroke-width:2px,stroke-dasharray:4 3;
    class N30 broken;
```

## 3. Screen-by-Screen Audit

| Node | Screen | Screenshot | Taps from Launch | Verdict | Notes |
|---|---|---|---|---|---|
| N1 | Empty State | `screenshots/iphone-r1/01-empty-state.png` | 0 | keep | Calm, clear three-choice card with good 44pt+ rows. No title in the nav bar, and the toolbar repeats two of the three choices (+ and Mac icon). |
| N2 | Pair with Mac sheet | `screenshots/iphone-r1/02-mac-pairing.png` | 1 | fix | Clear copy, but it is a full-height sheet showing only a spinner card. There is no timeout, troubleshooting step or manual fallback. The 6-digit entry could not be checked because no Mac was on the network. |
| N3 | Home | `screenshots/iphone-r1/03-home.png`, `screenshots/iphone-r1/03b-home-scrolled.png` | 0 | simplify | Small inline title, unlike the large titles in Library and Search. Four toolbar icons. Recently Added and Albums show identical content. Four empty placeholder sections on a fresh library. |
| N4 | Customize Home | `screenshots/iphone-r1/04-home-customize.png` | 1 | fix | Saved Queues icon missing (invalid symbol). "This Time Last..." is truncated. Remove, toggle and drag on every row is redundant. The disabled "Add Smart Playlist Section" is unexplained. |
| N5 | Library root | `screenshots/iphone-r1/05-library-root.png` | 1 | keep | Clean native list. Re-tapping the tab pops back to root. VoiceOver reads "1 items". |
| N6 | Albums grid | `screenshots/iphone-r1/06-albums.png` | 2 | fix | Filter chips are cut off at the right edge with no scroll cue. An "Albums" chip inside the Albums screen is confusing. The artist name is truncated. |
| N7 | Album Detail | `screenshots/iphone-r1/07-album-detail.png` | 3 | keep | Good Play/Shuffle pair and an honest format footer (WAV · 16-bit / 44.1 kHz). The header hairlines are inset oddly. |
| N8 | Album actions menu | `screenshots/iphone-r1/07-album-detail.png` (menu visible on device) | 4 | keep | Native menu, well grouped, destructive item last in red. |
| N9 | Tag Editor | `screenshots/iphone-r1/19-tag-editor.png`, `screenshots/iphone-r1/19b-tag-editor-scrolled.png` | 5 | fix | Reachable, but buried. Track and Disc fields have no visible labels once filled. Artwork buttons are under 44pt. "Multiple Values" and "Mixed" are used for the same idea. |
| N10 | Artists | `screenshots/iphone-r1/08-artists.png` | 2 | keep | Clean. Albums and Songs have sort buttons but Artists has none. |
| N11 | Songs | `screenshots/iphone-r1/09-songs.png` | 2 | keep | Clean. The playing row has no now-playing indicator. No row ellipsis, unlike Album Detail. |
| N12 | Playlists (empty) | `screenshots/iphone-r1/10-playlists.png` | 2 | keep | Good ContentUnavailable state with two clear actions. |
| N13 | Smart Playlist editor | `screenshots/iphone-r1/10b-smart-playlist-editor.png` | 3 | fix | Field and Condition pickers are cramped (about 28pt each). No visible way to delete a rule. Jargon toggles ("Whole Albums Mode", "Exclude Offline Tracks"). |
| N14 | Genres (Composers is the same pattern, not visited) | `screenshots/iphone-r1/11-browse-more.png` | 2 | keep | Clean. |
| N15 | Folders | `screenshots/iphone-r1/11b-folders.png` | 2 | keep | Clean. |
| N16 | MiniPlayerBar | `screenshots/iphone-r1/12-mini-player.png` | 3 | keep | Native tab bar accessory with no overlap with the tab bar or safe area. Pause and next are large enough. It showed Pause after the queue had ended (see M3). |
| N17 | Now Playing | `screenshots/iphone-r1/13-now-playing.png`, `screenshots/iphone-r1/13b-now-playing-loved.png` | 4 | fix | No Shuffle. Sleep Timer appears twice. The Queue button is invisible in the bottom row's empty fifth slot. The telemetry pill has an unlabeled "-3.4 dB". There is a large empty gap above the scrubber. Love works. |
| N18 | Queue: Up Next | `screenshots/iphone-r1/14-queue-saved.png` | 5 | simplify | "Up Next" lists tracks that already played. Save appears twice. The footer is clipped at the medium detent. |
| N19 | Queue: Saved Queues | `screenshots/iphone-r1/14b-saved-queues.png` | 6 | fix | The title changes and jumps from centered to leading. The empty-state icon is missing (invalid symbol). Save appears twice. |
| N20 | Equalizer | `screenshots/iphone-r1/15-eq.png`, `screenshots/iphone-r1/15b-eq-scrolled.png` | 5 | fix | Sliders look active while EQ is off. Output Route is shown three times. Headphone options appear on Speaker. Very long list of 10 sliders. |
| N21 | Lyrics | `screenshots/iphone-r1/16-lyrics.png`, `screenshots/iphone-r1/16b-lyrics-playing.png` | 5 | keep | Synced highlighting works and reads well. The format pill is hidden in lyrics mode. |
| N22 | Sleep Timer | `screenshots/iphone-r1/17-sleep-timer.png` | 5 | fix | Subtitles are in accent blue (low contrast). Blurred transport controls show through the glass sheet. Two entry points. |
| N23 | Search | `screenshots/iphone-r1/18a-search-empty.png`, `screenshots/iphone-r1/18-search.png`, `screenshots/iphone-r1/18c-search-harbr-nite.png` | 1 | fix | Single-word typos work (`drftwood`, `quiet harbr`). Two-word typos fail (`harbr nite`, `harbor nite`) and return an unrelated lyric. No Top Result. Clear (x) and cancel buttons work. |
| N24 | Add Music hub | `screenshots/iphone-r1/20-import-hub.png`, `screenshots/iphone-r1/20b-import-hub-scrolled.png` | 1 | simplify | Honest DRM copy and format list. "Sync from your Mac" is dead while this sheet is open (code path as in B1). Still offers the sample album after it was imported. |
| N25 | Wi-Fi Transfer | `screenshots/iphone-r1/21-wifi-transfer.png` | 2 | fix | Clear address and stop control. The Copy Address icon is missing and its text is off-center. Nothing keeps the screen awake, so auto-lock stops the server. |
| N26 | Settings | `screenshots/iphone-r1/22-settings.png`, `screenshots/iphone-r1/22b-settings-2.png`, `screenshots/iphone-r1/22d-settings-pair-dead.png` | 1 | fix | Five import rows duplicate the Add Music hub. Six dead rows (B1). Sync toggles shown while not paired. About shows only the version. |
| N27 | Appearance | `screenshots/iphone-r1/22e-appearance.png`, `screenshots/iphone-r1/22f-appearance-2.png` | 2 | simplify | Clear split between free and Supporter accents. Tapping a locked item does nothing (B1). Duplicates most of the Supporter screen. |
| N28 | Playback settings | `screenshots/iphone-r1/22g-playback-settings.png` | 2 | fix | Copy promises a "parametric EQ" that the EQ sheet does not show. Per-Output EQ and Sleep Timer rows are dead (B1). |
| N29 | Storage and Privacy | `screenshots/iphone-r1/22h-storage-privacy.png` | 2 | keep | Clear breakdown and honest privacy copy. Blue trash icon next to red text. |
| N30 | Supporter | `screenshots/iphone-r1/23-supporter.png`, `screenshots/iphone-r1/23b-supporter-bottom.png` | unreachable on purpose (appeared only as a delayed pop-up after closing Settings) | fix | Copy is good: one-time, Family Sharing, functional features free. No Done button. The title overlaps scrolled content. No previews of the paid items. No GitHub link. |
| N31 | Mac Sync status | `screenshots/iphone-r1/24-mac-sync-detail.png` | 1 | simplify | Pairing works here because it uses a local `.sheet`. The + button and "Pair with Mac" duplicate each other. |
| FILES | System file importer | not captured (system UI) | 1 to 2 | keep | Native document picker. |

## 4. Graph Simplification Proposals

| # | Proposal | Before -> After taps |
|---|---|---|
| S1 | Move Settings sub-flows (Supporter, Pair with Mac, Sync Scope, Wi-Fi Transfer, Per-Output EQ, Sleep Timer) to `NavigationLink` pushes inside the Settings sheet's own `NavigationStack`, instead of root `container.activeSheet` sheets. | Settings -> Supporter: impossible -> 2. Settings -> Pair: impossible -> 2. Appearance locked accent -> purchase: impossible -> 3. |
| S2 | Merge Appearance (N27) and Supporter (N30) into one Appearance screen, with the purchase card at the top and locked items shown inline with previews. | Settings -> buy: 3 (Settings, Appearance, locked item, then sheet) -> 2 (Settings, Appearance, Become a Supporter). Removes one redundant screen. |
| S3 | Add Shuffle to the Now Playing transport row. Remove the duplicate moon or timer button and the duplicate queue button. | Turn on shuffle mid-playback: 4+ (close Now Playing, go to Library, Albums, album, Shuffle, which restarts the queue) -> 1. Now Playing controls: 11 -> 9, with no duplicates. |
| S4 | Collapse the five import rows in Settings into one "Add Music" row that opens N24. Drop the Mac Sync toolbar icon from the tab roots and show sync status inside Add Music and Settings. | Toolbar icons per tab: 3 to 4 -> 2. Import entry points: 4 surfaces -> 2 (Empty State and Add Music). Wi-Fi Transfer: 2 -> 2, with one path instead of two. |
| S5 | Add a "..." menu to Now Playing (Edit Tags, Go to Album, Go to Artist, Add to Playlist), and long-press menus on Home tiles and Song rows. | Edit tags for the playing song: 6 (Library, Albums, album, ..., Edit Album Tags, then find the track) -> 2 (... -> Edit Tags) from Now Playing. |
| S6 | On Home, add a "Shuffle All" control and a Play overlay on album tiles. | Start playing from Home: 2 (tile, Play) -> 1. Shuffle the whole library from launch: 3 (Library, Songs, Shuffle) -> 1. |
| S7 | Customize Home: drop the red remove buttons and keep only the visibility toggle plus drag. | Hide a section: 1 toggle or 2 (remove, confirm), two models -> 1 toggle, one model. |
| S8 | Queue sheet: keep one Save control (toolbar), remove the "Save Current Queue" row, and keep a fixed title "Queue". | Save the queue: 1 or 2 depending on segment -> always 1. |
| S9 | Hide empty Home sections (Loved, Most Played, Saved Queues, This Time Last Year) until they have content. Hide Albums while it would mirror Recently Added. | Scroll to see all Home content on a new library: about 2 screens -> 1. |
| S10 | EQ sheet: replace the "Output Route" header, row and "Current Output" row with one read-only route row. | 3 rows -> 1 row before reaching the EQ toggle. |

## 5. Ranked Fix List

### Blocker

**B1. Root sheet actions are dead while Settings, Add Music or Mac Sync is open, then fire unasked afterwards**
- Where: N26 Settings, N27 Appearance, N28 Playback, N24 Add Music. Screenshots: `screenshots/iphone-r1/22d-settings-pair-dead.png`, `screenshots/iphone-r1/23-supporter.png`.
- What is wrong:
  - `MobileAdaptiveShellView` shows Settings, Mac Sync and Add Music via `.sheet(item: $activeCompactSheet)` (`iPad/MobileAdaptiveShellView.swift:188`).
  - The rows inside them set `container.activeSheet`, which is presented by a separate `.sheet(item: $container.activeSheet)` higher up (`App/SonoKeepMobileApp.swift:462`). iOS will not present a second sheet from a presenter that already shows one, so the tap silently does nothing.
  - Affected: SonoKeep Supporter (`Settings/MobileSettingsView.swift:463`), Pair with Mac (`:332`), Scope and Space Limit (`:396`), Browser Wi-Fi Transfer (`:269`), every locked accent, theme, icon and style in Appearance (`Settings/MobileAppearanceSettingsView.swift:105,192,230,278`), Per-Output EQ and Sleep Timer (`Settings/MobilePlaybackSettingsView.swift:153,235`), and Add Music "Sync from your Mac" (`App/SonoKeepMobileApp.swift:370`, found by reading the code).
  - When Settings closes, the last queued sheet (here, Supporter) appears unexpectedly.
  - Net effect: the Supporter purchase cannot be reached on iPhone.
- Expected fix:
  - Inside the compact sheets, push these screens with `NavigationLink` or `navigationDestination` in the sheet's existing `NavigationStack` (Supporter, Wi-Fi Transfer, Sync Scope, EQ, Sleep Timer and Pairing all already work as pushed or embedded views).
  - Alternatively, present them with a `.sheet` attached to the content *inside* the compact sheet.
  - Never write to `container.activeSheet` while `activeCompactSheet != nil`, and clear any pending value when the compact sheet closes, so nothing pops up later.

### Major

**M1. Invalid SF Symbol `list.bullet.rectangle.stack` renders as nothing**
- Where: N17, N4, N19. Screenshots: `screenshots/iphone-r1/13-now-playing.png` (empty fifth slot in the bottom row), `screenshots/iphone-r1/04-home-customize.png` (Saved Queues row has no icon), `screenshots/iphone-r1/14b-saved-queues.png` (empty-state icon missing).
- What is wrong: the bottom-row Queue button in Now Playing is a 44pt invisible tap target. Other icons are blank.
- Expected fix: replace it with a real symbol such as `list.bullet.rectangle` or `rectangle.stack` in all of these places:
  - `Playback/NowPlayingView.swift:578`
  - `Home/MobileHomeView.swift:455` and the Saved Queues section kind's `systemImage`
  - `Playback/QueueAndSavedQueuesSheet.swift:228`
  - `CarPlay/CarPlayTemplateBuilder.swift:762`
  - `Intents/SonoKeepShortcutsProvider.swift:56`
  - `Intents/SonoKeepMobileIntents.swift:352`
  - `iPad/IPadNowPlayingSplitView.swift:24,926`
- Also add a unit test that checks every symbol name with `UIImage(systemName:) != nil`.

**M2. Now Playing has no Shuffle, and Sleep Timer and Queue are duplicated**
- Where: N17. Screenshot: `screenshots/iphone-r1/13-now-playing.png`.
- What is wrong:
  - The transport row is repeat, previous, play, next, moon (sleep timer).
  - The bottom row is lyrics, AirPlay, EQ, timer (sleep timer again), and an invisible queue button that duplicates the top-right queue button.
  - A music player's main screen with no shuffle toggle is a core gap.
- Expected fix in `Playback/NowPlayingView.swift`:
  - Transport row: shuffle, previous, play/pause, next, repeat.
  - Bottom row: lyrics, AirPlay, EQ, sleep timer, queue, each once.
  - Drop the top-right queue button, or the bottom one.

**M3. Play state gets stuck on Pause after the queue ends**
- Where: N17, N16. Screenshots: `screenshots/iphone-r1/13b-now-playing-loved.png`, and the mini player kept showing Pause while browsing Library.
- What is wrong: after the last track finished, Now Playing and the mini player kept showing a Pause button at `0:06 / -0:00` with repeat off. They stayed that way for several minutes. On an earlier end of the same queue, the app correctly reset to `0:00` with Play, so the behavior is inconsistent.
- Expected fix: in `Playback/MobilePlaybackController.swift`, when the queue is exhausted, set `isPlaying = false`, seek to 0 on the last item, and publish the change so `NowPlayingView` and `MiniPlayerBar` show Play.

**M4. Fuzzy search misses two-word typos and shows unrelated snippets**
- Where: N23. Screenshot: `screenshots/iphone-r1/18c-search-harbr-nite.png`.
- What is wrong:
  - `harbr nite` and `harbor nite` do not return the song "Harbor Night". They return only a Lyrics row for "Morning Light" whose quoted snippet ("First light settles across the still water") contains neither word.
  - The empty-search card promises typo tolerance.
  - Single-word typos (`drftwood`, `quiet harbr`) do work.
- Expected fix in `Search/MobileSearchView.swift` and the search index:
  - Fuzzy-match each query word separately and require every word to match.
  - Rank title matches above lyric matches.
  - Make the lyric snippet show the line that actually matched.
  - Add a "Top Result" row so `quiet harbr` puts the album first, ahead of four songs.

**M5. Supporter sheet has no Done button, its title overlaps content, and paid items have no preview**
- Where: N30. Screenshots: `screenshots/iphone-r1/23-supporter.png`, `screenshots/iphone-r1/23b-supporter-bottom.png`.
- What is wrong:
  - The sheet titled "Appearance & Supporter" has no dismiss control, only swipe-down.
  - When scrolled, the title is drawn over the list cards with no bar background.
  - Locked themes, icons and Now Playing styles are greyed-out text only. Buyers cannot see what they are paying for, and the grey text is low contrast.
- Expected fix in `Store/SupporterView.swift`:
  - Add `ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }`.
  - Use `.toolbarBackgroundVisibility(.automatic)` and the default scroll edge effect.
  - Render each locked item at full contrast with a lock badge plus a small preview: a color swatch, the icon thumbnail, and a Now Playing layout thumbnail.

**M6. Tag Editor Track and Disc fields have no visible labels**
- Where: N9. Screenshot: `screenshots/iphone-r1/19b-tag-editor-scrolled.png`.
- What is wrong: the two rows read `Mixed of 4` and `1 of 1` with no "Track" or "Disc" text. The label exists only as placeholder and VoiceOver text (`labeledCompactNumber`, `TagEditor/MobileTagEditorSheet.swift:342`), so it disappears once a value is present. An audiophile editing multi-disc sets cannot tell which row is which.
- Expected fix: wrap each row in `LabeledContent("Track") { HStack { field; Text("of"); field } }` and the same for Disc, matching the label column used by the Tags section.

**M7. EQ sliders look active while the EQ is off**
- Where: N20. Screenshot: `screenshots/iphone-r1/15-eq.png`.
- What is wrong: "Enable Equalizer for Speaker" is off, but Preamp and all 10 bands show the accent fill and can be dragged, so changes have no audible effect.
- Expected fix: in `Playback/PerRouteEQSheet.swift`, apply `.disabled(!isEnabled)` to the Preset, Preamp and band sections. Alternatively, turn the EQ on automatically the first time a band is moved, with the toggle reflecting it.

### Minor

**m1. Home header is inconsistent and crowded**
- Where: N3. Screenshot: `screenshots/iphone-r1/03-home.png`.
- What is wrong: inline "Home" title while Library and Search use large titles. Four toolbar icons (+, Mac, gear, sliders).
- Fix in `Home/MobileHomeView.swift`: use a large title, move Customize to an "Edit Home" button at the end of the scroll, and see S4 for removing the Mac icon.

**m2. Redundant and empty Home sections**
- Where: N3. Screenshots: `screenshots/iphone-r1/03-home.png`, `screenshots/iphone-r1/03b-home-scrolled.png`.
- What is wrong: with one album, Recently Added and Albums are identical. Four sections show only placeholder sentences.
- Fix: hide empty sections and collapse duplicates (S9).

**m3. Customize Home rows**
- Where: N4. Screenshot: `screenshots/iphone-r1/04-home-customize.png`.
- What is wrong:
  - "This Time Last..." is truncated.
  - Remove, toggle and drag all appear on every row.
  - "Add Smart Playlist Section" is disabled: black text with a blue icon and no explanation.
  - Decorative icons are exposed to VoiceOver as separate elements ("Chart Column", "Date And Time").
- Fix in `Home/HomeSectionEditorSheet.swift`:
  - Allow two lines or use the shorter label "Last Year".
  - Drop the remove buttons (S7).
  - Add a footer: "Create a smart playlist first."
  - Mark the icons `.accessibilityHidden(true)`.

**m4. Albums filter chips**
- Where: N6. Screenshot: `screenshots/iphone-r1/06-albums.png`.
- What is wrong: "Compilations" is clipped at the right edge with no fade or scroll cue. The "Albums" chip inside the Albums screen reads oddly. The artist name is truncated next to the year.
- Fix in `Library/AlbumsGridView.swift`: add trailing content margins so the chip row visibly scrolls, rename the chip to "LPs" or "Full Albums", and put the year on its own line.

**m5. Album Detail and Songs list consistency**
- Where: N7, N11. Screenshots: `screenshots/iphone-r1/07-album-detail.png`, `screenshots/iphone-r1/12-mini-player.png`.
- What is wrong: header hairlines start about 80pt in from the edge. Album rows have an ellipsis button but Songs rows do not. The currently playing row has no indicator.
- Fix in `Library/AlbumDetailView.swift` and `Library/SongsListView.swift`: remove the stray separators, make row actions consistent, and add a speaker or waveform glyph to the playing row.

**m6. Smart Playlist editor rule rows**
- Where: N13. Screenshot: `screenshots/iphone-r1/10b-smart-playlist-editor.png`.
- What is wrong: the Field and Condition pickers stack at about 28pt each. There is no visible way to delete a rule. "Whole Albums Mode" and "Exclude Offline Tracks" are not self-explanatory.
- Fix in `Library/SmartPlaylistEditorView.swift`:
  - Put each rule on one row: Field menu, Condition menu, value.
  - Enable swipe-to-delete with an Edit mode.
  - Rename the toggles to "Include whole albums" and "Only songs stored on this iPhone".

**m7. Queue sheet title and actions**
- Where: N18, N19. Screenshots: `screenshots/iphone-r1/14-queue-saved.png`, `screenshots/iphone-r1/14b-saved-queues.png`.
- What is wrong: switching segments changes the title and moves it from centered to leading. Save appears twice. "Up Next" includes played tracks. The footer is clipped at the medium detent.
- Fix in `Playback/QueueAndSavedQueuesSheet.swift`: fixed title "Queue", one Save button, split "History" from "Up Next", and add bottom content margins.

**m8. EQ sheet structure**
- Where: N20. Screenshots: `screenshots/iphone-r1/15-eq.png`, `screenshots/iphone-r1/15b-eq-scrolled.png`.
- What is wrong:
  - The route is shown three times.
  - Headphone Compensation and Crossfeed appear while the route is Speaker.
  - Ten full-width slider rows make a long scroll.
  - Playback settings says "10-band and parametric EQ", but no parametric mode is visible.
- Fix in `Playback/PerRouteEQSheet.swift`:
  - Use one route row (S10).
  - Hide the headphone section unless the route is wired, AirPods or Bluetooth.
  - Consider a compact vertical-slider band view.
  - Either expose a parametric mode or remove "parametric" from `Settings/MobilePlaybackSettingsView.swift`.

**m9. Telemetry pill and Now Playing spacing**
- Where: N17. Screenshot: `screenshots/iphone-r1/13-now-playing.png`.
- What is wrong: "Speaker  · -3.4 dB" has a double gap and an unlabeled gain value. There is a large empty gap between the pill and the scrubber. The pill disappears in lyrics mode.
- Fix in `Playback/NowPlayingView.swift:368`: label the gain ("Loudness -3.4 dB"), use a single separator, tighten the vertical spacing, and keep a compact pill in lyrics mode.

**m10. Sleep Timer sheet legibility**
- Where: N22. Screenshot: `screenshots/iphone-r1/17-sleep-timer.png`.
- What is wrong: option subtitles are in accent blue at small size. At the medium detent, the translucent sheet shows blurred transport controls behind the list rows.
- Fix in `Playback/SleepTimerSheet.swift`: use `.secondary` for subtitles and `.presentationBackground(.regularMaterial)`, or open at the large detent.

**m11. Wi-Fi Transfer**
- Where: N25. Screenshot: `screenshots/iphone-r1/21-wifi-transfer.png`.
- What is wrong: the Copy Address button has a blank leading area, because the `doc.on.doc` icon does not render in the prominent style, so the text is off-center. Nothing keeps the screen awake (no `isIdleTimerDisabled`), so auto-lock backgrounds the app and stops the server mid-transfer.
- Fix in `Import/WiFiBrowserTransferView.swift:36`: show the icon or use a text-only label, and set `UIApplication.shared.isIdleTimerDisabled = true` while the server runs.

**m12. Import entry points are repeated and inconsistently named**
- Where: N1, N24, N26. Screenshots: `screenshots/iphone-r1/01-empty-state.png`, `screenshots/iphone-r1/20-import-hub.png`, `screenshots/iphone-r1/22-settings.png`.
- What is wrong:
  - The same actions appear in four places.
  - Labels vary: "Import music" (VoiceOver), "Add Music", "Add your music", "Try sample music", "Try Sample Music", "Add Sample Lossless Album".
  - The sample album is still offered after it has been imported.
- Fix: S4. Standardize on "Add Music" and "Sample Album", and hide the sample row once it is imported.

**m13. Settings contents**
- Where: N26. Screenshot: `screenshots/iphone-r1/22b-settings-2.png`.
- What is wrong:
  - "Keep screen awake while syncing", "Overnight charging top-up" and "Scope & Space Limit" are shown while "Not paired".
  - "Scope & Space Limit" and "SonoKeep Supporter" wrap onto two lines.
  - "Browser Wi-Fi Transfer Off" reads as a status, not an action.
  - About has only Version. There is no source code / GitHub link, acknowledgements or privacy policy, and nowhere to "Star on GitHub".
- Fix in `Settings/MobileSettingsView.swift`:
  - Show the sync options only once paired.
  - Shorten the trailing values ("Selected", "Optional").
  - Change the Wi-Fi row to a navigation row with a chevron.
  - Add About rows: Source Code on GitHub, Acknowledgements, Privacy Policy.

**m14. Pairing sheet has no recovery path**
- Where: N2. Screenshot: `screenshots/iphone-r1/02-mac-pairing.png`.
- What is wrong: it shows a spinner indefinitely. There is no "Still looking? Check that both devices are on the same Wi-Fi and that Local Network access is allowed" hint after a timeout, no link to iOS Settings, and the full-height sheet is mostly empty.
- Fix in `Sync/MacSyncPairingSheet.swift`: after about 15 seconds, show troubleshooting rows and an "Open Settings" button. Use a `.medium` detent while searching.

**m15. Search has no Top Result**
- Where: N23. Screenshot: `screenshots/iphone-r1/18-search.png`.
- What is wrong: `quiet harbr` lists four songs before the album that matches exactly, and the song order looks arbitrary.
- Fix: add a Top Result section and sort each section by match score (pairs with M4).

**m16. Tag Editor artwork buttons are too small to tap**
- Where: N9. Screenshot: `screenshots/iphone-r1/19-tag-editor.png`.
- What is wrong: "Choose from Photos", "Choose from Files" and "Remove Artwork" are stacked with `spacing: 8` in a borderless style, giving roughly 30pt targets.
- Fix in `TagEditor/MobileTagEditorSheet.swift:208`: make them full list rows, or a `Menu` on the artwork thumbnail with a 44pt minimum height.

### Nit

- **n1.** "Multiple Values" (Title) and "Mixed" (Track) mean the same thing. Use one term. Screenshot: `screenshots/iphone-r1/19-tag-editor.png`.
- **n2.** Genre separators differ: "Ambient; Acoustic" in the Tag Editor and "Ambient, Acoustic" in the album footer. Screenshots: `screenshots/iphone-r1/19-tag-editor.png`, `screenshots/iphone-r1/07-album-detail.png`.
- **n3.** VoiceOver reads "Albums, 1 items". Pluralize correctly in `Library/MobileLibraryView.swift`.
- **n4.** Clear Artwork Cache pairs a blue trash icon with red text. Tint both red. Screenshot: `screenshots/iphone-r1/22h-storage-privacy.png`.
- **n5.** The privacy sentence appears both as the Settings footer and on the Storage & Privacy page. Keep it in one place.
- **n6.** Several Supporter accents are close to free ones (Cobalt vs Slate Blue, Sage vs Forest, Copper vs Vermilion). "All five Mac accent colors" quietly counts System as one of the five. Screenshot: `screenshots/iphone-r1/22e-appearance.png`.
- **n7.** Settings, Add Music and Mac Sync put "Done" in the leading `.cancellationAction` slot (`iPad/MobileAdaptiveShellView.swift:201`). HIG places Done on the trailing side as `.confirmationAction`.
- **n8.** The Playlists empty-state body breaks "rule-based" across two lines. Use "rules-based" or reword. Screenshot: `screenshots/iphone-r1/10-playlists.png`.
- **n9.** "Loudness Levelling" uses British spelling while the rest of the app uses US English ("Color"). Screenshot: `screenshots/iphone-r1/22g-playback-settings.png`.
- **n10.** Mac Sync status has both a toolbar + and a "Pair with Mac" button for the same action. Screenshot: `screenshots/iphone-r1/24-mac-sync-detail.png`.
- **n11.** The current Queue row shows a pause glyph when playback is paused or finished, which reads like a control. Use a static speaker glyph. Screenshot: `screenshots/iphone-r1/14-queue-saved.png`.
- **n12.** The Supporter-only "Technical" Now Playing style is described as "expanded signal and bitrate metrics". Make sure no telemetry is exclusive to it, and that the free pill shows everything, to stay true to "zero paywall on functional features". Screenshot: `screenshots/iphone-r1/23b-supporter-bottom.png`.

## Design Discipline Checklist

| Check | Result |
|---|---|
| Native iOS 26/27 materials and controls | Pass. System Liquid Glass toolbars, tab bar, sheets and menus throughout. |
| No custom fake glass, glows or gradients | Pass. None found on screen or in source. |
| No emoji in UI chrome, no exclamation marks | Pass. The emoji seen in `18c-search-harbr-nite.png` belong to the iOS keyboard onboarding overlay, not the app. |
| No banned words (seamless, powerful, elevate, reimagined) | Pass. |
| No clipped text | Fail in places: "This Time Last...", Albums chips, the queue footer. See m3, m4, m7. |
| Tap targets at least 44pt | Fail in places: tag editor artwork buttons, smart playlist pickers. See m6, m16. |
| No dead buttons | **Fail.** See B1 and M1. |
| MiniPlayerBar, tab bar and safe areas do not overlap | Pass. |
