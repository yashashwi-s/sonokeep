# SonoKeep iPhone UI/UX, Interaction, Data-Safety, and Craft Audit

- **Scope**: Complete read-only code and design audit of the iPhone experience (`horizontalSizeClass == .compact`) across iOS 17, iOS 18, and iOS 26 progressive tiers in the current working tree (including all uncommitted edits).
- **Audited areas**:
  1. Shell, Navigation, and iOS 17 / 18 / 26 Fallbacks (`MobileAdaptiveShellView.swift`, `SonoKeepMobileApp.swift`, `MiniPlayerBar.swift`, `MobileArtworkImage.swift`, `MobileIntentRouter.swift`)
  2. Playback, Queue, Lyrics, Per-Route EQ, and Sleep Timer (`NowPlayingView.swift`, `NowPlayingSongMenu.swift`, `MobilePlaybackController.swift`, `QueueAndSavedQueuesSheet.swift`, `LyricsView.swift`, `PerRouteEQSheet.swift`, `SleepTimerSheet.swift`, `AirPlayRoutePickerRepresentable.swift`, `MobileHaptics.swift`)
  3. Home, Library, Search, Playlists, Smart Playlists, and Album Notes (`MobileHomeView.swift`, `HomeSectionEditorSheet.swift`, `MobileLibraryView.swift`, `AlbumsGridView.swift`, `AlbumDetailView.swift`, `ArtistsListView.swift`, `SongsListView.swift`, `PlaylistsView.swift`, `SmartPlaylistEditorView.swift`, `GenresAndComposersView.swift`, `FoldersBrowserView.swift`, `MobileSearchView.swift`, `LibraryChange.swift`, `FuzzyLibrarySearch.swift`, `LocalAlbumNotesStore.swift`)
  4. Tag Editor, Import, Mac Sync, Settings, Supporter, Widgets, CarPlay, and Design Tokens (`MobileTagEditorSheet.swift`, `MobileLibraryStore.swift`, `MobileSettingsView.swift`, `MobileAppearanceSettingsView.swift`, `MobilePlaybackSettingsView.swift`, `MobileStorageAndPrivacyView.swift`, `SupporterView.swift`, `SupporterStoreManager.swift`, `MacSyncDetailView.swift`, `MacSyncPairingSheet.swift`, `MobileSyncScopeEditorView.swift`, `ImportHubView.swift`, `WiFiBrowserTransferView.swift`, `EmptyLibraryView.swift`, `CarPlayTemplateBuilder.swift`, `iOS/Widgets/**`, `MobileDesignTokens.swift`, `iOS/project.yml`)
- **Method**: Direct source audit verified against `SonoKeepCore`, `SonoKeepAudio`, `SonoKeepMetadata`, and prior live simulator notes (`docs/ui-review/iphone-round-1.md` through `iphone-round-3.md`). No builds, tests, or simulators were run; no source files were modified.

---

## Executive Summary

SonoKeep's iPhone architecture has strong fundamentals: a clean 3-tab compact shell with progressive iOS 17, 18, and 26 fallbacks, an isolated 10 Hz `MobilePlaybackClock`, zero-network local lyrics and loudness processing, obedient repeated-song queue tracking, and genuine native Apple controls without fake glass, emoji, or marketing clutter. Several Round 3 issues are already fixed in the current working tree (the `"Up Next"` section header now separates the current song from upcoming tracks, `FuzzyLibrarySearch` dropped album names from song-only search matching, `MacSyncPairingSheet` moved troubleshooting above `"How Pairing Works"`, `NowPlayingSongMenu` adds `Go to Album`, `Go to Artist`, and `Add to Playlist`, and `AppearanceCopy` unifies two footer strings).

However, four release-blocking issues and 27 major interaction, data-safety, and accessibility gaps remain before an Apple-HIG-grade App Store release:

1. **Dark-mode primary button contrast (`IPH-B1`)**: Every `.borderedProminent` CTA across 19 iPhone call sites renders white text over pastel dark-mode accent tints (`1.88:1` to `2.71:1`), failing WCAG AA across all 10 non-system accents even though `MobileDesignTokens.accentButtonFill` (`>= 5.12:1`) already exists.
2. **Tag Editor lyrics corruption (`IPH-B2`)**: Editing or clearing lyrics on a song with synced `.lrc` lyrics writes raw `[mm:ss.xx]` timestamps into `lyricsPlain`, leaves `lyricsSyncedLRC` untouched so Now Playing ignores edits, and resurrects deleted lyrics on reopen.
3. **Broken Privacy Policy URL (`IPH-B3`)**: Settings links to `https://sonokeep.audio/privacy` instead of the canonical `https://sonokeep.com/privacy`.
4. **Widgets, Control Center, and `sonokeep://` deep links fail silently (`IPH-B4`)**: Widget `AudioPlaybackIntent`s are only compiled into the widget extension and cannot wake a suspended app via Darwin notifications; when the app returns to foreground, `MobilePlaybackController` deletes `widget-command.json` using the wrong JSON key before `MobileIntentRouter` can read it; and `MobileIntentRouter.onOpenDestination` has zero subscribers, so tapping any widget never navigates.

### Severity Counts

| Severity | Count | IDs |
|---|---:|---|
| Blocker | 4 | `IPH-B1` to `IPH-B4` |
| Major | 27 | `IPH-M1` to `IPH-M27` |
| Minor | 30 | `IPH-m1` to `IPH-m30` |
| Polish | 10 | `IPH-p1` to `IPH-p10` |
| **Total** | **71** | |

---

## Focused Verification Matrices

### iOS 17 / 18 / 26 Progressive Availability Check

- **Compact Shell (`iOS/Sources/iPad/MobileAdaptiveShellView.swift:225-301`)**:
  - iOS 26.1+: `Tab(...)` + `.tabBarMinimizeBehavior(.onScrollDown)` + `.tabViewBottomAccessory(isEnabled: nowPlayingState.currentTrack != nil)`.
  - iOS 26.0: `Tab(...)` + `.tabBarMinimizeBehavior(.onScrollDown)` + unconditional `.tabViewBottomAccessory { if currentTrack != nil { ... } }` (risks empty accessory chrome when idle; see `IPH-M3`).
  - iOS 18.0 to 25.x: `Tab(..., role: .search)` + `.safeAreaInset(edge: .bottom)` `CompactLegacyMiniPlayerBar`.
  - iOS 17.x: `TabView` with `.tabItem` + `.safeAreaInset(edge: .bottom)` `CompactLegacyMiniPlayerBar`.
- **Widgets & Control Center (`IPHONEOS_DEPLOYMENT_TARGET = 17.0` in `iOS/project.yml`)**:
  - `iOS/Widgets/SonoKeepWidgetsBundle.swift:8-11`: `if #available(iOS 18.0, *)` correctly guards both `ControlWidget`s.
  - `iOS/Widgets/SonoKeepControlWidget.swift:7, 14, 36, 65, 82, 107`: All Control Center types and intents are guarded with `@available(iOS 18.0, *)`; `supportedModes` is guarded with `@available(iOS 26.0, *)` (`:42-43`).
  - `iOS/Widgets/NowPlayingWidgets.swift:148, 182, 201, 216, 305`: `ControlCenter.shared.reloadAllControls()`, `widgetAccentedRenderingMode(.fullColor)`, and `supportedModes` are properly guarded. Only `OpenSonoKeepControlIntent` lacks an iOS 26 `supportedModes` companion (`IPH-p9`).

### WCAG 2.1 Contrast Matrix (8 Themes x 11 Accents + Widgets)

Computed directly from exact sRGB token values in `iOS/Sources/Design/MobileDesignTokens.swift:221-609` and `iOS/Sources/Store/SupporterStoreManager.swift:11-54` against each theme's `canvasBackground` and `surfaceBackground` (minimum of the two ratios shown; AA normal text = `4.50:1`, AA UI/large = `3.00:1`).

| Theme (Scheme) | Vermilion | Slate Blue | Forest | Graphite | Amber | Cobalt | Rosewood | Sage | Copper | Plum | `secondaryInk` | `tertiaryInk` | `critical` | `caution` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Studio (Light) | 4.59 | 6.15 | 6.51 | 7.84 | 4.86 | 6.96 | 7.18 | 5.87 | 5.65 | 7.84 | ~3.44* | **1.73*** | 5.80 | 5.31 |
| Studio (Dark) | 6.28 | 6.84 | 7.22 | 8.39 | 9.05 | 6.89 | 6.37 | 7.75 | 6.92 | 6.59 | ~5.80* | **2.48*** | 6.41 | 8.45 |
| Studio Mono (Light) | 4.59 | 6.15 | 6.51 | 7.84 | 4.86 | 6.96 | 7.18 | 5.87 | 5.65 | 7.84 | 9.44 | 5.98 | 5.80 | 5.31 |
| Studio Mono (Dark) | 6.28 | 6.84 | 7.22 | 8.39 | 9.05 | 6.89 | 6.37 | 7.75 | 6.92 | 6.59 | 9.76 | 7.22 | 6.41 | 8.45 |
| Braun Paper (Light) | 4.53 | 6.08 | 6.44 | 7.75 | 4.81 | 6.88 | 7.10 | 5.80 | 5.59 | 7.75 | 6.35 | **4.31** | 5.73 | 5.25 |
| Braun Graphite (Dark) | 5.74 | 6.26 | 6.60 | 7.67 | 8.27 | 6.30 | 5.82 | 7.09 | 6.32 | 6.02 | 7.44 | 5.62 | 5.86 | 7.72 |
| Midnight OLED (Dark) | 6.90 | 7.53 | 7.94 | 9.23 | 9.95 | 7.58 | 7.00 | 8.53 | 7.61 | 7.24 | 9.11 | 6.26 | 7.05 | 9.29 |
| Warm Vinyl (Dark) | 5.63 | 6.14 | 6.47 | 7.53 | 8.12 | 6.18 | 5.71 | 6.96 | 6.21 | 5.91 | 7.23 | 5.22 | 5.75 | 7.58 |
| Nordic Frost (Light) | 4.58 | 6.14 | 6.51 | 7.83 | 4.86 | 6.95 | 7.18 | 5.86 | 5.65 | 7.84 | 6.15 | **4.21** | 5.80 | 5.31 |
| Sepia Tape (Light) | **4.28** | 5.74 | 6.08 | 7.31 | 4.54 | 6.49 | 6.70 | 5.47 | 5.27 | 7.32 | 5.66 | **3.96** | 5.41 | 4.96 |

\* Studio uses `UIColor.secondaryLabel` / `UIColor.tertiaryLabel` (approximated at iOS standard `(60,60,67)` 60%/30% light and `(235,235,245)` 60%/30% dark).

- **Dark-mode `.borderedProminent` buttons (white text on `accentTint`)**: ALL 10 non-system accents fail WCAG AA (`1.88:1` Amber, `1.98:1` Graphite, `2.18:1` Sage, `2.24:1` Copper, `2.51:1` Plum, `2.62:1` Vermilion, `2.71:1` Cobalt/Rosewood; see `IPH-B1`).
- **`accentButtonFill` vs white**: All 10 pass (`5.12:1` to `8.75:1`), though `graphite` fill `(75,75,73)` on `braunGraphite` dark canvas `(27,27,26)` has only `1.97:1` button-edge contrast.
- **Widgets (`NowPlayingWidgets.swift:72-85`)**: Static `vermilion` fails on both Light (`3.54:1` to `3.95:1`) and Dark (`3.53:1` to `4.31:1`); `slateBlue` (`2.73:1`), `forest` (`2.71:1`), and `graphite` (`2.61:1`) fail on Dark (`IPH-m28`).
- **Hardcoded status colors**: `.green` (`2.22:1` light), `.orange` (`2.20:1` light), and `.red` (`3.55:1` light) fail AA (`IPH-m19`).

### Copy Hygiene Check

- **Emoji in UI chrome**: Pass (0 matches across all audited iPhone files).
- **Em dashes / en dashes in UI copy**: Pass (0 matches in user-facing strings).
- **Banned marketing words (`seamless`, `powerful`, `elevate`, `reimagined`, `effortless`, `unleash`, `magic`, `blazing`)**: Pass (0 matches).
- **Exclamation marks in UI chrome**: Pass (0 matches).
- **Remaining copy/grammar defects**: Singular/plural bugs (`"1 plays"`, `"1 songs"`, `"1 minutes 1 seconds"`), mixed casing, straight vs curly quotes, and terminology drift (`"Love Song"` vs `"Love"`, `"Multiple values"` vs `"Mixed"`, `"ReplayGain"` vs `"Loudness"`, `"song"` vs `"track"`) are cataloged in `IPH-m2`, `IPH-m3`, `IPH-m4`, `IPH-m18`, `IPH-m24`, `IPH-m26`, `IPH-m29`, and `IPH-m30`.

---

## Blockers

### `IPH-B1` [blocker] Dark-mode `.borderedProminent` CTAs fail WCAG AA across all 10 non-system accents (`1.88:1` to `2.71:1`)
- **Locations**:
  - `iOS/Sources/Design/MobileDesignTokens.swift:343-360, 757`
  - All 19 iPhone `.borderedProminent` call sites: `MobileHomeView.swift:101, 145`, `MobileLibraryView.swift:64`, `AlbumDetailView.swift:342`, `PlaylistsView.swift:33, 272, 298, 477`, `GenresAndComposersView.swift:128`, `FoldersBrowserView.swift:80`, `ArtistsListView.swift:148, 239`, `SongsListView.swift:146, 294`, `MacSyncPairingSheet.swift:227`, `MacSyncDetailView.swift:149, 201, 241`, `WiFiBrowserTransferView.swift:47, 74`
