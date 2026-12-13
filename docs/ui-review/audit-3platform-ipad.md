# SonoKeep iPadOS UI/UX & Craft Lead Audit

- Scope: Full read-only code and design audit of the iPadOS experience across the current working tree (including all uncommitted edits in `iOS/Sources/` and `Sources/SonoKeepCore/`).
- Environments audited: `horizontalSizeClass == .regular` and `.compact` transitions across Portrait, Landscape, 1/3 and 1/2 Split View, Slide Over, Stage Manager narrow/short windows, Multi-Window (`main` and `now-playing`), Pointer Hover, Hardware Keyboard, Drag & Drop, Dynamic Type (`accessibility3` to `accessibility5`), VoiceOver, and all 8 themes / 11 accents.
- Files inspected: `IPadWorkspaceView.swift`, `MobileAdaptiveShellView.swift`, `IPadDragDropModifiers.swift`, `MobileKeyboardCommands.swift`, `IPadNowPlayingSplitView.swift`, `SonoKeepMobileApp.swift`, `NowPlayingSongMenu.swift`, `NowPlayingView.swift`, `QueueAndSavedQueuesSheet.swift`, `LyricsView.swift`, `AirPlayRoutePickerRepresentable.swift`, `PerRouteEQSheet.swift`, `SleepTimerSheet.swift`, `MobileDesignTokens.swift`, `MobileArtworkImage.swift`, `MobileHomeView.swift`, `HomeSectionEditorSheet.swift`, `SongsListView.swift`, `AlbumsGridView.swift`, `AlbumDetailView.swift`, `ArtistsListView.swift`, `GenresAndComposersView.swift`, `FoldersBrowserView.swift`, `PlaylistsView.swift`, `SmartPlaylistEditorView.swift`, `MobileLibraryView.swift`, `MobileSearchView.swift`, `MobileTagEditorSheet.swift`, `MobileSettingsView.swift`, `MobileAppearanceSettingsView.swift`, `MobilePlaybackSettingsView.swift`, `MobileStorageAndPrivacyView.swift`, `ImportHubView.swift`, `WiFiBrowserTransferView.swift`, `EmptyLibraryView.swift`, `MacSyncDetailView.swift`, `MacSyncPairingSheet.swift`, `MobileSyncScopeEditorView.swift`, `SupporterView.swift`, `SupporterStoreManager.swift`, `Info.plist`, `project.yml`, and `FuzzyLibrarySearch.swift`.

## Executive Summary

The core iPad shell (`IPadWorkspaceView` with `NavigationSplitView` stacked cleanly above `IPadMiniPlayerDockBar`) and the uncommitted Round 4 follow-up edits resolve several earlier simulator defects: `R3-M1` (dock covering sidebar Settings), `R3-n1` (Speaker/EQ/Sleep pill height mismatch, now unified on `PlayerUtilityCapsule` at 44 pt), `R3-n2` (Songs table playing row artwork), `N-n3` (Composers grid landscape truncation, now `minimum: max(260, tileWidth)` with 3-line title and wrapping subtitle), and much of `R3-n3` (Portrait Now Playing left column now vertically centered).

However, a full Apple-HIG and multi-window code audit exposes **3 blockers, 9 majors, 9 minors, and 6 polish items** across hardware keyboard editing, multi-window isolation, navigation stack reset, pushed toolbar coverage, unwired drag & drop, Songs Table interactivity, dark-mode button contrast, Light Mode white-on-white cards, Stage Manager width adaptability, and pointer hover discipline.

| Severity | Count | Finding IDs |
|---|---:|---|
| Blocker | 3 | `IPD-B1`, `IPD-B2`, `IPD-B3` |
| Major | 9 | `IPD-M1` through `IPD-M9` |
| Minor | 9 | `IPD-m1` through `IPD-m9` |
| Polish | 6 | `IPD-p1` through `IPD-p6` |
| **Total** | **27** | |

### Status of Prior Round 3 / Round 4 Tracked Items (Current Working Tree)

| Prior ID | Description | Working Tree Status | Evidence |
|---|---|---|---|
| `R3-M1` | Dock covers sidebar Settings in landscape | **Fixed** | `IPadWorkspaceView.swift:165-203` places `NavigationSplitView` above `IPadMiniPlayerDockBar` inside `VStack(spacing: 0)`. |
| `R3-n1` | Speaker pill 44 pt vs EQ/Sleep 58 pt | **Height fixed; active-state & long-route polish open** | `IPadNowPlayingSplitView.swift:796-831, 1251-1285` unifies all three on `PlayerUtilityCapsule` (`minHeight: 44`). See `IPD-M9`, `IPD-p1`. |
| `R3-n2` | Songs table playing row loses artwork | **Fixed** | `SongsListView.swift:324-343` overlays dark scrim + waveform glyph on the 32 pt thumbnail. |
| `N-n3` | Composers tile truncates in landscape | **Fixed (width/wrapping); Light Mode card surface open** | `GenresAndComposersView.swift:35, 43, 89-95` raises minimum width to `max(260, tileWidth)` (3 columns of ~280 pt in landscape, ~188 pt text width) and allows subtitle wrapping. See `IPD-M5`. |
| `R3-n3` | Portrait Now Playing leaves bottom third empty | **Improved; 13-inch scale & vertical alignment polish open** | `IPadNowPlayingSplitView.swift:431-440` centers `leadingColumnContent` inside `minHeight: area.size.height`. See `IPD-p2`. |
| `N-n4` | Search lists album-only song matches | **Still open** | `FuzzyLibrarySearch.swift:959-966` still falls back to `item.combinedNormalized` (which includes album name) when title does not match. See `IPD-m5`. |

---

## Parity Matrix: In-App Full-Screen Now Playing Cover vs Separate Multi-Window

Comparing `IPadNowPlayingSheetHost` (`iOS/Sources/App/SonoKeepMobileApp.swift:626-695`) against `SonoKeepNowPlayingSceneRoot` + `IPadNowPlayingWindowView` (`SonoKeepMobileApp.swift:697-753`, `IPadNowPlayingSplitView.swift:1291-1366`):

| Capability | Full-Screen Cover (`IPadNowPlayingSheetHost`) | Separate Window (`SonoKeepNowPlayingSceneRoot`) | Parity / Findings |
|---|---|---|---|
| Playback state & 10 Hz clock | `IPadNowPlayingState(from: playback)` + `playback.clock` (`:657, :670`) | Same (`:721, :729`) | Parity. |
| AirPlay output picker | `IPadDefaultAirPlayButton` (`:1265`) | Same (`:1265`) | Parity (both share `AVRoutePickerView` hit-area risk on wide pills, `IPD-M9`). |
| Lyrics / Up Next / Saved Queues | Default panels (`:881-916`) | Same | Parity (both lack Clear Queue, Saved Queues lacks `.scrollContentBackground(.hidden)`, `IPD-M5`, `IPD-M9`). |
| Shuffle / Repeat / Scrubber / Love | Same `IPadNowPlayingSplitView` | Same | Parity (both lack optimistic Love toggle, `IPD-M9`). |
| More menu (`NowPlayingSongMenu`) | Go to Album/Artist/Add to Playlist/Edit Tags/Love in modal `.sheet` (`:680`) | Same (`:739`) | Modal sheet works well for separate window; both drop `.mobileTheme` on presented sheets (`IPD-M9`, `IPD-m2`) and lack `.mobilePointerHover` (`IPD-m8`). |
| Nested EQ & Sleep Timer sheets | Local `@State private var localSheet` (`:682-693`) | Local `@State private var localSheet` (`:740-751`) | Parity. |
| Dismiss / Window handoff | `Done` (`chevron.down`, `Escape`) + `Open in Window` (`:313-328, :361-380`) | `Show Library` (`:329-348`), no dismiss | `Open in Window` leaves full-screen cover open in main window (`IPD-M9`). |
| Hardware keyboard commands | Inherits `MobileAdaptiveShellView` actions (all wired) | `IPadNowPlayingWindowView` leaves 7 nav/import/sync/settings callbacks as empty `{}` closures (`:1329-1363`) | **Broken parity (`IPD-B1`)**: 7 enabled menu items silently no-op in separate window. |

## Pushed Destination Audit: `.iPadNowPlayingToolbarItem()`

`IPadWorkspaceView.swift:174-176` attaches `workspaceToolbar` (waveform button + Window menu) only to `detailBody` at the root of `NavigationStack`. Pushed views must attach `.iPadNowPlayingToolbarItem()` (`MobileDesignTokens.swift:714-732`):

| Pushed Destination | Entry Points on iPad | `.iPadNowPlayingToolbarItem()` Present? |
|---|---|---|
| `AlbumDetailView` (`Library/AlbumDetailView.swift:64`) | Home, Albums, Artist Detail, Genre/Composer Detail, Search | Yes |
| `ArtistDetailView` (`Library/ArtistsListView.swift:226`) | Artists, Search | Yes (only when `artist != nil` and `horizontalSizeClass == .regular`) |
| `MobileAppearanceSettingsView` (`Settings/MobileAppearanceSettingsView.swift:49`) | Settings | Yes |
| `MobilePlaybackSettingsView` (`Settings/MobilePlaybackSettingsView.swift:96`) | Settings | Yes |
| `MobileStorageAndPrivacyView` (`Settings/MobileStorageAndPrivacyView.swift:168`) | Settings | Yes |
| `WiFiBrowserTransferView` (`Import/WiFiBrowserTransferView.swift:134`) | Add Music | Yes |
| `ManualPlaylistDetailView` (`Library/PlaylistsView.swift:353`) | Playlists, Search (and sidebar root) | **No** (missing when pushed from Playlists or Search) |
| `SmartPlaylistDetailView` (`Library/PlaylistsView.swift:540`) | Home, Playlists, Search | **No** |
| `MobileCategoryDetailView` (`Library/GenresAndComposersView.swift:203`) | Genres, Composers, Search | **No** |
| `FolderNodeDetailView` (`Library/FoldersBrowserView.swift:159`) | Folders, nested Folders | **No** |
| `AlbumsGridView` (`Library/AlbumsGridView.swift:151`) | Home "See All" (and sidebar root) | **No** (missing when pushed from Home) |
| `PlaylistsView` (`Library/PlaylistsView.swift:121`) | Home "See All" (and sidebar root) | **No** (missing when pushed from Home) |
| `MobileSyncScopeEditorView` + 4 scope pickers (`Sync/MobileSyncScopeEditorView.swift:47, 329, 394, 442, 483`) | Mac Sync | **No** |

