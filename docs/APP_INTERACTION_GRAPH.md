# SonoKeep Complete App Architecture & Interaction Graph

This document maps every surface, menu item, button, keyboard shortcut, popover, sheet, state transition, policy gate, and failure path in SonoKeep. Every entry is tied directly to its owning code path so there are no hidden behaviors, dead buttons, or unmapped side effects.

## 1. System Architecture Graph

```mermaid
flowchart TD
    subgraph UI["SonoKeepUI + SonoKeepApp (MainActor)"]
        Menus["Menu Bar (SonoKeep, File, Edit, View, Playback, Workbench, Window, Help)"]
        Chrome["MainWindowView (Sidebar, Toolbar, Tabs, FilterBar, CommandPalette, Toasts)"]
        Views["Browsers (ColumnBrowser, TrackTable, AlbumGrid, Artists, Genres, Classical, Folders, Years, Formats, Inbox)"]
        Inspector["Inspector (Tags, Artwork, Lyrics, Details)"]
        PlayerUI["TransportBar, EQ/DSP, Output Picker, Signal Path, Up Next, Mini Player, Menu Bar Item"]
        Tools["Workbench (Tag Workbench, Auto-Tag, Library Health, Duplicates, Genre Cleanup, Virtual Tags, CUE & Convert, Import/Export)"]
        Settings["Preferences (General, Sources, Audio, Integrations, Library & Backups) + Help Window + Sheets"]
    end

    subgraph State["Application State & Services"]
        AppState["AppState (Library, Selection, Navigation, Policy, UndoManager)"]
        Progress["PlaybackProgressState (Isolated High-Frequency Playhead)"]
        Queue["PlayQueueManager + AutoDJEngine"]
    end

    subgraph Core["SonoKeepCore (Actor-Isolated SQLite WAL)"]
        DB["LibraryDatabase (WAL, FTS5, Materialized Stats, Snapshots, Bookmarks)"]
        Search["SearchQueryParser + SmartPlaylistEvaluator + VirtualTagEngine"]
    end

    subgraph Audio["SonoKeepAudio (Real-Time Lock-Free DSP + CoreAudio HAL)"]
        Engine["AudioPlaybackEngine + GaplessStreamFeeder"]
        HAL["CoreAudioDeviceManager + AudioHALOutputStream (Hog Mode, Rate Switch, DoP v1.1)"]
        DSP["EqualizerDSP + CrossfeedDSP + ReplayGainProcessor"]
    end

    subgraph Meta["SonoKeepMetadata"]
        Writer["SafeTagWriter (Policy-Gated Atomic Writes + .sktagbak Rollback)"]
        Codecs["Native Codecs (FLAC, MP3/ID3v2, MP4, Ogg/Opus, APEv2, WAV/AIFF, DSF/DFF)"]
        Watcher["FolderWatcher (FSEvents + Inode Rename Pairing + Network Diff)"]
        CueConv["CueSheetEngine + FormatConverter + Importers (iTunes, Swinsian 3, M3U8)"]
    end

    subgraph Integ["SonoKeepIntegrations"]
        MacOS["NowPlaying, Spotlight, GlobalHotkeys, ShortcutsIntents, AppleScript, URLSchemeRouter"]
        Net["MusicBrainz, Discogs, AcoustID, CoverArtArchive, LRCLIB, Last.fm, ListenBrainz, Discord RPC"]
        Sec["KeychainCredentialStore"]
    end

    Menus --> AppState
    Chrome --> AppState
    Views --> AppState
    Inspector --> AppState
    PlayerUI --> AppState
    PlayerUI --> Progress
    Tools --> AppState
    Settings --> AppState

    AppState --> Queue
    AppState --> DB
    AppState --> Search
    AppState --> Engine
    AppState --> Writer
    AppState --> Watcher
    AppState --> CueConv
    AppState --> MacOS
    AppState --> Net
    AppState --> Sec

    Engine --> Progress
    Engine --> HAL
    Engine --> DSP
    Writer --> Codecs
    Watcher --> AppState
    MacOS --> AppState
```