- **User impact / craft issue**: `MobileThemeModifier` (`MobileDesignTokens.swift:757`) applies `.tint(resolved.accentTint)`, where `accentTint` is the bright pastel dark-mode foreground color (e.g., Amber `(240, 178, 74)` or Graphite `(184, 182, 176)`). SwiftUI `.borderedProminent` buttons draw white text over the environment `.tint`, producing `1.88:1` (Amber) to `2.71:1` (Cobalt) contrast in Dark Mode and in all three dark-forced themes (`Graphite Dark`, `Midnight OLED`, `Warm Vinyl`). Primary CTAs (`Play`, `Play All`, `Sync Now`, `Pair`, `Start`) become washed out and illegible. `MobileDesignTokens` already computes `accentButtonFill` (`>= 5.12:1` against white), but zero `.borderedProminent` buttons use it.
- **Concrete code-level fix**:
  1. Add a reusable modifier `func mobileProminentButtonTint() -> some View` in `MobileDesignTokens.swift` that reads `@Environment(\.mobileThemePalette) private var palette` and applies `.tint(palette.accentButtonFill)` (plus a subtle hairline border `palette.separator.opacity(0.6)` when `freeAccent == .graphite` in dark themes so the button edge stays >= 3:1 visible).
  2. Apply `.mobileProminentButtonTint()` alongside `.buttonStyle(.borderedProminent)` at all 19 call sites (or define a custom `MobileProminentButtonStyle` wrapping `.borderedProminent` with `palette.accentButtonFill` and white foreground ink).

### `IPH-B2` [blocker] Tag Editor corrupts plain lyrics with raw LRC timestamps, leaves synced LRC stale, and resurrects deleted lyrics
- **Locations**:
  - `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:400-408, 497-500`
  - `iOS/Sources/Library/MobileLibraryStore.swift:889-894, 937-938`
  - `iOS/Sources/Playback/LyricsView.swift:50`
- **User impact / craft issue**:
  1. `hydrateSingleTrackLyricsIfNeeded()` loads `loaded.plain ?? loaded.syncedLRC ?? ""` (`MobileTagEditorSheet.swift:405`). For any song with only synced `.lrc` lyrics, raw `[00:12.40]` timestamps appear in the plain text box; saving writes them into `draft.lyricsPlain` (`:499`), polluting plain lyrics while leaving `lyricsSyncedLRC` untouched.
  2. For tracks with both `lyricsPlain` and `lyricsSyncedLRC` (including every track in the Quiet Harbor sample album), edits only update `lyricsPlain` (`MobileLibraryStore.swift:891`) and re-send the old `lyricsSyncedLRC` in `SyncTrackTagEdit` (`:937-938`). Because `LyricsView.swift:50` always prefers `syncedLines`, the user's lyrics edit never appears in Now Playing.
  3. Clearing the Lyrics editor sets `lyricsPlain = nil` while keeping `lyricsSyncedLRC` non-empty and `hasLyricsFlag = true` (`MobileLibraryStore.swift:892`). Reopening Edit Tags re-hydrates `loaded.syncedLRC`, resurrecting the deleted lyrics with timestamps.
- **Concrete code-level fix**:
  1. Add `public var lyricsSyncedLRC: MobileTagFieldUpdate<String?> = .unchanged` to `MobileTagEditDraft` and persist it in `MobileLibraryStore.applyTagEdits` and `SyncTrackTagEdit`.
  2. In `MobileTagEditorSheet`, hold separate `plainLyricsText` and `syncedLRCText` states loaded from `store.fetchFullLyrics(for:)`, with a segmented `Plain` / `Synced (.lrc)` selector when synced lyrics exist (or when editing plain lyrics, strip timestamps before hydrating and explicitly clear or preserve `lyricsSyncedLRC` with a visible notice when clearing all lyrics).

### `IPH-B3` [blocker] Broken Privacy Policy URL in iPhone Settings (`sonokeep.audio` instead of `sonokeep.com`)
- **Locations**:
  - `iOS/Sources/Settings/MobileSettingsView.swift:516`
  - Canonical domain: `website/src/lib/seo.ts:3` (`https://sonokeep.com`)
- **User impact / craft issue**: Tapping `Privacy Policy` in Settings opens `https://sonokeep.audio/privacy`, which is not SonoKeep's live domain (`https://sonokeep.com/privacy`). This breaks privacy verification for users and risks App Store Review Guideline 5.1.1 rejection.
- **Concrete code-level fix**: Change `MobileSettingsView.swift:516` from `"https://sonokeep.audio/privacy"` to `"https://sonokeep.com/privacy"` (centralized in a shared constant).

### `IPH-B4` [blocker] Widget/Control Center playback controls and `sonokeep://` deep links fail silently across suspension, foreground handoff, and navigation
- **Locations**:
  - `iOS/project.yml:113-137` (intents compiled only into `SonoKeepWidgets`)
  - `iOS/Widgets/NowPlayingWidgets.swift:110-152, 179-226`, `iOS/Widgets/SonoKeepControlWidget.swift:37-63`
  - `iOS/Sources/Playback/MobilePlaybackController.swift:851-887, 1603-1611`
  - `iOS/Sources/Intents/MobileIntentRouter.swift:89-92, 363-425, 428-460, 616-635`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:95-112, 144-148`
- **User impact / craft issue**:
  1. **Cannot wake suspended app**: Widget and Control Center `AudioPlaybackIntent`s are only compiled into the `SonoKeepWidgets` extension target (`project.yml:113-137`). Tapping Play/Pause/Next/Previous while SonoKeep is suspended or terminated writes `widget-command.json` and posts a Darwin notification (which cannot wake a suspended iOS app), while `WidgetCommandDispatcher.send` optimistically flips Play/Pause (`NowPlayingWidgets.swift:129-136`). The widget UI toggles while audio stays silent.
  2. **Foreground consumer race deletes command with wrong JSON key**: `MobilePlaybackController` installs its `willEnterForegroundNotification` observer (`SonoKeepMobileApp.swift:95`, `MobilePlaybackController.swift:1603`) BEFORE `MobileIntentRouter.shared.attach(...)` (`SonoKeepMobileApp.swift:109`). On foreground resume, `MobilePlaybackController.handlePendingWidgetCommandIfNeeded()` (`:861-887`) deletes `widget-command.json` (`:867`) and reads `obj["command"]` / `obj["action"]` (`:870`), whereas `PendingWidgetCommand` encodes `{"id", "kind", "createdAt"}` (`NowPlayingWidgets.swift:110-114`). It silently drops the command before `MobileIntentRouter.consumePendingWidgetCommandIfNeeded()` can decode it.
  3. **Deep links never navigate**: `MobileIntentRouter.openDestination(_:)` sets `pendingDestination` and invokes `onOpenDestination?(destination)` (`MobileIntentRouter.swift:363-366`), but zero files in the app set `onOpenDestination` or read `pendingDestination`. Tapping any widget (`sonokeep://now-playing`, `sonokeep://loved`, `sonokeep://recently-added`, `sonokeep://search`) opens SonoKeep on whatever tab was last open and never opens Now Playing or navigates.
- **Concrete code-level fix**:
  1. Share the `AudioPlaybackIntent` types across both the main app target and `SonoKeepWidgets` in `iOS/project.yml` so iOS executes playback intents in the main app process in the background, waking audio reliably.
  2. Delete the duplicate `handlePendingWidgetCommandIfNeeded()` parser in `MobilePlaybackController.swift:855-887` and make `MobileIntentRouter.shared.consumePendingWidgetCommandIfNeeded()` the sole reader/deleter of `pendingWidgetCommandURL`.
  3. Subscribe to `MobileIntentRouter.shared.onOpenDestination` (and drain `consumePendingDestination()` on appear) in `SonoKeepMainSceneRoot` / `MobileAdaptiveShellView` to switch tabs, push `Loved` / `Recently Added`, or set `isPresentingNowPlaying = true`.

---

## Majors

### Shell, Navigation & iOS 17 / 18 / 26 Fallbacks

#### `IPH-M1` [major] Empty-library cold launch and foreground resume unmount `EmptyLibraryView` and flash `MobileHomeView`; Library and Search empty states lack identity reset and nav titles
- **Locations**:
  - `iOS/Sources/App/SonoKeepMobileApp.swift:136-140, 253-257, 321`
  - `iOS/Sources/Library/MobileLibraryStore.swift:418-421`
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:303-350`
- **User impact / craft issue**: `isLibraryEmpty` is computed as `libraryStore.hasCompletedInitialLoad && libraryStore.isEmpty && !libraryStore.isLoading` (`SonoKeepMobileApp.swift:321`), and `MobileLibraryStore.reload()` unconditionally sets `isLoading = true` (`MobileLibraryStore.swift:421`). Every time an empty library reloads (foreground resume, pull-to-refresh, or tapping `"Try sample music"`), `isLibraryEmpty` flips `true -> false -> true`, hitting `.id(isLibraryEmpty)` on Home (`MobileAdaptiveShellView.swift:313`) to tear down `EmptyLibraryView` (killing its import progress indicator) and flash `MobileHomeView` (`"Home"` + `+` button). Meanwhile, Library (`:323-338`) and Search (`:340-350`) omit `.id(isLibraryEmpty)` and `.navigationTitle("SonoKeep")` when empty, and Search also omits `compactUtilityToolbar` (no Settings gear when empty). If the user deletes their last album from a pushed `AlbumDetailView` inside Library, the `NavigationStack` is never reset.
- **Concrete code-level fix**:
  1. Compute `isLibraryEmpty` as `libraryStore.hasCompletedInitialLoad && libraryStore.isEmpty` (removing `&& !libraryStore.isLoading`), and render a neutral loading screen before `hasCompletedInitialLoad` becomes `true`.
  2. Add `.id(isLibraryEmpty)` and `.navigationTitle("SonoKeep")` (when `isLibraryEmpty`) to both `compactLibraryNavigationStack` and `compactSearchNavigationStack`, and show `compactUtilityToolbar` on Search when `isLibraryEmpty`.

#### `IPH-M2` [major] App-wide `scenePhase` lifecycle handler is attached to the iPad-only secondary `WindowGroup`, and compact sheet routing breaks on 2nd-level nested sheets and keyboard shortcuts over Now Playing
- **Locations**:
  - `iOS/Sources/App/SonoKeepMobileApp.swift:28-56, 236-267, 562-570, 577-608`
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:193-221, 474-483`
- **User impact / craft issue**:
  1. `.onChange(of: scenePhase)` (`SonoKeepMobileApp.swift:249-267`) is attached to the second `WindowGroup("Now Playing", id: MobileWindowID.nowPlaying)` instead of the primary `WindowGroup("SonoKeep")`. Because iPhone never creates the secondary Now Playing window scene, Share Extension inbox ingestion, linked-folder rescanning, and background sync cleanup rely on fragile secondary-scene lifecycle delivery.
  2. Opening `Settings` -> `Add Music` sets `container.compactNestedSheet = .importHub` (`SonoKeepMobileApp.swift:30`). Tapping `"Sync from your Mac"` inside `ImportHubView` (`:568`) mutates the same `compactNestedSheet` binding directly from `.importHub` to `.macPairing` without dismissing first, abruptly replacing Import Hub or failing presentation on iOS 17/18.
  3. Triggering `Cmd+,` (`onOpenSettings`) or `Cmd+I` (`onImportFromFiles`) on a hardware keyboard while `NowPlayingView` `.fullScreenCover` is open (`MobileAdaptiveShellView.swift:193, 474-483`) attempts to present a sheet/fileImporter on the occluded root shell, which UIKit silently drops.