---

## Blockers

### `IPD-B1` Hardware keyboard shortcuts hijack iPadOS text editing and expose dead commands in the Now Playing window
- **Locations:**
  - `iOS/Sources/iPad/MobileKeyboardCommands.swift:10-20, 48-77, 102-161, 233-312`
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:1328-1364`
- **User impact / craft issue:**
  1. **Text-cursor hijacking:** `Next Track` (`Cmd+Right`, `:246`), `Previous Track` (`Cmd+Left`, `:252`), `Skip Forward 15 Seconds` (`Cmd+Up`, `:260`), and `Skip Back 15 Seconds` (`Cmd+Down`, `:266`) do not check `focusObserver.isEditingText`. On iPadOS with a hardware keyboard, `Cmd+Left`/`Cmd+Right` move the caret to line start/end and `Cmd+Up`/`Cmd+Down` move to document start/end. Pressing them while typing in Search (`MobileSearchView`), Tag Editor (`MobileTagEditorSheet`), Album Notes (`MobileAlbumNoteEditorSheet`), or Smart Playlist Editor (`SmartPlaylistEditorView`) skips tracks or seeks playback instead of moving the text cursor.
  2. **Multi-window `Space` false positives and async lag:** `MobileTextInputFocusDetector.isEditingTextInput()` (`:13`) scans `window.isKeyWindow || !window.isHidden` across every connected scene. Leaving focus in Search in Window 1 can disable `Space` play/pause in Window 2 even when Window 2 is foreground active. Meanwhile, `MobileTextInputFocusObserver` updates `isEditingText` inside an asynchronous `Task` (`:62, :71`), and `mobileGuardsSpaceShortcut(when:)` (`:324`) is never called anywhere in the app (including `MacSyncPairingSheet`'s hidden code field).
  3. **Dead menu commands in the separate Now Playing window:** `IPadNowPlayingWindowView` (`IPadNowPlayingSplitView.swift:1329-1363`) passes a `MobileKeyboardCommandActions` struct leaving `onSelectHome`, `onSelectLibrary`, `onSelectSearch`, `onFocusSearch`, `onOpenSettings`, `onImportFromFiles`, and `onSyncWithMacNow` as default empty closures `{}`. Because `actions != nil`, all 7 commands appear enabled in the iPadOS Hold-Command HUD and menu bar, yet pressing any of them silently does nothing. Also `Skip Forward`/`Skip Back` (`:257-267`) and `Play/Pause` (`:234-239`) stay enabled when `canNavigateTracks == false` (empty queue).
- **Concrete code-level fix:**
  1. Restrict `MobileTextInputFocusDetector.isEditingTextInput()` (`MobileKeyboardCommands.swift:11-18`) to `windowScene.activationState == .foregroundActive` and `window.isKeyWindow`, and refresh `focusObserver.isEditingText` synchronously on `@MainActor` inside the notification observer (avoiding the extra `Task` hop since `queue: .main` is already specified).
  2. Guard `Cmd+Left`, `Cmd+Right`, `Cmd+Up`, and `Cmd+Down` with `.disabled(actions == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)` (and consider moving +/-15s seek to `Option+Cmd+Right`/`Option+Cmd+Left` or keeping `Cmd+Up`/`Cmd+Down` disabled while editing text so document navigation works).
  3. Make navigation, import, sync, and settings callbacks optional (`(() -> Void)? = nil`) on `MobileKeyboardCommandActions` (`:110-120`), disable each command when its specific closure is `nil` (e.g., `.disabled(actions?.onFocusSearch == nil)`), and in `IPadNowPlayingWindowView` either omit them (so they dim cleanly) or wire them to activate the main window.

### `IPD-B2` Singleton sheet and file-importer state on `MobileAppContainer.shared` collides across multiple iPadOS windows
- **Locations:**
  - `iOS/Sources/App/SonoKeepMobileApp.swift:22-56, 409-518, 577-608`
- **User impact / craft issue:**
  `MobileAppContainer.shared` holds app-wide `@Published` sheet flags (`activeSheet`, `compactNestedSheet`, `isCompactSheetPresented`, `isPickingFilesForImport`, `isPickingFilesInsideCompactSheet`). Every `WindowGroup("SonoKeep", id: MobileWindowID.main)` mounts a `SonoKeepMainSceneRoot` bound to those same singleton flags (`:503, :514`), and wraps `ImportHubView`, `MacSyncDetailView`, and `MobileSettingsView` in `CompactNestedSheetHost` (`:410, :419, :424`) even on iPad regular width. With two main windows open in Split View or Stage Manager:
  - Opening Equalizer, Sleep Timer, Supporter, Sync Scope, Mac Pairing, or Import from Files in Window 1 simultaneously presents the same sheet or file importer on Window 2.
  - If Window 1 is in 1/3 compact Split View with Settings open (`isCompactSheetPresented = true`) and Window 2 is in 2/3 regular Split View, tapping a utility sheet in Window 2 routes into `compactNestedSheet`, presenting on both windows; dismissing Window 1's compact sheet calls `handleCompactSheetVisibilityChanged(false)` (`:49-56`), wiping both `compactNestedSheet` and `activeSheet` and abruptly dismissing Window 2's active sheet.
- **Concrete code-level fix:**
  Extract scene presentation state into a per-window `@MainActor final class MobileScenePresentationState: ObservableObject` instantiated as `@StateObject private var presentation = MobileScenePresentationState()` inside `SonoKeepMainSceneRoot`. Pass `presentation` (not `MobileAppContainer.shared`) into `CompactNestedSheetHost`, empty-state handlers, and `MobileSettingsActions` so every iPadOS window owns independent modal sheets and file pickers. Only wrap views in `CompactNestedSheetHost` when hosted inside `activeCompactSheet` (not inside the iPad inline detail column).

### `IPD-B3` Programmatic sidebar switches (`Cmd+1`/`2`/`3`/`F`/`,`) do not reset the detail `NavigationStack`, stranding pushed views on screen
- **Locations:**
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:170-179, 327-357`
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:429-480`
- **User impact / craft issue:**
  `IPadWorkspaceView` hosts a single persistent `NavigationStack` inside `detail:` (`:171`) with no `path` binding and no `.id(selection)`. When the user pushes any detail view (such as `AlbumDetailView`, `ArtistDetailView`, or `MobileAppearanceSettingsView`) and presses `Cmd+F` (Focus Search), `Cmd+,` (Settings), `Cmd+1` (Home), `Cmd+2` (Library), or `Cmd+3` (Search), `sidebarDestination` updates in the sidebar, but SwiftUI keeps the previously pushed view on top of the `NavigationStack`. Pressing `Cmd+F` from an album page highlights `Search` in the sidebar while `AlbumDetailView` remains stuck on screen blocking the search bar.
- **Concrete code-level fix:**
  Give the detail `NavigationStack` explicit per-selection reset: either bind `@State private var detailPath = NavigationPath()` and clear it in `.onChange(of: selection) { _, _ in detailPath = NavigationPath() }`, or attach `.id(selection)` to `NavigationStack` (noting that if using `.id(selection)`, also guard against resetting when the user re-taps the already-selected destination if you want tap-to-pop-to-root). Clearing `detailPath` plus adding `.id(selection)` guarantees both programmatic shortcuts and SwiftUI view-based `NavigationLink` pushes pop cleanly to the newly chosen destination.

---

## Majors

### `IPD-M1` Persistent `.iPadNowPlayingToolbarItem()` is missing on 7+ pushed detail views, and `MobileSyncScopeEditorView` puts a modal `Cancel` button on pushed navigation
- **Locations:**
  - `iOS/Sources/Library/PlaylistsView.swift:121, 353, 540`
  - `iOS/Sources/Library/GenresAndComposersView.swift:203`
  - `iOS/Sources/Library/FoldersBrowserView.swift:159`
  - `iOS/Sources/Library/AlbumsGridView.swift:151`
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:47-69, 329, 394, 442, 483`
  - `iOS/Sources/Sync/MacSyncDetailView.swift:157-159, 309-311`
- **User impact / craft issue:**
  1. As mapped in the Pushed Destination Audit table above, pushing into `ManualPlaylistDetailView` (from Playlists or Search), `SmartPlaylistDetailView` (from Home, Playlists, or Search), `MobileCategoryDetailView` (Genre or Composer detail), `FolderNodeDetailView` (and nested subfolders), `MobileSyncScopeEditorView` (and its 4 sub-pickers), or `AlbumsGridView`/`PlaylistsView` (via Home "See All") drops the top-right Now Playing waveform toolbar button that users rely on across `AlbumDetailView`, `ArtistDetailView`, Settings subpages, and `WiFiBrowserTransferView`.
  2. When `MobileSyncScopeEditorView` is pushed via `NavigationLink` from `MacSyncDetailView` (`:157, :309`), its `.cancellationAction` `Cancel` button (`MobileSyncScopeEditorView.swift:50-55`) competes with the pushed `NavigationStack` Back button.
