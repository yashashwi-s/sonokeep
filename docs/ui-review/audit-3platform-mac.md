# macOS SonoKeep UI/UX & Craft Audit (3-Platform Review)

- **Audit date**: 2026-12-13 (read-only code and design audit of current working tree, including all uncommitted edits)
- **Scope**: Entire macOS app (`Sources/SonoKeepApp/SonoKeepAppMain.swift` and all 51 Swift files in `Sources/SonoKeepUI/**`), cross-referenced against `Sources/SonoKeepCore` and `Sources/SonoKeepAudio`
- **Brand & Copy Compliance Verification**:
  - **Banned words** (`seamless`, `powerful`, `elevate`, `reimagined`): **0 occurrences** in user-facing UI strings.
  - **Emoji in chrome**: **0 occurrences** in user-facing UI strings (only typographic glyphs such as `★`, `✓`, `✕`, `⚠`, `♪`).
  - **Exclamation marks in UI copy**: **1 occurrence** (`"Tags !"` in `NewMusicInboxView.swift:1342`, tracked under `MAC-p1`).
  - **AI-slop aesthetics** (neon glows, decorative gradients, fake glass): **0 occurrences** (the Braun / Dieter Rams instrument aesthetic is disciplined where `SKTokens` is adopted).
  - **Android sync honesty**: Verified intact (`"Coming Soon"` across all states in `DevicesSyncHubView.swift`).

## Executive Summary & Severity Counts

The macOS app has a strong architectural spine: native AppKit `NSTableView` virtualization, an honest read-only default (`Library Only`), a genuine Braun/Rams token system (`SKTokens.swift`), and a thoughtful new searchable sidebar Settings window and local Album Notes journal. However, **30 of 51 UI files never read `@Environment(\.skPalette)`**, leaving half the app in macOS system blue and gray whenever a user picks Paper, Graphite, Studio Mono, or any curated accent. Simultaneously, **13 prominent button and popover sites apply `.tint(palette.accent)` instead of `.tint(palette.buttonTint)`**, causing white text on light pastel fills (1.14:1 to 2.68:1 contrast) across every dark theme. Beyond theming, the audit uncovered concrete data-loss and stability blockers in multi-track chip editing, non-Apple Music import merging, detached-view Undo closures, 500k selection/equality loops, an unreachable Signal Path popover, dishonest read-only LAN multi-room checkboxes, and Settings keyboard/search regressions.

| Severity | Count | Focus Areas |
| :--- | ---: | :--- |
| **Blocker (`MAC-B`)** | 9 | Dark-mode illegible buttons & Studio Mono blue tint, 500k MainActor freezes, multi-value tag wipe, Import Wizard track duplication, detached-view Undo crash, invisible Magma loading text, fake LAN multi-room controls, Settings Cmd+F/arrow/jump regressions, orphaned Signal Path popover |
| **Major (`MAC-M`)** | 24 | 30-file `SKTokens`/`Color.accentColor` bypass, unthemed auxiliary windows, Settings data-safety & unsaved sliders, 14 undocumented Help shortcuts, Waveform/EQ/Queue/Insights/Radio/Booklet/Spectrogram UX & VO gaps, 500k virtualized column/Cmd-L/FilterBar/Sidebar desyncs, multi-value inline genre corruption, no-op Command Palette stubs, unconfirmed Workbench deletes/moves, Album Notes edge cases, missing cancel/progress on long ops, sheet clipping, VoiceOver traps |
| **Minor (`MAC-m`)** | 15 | Settings search keywords & toast jitter, Settings `skTextSize` & mono badges, browser context menus & empty states, low-contrast stars/histograms, transport/popover sizing, DSD rate formatting, Insights/YearInReview VO polish, mixed-value inspector indicators, unconfirmed Last.fm/CUE overwrites, developer jargon & raw error leaks, sandbox home path & main-thread artwork decode |
| **Polish (`MAC-p`)** | 9 | Punctuation/ellipsis/shortcut glyph consistency, corner-radius drift vs `SKTokens`, 14 singular/plural bugs, minor copy/VO labels, narrow-width filter/matrix overflow, tab overflow & Active badge hierarchy, zero-count contrast, Devices card padding, duplicate Auto-DJ controls |
| **Total** | **57** | Consolidated, deduplicated findings across the full macOS app |

---

## Theme x Accent x Appearance Matrix (WCAG & Token Audit)

Verified against `Sources/SonoKeepUI/Chrome/SKTokens.swift` across all 4 themes (`Studio`, `Paper`, `Graphite`, `Studio Mono`) x 5 accents (`System`, `Vermilion`, `Slate Blue`, `Forest`, `Graphite`) in Light and Dark appearances:

| Combination / Surface Check | Expected Behavior | Current Reality | Finding |
| :--- | :--- | :--- | :--- |
| **Dark themes + `.borderedProminent` / hover Play** (`Graphite`, Dark `Studio`, Dark `Studio Mono` x all 5 accents) | White text on `buttonFillColor` (>= 4.66:1) | 13 sites use `palette.accent` (bright fg ink): Vermilion 2.68:1, Slate Blue 2.31:1, Forest 2.13:1, Graphite 1.76:1, Studio Mono System 1.14:1 | `MAC-B1` |
| **Studio Mono + System accent** (Light & Dark) | Pure monochrome buttons, toggles, switches, badges | `buttonFillColor` returns `Color.accentColor` and `buttonTint` returns `nil` (`SKTokens.swift:238-251`), rendering macOS System Blue prominent buttons and toggles | `MAC-B1` |
| **Studio Mono + Graphite accent** (Settings sidebar) | Monochrome or unified tone | `SettingsNavigation.swift:66` only checks `.studioMono && .system`, reverting to 7 rainbow category icons for `.studioMono + .graphite` | `MAC-m2` |
| **Paper / Graphite / Studio Mono + any curated accent** across 30 views | Warm ivory / matte graphite / mono surfaces + chosen accent | 30 views omit `@Environment(\.skPalette)`, hardcoding `Color.accentColor` (system blue), `Color.red` (3.46:1 on Paper), and `.windowBackgroundColor`/`.controlBackgroundColor`/`.textBackgroundColor` | `MAC-M1` |
| **Paper `tertiaryInk`** (`#1C1B19` at 0.60 alpha on `#F6F4EE` bg / `#FDFCF9` surface) | >= 4.5:1 WCAG AA | Measures **4.38:1** on `#F6F4EE` and **4.49:1** on `#FDFCF9` (bumping alpha to 0.62 reaches 4.65:1 / 4.78:1) | `MAC-M1` |
| **Studio `surface` vs `surfaceNSColor`** | Matching SwiftUI and AppKit table surface | `SKTokens.swift:384` uses `.textBackgroundColor` while `SKTokens.swift:537` uses `.controlBackgroundColor` | `MAC-M1` |
| **Auxiliary Windows** (Help, Menu Bar Mini Player, Floating Mini Player, Digital Booklet, standalone Settings) | Match active theme, accent, and `NSWindow.appearance` | Help & Mini Players ignore `skPalette` entirely; Booklet drops `accent:` and `window.appearance`; Settings alone skips `syncAppAppearance` | `MAC-M2` |

---

## Blockers (`MAC-B1` to `MAC-B9`)

### MAC-B1. Dark-mode prominent buttons, popovers, and hover play circles use `palette.accent` instead of `palette.buttonTint` / `palette.buttonFillColor`, and `Studio Mono + System` falls back to System Blue
- **Severity**: blocker
- **Locations**:
  - `Sources/SonoKeepUI/Chrome/SKTokens.swift:225-251` (`buttonFillNSColor`, `buttonFillColor`, `buttonTint`)
  - `Sources/SonoKeepUI/Radio/SonicRadioView.swift:590-591` (`Button("Play Station")`)
  - `Sources/SonoKeepUI/Insights/YearInReviewView.swift:305-306` (`Button("Export Card…")`), `1476-1477` (`Button("Save PNG...")`)
  - `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift:1553-1554` (`File into Library` button)
  - `Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:506-507` (`Move N files to Trash` button)
  - `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:831-832`, `1165-1166`, `1748-1749`, `2296-2297` (`Pair iPhone or iPad`, `Sync Now`, `Choose Drive or Folder…`, `Pair New iPhone or iPad`)
  - `Sources/SonoKeepUI/Player/TransportBarView.swift:392`, `419` (Audio Output and EQ popovers)
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:1616` (`AudioDevicePickerView` container)
  - `Sources/SonoKeepUI/Browser/AlbumGridView.swift:971-977` (album hover Play circle)
- **User impact**: On every dark surface (Graphite, Dark Studio, Dark Studio Mono), `palette.accent` is a lightened foreground ink, so white button text and glyphs fail WCAG AA across all 5 accents (Vermilion 2.68:1, Slate Blue 2.31:1, Forest 2.13:1, Graphite 1.76:1, Studio Mono System 1.14:1 invisible white-on-white). Separately, `Studio Mono + System` returns `Color.accentColor` / `nil` for `buttonFillColor` and `buttonTint`, causing every prominent button and switch in the monochrome theme to flash macOS System Blue.
- **Concrete fix**:
  1. In `Sources/SonoKeepUI/Chrome/SKTokens.swift:225-251`, handle `preset == .studioMono && accentColor == .system` with white-text-safe monochrome fills (`#262626` light / `#525252` dark, both >= 7.7:1 with white text):
```swift
public var buttonFillNSColor: NSColor {
    if preset == .studioMono && accentColor == .system {
        return SKTokens.dynamicNSColor(
            light: NSColor(srgbRed: 38.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0),
            dark: NSColor(srgbRed: 82.0 / 255.0, green: 82.0 / 255.0, blue: 82.0 / 255.0, alpha: 1.0)
        )
    }
    switch preset {
    case .braunPaper: return SKTokens.accentFillLightNSColor(for: accentColor)
    case .braunGraphite: return SKTokens.accentFillDarkNSColor(for: accentColor)
    case .studio, .studioMono: return SKTokens.adaptiveAccentFillNSColor(for: accentColor)
    }
}

public var buttonFillColor: Color {
    (accentColor == .system && preset != .studioMono) ? Color.accentColor : Color(nsColor: buttonFillNSColor)
}

public var buttonTint: Color? {
    (accentColor == .system && preset != .studioMono) ? nil : buttonFillColor
}
```
  2. Replace `.tint(palette.accent)` with `.tint(palette.buttonTint)` at all 12 button/container sites above.
  3. In `Sources/SonoKeepUI/Browser/AlbumGridView.swift:971-977`, use `palette.buttonFillColor` (and inverted `palette.ink` / `palette.surface` for `studioMono + .system`):
```swift
let useMonoInverted = (palette.preset == .studioMono && palette.accentColor == .system)
Image(systemName: "play.fill")
    .font(.system(size: 11, weight: .semibold))
    .foregroundStyle(useMonoInverted ? palette.surface : Color.white)
    .frame(width: 26, height: 26)
    .background(useMonoInverted ? palette.ink : palette.buttonFillColor, in: Circle())
```

### MAC-B2. 500k main-thread freezes on `Cmd+A` / Shift-selection and O(N) custom-track array equality on every click
- **Severity**: blocker
- **Locations**:
  - `Sources/SonoKeepUI/Browser/TrackTableView.swift:2562-2571`
  - `Sources/SonoKeepUI/Chrome/MainWindowView.swift:482` (backed by `Sources/SonoKeepUI/State/AppState.swift:2745-2780`)
  - `Sources/SonoKeepUI/Browser/TrackTableView.swift:1714, 1731-1756` (called by `ArtistsAndGenresView.swift:138, 492`, `FolderTreeView.swift:214`, `YearsAndFormatsView.swift:183, 624`)