## 2. Core Shared Execution Pipelines

| Pipeline | Entry Points | Policy / Precondition Gate | State & Backend Mutation | Visible UI Output & Error Path |
|---|---|---|---|---|
| **Bootstrap & Recovery** | `AppState.init` -> `performBootstrap` | Checks DB openability; checks `onboardingCompleted` + empty library + no suppression flag | Opens SQLite WAL (or falls back to in-memory DB); loads preferences, layouts, sources, playlists, virtual tags, action groups, tracks, snapshots; resolves security-scoped bookmarks; starts eligible folder watchers, device monitor, Now Playing, backup timer | Populates main browser; shows persistent degraded-DB banner + toast on SQLite fallback; opens Onboarding sheet on clean first launch |
| **Browse, Filter, Search, Sort** | Sidebar selection, Search field, Filter bar, Column Browser, Table header sort | None (always available) | Debounced `scheduleSearchRefresh` -> `recomputeDisplayedTracks` (destination base -> FTS5/SQL search -> Focus filter -> Column filter -> Smart rules -> sort -> `displayedTracksRevision++`) | Updates AppKit `NSTableView` via revision check; prunes hidden selection; shows destination-specific empty state if 0 rows match |
| **Playback Lifecycle** | Double-click row, Return, Transport Play/Pause, Next/Prev, Space, Media keys, Spotlight, URL scheme, AppleScript, Shortcuts | Requires online/readable file; CUE sub-tracks bound to `cueStartSeconds..cueEndSeconds`; offline tracks blocked with error | `PlayQueueManager` updates cursor -> `AudioPlaybackEngine` decodes via CoreAudio/DSD/FFmpeg -> `AudioHALOutputStream` (Hog Mode / rate switch / DoP) -> `PlaybackProgressState` streams playhead | Updates TransportBar, Mini Player, Menu Bar icon, Signal Path badge, Now Playing, Discord RPC, Scrobble queue; playback open errors trigger toast and clear playing state |
| **Rating & Love** | Table inline stars, Context menu stars, Transport stars/heart, Menu `Cmd+0..5` / `Shift+Cmd+L`, AppleScript, Now Playing | Requires selection or `currentTrack`; disk tag write runs only when `canWriteTags` AND `writePlayStatsToFileTags` are both enabled (blocked for CUE sub-tracks) | Persists to SQLite first, registers `UndoManager` action, updates in-memory tracks; optional async tag write | Updates stars/hearts across table, inspector, transport, and mini player; DB error surfaces toast without corrupting UI state |
| **Tag Edits & Rollback** | Table inline edit (`Opt+Return`), Inspector Tags/Artwork/Lyrics, Tag Workbench, Auto-Tag, Genre Cleanup | `neverModifyFiles`: SQLite only, files untouched. `canWriteTags`: atomic `SafeTagWriter` + `.sktagbak` snapshot + watcher suppression. **CUE sub-tracks (`cueSheetPath != nil`) always stay library-only so shared audio files are never corrupted.** | Captures prior track state -> optional disk write -> SQLite upsert + `TagEditTransaction` persistence -> `UndoManager` registration -> incremental row patch | Refreshes affected rows; scoped toast on initiating window; disk/DB failures surface error banner/toast |
| **Source Scan & Folder Watch** | Onboarding, Add Source, Rescan, FSEvents local watcher, Network poll | Resolves security-scoped bookmark; offline source skips scan and shows Reconnect action | `fetchScanManifest` skips unchanged files; parses modified/new files in 500-track chunks; expands single/multi-file CUE sheets; pairs inode renames; marks missing files offline | Toolbar progress indicator during scan; toast with added/updated/offline summary; Reconnect prompt on stale/revoked bookmark |

## 3. Complete Menu Bar & Keyboard Control Matrix

### Menu Bar