- **Concrete code-level fix**:
  1. Move `.onChange(of: scenePhase)` onto the primary `WindowGroup("SonoKeep")` (or inside `SonoKeepMainSceneRoot`).
  2. Wrap `UtilitySheetDestinationView` for `.importHub` with its own local `@State private var macSyncSheet: ActiveUtilitySheet?` (or push `MacSyncDetailView` inside `ImportHubView`'s `NavigationStack`) instead of mutating `container.compactNestedSheet` in place.
  3. Dismiss `isPresentingNowPlaying = false` before opening Settings or File Import from keyboard commands (or wait for `onDismiss` to present the target sheet).

#### `IPH-M3` [major] iOS 17 / 18 / 26 Mini-Player bar gaps: Next button stays enabled on the last track (killing playback), `<44pt` buttons, iOS 26.0 empty accessory risk, and stale artwork flashes
- **Locations**:
  - `iOS/Sources/iPad/MobileAdaptiveShellView.swift:230-256, 515-575, 602-674`
  - `iOS/Sources/Artwork/MobileArtworkImage.swift:41-77`
- **User impact / craft issue**:
  1. In iOS 26 `CompactMiniPlayerAccessoryView` (`:561-570`), the Next button has NO `.disabled(...)` modifier at all. In iOS 17/18 `CompactLegacyMiniPlayerBar` (`:655`), `.disabled(state.queue.count <= 1 && state.repeatMode == .off)` stays enabled on the last track of a multi-track queue (and under `repeatMode == .one`). Tapping Next at the end of a queue calls `nextTrack()` -> `stopPlayback()`, unexpectedly stopping playback at `0:00`.
  2. `CompactMiniPlayerAccessoryView` Play/Pause and Next buttons are `36x36pt` (`:555, 566`) without `.contentShape(Rectangle())`, and `CompactLegacyMiniPlayerBar` buttons are `40x40pt` (`:640, 651`); all four fall below Apple HIG's `44x44pt` minimum.
  3. On iOS 26.0 (`:242-256`), `.tabViewBottomAccessory` is always attached even when `currentTrack == nil`, returning `EmptyView()` which can render an empty liquid-glass bar above the tab bar (the exact issue Apple added `isEnabled:` in iOS 26.1 to prevent).
  4. `MobileArtworkImage` (`MobileArtworkImage.swift:42`) evaluates `loadedImage ?? cache.cachedImage(...)`. When `artworkHash` changes on a reused mini-player view, `loadedImage` retains the previous track's artwork until `.task(id:)` completes, flashing stale artwork (or keeping old artwork if the new track has none).
- **Concrete code-level fix**:
  1. Use the exact predicate from `NowPlayingView.swift:560` on both mini players: `.disabled(state.currentQueueIndex + 1 >= state.queue.count && state.repeatMode != .all)`.
  2. Raise Play/Pause and Next frames to `minWidth: 44, minHeight: 44` with `.contentShape(Rectangle())` on both views, and cap Dynamic Type inside the compact accessory to `.dynamicTypeSize(...DynamicTypeSize.accessibility2)`.
  3. On iOS 26.0, gate `.tabViewBottomAccessory` cleanly or accept the conditional modifier helper when `currentTrack != nil`.
  4. In `MobileArtworkImage`, store `loadedTaskID` alongside `loadedImage` and only display `loadedImage` when `loadedTaskID == loadTaskID` (falling back immediately to `cache.cachedImage(...)` or placeholder).

---

### Playback, Queue, Lyrics, Per-Route EQ & Sleep Timer

#### `IPH-M4` [major] Missing audio files and refused formats (DSD/WMA) do not stop `MobileAudioEngine`, leaving the previous track playing audibly while UI reports Stopped
- **Locations**:
  - `iOS/Sources/Playback/MobilePlaybackController.swift:946-982, 1017-1022`
- **User impact / craft issue**: When track 1 is playing and the user taps or skips to track 2 whose file is missing (`!resolution.existsOnDisk`, `:966-982`) or whose format is refused (`.refused`, `:952-957`), `startPlayingCurrentQueueIndex` sets `isPlaying = false`, `playbackStatus = .stopped`, and `lastPlaybackError`, then returns **without calling `engine.stop()`**. Track 1 keeps playing audibly out of the speaker while Now Playing displays the paused Play icon and an error banner (and for `.refused`, `currentTrack` isn't even updated).
- **Concrete code-level fix**: Call `engine.stop()` immediately inside the `.refused` branch (`:952`), the `!resolution.existsOnDisk` terminal branch (`:977`), and the `catch` block (`:1018`), and fire `MobileHaptics.error()` on playback failure.

#### `IPH-M5` [major] Removing songs or an album from device does not notify `MobilePlaybackController`, leaving deleted files in the active queue and Mini Player
- **Locations**:
  - `iOS/Sources/Library/MobileLibraryStore.swift:284-290, 350-394, 1096-1104`
- **User impact / craft issue**: `MobileLibraryStore.deleteTracks(ids:removeManagedLocalFiles:)` deletes rows from SQLite and removes audio files from disk, but never notifies `MobilePlaybackController`. Deleted tracks remain in `queue` and `currentTrack` (and keep the Mini Player docked even over `EmptyLibraryView`), causing `"This song's file can't be found."` errors when played or skipped, and stale menu actions in `NowPlayingSongMenu`.
- **Concrete code-level fix**: Add `public var onTracksDeleted: ((Set<UUID>) -> Void)?` on `MobileLibraryStore`, wire it in `attachPlaybackController` to call a new `playbackController.removeTracks(withIDs:)` method (pruning matching indices cleanly and advancing or clearing playback if `currentTrack` was deleted), and invoke `onTracksDeleted?(Set(ids))` after `deleteTracks` succeeds.

#### `IPH-M6` [major] Editing artwork or lyrics on the currently playing track leaves Now Playing artwork, tint wash, Lock Screen/Widget art, and inline lyrics stale
- **Locations**:
  - `iOS/Sources/Playback/MobilePlaybackController.swift:728-737`
  - `iOS/Sources/Playback/NowPlayingSongMenu.swift:83-85`
- **User impact / craft issue**: When a user opens Now Playing -> `...` -> `Edit Tags`, changes or removes artwork, or edits lyrics, `MobilePlaybackController.syncUpdatedTrack(_:)` updates `currentTrack` text fields and `isCurrentTrackLoved` but never reloads artwork or lyrics (`loadArtworkAndLyricsAsync(for:)`). Deleted cover art stays on screen and in Lock Screen/Widgets, and edited lyrics never refresh until the track is restarted.
- **Concrete code-level fix**: In `MobilePlaybackController.syncUpdatedTrack(_:)`, detect changes to `artworkHash`, `hasLyricsFlag`, `lyricsPlain`, or `lyricsSyncedLRC` (or unconditionally call `loadArtworkAndLyricsAsync(for: updated)` when `currentTrack?.id == updated.id`), clearing `currentArtworkImage` and `currentArtworkTintColor` immediately if `updated.artworkHash == nil`.

#### `IPH-M7` [major] Picking the `"Flat"` EQ preset silently turns Equalizer off and locks all sliders; Now Playing EQ indicator ignores active Headphone Compensation and Crossfeed
- **Locations**:
  - `iOS/Sources/Playback/MobilePlaybackController.swift:640-648`
  - `iOS/Sources/Playback/PerRouteEQSheet.swift:99-118, 141-142, 202-203, 209-244`
  - `iOS/Sources/Playback/NowPlayingView.swift:55-57`
  - `Sources/SonoKeepAudio/DSP/EqualizerDSP.swift:1040`
- **User impact / craft issue**:
  1. `applyEQPreset` (`MobilePlaybackController.swift:646`) sets `current.isEnabled = (preset.id != "flat")`. If a user has EQ enabled and selects `"Flat"` from the Preset picker to zero out all 10 bands before tweaking, EQ silently turns OFF and immediately disables the Preset picker, Preamp slider, and all 10 band sliders (`PerRouteEQSheet.swift:117, 142, 203`).
  2. `EqualizerDSP` applies `headphoneProfile` and `crossfeedDSP` even when `isEnabled == false`, yet `NowPlayingView.isActiveRouteEQEnabled` (`:55-57`) only checks `.isEnabled`. Users with Headphone Compensation or BS2B Crossfeed active see the EQ icon dimmed and hear VoiceOver announce `"Equalizer, Off"`.
- **Concrete code-level fix**:
  1. In `applyEQPreset(_:for:)`, preserve `current.isEnabled` instead of forcing `false` on `"flat"` (users already have the explicit `Enable Equalizer` toggle and `Reset to Flat` button).
  2. In `NowPlayingView.swift:55-57`, define `isActiveRouteDSPActive` as `settings.isEnabled || settings.headphoneProfileID != nil || settings.crossfeedPreset != .off`, and reflect both EQ and Headphone/Crossfeed status in `.accessibilityValue`.

#### `IPH-M8` [major] Saved Queue switching lacks re-entrancy protection, hides playback errors on missing files, and leaves `EditButton` mode active when switching tabs
- **Locations**:
  - `iOS/Sources/Playback/MobilePlaybackController.swift:545-597, 619-630`
  - `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:35-45, 65-68, 287-292, 335-339`
- **User impact / craft issue**:
  1. Rapidly tapping two Saved Queues spawns overlapping `switchToSavedQueue(_:)` tasks on `@MainActor` with no generation token; an earlier task resuming from `fetchTracks` or `engine.play` can clobber `activeSavedQueueID` and `queue` or persist half-restored state over the wrong saved queue.
  2. `deleteSavedQueue` (`:619-630`) does not cancel in-flight `persistSavedQueueTask`.
  3. Switching to a Saved Queue whose saved current track is missing on disk sets `lastPlaybackError` (leaving `queueError == nil`), so `QueueAndSavedQueuesSheet` switches to `Up Next` (`:290`) and shows zero error banner until the sheet is dismissed.
  4. Tapping `Edit` on `Up Next` (`:66`) and switching the segmented picker to `Saved Queues` hides `EditButton()` while `@Environment(\.editMode)` stays `.active`.
- **Concrete code-level fix**:
  1. Guard `switchToSavedQueue` with an incrementing `private var savedQueueSwitchGeneration: Int` (aborting stale tasks after each `await`), and cancel `persistSavedQueueTask` inside `deleteSavedQueue` when `activeSavedQueueID == id`.
  2. Surface `controller.queueError ?? controller.lastPlaybackError` inside `QueueAndSavedQueuesSheet`'s top banner.
  3. Reset `editMode?.wrappedValue = .inactive` in `.onChange(of: selectedTab)`.

#### `IPH-M9` [major] Timed Sleep Timer re-renders the entire root scene every second, and Now Playing nests vertical `ScrollView`s for Lyrics at Accessibility Dynamic Type
- **Locations**:
  - `iOS/Sources/Playback/MobilePlaybackController.swift:121, 759-778`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:274, 309-317, 439`
  - `iOS/Sources/Playback/NowPlayingView.swift:128-142`
- **User impact / craft issue**:
  1. `sleepTimerRemainingSeconds` is `@Published` directly on `MobilePlaybackController`, which `SonoKeepMainSceneRoot` observes (`SonoKeepMobileApp.swift:274`). While any timed sleep timer runs, every 1-second tick invalidates the entire root `MobileAdaptiveShellView` tree (defeating `MobilePlaybackClock` isolation).
  2. On Accessibility Dynamic Type (`AX1`-`AX5`) or short screens (`height < 380`), `NowPlayingView.swift:129-135` places `liveLyrics` (a vertical `ScrollView`) directly inside another vertical `ScrollView`, causing scroll-gesture capture conflicts and poor VoiceOver scrolling.
- **Concrete code-level fix**:
  1. Move `sleepTimerRemainingSeconds` onto `MobilePlaybackClock` (or a dedicated `MobileSleepTimerClock`) and observe it only inside `NowPlayingView`'s sleep-timer label, `SleepTimerSheet`, and `MobilePlaybackSettingsView`'s row.
  2. When `showingLyrics` is `true` at Accessibility Dynamic Type sizes, render a compact header + `liveLyrics` as the primary scroll container (or present `LyricsView` in a full-height sheet) rather than nesting two vertical `ScrollView`s.

---

### Home, Library, Search, Playlists & Album Notes

#### `IPH-M10` [major] Smart Playlist nested groups: empty-group footer contradicts validation, lacks in-group delete, and allows unbounded nesting
- **Locations**:
  - `iOS/Sources/Library/SmartPlaylistEditorView.swift:139-146, 188-227, 230-237`
- **User impact / craft issue**: `SmartRuleRows` does not track nesting `depth`. Clearing all rules inside a nested group shows the footer `"With no rules, every eligible song matches."` (`:223`), directly contradicting `canSave(_:)` (`:143`), which forbids empty nested groups and silently disables `Save`. Back on the parent screen, `groupSummary(_:)` (`:230-237`) renders an empty `Text("")` line above `"Finish this group before saving."`. Inside a pushed nested group there is no `"Remove Group"` button, swipe-deleting a multi-rule group has no confirmation dialog, and `"Add Group"` allows unbounded nesting where every level is titled `"Rule Group"`.
- **Concrete code-level fix**: Pass `depth: Int = 0` (`maxDepth = 4`) and `onRemoveGroup: (() -> Void)? = nil` to `SmartRuleRows`. Show `"With no rules, every eligible song matches."` only when `depth == 0`, and `"Add at least one rule, or remove this group before saving."` in `.red` when `depth > 0 && group.children.isEmpty`. Cap nesting at `depth < maxDepth`, show `"Empty group"` in `groupSummary` when empty, add a destructive `"Remove Group"` button inside nested groups, and require confirmation when deleting a group with multiple children or nested subgroups.

#### `IPH-M11` [major] Smart Playlist date validation accepts bare numbers (and `NaN`/`Infinity`) as 1970 Unix timestamps on operator switch
- **Locations**:
  - `iOS/Sources/Library/SmartPlaylistEditorView.swift:163-170, 299-307`
  - `Sources/SonoKeepCore/Playlists/SmartPlaylistEvaluator.swift:775-789`
- **User impact / craft issue**: Switching a `Last Played` rule from `in the last (days)` (`"30"`) to `is greater than` / `is less than` / `is between` keeps `value = "30"`. Line 167 accepts any `Double(value) != nil` (without checking `isFinite` or rejecting day counts), so `"30"`, `"2024"`, `"nan"`, and `"inf"` pass validation and evaluate as `1970-01-01 00:00:30 UTC`, matching every played song. Lines 164-167 also allocate `DateFormatter` and `ISO8601DateFormatter` on every body pass without UTC `timeZone`.
- **Concrete code-level fix**: Cache static UTC `DateFormatter` and `ISO8601DateFormatter` helpers; reject non-finite or non-epoch bare numbers (or use a native `DatePicker(..., displayedComponents: .date)` serialized to `yyyy-MM-dd`); reset `value` and `secondaryValue` in `Picker("Condition")` when crossing between relative-day and calendar-date operators or leaving `.between`.

#### `IPH-M12` [major] Partially-synced manual playlist delete/reorder can mutate the wrong (unsynced) track when `tracksByID` changes while `trackIDs` is unchanged
- **Locations**:
  - `iOS/Sources/Library/MobileLibraryStore.swift:1027-1065, 1408-1416`
  - `iOS/Sources/Library/PlaylistsView.swift:303-348`
- **User impact / craft issue**: If a synced playlist holds `[U1, A, U2, B]` (showing `[A, B]` locally) and background sync finishes downloading `U1` (updating `tracksByID` while `playlist.trackIDs` stays unchanged), `removeTracks` (`:1034`) recomputes visible indices as `[0, 1, 3]`, passes the `current.trackIDs == expected` check (`:1412`), and silently removes slot `0` (`U1`, unseen by the user) instead of slot `1` (`A`). `moveTracks` (`:1052`) has the same index-shift hazard, and `PlaylistsView.swift:303` keys rows by `id: \.offset`.
- **Concrete code-level fix**: Project visible rows as `VisiblePlaylistEntry(slot: Int, track: Track)` with stable ID `"\(slot)-\(track.id.uuidString)"`, pass the view's frozen `visibleSlots` into `removeTracks` and `moveTracks`, and verify inside `editMobilePlaylist` that each targeted slot still matches the expected `UUID` and `current.trackIDs == expected`.

#### `IPH-M13` [major] Partially-synced playlist with zero local songs displays a misleading `"Empty Playlist"` state, keeps `"Edit"` enabled, and shows contradictory counts
- **Locations**:
  - `iOS/Sources/Library/PlaylistsView.swift:81-82, 101, 254-301, 356-358, 634`
- **User impact / craft issue**: A Mac-synced playlist with 12 songs where 0 are stored locally displays `"12 songs unavailable on this device"` in the header (`:256`) directly above `"Empty Playlist"` / `"Add songs from your library to build this playlist."` (`:288-300`), while leaving the toolbar `"Edit"` button (`:356`) enabled with zero rows. `PlaylistsView` (`:101`) reports `"0 songs"` while `AddToPlaylistSheet` (`:634`) reports `"12 songs"` for the same playlist.
- **Concrete code-level fix**: Branch on `!playlist.trackIDs.isEmpty` in `ManualPlaylistDetailView` (`:288`) to render `"No Songs on This Device"` with sync guidance; disable `"Edit"` when `playlistTracks.isEmpty`; share one playlist count formatter (`"3 of 12 songs on device"` when partially synced) across `PlaylistsView` and `AddToPlaylistSheet`.

#### `IPH-M14` [major] Silent failures on library reload, saved queue deletion, loving, and rating (`store.lastErrorMessage` is never displayed)
- **Locations**:
  - `iOS/Sources/Library/MobileLibraryStore.swift:268, 547, 741-752, 760-804`
  - `iOS/Sources/Playback/MobilePlaybackController.swift:666-680`
  - `iOS/Sources/Home/MobileHomeView.swift:51-56`, `iOS/Sources/Library/AlbumDetailView.swift:171-173, 457, 462`, `iOS/Sources/Library/SongsListView.swift:425, 430`
- **User impact / craft issue**: `MobileLibraryStore` writes DB errors from `reload()`, `deleteSavedQueue`, `toggleLoved`, `setLoved`, and `setStarRating` into `store.lastErrorMessage`, which zero views read or show. Similarly, `MobilePlaybackController.toggleLoveCurrentTrack()` uses `try? await database.setLoved(...)` (`:676`) and silently keeps optimistic loved UI on DB failure. An initial SQLite load failure leaves the user looking at `"Your library is empty"` with no error or retry control.
- **Concrete code-level fix**: Convert store mutations to `async throws` routed through `LibraryChange` (including Home saved-queue deletion), surface `store.lastErrorMessage` in a dismissible error banner/alert with `"Try Again"` on reload failure in `MobileHomeView` and `MobileLibraryView`, and roll back `isCurrentTrackLoved` with an error banner/haptic if `database.setLoved` throws in `MobilePlaybackController`.

#### `IPH-M15` [major] Search flashes a full-screen `ProgressView` on every keystroke, wraps compact `List` in `GeometryReader`, and inverts `Top Result` ranking
- **Locations**:
  - `iOS/Sources/Search/MobileSearchView.swift:33-42, 53-62, 113-157`
  - `Sources/SonoKeepCore/Search/FuzzyLibrarySearch.swift:952-957`
- **User impact / craft issue**:
  1. On every typed character, `results.query != trimmedQuery` (`MobileSearchView.swift:35`) swaps the entire `List` for `ProgressView("Searching...")`, causing severe keystroke flicker, scroll resets, and VoiceOver focus loss. Wrapping `compactResultsList` inside `GeometryReader` (`:147`) on iPhone also disrupts scroll-edge appearance.
  2. `FuzzyLibrarySearch.swift:957` already gives song title matches a `+50.0` bonus (`1050.0`), while `MobileSearchView.swift:124, 131` only adds `+25.0` to albums (`1025.0`) and `+20.0` to artists (`1020.0`), so exact song titles always beat exact albums and artists. `TopResultItem` also omits `composers` and `playlists`.
- **Concrete code-level fix**: Keep displaying the previous results while a new search runs (showing `ProgressView` only after a ~120 ms delay when `results.query.isEmpty`); render `compactResultsList` without `GeometryReader` on compact widths; normalize `topResult` scores against the `+50` song-title offset and include `.composer` and `.playlist` cases in `TopResultItem`.

#### `IPH-M16` [major] Album Notes: VoiceOver cannot read saved notes on Album Detail, delete errors say `"Couldn't save"`, and initial read failure can overwrite existing notes
- **Locations**:
  - `iOS/Sources/Library/AlbumDetailView.swift:202-246, 573-596`
  - `Sources/SonoKeepCore/Storage/LocalAlbumNotesStore.swift:79-82, 108-118, 180-190`
- **User impact / craft issue**:
  1. `AlbumDetailView.swift:245` applies `.accessibilityLabel("Edit album note for \(album.title)")` on the `Button`, hiding all saved note text and acquisition metadata from VoiceOver.
  2. Confirming `"Delete Note"` (`:574`) calls `saveNote(note: "", acquired: "")`, whose error title (`:585`) reads `"Couldn't save this note"`.
  3. If `LocalAlbumNotesStore.init` fails to read `album-notes.json` (e.g., before first unlock), `note(for:)` (`:116-118`) never retries `reloadFromDisk()` and returns `nil`; creating a note then reloads and overwrites the existing note on disk.
- **Concrete code-level fix**: Combine child text with `.accessibilityElement(children: .combine)` (hiding the `note.text` icon) and set `.accessibilityHint` instead of overriding `.accessibilityLabel`; pass `"Couldn't delete this note"` on deletion; retry `reloadFromDisk()` inside `note(forKey:)` when `needsReloadBeforeWriting` is `true` and surface read errors rather than returning a silent `nil`.

#### `IPH-M17` [major] Empty `AlbumsGridView` displays `"No All"`, and high-frequency controls across 6 screens fall below 44x44pt Apple HIG tap targets
- **Locations**:
  - `iOS/Sources/Library/AlbumsGridView.swift:16, 131-137, 190-206`
  - `iOS/Sources/Library/ArtistsListView.swift:356-361` (`28x28pt` track overflow button)
  - `iOS/Sources/Home/MobileHomeView.swift:220-222, 252-254, 278-281, 310-313, 342-345, 380-382, 423-426, 519-521` (~20pt section links/buttons)
  - `iOS/Sources/Search/MobileSearchView.swift:89-92` (~16pt `"Clear"` button)
  - `iOS/Sources/Library/MobileLibraryView.swift:61-72` (`.controlSize(.small)` ~28pt buttons)
  - `iOS/Sources/Playback/NowPlayingView.swift:290-298` (`.controlSize(.mini)` ~22pt `"Skip"` button)
- **User impact / craft issue**: An empty `AlbumsGridView` renders `"No All"` (`:132`). Across six core iPhone screens, high-frequency buttons fall well below 44x44pt (`ArtistsListView` missed the 44pt fix applied to `AlbumDetailView:478` and `SongsListView:451`; Home header actions are ~20pt; Album filter pills are ~32pt; Search `"Clear"` is ~16pt right above the first recent search; Now Playing's error `"Skip"` button is ~22pt next to a 44pt `xmark`).
- **Concrete code-level fix**: Change `AlbumsGridView.swift:132` to `filter == .all ? "No Albums" : "No \(filter.title)"`; resize `ArtistsListView.swift:359` to `.frame(width: 44, height: 44).contentShape(Rectangle())`; wrap Album filter pills, Home `sectionHeader` trailing actions, Search `"Clear"`, and Now Playing error `"Skip"` in `.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())` (using `.controlSize(.regular)` on `MobileLibraryView` empty-state buttons).

---

### Tag Editor, Import, Sync, Settings, Supporter, Widgets & CarPlay

#### `IPH-M18` [major] Malformed numeric input in `MobileTagEditorSheet` silently wipes Year, Track, and Disc metadata to `nil`
- **Locations**:
  - `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:474-493`
- **User impact / craft issue**: `saveEdits()` parses `year`, `trackNumber`, `trackTotal`, `discNumber`, and `discTotal` with `trimmed.isEmpty ? nil : Int(trimmed)`. Pasted text (e.g., `"2024a"`, `"3/12"`, `"1999-2000"`) or hardware-keyboard letters produce `Int(trimmed) == nil`, writing `.set(nil)` and dismissing with no warning. On an album batch edit, one malformed paste into Year erases the year across the entire album. Zero and negative numbers (`0`, `-5`) are also saved verbatim.
- **Concrete code-level fix**: Validate every dirty numeric field before saving (`1...9999` for year, `1...999` for track/disc numbers); if non-empty and invalid, set a specific `errorMessage` naming the field, trigger `MobileHaptics.error(reduceMotion: reduceMotion)`, keep the sheet open, and abort before mutating `draft`.

#### `IPH-M19` [major] Tag-save path demotes edited album tracks to `.single`, writes DB and change log non-atomically, and drops artwork removal from sync payloads
- **Locations**:
  - `iOS/Sources/Library/MobileLibraryStore.swift:818-843, 902-908, 918, 921-964`
- **User impact / craft issue**:
  1. Line 918 calls `AlbumGrouper.classifyReleaseType(for: [edited])` on a single-track array instead of all tracks in the album, demoting album tracks without `trackTotal` to `.single` whenever any tag is edited.
  2. Artwork upsert, track upsert, and `change_log` appends execute in separate DB calls outside a single SQLite transaction, risking local/Mac sync divergence on mid-save error.
  3. `SyncTrackTagEdit` carries no artwork hash or removal flag (`:921-940`), so artwork removals on iPhone cannot propagate cleanly via the tag-edit sync payload.
  4. When `storeArtworkData` returns `nil` (`:820-826`), fallback metadata hardcodes `mimeType: "image/jpeg"` and `0x0` dimensions even for PNG/HEIC/WebP files.
- **Concrete code-level fix**: Reclassify `albumReleaseType` using the full album track group; wrap artwork, track, and `change_log` writes inside one `LibraryDatabase` transaction; extend `SyncTrackTagEdit` with explicit artwork state (hash or removed); inspect image UTType/dimensions via `CGImageSource` before storing.

#### `IPH-M20` [major] Loudness scan `"Stop"` button in Playback Settings is a dead no-op (`{}`) and scan status is stuck on `"Up to date"`
- **Locations**:
  - `iOS/Sources/App/SonoKeepMobileApp.swift:432-434, 462`
  - `iOS/Sources/Settings/MobilePlaybackSettingsView.swift:106-138`
  - `Sources/SonoKeepAudio/iOS/MobileLoudnessBackgroundScanner.swift:100` (`cancel()`)
- **User impact / craft issue**: `SonoKeepMobileApp.swift:462` wires `onStopLoudnessScan: {}`, making the visible `"Stop"` button in Settings -> Playback a dead control even though `MobileLoudnessBackgroundScanner.cancel()` already exists. Meanwhile, `MobileLoudnessScanStatus` (`:432-434`) omits `scannedCount` and `totalNeedingScan`, so `summaryText` always says `"Up to date"` when idle and never displays `"Scanning X of Y"` progress.
- **Concrete code-level fix**: Add `stopBackgroundLoudnessScan()` on `MobilePlaybackController` calling `await loudnessScanner?.cancel()` and setting `isScanningLoudness = false`; wire `onStopLoudnessScan` in `SonoKeepMobileApp.swift:462`; publish `loudnessScannedCount` and `loudnessTotalNeedingScan` into `MobileLoudnessScanStatus`.

#### `IPH-M21` [major] App Icon errors are silently swallowed in Appearance and failed icons remain checked and persisted in both Appearance and Supporter
- **Locations**:
  - `iOS/Sources/Store/SupporterStoreManager.swift:460-484`
  - `iOS/Sources/Store/SupporterView.swift:322-328`
  - `iOS/Sources/Settings/MobileAppearanceSettingsView.swift:367-386`
- **User impact / craft issue**: `SupporterStoreManager.applyAppIcon` mutates `preferences.appIcon` and `activeAppIcon` (`:469-470`) BEFORE calling `UIApplication.shared.setAlternateIconName`, without rolling back on failure (`:480-483`). `SupporterView` ignores the `Bool` return and still persists `libraryStore.updateCosmetics(next)` (`:326-327`). `MobileAppearanceSettingsView` sets `cosmetics.appIcon` and fires success haptic immediately before `onSelectAppIcon` runs (`:367-375`) and never displays `supporter.errorMessage`.
- **Concrete code-level fix**: Await `setAlternateIconName` first and mutate `preferences.appIcon` / `activeAppIcon` only on success; return `String?` error from `onSelectAppIcon` so `MobileAppearanceSettingsView` updates `cosmetics.appIcon` only on success and displays errors inline with `MobileHaptics.error`; guard `libraryStore.updateCosmetics` on `applyAppIcon` returning `true` in `SupporterView`.

#### `IPH-M22` [major] `SupporterView` hides lock state from VoiceOver on themes, app icons, and Now Playing styles, and leaves 16 locked rows as silent dead taps
- **Locations**:
  - `iOS/Sources/Store/SupporterView.swift:205-210, 282-311, 322-351, 362-392`
  - `iOS/Sources/Store/SupporterStoreManager.swift:136`
- **User impact / craft issue**: `supporterLockBadge()` sets `.accessibilityHidden(true)` (`SupporterStoreManager.swift:136`), and `SupporterView` only adds `"Supporter"` to `.accessibilityLabel` in `supporterAccentsSection` (`:238`). Themes, app icons, and Now Playing styles announce locked Supporter perks identically to free items. Tapping any of the 16 locked rows while `!isSupporter` silently returns (`:206, 283, 323, 363`) with no `.disabled(true)`, no hint, and no action.
- **Concrete code-level fix**: Add explicit `.accessibilityLabel`, `.accessibilityValue(isSelected ? "Selected" : (isUnlocked ? "Available" : "Included with Supporter"))`, and `.accessibilityHint` on every theme, icon, and Now Playing style button; on locked taps, either scroll smoothly to the purchase CTA at the top with a subtle notice/haptic or start `supporterManager.purchase()` with a matching accessibility hint.

#### `IPH-M23` [major] Paired vs unpaired Mac Sync navigation inconsistencies, duplicated Settings controls, and `MobileSyncScopeEditorView` `Cancel` colliding with Back when pushed
- **Locations**:
  - `iOS/Sources/Settings/MobileSettingsView.swift:336-427`
  - `iOS/Sources/App/SonoKeepMobileApp.swift:36-39, 528-561`
  - `iOS/Sources/Sync/MacSyncDetailView.swift:157-159, 309-311`
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:49-69`
- **User impact / craft issue**:
  1. `MobileSyncScopeEditorView` unconditionally adds `ToolbarItem(placement: .cancellationAction) { Button("Cancel") }` (`:50-55`), which collides with the system Back button whenever it is pushed via `NavigationLink` from `MacSyncDetailView` (`:157, 309`).
  2. When unpaired with non-empty `pendingDeletions`, `MobileSettingsView` displays `"Pair with Mac"` (`:346`) while `presentMacSync()` (`SonoKeepMobileApp.swift:37-38`) opens `MacSyncDetailView` instead of `MacSyncPairingSheet`.
  3. On iPhone, Settings pushes Appearance/Playback/Storage horizontally via `NavigationLink`, yet tapping a paired Mac or Sync Scope (which show identical `chevron.right` glyphs) opens a nested modal sheet on top of Settings, while duplicating 4 Mac Sync controls directly inside `MobileSettingsView`.
- **Concrete code-level fix**: Add `showsCancelButton: Bool = false` (or `.navigationBarBackButtonHidden(true)` + `.interactiveDismissDisabled(hasUnsavedChanges)`) on `MobileSyncScopeEditorView`; push `MacSyncDetailView` via `NavigationLink` inside `MobileSettingsView` when paired; keep unpaired `"Pair with Mac"` opening `MacSyncPairingSheet` directly (with a dedicated `"Pending Removals"` row when applicable).

#### `IPH-M24` [major] `ScopeArtistPickerView` default `Button("Add")` inside a `List` `HStack` captures taps meant for the `TextField`
- **Locations**:
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:351-361`
- **User impact / craft issue**: Inside `Section("Add Artist Name")`, `HStack { TextField(...); Button("Add") { ... } }` omits `.buttonStyle(.borderless)`. In SwiftUI `List`, a default-styled `Button` claims the entire row's tap gesture, blocking focus on the `TextField` or firing `"Add"` when the user taps the text box.
- **Concrete code-level fix**: Add `.buttonStyle(.borderless)` (or `.buttonStyle(.bordered)`) and `.frame(minHeight: 44)` to `Button("Add")`, plus `.submitLabel(.done)` and `.onSubmit` on the `TextField`.

#### `IPH-M25` [major] `ImportHubView` chains three sibling `.fileImporter` modifiers on the same `List` and silently swallows picker errors
- **Locations**:
  - `iOS/Sources/Import/ImportHubView.swift:231-251, 276-286`
- **User impact / craft issue**: Chaining three `.fileImporter` modifiers (`isPickingAudioFiles`, `isPickingLinkedFolder`, `isPickingCopiedFolder`) on one `List` causes presentation conflicts on iOS (particularly iOS 17) where earlier pickers can fail to open. In `handleFileImporterResult` (`:283-284`), `case .failure: break` drops all document-picker errors silently.
- **Concrete code-level fix**: Consolidate all three into a single `@State private var activeFilePicker: FilePickerMode?` driving one `.fileImporter` modifier; on `case .failure(let error)` (excluding `CocoaError.userCancelled`), display a plain-language inline error banner and trigger `MobileHaptics.error`.

#### `IPH-M26` [major] `WiFiBrowserTransferView` hides server startup errors and leaks `isIdleTimerDisabled = true` on startup failure
- **Locations**:
  - `iOS/Sources/Import/WiFiBrowserTransferView.swift:64-75, 144-154`
  - `iOS/Sources/Import/MobileImportManager.swift:508-516`
- **User impact / craft issue**: When `startWiFiTransferServer()` fails, the error is written to `importManager.lastImportSummary` (`MobileImportManager.swift:515`), which `WiFiBrowserTransferView` never renders. Worse, line 145 sets `UIApplication.shared.isIdleTimerDisabled = true` before awaiting startup; if startup fails, `isWiFiTransferRunning` remains `false`, `.onChange` (`:148`) never fires, and the iPhone screen never sleeps until the view closes.
- **Concrete code-level fix**: Publish `@Published public private(set) var wifiTransferErrorMessage: String?` on `MobileImportManager`, display it in `palette.criticalColor` inside `WiFiBrowserTransferView`, and assign `UIApplication.shared.isIdleTimerDisabled = importManager.isWiFiTransferRunning` only AFTER `await startWiFiTransferServer()` finishes.

#### `IPH-M27` [major] CarPlay live search starves Albums/Artists/Playlists when >= 12 songs match, and CarPlay Up Next stops refreshing after the first tap
- **Locations**:
  - `iOS/Sources/CarPlay/CarPlayTemplateBuilder.swift:689-700, 785-834`
- **User impact / craft issue**: `buildFlatSearchItems(from:)` (`:785-834`) fills `items` up to `effectiveItemLimit` (12 while driving) exclusively from `results.songs` before iterating albums, artists, or playlists, starving all non-song results whenever 12+ songs match. In `buildUpNextTemplate` (`:695`), the first refresh callback passes `onQueueChanged: {}`, so after tapping one song or Saved Queue in CarPlay Up Next, subsequent taps never update the playing indicator or active Saved Queue checkmark.
- **Concrete code-level fix**: Allocate balanced per-category caps in `buildFlatSearchItems` (backfilling unused slots from remaining buckets), and call a recursive `refreshUpNext` helper in `buildUpNextTemplate` matching `refreshQueueTab` (`:678-687`).

---

## Minors

### `IPH-m1` [minor] Hardcoded `Color.accentColor` and UIKit `.tintColor` ignore the user's selected free or Supporter accent across 13 files
- **Locations**: `QueueAndSavedQueuesSheet.swift:228, 238`, `PerRouteEQSheet.swift:141, 202`, `NowPlayingView.swift:609`, `HomeSectionEditorSheet.swift:117, 127, 174, 220`, `MobileLibraryView.swift:28`, `ArtistsListView.swift:312, 318`, `PlaylistsView.swift:53`, `FoldersBrowserView.swift:38, 102`, `MacSyncPairingSheet.swift:294`, `MacSyncDetailView.swift:399`, `MobileSyncScopeEditorView.swift:218, 320, 384, 433, 474`, `MiniPlayerBar.swift:125`.
- **User impact / craft issue**: `.mobileTheme(...)` sets SwiftUI `.tint(resolved.accentTint)` (`MobileDesignTokens.swift:757`), which updates `ShapeStyle.tint` and `palette.accentColor` but does NOT alter `Color.accentColor` or UIKit `.tintColor`. Non-default accents leave Library icons, Queue active track, EQ sliders, AirPlay active tint, Customize Home buttons, Sync pickers, and pairing borders stuck on default blue.
- **Concrete code-level fix**: Replace `Color.accentColor` with `palette.accentColor` (via `@Environment(\.mobileThemePalette)`) or `.tint`, and pass `activeTintColor: UIColor(palette.accentColor)` to `AirPlayRoutePickerRepresentable` (`NowPlayingView.swift:609`).

### `IPH-m2` [minor] Now Playing chrome, Supporter style, and sheet theming inconsistencies
- **Locations**: `NowPlayingView.swift:87-100, 152-165, 218-221, 312, 324-363, 490`, `NowPlayingSongMenu.swift:68-99`, `PerRouteEQSheet.swift:42-64`
- **User impact / craft issue**:
  1. `technicalConsole` (`NowPlayingView.swift:326-350`) displays codec, bit depth, sample rate, route, and `"ReplayGain"` directly above `formatTelemetryBadge` (`:465-496`), duplicating every readout and mixing `"ReplayGain"` with `"Loudness"`.
  2. `fullBleedArtwork` (`:325`) sits inside `.padding(.horizontal, 22)`, making it nearly identical to `.standard` on 375pt iPhones (`331pt` vs `320pt`).
  3. `NowPlayingSongMenu` (`:68-69`) renders `ellipsis.circle` at `.title3` in accent tint, clashing with `chevron.down` (`NowPlayingView.swift:218-220`) at `.headline` in `.secondary`.
  4. `NowPlayingView` (`:312, 349, 359, 490`) hardcodes `Color(.secondarySystemBackground)` / `Color(.systemBackground)` instead of `palette.surfaceBackground` / `palette.canvasBackground` (clashing on `Braun Paper`, `Sepia Tape`, `Warm Vinyl`, and `Midnight OLED`).
  5. Sheets presented from `NowPlayingView` (`:87-100`) and `NowPlayingSongMenu` (`:75-86`) omit `.mobileTheme(...)`, and `PerRouteEQSheet` omits `.presentationBackground(.regularMaterial)`.
- **Concrete code-level fix**: Hide `formatTelemetryBadge` when `style == .technicalConsole` and rename `"ReplayGain"` to `"Loudness"` (or unify label wording); remove horizontal padding for `.fullBleedArtwork`; align `NowPlayingSongMenu` icon to `.font(.headline).foregroundStyle(.secondary)`; swap hardcoded system fills to `palette` tokens; apply `.mobileTheme(...)` on Now Playing child sheets and `.presentationBackground(.regularMaterial)` on `PerRouteEQSheet`.

### `IPH-m3` [minor] Lyrics drag-gesture churn, delayed auto-scroll return, repeated-track identity, and VoiceOver grammar
- **Locations**: `iOS/Sources/Playback/LyricsView.swift:75, 97-118, 160-165`, `iOS/Sources/Playback/NowPlayingView.swift:178, 188, 754-762`
- **User impact / craft issue**:
  1. `DragGesture().onChanged` (`LyricsView.swift:107-117`) creates and cancels a `Task` on every drag frame, starts the 4-second countdown while the finger is still down, and does not snap back to the active line when the timer expires until the next lyric changes.
  2. `.id(controller.currentTrack?.id)` (`NowPlayingView.swift:178, 188`) does not reset `LyricsView` or scrubber state when the same song repeats consecutively or under `repeatMode == .one`.
  3. Empty instrumental LRC lines render `"..."` and announce `"ellipsis"` (`LyricsView.swift:75, 97`), and `formatTimestampForVoiceOver` (`:164`) produces `"0 minutes 1 seconds"`. In `NowPlayingScrubberView` (`:755-760`), timestamps lack `"Elapsed"` / `"Remaining"` accessibility labels.
- **Concrete code-level fix**: Move the 4-second resume timer to `onEnded` (or `.onScrollPhaseChange` on iOS 18+) and trigger `scrollTo(active, anchor: .center)` when resuming; key `.id` by `"\(controller.currentQueueIndex)-\(track.id)"`; announce `"Instrumental break"` for empty LRC lines; singularize minute/second strings; add explicit VoiceOver labels on elapsed and remaining scrubber labels.

### `IPH-m4` [minor] Now Playing, Sleep Timer, and Queue hit-target, VoiceOver countdown, and terminology gaps
- **Locations**: `NowPlayingView.swift:305, 461, 633-649, 692`, `SleepTimerSheet.swift:31, 52-54`, `QueueAndSavedQueuesSheet.swift:196, 376, 380`
- **User impact / craft issue**: The Sleep Timer button (`NowPlayingView.swift:633-649`) and error-dismiss `xmark` (`:305`) omit `.contentShape(Rectangle())`. `SleepTimerSheet.formatCountdown` (`"14:59"`) is injected raw into VoiceOver labels (`NowPlayingView.swift:692`, `SleepTimerSheet.swift:31`), reading `"fourteen colon fifty-nine"`. Adjacent strings mix `"song"` and `"track"` (`NowPlayingView.swift:461` `"Love track"` vs `NowPlayingSongMenu.swift:64` `"Love Song"`; `SleepTimerSheet.swift:52-54`; `QueueAndSavedQueuesSheet.swift:196` vs `:376, 380`).
- **Concrete code-level fix**: Add `.contentShape(Rectangle())` to both buttons; add a spoken countdown formatter (`"14 minutes 59 seconds"`) for VoiceOver; standardize user-facing copy on `"song"` / `"songs"` across Now Playing, Sleep Timer, and Queue.

### `IPH-m5` [minor] Unused `MiniPlayerBar.swift` diverges from the live compact mini players
- **Locations**: `iOS/Sources/Playback/MiniPlayerBar.swift:1-129`, `iOS/Sources/iPad/MobileAdaptiveShellView.swift:547, 632`
- **User impact / craft issue**: `MiniPlayerBar` is no longer mounted anywhere (replaced by `CompactMiniPlayerAccessoryView` and `CompactLegacyMiniPlayerBar`), yet still carries `44pt` buttons, artist + codec subtitle, and a different accessibility label (`"Now Playing: <title> by <artist>"`), while the active compact bars omit artist and play/pause status from their accessibility labels (`MobileAdaptiveShellView.swift:547, 632`).
- **Concrete code-level fix**: Port the richer `"Now Playing: \(title) by \(artist), \(isPlaying ? "Playing" : "Paused")"` accessibility label to `CompactMiniPlayerAccessoryView` and `CompactLegacyMiniPlayerBar`, and remove dead `MiniPlayerBar.swift` (or clearly deprecate/consolidate it with `CompactLegacyMiniPlayerBar`).

### `IPH-m6` [minor] `HomeSectionEditorSheet` exposes decorative glyphs on add/picker rows, blocks deleting pinned sections, and lacks Cancel/Reset confirmations
- **Locations**: `iOS/Sources/Home/HomeSectionEditorSheet.swift:40-43, 64-86, 97-103, 116-130, 140-146, 169-175, 200, 218-221`, `iOS/Sources/Home/MobileHomeView.swift:406-411`
- **User impact / craft issue**: Although active toggle rows hide their icons (`:71-73`), `Add Standard Section`, `Add Smart Playlist Section`, `Add Genre Section` (guitar icon exposed as `"Genres"`), and picker checkmarks still expose decorative glyphs to VoiceOver and omit `.isSelected` traits. Pinned custom Genre or deleted Smart Playlist sections have no `.onDelete` or `"Remove Section"` option without resetting the whole layout. Cancel discards changes silently, `"Reset to Default Layout"` wipes customizations with no confirmation, and line 200 uses `"tracks"` instead of `"songs"`.
- **Concrete code-level fix**: Hide icons with explicit `Label { Text(...) } icon: { Image(...).accessibilityHidden(true) }` and add `.accessibilityHidden(true)` + `.isSelected` on picker checkmarks; add `.onDelete` for custom sections and a `"Remove Section"` action in `MobileHomeView:407-410`; add discard confirmation + `.interactiveDismissDisabled(draftConfig != store.homeConfig)` and Reset confirmation; change `"tracks"` to `"songs"` at `:200`.

### `IPH-m7` [minor] Stale value snapshots in `MobileCategoryDetailView` and `FolderNodeDetailView`
- **Locations**: `iOS/Sources/Library/GenresAndComposersView.swift:104`, `iOS/Sources/Library/FoldersBrowserView.swift:59`
- **User impact / craft issue**: Both detail views store a push-time value copy instead of resolving live data from `store` by ID. After tag edits, deletions, or Mac sync, both views show stale songs/albums and can attempt to play deleted track IDs.
- **Concrete code-level fix**: Pass `categoryID` + kind (or `folderPath`) and resolve live data from `store` via computed property with a `"Not Found"` `ContentUnavailableView` fallback.

### `IPH-m8` [minor] Smart Playlist editor UX gaps: synced boolean `.equals`/`.notEquals`, opaque `Integrity` input, step-1-only Limit stepper, narrow-iPhone truncation, and invalid-rule previews
- **Locations**: `iOS/Sources/Library/SmartPlaylistEditorView.swift:92-98, 118-127, 265, 269-322, 409-429, 492`
- **User impact / craft issue**: Mac-synced boolean rules using `.equals`/`.notEquals` hide their value input (`:414`); `.integrity` offers regex/string operators and a blank `"Value"` box instead of `SpectralVerdict` choices; `Limit Results` (`1...5000`) has only a step-1 `Stepper` with no numeric text field; 3-control horizontal rows truncate picker labels on 375pt iPhones; `.task(id: previewRequest)` still displays `"Matches N songs"` while rules are incomplete and Save is disabled.
- **Concrete code-level fix**: Normalize boolean `.equals`/`.notEquals` to `.isTrue`/`.isFalse` on load (or expose a True/False picker); give `.integrity` a `SpectralVerdict` picker; pair the Limit stepper with a `.numberPad` `TextField`; stack Field and Condition using `ViewThatFits(in: .horizontal)`; skip preview queries when `!SmartRuleRows.canSave(draft.rootGroup)` and display `"Finish incomplete rules to preview matches."`.

### `IPH-m9` [minor] Search gaps: non-song taps skip Recent Searches, `"harbr nite"` still returns `"Morning Light"` in Lyrics, and 1-char tokens are never indexed
- **Locations**: `iOS/Sources/Search/MobileSearchView.swift:221-274, 365-404, 505-530`, `Sources/SonoKeepCore/Search/FuzzyLibrarySearch.swift:400-405, 520-525, 594-618, 849-858`
- **User impact / craft issue**: Only song/lyric buttons call `store.recordRecentSearch(trimmedQuery)` (tapping Albums, Artists, Composers, or Playlists never saves the search). Bag-of-words lyrics pooling (`FuzzyLibrarySearch.swift:853`) still surfaces `"Morning Light"` under `Lyrics` for `"harbr nite"`, and phonetic-distance-1 matches (`:400-405`) can produce an empty snippet (`:522`). Single-character titles/artists (`"x"`, `"4"`, `"M"`) are skipped by `FastPostingTable.add` (`:596, 609`).
- **Concrete code-level fix**: Record recent searches on Album, Artist, Composer, and Playlist navigation taps; require multi-token lyric queries to match tokens within the same line (and align `lyricSnippet` with `scoreMatch`); index `len == 1` tokens in a lightweight `singleChar` posting map.

### `IPH-m10` [minor] Accessibility Dynamic Type (`AX1`-`AX5`) layout regressions across Home, Library, Artists, Playlists, Genres, Folders, and Search
- **Locations**: `MobileHomeView.swift:161-177, 541-670`, `ArtistsListView.swift:232-248, 273, 319, 323`, `PlaylistsView.swift:29-39, 59, 99, 265-283, 321-325, 470-488, 521-525, 607-618`, `GenresAndComposersView.swift:121-139, 162-188`, `FoldersBrowserView.swift:45, 73-89, 108, 139-143`, `AlbumDetailView.swift:404`, `AlbumsGridView.swift:235`, `MobileSearchView.swift:441`
- **User impact / craft issue**: Fixed horizontal `Play All` / `Shuffle`, `New Playlist` / `New Smart Playlist`, `Shuffle Library` / `Customize Home`, and `AddToPlaylistSheet` inline create bars squeeze and clip at AX sizes, and hardcoded `.lineLimit(1)` truncates titles instead of wrapping.
- **Concrete code-level fix**: Extract a shared `MobilePlayShuffleBar` switching between `HStackLayout` and `VStackLayout` on `dynamicTypeSize.isAccessibilitySize`, and use `.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)` across rows.

### `IPH-m11` [minor] VoiceOver polish gaps across Home, Album Detail, Artist Detail, and Search
- **Locations**: `MobileHomeView.swift:579`, `AlbumDetailView.swift:380-392`, `ArtistsListView.swift:274-314`, `MobileSearchView.swift:255-259`
- **User impact / craft issue**: Home section headers lack `.accessibilityAddTraits(.isHeader)` (breaking rotor heading navigation); Top Result artists expose `"Microphone"` (`music.mic`); Artist Detail exposes `"Waveform"` and separate `"·"` middots; Album Detail speaks `"hyphen"` for untagged track numbers and omits `"Playing"` / `"Paused"` `.accessibilityValue`.
- **Concrete code-level fix**: Add `.accessibilityAddTraits(.isHeader)` to `MobileHomeView:579`; add `.accessibilityHidden(true)` to decorative icons (`MobileSearchView:255`, `ArtistsListView:310`, `AlbumDetailView:387` when nil); add `.accessibilityValue` for Playing/Paused state; merge year and song count into one `Text` in `ArtistsListView:274-281`.

### `IPH-m12` [minor] Zero visual or haptic confirmation on `"Pin to Home"`, `"Play Next"`, `"Add to Queue"`, Love, Sleep Timer, Tag Save, and Sync actions
- **Locations**: `PlaylistsView.swift:547-553`, `GenresAndComposersView.swift:207-215`, `MobileLibraryStore.swift:718-804`, `LibraryChange.swift:24-35`, `NowPlayingView.swift:448-463`, `SleepTimerSheet.swift:46-103`, `MobileTagEditorSheet.swift:449-510`, `SupporterView.swift:12`, `MacSyncDetailView.swift:238-251`, `MobileHaptics.swift:18-66`
- **User impact / craft issue**: `"Pin to Home"` gives no toggle state, toast, or haptic (re-tapping silently does nothing). Dedicated helpers `MobileHaptics.sleepTimerSet` and `MobileHaptics.pairingSucceeded` have zero call sites anywhere in the codebase, and `MobileHaptics.loveToggled`, `queueAdded`, `selectionConfirmed`, and `error` are missing across iPhone Playback, Home, Library, Search, Tag Editor, Supporter (`reduceMotion` declared at `:12` and unused), and Mac Sync.
- **Concrete code-level fix**: Toggle `"Pin to Home"` / `"Remove from Home"` based on `store.homeConfig`; pair queue/pin actions with a lightweight accessible toast pill; wire `MobileHaptics` (respecting `reduceMotion`) across Love, Queue, Sleep Timer, Tag Save, Supporter selection, Sync actions, and `LibraryChange` errors.

### `IPH-m13` [minor] Missing discard confirmation on `New Playlist` and `Edit Playlist` sheets
- **Locations**: `iOS/Sources/Library/PlaylistsView.swift:144-174, 389-418`
- **User impact / craft issue**: Unlike `SmartPlaylistEditorView` and `MobileAlbumNoteEditorSheet`, tapping Cancel or swiping down silently discards typed playlist names and descriptions.
- **Concrete code-level fix**: Track `hasEdits`, guard Cancel with a `"Discard your playlist changes?"` dialog, and apply `.interactiveDismissDisabled(hasEdits || isWorking)`.

### `IPH-m14` [minor] `MobileLibraryView` empty state promises `"load sample music"` without a button; `SongsListView` enables `"Select"` when empty and lacks active-filter UI
- **Locations**: `iOS/Sources/Library/MobileLibraryView.swift:55-74`, `iOS/Sources/Library/SongsListView.swift:125-133, 180-227`
- **User impact / craft issue**: `MobileLibraryView` copy mentions sample music (`:55`) but omits the `"Try sample music"` button (`:61-72`). `SongsListView` leaves `"Select"` enabled when `items.isEmpty` (`:221`), and active `Loved`/`Lossless` filters have no filled-icon indicator or `"Show All Songs"` recovery button in the empty state.
- **Concrete code-level fix**: Add `"Try sample music"` to `MobileLibraryView:60-73`; disable `"Select"` when `items.isEmpty && !isSelecting`; show `line.3.horizontal.decrease.circle.fill` when `filterOption != .all` plus a `"Show All Songs"` button inside `ContentUnavailableView`.

### `IPH-m15` [minor] Main-thread smart playlist evaluation and album re-sorting inside `body`, plus redundant reloads on empty tab switches
- **Locations**: `MobileHomeView.swift:64-68, 371, 526`, `MobileLibraryView.swift:117-121`, `PlaylistsView.swift:46, 461`, `AlbumsGridView.swift:77-117`
- **User impact / craft issue**: `store.tracks(for: smartPlaylist)` evaluates smart playlists synchronously on the main thread inside `body` on every store change (including `nowPlayingTrackID`), and `AlbumsGridView.filteredAlbums` re-sorts all albums on every playback update. On an empty library, `.task` reloads SQLite every time the user switches between Home and Library.
- **Concrete code-level fix**: Precompute `[UUID: [Track]]` smart playlist matches off the main thread during `MobileLibraryStore.reload()`; cache `filteredAlbums` via `.task(id:)` in `AlbumsGridView`; guard `.task` initial loads with `!store.hasCompletedInitialLoad && !store.isLoading`.

### `IPH-m16` [minor] `SongsListView` album sort splits disc-suffixed albums and interleaves same-titled albums; numeric/date sorts lack tie-breakers
- **Locations**: `iOS/Sources/Library/SongsListView.swift:70-82`
- **User impact / craft issue**: Sorting by `Album` compares raw `lhs.album` without stripping disc suffixes or grouping by `albumArtist`, interleaving same-named albums by different artists. `Recently Added`, `Most Played`, `Rating`, and `Duration` lack deterministic secondary tie-breakers.
- **Concrete code-level fix**: Sort `.album` by stripped base title, resolved `albumArtist`, disc number, track number, and `displayTitle`; add `displayTitle` then `id.uuidString` as tie-breakers for numeric/date sorts.

### `IPH-m17` [minor] Inconsistent track row capabilities across Playlist, Genre/Composer, Folder, and Artist detail screens
- **Locations**: `PlaylistsView.swift:303-335, 503-535`, `GenresAndComposersView.swift:175-199`, `FoldersBrowserView.swift:121-154`, `ArtistsListView.swift:335-356`
- **User impact / craft issue**: Song rows in Manual Playlists, Smart Playlists, Genres/Composers, and Folders lack playing-track highlights, `...` buttons, and context menus (no Play Next, Add to Queue, Add to Playlist, Love, Rate, or Edit Tags). Artist Detail song rows omit `Add to Playlist`, `Rate`, and `Remove from Device`.
- **Concrete code-level fix**: Extract a shared `MobileTrackRow` and `MobileTrackActionsMenu` (with playing highlight, `palette.accentColor`, 44x44pt `...` menu, and `.contextMenu`) and adopt it across all five screens.

### `IPH-m18` [minor] `MobileTagEditorSheet` guardrails, wording, VoiceOver, keyboard dismissal, and AX layout gaps
- **Locations**: `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:140-182, 240-250, 262-304, 341-351, 361-396, 410-418`
- **User impact / craft issue**:
  1. Missing `.interactiveDismissDisabled(hasUnsavedChanges)` and Cancel discard confirmation.
  2. `errorMessage` renders at the bottom of the scrollable `Form` (`:341-347`), off-screen when editing top fields or artwork.
  3. `Remove Artwork` stays visible after `removeArtwork = true` (`:240`), and `loadPickedPhoto` never resets `selectedPhotoItem = nil` (`:410-418`).
  4. `Part of a Compilation` still displays `"Multiple values"` (`:299`) while all other fields use `"Mixed"` (`:361, 384`).
  5. Both `trackTotal` and `discTotal` use `.accessibilityLabel("Total")` (`:275, 285, 395`).
  6. `.numberPad` fields (`Year`, `Track`, `Disc`) have no keyboard `"Done"` toolbar button, and fixed `minWidth: 96` horizontal labels squash fields at AX3-AX5.
- **Concrete code-level fix**: Add discard confirmation + `.interactiveDismissDisabled(hasUnsavedChanges)`; promote `errorMessage` to a top banner or `.alert`; hide `Remove Artwork` when `removeArtwork == true` (offering `"Restore Original Artwork"`); reset `selectedPhotoItem = nil` in `defer`; change `"Multiple values"` to `"Mixed"`; use distinct `"Track number"`, `"Total tracks"`, `"Disc number"`, `"Total discs"` accessibility labels; add a keyboard `"Done"` toolbar and stack rows vertically when `dynamicTypeSize.isAccessibilitySize`.

### `IPH-m19` [minor] Light-mode/semantic WCAG AA contrast failures, `Studio Mono` blue native chrome, and divergent Supporter accent tables
- **Locations**: `MobileDesignTokens.swift:293-325, 419-469, 580, 604`, `SupporterStoreManager.swift:39-54`, `MobilePlaybackSettingsView.swift:274-276`, `MacSyncDetailView.swift:219, 400-401`, `MacSyncPairingSheet.swift:206`, `SupporterView.swift:136, 166-173`, `MobileAppearanceSettingsView.swift:116, 335-351`
- **User impact / craft issue**: `Sepia Tape + Vermilion` drops to `4.28:1`; `MobilePlaybackSettingsView:276` uses `palette.tertiaryInk` for readable text (`1.73:1` to `4.31:1` across 5 themes); raw `.green` (`2.22:1`), `.orange` (`2.20:1`), and `.red` (`3.55:1`) fail AA in Light Mode; `Studio Mono + System` leaves `accentTint = nil`, rendering toggles/sliders/tabs system blue; `MobileCosmeticColors` duplicates Supporter RGBs with different values (`Amber` drops to `4.37:1` on Sepia Tape) and different swatch rendering than Appearance.
- **Concrete code-level fix**: Darken light `vermilion` to `(182, 58, 10)` (`4.87:1` on Sepia Tape); raise light `tertiaryInk` alpha to `0.66` and use `palette.secondaryInk` for readable footnotes; resolve `Studio Mono + System` `accentTint` to `Color(uiColor: .label)` with an adaptive high-contrast button fill; replace raw `.green`/`.orange`/`.red` with WCAG AA palette tokens; delegate `MobileCosmeticColors.color(for:)` directly to `MobileDesignTokens.accentColor(for:)` and share one swatch view.

### `IPH-m20` [minor] `SupporterStoreManager` hardcodes `"$14.99"` USD fallback price, leaves empty product fetches silent, and `SupporterView` allows purchase/restore races
- **Locations**: `iOS/Sources/Store/SupporterStoreManager.swift:314-316, 356-368, 390-453`, `iOS/Sources/Store/SupporterView.swift:100-137`
- **User impact / craft issue**: `displayPrice` (`:315`) falls back to `"$14.99"` USD in non-US locales if StoreKit fails or is still loading; an empty `Product.products(for:)` response leaves no error or retry control; `Become a Supporter` isn't disabled during `isLoadingProduct || isRestoring` and `Restore Purchases` isn't disabled during `isPurchasing`; stale status/error messages persist across sheet visits without VoiceOver announcements.
- **Concrete code-level fix**: Omit hardcoded currency price until `product != nil` (show spinner while loading or `"Unavailable"` + `"Retry"` on failure); disable both buttons during `isPurchasing || isRestoring || isLoadingProduct`; clear transient messages on `.onAppear` and announce outcomes via `UIAccessibility.post`.

### `IPH-m21` [minor] `MobileAppearanceSettingsView` and `SupporterView` diverge in section order, headers, hints, and `"Graphite Dark"` VoiceOver label
- **Locations**: `MobileAppearanceSettingsView.swift:38-45, 157, 177, 271-273, 316-318, 328-330`, `SupporterView.swift:34-40, 194, 260, 313`
- **User impact / craft issue**: Appearance orders `Now Playing Style` then `App Icon` (header `"Accent Color"`), while Supporter orders `App Icon` then `Now Playing Style` (header `"Accents"`). Both display `"Graphite Dark"`, yet `MobileAppearanceSettingsView.swift:177` labels it `"Graphite theme"` in VoiceOver/Voice Control, and Now Playing Style and App Icon rows omit `.accessibilityHint`.
- **Concrete code-level fix**: Unify section order and headers (ideally sharing one cosmetics section builder), align the VoiceOver label to `"Graphite Dark theme"`, and add `.accessibilityHint` to Now Playing Style and App Icon rows.

### `IPH-m22` [minor] `MobileSettingsView` strips press highlight on custom sheet rows with misleading push chevrons, leaves `"Sync with Mac Now"` enabled mid-sync, hides extra paired Macs, and never receives `storageUsage`
- **Locations**: `MobileSettingsView.swift:255-312, 340-427, 453-494`, `SonoKeepMobileApp.swift:430-450`
- **User impact / craft issue**: Five modal-presenting rows use `.buttonStyle(.plain)` + manual `chevron.right`, killing native tap highlights while implying horizontal push navigation. `"Sync with Mac Now"` stays tappable during `.syncing`. Only `pairedPeers.first` is shown when multiple Macs are paired. `SonoKeepMobileApp` never passes `storageUsage:` into `MobileSettingsState`, so the trailing storage total on `"Storage & Privacy"` never appears.
- **Concrete code-level fix**: Remove `.buttonStyle(.plain)` on `Form` action buttons and remove fake push chevrons on sheet-opening actions; disable `"Sync with Mac Now"` while syncing; show `"+\(count - 1)"` for multiple paired Macs; measure and pass `storageUsage` asynchronously when Settings opens.

### `IPH-m23` [minor] `MobilePlaybackSettingsView` combines `<44pt` scan button with static text in VoiceOver; `MobileStorageAndPrivacyView` swallows cache-clear errors and flashes `"Zero KB"`
- **Locations**: `MobilePlaybackSettingsView.swift:106-138, 153-177, 235-258`, `MobileStorageAndPrivacyView.swift:156, 190-257, 333-349`, `SonoKeepMobileApp.swift:492-495`, `MobileArtworkCache.swift:268-276`
- **User impact / craft issue**: `Scan Now`/`Stop` use `.controlSize(.small)` inside an `.accessibilityElement(children: .combine)` `HStack`, merging static text and button into one VoiceOver node; Playback and Storage rows lack AX vertical stacking. `MobileArtworkCache.clearDiskCache()` swallows filesystem errors with `try?`, so failed clears falsely show `"Artwork cache cleared."` with success haptic, and `MobileStorageAndPrivacyView` briefly renders `"Zero KB"` while loading.
- **Concrete code-level fix**: Use `.controlSize(.regular)` and combine only the left text `VStack` in `MobilePlaybackSettingsView`; switch Playback/Storage rows to `LabeledContent` or AX `VStack`; call throwing `MobileStorageUsage.clearArtworkCacheDirectory()` in `SonoKeepMobileApp.swift:492-495`; redact or show `"..."` while `isLoading && initialUsage == nil`.

### `IPH-m24` [minor] `MacSyncPairingSheet` 6-digit code input is a `1x1pt` VoiceOver target, `"Choose a Different Mac"` is `<44pt`, troubleshooting appears unannounced, and headings use mixed casing
- **Locations**: `iOS/Sources/Sync/MacSyncPairingSheet.swift:58-61, 80, 93-118, 170, 230-236, 254-305`
- **User impact / craft issue**: All 6 visible digit boxes are `.accessibilityHidden(true)`, leaving the `1x1pt` hidden `TextField` (`:261`) as the only touch/VoiceOver focus target. `"Choose a Different Mac"` (`:230-236`) is ~22pt tall. Troubleshooting appearing at 12 s is unannounced to VoiceOver, and headings mix `"Looking for your Mac"` / `"Still looking for your Mac?"` with Title Case `"How Pairing Works"` / `"Nearby Macs"`.
- **Concrete code-level fix**: Size the backing `TextField` to `.frame(maxWidth: .infinity, minHeight: 56)` with clear tint/text so its touch and VoiceOver frame spans all 6 boxes; give `"Choose a Different Mac"` `minHeight: 44`; animate troubleshooting reveal (respecting `reduceMotion`) + post a VoiceOver announcement; standardize section headers to Title Case.

### `IPH-m25` [minor] `MacSyncDetailView` uses `<44pt` `.small` buttons across 7 actions, lacks AX stacking on `Sync Now`/`Unpair`, and ignores which Mac was tapped in multi-Mac `Sync Now`
- **Locations**: `iOS/Sources/Sync/MacSyncDetailView.swift:139-168, 205-253, 282-296`
- **User impact / craft issue**: Seven action buttons use `.controlSize(.small)` (~28pt); `Sync Now` and `Unpair` (`:237-251`) do not stack at AX sizes; tapping `Sync Now` on a specific paired Mac row calls `syncManager.syncNow()` with no `peerID`, potentially syncing a different Mac.
- **Concrete code-level fix**: Switch all seven buttons to `.controlSize(.regular)` (`minHeight: 44`); use the `typeSize.isAccessibilitySize` `AnyLayout` switch on `Sync Now` / `Unpair`; pass `preferredPeerID: peer.peerID` into `syncManager.syncNow(preferredPeerID:)`.

### `IPH-m26` [minor] `MobileSyncScopeEditorView` storage preset pills are `<44pt` without `.isSelected`, and playlist count renders `"1 songs"`
- **Locations**: `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:212-220, 425`
- **User impact / craft issue**: `8 GB` to `128 GB` preset pills use `.controlSize(.small)` (~28pt) and omit `.isSelected` accessibility traits. Single-song playlists display `"1 songs"` (`:425`).
- **Concrete code-level fix**: Use `.controlSize(.regular)` (`minHeight: 44`) + `.accessibilityAddTraits(Int(spaceLimitGB) == preset ? .isSelected : [])`, and singularize `:425`.

### `IPH-m27` [minor] `ImportHubView` and `EmptyLibraryView` place progress and refusals below the fold; `WiFiBrowserTransferView` can truncate port and lacks Copy feedback
- **Locations**: `ImportHubView.swift:187-212`, `EmptyLibraryView.swift:81-105`, `WiFiBrowserTransferView.swift:22-56`
- **User impact / craft issue**: Active import progress and unsupported-format refusals render at the bottom of tall lists in muted `.secondary` ink, hidden off-screen on iPhone. In `WiFiBrowserTransferView`, `.lineLimit(2)` can clip the `:port` at AX4-AX5, `Copy Address` and `Stop` do not stack at AX sizes, and tapping Copy gives no haptic, no VoiceOver announcement, and races an uncancelled 2-second reset `Task`.
- **Concrete code-level fix**: Promote progress and refusal sections to the top of `ImportHubView` and `EmptyLibraryView` in `palette.cautionColor` / `palette.criticalColor` with VoiceOver announcements; remove `.lineLimit(2)` from the URL, stack `Copy Address` / `Stop` at AX sizes, hide decorative icons, cancel/replace the reset task, and add haptic + VoiceOver `"Address copied"`.

### `IPH-m28` [minor] Widget accents stay stuck on `.system`, drop Supporter accents, fail WCAG AA, use `<44pt` buttons, and Lock Screen circular widget blocks opening app when idle
- **Locations**: `iOS/Widgets/NowPlayingWidgets.swift:72-85, 371-383, 526-544, 599-656`, `iOS/Sources/Playback/MobilePlaybackController.swift:47, 1551`
- **User impact / craft issue**: Nothing ever writes `DefaultsKey.activeAccentRawValue`, `NowPlayingWidgets` ignores all 6 Supporter accents, and its static accent RGBs fail WCAG AA (`2.61:1` to `4.31:1`). `smallView` Play/Pause (`32pt`), `transportBar` (`34pt`), and `largeView` `quickLinkRow` (`36pt`) fall below 44pt. When idle, `accessoryCircularView` still wraps the icon in `TogglePlaybackWidgetIntent` announcing `"Play SonoKeep"` instead of opening the app.
- **Concrete code-level fix**: Persist both free and Supporter accents into App Group `UserDefaults` in `MobileLibraryStore.updateCosmetics(_:)` + reload widget timelines; replace static widget RGBs with adaptive WCAG AA colors; expand widget hit targets to 44pt; fall back to `.widgetURL(WidgetDeepLinks.nowPlaying)` with `"Open SonoKeep"` when `accessoryCircularView` has no active track.

### `IPH-m29` [minor] CarPlay offline detail dead buttons, stale Queue overwrite, full-library Loved query, wasted artwork loads, `"1 songs"` grammar, and Up Next count
- **Locations**: `iOS/Sources/CarPlay/CarPlayTemplateBuilder.swift:316-336, 449-496, 727-753, 778, 1040-1044`
- **User impact / craft issue**: Offline-only albums/artists show a dead `"Play Album · 0 songs"` row; tapping a CarPlay queue row calls `play(tracks: snapshot.queue, startingAt: idx)`, overwriting live queue changes made on iPhone; `loadLovedTracks` loads the entire SQLite library into memory; `buildArtistDetailTemplate` fetches artwork for albums later discarded by `cappedSections`; line 468 renders `"1 songs"`; CarPlay `"Up Next"` includes the current track.
- **Concrete code-level fix**: Guard `!tracks.isEmpty` in album/artist builders; jump by track ID/occurrence against the live queue; add a SQL `WHERE is_loved = 1 LIMIT ?` query; slice albums/tracks before calling `attachArtwork`; singularize line 468; separate `"Now Playing"` from `"Up Next"`.

### `IPH-m30` [minor] Copy, grammar, capitalization, Oxford comma, and quote-style inconsistencies across iPhone
- **Locations**: `MobileHomeView.swift:274` (`"1 plays on this device"`), `SongsListView.swift:427` (`"Love Song"` / `"Remove from Loved"`) vs `AlbumDetailView.swift:459` / `ArtistsListView.swift:349` / `MobileHomeView.swift:704` (`"Love"` / `"Remove Love"`), `PlaylistsView.swift:149, 187-212, 393, 420-428, 570-578`, `SmartPlaylistEditorView.swift:115-130`, `MobileSearchView.swift:100`, `ImportHubView.swift:49, 253`, `MobileSyncScopeEditorView.swift:245`, `MobileSettingsView.swift:383, 394`, `MobileAppearanceSettingsView.swift:7`, `SupporterView.swift:84`, `MacSyncDetailView.swift:84`
- **User impact / craft issue**: Visible singular grammar bug (`"1 plays on this device"`), mixed Love labels across adjacent views, mixed `"does not delete"` vs `"does not remove"`, mixed Title Case vs sentence case on sibling toggles and actions, missing Oxford commas in two Supporter strings, and mixed ASCII straight quotes vs typographic curly quotes.
- **Concrete code-level fix**: Pluralize `"1 play on this device"`; standardize Love menus to `"Love"` / `"Remove Love"`; standardize playlist delete messages, toggle/action Title Case, Oxford commas, and typographic quotes across all listed files.

---

## Polish

### `IPH-p1` [polish] Custom theme surfaces do not apply to grouped Settings, Appearance, Playback, Storage, and Supporter `Form` backgrounds
- **Locations**: `MobileSettingsView.swift:180-189`, `MobileAppearanceSettingsView.swift:38-46`, `SupporterView.swift:33-41`
- **User impact / craft issue**: Selecting `Braun Paper`, `Graphite Dark`, `Midnight OLED`, `Warm Vinyl`, `Nordic Frost`, or `Sepia Tape` leaves Settings, Appearance, and Supporter `Form` backgrounds on default iOS grouped gray, making the theme change look invisible right inside the screen where it was selected.
- **Concrete code-level fix**: Apply `.scrollContentBackground(.hidden)` + `.background(palette.groupedBackground)` and `.listRowBackground(palette.surfaceBackground)` when a non-Studio theme is active.

### `IPH-p2` [polish] Album Notes editor lacks placeholder text and semibold `Save` weight
- **Locations**: `iOS/Sources/Library/AlbumDetailView.swift:541-545, 562-566`
- **User impact / craft issue**: Empty Album Notes open to a blank box with no prompt, and `Save` omits `.fontWeight(.semibold)` used in other modal editors.
- **Concrete code-level fix**: Overlay a subtle placeholder (`"Liner notes, pressing details, memories..."`) when `noteText.isEmpty` and add `.fontWeight(.semibold)` to `Save`.

### `IPH-p3` [polish] `SongsListView` multi-select lacks `"Select All"`, live count title, and auto-exit after batch edits
- **Locations**: `iOS/Sources/Library/SongsListView.swift:221-283`
- **User impact / craft issue**: Multi-select shows no selection count in the navigation bar, offers no `"Select All"` / `"Deselect All"`, and stays in selection mode after batch tag edits or playlist additions (unlike `"Remove from Device"`).
- **Concrete code-level fix**: Show `"\(selectedTrackIDs.count) Selected"` in `.navigationTitle` while selecting, add `"Select All"` / `"Deselect All"`, and exit selection mode when `AddToPlaylistSheet` or `MobileTagEditorSheet` completes.

### `IPH-p4` [polish] Multi-disc edge case: `discNumber == 0` inflates `album.discCount` while `AlbumDetailView` collapses disc 0 into Disc 1
- **Locations**: `Sources/SonoKeepCore/Models/AlbumGrouper.swift:309, 326-328`, `iOS/Sources/Library/AlbumDetailView.swift:42-43, 105`
- **User impact / craft issue**: Mixing `discNumber = 0` and `discNumber = 1` sets `discCount = 2` while rendering a single `"Disc 1"` section with a spurious `"2 Discs"` badge.
- **Concrete code-level fix**: Normalize `discNumber <= 0` to `nil` (before falling back to `inferredDisc ?? 1`) consistently in `AlbumGrouper.swift:309-310, 326`.

### `IPH-p5` [polish] Search convenience actions: individual recent-search swipe delete, album context menus, and richer song context menus
- **Locations**: `iOS/Sources/Search/MobileSearchView.swift:71-84, 344-394`
- **User impact / craft issue**: Users can only wipe all recent searches instead of deleting one typo; album search rows have no context menu; song search rows omit `Add to Playlist`, `Love`, and `Go to Album`.
- **Concrete code-level fix**: Add `.onDelete` on individual recent searches, add Play/Shuffle/Queue context menus to `albumResultLink`, and add `Add to Playlist`, `Love`, and `Go to Album` to `songResultRow`.

### `IPH-p6` [polish] `MobileSettingsView` allocates `RelativeDateTimeFormatter()` in `body` and truncates trailing summaries at AX sizes
- **Locations**: `iOS/Sources/Settings/MobileSettingsView.swift:204-245, 407-426, 449-493, 563`
- **User impact / craft issue**: A new `RelativeDateTimeFormatter` is created on every `body` pass, and manual `HStack` value rows truncate trailing summaries (`playbackSummary`, `syncScopeSummary`, `activeAccentDisplayName`) at AX3-AX5.
- **Concrete code-level fix**: Use `lastDate.formatted(.relative(presentation: .named))` (or a `static let` formatter) and migrate value rows to `LabeledContent`.

### `IPH-p7` [polish] `ImportHubView` linked folder rows lack combined VoiceOver grouping and hide Unlink in swipe-only actions
- **Locations**: `iOS/Sources/Import/ImportHubView.swift:127-156`
- **User impact / craft issue**: VoiceOver steps through folder name, count, and `"Offline"` separately, and sighted users have no visible affordance for unlinking a folder.
- **Concrete code-level fix**: Add `.accessibilityElement(children: .combine)` on the row and expose `Rescan Folder` / `Unlink Folder` in a `.contextMenu` or trailing overflow menu.

### `IPH-p8` [polish] `EmptyLibraryView` `.buttonStyle(.plain)` removes native pressed-row highlight on onboarding choices
- **Locations**: `iOS/Sources/Import/EmptyLibraryView.swift:146`
- **User impact / craft issue**: Onboarding choice rows show zero press feedback on tap.
- **Concrete code-level fix**: Remove `.buttonStyle(.plain)` on `:146` (child text and icons already specify explicit `.foregroundStyle`).

### `IPH-p9` [polish] Widget polish: deprecated `openAppWhenRun` without iOS 26 `supportedModes`, opaque StandBy `Color.black`, and unhidden decorative icons
- **Locations**: `iOS/Widgets/SonoKeepControlWidget.swift:69`, `iOS/Widgets/NowPlayingWidgets.swift:297, 403-409, 635-646`
- **User impact / craft issue**: `OpenSonoKeepControlIntent` lacks an `@available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground }` companion; `smallView` paints `Color.black` when `!showsContainerBackground`; `quickLinkRow` icons/chevrons and artwork thumbnails aren't `.accessibilityHidden(true)`.
- **Concrete code-level fix**: Add the iOS 26 `supportedModes` property, return `Color.clear` when `!showsContainerBackground`, and hide decorative widget icons/thumbnails from VoiceOver.

### `IPH-p10` [polish] `MobileStorageAndPrivacyView` allows confirming `Clear Artwork Cache` at 0 bytes; `applyTagEdits` builds changelog JSON via string interpolation
- **Locations**: `iOS/Sources/Settings/MobileStorageAndPrivacyView.swift:244-257`, `iOS/Sources/Library/MobileLibraryStore.swift:838, 950-955`
- **User impact / craft issue**: Users can confirm clearing an already-empty `0 KB` cache. `applyTagEdits` interpolates raw strings into JSON (`:838`) and falls back to `"{}"` on encoding failure (`:950-955`).
- **Concrete code-level fix**: Disable `Clear Artwork Cache` when `!isLoading && usage.artworkCacheBytes == 0`; encode a `Codable` struct for artwork changelog metadata and propagate encoding errors via `try`.

---

## Top 10 Highest-Leverage iPhone Craft Polish Opportunities

1. **Unify Theme Contrast, Accent Tints, and Live Form Surfaces (`IPH-B1`, `IPH-m1`, `IPH-m19`, `IPH-p1`)**: Route every `.borderedProminent` CTA through `palette.accentButtonFill`, replace all remaining `Color.accentColor` sites with `palette.accentColor` / `.tint`, fix `Studio Mono + System` and `Sepia Tape + Vermilion`, and paint `palette.groupedBackground` / `palette.surfaceBackground` directly onto Appearance and Supporter `Form`s (with a compact live-preview header card). One pass turns custom themes and accents from partial tinting into unmistakable, WCAG-compliant industrial craft.
2. **Ship One Shared `MobileTrackRow` + `MobileTrackActionsMenu` + Material Toast & `MobileHaptics` System (`IPH-m12`, `IPH-m17`, `IPH-M17`)**: Standardize 44x44pt overflow menus, active-track waveform highlights, full context actions, `MobileHaptics`, and a non-blocking VoiceOver-announcing toast pill (`"Playing Next"`, `"Added to Queue"`, `"Pinned to Home"`) across Home, Albums, Artists, Songs, Playlists, Genres, Folders, and Search.
3. **Make Widgets, Control Center, and `sonokeep://` Deep Links Truly Live (`IPH-B4`, `IPH-m28`)**: Compile `AudioPlaybackIntent`s into the main app target, remove the competing foreground command parser, wire `MobileIntentRouter.onOpenDestination` into `MobileAdaptiveShellView`, and sync all 11 adaptive accents into widget snapshots. Home Screen, Lock Screen, and Control Center will immediately feel first-party.
4. **Harden the Tag & Lyrics Editor Into a Zero-Surprise Instrument (`IPH-B2`, `IPH-M6`, `IPH-M18`, `IPH-M19`, `IPH-m18`)**: Add inline numeric validation, keyboard `"Done"` toolbar, discard confirmation, top-of-sheet error banner, explicit `Plain` vs `Synced (.lrc)` lyrics handling, full-album release-type reclassification, and live Now Playing artwork/lyrics reload on save.
5. **Make Search Instant, Flicker-Free, and Rank-Accurate (`IPH-M15`, `IPH-m9`, `IPH-p5`)**: Keep prior results visible during incremental typing (zero keystroke spinner flash), normalize `Top Result` ranking across all 6 entity types, bold matched tokens in lyric/song snippets, add optional result scope chips, and allow swiping away individual recent searches.
6. **Elevate Now Playing Visual Craft Across All 4 Styles and Dynamic Type (`IPH-M9`, `IPH-m2`, `IPH-m3`)**: Remove duplicate telemetry in `Technical Console`, give `Full Bleed Artwork` true edge-to-edge presence, match top-bar `...` weight/color with `chevron.down`, use `palette` surface tokens, isolate the Sleep Timer countdown clock from root scene invalidation, and eliminate nested vertical `ScrollView`s for Lyrics at Accessibility Dynamic Type sizes.
7. **Streamline Settings, Mac Sync, and Import IA (`IPH-M23`, `IPH-M25`, `IPH-M26`, `IPH-m22`, `IPH-m27`)**: Push `MacSyncDetailView` cleanly inside Settings when paired, trim redundant Mac Sync toggles, resolve `MobileSyncScopeEditorView`'s Cancel/Back collision, consolidate `ImportHubView`'s three `.fileImporter`s into one enum-driven modifier, and promote active import progress, format refusals, and Wi-Fi server errors to the top of the screen.
8. **Make Nested Smart Playlists Effortless to Build on a 6-Inch Screen (`IPH-M10`, `IPH-M11`, `IPH-m8`)**: Show a compact breadcrumb + live match-count bar inside nested `Rule Group` screens, add an in-group `"Remove Group"` button, fix empty-group footer copy, replace raw date text with native `DatePicker`, add a numeric text field beside the `Limit Results` stepper, and give `Integrity` a real verdict picker.
9. **Add Fast Browsing Affordances for Large Audiophile Libraries (`AlbumDetailView.swift:313`, `SongsListView.swift`, `ArtistsListView.swift`)**: Make the artist name in `AlbumDetailView`'s hero a tappable `NavigationLink` to `ArtistDetailView` (with a subtle chevron), and add an A-Z index jump bar or local `.searchable` filter inside `SongsListView` and `ArtistsListView` for multi-thousand-track libraries.
10. **Deliver Bulletproof iOS 17 / 18 / 26 Mini-Player Parity (`IPH-M3`, `IPH-M4`, `IPH-M5`, `IPH-m5`)**: Enforce 44x44pt play/next hit targets with `.contentShape(Rectangle())`, match `NowPlayingView`'s exact Next-button disable predicate, fix `MobileArtworkImage` stale-frame flashes on track change, clean up iOS 26.0 idle accessory behavior, stop the audio engine on missing/refused files, and prune deleted tracks from the live queue.