- **User impact**: Pressing `Cmd+A` or Shift-selecting across a 500k virtualized table runs an unbounded 500,000-iteration loop on `@MainActor` without breaking on the first uncached row. Once resolved, `MainWindowView.navigationSubtitleText` evaluates `appState.selectedTracks.count` on every SwiftUI update, sorting 500k UUID strings on the main thread while still returning `0` because `tracksByID` is empty. Independently, views passing `TrackTableView(tracks: ...)` run field-by-field `newTracks != self.tracks` across full-library arrays on every row click, play toggle, or toast.
- **Concrete fix**:
```swift
// TrackTableView.swift (replace lines 2562-2571):
let maxInlineCacheScan = store.pageSize * 8
var ids = Set<UUID>()
var hasUncachedRows = selectedIndexes.count > maxInlineCacheScan
if !hasUncachedRows {
    ids.reserveCapacity(selectedIndexes.count)
    for row in selectedIndexes {
        if let summary = store.cachedRow(at: row, sort: capturedSort, query: capturedQuery, sourceID: capturedSource) {
            ids.insert(summary.id)
        } else {
            hasUncachedRows = true
            break
        }
    }
}

// MainWindowView.swift (replace line 482):
let selectedCount = appState.selectedTrackIDs.count
```
Add a monotonic `customTracksRevision: Int?` parameter to `TrackTableView` / `AppKitTrackTableRepresentable` so custom-track updates check `customRevision != lastTracksRevision || newTracks.count != lastTracksCount` instead of `newTracks != self.tracks`, and pass `TrackTableView()` (virtualized) in `YearsAndDecadesView` and `FormatsAndHiResView` when no facet filter is active.

### MAC-B3. Multi-value chip editing on mixed multi-track selections silently destroys unshared tags
- **Severity**: blocker
- **Location**: `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:1047-1057`, `1122-1128`, `1279-1309`
- **User impact**: When multiple tracks with differing artists, genres, moods, composers, conductors, or performers are selected, `MultiValueChipEditor` shows only their common intersection and commits `.replace(values)`. Adding one genre (e.g. `"Live"`) or deleting one shared chip wipes every track-specific genre or artist across all selected tracks, contradicting the Inspector promise `"Mixed fields preserved unless edited."`
- **Concrete fix**: Track delta additions/removals for mixed multi-value fields and emit `MultiValueOperation.add` / `.remove` (already supported by `BatchTagChange`) unless the user explicitly triggers `"Replace all"`:
```swift
@State private var addedMultiValues: [String: [String]] = [:]
@State private var removedMultiValues: [String: [String]] = [:]
@State private var replacedMultiFields: Set<String> = []

func multiOp(_ key: String, current: [String]) -> MultiValueOperation {
    if !mixedFields.contains(key) || replacedMultiFields.contains(key) {
        return .replace(current)
    }
    if let added = addedMultiValues[key], !added.isEmpty { return .add(added) }
    if let removed = removedMultiValues[key], !removed.isEmpty { return .remove(removed) }
    return .replace(current)
}
```
In `MultiValueChipEditor`, show `"Shared across N tracks"` and distinct `"Add to all"` vs `"Replace all"` controls whenever `isMixed` is true.

### MAC-B4. Non-Apple Music imports in `ImportWizardSheet` duplicate existing tracks and ignore merge/artwork protections
- **Severity**: blocker
- **Location**: `Sources/SonoKeepUI/Workbench/ImportWizardSheet.swift:1154-1172` (cross-checked against `Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:89-100`)
- **User impact**: Applying an import from MusicBee, foobar2000, or Swinsian 3 upserts raw `summary.incomingTracks` with fresh UUIDs (`ON CONFLICT(id)`), creating duplicate rows for tracks already in SonoKeep, ignoring `sonoKeepTagsTakePriority` and `playCountMergeMode`, skipping `manualPlaylists`/`smartPlaylists`/`playlistFolders` reloads on `AppState`, and falsely reporting `"Manual artwork was preserved."`
- **Concrete fix**: Merge `summary.incomingTracks` against existing tracks keyed by `CanonicalPath.key(filePath)`, preserving existing track UUIDs and manual artwork hashes while applying `playCountMergeMode` and `sonoKeepTagsTakePriority`, remap incoming playlist `trackIDs` through the path-matched UUID map, and reload playlists and folders on `appState` before `reloadTracksFromDatabase()`.

### MAC-B5. Cross-view `UndoManager` closures read `@EnvironmentObject` on detached SwiftUI View structs
- **Severity**: blocker
- **Locations**: `Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:1045-1050` and `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift:1904-1909`
- **User impact**: Both views register `undoManager?.registerUndo(withTarget: sessionStore)` calling `await self.undoLastTrashBatch()` / `await self.undoLastFiling()`. If the user moves to another destination (such as Albums or All Tracks) and presses `Cmd+Z`, accessing `@EnvironmentObject var appState` on the unmounted SwiftUI View struct can trigger a fatal runtime trap instead of restoring trashed or filed files.
- **Concrete fix**: Move `undoLastTrashBatch(appState:)` onto `DuplicateUndoSessionStore` and `undoLastFiling(appState:)` onto `InboxSessionStore`, capturing `appState` directly:
```swift
let capturedAppState = appState
undoManager?.registerUndo(withTarget: sessionStore) { target in
    Task { @MainActor in
        await target.undoLastTrashBatch(appState: capturedAppState)
    }
}
```

### MAC-B6. Spectrogram loading text is invisible on Magma canvas, and overlay pills fail contrast on cross-polarity themes
- **Severity**: blocker
- **Location**: `Sources/SonoKeepUI/Inspector/SpectrogramSheetView.swift:436, 441, 600-604`
- **User impact**: When the dark `Magma` canvas (`Color.black.opacity(0.92)`) is active, `"Rendering spectrogram…"` renders in dark `grayscaleCanvasInk.opacity(0.76)` (`#1C1C1A`, 1.06:1 contrast, invisible). Error text (line 441) and `.lossy16k`/`.lossy195k`/`.detectedCutoff` pills (lines 600-604) read app-appearance `SKTokens.criticalColor` and `palette.accent` instead of matching `spectrogramPalette`, producing 1.66:1 to 2.52:1 contrast when Graphite (dark) displays default Grayscale Ink (light pills) or Paper (light) displays Magma (dark pills).
- **Concrete fix**: Resolve all canvas-overlaid loading, error, critical, and accent colors strictly from `spectrogramPalette == .grayscaleInk`:
```swift
// Line 436:
.foregroundStyle(
    spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk.opacity(0.76) : Color.white.opacity(0.82)
)
// Lines 441 & 600-604:
let canvasCritical = Color(nsColor: spectrogramPalette == .grayscaleInk ? SKTokens.criticalColorLightNS : SKTokens.criticalColorDarkNS)
let canvasAccent: Color = palette.accentColor == .system
    ? (spectrogramPalette == .grayscaleInk ? grayscaleCanvasInk : Color.white)
    : Color(nsColor: spectrogramPalette == .grayscaleInk
        ? SKTokens.accentLightNSColor(for: palette.accentColor)
        : SKTokens.accentDarkNSColor(for: palette.accentColor))
```

### MAC-B7. `AudioOutputPopoverView` renders fake multi-room checkboxes and dead volume sliders for unroutable LAN renderers
- **Severity**: blocker
- **Location**: `Sources/SonoKeepUI/Player/AirPlayAndVolumeControls.swift:748-821`
- **User impact**: Discovered UPnP/DLNA, OpenHome, Google Cast, and unmounted AirPlay renderers (`matchedCoreAudio == nil`) show interactive checkboxes that reveal a volume slider, but toggling them or dragging the slider only mutates local `@State` with zero effect on audio output or volume. Even for mounted AirPlay devices, unchecking does nothing and selecting multiple checkboxes does not create a multi-room group.
- **Concrete fix**: Match `AudioDevicePickerView.swift:242-266`: render mounted CoreAudio AirPlay devices as single-select buttons (without multi-room checkboxes), and render unmounted AirPlay / UPnP / Cast renderers as honest non-interactive status rows labeled `"Use System Picker"` or `"Detected (read-only)"`.

### MAC-B8. Settings Window `Cmd+F` hijacks main browser window, empty-search Down Arrow drops focus, and search jump fails on Sources with zero highlight
- **Severity**: blocker
- **Locations**:
  - `Sources/SonoKeepApp/SonoKeepAppMain.swift:692-703` (`Find…` `Cmd+F`)
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:35-45, 73-88, 139-140, 238-267, 1175-1185`
- **User impact**: (1) Pressing `Cmd+F` inside Settings calls `appDelegate.openOrFrontBrowserWindow()` and yanks the main library window in front of Settings instead of focusing Settings Search. (2) When Settings search is empty and the search field is focused, pressing Down Arrow calls `choose(matches[next])`, which sets `searching = false` (`PreferencesView.swift:78`), immediately dropping focus so a second Down Arrow does nothing. (3) Jumping from Search to any section inside `Sources` (`"Source"`, `"Organization & Watching"`, `"Scan Filters"`) races `.task(id: jump?.id)` against `SourcesSettingsPane.onAppear` hydrating `draftSource`, so `proxy.scrollTo` silently no-ops (and when no sources exist, jumps to an empty screen). (4) Jumped sections have no transient visual highlight and scroll flush to `y = 0` against the titlebar.
- **Concrete fix**:
  1. In `SonoKeepAppMain.swift:692-703`, check if `NSApp.keyWindow` is the Settings window (`window.identifier?.rawValue.contains("Settings") == true` or non-browser Settings host) and post `audio.sonokeep.focusSettingsSearch` instead of fronting the browser window.
  2. In `PreferencesView.swift:73-88`, separate `selectPane(_ pane: SettingsPane)` (which preserves sidebar focus when stepping with arrows) from `choose(_ result: SettingsSearchResult)` (invoked on click or Return when searching).
  3. Initialize `selectedSourceID` and `draftSource` synchronously from `appState.sources.first` in `SourcesSettingsPane` (or trigger scroll from a `.task(id: jump?.id)` inside `SourcesSettingsPane` after `draftSource != nil`), pass `highlightedSection: String?` into `SettingsSectionCard` to briefly pulse a `1.5pt palette.accent` border + `palette.accentSoftFill` tint for 1.2s (respecting `accessibilityReduceMotion`), and attach `.id(title)` to the `SettingsSectionCard` outer container with `.scrollMargins` / top padding.

### MAC-B9. Signal Path inspector is unreachable from the transport bar despite tooltip and indicator dot advertising it
- **Severity**: blocker
- **Location**: `Sources/SonoKeepUI/Player/TransportBarView.swift:364-394, 461-476, 600-606`
- **User impact**: The Output button displays the live signal quality dot and tooltip `"Output: <device> · Signal Path: <status>"`, and `SonoKeepHelpView.swift:338` instructs users to `"Click the format badge or Output button to inspect every active processing stage."` Yet clicking the Output button opens `AudioOutputPopoverView()` while `SignalPathPopoverView(embedded: true)` sits orphaned in dead `mergedOutputPopover` (line 461). Users have no UI path anywhere in the Mac app to open the Signal Path inspector.
- **Concrete fix**: Embed `SignalPathPopoverView(embedded: true)` at the top of `AudioOutputPopoverView`'s `ScrollView` (`AirPlayAndVolumeControls.swift:372`) with `skPalette` and `skTextSize`, and delete dead `mergedOutputPopover` (`TransportBarView.swift:461-476`) plus unused `volumeIconName`/`volumeTooltipText` (`729-745`).

---

## Majors (`MAC-M1` to `MAC-M24`)

### MAC-M1. Thirty UI files bypass `SKTokens`, leaking System Blue, low-contrast `Color.red`, and system-gray surfaces into Paper, Graphite, Studio Mono, and all curated accents
- **Severity**: major
- **Locations**:
  - **Browser**: `AlbumGridView.swift:422, 1306, 1339, 1357, 1388`; `ArtistsAndGenresView.swift:79-83, 240, 438-441, 575, 719-781`; `ClassicalBrowserView.swift:8, 115-118, 160, 191-209, 239, 319-390`; `FolderTreeView.swift:94-97, 211`; `YearsAndFormatsView.swift:123, 146-153, 171-180, 218-226, 519, 621, 662-670`
  - **Chrome & Help**: `CommandPaletteView.swift:42, 174-175, 235, 257`; `FilterBar.swift:85`; `LibraryEmptyStateView.swift:42, 47-50`; `SonoKeepHelpView.swift:182-368`
  - **Player & Playlists**: `WaveformSeekbarView.swift:103, 158-272` (entire waveform, playhead, A-B loop, and knob stay System Blue!); `EQAndDSPView.swift:169, 986, 1070-1132`; `AudioDevicePickerView.swift:175, 203, 211, 277, 297, 308`; `SignalPathPopoverView.swift:213`; `AutoDJAndQueueView.swift:141, 213-266, 590, 703, 729, 748`; `SmartPlaylistEditorSheet.swift:481-495`
  - **Workbench & Inspector**: `WorkbenchSharedComponents.swift:99, 379-420, 530-578, 639-706`; `TagWorkbenchView.swift:164, 243-286, 354-366, 613-776, 1719`; `ImportExportView.swift:193, 549-874, 969`; `LibraryHealthView.swift:67, 92, 163, 198-594`; `DuplicateFinderView.swift:101, 203, 294-365`; `AutoTagWizardView.swift:126, 306-513`; `GenreCleanupView.swift:83, 186-376`; `CueAndConverterView.swift:122, 369-529`; `VirtualTagsEditorView.swift:141, 217-250, 345`; `CoverMatchPreviewSheet.swift:56, 157-315`; `InspectorDrawerView.swift:2632, 3001-3011`
  - **System `SKTokens.criticalColor` instead of `palette.criticalTextColor`** (follows OS polarity instead of fixed Paper/Graphite): `MainWindowView.swift:167`; `OnboardingSheetView.swift:199`; `DevicesSyncHubView.swift:1120, 1125, 1242, 1665, 1674, 2334, 2362, 2489, 3021, 3030`; `NewMusicInboxView.swift:473, 481, 503, 506, 569`; `RipVerificationTabView.swift:433, 467, 470`; `DuplicateQualityMatrixView.swift:858`
  - **Token mismatches in `SKTokens.swift`**: Line `384` (`surfaceNSColor` = `.textBackgroundColor`) disagrees with line `537` (`surface` = `.controlBackgroundColor`); Paper `tertiaryInk` at line `513` (`0.60` alpha) measures 4.38:1 on `#F6F4EE` and 4.49:1 on `#FDFCF9` (narrowly below WCAG AA 4.5:1); `cautionTextColor` at line `456` checks only `[.darkAqua, .aqua]` instead of `SKTokens.isDarkAppearance(appearance)`.