| Menu | Item | Shortcut | Enabled When | Target & Side Effect | Visible Output |
|---|---|---|---|---|---|
| **SonoKeep** | About SonoKeep, Settings..., Hide, Quit | `Cmd+,`, `Cmd+H`, `Cmd+Q` | Always | Opens Settings scene (`⌘,`); `applicationWillTerminate` calls `db.closeSynchronously()` and `discordPresence.disconnect()` | Native Settings window / clean WAL checkpoint on quit |
| **File** | New Playlist | `Cmd+N` | Always | Opens New Playlist sheet (empty by default, optional toggle to include selection) | Creates manual playlist and selects or lists it in sidebar |
| **File** | New Smart Playlist... | `Opt+Cmd+N` | Always | Opens Smart Playlist Editor sheet | Creates live rule-based playlist |
| **File** | New Browser Window | `Shift+Cmd+N` | Always | Opens `secondary-browser` window scene | New independent browser window |
| **File** | New Tab | `Cmd+T` | Key window is a browser window | Adds workspace tab in focused browser window | Tab strip appears and switches to new tab |
| **File** | Close Tab / Close Window | `Cmd+W` | Always | If key window is a tracked browser window with >1 tab: closes active tab. Otherwise (`Settings`, `Help`, `Mini Player`, single-tab browser): `NSApp.keyWindow?.performClose(nil)` | Closes exact active tab or active non-browser window |
| **File** | Add Music Folder... | `Shift+Cmd+O` | Always | Opens Add Source sheet on focused browser window | Adds security-scoped source and starts scan |
| **File** | Load Sample Library | None | Library empty (or with confirmation if non-empty) | Generates bundled lossless demo library + CUE album | Populates tracks and shows confirmation toast |
| **File** | Create Database Backup Now | None | Disk-backed SQLite active | Runs atomic SQLite backup into `Backups/` | Toast with backup path (or inline notice in Settings) |
| **Edit** | Undo / Redo | `Cmd+Z` / `Shift+Cmd+Z` | Text field undo OR domain `UndoManager` stack non-empty | Reverses/reapplies tag edits, ratings, love, playlist add/remove/reorder, inbox promote (respecting tag write policy) | Restores state and updates UI + toast |
| **Edit** | Cut | `Cmd+X` | Text field OR focused manual playlist table with selection | Copies track payload and removes selected rows from manual playlist | Removes rows from playlist; undoable |
| **Edit** | Copy | `Cmd+C` | Text field OR focused table/list with selection | Writes online file URLs, `audio.sonokeep.track-id` UUIDs, and TSV metadata (`Title\tArtist\tAlbum`) to pasteboard | Copies tracks for Finder, DAWs, or internal paste |
| **Edit** | Paste | `Cmd+V` | Text field OR manual playlist focused with track IDs/file URLs on pasteboard | Appends matching tracks to playlist and imports unknown audio files | Adds tracks to playlist; undoable |
| **Edit** | Delete | `Delete` / `Cmd+Delete` | Text field OR table/sidebar selection | Manual playlist: removes from playlist. Library view: opens Remove from Library confirmation. Sidebar playlist/smart playlist/folder: opens delete confirmation | Removes or confirms deletion |
| **Edit** | Select All | `Cmd+A` | Text field, Track Table, or SwiftUI browser grid | Selects all visible tracks/items (excluding group headers) | Highlights all rows/items |
| **Edit** | Find -> Find... / Search Syntax | `Cmd+F` | Always | Fronts/opens browser window and focuses search field; or opens Help -> Search Syntax | Search field focused / Search Syntax shown |
| **Edit** | *(System Clutter Removed)* | None | Suppressed | macOS 15 auto-injected `Writing Tools` and `AutoFill` are disabled and pruned via `.writingToolsBehavior(.disabled)` + menu delegate | Clean, intentional Edit menu |
| **View** | Command Palette | `Cmd+K` | Always | Toggles modal Command Palette overlay in focused browser | Fuzzy search across commands, playlists, layouts, tracks |
| **View** | Show/Hide Filter Bar | `Shift+Cmd+F` | Always | Toggles `showFocusBar` (clears active focus/column filters if hiding while active or reflects true visibility) | Shows/hides Focus Filter Bar |
| **View** | Go to Current Track | `Cmd+L` | `currentTrack != nil` | Navigates to track and scrolls/selects it in table | Highlights playing row |
| **View** | Show/Hide Column Browser | `Shift+Cmd+B` | Always | Toggles Column Browser pane visibility and persists layout | Collapses/expands multi-pane column browser |
| **View** | Column Browser (Add Pane / Remove Pane / Clear Filters) | None | Add (<4 panes), Remove (>2 panes), Clear (filters active) | Adds non-duplicate pane field, removes last pane, or clears active column selections | Updates browser panes and track filter |
| **View** | Get Info / Show/Hide Inspector | `Cmd+I` / `Opt+Cmd+I` | Get Info: selection or `currentTrack != nil`; Inspector: always | Opens Inspector on Tags tab / toggles Inspector visibility | Shows/hides Inspector drawer |
| **View** | Go To (All Tracks, Recently Added, Albums, Artists, Genres, Classical, Folders, Years & Decades, Formats & Hi-Res, Inbox, Queue & History, EQ & DSP) | `Opt+Cmd+1..6`, `Opt+Cmd+U`, `Shift+Cmd+E` | Always (Inbox when present) | Switches focused browser destination | Navigates immediately |
| **View** | Saved Layouts (Apply / Save Current Layout... / Delete) | None | Always | Applies saved layout or opens Save Current Layout sheet | Restores columns, panes, grouping, inspector state |
| **Playback** | Play / Pause | `Opt+Cmd+P` (and `Space` when table/browser focused) | Library non-empty or track loaded | Toggles playback on focused/primary state | Starts/pauses audio and updates transport |
| **Playback** | Next Track / Previous Track | `Cmd+Right` / `Cmd+Left` | `currentTrack != nil` | Advances queue or restarts (>3s) / goes to previous | Plays target track |
| **Playback** | Stop After Current | None | `currentTrack != nil` | Toggles stop-after-current flag | Shows/clears Stop After chip in transport |
| **Playback** | Sleep Timer (15/30/45/60m, End of Track/Album, Cancel) | None | `currentTrack != nil` (Cancel when active) | Schedules sleep timer using shared stored fade duration | Shows countdown chip in transport |
| **Playback** | Rate (`0..5` Stars) / Love Track | `Cmd+0..5` / `Shift+Cmd+L` | Selection non-empty or `currentTrack != nil` | Applies rating / toggles loved state | Updates table, inspector, transport |
| **Playback** | A-B Loop (Set A, Set B, Clear) | `[`, `]`, `\` | `currentTrack != nil` (Clear when A or B set) | Sets sample-accurate loop bounds in `GaplessStreamFeeder` | Draws A-B range on waveform + chip |
| **Playback** | Equalizer & Effects / Auto-DJ & Mixes | `Shift+Cmd+E` | Always | Navigates focused browser to EQ/DSP or Auto-DJ | Opens console |
| **Workbench** | Tag Workbench, Library Health, Duplicates, Genre Cleanup, Virtual Tags, CUE & Convert, Import & Export | `Shift+Cmd+T`, `Shift+Cmd+H` | Always | Navigates focused browser to tool destination | Opens tool workspace |
| **Window** | Mini Player | `Opt+Cmd+M` | Always | Toggles floating `NSPanel` Mini Player | Opens/closes always-on-top mini player |
| **Help** | SonoKeep Help | `Cmd+?` | Always | Opens searchable `SonoKeep Help` window (`Getting Started` topic) | Native Help SplitView window |
| **Help** | Keyboard Shortcuts | `Cmd+/` | Always | Opens `SonoKeep Help` window on `Keyboard Shortcuts` (generated from `ShortcutCatalog`) | Complete shortcut reference |
| **Help** | Search Syntax | None | Always | Opens `SonoKeep Help` window on `Search Syntax` | Live operator & example reference |
| **Help** | SonoKeep FAQ / Contact Support... / Privacy Policy | None | Always | Opens `https://sonokeep.com/faq`, `/support`, `/privacy` in default browser | Opens verified site pages |
| **Help** | Rate SonoKeep... | None | Shown only when `reviewPromptManager.isAvailableInCurrentBuild` | Opens App Store review flow | App Store rating prompt |