- **Concrete code-level fix:**
  1. Add `.iPadNowPlayingToolbarItem()` to `SmartPlaylistDetailView` (`:540`), `MobileCategoryDetailView` (`:203`), `FolderNodeDetailView` (`:159`), `MobileSyncScopeEditorView` (`:47`), and all 4 `Scope*PickerView` views (`:329, :394, :442, :483`).
  2. Add `public var showsNowPlayingToolbarItem: Bool = true` to `ManualPlaylistDetailView` (pass `false` only from `SonoKeepMainSceneRoot`'s sidebar `playlistDetail` closure at `SonoKeepMobileApp.swift:370`, since `workspaceToolbar` already renders it at root) so pushed instances from Playlists and Search always display the waveform button without duplicating it from the sidebar.
  3. Add `public var isPresentedAsSheet: Bool = false` to `MobileSyncScopeEditorView` (passing `true` from `UtilitySheetDestinationView` at `SonoKeepMobileApp.swift:560` and `false` from `MacSyncDetailView`'s `NavigationLink` pushes) so `.cancellationAction` `Cancel` only appears in modal sheet presentations, leaving the native Back button unobstructed when pushed.

### `IPD-M2` Track drag-and-drop to sidebar playlists is unwired across all library/search views and uses an undeclared dynamic `UTType`
- **Locations:**
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:259-266`
  - `iOS/Sources/iPad/IPadDragDropModifiers.swift:7-11, 381-402`
  - `iOS/Sources/Library/SongsListView.swift:315-385, 458-473`
  - `iOS/Sources/Library/AlbumDetailView.swift:368-483`
  - `iOS/Sources/Library/PlaylistsView.swift:80-114`
  - `iOS/Sources/App/Info.plist:1-110` and `iOS/project.yml:41-96`
- **User impact / craft issue:**
  1. Every playlist row in the iPad sidebar attaches `.mobilePlaylistTrackDropTarget(...)` and announces to VoiceOver `"Drop songs here to add them to this playlist."` (`IPadWorkspaceView.swift:266`). Yet across the entire app, `.mobileDraggableTrack` is called in only one place: `IPadDefaultUpNextPanel` (`IPadNowPlayingSplitView.swift:1034`), which runs inside a full-screen cover where the sidebar is hidden. Songs in `SongsListView`, `AlbumDetailView`, `ArtistDetailView`, `MobileCategoryDetailView`, `FolderNodeDetailView`, `MobileHomeView`, `MobileSearchView`, and playlist detail screens cannot be dragged to sidebar playlists at all.
  2. `PlaylistsView` manual playlist rows (`:80-114`) do not attach `.mobilePlaylistTrackDropTarget(...)` despite the doc comment on `IPadDragDropModifiers.swift:381`.
  3. `UTType.sonoKeepDraggableTrack` (`IPadDragDropModifiers.swift:9-10`) creates a dynamic `UTType(filenameExtension: "sktrack", conformingTo: .json)` with no `UTExportedTypeDeclarations` entry in `Info.plist` or `project.yml`, risking silent drop rejection across separate iPadOS windows.
- **Concrete code-level fix:**
  1. Declare `audio.sonokeep.draggable-track` (conforming to `public.json`, tag extension `sktrack`) under `UTExportedTypeDeclarations` in `iOS/project.yml` and `iOS/Sources/App/Info.plist`, and update `UTType.sonoKeepDraggableTrack` to `UTType(exportedAs: "audio.sonokeep.draggable-track", conformingTo: .json)`.
  2. Attach `.mobileDraggableTrack(track)` to song rows in `SongsListView` (`Table` row cells / `TableRow` and `List` rows), `AlbumDetailView.albumTrackRow`, `ArtistDetailView.artistTrackRow`, `MobileCategoryDetailView` song rows, `FolderNodeDetailView` file rows, `MobileHomeView.compactTrackRow`, `MobileSearchView.songResultRow`, and playlist detail rows.
  3. Wire `.mobilePlaylistTrackDropTarget` onto `PlaylistsView` manual playlist rows (`:83-114`) as well.

### `IPD-M3` `SongsListView` iPad `Table` lacks context menus, full-row click-to-play, native table selection, 3 sort options, and Split View column adaptation
- **Locations:**
  - `iOS/Sources/Library/SongsListView.swift:113, 133-135, 189-212, 315-398`
- **User impact / craft issue:**
  1. **No right-click / long-press context menu on `Table` (`:315-385`):** Pointer users right-clicking a song row get nothing; they must click the small trailing ellipsis inside the `Time` column.
  2. **Only the Title column is tappable (`:318-358` vs `:362-384`):** Artist, Album, and Time cells are plain `Text` views. Clicking anywhere across the right ~65% of a row does nothing.
  3. **Select tears down the Table (`:133-135`):** Tapping `Select` replaces the 4-column iPad `Table` with a phone-style single-column `List`, jarring the layout and losing scroll position instead of keeping `Table(items, selection: $selectedTrackIDs, sortOrder: $tableSortOrder)`.
  4. **3 of 7 sort options are unreachable on iPad (`:189`):** Because `if !usesTable` hides `Sort By` in the toolbar menu and the `Table` only has `Title`, `Artist`, `Album`, and `Time` columns, iPad users have zero way to sort Songs by `Recently Added`, `Most Played`, or `Rating`.
  5. **Column overflow in Split View / narrow regular windows (`:113, :360-384`):** Minimum widths sum to `190 + 110 + 110 + 96 = 506 pt` (~560 pt with table chrome). In 13-inch iPad 1/2 Split View with sidebar open (~458 pt detail width) or narrow Stage Manager windows, `horizontalSizeClass` is still `.regular` and `Table` overflows horizontally.
- **Concrete code-level fix:**
  1. Measure available detail width with `GeometryReader` and enable `Table` only when `horizontalSizeClass == .regular && !typeSize.isAccessibilitySize && detailWidth >= 580` (and hide the `Album` column when `detailWidth < 680`).
  2. Switch to `Table(of: Track.self, selection: isSelecting ? $selectedTrackIDs : .constant(Set<UUID>()), sortOrder: $tableSortOrder)` with `TableRow(track)` (or `contextMenu(forSelectionType: Track.ID.self, menu:primaryAction:)` on iOS 17+) so double-click/tap works across the entire row width, right-click opens `songActions`, Shift-click / Cmd-click multi-select works inside the `Table`, and tapping `Select` never destroys the `Table`.
  3. Keep `Recently Added`, `Most Played`, and `Rating` available in the toolbar Sort & Filter menu on iPad (and add a subtle active sort indicator when a non-column sort is chosen).

### `IPD-M4` Dark-mode `.borderedProminent` buttons fail WCAG AA contrast (1.9:1 to 2.97:1) across all 10 custom accents, and hardcoded `Color.accentColor` breaks theme tinting
- **Locations:**
  - `iOS/Sources/Design/MobileDesignTokens.swift:265-279, 310-325, 343-359, 424-438`
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:733-744`
  - `iOS/Sources/Library/ArtistsListView.swift:312, 318`
  - `iOS/Sources/Library/FoldersBrowserView.swift:38, 102`
  - `iOS/Sources/Library/PlaylistsView.swift:53`
  - `iOS/Sources/Playback/PerRouteEQSheet.swift:141, 202`
  - `iOS/Sources/Home/HomeSectionEditorSheet.swift:117, 127, 174, 220`
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:320, 384, 433, 474`
  - `iOS/Sources/Sync/MacSyncPairingSheet.swift:294`
  - `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:228, 238`
  - `iOS/Sources/Library/MobileLibraryView.swift:28`
- **User impact / craft issue:**
  1. `MobileDesignTokens` defines dark, WCAG-AA-compliant `accentButtonFill` colors (`>= 5.1:1` with white text) alongside bright dark-mode foreground `accentColor` values, yet `accentButtonFill` is never applied to any button in the app. Instead, `MobileThemeModifier` sets `.tint(resolved.accentTint)` using the lightened dark-mode foreground color (`:345, :356`). In Dark Mode (System Dark, `Braun Graphite`, `Midnight OLED`, `Warm Vinyl`), all 21 `.borderedProminent` buttons (including the Now Playing Play/Pause button, Play/Play All, Sync Now, Pair, Copy Address) paint white text/icons onto bright fills: Amber (`#F0B24A`) yields ~1.9:1 contrast, Graphite (`#B8B6B0`) ~2.0:1, Sage (`#88BA9F`) ~2.1:1, Forest (`#6BB894`) ~2.3:1, Slate Blue (`#79A8DC`) ~2.4:1, Copper (`#E49166`) ~2.5:1, Plum (`#C38ED3`) ~2.6:1, Rosewood (`#E58096`) ~2.7:1, and Vermilion (`#F57A42`) ~2.97:1.
  2. In `Studio Mono` with `System` accent (`:425-437`), `accentTint` is `nil`, so `.borderedProminent` buttons render system blue instead of monochrome.
  3. Across the 10 library/playback/sync views listed above, hardcoded `Color.accentColor` reads the static app asset accent (system blue) rather than `palette.accentColor` (or `.tint`), causing playing indicators, EQ sliders, folder icons, and checkmarks to stay blue even when Vermilion, Forest, Slate Blue, Graphite, or a Supporter accent is active.
- **Concrete code-level fix:**
  1. Create a shared `MobileProminentActionButtonStyle` (or `.tint(palette.accentButtonFill)` helper) used on `.borderedProminent` CTAs so button fills always use `palette.accentButtonFill` (with white foreground text/icon, or inverted canvas ink on `Studio Mono`), guaranteeing `>= 5.1:1` contrast in both Light and Dark themes while keeping text/icon links on `palette.accentColor`.
  2. In `Studio Mono` (`MobileDesignTokens.swift:424-449`), set `accentTint = monoAccent` and a contrast-safe monochrome `accentButtonFill` (dark charcoal in light mode with white text; near-white in dark mode with black text, or slate `#4B4B49` with white text) so monochrome mode never leaks system blue.
  3. Replace every hardcoded `Color.accentColor` in the listed views with `@Environment(\.mobileThemePalette) private var palette` + `palette.accentColor` (or `.tint`).

### `IPD-M5` Custom themes do not paint workspace/list backgrounds, and Light Mode cards vanish white-on-white
- **Locations:**
  - `iOS/Sources/Home/MobileHomeView.swift:133, 297, 329, 361, 401, 506, 564`
  - `iOS/Sources/Library/GenresAndComposersView.swift:42, 51`
  - `iOS/Sources/Library/ArtistsListView.swift:27, 57, 140, 220`
  - `iOS/Sources/Search/MobileSearchView.swift:161, 213`
  - `iOS/Sources/Design/MobileDesignTokens.swift:414-416, 440-442`
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:421, 1129-1161`
  - `iOS/Sources/Library/AlbumDetailView.swift:250`
  - `iOS/Sources/Settings/MobileSettingsView.swift:180` (and `MobileAppearanceSettingsView`, `MobilePlaybackSettingsView`, `MobileStorageAndPrivacyView`)
- **User impact / craft issue:**
  1. **Invisible Light Mode cards:** In UIKit Light Mode, both `UIColor.systemBackground` and `UIColor.secondarySystemGroupedBackground` resolve to pure white (`#FFFFFF`). `MobileHomeView`, `GenresAndComposersView`, `ArtistsListView`, `ArtistDetailView`, and `MobileSearchView` (`wideResults`) all render rounded cards filled with `Color(uiColor: .secondarySystemGroupedBackground)` directly on top of plain `ScrollView`s (whose background is `.systemBackground`, `#FFFFFF`), making card surfaces completely invisible in Light Mode. The exact same white-on-white collision occurs in `MobileDesignTokens.swift:414-416` (`canvasBackground = .systemBackground`, `surfaceBackground = .secondarySystemGroupedBackground`), leaving `IPadNowPlayingSplitView`'s error banner (`:421`) with zero surface contrast in Light Mode.
  2. **Broken custom theme surfaces:** Selecting `Braun Paper` (`#F3F1EC`), `Braun Graphite` (`#1B1B1A`), `Warm Vinyl` (`#1E1916`), `Nordic Frost` (`#EEF3F8`), `Sepia Tape` (`#F1EADE`), or `Midnight OLED` (`#000000`) only flips `.preferredColorScheme` on workspace lists and forms because `.scrollContentBackground(.hidden)` is called only once in the entire app (`IPadDefaultUpNextPanel`, `IPadNowPlayingSplitView.swift:1047`). Even inside `IPadNowPlayingSplitView`, switching from `Up Next` to `Saved Queues` (`:1129-1161`) flashes back to default iOS white/black because `IPadDefaultSavedQueuesPanel` omits `.scrollContentBackground(.hidden)` and `.background(palette.canvasBackground)`. `AlbumDetailView.heroTintBackground` (`:250`) also hardcodes `Color(uiColor: .systemBackground)`.
- **Concrete code-level fix:**
  1. Fix `MobileDesignTokens` `.studio` and `.studioMono` palettes so `surfaceBackground` uses `Color(uiColor: .secondarySystemBackground)` (`#F2F2F7` light / `#1C1C1E` dark) for cards placed on `canvasBackground` (or introduce a distinct `groupedSurfaceBackground` for cards placed on `groupedBackground`).
  2. Replace raw `Color(uiColor: .secondarySystemGroupedBackground)` cards inside `ScrollView` in `MobileHomeView`, `GenresAndComposersView`, `ArtistsListView`, `ArtistDetailView`, and `MobileSearchView` with `palette.surfaceBackground` (and apply `.background(palette.canvasBackground)` on those `ScrollView`s, or `.background(palette.groupedBackground)` with white grouped cards).
  3. Add `.scrollContentBackground(.hidden).background(palette.canvasBackground)` to `IPadDefaultSavedQueuesPanel` (`:1161`), and apply `.scrollContentBackground(.hidden).background(palette.groupedBackground)` (via a reusable `.mobileGroupedListSurface()` modifier) on themed `Form`/`List` views (`MobileSettingsView` hierarchy, `IPadWorkspaceView` sidebar/detail, `AlbumDetailView` when custom theme is active).

### `IPD-M6` Stacked Now Playing fallback (`useSplit == false`) nests `List`/`ScrollView` panels inside a `ScrollView` with a cramped 340 pt height and zero top padding
- **Locations:**
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:283-296`
  - `iOS/Sources/Design/MobileDesignTokens.swift:97-102`
- **User impact / craft issue:**
  When `nowPlayingUsesSplitLayout` returns `false` (narrow Stage Manager window `< 680 pt` or iPad Portrait at `accessibility3` to `accessibility5` where `820 < 900`), `IPadNowPlayingSplitView` renders `leadingColumnContent` and `trailingPanelColumn` stacked inside an outer `ScrollView` (`:284-295`). `trailingPanelColumn` hosts a `List` (`IPadDefaultUpNextPanel`, `IPadDefaultSavedQueuesPanel`) or inner `ScrollView` (`LyricsView`), constrained only by `.frame(minHeight: 340)`. Nesting `List` inside `ScrollView` collapses the queue/lyrics area to a cramped 340 pt inner scroll viewport that fights gestures with the outer scroll view (at `accessibility3`, 340 pt barely fits two rows!). Additionally, `leadingColumnContent` (`:286`) has zero `.padding(.top)`, causing the hero artwork to touch the top bar divider.
- **Concrete code-level fix:**
  1. Add `.padding(.top, MobileDesignTokens.space16)` to `leadingColumnContent` in the stacked branch.
  2. In stacked mode (`!useSplit`), avoid nesting a `List`/`ScrollView` below the player inside a single `ScrollView`: either switch to a top-level segmented control / sheet toggle (`Player` vs `Up Next` / `Saved Queues` / `Lyrics`, matching compact `NowPlayingView` ergonomics) OR size the trailing panel explicitly to `max(420, proxy.size.height * 0.65)` and use a `LazyVStack` (non-scrolling) for Up Next / Saved Queues when embedded inside the outer `ScrollView`.

### `IPD-M7` `NowPlayingStyle` modes `.technicalConsole`, `.fullBleedArtwork`, and `.vinylDisc` have overflow, duplicate telemetry, upscaling, and border artifacts on iPad
- **Locations:**
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:448-557`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:671-678, 730-737`
  - `iOS/Sources/Artwork/MobileArtworkImage.swift:59-63`
- **User impact / craft issue:**
  1. **`.technicalConsole` duplicates telemetry and overflows short windows (`:453, :501-509`):** `styledArtwork` renders a 240 pt artwork plus the 4-cell `technicalTelemetryGrid` (~105 pt tall = 357 pt total, ignoring `edge` shrinkage below 240 pt in short Stage Manager heights), and then `leadingColumnContent` renders `telemetryBadgeRow` (`:453`) directly below it, repeating the exact same Format, Resolution, Output, and Loudness data twice and pushing Speaker/EQ/Sleep below the fold in landscape.
  2. **`.fullBleedArtwork` ignores height constraints and upscales a 360 pt bitmap (`:511-516`):** It sets `maxWidth: min(edge + 48, 440), maxHeight: min(edge + 48, 440)`. On 11-inch landscape (820 pt tall), `edge + 48 = 388 pt`, pushing total column height past 752 pt (overflowing utility pills on 2-line titles/subtitles) while upscaling the 360 pt `MobileArtworkImage` (`SonoKeepMobileApp.swift:675, 734`) up to 440 pt.
  3. **Double borders & `.vinylDisc` clipped square border (`:478, :483-489, :505, :515`):** `MobileArtworkImage` already applies `.clipShape(RoundedRectangle(...))` and `.strokeBorder(...)` (`MobileArtworkImage.swift:59-63`). Wrapping it in `.mobileArtworkFrame(...)` paints a second stroke border on `.standard`, `.technicalConsole`, and `.fullBleedArtwork`; in `.vinylDisc`, clipping `MobileArtworkImage` to `Circle()` leaves faint straight inner border edges inside the circle.
- **Concrete code-level fix:**
  1. Hide `telemetryBadgeRow` (`:453`) when `palette.effectiveNowPlayingStyle == .technicalConsole`, and clamp `.technicalConsole` artwork edge to `max(120, min(edge - 88, 220))` so artwork + telemetry grid fit within the same vertical budget as `.standard`.
  2. In `.fullBleedArtwork`, cap height to `min(max(150, metrics.containerHeight - 390), min(metrics.nowPlayingLeadingColumnWidth - 16, 440))` (using tighter horizontal padding so it genuinely feels edge-to-edge without overflowing landscape), and decode hero artwork at `size: 440` in `SonoKeepMobileApp.swift:675, 734`.
  3. Add a `showsBorder: Bool = true` parameter (or `clipShape` parameter) to `MobileArtworkImage` so `IPadNowPlayingSplitView` owns the single outer frame/circle stroke without double borders or square-border artifacts inside `.vinylDisc`.

### `IPD-M8` Detail views branch on `horizontalSizeClass == .regular` without measuring actual column width or accessibility Dynamic Type
- **Locations:**
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:163-165, 204`
  - `iOS/Sources/Library/AlbumDetailView.swift:257-295, 334-352`
  - `iOS/Sources/Library/ArtistsListView.swift:116, 142-200`
  - `iOS/Sources/Playback/PerRouteEQSheet.swift:153-162`
- **User impact / craft issue:**
  1. `IPadWorkspaceView` computes `MobileLayoutMetrics(size: proxy.size)` from the entire window width (including the 260 pt sidebar) and injects that into the detail column (`:204`), so detail views cannot tell when the sidebar leaves only 458 pt (13-inch 1/2 Split View) or 560 pt (11-inch Portrait).
  2. `AlbumDetailView` (`:257`) renders a 240x240 pt side-by-side artwork header whenever `horizontalSizeClass == .regular`. At 458 pt detail width, `458 - 32 - 240 - 24 = 162 pt` remains for the title, artist, metadata, and Play/Shuffle buttons; conversely, on 13-inch full landscape (~1100 pt detail width), `playbackButtons` (`:334-352`) stretches `Play` and `Shuffle` across ~780 pt (~380 pt per button!).
  3. `ArtistDetailView` (`:116`) and `PerRouteEQSheet` (`:153`) branch on `horizontalSizeClass == .regular` without checking `!dynamicTypeSize.isAccessibilitySize`, crushing the 2-column EQ frequency/dB sliders (`PerRouteEQSheet`) and the 164 pt album grid + horizontal `Play All`/`Shuffle`/count header (`ArtistDetailView`) at `accessibility3` to `accessibility5`.
- **Concrete code-level fix:**
  1. Inject detail-column-scoped `MobileLayoutMetrics` inside `IPadWorkspaceView`'s `detail:` closure via a `GeometryReader` around the detail `NavigationStack` (keeping window-level metrics for the dock bar).
  2. In `AlbumDetailView`, use side-by-side layout only when `detailWidth >= 560 && !dynamicTypeSize.isAccessibilitySize`, scale artwork gracefully (`detailWidth < 680 ? 180 : 240`), and cap `playbackButtons` width to `.frame(maxWidth: 380)` on regular width.
  3. Add `@Environment(\.dynamicTypeSize)` guards (`&& !dynamicTypeSize.isAccessibilitySize`) to `ArtistDetailView.swift:116` and `PerRouteEQSheet.swift:153`.

### `IPD-M9` Now Playing modal/multi-window handoff, queue parity, optimistic Love, and `AVRoutePickerView` hit-area defects
- **Locations:**
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:131-196`
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:210-212`
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:361-380, 597-605, 944-1075, 1265-1285`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:188-190, 383-389`
  - `iOS/Sources/Playback/AirPlayRoutePickerRepresentable.swift:18-32`
  - `iOS/Sources/Playback/NowPlayingSongMenu.swift:75-99`
- **User impact / craft issue:**
  1. **Duplicate `.fullScreenCover` during Stage Manager resize:** `MobileAdaptiveShellView` places one `.fullScreenCover(isPresented: $isPresentingNowPlaying)` inside `IPadWorkspaceView` (`:210`) and a second inside `compactPhoneShell` (`:193`). Resizing across the `.regular`/`.compact` boundary while Now Playing is open tears down one cover while trying to present the other in the same pass, risking dropped presentations or UIKit transition warnings; resizing from `.regular` `.settings`/`.macSync`/`.importMusic` to `.compact` also silently drops the user back to `Home`.
  2. **`Open in Window` leaves two identical Now Playing screens side by side:** Tapping `Open in Window` inside `IPadNowPlayingSheetHost` (`SonoKeepMobileApp.swift:387`) opens the dedicated Now Playing window without dismissing the in-app full-screen cover.
  3. **Queue parity gap vs compact iPhone:** `IPadDefaultUpNextPanel` (`:944-1075`) lacks `Clear Queue` (present in `QueueAndSavedQueuesSheet.swift:189`), lacks `Before This Song` / `Now Playing` / `Up Next` section grouping, and omits album names from queue subtitles.
  4. **Non-optimistic Love toggle on iPad:** `IPadNowPlayingSplitView` routes Love through `libraryStore.toggleLoved(for:)` (`SonoKeepMobileApp.swift:189`), which waits for a full `MobileLibraryStore.reload()` before updating the heart icon (unlike compact `NowPlayingView.swift:451` which calls `controller.toggleLoveCurrentTrack()` for instant feedback).
  5. **`AVRoutePickerView` overlay hit area on wide capsules:** `IPadDefaultAirPlayButton` (`:1278-1283`) overlays a plain `AVRoutePickerView` whose internal `UIButton` does not expand to fill wide route labels (e.g. `"Living Room HomePod"`), leaving left/right capsule margins unresponsive to taps.
- **Concrete code-level fix:**
  1. Hoist a single `.fullScreenCover(isPresented: $isPresentingNowPlaying)` onto the outer `Group` in `MobileAdaptiveShellView` and swap its inner view by `horizontalSizeClass`; preserve `.settings`/`.macSync`/`.importMusic` into `activeCompactSheet` when transitioning `.regular` -> `.compact`.
  2. In `IPadNowPlayingSheetHost`, call `openNowPlayingWindow(); dismiss()` on `onOpenInNewWindow` so detaching Now Playing reveals the library underneath.
  3. Add `onClearQueue: (() -> Void)?` with confirmation dialog and sectioned `Before This Song` / `Now Playing` / `Up Next` headers to `IPadDefaultUpNextPanel`.
  4. Route `onToggleLove` in `makeNowPlayingActions` through `playbackController.toggleLoveCurrentTrack()` when `track.id == playbackController.currentTrack?.id` (still syncing DB/library), giving instant heart feedback on large libraries.
  5. Subclass `AVRoutePickerView` inside `AirPlayRoutePickerRepresentable` to override `layoutSubviews()` so its internal `UIButton` subview always matches `bounds` (making the entire capsule tappable).

---

## Minors

### `IPD-m1` Deleting a playlist opened from the iPad sidebar leaves the detail view stuck on "Playlist Not Found"
- **Locations:** `iOS/Sources/iPad/IPadWorkspaceView.swift:245-269, 348-349`; `iOS/Sources/Library/PlaylistsView.swift:419-432`
- **User impact / craft issue:** When a user selects a playlist directly in the iPad sidebar (`selection = .playlist(id)`) and chooses `... -> Delete Playlist`, `ManualPlaylistDetailView` calls `dismiss()` (`:423`), which is a no-op at the root of the detail `NavigationStack`. `selection` keeps the deleted UUID, rendering `"Playlist Not Found"` (`:431`) until the user manually clicks another sidebar row.
- **Concrete code-level fix:** In `IPadWorkspaceView`, add `.onChange(of: sidebarPlaylists.map(\.id))` so if `case .playlist(let id) = selection` is no longer in `sidebarPlaylists`, `selection` resets cleanly to `.library(.playlists)`.

### `IPD-m2` Explicit `.mobilePresentationSizingForm()` / `.mobilePresentationSizingPage()` and `.mobileTheme` are missing on 12+ iPad sheets
- **Locations:**
  - `iOS/Sources/App/SonoKeepMobileApp.swift:531-570` (`macSync`, `wifiTransfer`, `sleepTimer`, `supporter`, `syncScope`, `importHub`)
  - `iOS/Sources/Sync/MacSyncDetailView.swift:51-53` (`MacSyncPairingSheet`)
  - `iOS/Sources/Library/PlaylistsView.swift:144, 175, 384, 389, 566, 590`
  - `iOS/Sources/Library/AlbumDetailView.swift:72-97` (`MobileTagEditorSheet`, `AddToPlaylistSheet`, `MobileAlbumNoteEditorSheet`)
  - `iOS/Sources/Home/MobileHomeView.swift:39` and `HomeSectionEditorSheet.swift:52-57`
  - `iOS/Sources/Playback/NowPlayingSongMenu.swift:75-99`
- **User impact / craft issue:**
  1. Only 4 sheet sites apply `.mobilePresentationSizingForm()` or `.mobilePresentationSizingPage()`. `MacSyncPairingSheet` gets `.mobilePresentationSizingForm()` from `UtilitySheetDestinationView` (`:530`) but not from `MacSyncDetailView` (`:52`). `SleepTimerSheet` uses only `.presentationDetents([.medium, .large])` (ignored by iPad form sheets), while `SmartPlaylistEditorView`, `PlaylistTrackPickerSheet`, `MobileSyncScopeEditorView`, `ImportHubView`, `SupporterView`, `HomeSectionEditorSheet`, `AddToPlaylistSheet`, and `MobileAlbumNoteEditorSheet` omit explicit iOS 18+/26 sizing.
  2. Sheets presented from child views (`NowPlayingSongMenu`, `AlbumDetailView`, `AlbumsGridView`, `SongsListView`, `ArtistsListView`, `PlaylistsView`, `MobileHomeView`, `MacSyncDetailView`) do not re-apply `.mobileTheme(cosmetics:entitlement:)`, so forced Light/Dark themes (`Braun Paper`, `Braun Graphite`, `Midnight OLED`, etc.) can revert to system appearance inside UIKit-backed sheets.
- **Concrete code-level fix:** Apply `.mobilePresentationSizingForm()` inside the root `body` of compact form sheets (`MacSyncPairingSheet`, `SleepTimerSheet`, `AddToPlaylistSheet`, `HomeSectionEditorSheet`, `MobileAlbumNoteEditorSheet`, `WiFiBrowserTransferView`, New/Rename Playlist) and `.mobilePresentationSizingPage()` inside wide editors/browsers (`SmartPlaylistEditorView`, `PlaylistTrackPickerSheet`, `MobileSyncScopeEditorView`, `SupporterView`, `ImportHubView`, `MacSyncDetailView` modal). Add a lightweight `.mobileSheetTheme()` helper reading `@Environment(\.mobileCosmetics)` and `@Environment(\.mobileSupporterEntitlement)` to reapply `.mobileTheme` on every child-view `.sheet`.

### `IPD-m3` Dock Next button lacks disabled state, double-borders upscaled 40 pt artwork, and compact Split View / Slide Over mini-player buttons miss 44 pt HIG targets
- **Locations:**
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:452-477, 516-524`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:390-397`
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:550-570, 635-657`
- **User impact / craft issue:**
  1. In `IPadMiniPlayerDockBar`, the Next button (`:516-524`) is missing `.disabled(!state.canSkipForward)`, disagreeing with `IPadNowPlayingSplitView.swift:756` on the last track when Repeat is off.
  2. `SonoKeepMobileApp.swift:394` decodes dock artwork at `size: 40`, then `IPadMiniPlayerDockBar` scales it to `44x44` and wraps `MobileArtworkImage` (which already draws a border) in a second `.mobileArtworkFrame(cornerRadius: 6)` (`:453-454`).
  3. At `accessibility3` to `accessibility5`, dock Title and Subtitle stay `.lineLimit(1)` (`:461, :467`) and Lyrics/Queue buttons vanish completely.
  4. In 1/3 Split View / Slide Over (`horizontalSizeClass == .compact`), `CompactMiniPlayerAccessoryView` (`:555, :566`) uses `36x36` buttons (no `.disabled(!state.canSkipForward)` and no `.mobilePointerHover`), and `CompactLegacyMiniPlayerBar` (`:640, :651, :655`) uses `40x40` buttons with a flawed disabled check (`state.queue.count <= 1 && state.repeatMode == .off`, which stays enabled on track 5 of 5!).
- **Concrete code-level fix:** Add `.disabled(!state.canSkipForward)` to `IPadMiniPlayerDockBar`, `CompactMiniPlayerAccessoryView`, and `CompactLegacyMiniPlayerBar`; decode `miniArtwork` at `size: 44` without double-wrapping `.mobileArtworkFrame`; allow `lineLimit(2)` on dock Title at accessibility sizes; raise compact mini-player Play/Next hit targets to `minWidth: 44, minHeight: 44` (with `36x36` only when `placement == .inline` in iOS 26 compact bar) and add `.mobilePointerHover(.highlight)`.

### `IPD-m4` Settings and Add Music duplicate Mac Sync as a modal sheet on iPad, and Settings' Library footer describes hidden rows
- **Locations:**
  - `iOS/Sources/Settings/MobileSettingsView.swift:253-332, 336-433`
  - `iOS/Sources/Import/ImportHubView.swift:46-53`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:414, 486`
- **User impact / craft issue:**
  1. `MobileSettingsView` smartly hides `Add Music` and `Browser Wi-Fi Transfer` on `horizontalSizeClass == .regular` (`:255, :289`) because `Add Music` is in the sidebar, leaving only `Rescan Linked Folders` in the `Library` section. Yet the footer (`:330`) still reads `"Import local audio files or link folders from Files, transfer over local Wi-Fi, or pull DRM-free tracks from the Music app."`, referencing controls that are not there.
  2. Both `MobileSettingsView` (`:336`) and `ImportHubView` (`:46`) still open Mac Sync as a redundant modal sheet on iPad regular even though `Mac Sync` is a first-class sidebar destination directly above `Add Music` and `Settings`.
- **Concrete code-level fix:** Make `importFooterView` (`MobileSettingsView.swift:330`) adapt for `horizontalSizeClass == .regular` (`"Rescan linked folders from Files or external drives. Use Add Music in the sidebar to import new folders or start Wi-Fi transfer."`). On iPad regular, wire `onOpenMacSync` in `ImportHubView` and `MobileSettingsView` to switch `sidebarDestination = .macSync` (or omit the duplicate top `Mac` section in `ImportHubView` when `horizontalSizeClass == .regular` and `showsDoneButton == false`).

### `IPD-m5` `MobileSearchView` still returns album-only song matches (`N-n4`), skips recording non-song recent searches, leaves `isSearching` stale, and drops 2-column layout when `songs` is empty
- **Locations:**
  - `Sources/SonoKeepCore/Search/FuzzyLibrarySearch.swift:959-966`
  - `iOS/Sources/Search/MobileSearchView.swift:44-63, 146-156, 221-274, 365-403, 506-530`
- **User impact / craft issue:**
  1. `N-n4` remains open: searching an album name lists all of its tracks under `Songs` via the `item.combinedNormalized` fallback even when the album already appears in `Albums` and `Top Result`.
  2. Tapping an Album, Artist, Composer, or Playlist search result never calls `store.recordRecentSearch(trimmedQuery)` (only Song and Lyric taps do).
  3. Navigating away from Search via the sidebar while `.searchable` is active never resets `searchPresentation?.wrappedValue = false` in `.onDisappear`, risking a stale `isSearching == true` state for subsequent `Cmd+F` presses.
  4. `resultsListView` (`:150-151`) requires `!results.songs.isEmpty && hasDetails` to show `wideResults`; searching for a composer, playlist, or lyric with matching albums/artists/lyrics but zero song-title hits falls back to a stretched full-width iPhone list.
  5. `songResultRow` context menu (`:344-362`) omits `Add to Playlist`, `Love`, `Rate`, and `Edit Tags`.
- **Concrete code-level fix:**
  1. In `FuzzyLibrarySearch.swift:959-966`, score song fallback against `title + artist` (excluding album-only hits when an album match exists with a higher score).
  2. Add `.simultaneousGesture(TapGesture().onEnded { store.recordRecentSearch(trimmedQuery) })` (or `.onAppear` on detail navigation) for Album/Artist/Composer/Playlist search links.
  3. Reset `searchPresentation?.wrappedValue = false` in `MobileSearchView.onDisappear`.
  4. Show `wideResults` whenever `horizontalSizeClass == .regular && area.size.width >= 740 && !dynamicTypeSize.isAccessibilitySize` and at least two result categories are non-empty (balancing populated sections across the two columns).

### `IPD-m6` Secondary library detail views (`MobileCategoryDetailView`, `FolderNodeDetailView`, `ManualPlaylistDetailView`, `SmartPlaylistDetailView`) are stretched iPhone lists missing playing indicators and track menus
- **Locations:**
  - `iOS/Sources/Library/GenresAndComposersView.swift:103-218`
  - `iOS/Sources/Library/FoldersBrowserView.swift:58-161`
  - `iOS/Sources/Library/PlaylistsView.swift:219-352, 440-540`
- **User impact / craft issue:**
  Unlike `AlbumDetailView`, `ArtistDetailView`, and `SongsListView`, these four detail screens render full-width stretched `Play` / `Shuffle` button bars (~900 pt wide on 13-inch iPad), show no accent/waveform playing indicator on the active track, provide no `...` menu or right-click `.contextMenu` (cannot Play Next, Add to Queue, Love, Rate, Add to Playlist, or Edit Tags), and keep `Play`/`Shuffle` in a non-wrapping `HStack` at accessibility Dynamic Type sizes. `MobileCategoryDetailView` also lists matching albums as single-column phone rows instead of an adaptive album grid like `ArtistDetailView`.
- **Concrete code-level fix:** Share a unified `MobileTrackRow` component (supporting playing waveform/accent state, `.contextMenu`, trailing 44x44 `...` menu, `.mobileDraggableTrack`, and `.mobilePointerHover`) across all four screens; cap `Play`/`Shuffle` button groups to `maxWidth: 380` on regular width and stack vertically at `dynamicTypeSize.isAccessibilitySize`; render `MobileCategoryDetailView`'s albums in an adaptive `LazyVGrid` on regular width matching `ArtistDetailView`.

### `IPD-m7` Undersized touch targets (`28x28` ellipsis, `~32 pt` filter pills) and VoiceOver state gaps
- **Locations:**
  - `iOS/Sources/Library/ArtistsListView.swift:359`
  - `iOS/Sources/Library/AlbumsGridView.swift:193-204`
  - `iOS/Sources/Library/SongsListView.swift:345-355`
  - `iOS/Sources/iPad/IPadWorkspaceView.swift:476`
  - `iOS/Sources/Library/GenresAndComposersView.swift:206-215`
- **User impact / craft issue:**
  1. `ArtistDetailView.artistTrackRow`'s trailing `...` button is `28x28 pt` (`ArtistsListView.swift:359`), failing the 44x44 pt Apple HIG minimum touch target (compare `44x44` in `SongsListView.swift:451` and `AlbumDetailView.swift:478`).
  2. `AlbumsGridView.releaseTypeFilterBar` pills (`:193-204`) have `padding(.vertical, 6)` (~32 pt tall, below 44 pt HIG).
  3. `SongsListView` `iPadSongsTable` (`:345-355`) omits `.accessibilityLabel("Loved")` on the heart icon and omits `.accessibilityValue("Playing"/"Paused")` on the active row (both exist in the `List` branch at `:522, :535`).
  4. `IPadMiniPlayerDockBar` (`:476`) reads `"Now Playing: <title>"` without the artist name.
  5. `MobileCategoryDetailView`'s `Pin to Home` toolbar button (`:206-215`) gives no pinned state indicator or VoiceOver feedback after tapping.
- **Concrete code-level fix:** Raise `artistTrackRow` menu label to `.frame(width: 44, height: 44).contentShape(Rectangle())`; give `releaseTypeFilterBar` buttons `.frame(minHeight: 44)` (with capsule visual height or comfortable padding); mirror `Loved` and `Playing`/`Paused` accessibility metadata in `iPadSongsTable`; include artist in the dock's `.accessibilityLabel`; and toggle `Pin to Home` to `"Pinned"` (`checkmark` icon + disabled/toggle state) when `store.homeConfig` already contains that genre.

### `IPD-m8` Pointer hover (`.mobilePointerHover`) is absent on ~80% of interactive iPad controls, and Now Playing utility pills hover as rectangles
- **Locations:**
  - Present only in 7 files (`IPadWorkspaceView`, `IPadNowPlayingSplitView`, `IPadDragDropModifiers`, and the 4 `Settings/` views).
  - Missing across all of `Library/`, `Home/`, `Search/`, `Import/`, `Sync/`, `Store/`, `TagEditor/`, `NowPlayingSongMenu.swift:67-73`, `PerRouteEQSheet.swift`, `SleepTimerSheet.swift`, and `IPadNowPlayingSplitView.swift:402-417, 796-831`.
- **User impact / craft issue:**
  On iPadOS with a trackpad or mouse (`UIApplicationSupportsIndirectInputEvents: true` in `Info.plist:86`), moving the pointer across album covers, artist cards, genre/composer tiles, search results, Home cards, Play/Shuffle CTAs, `NowPlayingSongMenu` ellipsis, EQ/Sleep buttons, or Sync/Import actions produces zero cursor lift or highlight feedback. Additionally, in `IPadNowPlayingSplitView.swift:799, 811, 828`, `.mobilePointerHover(.highlight)` is attached outside the capsule's `.contentShape(Capsule())`, producing a rectangular hover halo around pill buttons.
- **Concrete code-level fix:**
  1. Attach `.mobilePointerHover(.lift)` to artwork cards (`AlbumsGridView`, `ArtistsListView`, `MobileHomeView.albumShelfCard`, `ArtistDetailView` album cards) and `.mobilePointerHover(.highlight)` to list/table/search rows, genre/composer tiles, toolbar buttons (`NowPlayingSongMenu`, Sort, Filter, Select, `...`), Play/Shuffle buttons, error banner actions (`IPadNowPlayingSplitView:402-417`), and `Import`/`Sync`/`EQ`/`SleepTimer` interactive rows.
  2. Place `.contentShape(.hoverEffect, Capsule())` (or apply `.mobilePointerHover(.highlight)` directly inside `PlayerUtilityCapsule`) so `Speaker`, `EQ`, and `Sleep` pills highlight cleanly in a capsule shape.

### `IPD-m9` Grouped Settings, Import, Sync, and Home lists stretch 900 to 1100 pt wide on 11-inch and 13-inch iPad landscape
- **Locations:**
  - `iOS/Sources/Settings/MobileSettingsView.swift:180`, `MobileAppearanceSettingsView.swift:38`, `MobilePlaybackSettingsView.swift:86`, `MobileStorageAndPrivacyView.swift:160`
  - `iOS/Sources/Import/ImportHubView.swift:45`, `WiFiBrowserTransferView.swift:18`, `EmptyLibraryView.swift:34`
  - `iOS/Sources/Sync/MacSyncDetailView.swift:21`, `MobileSyncScopeEditorView.swift:36`
  - `iOS/Sources/Home/MobileHomeView.swift:284-567`
- **User impact / craft issue:**
  On 11-inch (920 pt detail) and 13-inch (1100 pt detail) landscape iPads, grouped forms and Home track cards stretch edge-to-edge with labels on the far left and toggles/values/durations 850 to 1050 pt away on the far right, far past Apple HIG's ~640 to 740 pt readable content width.
- **Concrete code-level fix:**
  1. Apply a reusable `.mobileReadableFormMargins()` modifier (using `.contentMargins(.horizontal, max(20, (detailWidth - 720) / 2), for: .scrollContent)` on iOS 17+ when `detailWidth > 760`) to `MobileSettingsView`, its 3 subpages, `ImportHubView`, `WiFiBrowserTransferView`, `EmptyLibraryView`, `MacSyncDetailView`, and `MobileSyncScopeEditorView`.
  2. On `MobileHomeView` (`horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize`), lay out `Most Played`, `Loved`, `This Time Last Year`, `Saved Queues`, and `Smart Playlists` in a 2-column `LazyVGrid` of compact track/queue rows instead of full-width 1068 pt rows.

---

## Polish

### `IPD-p1` Now Playing utility pills (`Speaker`, `EQ`, `Sleep`) lack active/inactive contrast and stack unevenly on long route names
- **Locations:** `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:781-831, 1251-1285`
- **User impact / craft issue:** All three pills render `palette.accentColor` on `.secondarySystemFill` regardless of whether EQ or Sleep Timer is enabled, muting active-state scannability. Also, long Bluetooth/AirPlay route names (e.g. `"Studio AirPods Pro (2nd Gen)"`) cause `ViewThatFits(in: .horizontal)` (`:782`) to collapse all three pills into an unaligned vertical stack (`:788-792`), pushing controls down in landscape.
- **Concrete code-level fix:** Pass `isActive: Bool` into `PlayerUtilityCapsule` (using `palette.primaryInk` on `.secondarySystemFill` when off, and `palette.accentColor` on `palette.accentColor.opacity(0.15)` when active, matching Shuffle/Repeat above it). Cap `IPadDefaultAirPlayButton` label with `.frame(maxWidth: 165)` (truncating cleanly at tail) so the 3-pill `HStack` stays on a single row in regular widths; in the `VStack` accessibility fallback, apply `.frame(maxWidth: .infinity)` to each pill.

### `IPD-p2` Portrait Now Playing caps hero artwork at 340 pt on 13-inch iPad Pro and creates a ~280 pt top drop against the right panel
- **Locations:** `iOS/Sources/Design/MobileDesignTokens.swift:111-121`; `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:429-441`
- **User impact / craft issue:** Vertical centering (`minHeight: area.size.height` at `:436`) fixed `R3-n3`'s empty bottom third, but on 13-inch Portrait (1032x1376 pt), capping artwork at `340 pt` leaves ~43 pt dead margin on each side of the artwork inside the 475 pt column and pushes the top of the cover ~280 pt lower than the top of the Up Next/Lyrics column.
- **Concrete code-level fix:** Raise `nowPlayingArtworkSize(inSplitLayout: true)` cap to `min(400, max(150, min(maxByWidth, maxByHeight)))` when `containerHeight >= 980`, and use weighted vertical spacers (`Spacer(minLength: 0)` top vs 1.25x bottom, or modest upper-center optical bias) so the hero artwork feels anchored with the right panel.

### `IPD-p3` Home `"See All"` pushes duplicate `Albums`/`Playlists` stacks under Home and uses 16 pt margins instead of `metrics.horizontalMargin`
- **Locations:** `iOS/Sources/Home/MobileHomeView.swift:178, 217-222, 249-254, 516-521, 590`; `iOS/Sources/Library/AlbumsGridView.swift:145, 222`
- **User impact / craft issue:** Tapping `See All` on Home pushes a second `AlbumsGridView` or `PlaylistsView` onto Home's `NavigationStack` while `Home` stays highlighted in the iPad sidebar. Meanwhile `MobileHomeView` and `AlbumsGridView` hardcode 16 pt horizontal padding instead of `metrics.horizontalMargin` (20/24 pt), and `AlbumsGridView` decodes 180 pt artwork for grid cells that grow up to 240 pt on 13-inch iPad (`:222`).
- **Concrete code-level fix:** Expose an environment action (`iPadSelectSidebarDestination`) so Home's `See All` switches the iPad sidebar directly to `.library(.albums)` or `.library(.playlists)` (keeping `NavigationLink` on compact iPhone); read `mobileLayoutMetrics.horizontalMargin` in `MobileHomeView` and `AlbumsGridView`, and decode `AlbumsGridView` artwork at `size: 240`.

### `IPD-p4` Smart Playlists do not appear in the iPad sidebar, and Saved Queues has minor pluralization/prefill nits
- **Locations:** `iOS/Sources/iPad/IPadWorkspaceView.swift:245-269`; `iOS/Sources/App/SonoKeepMobileApp.swift:324`; `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:971, 1108, 1144`
- **User impact / craft issue:** `IPadWorkspaceView` displays only `manualPlaylists` in the sidebar `Playlists` section, hiding Smart Playlists one tap deeper under `Library -> Playlists`. Inside `IPadDefaultSavedQueuesPanel`, line 1144 formats `"\(saved.trackIDs.count) tracks"` (printing `"1 tracks"` for a 1-track queue), and `Save Queue` (`:971, :1108`) starts with an empty text field instead of pre-filling the current album name or `"Queue N"` like `QueueAndSavedQueuesSheet.swift:362`.
- **Concrete code-level fix:** Add `.smartPlaylist(UUID)` to `IPadSidebarDestination` and show Smart Playlists alongside Manual Playlists (distinguished by `gearshape.2`) in the sidebar `Playlists` section; use `MobileLibraryFormatting.songCountLabel` (or singular `"track"`/`"tracks"`) at `:1144`; pre-fill `newQueueName` from `state.currentTrack?.album` or `"Queue \(state.savedQueues.count + 1)"`.

### `IPD-p5` Narrow Now Playing `topBar` uses conditional `Label` text instead of `.labelStyle(.iconOnly)`, and `technicalTelemetryGrid` prints `"48.0 kHz"`
- **Locations:** `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:311-380, 535-537`
- **User impact / craft issue:** Hiding `Text(...)` inside `Label { if showLabels { Text(...) } } icon: { ... }` can leave residual label spacing on narrow windows (`< 640 pt`), and `technicalTelemetryGrid` (`:536`) formats integer kHz rates as `"48.0 kHz"` / `"96.0 kHz"` instead of `"48 kHz"` / `"96 kHz"` (inconsistent with `IPadMiniPlayerDockBar.swift:581-583` and `NowPlayingView.swift:706-709`).
- **Concrete code-level fix:** Use standard `Label("Done", systemImage: "chevron.down").labelStyle(showLabels ? .titleAndIcon : .iconOnly)` (same for `Show Library` and `Open in Window`), and extract a shared `MobileDesignTokens.formatSampleRate(hz:)` helper used by dock, compact Now Playing, and `technicalTelemetryGrid`.

### `IPD-p6` Minor copy, SF Symbol, and Supporter accent RGB drift across surfaces
- **Locations:** `iOS/Sources/Library/AlbumDetailView.swift:459` vs `SongsListView.swift:427` / `NowPlayingSongMenu.swift:64`; `iOS/Sources/Playback/NowPlayingView.swift:618, 644` vs `IPadNowPlayingSplitView.swift:806, 822`; `iOS/Sources/Store/SupporterStoreManager.swift:40-53` vs `MobileDesignTokens.swift:294-307`; `iOS/Sources/Store/SupporterView.swift:26, 41`
- **User impact / craft issue:** Track menus alternate between `"Love"`/`"Remove Love"` and `"Love Song"`/`"Remove from Loved"`; compact Now Playing uses `slider.vertical.3` + `moon` while iPad Now Playing and Settings use `slider.horizontal.3` + `moon.zzz`; and `MobileCosmeticColors.color(for: SupporterAccentColor)` duplicates slightly different RGB tuples than `MobileDesignTokens.accentColor(for:)` while `SupporterView` ignores `palette.accentColor` in `Studio Mono`.
- **Concrete code-level fix:** Standardize track menu wording to `"Love Song"` / `"Remove from Loved"`, standardize EQ/Sleep icons on `slider.horizontal.3` and `moon.zzz` everywhere, and make `MobileCosmeticColors` delegate directly to `MobileDesignTokens` as the single color source of truth.

---

## Design Discipline & Accessibility Verification

| Check | Result | Findings / Evidence |
|---|---|---|
| Zero emojis in UI copy | **Pass** | Automated Unicode scan across all `iOS/Sources/**/*.swift`: 0 matches. |
| Zero banned hype words / nags | **Pass** | Grep across `iOS/Sources/` confirmed plain, factual copy everywhere. Supporter stays quiet and optional. |
| Zero fake glass / neon glows / custom gradients | **Pass** | Zero `LinearGradient`/`RadialGradient`/`AngularGradient`, zero `.shadow(`, zero `.blur(`, zero custom glass; only native `.bar` and `.regularMaterial`. |
| SF Symbol validity | **Pass** | All 80+ symbols referenced in `iOS/Sources/` are valid iOS 17+ SF Symbols. |
| Contrast across all themes & accents | **Fail** | `IPD-M4` (dark-mode `.borderedProminent` buttons 1.9:1 to 2.97:1 on all 10 custom accents), `IPD-M5` (Light Mode white-on-white cards). |
| Multi-window isolation & parity | **Fail** | `IPD-B1` (dead commands in Now Playing window), `IPD-B2` (singleton sheet/fileImporter collisions), `IPD-M9` (`Open in Window` leaves duplicate cover). |
| Hardware keyboard & text input safety | **Fail** | `IPD-B1` (`Cmd+Arrows` hijack text editing), `IPD-B3` (`Cmd+F`/nav shortcuts do not pop `NavigationStack`). |
| Drag & drop completeness | **Fail** | `IPD-M2` (zero library/search views are draggable to sidebar playlists; dynamic `UTType`). |
| Pointer hover discipline | **Partial** | `IPD-m8` (only 7 files have `.mobilePointerHover`; rectangular hover on utility pills). |
| Touch target & Dynamic Type hygiene | **Partial** | `IPD-M6`, `IPD-M8`, `IPD-m3`, `IPD-m7` (28 pt ellipsis in `ArtistDetailView`, 32 pt filter pills, 36/40 pt compact mini-player buttons, nested `List` at `accessibility3+`). |

---

## Top 10 Highest-Leverage iPad Craft Polish Opportunities

1. **Make `SongsListView`'s iPad `Table` feel truly native (`IPD-M3`, `IPD-M2`)**
   Enable full-row click-to-play, native multi-select (`Table(selection:)` without tearing down into a phone `List`), right-click `.contextMenu`, drag-to-sidebar-playlist, Split View column width adaptation, and toolbar access to `Recently Added` / `Most Played` / `Rating` sorts. This immediately elevates the most-used desktop-class screen on iPad.
2. **Wire per-window scene presentation state and clean `NavigationStack` resets (`IPD-B2`, `IPD-B3`, `IPD-M9`)**
   Move sheet/fileImporter state off `MobileAppContainer.shared` into a per-scene coordinator, reset the detail `NavigationStack` on sidebar/keyboard destination changes, hoist a single `.fullScreenCover` for Stage Manager resizes, and auto-dismiss the full-screen cover when detaching to a Now Playing window.
3. **Fix hardware keyboard text-editing safety and menu-bar honesty (`IPD-B1`)**
   Guard `Cmd+Left`/`Right`/`Up`/`Down` (and synchronous foreground-key-window `Space`) while editing text in Search, Tag Editor, Album Notes, and Smart Playlist Editor, and make scene-specific callbacks optional so the separate Now Playing window never advertises dead shortcuts.
4. **Fix dark-mode button contrast (`accentButtonFill`) and Light Mode card elevation (`IPD-M4`, `IPD-M5`)**
   Wire the already-engineered `palette.accentButtonFill` onto `.borderedProminent` CTAs, replace hardcoded `Color.accentColor` with `palette.accentColor`, fix `surfaceBackground` to `.secondarySystemBackground` so Light Mode cards stop disappearing white-on-white, and honor custom theme backgrounds on `List`/`Form` surfaces.
5. **Complete Drag & Drop from every track surface to sidebar and Playlists (`IPD-M2`)**
   Export `audio.sonokeep.draggable-track` in `Info.plist`/`project.yml` and attach `.mobileDraggableTrack(track)` across Songs, Album Detail, Artist Detail, Search, Home, Genres/Composers, and Folders so the sidebar drop target promise actually works everywhere, including across two windows.
6. **Complete `.iPadNowPlayingToolbarItem()` coverage and clean pushed sync scope navigation (`IPD-M1`, `IPD-p3`)**
   Add the persistent Now Playing waveform button to `ManualPlaylistDetailView`, `SmartPlaylistDetailView`, `MobileCategoryDetailView`, `FolderNodeDetailView`, and `MobileSyncScopeEditorView`, suppress `Cancel` when `MobileSyncScopeEditorView` is pushed, and have Home `"See All"` switch the iPad sidebar selection directly.
7. **Give iPad Now Playing crisp active-state utility pills, clean styles, and full Up Next parity (`IPD-M6`, `IPD-M7`, `IPD-M9`, `IPD-p1`)**
   Differentiate active vs inactive `EQ`/`Sleep` capsule fills, expand `AVRoutePickerView`'s internal button to fill the full capsule width, remove duplicate telemetry in `.technicalConsole`, fix `.fullBleedArtwork` height/resolution and `.vinylDisc` border clipping, add `Clear Queue` + sectioned headers to Up Next, and make Love toggle optimistically.
8. **Bring readable column widths and 2-column Home grids to 11-inch and 13-inch iPads (`IPD-M8`, `IPD-m9`)**
   Pass detail-column-scoped `MobileLayoutMetrics` into the detail pane, constrain wide grouped Settings/Import/Sync forms to ~720 pt readable measure, cap `AlbumDetailView` Play/Shuffle buttons at 380 pt, and lay out Home's track and queue sections in 2-column grids on regular width.
9. **Roll out consistent iPadOS pointer hover and HIG sheet sizing everywhere (`IPD-m2`, `IPD-m8`)**
   Add `.mobilePointerHover(.lift)` to artwork cards and `.mobilePointerHover(.highlight)` (with `Capsule` hover shape on pills) across Library, Home, Search, Playback, Import, and Sync, and apply `.mobilePresentationSizingForm()`/`.mobilePresentationSizingPage()` plus `.mobileTheme` consistently to all modal sheets.
10. **Unify secondary library detail screens (`Genres`, `Composers`, `Folders`, `Playlists`) with `AlbumDetailView` craft (`IPD-m6`, `IPD-m7`, `IPD-p4`)**
    Share one rich `MobileTrackRow` (playing indicator, 44 pt action menu, right-click context menu, drag support), use adaptive album grids in `MobileCategoryDetailView`, surface Smart Playlists in the iPad sidebar, and upgrade the 28 pt `ArtistDetailView` ellipsis and 32 pt `AlbumsGridView` filter pills to 44 pt touch targets.