- **User impact**: Switching to Vermilion, Slate Blue, Forest, Graphite, Paper, Graphite Dark, or Studio Mono leaves the transport waveform, EQ faders, Command Palette, Filter Bar, Help window, 5 browser views, and 10 Workbench screens stuck in macOS System Blue and gray. Raw `Color.red` measures only 3.46:1 on Braun Paper (`#FDFCF9`), failing WCAG AA text contrast.
- **Concrete fix**: Inject `@Environment(\.skPalette)` (and `@Environment(\.skTextSize)` where missing) across all 30 views; replace `Color.accentColor` with `palette.accent` / `palette.accentText` (or `palette.buttonFillColor` for solid pill fills), `Color.red` and `SKTokens.criticalColor` with `palette.criticalTextColor`, system NSColor backgrounds/hairlines with `palette.background` / `palette.surface` / `palette.hairline`, and AppKit master `List` selections with `.listRowBackground(isSelected ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground) : nil)` for non-Studio-System themes. In `SKTokens.swift`, align `.studio` `surfaceNSColor` with `surface`, bump Paper `tertiaryInk` alpha from `0.60` to `0.62` (4.65:1 on bg / 4.78:1 on surface), and reuse `SKTokens.isDarkAppearance(appearance)` at line `456`.

### MAC-M2. Auxiliary windows and popovers drop theme, accent, and `NSWindow.appearance` synchronization
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepApp/SonoKeepAppMain.swift:513-525` (`Window("SonoKeep Help")`), `535-557` (`SettingsSceneHostView`)
  - `Sources/SonoKeepUI/Player/MenuBarMiniPlayerView.swift:250-302, 451-468, 613-621` (`MenuBarMiniPlayerController`, `FloatingMiniPlayerController`)
  - `Sources/SonoKeepUI/Booklet/DigitalBookletWindow.swift:509-518, 713-734, 757-773, 817-826, 874`
  - `Sources/SonoKeepUI/Radio/SonicRadioView.swift:273-275, 408-410`
  - `Sources/SonoKeepUI/Insights/YearInReviewView.swift:252-259`
- **User impact**: Opening Help, Menu Bar Mini Player, Floating Mini Player, Digital Booklet, Radio popovers, or the Year in Review Export sheet renders in the wrong theme/accent/light-dark appearance. `DigitalBookletWindowController` omits `accent:` and `increaseContrast:`, hardcodes stale canvas RGBs instead of `palette.backgroundNSColor`, and spins `ProgressView` indefinitely if `NSImage(contentsOf:)` returns `nil`. Changing theme in Settings when no main browser window is open never updates `NSApp.appearance`.
- **Concrete fix**: Create a shared `.skThemedPresentation(appState:)` modifier and `syncWindowAppearance(_:for:)` helper; apply it to Help, Settings (calling `syncAppAppearance` on appear/change), Mini Player hosts, Digital Booklet (with `accent:`, `increaseContrast:`, `palette.backgroundNSColor`, and `imageLoadFailed` fallback), Radio popovers, and Year in Review sheet.

### MAC-M3. Settings data-safety, unsaved slider persistence, disabled-state, Keychain, and Sources layout defects
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Settings/PreferencesView.swift:380, 395, 843-846, 1133-1178, 1280-1288, 1307-1350, 1477, 1623-1777, 2036-2040, 2065-2067, 2092-2095, 2111-2112, 2130-2140, 2213-2216`
- **User impact**:
  1. Switching `Organization mode` to `"Organize by pattern"` (`1313-1325`) immediately auto-saves managed file-moving mode with zero confirmation dialog, no sample path preview, and no validation on `managedPattern`, violating SonoKeep's explicit consent boundary.
  2. All four Audio `Slider` controls (`1623-1762`: Crossfade, Pause fade, ReplayGain preamp, Non-RG preamp) only call `appState.savePreferences()` inside `onEditingChanged(false)`. On macOS, keyboard/VoiceOver adjustments and single track clicks often skip `onEditingChanged(false)`, silently losing the user's changes on next launch.
  3. When `ReplayGain Mode` is `.off`, the two preamp sliders and `Prevent Clipping` toggle (`1704-1777`) stay active and full-opacity even though `ReplayGainProcessor.swift:83` returns `.unity` immediately when `mode == .off`.
  4. `ID3 Write Version` and `Write Ratings & Play Counts` (`380, 395`) disable their controls in Library Only mode while leaving their row labels at full `palette.ink` opacity.
  5. `Reset to Default` (Table Columns, `843`), `Flush Offline Queue` (`2036`, even when `0 pending`), and `Reset to Defaults` (Global Hotkeys, `2213`) are never disabled when already at default or empty.
  6. `Discogs Personal Access Token` (`2130-2140`) bypasses `KeychainCredentialStore` and writes SQLite on every keystroke (as do ListenBrainz Token `2065` and Discord App ID `2111`); Discord toggle (`2094`) bypasses `appState.savePreferences()`.
  7. `SourcesSettingsPane` (`1133-1178, 1477`) bypasses `SettingsPaneScaffold`, lacks `.accessibilityAddTraits(.isHeader)` on its title, indents cards by `18pt` beneath a `24pt` header/picker, and fires un-awaited `flushPendingSourceDraft()` concurrently with `scanSource(draft)` on `"Scan Now"`.
- **Concrete fix**: Gate switching `managementMode` to `.managed` behind `.confirmationDialog` plus a live sample path preview and non-empty pattern check; debounce `appState.savePreferences()` inside the Audio slider bindings (not only `onEditingChanged`); disable and dim ReplayGain preamp/limiter rows when `replayGain.mode == .off` and dim disabled `SettingsRow` labels (`opacity(0.55)`); add accurate `.disabled(...)` states on Table Columns Reset, Flush Offline Queue (`appState.scrobbleQueue.isEmpty`), and Hotkeys Reset; persist Discogs token in Keychain with debounced saves; align `SourcesSettingsPane` horizontal padding to `24pt` with `.isHeader` and `await persistSource(draft)` before `scanSource(draft)`.