## 4. Chrome, Browsers, Inspector, Popovers, Tools & Sheets Matrix

| Surface | Controls & Interactions | Edge Cases & Policy Rules |
|---|---|---|
| **Sidebar (`SidebarView`)** | Library rows, Playlists (folders + manual playlists), Smart Playlists, Browse (collapsible), Tools (expanded by default), Sources (online dot, Inbox/Offline badges). **Dedicated bottom bar `+` menu outside `NSOutlineView`** (New Playlist, New Smart Playlist, New Playlist Folder, Add Music Folder) + header `.contextMenu` so zero hover shift is possible. Keyboard: `Delete` confirms delete of selected playlist/smart playlist/folder; `Return` opens rename sheet. | Drag-drop Finder audio files onto any manual playlist imports unmatched files and adds them to that playlist. Offline sources disable Rescan and Reveal in Finder and offer Reconnect Folder. New Playlist in Folder opens rename sheet immediately. Smart playlists offer Rename and Export M3U8. |
| **Toolbar (`MainToolbar`)** | View mode switcher (Table / Albums), Group By, Layouts menu (`Save Current Layout...` opens sheet), Column Browser toggle, Filter Bar toggle, Inspector toggle, Search field with operator suggestions, persistent-identity Scan Progress indicator. | Customizable toolbar items never conditionally vanish; Search Syntax Done uses `.defaultAction`. |
| **Track Table (`SonoKeepNSTableView`)** | Multi-select, header sort, column drag/resize/toggle, group rows (unselectable, double-click plays group), inline 5-star rating with hover preview, love heart, inline edit (`Opt+Return`), Quick Look (`Cmd+Y`), Copy/Cut/Paste/Delete/Select All, right-click context menu (Play, Queue, Auto-DJ Radio, Go To, Filter By, Open in New Tab, inline 5-star rating, Love, Add to Playlist, Remove, Get Info, Inline Edit, Tag Workbench, Auto-Tag, Reveal, Quick Look, Copy File Path + Opt Copy File Paths, Remove from Library). | Non-numeric inline Year edit rejects input with beep and restores previous value. Inline edit blocked for CUE sub-tracks (`cueSheetPath != nil`). Reveal & Quick Look disabled when all selected tracks are offline. Cell tooltips reset cleanly on every reuse branch. |
| **Album Grid, Artists, Genres, Classical, Folders, Years, Formats, Inbox** | Keyboard navigation (`Arrow`, `Return`, `Escape`, `Cmd+A`), drag-to-playlist, inline detail panels, quality/format/year/folder filters, Inbox Promote Selected / Promote All. | Inbox Promote gated by `canWriteTags` + online target source; records rollback transaction. |
| **Transport Bar, Mini Player, Menu Bar Popover** | Artwork button (disabled when `currentTrack == nil`), Track title (reveals current track), Heart/Stars, Shuffle, Prev/Play-Pause/Next (hover/press states, Prev/Next disabled when idle), Repeat, Stop-After / Sleep / A-B chips (non-overlapping layout), Waveform seekbar, Elapsed/Remaining toggle, Output Device & Signal Path popover, EQ/DSP popover, Up Next popover, Volume mute/slider. | Menu Bar status item supports left-click popover AND right-click menu (Play/Pause, Next, Open SonoKeep, Quit). Mini Player `Open Window` re-opens primary browser scene if all browser windows were closed. Sleep timer shares one persisted fade duration between menu bar and transport. |
| **Inspector (`Tags`, `Artwork`, `Lyrics`, `Details`)** | Tags: multi-track mixed fields, held-edit header, unsaved-edits confirmation on close/tab switch, CUE read-only notice, Apply/Discard. Artwork: focusable paste target, Library-Only gating on Embed/Replace/Paste/Resize/Remove, Remove confirmation. Lyrics: Playing track default with `Follow Selection` toggle, LRCLIB lookup, sync shift, sidecar/embed policy gating. Details: technical metadata, raw tag frames, SHA-256 compute, Reveal in Finder. | CUE sub-tracks show explicit notice: edits save to library only. Unsaved tag edits prompt before discarding. |
| **Workbench Tools (7 Tools)** | Tag Workbench (Action Groups, Find & Replace, Case/Trim, Split/Number, Copy/Sort, Filename/Move, ReplayGain/DR, Snapshots), Auto-Tag Wizard (single header/Done), Library Health (policy-gated artwork actions + Relinker), Duplicates (audition + Trash with confirmation), Genre Cleanup (policy-aware), Virtual Tags, CUE & Convert (policy-gated CUE Save + source-matching import), Import & Export (iTunes XML, Swinsian 3, Last.fm, Playlists, CSV/JSON/Backups). | Every disk-mutating tool respects `tagWritePolicy` before launching pickers or claiming disk updates. |
| **Preferences & Sheets** | General (policy, ID3 version, menu bar, Spotlight, Setup Assistant, build-gated Review), Sources (per-source draft commit on switch, Reconnect, Remove), Audio (buffer/crossfade/ReplayGain/EQ console fronts browser), Integrations (Last.fm save-on-commit, ListenBrainz, Discord, Hotkeys disabled when toggle off, CD ripper, external URL gate), Library & Backups (inline status feedback inside Settings). Onboarding: `Esc` dismisses as "Not Now" without permanently hiding assistant. | Settings surfaces feedback inline instead of sending invisible toasts to a background browser window. |