### MAC-M4. Fourteen real menu shortcuts missing from `SonoKeepHelpView`, wrong Sidebar/Menu names, and menu commands failing to front the browser window
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Support/SonoKeepHelpView.swift:86-136, 334, 343`; `Sources/SonoKeepApp/SonoKeepAppMain.swift:449-451, 721-957, 1015, 1109-1139`
- **User impact**:
  1. `ShortcutCatalog.all` claims to be `"synchronized with SonoKeep's menu bar"` (`SonoKeepHelpView.swift:57`), yet omits **14 active menu shortcuts**: `⌥⌘→` / `⌥⌘←` (Seek +/-10s), `⌥⌘O` (Output Devices & AirPlay), `⌥⌘R` (Start Radio), `⌥⌘B` (Open Digital Booklet), `⌘=` / `⌘-` (Bigger/Smaller Text), `⌃⌘1..⌃⌘4` (Named Layouts), `⌥⌘7..⌥⌘0` (Inbox, Radio, Insights, Devices; Help stops at `⌥⌘6`), `⇧⌘]` / `⇧⌘[` (Next/Previous Tab), and `⌘E` (Export Year in Review Card).
  2. Help lists `"Show or Hide Sidebar: ⌥⌘S"` (`line 105`), whereas `SidebarCommands()` on macOS uses `⌃⌘S`; lists `"Show or Hide Inspector"` (`line 109`) instead of `"Show or Hide Right Panel"`; and prose at lines `334` and `343` tells users `"Use Tools ▸ CUE & Convert"` / `"Use Tools ▸ Library Health"` when the menu bar is named **`Workbench`** (`SonoKeepAppMain.swift:1109`).
  3. Menu items in `Go To` (`922-956`), `Workbench` (`1110-1138`), and `View` (`721-790, 811`) mutate `targetState` without calling `appDelegate.openOrFrontBrowserWindow()`, so triggering them while Settings or Help is frontmost (or main window is closed) produces no visible change.
  4. `abLoopKeyMonitor` (`449-451`) intercepts `Cmd+Down` in browser windows without unmuting `appState.isMuted`, diverging from `Playback ▸ Volume Down` (`1015`).
- **Concrete fix**: Synchronize `ShortcutCatalog.all` with every `.keyboardShortcut` in `SonoKeepAppMain.swift`, correct `⌃⌘S`, `"Right Panel"`, and `"Workbench ▸ …"` in `SonoKeepHelpView.swift`, call `appDelegate.openOrFrontBrowserWindow()` in all browser-targeting `SonoKeepCommands` actions, and add `if appState.isMuted { appState.isMuted = false }` at `SonoKeepAppMain.swift:450` (or let the menu command handle `Cmd+Up/Down` uniformly).

### MAC-M5. `WaveformSeekbarView` is not keyboard-focusable, uses iOS VoiceOver hints, stays VO-active while idle, and overlaps transport buttons with its hover pill
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Player/WaveformSeekbarView.swift:93-128`; `Sources/SonoKeepUI/Player/TransportBarView.swift:825-836`
- **User impact**: Keyboard users cannot tab to the seekbar or scrub with arrow keys; macOS VoiceOver reads `"Swipe up or down to seek forward or backward by 5 seconds"` (iOS gesture copy); idle seekbars remain VoiceOver-reachable despite `.allowsHitTesting(false)`; passing `progress.durationSeconds` instead of `effectiveDuration` makes loaded-but-unstarted tracks announce `"No track loaded"` and refuse seeks; and the hover timestamp pill at `y: -9` overlaps the Play/Pause button 4pt above it.
- **Concrete fix**: Add `.focusable(duration > 0)` with `.leftArrow`/`.rightArrow` (+/-5s) key handlers to `WaveformSeekbarView`, update `.accessibilityHint` to macOS wording, pass `effectiveDuration` plus `.disabled(isIdle)` / `.accessibilityHidden(isIdle)` from `TransportTimelineView`, and keep the hover pill clear of the transport buttons above.

### MAC-M6. `MenuBarMiniPlayerView` ignores exclusive-mode volume lock and misreports muted state to VoiceOver
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Player/MenuBarMiniPlayerView.swift:88-96, 150-176`
- **User impact**: During exclusive bit-perfect playback, the Menu Bar and Floating mini players still present a live volume slider instead of the locked hardware-bypass indicator, and when muted VoiceOver announces the underlying slider percentage (e.g. `"80 percent"`) instead of `"Muted"`.
- **Concrete fix**: Replace `MenuBarMiniPlayerView.swift:150-176` with `TransportAppVolumeControlView(showReadout: false, sliderWidth: 210)` and add `.loading` handling to the Play/Pause button's accessibility label.

### MAC-M7. `EQAndDSPView` overflows its 420pt popover header, lacks keyboard/VO operability on faders and preamp reset, uses 9pt text, and clamps parametric sliders below TextField range
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Player/EQAndDSPView.swift:176-236, 313-323, 443, 494, 1094-1177`
- **User impact**: In the 420pt popover (396pt inner width), `graphicEQSection`'s single-line header packs ~431pt of controls when a custom preset is selected, clipping buttons. `VerticalEQFader` displays 9pt gain readouts without units, cannot be focused or adjusted with Up/Down keys, resets only on mouse double-click, and speaks `"1k Hz"`..`"16k Hz"` in VoiceOver. Preamp reset also requires mouse double-click on static text, and parametric gain accepts `-18...18 dB` in its `TextField` while its `Slider` clamps to `-12...12 dB`.
- **Concrete fix**: Split `graphicEQSection(compact: true)` into two header rows (or widen popover to `460pt`), raise fader labels to `SKTokens.monoCaption(textSize)`, pass spoken frequency strings (`"1 kilohertz"`), add `.focusable()` + Up/Down keys + `.accessibilityAction(named: "Reset to 0 decibels")` on both faders and preamp, and set the parametric gain `Slider` range at line `494` to `-18.0...18.0`.

### MAC-M8. Audio device pickers omit disconnected saved DACs and live exclusive-mode acquisition status
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Player/AirPlayAndVolumeControls.swift:283-293, 327, 558-608`; `Sources/SonoKeepUI/Player/AudioDevicePickerView.swift:14-23, 149-151, 165-310`
- **User impact**: When a saved USB DAC is unplugged, neither popover nor Settings shows the disconnected device or explains fallback (`lastActiveDeviceUID` at line `327` is unused). Enabling Exclusive / Hog Mode gives no feedback distinguishing "armed" vs "active (digital volume bypassed)" vs "busy". Both `AVRoutePickerView` wrappers hardcode `.labelColor` and `.controlAccentColor`.
- **Concrete fix**: Display a live status line inside `activeDeviceBitPerfectStrip` checking `appState.signalPath.isExclusiveMode || appState.playbackEngine.isExclusiveModeActive`, list saved `perDeviceAudioSettings` UIDs missing from `outputDevices` in a muted `"Disconnected"` section, and pass `palette.inkNSColor` / `palette.buttonFillNSColor` into both AirPlay route pickers.

### MAC-M9. Queue UX defects: Right Side Panel `"Clear"` deletes history/active track under Repeat All and caps at 200; `PlayQueueView` impedes drag reorder and omits remove labels
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Chrome/RightSidePanelView.swift:85-87, 132, 162-206, 232-237`; `Sources/SonoKeepUI/Playlists/AutoDJAndQueueView.swift:669-791`
- **User impact**: Under Repeat All, `upcomingQueueItems(limit: 200)` wraps around to indices before `queueCurrentIndex`, so clicking `"Clear"` in the Right Side Panel deletes played history and can remove the currently playing track; for >200 upcoming tracks it deletes only 200 via 200 separate publishes. Clicking a Right Panel queue row immediately interrupts playback on single click and provides no inline remove control. In `PlayQueueView`, `.onTapGesture` inside `List(selection:)` conflicts with click-drag `.onMove`, rows lack drag handles or Move Up/Down menu actions, the tiny `xmark` button lacks an `.accessibilityLabel`, and `"Clear"` wipes the entire queue with zero confirmation.
- **Concrete fix**: Add an atomic `appState.clearUpcomingQueue()` removing strictly indices `> queueCurrentIndex`, display the true upcoming total in `RightPanelQueueView`, switch both queue lists to double-click to play (preserving single-click selection and drag), add leading `line.3.horizontal` grips + `Move Up`/`Move Down` context actions + labeled 22x22pt remove buttons, and confirm `"Clear"` when `queueTrackIDs.count > 1`.

### MAC-M10. `CollectionInsightsView` Top Artists click overwrites navigation, three bar filters open wrong track sets, and 5 of 6 charts are keyboard/VO-inaccessible for drill-down
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Insights/CollectionInsightsView.swift:326-378, 616, 680-708, 747-774, 815-842, 1011-1039, 1086-1113`
- **User impact**: Clicking any Top Artists bar navigates to `.artists` via `onOpenArtist?(artistName)` and immediately overwrites it with an unfiltered `All Tracks` tab via `dispatchFocusFilter(...)`. Clicking `DR<=6` applies `minDR = 0` (all tracks), clicking `Suspect` applies `onlyLossless = true` instead of `onReviewSuspectFiles`, and clicking `16/44.1` or `16/48` filters `onlyLossless = true` even though lossy files are counted in those bars. Meanwhile, 5 of 6 cards implement drill-down solely via pointer `.onTapGesture`, leaving keyboard and VoiceOver users unable to activate any bar.
- **Concrete fix**: Guard `dispatchFocusFilter` behind `else` when `onOpenArtist` handles the click, route `.suspect` taps through `onReviewSuspectFiles`, apply accurate query filters for `DR<=6` and CD sample-rate buckets, and add a compact keyboard-accessible `"Filter"` `Menu` (or `.accessibilityAction(named:)`) on every chart card.

### MAC-M11. `SonicRadioView` dead analysis progress state, `YearInReviewExportSheet` fabricated `"0% bit-perfect"`, and `SpectrogramSheetView` unlabeled PNG export & FFT task races
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepUI/Radio/SonicRadioView.swift:103-107, 430-458, 872-879`
  - `Sources/SonoKeepUI/Insights/YearInReviewView.swift:78, 252-259, 1224-1232, 1331-1334, 1473-1480`
  - `Sources/SonoKeepUI/Inspector/SpectrogramSheetView.swift:327-344, 630-686, 788-789, 800, 906-928`
- **User impact**: (1) `SonicRadioView` binds its mode-popover progress bar and `"Stop"` button to 4 local `@State` variables that are never written, hiding active background analysis progress and cancel control. (2) `YearInReviewExportSheet` receives `bitPerfectPercent ?? 0` (line `256`), falsely printing `"0% bit-perfect"` on exported PNGs when no exclusive metric was recorded, and omits Escape/Return shortcuts on `Done` / `Save PNG…`. (3) `SpectrogramSheetView.exportSpectrogramPNG()` exports the on-screen bitmap rendered with `drawLegendText: false, drawOverlayLabels: false` (stripping frequency ticks, dB scale, and cutoff annotations), spawns untracked concurrent FFT tasks on option toggles that can finish out of order or after dismissal, and leaves `waveformScrubBar` inaccessible to VoiceOver and keyboard.
- **Concrete fix**: Bind `SonicRadioView` popover progress directly to `appState.isAnalyzingSonicLibrary` / `sonicAnalysisCompleted` / `sonicAnalysisTotal` / `cancelSonicLibraryAnalysis()`; make `bitPerfectPercent: Double?` optional in `YearInReviewExportConfiguration` (omitting the segment when `nil`) and add `.cancelAction`/`.defaultAction`; in `SpectrogramSheetView`, re-render export PNGs with `drawLegendText: true, drawOverlayLabels: true`, store/cancel `analysisTask` on change and `.onDisappear`, and add `.accessibilityLabel` + `.accessibilityAdjustableAction` to `waveformScrubBar`.

### MAC-M12. Virtualized 500k desyncs across `TrackTableView` columns, `Cmd+L` reveal, `FilterBar` counts/facets, Albums subtitle, and Sidebar playlist Play/Export
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Browser/TrackTableView.swift:1686-1694, 1886-1904, 2503-2532`; `Sources/SonoKeepUI/Chrome/FilterBar.swift:55`; `Sources/SonoKeepUI/Chrome/MainWindowView.swift:367-387, 420-437, 469-471`; `Sources/SonoKeepUI/Chrome/SidebarView.swift:701-715, 783-790, 840`
- **User impact**: In virtualized >10k libraries: (1) `Date Added`, `Composer`, `Work`, `Movement`, `Conductor`, `RG Gain`, and all `virtual:*` columns render blank and multi-disc `dn-tn` prefixes disappear; (2) `Cmd+L` wipes active search/focus/column filters and never scrolls because the virtualized branch returns before `attemptRevealPendingTrack`; (3) `FilterBar` shows `"0 of 500,000"` and empty Decade/Genre menus; (4) Albums window subtitle shows `"0 albums"`; (5) Sidebar right-click Play on a playlist does nothing and Export M3U8 writes an empty 0-track file with a success toast.
- **Concrete fix**: Extend `TrackRowSummary` projection with `dateAdded`, classical fields, and `replayGainDb` (and honor `summary.discNumber` at line `2506`); call `attemptRevealPendingTrack` in the virtualized branch using `store.rowIndexes(forTrackIDs:...)` and avoid clearing filters in `MainWindowView.swift:420`; use `appState.effectiveDisplayedTrackCount` at `FilterBar.swift:55`, `appState.libraryStats.totalAlbums` at `MainWindowView.swift:470`, `fetchDistinctBrowserFacets` when `allTracks.isEmpty` at `367`, and `appState.resolveFullTracks(ids:)` / `ensureAllTracksHydratedIfNeeded()` in `SidebarView` Play and M3U8 export handlers.

### MAC-M13. Inline Genre editing destroys multi-value Genre tags
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Browser/TrackTableView.swift:3818` vs `3102-3104, 3148-3152`
- **User impact**: `rawEditableValue` pre-fills `"Jazz · Fusion"` using a middle dot, while `splitMultiValue` splits only on `";"`. Committing an inline Genre edit collapses all genres into one corrupted single tag `"Jazz · Fusion"`.
- **Concrete fix**: Return `track.genreDisplay` (`"; "`-delimited) at `TrackTableView.swift:3818` and split on `CharacterSet(charactersIn: ";·")` inside `splitMultiValue` (`3148-3152`).

### MAC-M14. Four context-scoped Command Palette actions are no-op stubs, and `"Export Year in Review Card"` blocks MainActor
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Chrome/CommandPaletteView.swift:483-534, 790-804`
- **User impact**: In Inbox, Duplicates, and Radio, `Cmd+K` advertises `"File into Library"`, `"Keep Copy"`, `"Trash Other Copies"`, and `"Not This"` wired to empty/no-op closures. Separately, `"Export Year in Review Card"` runs `YearInReviewService().computeReport(...)` synchronously on `@MainActor` across up to 500k play events with empty virtualized `allTracks`.
- **Concrete fix**: Wire the four palette actions via view-scoped `NotificationCenter` dispatches (matching `audio.sonokeep.revealCurrentTrack`) handled by `NewMusicInboxView`, `DuplicateQualityMatrixView`, and `SonicRadioView` (or remove them until wired), and offload `computeReport(...)` to `Task.detached` after hydrating tracks if virtualized.

### MAC-M15. Browser keyboard navigation, type-select, and `End`-key virtualization gaps
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Browser/TrackTableView.swift:1226, 1359`; `Sources/SonoKeepUI/Browser/ClassicalBrowserView.swift:232, 423`; `Sources/SonoKeepUI/Browser/ColumnBrowserView.swift:477-493`; `Sources/SonoKeepUI/Browser/AlbumGridView.swift:426-452, 495`
- **User impact**: `TrackTableView` omits `tableView(_:typeSelectStringFor:row:)` (breaking alphanumeric jump when column 0 is `#`) and hides its focus ring (`focusRingType = .none`). `ClassicalBrowserView` marks recording and movement rows `.focusable()` without Return/Space handlers. `ColumnBrowserView` hides pane focus rings with no replacement highlight and lacks Return-to-play and Left/Right pane switching. `AlbumGridView` pressing `End` calls `ensureRendered(through: albums.count - 1)`, materializing tens of thousands of `AlbumGridCard` views on `@MainActor`, and has no type-select.
- **Concrete fix**: Implement `tableView(_:typeSelectStringFor:row:)` on `TrackTableView.Coordinator`; add Return/Space handlers to `ClassicalBrowserView` rows; add a `1.5pt palette.accent` top focus hairline and Return/Left/Right support to `ColumnBrowserPane`; and replace prefix-slice materialization in `AlbumGridView` on `End` with direct `LazyVGrid` indexing plus debounced alphanumeric type-select.

### MAC-M16. `TrackTableView` column resize and reorder persistence conflicts (`Integrity` column and width bounds)
- **Severity**: major
- **Locations**: `Sources/SonoKeepUI/Browser/TrackTableView.swift:38-57, 1934-1935, 2632-2662`; `Sources/SonoKeepUI/Chrome/ColumnConfigSheet.swift:95, 179`
- **User impact**: In Formats & Hi-Res and Inbox, `effectiveColumns` dynamically injects `"integrity"` and forces `isVisible = true`, overriding user drags, resizes, and header unchecks. Meanwhile, `syncColumns` allows widths `36...650pt` while `tableViewColumnDidResize` and `ColumnConfigSheet` clamp to `40...480pt` (with `#` defaulting to `34pt`), snapping wide columns back to `480pt`.
- **Concrete fix**: Persist `"integrity"` in the layout column list during migration instead of mutating `isVisible = true` on every read in `effectiveColumns`, and share one `TableColumnConfig.minWidth = 34` / `maxWidth = 650` constant across `TrackTableView` and `ColumnConfigSheet`.

### MAC-M17. Synchronous O(N) filtering, album building, and directory scans on `@MainActor`
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepUI/Workbench/RipVerificationTabView.swift:141-183` (`FileManager.default.contentsOfDirectory(at:)` called 4+ times inside SwiftUI `body`)
  - `Sources/SonoKeepUI/Browser/ColumnBrowserView.swift:448-459, 624, 677, 704, 778` (Unicode folding computed 4 times per `body` pass)
  - `Sources/SonoKeepUI/Browser/ArtistsAndGenresView.swift:364, 554, 671` (`LibraryDatabase.buildAlbums` and full-array sort on `@MainActor`)
  - `Sources/SonoKeepUI/Browser/FolderTreeView.swift:135, 139, 146` (`collectTracks` on `@MainActor` in context menus)
  - `Sources/SonoKeepUI/Chrome/StartingViewPickerSheet.swift:101, 249-260` (`LibraryDatabase.buildAlbums` synchronously in `.onAppear`)
- **User impact**: Opening Rip Verification on a large or NAS-backed library stalls the UI with synchronous filesystem scans on every render; typing in Column Browser panes with 20k+ items stutters; selecting large Artists/Genres or opening `StartingViewPickerSheet` on 50k+ track libraries freezes the main thread.
- **Concrete fix**: Cache `losslessAlbums` in `@State` via `Task.detached` in `.task(id: appState.libraryDataRevision)`; cache `ColumnBrowserPane.filteredItems` in `@State` updated on `items`/`filterText` change; offload `buildAlbums` / `collectTracks` to `Task.detached` when `tracks.count > 4_000`; and replace `.sorted(...).first` at `ArtistsAndGenresView.swift:554` with `.lazy.filter { !$0.isOffline }.max(by:)`.

### MAC-M18. Unconfirmed destructive deletions, file moves, and tag-write policy switches in Workbench
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:523-533` (Action Group delete), `1446-1459, 1527-1631` (`Execute Moves`)
  - `Sources/SonoKeepUI/Workbench/VirtualTagsEditorView.swift:302-308, 400-409` (Virtual Tag delete)
  - `Sources/SonoKeepUI/Workbench/WorkbenchSharedComponents.swift:322-333` (`TagWritePolicyBadge` popover)
- **User impact**: Single-clicking `Delete` permanently destroys custom multi-step Tag Action Groups or Virtual Tags (breaking Smart Playlists referencing `v:<key>`) with no confirmation or undo. Clicking `Execute Moves` immediately relocates files on disk with no confirmation dialog. Flipping `TagWritePolicyBadge` to `"Safe Tag Writing"` immediately enables disk writes with no confirmation, bypassing the consent prompt enforced in Inspector.
- **Concrete fix**: Gate Tag Action Group deletion, Virtual Tag deletion, `Execute Moves` (displaying exact file count and target root), and `.neverModifyFiles -> .canWriteTags` switches in `TagWritePolicyBadge` behind explicit `.confirmationDialog` / `.alert` prompts.

### MAC-M19. Library Only enforcement gaps and silent overwrite/eject hazards in Duplicates, Inbox, Inspector, and Portable Sync
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:497-509, 541-546, 847-860`
  - `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift:604-627, 950-972, 1311-1314, 1609-1667`
  - `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:1574-1581, 1896-1909, 2261-2282, 2376-2398`
  - `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:1026-1033, 1153-1174`
- **User impact**: (1) `DuplicateQualityMatrixView` Trash buttons and `NewMusicInboxView` right-click `"File into Library"` stay enabled in Library Only mode, walking users into dead-end errors; `DuplicateQualityMatrixView`'s confirm sheet lacks Escape (`.cancelAction`) and `role: .destructive`; Inbox's `watchFoldersSheet` and `RuleBasedOrganizationEditorView` lack Return/Escape and outer scrolling. (2) Inspector `"Extract to Folder (cover.jpg)"` and `"Save .lrc"` silently overwrite existing sidecars without confirmation; `"Save .lrc"` stays enabled in Library Only mode; `"Embed in Tag"` stays enabled when editors are blank, letting one click erase embedded lyrics. (3) `DevicesSyncHubView` leaves `"Eject Safely"` enabled during active portable copy, swallows eject errors with `try?`, deletes pruned files without confirmation when `plan.removeCount > 0`, and gives no tooltip explaining why `"Sync Now"` is disabled.
- **Concrete fix**: Disable all disk-mutating buttons when `tagWritePolicy == .neverModifyFiles` with `.help(...)`; add `.cancelAction` / `role: .destructive` / outer `ScrollView` to Inbox and Duplicate sheets; confirm sidecar overwrites and blank-lyrics erasure in Inspector; disable `"Eject Safely"` while `isSyncingPortable`, surface eject errors via toast + activity log, confirm prune deletions when `removeCount > 0`, and add a disabled-reason `.help(...)` on `"Sync Now"`.

### MAC-M20. Album Notes craft defects: blur-save race on Clear, unbounded input, hidden collapsed dirty/error state, and concurrent save lock
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:2874-3118`
- **User impact**: Clicking `"Clear…"` shifts focus away from `TextEditor`, causing `.onChange(of: focusedField)` (`3066-3071`) to auto-save the draft even if the user hits Cancel in the Clear confirmation. Neither UI nor `LocalAlbumNotesStore` caps field length, risking unbounded JSON bloat. Collapsing `"Album Notes"` hides `"Unsaved changes"` and `"Save failed"` indicators (`2937-2944`), double-clicking `"Save"` can trigger concurrent writes, and the placeholder `Text` behind `TextEditor` (`2992`) is not `.accessibilityHidden(true)`.
- **Concrete fix**: Guard blur-save with `&& !confirmClear`, clamp `acquiredText` (200 chars) and `noteText` (4,000 chars), track `@State private var isSavingNote = false` to disable concurrent saves, display a compact `"Unsaved"` or `"Save failed"` indicator in the collapsed header row, and add `.accessibilityHidden(true)` on the placeholder plus `.accessibilityValue(isExpanded ? "Expanded" : "Collapsed")` on the disclosure button.

### MAC-M21. Long-running Workbench and Settings batch operations lack Cancel controls and honest per-item progress
- **Severity**: major
- **Locations**: `TagWorkbenchView.swift:1651-1675, 1785-1896, 1922-1970` (ReplayGain, Permanent Gain); `CueAndConverterView.swift:653-674, 854-920` (CUE split, Format Converter hardcoded at `conversionProgress = 0.15`); `RipVerificationTabView.swift:228-240, 519-539`; `DuplicateQualityMatrixView.swift:453-464, 908-938`; `LibraryHealthView.swift:547-558, 923-939`; `ImportExportView.swift:886-897, 1466-1470` (Digital Mixtape export); `PreferencesView.swift:433-453` (500k Spotlight reindex)
- **User impact**: Multi-minute transcodes, ReplayGain scans, AccurateRip checks, relinker scans, gigabyte Digital Mixtape exports, and 500k Spotlight reindexes cannot be cancelled once started, and Format Converter freezes its progress bar at 15% until the entire batch finishes.
- **Concrete fix**: Store each long operation in `@State private var activeTask: Task<Void, Never>?`, expose an inline `"Cancel"` button while running, check `Task.isCancelled` between items, and update progress fraction after each item completes (batching Spotlight indexing in chunks of 1,000 tracks).

### MAC-M22. `ImportWizardSheet` omits Return/Escape shortcuts, leaves Step 3 preview stale on play-count merge change, and dead-ends on Step 4 error
- **Severity**: major
- **Location**: `Sources/SonoKeepUI/Workbench/ImportWizardSheet.swift:953-1060`
- **User impact**: Pressing Escape or Return does nothing on any step. Changing `Play count merge` in Step 3 fails to recompute `dryRunSummary`. If Step 4 throws during commit, `Back` is hidden so the user cannot retry or adjust options.
- **Concrete fix**: Add `.keyboardShortcut(.cancelAction)` on `Cancel` and `.keyboardShortcut(.defaultAction)` on each step's primary CTA, attach `.onChange(of: state.playCountMergeMode) { _, _ in Task { await executeDryRun() } }`, and show `Back` + `Retry` on Step 4 when `errorMessage != nil && !isApplyingImport`.

### MAC-M23. Sheet/modal minimum-size clipping and missing Return/Escape shortcuts
- **Severity**: major
- **Locations**:
  - `Sources/SonoKeepUI/Chrome/FirstTagEditPolicyPromptSheet.swift:85-110` (`width: 470` clips `Cancel` + `Turn On Safe Tag Writing` + `Keep in SonoKeep Only`)
  - `Sources/SonoKeepUI/Workbench/AutoTagWizardView.swift:125` (`minWidth: 740, minHeight: 520` enforced even when embedded inside `TagWorkbenchView`)
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:1017-1068` (Save/Rename Layout sheets lack `.cancelAction`, `.defaultAction`, `.onSubmit`, and `.background(palette.background)`)
  - `Sources/SonoKeepUI/Chrome/StartingViewPickerSheet.swift:332-334, 365-387` (fixed `224pt` height without `.clipped()` overflows at Large/XL text size)
- **User impact**: Primary consent buttons truncate in `FirstTagEditPolicyPromptSheet`; embedded Auto-Tag pushes split panes on narrower windows; Save/Rename Layout sheets ignore Return/Escape and flash system gray; and `StartingViewPickerSheet` album tiles bleed over the bottom divider at larger text sizes.
- **Concrete fix**: Widen `FirstTagEditPolicyPromptSheet` to `.frame(minWidth: 520, idealWidth: 540)`; drop `AutoTagWizardView`'s embedded min-size to `480 x 360`; add `.cancelAction`, `.defaultAction`, `.onSubmit`, and `.background(palette.background)` to Settings layout sheets; and scale `StartingViewPickerSheet` preview height with `textSize` plus `.clipped()`.

### MAC-M24. VoiceOver accessibility traps, unlabeled controls, and hover-only actions across Settings, Browser, Sheets, and Workbench
- **Severity**: major
- **Locations**:
  - `ColumnConfigSheet.swift:103-104, 107-125` (`.accessibilityElement(children: .combine)` traps width `TextField` + `Stepper`; reorder chevrons unlabeled)
  - `SidebarCustomizationSheet.swift:55-86, 142-158` (unlabeled section checkbox and move chevrons)
  - `PreferencesView.swift:476-490, 952-959, 1439-1444, 2262-2272` (unlabeled Artwork/Bitrate Steppers, delete-layout trash button, URL copy buttons)
  - `SmartPlaylistEditorSheet.swift:403-410, 588-598, 659-666` (unlabeled remove-group, custom-key menu, remove-rule buttons)
  - `MainWindowView.swift:199, 1505-1577` (toast `.accessibilityLabel` drops `toast.detail`; `WorkspaceTabItemView` uses `.onTapGesture` without button/selected traits)
  - `AlbumGridView.swift:969-994` (Play/Queue buttons only exist `if isHovering`, invisible to VoiceOver and keyboard)
  - `ArtistsAndGenresView.swift:69-74, 428-433`, `ClassicalBrowserView.swift:105-110`, `FolderTreeView.swift:84-89` (unlabeled clear-search `xmark.circle.fill` buttons)
  - `InspectorDrawerView.swift:692-725, 935-973, 1256-1291, 1470-1495, 2326-2333` (unlabeled star buttons, Loved toggle, chip add/remove, artwork page chevrons, lyrics editors)
  - Workbench `Toggle("")` & unlabeled sliders/icon buttons: `TagWorkbenchView.swift:573-603, 2004-2013`; `LibraryHealthView.swift:335-347, 584, 680-689`; `AutoTagWizardView.swift:194-210, 462-468`; `GenreCleanupView.swift:144-152, 273-285, 308-316, 350-361`; `DuplicateFinderView.swift:137, 150, 223-231, 346-354`; `DuplicateQualityMatrixView.swift:430, 443`; `CueAndConverterView.swift:326-334, 511-518, 559-564`; `WorkbenchSharedComponents.swift:405-410`
- **User impact**: VoiceOver users cannot edit table column widths, hear anonymous `"button"`/`"checkbox"`/`"slider"`/`"trash"` labels across Settings and Workbench, cannot activate hover-only Album Grid Play/Queue buttons, and miss error toast details.
- **Concrete fix**: Change `ColumnConfigSheet.swift:103` to `.accessibilityElement(children: .contain)` with labeled `TextField` and `Stepper`; give every `Toggle` a descriptive title string even when `.labelsHidden()` is used; add `.accessibilityLabel(...)` (and `.accessibilityValue` / `.isSelected` traits where applicable) to every icon-only button, slider, stepper, tab, and text editor listed above; add `.accessibilityAction(named: "Play Album")` / `"Add to Queue"` on `AlbumGridCard`; and combine `toast.title` + `toast.detail` in `MainWindowView.swift:199`.

---

## Minors (`MAC-m1` to `MAC-m15`)

### MAC-m1. Settings search keyword gaps, sidebar toast layout jitter, Last.fm Token Exchange clarity, and dual `"Exporting…"` labels
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Settings/SettingsNavigation.swift:117-163`; `Sources/SonoKeepUI/Settings/PreferencesView.swift:50-70, 2002-2027, 2670-2685`
- **User impact**: Searching Settings for common visible terms (`"WAL"`, `"compact"`, `"vacuum"`, `"analytics"`, `"subscription"`, `"globs"`, `"limiter"`, `"sonokeep://"`, `"low-res"`, `"comfortable"`) returns zero results. Showing any toast inside Settings uses outer `.safeAreaInset(edge: .bottom)` (`50-70`), shifting the sidebar height up and down (and mirrors unrelated main-window toasts). Last.fm `Token Exchange` (`2002-2027`) packs `454pt` into `501pt` at min width and gives no hint explaining where to copy the `?token=` parameter after clicking `"Authorize…"`. Clicking `"Export CSV…"` flips both CSV and JSON buttons to `"Exporting…"`.
- **Concrete fix**: Expand `searchSections` keyword strings to cover every visible control and term; move the Settings toast overlay inside the detail pane using `.overlay(alignment: .bottom)`; add a 1-line helper subtitle under `Token Exchange` explaining `"After approving in your browser, paste the token from the redirect URL"` and let the row breathe vertically if needed; and track `activeExportFormat: ExportFormat?` so only the clicked export button shows `"Exporting…"`.

### MAC-m2. Settings window ignores `skTextSize`, Studio Mono + Graphite renders rainbow badges, and minor Settings copy/tooltip quirks
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Settings/SettingsNavigation.swift:65-87`; `Sources/SonoKeepUI/Settings/PreferencesView.swift:211-215, 292, 1224, 1469, 2838`
- **User impact**: Although `SettingsSceneHostView` injects `.environment(\.skTextSize, ...)`, `SettingsPaneScaffold` and `SettingsRow` hardcode 12pt/13pt fonts so changing Text Size to Large/XL does not scale Settings labels. Selecting `Studio Mono + Graphite` switches Settings sidebar badges from monochrome to 7 saturated colors (with Sources ochre at 3.72:1). `Sources` Remove button says `"Delete From Library"` instead of `"Remove Tracks from Library"`; the format checkbox tooltip (`1469`) appears on every format instead of only the last remaining checked format; and the About app icon (`2838`) lacks `.accessibilityHidden(true)`.
- **Concrete fix**: Scale `SettingsRow` and `SettingsPaneScaffold` typography with `skTextSize`, check `palette.preset == .studioMono && (palette.accentColor == .system || palette.accentColor == .graphite)` in `badgeColor(for:)`, darken Sources ochre slightly (`#9A6914`, >= 4.7:1 white contrast), rename line `1224` to `"Remove Source & Remove Tracks from Library"`, gate `.help(...)` at line `1469` on `selectedFormats.count == 1 && selectedFormats.contains(fmt)`, and add `.accessibilityHidden(true)` on the About icon.

### MAC-m3. Browser and Sidebar context menu completeness gaps and unguarded offline actions
- **Severity**: minor
- **Locations**: `ColumnBrowserView.swift:677-702`; `ArtistsAndGenresView.swift:94-115, 452-469, 737-776`; `ClassicalBrowserView.swift:130-140, 177-232, 411-412`; `AlbumGridView.swift:1402-1411`; `FolderTreeView.swift:133-150, 201-207`; `SidebarView.swift:448-469, 960-973`
- **User impact**: Column Browser items, Artists, Genres, `MiniAlbumStripView`, and Classical Composers/Recordings lack Play / Play Next / Add to Queue context menus; `AlbumInlineDetailPanel` rows omit Love, Rating, Add to Playlist, Get Info, and Remove; manual/smart playlists omit Add to Queue / Play Next; and `"Reveal in Finder"` / `"Quick Look"` remain enabled on offline tracks and folders.
- **Concrete fix**: Add consistent Play / Play Next / Add to Queue context menus across master lists and panes, add `.disabled(track.isOffline)` at `AlbumGridView.swift:1409-1410` and `ClassicalBrowserView.swift:411-412`, and `.disabled(node.isOffline)` at `FolderTreeView.swift:142-144`.

### MAC-m4. Column Browser retains stale filter text after changing a pane's field or removing an earlier pane
- **Severity**: minor
- **Location**: `Sources/SonoKeepUI/Browser/ColumnBrowserView.swift:115, 443-446`
- **User impact**: Because panes use `id: \.offset`, filtering Pane 0 (Genre) for `"Jazz"` and switching Pane 0 to Album leaves `"Jazz"` filtering Albums.
- **Concrete fix**: Attach `.onChange(of: field) { _, _ in clearPaneFilter(); anchorValue = nil }` to `ColumnBrowserPane`.

### MAC-m5. Misleading or missing empty states on filtered Browser views and virtualized Classical empty state
- **Severity**: minor
- **Locations**: `FolderTreeView.swift:101-110`; `ClassicalBrowserView.swift:122, 444`; `ArtistsAndGenresView.swift:141-148, 495-502`; `YearsAndFormatsView.swift:183, 624`
- **User impact**: Filtering `FolderTreeView` with zero matches says `"No Folders Indexed"` instead of `"No Matching Folders"` with Clear Filter; filtered `ArtistsView`, `GenresView`, `ClassicalBrowserView`, `YearsAndDecadesView`, and `FormatsAndHiResView` render bare blanks; and `ClassicalBrowserView.swift:444` checks `appState.allTracks.isEmpty` instead of `appState.shouldShowEmptyLibrary`, offering `"Load Sample Library"` over a 500k virtualized library.
- **Concrete fix**: Distinguish zero-filter-match empty states (with a `"Clear Filter"` button) from empty-library states across all five views, and replace `appState.allTracks.isEmpty` with `appState.shouldShowEmptyLibrary` at `ClassicalBrowserView.swift:444`.

### MAC-m6. Low-contrast star rating glyphs and 9pt tertiary histogram labels
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Browser/TrackTableView.swift:981-990`; `Sources/SonoKeepUI/Player/TransportBarView.swift:1146`; `Sources/SonoKeepUI/Browser/YearsAndFormatsView.swift:139-141`
- **User impact**: `StarRatingCellView` hollow stars use `.quaternaryLabelColor` (nearly invisible on Paper and custom soft-accent selection); `PlayerStarRatingControl` multiplies `palette.tertiaryInk` by `0.55` (2.07:1 Paper / 2.73:1 Graphite, below WCAG 3.0:1 UI contrast); and `YearsAndDecadesView` draws 9pt `.tertiary` bar count labels.
- **Concrete fix**: Pass `palette` into `StarRatingCellView` (`palette.secondaryInkNSColor` filled, `palette.inkNSColor.withAlphaComponent(0.36)` hollow), remove `.opacity(0.55)` at `TransportBarView.swift:1146`, and raise `YearsAndFormatsView.swift:140-141` to `SKTokens.monoCaption(textSize)` + `palette.secondaryInk`.

### MAC-m7. Transport Play/Pause `.loading` VoiceOver label, Exclusive Bypass pill truncation at 900pt, and `QueuePopoverContent` ergonomics
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Player/TransportBarView.swift:28-38, 216-235, 876-988`; `Sources/SonoKeepUI/Player/AirPlayAndVolumeControls.swift:141-167`
- **User impact**: Play/Pause announces `"Play"` while `.loading` spins `ProgressView`. At `minWidth: 900`, `exclusiveBypassView` clips `"Device volume (digital volume bypassed)"` mid-word. `QueuePopoverContent` uses ungrouped `.onTapGesture` rows without `.accessibilityAction`, has 10x10pt `xmark` hit targets, and offers no reorder action.
- **Concrete fix**: Add explicit `.loading` VoiceOver label + `accessibilityValue`, render `"Device volume"` compactly when `showReadout == false` (keeping full explanation in `.help`/`.accessibilityValue`), enlarge popover remove buttons to `22 x 22`, combine row VO metadata with Play/Move Up/Move Down actions.

### MAC-m8. `RightSidePanelView` formats DSD rates as `1/2822.4 kHz`, and `FilterBar` hides Focus summary when combined with Search
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Chrome/RightSidePanelView.swift:112`; `Sources/SonoKeepUI/Chrome/FilterBar.swift:274-283`
- **User impact**: `RightPanelQueueView` renders `"DSF · 1/2822.4 kHz"` or `"0.0 kHz"` instead of `"DSD64"`, and `FilterBar`'s Save Smart Playlist popover uses `if hasQuery { ... } else if focusFilter.isActive { ... }`, hiding that Focus filters will also be merged when both are active.
- **Concrete fix**: Use `SonoKeepFormatters.sampleRate(current.sampleRate, isDSD: current.format.isDSD)` in `RightSidePanelView.swift:112`, and render both the search query and `"Plus active Focus filters"` in `FilterBar.swift:274-283` when both are active.

### MAC-m9. `ArtistsView` case-sensitive `"Go to Artist"`, `AlbumGridView` virtualized `"On This Day"` fallback, and `SidebarView` folder row token bypass
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Browser/ArtistsAndGenresView.swift:152-166, 355`; `Sources/SonoKeepUI/Browser/AlbumGridView.swift:746-749`; `Sources/SonoKeepUI/Chrome/SidebarView.swift:515-520, 858-915`
- **User impact**: `"Go to Artist"` fails on case mismatches or compilation track artists when `useAlbumArtistsOnly == true`; clicking a filtered-out `"On This Day"` card in a 500k virtualized library does nothing (`tracksByID` is empty); and `PlaylistFolderDisclosureRow` + empty Sources button ignore `skPalette` and `skTextSize`.
- **Concrete fix**: Use `caseInsensitiveCompare` with fallback to `useAlbumArtistsOnly = false` in `ArtistsAndGenresView.swift:355`, call `appState.resolveFullTracks(ids: item.trackIDs)` in `AlbumGridView.swift:747`, and inject `skPalette`/`skTextSize` into `PlaylistFolderDisclosureRow` and `SidebarView.swift:515-520`.

### MAC-m10. `SonicRadioView` muddy bordered button tints and gesture contention, `SpectrogramSheetView` tight footer, and `DigitalBookletWindow` missing `Cmd+0` Fit
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Radio/SonicRadioView.swift:269-284, 490-516, 567-583, 737-753`; `Sources/SonoKeepUI/Inspector/SpectrogramSheetView.swift:312, 714-774`; `Sources/SonoKeepUI/Booklet/DigitalBookletWindow.swift:628-639, 930-941`
- **User impact**: Four bordered buttons in `SonicRadioView` apply `.tint(palette.ink)`, producing muddy bezels beside untinted `"Use Playing"`; fallback `"Metadata Mix"` still announces `"Sonic Mix"` to VoiceOver; stacked single+double tap gestures contend and skip keyboard focus. `SpectrogramSheetView` packs `724pt` into `728pt` at `minWidth: 760`. `DigitalBookletWindow` lacks standard `Cmd+0` reset-to-fit and announces `"120%, button"` without a label.
- **Concrete fix**: Remove `.tint(palette.ink)` from bordered buttons in `SonicRadioView`, use the resolved mode title in line `515`'s VO label, replace stacked taps with `clickCount == 2` + `.focusable()`; raise `SpectrogramSheetView` `minWidth` to `820`; and handle `Cmd+0` in `DigitalBookletWindow` line `940` plus `.accessibilityLabel("Reset zoom to fit window")`.

### MAC-m11. `CollectionInsightsView` stuck `"Just now"` timestamp / Top Artists crowding / X-scale clipping, and `YearInReviewView` VoiceOver + deterministic Mono PNG export
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Insights/CollectionInsightsView.swift:537, 558-565, 664-672, 995-1003, 1061-1143`; `Sources/SonoKeepUI/Insights/YearInReviewView.swift:55, 421-434, 690-734, 1243-1252`
- **User impact**: `clockNow` never advances after recompute, Top Artists squeezes 10 bars of 20pt into 220pt, trailing count/GB annotations can clip at the right edge, and insight card headings lack `.isHeader`. In `YearInReviewView`, VoiceOver traverses 10 unlabeled purity rectangles, splits hero value/label, omits section `.isHeader` traits, and announces generic `"Share"`; exporting with `"Mono"` theme flips between light and dark PNGs based on host macOS appearance.
- **Concrete fix**: Use `Text(snapshot.computedAt, style: .relative)`, compute `topArtistsCard` height dynamically (`max(120, CGFloat(max(1, items.count)) * 28 + 16)`), add `.chartXScale(domain: 0...(maxVal * 1.18))`, add `.isHeader` and `.accessibilityElement(children: .combine)` / `.accessibilityHidden(true)` in `YearInReviewView`, label `SharePickerButton`, and pin `.mono` export rendering to an explicit `.preferredColorScheme(.light)` (or expose Light Mono / Dark Mono explicitly).

### MAC-m12. Inspector mixed-value gaps on toggles/rating/custom fields and unlabeled `TextEditor`s missing `.scrollContentBackground(.hidden)`
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:608-619, 935-973, 1095-1110`; `Sources/SonoKeepUI/Workbench/ImportExportView.swift:867-875`; `Sources/SonoKeepUI/Workbench/VirtualTagsEditorView.swift:213-222`
- **User impact**: When selected tracks disagree on `Compilation`, `Gapless`, `Loved`, `Rating`, or custom fields, checkboxes appear unchecked and Rating shows only track 0's stars with no `"Mixed"` indicator. Digital Mixtape dedication and Virtual Tag expression `TextEditor`s lack `.accessibilityLabel` and `.scrollContentBackground(.hidden)`, flashing an AppKit background inside their bordered cards.
- **Concrete fix**: Track `"isCompilation"`, `"isGapless"`, `"rating"`, `"isLoved"`, and `"custom:\(key)"` in `mixedFields` with subtle `"(Mixed)"` indicators and `"<Multiple Values>"` custom-field placeholders; add `.scrollContentBackground(.hidden)` and `.accessibilityLabel(...)` to both `TextEditor`s.

### MAC-m13. Unconfirmed Last.fm `"Replace with Remote"` and CUE overwrites, main-thread XML/SQLite parsing, and silent preview truncation
- **Severity**: minor
- **Locations**: `Sources/SonoKeepUI/Workbench/ImportExportView.swift:441-449, 485-496, 512, 752, 1110-1122, 1174-1189`; `Sources/SonoKeepUI/Workbench/ImportWizardSheet.swift:818`; `Sources/SonoKeepUI/Workbench/CueAndConverterView.swift:195-209, 735-810`
- **User impact**: Last.fm `"Replace with Remote"` overwrites local play counts with no confirmation; Apple Music XML and Swinsian SQLite import parse synchronously on `@MainActor`; CUE `"Save"` overwrites `.cue` files without confirmation and `"New Blank"` discards edits without prompt; and preview lists in Last.fm (100), Streaming Matcher (200), and Import Wizard diffs (40) truncate silently.
- **Concrete fix**: Confirm `"Replace with Remote"`, CUE disk overwrite, and dirty `"New Blank"` discard; offload XML/SQLite parsing to `Task.detached`; and add `"Showing first N of M items."` footers whenever list counts exceed preview caps.

### MAC-m14. Developer jargon, raw `error.localizedDescription`, internal paths, and three conflicting policy names in user copy
- **Severity**: minor
- **Locations**: `PreferencesView.swift:448, 1560, 1565, 1871, 2485, 2649, 2732, 2739, 2753, 2778`; `MainWindowView.swift:113`; `OnboardingSheetView.swift:361, 390, 435`; `ImportExportView.swift:941, 1505, 1520`; `FirstTagEditPolicyPromptSheet.swift:40`; `DevicesSyncHubView.swift:1132, 2640-2641`; `NewMusicInboxView.swift:1252`; `TagWorkbenchView.swift:189`; `AutoTagWizardView.swift:248, 508, 658`; `CueAndConverterView.swift:269`
- **User impact**: Users see raw SQL (`"PRAGMA integrity_check passed"`, `"Checkpoint WAL & Compact"`), internal filenames (`".sktagbak"`, `".sonokeep-sync-manifest.json"`), CLI internals (`"ffmpeg volume filter"`, `"fpcalc CLI"`, `"REM COMMENT"`), full filesystem paths, raw `NSError` strings, and three names for the same write policy (`"Library Only"` vs `"Read-Only Library"` and `"Safe Tag Writing"` vs `"Enable Read & Write Tags"`).
- **Concrete fix**: Standardize everywhere on `"Library Only"` and `"Safe Tag Writing"`; replace SQL/CLI/filename jargon with calm user copy (e.g. `"Optimize Database"`, `"Database integrity check passed."`, `"automatic rollback backup"`); abbreviate or replace full backup paths with `"Reveal in Finder"`; and wrap common `NSError` codes with plain human explanations.

### MAC-m15. Sandbox home-path bug and main-thread artwork decode in Inbox, Onboarding affordance/scroll gaps, legacy `DuplicateFinderView`, and `.orange` DB banner
- **Severity**: minor
- **Locations**: `NewMusicInboxView.swift:1672-1675, 2105-2151`; `OnboardingSheetView.swift:93-109, 301-306, 325-331`; `DuplicateFinderView.swift:417-478`; `MainWindowView.swift:112, 121`
- **User impact**: `NewMusicInboxView.displayDestinationPath` checks sandboxed `homeDirectoryForCurrentUser` instead of `InboxSessionStore.realUserHomePath()`, breaking `~` abbreviation in Mac App Store builds, and decodes full-res sidecar covers with `NSImage(contentsOf:)` inside `body` on every hover. `OnboardingSheetView` omits `.defaultAction` on `"Choose Folder…"`, lacks a `ScrollView` when Apple Music previews expand, and styles `"Try Sample Library"` as plain muted text with no spinner. Legacy `DuplicateFinderView` remains compiled without undo or background trashing. `MainWindowView`'s DB error banner hardcodes `.orange` (colliding with Braun Vermilion).
- **Concrete fix**: Use `InboxSessionStore.realUserHomePath()` and cache thumbnails during `scanWatchFolders()`; add `.defaultAction`, an inner `ScrollView`, and `.buttonStyle(.bordered)` + spinner to `OnboardingSheetView`; deprecate or forward `DuplicateFinderView` to `DuplicateQualityMatrixView`; and switch `MainWindowView.swift:112, 121` to `palette.cautionTextColor` / `SKTokens.cautionColor.opacity(0.12)`.

---

## Polish (`MAC-p1` to `MAC-p9`)

### MAC-p1. Copy punctuation and shortcut glyph drift (1 exclamation mark, 1 em dash, ASCII ellipses/arrows, mixed `Cmd+` notation)
- **Severity**: polish
- **Locations**: `NewMusicInboxView.swift:1342` (`"Tags !"`), `CoverMatchPreviewSheet.swift:96` (em dash separator), `ImportWizardSheet.swift:708, 723, 764, 784, 859, 975`, `RipVerificationTabView.swift:267`, `NewMusicInboxView.swift:468, 1476`, `AirPlayAndVolumeControls.swift:200, 318, 666`, `DigitalBookletWindow.swift:582, 600, 625, 648`, `SonicRadioView.swift:265, 325, 435, 741`, `YearInReviewView.swift:302, 309, 1473`, `SpectrogramSheetView.swift:687`
- **User impact**: Breaks SonoKeep's quiet, uniform macOS typography (`…`, `→`, `·`, `⌘↑`/`⌘↓`, zero exclamation marks).
- **Concrete fix**: Change `"Tags !"` to `"Tags missing"`, replace the em dash in `CoverMatchPreviewSheet.swift:96` with `" · "`, convert all `"..."` / `"->"` / `"Cmd+..."` strings to `"…"` / `"→"` / native macOS key glyphs, and capitalize `"Cursor: -"` at `SpectrogramSheetView.swift:687`.

### MAC-p2. Corner-radius and inline-editor surface drift against `SKTokens`
- **Severity**: polish
- **Locations**: `AlbumGridView.swift:1143, 1306-1308`; `ArtistsAndGenresView.swift:752, 755`; `ClassicalBrowserView.swift:254`; `TrackTableView.swift:3016-3017`; `TransportBarView.swift:64, 764`; `MenuBarMiniPlayerView.swift:25`; `CoverMatchPreviewSheet.swift:289-314`; `InspectorDrawerView.swift:768, 1435`; `PreferencesView.swift:115, 250`
- **User impact**: Artwork thumbnails vary between `3pt`, `4pt`, and `6pt` (`SKTokens.artworkRadius = 3`); buttons/cards mix `4pt`, `5pt`, `6pt`, `7pt`, and `8pt`; and inline table editing flashes a raw `.textBackgroundColor` box on Braun Paper/Graphite.
- **Concrete fix**: Standardize artwork to `SKTokens.artworkRadius`, controls to `SKTokens.controlRadius`, cards to `SKTokens.cardRadius` (or define an explicit `SKTokens.settingsCardRadius = 8` token for macOS Settings cards), and theme `TrackTableView.swift:3016-3017` inline edit cells with `currentPalette.surfaceNSColor` / `inkNSColor`.

### MAC-p3. Singular/pluralization bugs across 14 browser and chrome labels
- **Severity**: polish
- **Locations**: `AlbumGridView.swift:1178`; `ArtistsAndGenresView.swift:458, 530, 532, 534`; `ClassicalBrowserView.swift:134, 195, 278`; `FolderTreeView.swift:152`; `YearsAndFormatsView.swift:162, 233, 678`; `SidebarView.swift:974`; `CommandPaletteView.swift:250, 1152`
- **User impact**: Single items render `"1 tracks"`, `"1 albums"`, `"1 artists"`, `"1 movements"`, and `"1 results"` visually and in VoiceOver.
- **Concrete fix**: Introduce `SonoKeepFormatters.pluralized(_ count: Int, singular: String, plural: String)` and adopt it across all 14 sites.

### MAC-p4. Micro-copy, menu spacing, and VoiceOver value consistency
- **Severity**: polish
- **Locations**: `FilterBar.swift:262` (`"Hide suspect files"`), `AppState.swift:7382` (`"Change Surface"`), `SonoKeepAppMain.swift:1077-1087` (`"Set Loop Point A  ["`), `PreferencesView.swift:1640` (`"0.0 seconds"` when label reads `"Off"`), `AutoDJAndQueueView.swift:750` (force-unwrap `track!.album` + stray leading `" · "` when artist is empty)
- **User impact**: Small rough edges in menu typography, Undo menu wording, VoiceOver readouts, and empty-artist queue subtitles.
- **Concrete fix**: Title-case `"Hide Suspect Files"`, rename Undo action to `"Change Theme"`, replace double-space A-B loop hints with `"( [ )"` or standard subtitle formatting, announce `"Off"` for `0.0` crossfade, and safely join non-empty `[track?.artistDisplay, track?.album]` without force-unwrap.

### MAC-p5. Narrow-width clipping in `FormatsAndHiResView` row 1 and `DuplicateQualityMatrixView` 2-3 copy clusters
- **Severity**: polish
- **Locations**: `Sources/SonoKeepUI/Browser/YearsAndFormatsView.swift:498-538`; `Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:556-586`
- **User impact**: Quality-tier chips truncate at `480pt` detail width when the Right Panel is open, and 2-3 copy duplicate clusters bypass horizontal scrolling and overflow below `670pt`.
- **Concrete fix**: Wrap `QualityTier` chips in `ScrollView(.horizontal, showsIndicators: false)` while keeping trailing actions pinned, and always allow horizontal scrolling for duplicate copy columns when space is constrained.

### MAC-p6. Workspace tab overflow/context menu and `ManageLayoutsSheet` `"Active"` badge hierarchy
- **Severity**: polish
- **Locations**: `Sources/SonoKeepUI/Chrome/MainWindowView.swift:539-570`; `Sources/SonoKeepUI/Chrome/ManageLayoutsSheet.swift:149-153, 189-193`
- **User impact**: Opening 6+ workspace tabs crushes titles to ellipses with no right-click menu (`Close Tab`, `Close Other Tabs`, `Duplicate Tab`), and in `ManageLayoutsSheet` the `"Modified"` pill visually outranks plain `"Active"` text.
- **Concrete fix**: Add a tab `.contextMenu` and horizontal `ScrollView` with `minWidth: 110` above 5 tabs; style `"Active"` with `palette.accentText` on `palette.accentSoftFill` (matching `WorkspaceSettingsPane`).

### MAC-p7. Low-contrast zero counters in `LibraryHealthView` and truncated error banners in `WorkbenchNoticeBar`
- **Severity**: polish
- **Locations**: `Sources/SonoKeepUI/Workbench/LibraryHealthView.swift:163, 178`; `Sources/SonoKeepUI/Workbench/WorkbenchSharedComponents.swift:400-404`
- **User impact**: Zero counts render at `Color.secondary.opacity(0.5)` (near-invisible on Paper and Dark themes), and `WorkbenchNoticeBar` clamps multi-sentence errors at 2 lines with no tooltip.
- **Concrete fix**: Use `palette.tertiaryInk` for zero counts and allow `WorkbenchNoticeBar` text to wrap cleanly (`.fixedSize(horizontal: false, vertical: true)`) or show full text via `.help(message)`.

### MAC-p8. Double card padding, mismatched filter input sizes, and missing active-transfer Stop/tooltip in `DevicesSyncHubView`
- **Severity**: polish
- **Locations**: `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:1274-1276, 2438-2483, 2708, 2778`
- **User impact**: The iPhone Wi-Fi setup banner nests padding before `.skCard(padding: 8)`, creating uneven 20pt/16pt insets; album/artist filter fields use regular height next to `.controlSize(.small)` Clear buttons; and active iPhone transfers lack an inline Stop button (unlike Portable Sync) plus an out-of-range `"Sync Now"` tooltip.
- **Concrete fix**: Replace lines `1274-1276` with `.skCard(padding: SKTokens.space12)`, add `.controlSize(.small)` to lines `2708` and `2778`, add a `Cancel` button wired to `MacIPhoneSyncController` during active transfer, and add a clear `.help(...)` tooltip on `"Sync Now"`.

### MAC-p9. Duplicate Mix Length controls in `AutoDJView` and unlabeled secondary fields in `SmartPlaylistEditorSheet`
- **Severity**: polish
- **Locations**: `Sources/SonoKeepUI/Playlists/AutoDJAndQueueView.swift:204-269, 300-315`; `Sources/SonoKeepUI/Playlists/SmartPlaylistEditorSheet.swift:162-166, 235, 250, 416, 579-585, 643-649`
- **User impact**: `AutoDJView` stacks both a `Stepper` and an unlabeled `Slider` for `mixLength` and omits `.isSelected` traits on seed buttons; `SmartPlaylistEditorSheet` omits contextual VoiceOver labels on Limit, Custom Key, and `.between` Max fields and uses `.tertiary` for `caption2` previews.
- **Concrete fix**: Keep one labeled `Slider` with `.accessibilityValue("\(mixLength) tracks")`, add `.isSelected` on seed rows, label the three Smart Playlist fields (`"Limit amount"`, `"Custom field key"`, `"Maximum value"`), and raise preview labels to `palette.secondaryInk`.

---

## Top 10 Highest-Leverage Craft Polish Opportunities (Apple Design Award Bar)

1. **Unify Presentation Theming & Prominent Button Tints Once (`SKTokens` + `.skThemedPresentation`)**: Fixing `SKTokens.buttonFillColor`/`buttonTint` for `Studio Mono + System`, switching all 13 `.tint(palette.accent)` button/container sites to `palette.buttonTint`, and introducing one `.skThemedPresentation(appState:)` helper for every popover, sheet, Help window, Mini Player, and Digital Booklet eliminates every dark-mode contrast failure and theme discontinuity in a single pass.
2. **Finish the `SKTokens` Adoption Sweep via Shared Primitives (`SKSearchField`, `SKMasterListRow`, `WorkbenchSharedComponents`)**: Updating `WorkbenchSharedComponents.swift`, `WaveformSeekbarView`, `EQAndDSPView`, `CommandPaletteView`, `FilterBar`, and extracting shared `SKSearchField` / `SKMasterListRow` components for all 5 split-pane browsers immediately brings all 30 remaining views into 100% harmony across all 4 themes x 5 accents and `skTextSize`.
3. **Make the Output Popover an Honest, Unified Audiophile Instrument**: Embed the orphaned `SignalPathPopoverView` directly inside `AudioOutputPopoverView`, replace fake LAN multi-room checkboxes with clear read-only status rows, and surface live Exclusive Mode acquisition status plus saved disconnected USB DACs. This aligns the transport bar's signature feature with SonoKeep's bit-perfect promise.
4. **Upgrade Settings into a True macOS-Native Searchable Experience**: Route `Cmd+F` to Settings Search when Settings is key, fix arrow-key pane stepping, synchronize `Sources` jump-to-section scrolling with a subtle 1.2s accent pulse on the target card, add managed-folder confirmation + live path preview, and debounce Audio slider saves so keyboard and VoiceOver edits always stick.
5. **Make 500k Keyboard & Virtualized Browsing Genuinely Instant End-to-End**: Fix the `Cmd+A` cache loop and `selectedTracks.count` MainActor sort, add `customTracksRevision` equality short-circuiting, implement `typeSelectStringFor:row:` on `TrackTableView`, complete virtualized `Cmd+L` reveal + column projections + `FilterBar`/Sidebar parity, and eliminate `End`-key full-grid materialization in `AlbumGridView`.
6. **Protect User Libraries with Safe Multi-Value Tag Deltas & Universal Confirmation Boundaries**: Upgrade `InspectorDrawerView`'s `MultiValueChipEditor` to emit `MultiValueOperation.add`/`.remove` for mixed selections, fix `ImportWizardSheet` non-Apple Music path merging, move Undo closures off detached View structs, and confirm every disk-moving or pipeline-deleting action (`TagWritePolicyBadge`, `Execute Moves`, Action Groups, Virtual Tags, Managed Mode, sidecar overwrites).
7. **Add One Shared `WorkbenchBatchProgressBar` with Real Progress & Cancel**: Replace frozen 15% bars and uninterruptible multi-minute tasks across ReplayGain, Format Converter, CUE Splitter, AccurateRip, Relinker, Duplicate Scan, Digital Mixtape export, and Spotlight reindex with one calm, honest progress-and-cancel bar.
8. **Achieve First-Class Keyboard & VoiceOver Parity Across Custom Instruments**: Add `.focusable()`, arrow-key stepping, and VoiceOver actions to `WaveformSeekbarView`, `VerticalEQFader`, `SpectrogramSheetView`'s scrub bar, `AlbumGridCard`, and all 6 `CollectionInsightsView` charts, and remove every `Toggle("")` and `.combine` VoiceOver trap.
9. **Synchronize Menu Bar, Command Palette, and Help Into One Truth**: Wire the 4 stubbed Command Palette actions, add `openOrFrontBrowserWindow()` to all menu commands, and generate `SonoKeepHelpView`'s `ShortcutCatalog` alongside actual menu bindings (recovering all 14 missing shortcuts and fixing `⌃⌘S`, `Right Panel`, and `Workbench`).
10. **Polish the Heirloom & Publishing Details**: Fix `Album Notes` Clear-blur race + collapsed dirty indicator + length caps, export fully labeled Retina `Spectrogram` PNGs with deterministic canvas contrast, omit `"0% bit-perfect"` from `Year in Review` cards when unrecorded, and scrub all remaining SQL/CLI jargon (`PRAGMA`, `.sktagbak`, `ffmpeg`), 14 pluralization bugs, and shortcut-glyph mismatches.