## 5. Key Audit Findings Addressed in This Release

1. **P0 CUE Sub-Track Corruption Guard:** Blocked `SafeTagWriter` from modifying shared backing audio files when `track.cueSheetPath != nil`, keeping CUE track edits safely in the library catalog with clear UI notice.
2. **P0 `Cmd+W` / `Cmd+T` Window Routing:** Guarded tab operations so `Cmd+W` in Settings, Help, or Mini Player closes that window instead of a background browser tab; removed duplicate system Close item and disabled `NSWindow.allowsAutomaticWindowTabbing`.
3. **P0 Sidebar `+` Hover Shift Elimination:** Removed trailing `+` buttons from macOS 15 `NSOutlineView` group-row headers and moved creation controls into a dedicated sidebar bottom bar (`.safeAreaInset(edge: .bottom)`) plus section header context menus, guaranteeing 0.0 px hover movement.
4. **P0 Help Menu & Searchable Help Book:** Replaced dead system `SonoKeep Help` with `CommandGroup(replacing: .help)`, a native searchable `SonoKeep Help` window, single-source `ShortcutCatalog`, Search Syntax, FAQ, Support (`/support`), Privacy Policy, and build-gated Rate SonoKeep.
5. **P0 Edit Menu Responder Chain & Clutter Removal:** Stripped macOS 15 `Writing Tools` and `AutoFill`, wired `UndoManager` to `AppState` domain mutations, implemented `copy:`, `cut:`, `paste:`, `delete:`, and `validateUserInterfaceItem:` on `SonoKeepNSTableView`, and ensured proper initial table focus.
6. **Full `MusicBee*` -> `SonoKeep*` Rename:** Unified SwiftPM package, all 6 app/library targets, all 5 test targets, public types, notifications, and build scripts under `SonoKeep*` while preserving safe compatibility fallbacks for legacy defaults/Spotlight/environment keys.
