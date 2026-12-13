# SonoKeep Cross-Platform Consistency, Craft Coherence & Public Story Audit

**Scope:** macOS (`Sources/SonoKeepUI/`, `Sources/SonoKeepCore/`, `Sources/SonoKeepApp/`), iPhone & iPad (`iOS/Sources/`, `iOS/project.yml`, `iOS/SonoKeep.storekit`), and Public Story (`README.md`, `website/`, `press-kit/`, `docs/SKS2_PROTOCOL.md`).  
**Mode:** Read-only code, token, contrast, interaction, and copy audit against current working tree (including uncommitted macOS Settings/Appearance, iOS 17 floor, Heirloom features, and website changes).

---

## Executive Summary

SonoKeep shares a strong architectural core (`SonoKeepCore`, `SonoKeepMetadata`, `SonoKeepAudio`, `SonoKeepSync`), uses zero banned marketing words (`seamless`, `powerful`, `elevate`, `reimagined`) in app UI strings, and ships genuine cross-platform features across macOS 14+, iOS 17.0+, and iPadOS 17.0+.

However, rapid parallel work on the macOS Appearance overhaul, iOS/iPadOS 17.0+ mobile suite, and website preview refresh has created significant cross-platform drift in four areas:

1. **Color, Contrast & Theme Parity:** macOS `SKTokens.swift` was overhauled with adaptive dark-mode button fills and cool architectural surfaces, while iOS `MobileDesignTokens.swift` still uses the older warm RGB values and applies pastel dark-mode foreground accents as SwiftUI `.tint(...)` across 19+ `.borderedProminent` buttons (failing WCAG AA down to **1.88:1** to **2.71:1**). Inside iOS itself, `SupporterStoreManager.swift` (`MobileCosmeticColors`) disagrees with `MobileDesignTokens.swift` on all 6 Supporter accents and renders inaccurate theme preview tiles.
2. **Broken Link, Data Loss & Parity Gaps:** iOS Settings links to `https://sonokeep.audio/privacy` instead of `https://sonokeep.com/privacy`. `MobileTagEditorSheet` loads synced LRC lyrics when plain lyrics are empty but only writes `lyricsPlain`, so editing or clearing synced lyrics silently fails. Local Album Notes have a compilation key mismatch between Mac and iOS, split storage across Sandbox vs App Group on iOS, and zero sync or Markdown export UI. Search ranking is split (fuzzy typo-tolerant on iOS/iPadOS, structured exact-only on macOS).
3. **Copy, Terminology & Destructive Dialog Drift:** `Songs` vs `Tracks`, `Loudness Leveling` vs `ReplayGain`, `Library Only` vs stale `Read-Only Library` (`DevicesSyncHubView.swift:2640`), `Graphite` vs `Graphite Dark`, `Clear Note` vs `Delete Note`, `Open iOS Settings` on iPad, mismatched Mac/iOS pairing instructions, 144 raw `error.localizedDescription` exposures, and raw filesystem/SQLite `PRAGMA` leaks in Mac status banners.
4. **Public Story Lag:** The uncommitted `website/` refresh added iPhone/iPad galleries and Needle Drop, but still describes iPhone, iPad, and Direct Wi-Fi Sync as "in preview" / "still to come" across 13 files, while `README.md` and `press-kit/` still state iPhone sync "is not in SonoKeep yet." Zero public files mention the iOS/iPadOS 17.0+ floor, `$14.99` Family Sharing cosmetics-only Supporter, Digital Mixtape, Streaming Playlist Matcher, Local Album Notes, open `SKS2` protocol, redesigned Mac Settings, or Android "Coming Soon".

### Severity Counts

| Severity | Count | Finding IDs |
| --- | ---: | --- |
| **Blocker** | 4 | `XPL-B1`, `XPL-B2`, `XPL-B3`, `XPL-B4` |
| **Major** | 10 | `XPL-M1`, `XPL-M2`, `XPL-M3`, `XPL-M4`, `XPL-M5`, `XPL-M6`, `XPL-M7`, `XPL-M8`, `XPL-M9`, `XPL-M10` |
| **Minor** | 8 | `XPL-m1`, `XPL-m2`, `XPL-m3`, `XPL-m4`, `XPL-m5`, `XPL-m6`, `XPL-m7`, `XPL-m8` |
| **Polish** | 4 | `XPL-p1`, `XPL-p2`, `XPL-p3`, `XPL-p4` |
| **Total** | **26** | |

---

## Parity Table 1: Color, Theme & Accent Tokens (Exact RGB / Hex & WCAG 2.1 Contrast)

### 1A. Free Accents (All 5 Free on Mac, iPhone, and iPad)

| Accent | Role | macOS (`SKTokens.swift:79-173`) | iOS/iPadOS (`MobileDesignTokens.swift:238-289`) | iOS `MobileCosmeticColors` (`SupporterStoreManager.swift:11-36`) | Contrast & Parity Verdict |
| --- | --- | --- | --- | --- | --- |
| **System** | Light/Dark fg & fill | `NSColor.linkColor` / `controlAccentColor` (`buttonTint = nil`) | `Color.accentColor` (`accentTint = nil`) | `Color.accentColor` | Matches except `Studio Mono` on iOS leaves `accentTint = nil` (paints iOS blue on toggles/controls). |
| **Vermilion** | Light fg | `#BE3E0C` (190,62,12) | `#C2430E` (194,67,14) | `#C2430E` (194,67,14) | **Drift:** Mac 4.92:1 on Mac Paper; iOS 4.53:1 on iOS Paper. |
| **Vermilion** | Light button fill | `#C2410E` (194,65,14) (5.18:1 white) | `#C2430E` (194,67,14) (5.12:1 white) | Same as fg | Slight drift (2 green units). |
| **Vermilion** | Dark fg | `#F57C44` (245,124,68) (5.82:1 on surf) | `#F57A42` (245,122,66) (5.74:1 on surf) | `#F57A42` (245,122,66) | **Blocker on iOS:** Used as `.tint()` for `.borderedProminent` buttons -> **2.71:1** white-on-tint (FAIL). |
| **Vermilion** | Dark button fill | `#CD4711` (205,71,17) (4.66:1 white) | `#C2430E` (static light fill, unused by buttons) | None | **Drift:** iOS has no adaptive dark button fill. |
| **Slate Blue** | Light fg | `#265792` (38,87,146) (6.67:1 on Paper) | `#335C8E` (51,92,142) (6.08:1 on Paper) | `#335C8E` (51,92,142) | **Drift:** Distinctly duller hue on iOS (+13R, +5G, -4B). |
| **Slate Blue** | Light button fill | `#295D9B` (41,93,155) (6.70:1 white) | `#335C8E` (51,92,142) (6.86:1 white) | Same as fg | **Drift.** |
| **Slate Blue** | Dark fg | `#72AEF4` (114,174,244) (6.72:1 on surf) | `#79A8DC` (121,168,220) (6.26:1 on surf) | `#79A8DC` (121,168,220) | **Blocker on iOS:** Used as `.tint()` -> **2.49:1** white-on-tint (FAIL). |
| **Slate Blue** | Dark button fill | `#2F6EC0` (47,110,192) (5.11:1 white) | `#335C8E` (static light fill; 2.27:1 vs dark surf) | None | **Drift:** No dark button fill on iOS. |
| **Forest** | Light fg | `#1B6242` (27,98,66) (6.65:1 on Paper) | `#286147` (40,97,71) (6.44:1 on Paper) | `#286147` (40,97,71) | **Drift:** iOS is muddier (+13R, -1G, +5B). |
| **Forest** | Light button fill | `#1F6B49` (31,107,73) (6.45:1 white) | `#286147` (40,97,71) (7.26:1 white) | Same as fg | **Drift.** |
| **Forest** | Dark fg | `#5AC595` (90,197,149) (7.30:1 on surf) | `#6BB894` (107,184,148) (6.60:1 on surf) | `#6BB894` (107,184,148) | **Blocker on iOS:** Used as `.tint()` -> **2.36:1** white-on-tint (FAIL). |
| **Forest** | Dark button fill | `#1E7B52` (30,123,82) (5.24:1 white) | `#286147` (static light fill; 2.14:1 vs dark surf) | None | **Drift:** No dark button fill on iOS. |
| **Graphite** | Light fg | `#44474C` (68,71,76) (cool slate, 8.48:1) | `#4B4B49` (75,75,73) (warm olive-gray, 7.75:1) | `#4B4B49` (75,75,73) | **Hue temperature mismatch:** Cool slate on Mac vs warm taupe-gray on iOS. |
| **Graphite** | Light button fill | `#484B50` (72,75,80) (8.76:1 white) | `#4B4B49` (75,75,73) (8.74:1 white) | Same as fg | **Hue temperature mismatch.** |
| **Graphite** | Dark fg | `#C0C3CA` (192,195,202) (cool silver, 8.82:1) | `#B8B6B0` (184,182,176) (warm beige, 7.67:1) | `#B8B6B0` (184,182,176) | **Blocker on iOS:** Used as `.tint()` -> **2.03:1** white-on-tint (FAIL). Mac Sync (`DevicesSyncHubView.swift:2297`) also uses `palette.accent` -> **1.77:1** (FAIL). |
| **Graphite** | Dark button fill | `#686D76` (104,109,118) (5.20:1 white) | `#4B4B49` (static light fill; **1.78:1** vs dark surf) | None | **Drift:** Static fill nearly invisible on dark surfaces. |

### 1B. Free Themes (All 4 Free on Mac, iPhone, and iPad)

| Theme Preset | Display Name (Mac vs iOS) | Surface Role | macOS (`SKTokens.swift:200-559`) | iOS (`MobileDesignTokens.swift:400-498`) | iOS Preview Swatch (`SupporterStoreManager.swift:140-158`) | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| `.studio` | `Studio` vs `Studio` | Canvas / Surface / Ink | `.windowBackgroundColor` / `.controlBackgroundColor` / `.labelColor` | `.systemBackground` / `.secondarySystemGroupedBackground` / `.label` | `.systemBackground` / `.secondarySystemBackground` | Aligned native adaptive. Note Mac `surfaceNSColor` (`SKTokens.swift:384`) uses `.textBackgroundColor` while `Palette.surface` (`537`) uses `.controlBackgroundColor`. |
| `.braunPaper` | `Paper` vs `Paper` | Canvas / Surface / Ink / Hairline | `#F6F4EE` / `#FDFCF9` / `#1C1B19` / `ink 0.14` | `#F3F1EC` / `#F9F8F4` / `#1C1C1A` / `ink 0.18` | `#F7F5ED` (0.97,0.96,0.93) / `#EDE8DE` (0.93,0.91,0.87) | **Drift:** iOS palette is darker/warmer than Mac; iOS preview swatch **inverts** surface darker than canvas. Light `tertiaryInk` (0.60) is **4.38:1** Mac / **4.32:1** iOS (< 4.5:1 AA). |
| `.braunGraphite` | `Graphite` vs `Graphite Dark` (VoiceOver: `Graphite`) | Canvas / Surface / Ink / Hairline | `#18191B` / `#222427` / `#ECEEF0` (cool charcoal) / `white 0.13` | `#1B1B1A` / `#242422` / `#EDEBE6` (warm brown-gray) / `ink 0.18` | `#242629` (0.14,0.15,0.16) / `#36383D` (0.21,0.22,0.24) | **Name + Temperature Drift:** Mac cool charcoal vs iOS warm dark; iOS swatch uses cooler/lighter grays than iOS palette; iOS overrides visible name to `Graphite Dark` while VoiceOver/state say `Graphite`. |
| `.studioMono` | `Studio Mono` vs `Studio Mono` | Canvas / Surface / Ink / Hairline | Light `#F4F4F3`/`#FFFFFF`/`#141414`; Dark `#161616`/`#202020`/`#F0F0F0`; hairline `0.16`/`0.18` | Identical to `.studio` (`.systemBackground`/`.secondarySystemGroupedBackground`/`.label`) | Hardcoded dark `#1C1C1C` (0.11) / `#2E2E2E` (0.18) | **Drift:** iOS lacks Mac's pure monochrome custom surfaces, keeps `accentTint = nil` (iOS blue controls!), and preview swatch shows dark-only even in Light mode. |

### 1C. iOS Internal Drift: Supporter Accents & Semantic Status Colors

| Token | `MobileDesignTokens.swift` | `SupporterStoreManager.swift` (`MobileCosmeticColors`) | macOS `SKTokens.swift` | Verdict |
| --- | --- | --- | --- | --- |
| Supporter **Amber** | L `#9A5B00` (154,91,0) / D `#F0B24A` (240,178,74) | L `#9C5E0C` (156,94,12) / D `#EBAE40` (235,174,64) | N/A | **Mismatch + WCAG FAIL:** `MobileCosmeticColors` light `#9C5E0C` is **4.37:1** on Sepia Tape; dark `.tint()` `#F0B24A` is **1.88:1** with white text. |
| Supporter **Cobalt** | L `#1F4FA3` (31,79,163) / D `#76A5F8` (118,165,248) | L `#1E4EA8` (30,78,168) / D `#6EA2F5` (110,162,245) | N/A | **Mismatch** + dark `.tint()` **2.47:1** with white text. |
| Supporter **Rosewood** | L `#8E2E42` (142,46,66) / D `#E58096` (229,128,150) | L `#98344A` (152,52,74) / D `#E67E94` (230,126,148) | N/A | **Mismatch** + dark `.tint()` **2.67:1** with white text. |
| Supporter **Sage** | L `#3C6650` (60,102,80) / D `#88BA9F` (136,186,159) | L `#426C4E` (66,108,78) / D `#8ABC98` (138,188,152) | N/A | **Mismatch** + dark `.tint()` **2.19:1** with white text. |
| Supporter **Copper** | L `#994922` (153,73,34) / D `#E49166` (228,145,102) | L `#9E4C28` (158,76,40) / D `#E49068` (228,144,104) | N/A | **Mismatch** + dark `.tint()` **2.46:1** with white text. |
| Supporter **Plum** | L `#693678` (105,54,120) / D `#C38ED3` (195,142,211) | L `#743886` (116,56,134) / D `#C48AD6` (196,138,214) | N/A | **Mismatch** + dark `.tint()` **2.58:1** with white text. |
| **Critical Red** | L `#B91C1C` / D `#FF736B` (`221-226`) | Raw `.red` in `SupporterView.swift:136` | L `#B91C1C` / D `#FF736B` (`28-29`) | Token RGB matches Mac/iOS, but 8 views bypass it with raw `.red` or `SKTokens.criticalColor`. |
| **Caution Amber** | L `#8A5A00` / D `#E5AE32` (`228-233`) | N/A | Text L `#8A5A00` / D `#E5AE32`; Fill `#C48A10` (`45-48`) | Text tokens match, but Mac `cautionTextColor` (`456`) misses `.vibrantDark`/`.accessibilityHighContrastDarkAqua`; `MacSyncDetailView.swift:400` uses raw `.orange`. |
| **Selection Fill / Soft Wash** | Missing on `MobileThemePalette` | N/A | `selectionBackground`, `selectionUnfocusedBackground`, `accentSoftFill`, `selectionBorder` (`269-361`) | **Parity gap:** iOS has no semantic selection/soft-wash tokens. |

---

## Parity Table 2: Terminology, Micro-Copy & Destructive Dialog Drift

| Concept | macOS | iPhone | iPad | Drift / Issue |
| --- | --- | --- | --- | --- |
| **Primary Track Noun** | `All Tracks` (`NavigationModels.swift:43`), `tracks` (496 strings); layout named `Songs` (`LayoutAndPreferences.swift:91`) | `Songs` (`SongsListView.swift:168`), but `tracks` in `MobilePlaybackSettingsView.swift:104,142,227`, `CarPlayTemplateBuilder.swift:379,386`, `QueueAndSavedQueuesSheet.swift:102,376`, `MacSyncDetailView.swift:119` | `Songs` in sidebar/table, but `tracks` in `IPadNowPlayingSplitView.swift:963,1144` (plus `"1 tracks"` bug) | Mixed `Songs` and `Tracks` inside all 3 platforms. |
| **Volume Normalization** | `ReplayGain` / `ReplayGain Mode` (`PreferencesView.swift:1682-1753`, `EQAndDSPView.swift:587`) | `Loudness Leveling` (`MobilePlaybackSettingsView.swift:103`), `ReplayGain %+.1f dB` (`NowPlayingView.swift:341`), `Has ReplayGain` (`SmartPlaylistEditorView.swift:490`) | Same as iPhone | Settings label diverges (`Loudness Leveling` vs `ReplayGain`) while badge/rule keep `ReplayGain`. |
| **Read-Only Tag Mode** | `Library Only` (`PreferencesView.swift:357`, `InspectorDrawerView.swift:364`) vs stale **`Read-Only Library`** (`DevicesSyncHubView.swift:2640`) | `"your Mac's tag-writing setting"` (`MobileTagEditorSheet.swift:349`) | Same as iPhone | Stale `Read-Only Library` string in Mac Devices hub; iOS never names `Library Only` / `Safe Tag Writing`. |
| **Adding Music** | `Add Music Folder…` (`SidebarView.swift:220`), `Add Folder…` (`PreferencesView.swift:1146`) | `Add Music` (`MobileSettingsView.swift:260`, `ImportHubView.swift:221`), `Import Audio Files` (`ImportHubView.swift:59`), `From your Mac` (`MobileHomeView.swift:98`) | `Add Music` (`IPadWorkspaceView.swift:35,283`), `From your Mac` (`EmptyLibraryView.swift:58`) | Consistent `Add Music` on mobile, but lowercase `your` in `From your Mac` next to Title Case `From Files` (`MobileLibraryView.swift:61,67`). |
| **Destructive Removal** | `Remove from Library…` (`TrackTableView.swift:493`); `Remove Source & Delete Tracks` (`SidebarView.swift:578`) vs `Remove Source & Delete From Library` (`PreferencesView.swift:1224`) | `Remove from Device` (`AlbumDetailView.swift:473`, `SongsListView.swift:258`), `Unlink and Remove from Library` (`ImportHubView.swift:261`) | Same as iPhone | 4 different phrasing patterns for non-destructive vs local-copy removal; capitalized `From` in `PreferencesView.swift:1224`. |
| **Batch Mixed Fields** | `<Multiple Values>` (`InspectorDrawerView.swift:1006,1242`); subtitle `"Mixed fields preserved unless edited"` (`342`) | `Multiple values` (`MobileTagEditorSheet.swift:299`) AND `Mixed` (`361,384`) AND `Different lyrics across selected songs` (`323`) | Same as iPhone | Inconsistent even within the same mobile Tag Editor form. |
| **Queue & Saved Queues** | `Up Next` / `Play Queue` / `Queue & History`; `Clear` (no confirm, `AutoDJAndQueueView.swift:694`); `Queue is Empty` (`709`); no Saved Queues | `Queue` / `Up Next` / `Saved Queues`; `Clear Queue` (confirms, `QueueAndSavedQueuesSheet.swift:84`); `Save Queue` (`90`); `Delete "Name"` (`130`); `Queue Is Empty` (`154`) | `Up Next` / `Saved Queues`; **no Clear Queue**; `Save Queue` button (`IPadNowPlayingSplitView.swift:970`) opens `Save Current Queue` alert (`1061`); `Delete Name` unquoted (`1195`) | Three-way copy and behavior drift across Mac, iPhone, and iPad. |
| **Album Notes** | `Album Notes` (`InspectorDrawerView.swift:2933`); fields `Where acquired`, `Personal notes`; destructive `Clear…` -> `Clear Note` (`3017-3020`) | `Album Notes` (`AlbumDetailView.swift:216,553`); fields `Where Acquired`, `Personal Notes`; destructive `Delete Note` (`549,574`) | Same as iPhone | Label casing (`Where acquired` vs `Where Acquired`) and destructive verb (`Clear Note` vs `Delete Note`) drift. |
| **Digital Mixtape & Matcher** | `Export Digital Mixtape`, `Match Streaming Playlist` (`ImportExportView.swift:16,18,646,813`) | Not present (Mac-only workbench tools) | Not present | Consistent on Mac; completely absent from README/website/press-kit. |
| **Charter & GitHub CTA** | Section `Your music and privacy` (`PreferencesView.swift:2881`); button `View on GitHub` (`2925`) | No Charter in About (Privacy rows under `Storage & Privacy`); link `Star on GitHub` (`MobileSettingsView.swift:504`) | Same as iPhone | Website (`SiteFooter.tsx:33`) and iOS say `Star on GitHub`; Mac says `View on GitHub` and drops the `SonoKeep Charter` heading. |
| **Supporter Wording** | Not shown (Mac is 100% free) | `AppearanceCopy` (`MobileAppearanceSettingsView.swift:5-8`) reused in `SupporterView.swift:84`, missing Oxford comma; `iOS/SonoKeep.storekit:23` uses banned `"free forever"` | Same as iPhone | `SupporterView` vs `MobileAppearanceSettingsView` duplicate pickers with mismatched section names, order, and swatch colors. |
| **Banned Words / Emoji / Exclamation** | 0 banned words; 1 exclamation (`NewMusicInboxView.swift:1342` `"Tags !"`); 32 Unicode dingbats (`⚠`, `✓`, `✕`, `★`, `♪`) | 0 banned words; 0 exclamations; 0 emoji | 0 banned words; 0 exclamations; 0 emoji | Clean on banned words and mobile chrome; clean up `"Tags !"` and raw `⚠` on Mac. |

---

## Parity Table 3: Feature & Data-Model Parity Across Platforms

| Feature Area | macOS | iPhone | iPad | Key Parity / Data-Model Findings |
| --- | --- | --- | --- | --- |
| **Smart Playlists** | `SmartPlaylistEditorSheet.swift`: 49 fields in 5 sections, nested AND/OR groups, numeric `.isEmpty`/`.isNotEmpty`, `.integrity` hints, raw 0-100 rating input, live 6-track preview + duration, no validation/discard confirm | `SmartPlaylistEditorView.swift`: 49 fields in flat ungrouped menu, nested groups via NavigationLink, star rating picker, validation + discard confirm, `Stepper`-only limit, no sample track preview | Same as iPhone | 16 field display names differ; iOS drops `.isEmpty`/`.isNotEmpty` on numeric fields and misconfigures `.integrity` operators (`XPL-M4`). |
| **Album Notes** | `InspectorDrawerView.swift`: inline collapsible drawer per track; keys by `canonicalAlbumKey(for: track)`; writes `LocalAlbumNotesStore.shared` (ignoring `appDataDirectory`); no Markdown export UI | `AlbumDetailView.swift`: footer card + editor sheet; keys by `album.id` (`GroupedAlbum`); writes Sandbox `Application Support/SonoKeep` (not App Group); no Markdown export UI | Same as iPhone (lacks `.mobilePresentationSizingForm()`) | Key mismatch on partially-flagged compilations; iOS stores outside App Group and unmeasured by Storage settings; zero Wi-Fi sync (`XPL-M2`). |
| **Tag Editing** | `InspectorDrawerView.swift`: 34+ fields (incl. classical, sort, custom), `;` chip editor, multi-kind artwork, plain + synced LRC lyrics, unsaved-change alert | `MobileTagEditorSheet.swift`: 13 fields (no classical/comment/grouping), `;` parser with no UI hint, front cover art, no discard confirm | Same as iPhone (`.mobilePresentationSizingPage()`) | Editing/clearing synced LRC lyrics silently fails on iPhone/iPad (`XPL-B3`); missing discard guard and classical fields (`XPL-M8`). |
| **Search Ranking** | `SearchQueryParser` structured operators (`artist:`, `dr>=10`, `hires:true`, `has:replaygain`) + SQLite FTS5 / substring; zero fuzzy/typo/phonetic matching | `FuzzyLibrarySearchIndex` (`FuzzySearchMatcher`): Damerau-Levenshtein typos + phonetic + diacritics across 6 categories + Top Result; zero structured operators | Same engine as iPhone + 2-column wide layout | Completely different search algorithms on Mac vs mobile (`XPL-M5`). |
| **Playback Queue / Saved Queues** | `PlayQueueView`: Up Next + Listening History + `Save as Playlist…` + instant `Clear` (no confirm); **no Saved Queues** | `QueueAndSavedQueuesSheet`: segmented Up Next (`Before This Song` / `Now Playing` / `Up Next`) + Saved Queues + `Clear Queue` confirm | `IPadNowPlayingSplitView`: flat Up Next (**no Clear Queue**) + Saved Queues (`"1 tracks"` bug, unquoted delete, comma artist join) | Mac lacks Saved Queues; iPad lacks Clear Queue; iPhone/iPad copy and list structure diverge (`XPL-M6`). |
| **Mac-to-iOS Sync** | `DevicesSyncHubView`: tab named `Your iPhone`, button `Pair New iPhone or iPad`, stale `Read-Only Library` copy, 6 fixed Space Limit presets (max 128 GB), `.tint(palette.accent)` button bug | `MacSyncDetailView` + `MacSyncPairingSheet` + `MobileSyncScopeEditorView`: raw `.green`/`.red`/`.orange`, `1...512` GB slider, `Open iOS Settings` | Same as iPhone (shows `"Open iOS Settings"` on iPad!) | Mutual pairing instruction mismatch, space limit truncation >128 GB on Mac, iPad OS-name error (`XPL-M3`, `XPL-m3`). |

---

## Parity Table 4: Public Story & Docs Drift (`README.md`, `website/`, `press-kit/`)

**What the uncommitted `website/` changes (28 files) already updated:**
- Rebuilt homepage (`website/src/app/page.tsx`, `HeroStage.tsx`, `AppPreview.tsx`, `LaunchFilm.tsx`) with interactive browser audio player, 40-second Needle Drop film, and iPhone/iPad/Mac screenshot galleries.
- Upgraded `website/src/app/features/page.tsx`, `press-kit/page.tsx`, `support/page.tsx`, `faq/page.tsx`, `faqs.ts`, `compare.ts`, `llms.txt`, and `verify.mjs` from "iPhone sync is not in SonoKeep yet" to "iPhone and iPad apps are in preview."
- Added `Star on GitHub` footer link (`SiteFooter.tsx:33`) and zero em/en dashes enforcement (`verify.mjs:137-138`).

**What is STILL stale, contradictory, or missing across public surfaces:**

| Truth Claim (Verified in Code) | `README.md` | `website/` (Uncommitted State) | `press-kit/` (`FACT_SHEET.md`, `PRESS_RELEASE.md`, `README.md`) | Status |
| --- | --- | --- | --- | --- |
| **iOS / iPadOS 17.0+ floor** (`Package.swift:12`, `iOS/project.yml:5,13,29`) | Missing (Mac-only) | **0 mentions** for SonoKeep (`seo.ts:135` & `verify.mjs:317` hardcode `"macOS 14.0 or later"` only) | Missing (Mac-only) | **Stale** |
| **Mac + iPhone + iPad + Direct Wi-Fi Sync built (no longer "not yet")** | **Contradicted** (`README.md:69`: "It is not in SonoKeep yet") | **Still marked "in preview" / "still to come"** across 13 files (`page.tsx:64`, `compare.ts:56,320`, `faqs.ts:5`, `features/page.tsx:60,496`, `changelog/page.tsx:132`, `support/page.tsx:64`, `press-kit/page.tsx:222`, both guides, `llms.txt:3,11`, `AppPreview.tsx:12,124`, `verify.mjs:364`) | **Contradicted** (`FACT_SHEET.md:13`, `PRESS_RELEASE.md:37`: "It is not in SonoKeep yet") | **Stale / Contradictory** |
| **Redesigned Mac Settings & Appearance** (`PreferencesView.swift`, `SettingsNavigation.swift`) | Missing | Missing (`changelog/page.tsx` and `features/page.tsx` stop at 1.1.0) | Missing | **Missing** |
| **Digital Mixtape** (`ImportExportView.swift:18,813`) | Missing (0 hits) | Missing (0 hits) | Missing (0 hits) | **Missing** |
| **Streaming Playlist Matcher** (`ImportExportView.swift:16,646`) | Missing (0 hits) | Missing (0 hits) | Missing (0 hits) | **Missing** |
| **Local Album Notes** (`LocalAlbumNotesStore.swift`, `InspectorDrawerView.swift`, `AlbumDetailView.swift`) | Missing (0 hits) | Missing (0 hits) | Missing (0 hits) | **Missing** |
| **Open `SKS2` Sync Protocol Spec** (`docs/SKS2_PROTOCOL.md`) | Missing (0 hits; `README.md:89` omits `SonoKeepSync` module) | Missing (0 hits) | Missing (0 hits) | **Missing** |
| **`$14.99` Family Sharing cosmetics-only iOS Supporter** (`iOS/SonoKeep.storekit:18-23`, `SupporterStoreManager.swift:315`) | Missing (0 hits) | Missing (0 hits; `compare.ts:78` & `faqs.ts:15` omit optional iOS Supporter) | Missing (0 hits) | **Missing** |
| **Android `"Coming Soon"` left honest** (`DevicesSyncHubView.swift:24`) | Missing (0 hits) | Missing (0 hits for SonoKeep) | Missing (0 hits) | **Missing** |
| **Version alignment** (`iOS/project.yml:15` is `1.2.0`; `scripts/package-app.sh:35` is `1.1.0`) | `1.1` / `1.1.0` | `1.1.0` across `page.tsx:17`, `changelog/page.tsx:25`, `press-kit/page.tsx:28`, `llms.txt:13`, `verify.mjs:485` | `1.1.0` (`PRESS_RELEASE.md:3`: "Version 1.0 in App Store Review") | **Version Drift** |

---

## Concrete Findings

### Blockers

#### `XPL-B1`: Dark-Mode Prominent Buttons Fail WCAG AA Contrast on iPhone, iPad, and Mac Sync
- **Locations:**
  - `iOS/Sources/Design/MobileDesignTokens.swift:266-279, 310-325, 343-360, 424-449, 757`
  - `iOS/Sources/Store/SupporterStoreManager.swift:42`
  - `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:2296-2297`
- **Problem:**
  - `MobileThemeModifier` sets `.tint(resolved.accentTint)` using the bright dark-mode foreground color (`#F57A42`, `#79A8DC`, `#6BB894`, `#B8B6B0`, `#F0B24A`, etc.). Every `.buttonStyle(.borderedProminent)` button on iPhone and iPad (19 call sites across Home, Library, Album Detail, Playlists, Sync, Wi-Fi Transfer, and iPad Now Playing) renders white text over `.tint`, dropping contrast to **2.71:1** (Vermilion), **2.49:1** (Slate Blue), **2.36:1** (Forest), **2.03:1** (Graphite), and **1.88:1** (Supporter Amber), failing WCAG AA 4.5:1.
  - Meanwhile `MobileDesignTokens.accentButtonFill(for:)` is static light-mode only (Graphite `#4B4B49` is **1.78:1** against Graphite Dark surface `#242422`) and is not wired into `.tint(...)`.
  - In `Studio Mono` with `System` accent (`MobileDesignTokens.swift:350-353, 424-437`), `accentTint` stays `nil`, painting default iOS blue on toggles and buttons instead of monochrome.
  - On Mac, `DevicesSyncHubView.swift:2296-2297` forces `.tint(palette.accent)` on `.buttonStyle(.borderedProminent)`, overriding the window's WCAG-safe `palette.buttonTint` and dropping Graphite dark-mode button contrast to **1.77:1**.
  - `MobileCosmeticColors.color(for: .amber)` (`SupporterStoreManager.swift:42`) uses light `#9C5E0C`, which is **4.37:1** on `Sepia Tape` (`#F1EADE`), below WCAG AA 4.5:1.
- **Exact Fix:**
  1. Port macOS `SKTokens.swift:79-124` adaptive button fill architecture into `MobileDesignTokens.swift`: define adaptive Light/Dark `accentButtonFill(for:)` pairs verified >= 4.65:1 against white text (matching `SKTokens` exact light/dark fill RGBs for the 5 free accents and adding dark-mode white-safe fills for the 6 Supporter accents).
  2. In `MobileThemeModifier` (`MobileDesignTokens.swift:757`), apply `.tint(resolved.buttonTint)` where `buttonTint` uses `resolved.accentButtonFill` for custom accents and `Color(uiColor: .label)` with contrasting button foreground for `Studio Mono` + `System`, while icons/text/checkmarks continue reading `palette.accentColor`.
  3. On Mac `DevicesSyncHubView.swift:2297`, replace `.tint(palette.accent)` with `.tint(palette.buttonTint)` (or remove the explicit `.tint` to inherit the window's `palette.buttonTint`).
  4. Delete the duplicate color tables in `SupporterStoreManager.swift:9-54` (`MobileCosmeticColors.color`) and delegate directly to `MobileDesignTokens`.

#### `XPL-B2`: Broken Privacy Policy Link Domain in iOS/iPadOS Settings (`sonokeep.audio` vs `sonokeep.com`)
- **Location:** `iOS/Sources/Settings/MobileSettingsView.swift:516`
- **Problem:** iOS/iPadOS Settings opens `https://sonokeep.audio/privacy`, whereas macOS (`Sources/SonoKeepApp/SonoKeepAppMain.swift:1200`, `Sources/SonoKeepUI/Support/SonoKeepHelpView.swift:205`), `README.md:12`, `website/src/lib/seo.ts:3`, and `press-kit/FACT_SHEET.md:61` all point to `https://sonokeep.com/privacy`. `audio.sonokeep` is only the reverse-DNS bundle identifier prefix, not the live website domain.
- **Exact Fix:** Change `iOS/Sources/Settings/MobileSettingsView.swift:516` from `URL(string: "https://sonokeep.audio/privacy")` to `URL(string: "https://sonokeep.com/privacy")`.

#### `XPL-B3`: Mobile Tag Editor Silently Fails to Edit or Clear Synced LRC Lyrics
- **Locations:**
  - `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:400-408, 497-500`
  - `iOS/Sources/Library/MobileLibraryStore.swift:889-894`
  - `iOS/Sources/Playback/LyricsView.swift:50-54`
- **Problem:** When a track has synced LRC lyrics (`lyricsSyncedLRC`) and no plain lyrics (`lyricsPlain == nil`), `MobileTagEditorSheet.swift:405` populates the editor with `loaded.syncedLRC`. Saving writes ONLY `draft.lyricsPlain`, leaving `edited.lyricsSyncedLRC` intact and `edited.hasLyricsFlag` true (`MobileLibraryStore.swift:891-892`). Because `LyricsView.swift:50` renders `syncedLines` ahead of `lyrics.plainText`, user edits or deletions appear to save cleanly but have zero visible effect in Now Playing and leave stale LRC timestamps in the database and Mac sync changelog.
- **Exact Fix:** Track whether the hydrated lyrics contain `[mm:ss` LRC timestamps (or expose a `lyricsSyncedLRC` field on `MobileTagEditDraft`). When the user clears the Lyrics field, clear BOTH `edited.lyricsPlain = nil` and `edited.lyricsSyncedLRC = nil`. When the user saves edited text, store timestamped LRC text in `edited.lyricsSyncedLRC` (and plain stripped text or `nil` in `lyricsPlain`), or if plain text is entered without timestamps, write `edited.lyricsPlain` and clear `edited.lyricsSyncedLRC = nil` so `LyricsView` reflects the edit immediately.

#### `XPL-B4`: Public Story Contradicts Shipped Product Truth Across `README.md`, `press-kit/`, and `website/`
- **Locations:**
  - `README.md:1-13, 67-75, 89-99`
  - `press-kit/FACT_SHEET.md:1-26`, `press-kit/PRESS_RELEASE.md:1-42`, `press-kit/README.md:1-16`
  - `website/src/app/page.tsx:12-17, 64, 70`, `website/src/data/compare.ts:56, 78, 320`, `website/src/data/faqs.ts:3-6, 13-16, 30`, `website/src/app/features/page.tsx:59-60, 496`, `website/src/app/changelog/page.tsx:10-25, 132-135`, `website/src/app/press-kit/page.tsx:15-28, 220-224`, `website/src/app/support/page.tsx:64`, `website/src/app/guides/musicbee-alternatives-mac/page.tsx:80, 114`, `website/src/app/guides/sonokeep-vs-swinsian-doppler-colibri/page.tsx:80, 184, 226`, `website/src/components/AppPreview.tsx:12, 124`, `website/src/lib/seo.ts:135, 166`, `website/public/llms.txt:3, 11-13`, `website/verify.mjs:317, 364, 485`
- **Problem:**
  1. `README.md:69`, `press-kit/FACT_SHEET.md:13`, and `press-kit/PRESS_RELEASE.md:37` still state iPhone sync `"is not in SonoKeep yet. I will give a date when it works."`
  2. `website/` still labels iPhone, iPad, and Direct Wi-Fi Sync as `"in preview"` / `"in development"` / `"still to come"` across 13 files and tells guide readers to pick Doppler if they want iPhone syncing today.
  3. Zero public files document the actual shipped/ready truth: **iOS/iPadOS 17.0+** floor (not 26.0), Mac + iPhone + iPad + Direct Wi-Fi Sync over open **`SKS2`** protocol (`docs/SKS2_PROTOCOL.md`), redesigned Mac Settings & Appearance, **Digital Mixtape**, **Streaming Playlist Matcher**, **Local Album Notes**, optional **`$14.99` Family Sharing cosmetics-only iOS Supporter**, and honest **Android "Coming Soon"**.
  4. `README.md:89` claims `"six SwiftPM modules"` while `Package.swift` has 8 library/executable targets (`CSonoKeepCodecs`, `CSonoKeepAtomics`, `SonoKeepCore`, `SonoKeepMetadata`, `SonoKeepAudio`, `SonoKeepSync`, `SonoKeepIntegrations`, `SonoKeepUI`, `SonoKeepApp`) plus `iOS/`.
- **Exact Fix:** Update `README.md`, `press-kit/`, and `website/` (plus `website/verify.mjs` assertions and JSON-LD `operatingSystem` / `softwareVersion` in `website/src/lib/seo.ts`) to present one unified, honest release story covering macOS 14.0+ and iOS/iPadOS 17.0+, Direct Wi-Fi Sync (`SKS2`), redesigned Mac Settings & Appearance, Digital Mixtape, Streaming Playlist Matcher, Local Album Notes, optional `$14.99` Family Sharing cosmetics-only Supporter on iOS/iPadOS, and Android "Coming Soon".

---

### Majors

#### `XPL-M1`: Three-Way Color & Surface Token Drift Across Mac `SKTokens`, iOS `MobileDesignTokens`, and `SupporterStoreManager`
- **Locations:**
  - `Sources/SonoKeepUI/Chrome/SKTokens.swift:79-209, 479-559`
  - `Sources/SonoKeepCore/Models/LayoutAndPreferences.swift:865-871`
  - `iOS/Sources/Design/MobileDesignTokens.swift:238-325, 424-498`
  - `iOS/Sources/Store/SupporterStoreManager.swift:9-54, 140-179`
- **Problem:**
  1. All 4 custom free accents (`Vermilion`, `Slate Blue`, `Forest`, `Graphite`) and 3 custom free themes (`Paper`, `Graphite`, `Studio Mono`) have drifted RGBs between macOS and iOS/iPadOS (see Parity Table 1A and 1B). Most noticeably, Mac `Graphite` is cool architectural slate (`#44474C`/`#C0C3CA` accent, `#18191B`/`#222427` theme) while iOS `Graphite` is warm olive/taupe (`#4B4B49`/`#B8B6B0` accent, `#1B1B1A`/`#242422` theme).
  2. Within iOS, `MobileDesignTokens.swift:293-308` and `MobileCosmeticColors` (`SupporterStoreManager.swift:39-54`) define different RGB values for all 6 Supporter accents, causing `SupporterView` swatches to disagree with the actual app palette rendered by `MobileDesignTokens`.
  3. `MobileCosmeticColors.themeSwatchPreview` (`SupporterStoreManager.swift:140-158`) uses hardcoded preview RGBs that disagree with both Mac and iOS palettes, invert `Paper` surface darker than canvas, and render `Studio Mono` as dark-only in Light mode.
  4. On Mac, `SKAccentColor.defaultAccent(for: .studioMono)` (`LayoutAndPreferences.swift:869`) returns `.graphite`, while `SKTokens.palette(for: .studioMono, accent: nil)` (`SKTokens.swift:482-483`) defaults to `.system`.
- **Exact Fix:** Establish a single shared RGB token table (either in `SonoKeepCore` as raw sRGB tuples consumed by both `SKTokens` and `MobileDesignTokens`, or synced verbatim across both files) using the overhauled macOS `SKTokens` values for all 5 free accents and 4 free themes (including `Studio Mono` monochrome surfaces `#F4F4F3`/`#FFFFFF` and `#161616`/`#202020`). Remove duplicate color tables in `SupporterStoreManager.swift` so `themeSwatchPreview` reads directly from `MobileDesignTokens.palette(...)`. Align `SKTokens.palette(for:accent:nil)` to call `SKAccentColor.defaultAccent(for: preset)` or align `defaultAccent(for: .studioMono)` to `.system`.

#### `XPL-M2`: Album Notes Compilation Key Mismatch, iOS Sandbox vs App Group Path Split, and Missing Sync/Export UI
- **Locations:**
  - `Sources/SonoKeepCore/Storage/LocalAlbumNotesStore.swift:60-74, 88-95, 209-265`
  - `Sources/SonoKeepCore/Models/AlbumGrouper.swift:245-299`
  - `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:2895-2897, 3054, 3097`
  - `iOS/Sources/Library/AlbumDetailView.swift:203, 586-592`
  - `iOS/Sources/Shared/MobileSharedContainer.swift:13-53`
  - `iOS/Sources/Settings/MobileStorageAndPrivacyView.swift:36-51`
- **Problem:**
  1. **Album Key Mismatch:** On iOS (`AlbumDetailView.swift:203,587`), notes are keyed by `album.id` produced by `AlbumGrouper.group(tracks:)`, which promotes partially-flagged compilation tracks into `"various artists|<album>"` (`AlbumGrouper.swift:260-294`). On Mac (`InspectorDrawerView.swift:2896`), notes are keyed by single-track `AlbumGrouper.canonicalAlbumKey(for: track)`, which ignores sibling tracks and keys an unflagged compilation track under `"<trackArtist>|<album>"`.
  2. **Storage Path Split:** On iOS, all library files live in `MobileAppGroup.containerURL` (`group.audio.sonokeep.shared`), but `LocalAlbumNotesStore.shared` writes to `<AppSandbox>/Library/Application Support/SonoKeep/album-notes.json` (unreachable by widgets/extensions and uncounted by `MobileStorageUsage.measure()`). On Mac, `InspectorDrawerView` hardcodes `LocalAlbumNotesStore.shared` instead of `appState.appDataDirectory.appendingPathComponent("album-notes.json")`.
  3. **No Sync or Export UI:** `album-notes.json` is not transferred by Direct Wi-Fi Sync (`MacCompanionSyncServer` / `MobileSyncManager`), and `LocalAlbumNotesStore.exportMarkdown()` / `writeMarkdownArchive()` have zero UI controls on Mac, iPhone, or iPad.
- **Exact Fix:**
  1. Inject `albumNotesStore` on `AppState` (backed by `appDataDirectory/album-notes.json`) and on `MobileLibraryStore` (backed by `MobileAppGroup.containerURL/album-notes.json`, with one-time migration from legacy Application Support path and inclusion in `MobileStorageUsage`).
  2. Resolve the album key on Mac from the matching grouped album in `appState` when available (falling back to `canonicalAlbumKey(for: track)`), so Mac and iOS always compute identical keys for partially-flagged compilations.
  3. Add an `Export Album Notes (Markdown)…` action in Mac Settings (`Library & Backups`) and iOS `Storage & Privacy` (or Album Notes sheet), and add `albumNote` delta sync to `SKS2` change log.

#### `XPL-M3`: Mac-to-iOS Sync Copy Contradictions, Stale `"Read-Only Library"`, `"Your iPhone"` Naming, and Space Limit Truncation
- **Locations:**
  - `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:22, 2293, 2337, 2570-2587, 2640-2641`
  - `Sources/SonoKeepUI/State/AppState+iPhoneSync.swift:10-44`
  - `iOS/Sources/Sync/MacSyncPairingSheet.swift:83`
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:202, 245`
- **Problem:**
  1. Mac labels the Wi-Fi Sync device tab `"Your iPhone"` (`DevicesSyncHubView.swift:22`) and disclosure `"tag edits from iPhone"` (`2640-2641`) even when paired with an iPad.
  2. `DevicesSyncHubView.swift:2640` uses stale `"Read-Only Library"` instead of `"Library Only"`.
  3. iOS `MacSyncPairingSheet.swift:83` tells users to click `"Pair iPhone or iPad"` while Mac's button (`2293`) is `"Pair New iPhone or iPad"`. Mac `DevicesSyncHubView.swift:2337` tells users to `"tap From your Mac"`, which only appears when the mobile library is empty (existing mobile users have no `"From your Mac"` button and must go to `Settings -> Pair with Mac` or `Add Music -> Sync from your Mac`).
  4. iOS allows `1...512` GB custom space limits (`MobileSyncScopeEditorView.swift:202`), while Mac `MacSyncSpaceLimitPreset` (`AppState+iPhoneSync.swift:10-44`) only supports 6 presets up to `128 GB` and snaps any custom/larger iOS value (e.g. `256 GB` displays as `128 GB` on Mac and overwrites it if changed).
- **Exact Fix:**
  1. Rename `SyncDeviceKind.iphoneCompanion.displayName` to `"iPhone & iPad"` and update lines `2640-2641` to say `"Library Only is active: tag edits from your iPhone or iPad..."`.
  2. Align pairing copy on both sides: Mac button `"Pair iPhone or iPad"` matching `MacSyncPairingSheet.swift:83`; Mac instructions `"Open SonoKeep on your iPhone or iPad, choose From your Mac (or Settings -> Mac Sync -> Pair with Mac), and enter this code."`
  3. Add a `.custom(Int64)` display option (or 256 GB / 512 GB presets + numeric GB stepper/field) to `MacSyncSpaceLimitPreset` so Mac never misdisplays or truncates an iOS-configured space limit.

#### `XPL-M4`: Smart Playlist Editor Parity Gaps Across Mac and iOS/iPadOS
- **Locations:**
  - `Sources/SonoKeepUI/Playlists/SmartPlaylistEditorSheet.swift:44-58, 162-256, 535-691, 722-821`
  - `iOS/Sources/Library/SmartPlaylistEditorView.swift:20-29, 75-131, 148-175, 290-308, 418-524`
- **Problem:**
  1. iOS omits `.isEmpty` and `.isNotEmpty` for numeric fields (`SmartPlaylistEditorView.swift:425-427`) vs Mac (`SmartPlaylistEditorSheet.swift:784-786`), breaking editing of Mac-synced rules like `Year is empty` or `Dynamic Range is not empty` (the operator is appended once if already set, but cannot be newly chosen on iOS).
  2. iOS treats `.integrity` as a free-text regex field with generic `"Value"` placeholder instead of Mac's `.equals`/`.notEquals` and verdict hints (`suspect, upsampled, lossy, hires, lossless`).
  3. iOS dumps all 49 `SmartRuleField` values into an ungrouped flat `.menu` picker (`SmartPlaylistEditorView.swift:290-292`) and restricts limit amount to a `Stepper` (`1...5000`, line 118) with no numeric text field.
  4. Mac forces raw 0-100 rating text input (`SmartPlaylistEditorSheet.swift:679,744`) instead of a 0-5 Star picker, and lacks iOS's inline validation and Cancel discard confirmation.
  5. 16 field display names drift (`Track #` vs `Track Number`, `Disc #` vs `Disc Number`, `Is Loved` vs `Loved`, `Is Lossless` vs `Lossless`, `Library Source` vs `Source Name`, `Any Text Field` vs `Any Text`, plus unit suffixes on Mac).
- **Exact Fix:** Move `SmartRuleField.displayName`, `SmartRuleField.category` (5 sections), `SmartRuleField.preferredOperators`, and `SmartRuleOperator.displayName` into `SonoKeepCore` so Mac, iPhone, and iPad share one source of truth. Add `.isEmpty`/`.isNotEmpty` to numeric operators and `.integrity` presets on iOS; group the iOS field picker into the 5 shared sections; add a numeric text field beside the iOS limit stepper; adopt a 0-5 Star picker + validation + discard guard on Mac.

#### `XPL-M5`: Search Engine & Ranking Split Between Mac and iOS/iPadOS
- **Locations:**
  - `Sources/SonoKeepCore/Search/FuzzyLibrarySearch.swift:183-540, 546-800`
  - `iOS/Sources/Search/MobileSearchView.swift:4-63, 113-182`
  - `Sources/SonoKeepUI/State/AppState.swift:2424, 2565`
  - `Sources/SonoKeepUI/Chrome/MainWindowView.swift:217`
- **Problem:** iPhone and iPad use `FuzzyLibrarySearchIndex` (Damerau-Levenshtein typo tolerance, phonetic folding, diacritic folding, categorized songs/albums/artists/composers/playlists/lyrics, Top Result scoring) but cannot run structured queries (`artist:`, `year>=2020`, `hires:true`, `dr>=10`, `has:replaygain`). macOS uses `SearchQueryParser` + SQLite FTS5/substring filtering and never invokes `FuzzyLibrarySearchIndex`, so a single typo returns zero results on Mac even though the identical library finds the track immediately on iPhone and iPad.
- **Exact Fix:** When a macOS search query contains no structured operator tokens and FTS5/exact filtering yields zero (or very few) matches, run `FuzzySearchMatcher` / `FuzzyLibrarySearchIndex` as a fallback (and optionally surface structured `SearchQueryParser` filtering when a mobile query contains `field:value` tokens) so both platforms share consistent recall expectations.

#### `XPL-M6`: Playback Queue & Saved Queues Parity Gaps Across Mac, iPhone, and iPad
- **Locations:**
  - `Sources/SonoKeepUI/Playlists/AutoDJAndQueueView.swift:545-550, 653-717`
  - `Sources/SonoKeepUI/Player/TransportBarView.swift:897`
  - `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:84-142, 150-224, 320-388`
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:955-1223`
  - `iOS/Sources/Home/MobileHomeView.swift:42-64, 490-500`
- **Problem:**
  1. **Feature asymmetry:** Saved Queues exist on iPhone and iPad only; macOS has no Saved Queues UI (`PlayQueueView` only offers `Save as Playlist…` and `History`).
  2. **Clear Queue inconsistency:** iPhone has `Clear Queue` with confirmation (`QueueAndSavedQueuesSheet.swift:84-89`); iPad Up Next (`IPadNowPlayingSplitView.swift:955-985`) has **no Clear Queue button**; Mac (`AutoDJAndQueueView.swift:694`, `TransportBarView.swift:897`) clears immediately with **no confirmation dialog**.
  3. **iPhone vs iPad divergence:** iPhone groups Up Next into `Before This Song`, `Now Playing`, and `Up Next (N)`; iPad shows a flat ungrouped list. Delete Saved Queue displays three different messages (`MobileHomeView.swift:62`, `QueueAndSavedQueuesSheet.swift:141`, `IPadNowPlayingSplitView.swift:1204`) and quotes the name on iPhone/Home (`Delete "Name"`) but not on iPad (`Delete Name`). Save Queue alert uses 3 different titles/messages across iPhone (`Save Queue`), iPad Up Next (`Save Current Queue`), and iPad Saved Queues (`Give this queue a short name.`).
  4. **Pluralization bug:** `IPadNowPlayingSplitView.swift:1144` renders `"\(saved.trackIDs.count) tracks"` without singular check (`"1 tracks"`).
- **Exact Fix:**
  1. Add a confirmed `Clear Queue` button and `Before This Song` / `Now Playing` / `Up Next` sections to `IPadNowPlayingSplitView`, and add a confirmation dialog before clearing non-empty queues on Mac (matching iPhone).
  2. Extract shared Saved Queue dialog strings (`Save Queue`, `Rename Saved Queue`, `Delete Saved Queue`, quoted `Delete "\(name)"`, one canonical body message, and `MobileLibraryFormatting.songCountLabel`) used by Home, iPhone Queue sheet, and iPad Saved Queues panel.
  3. Fix `IPadNowPlayingSplitView.swift:1144` singularization using `MobileLibraryFormatting.songCountLabel(saved.trackIDs.count)` and evaluate exposing Saved Queues on Mac (or clearly scoping Saved Queues as a mobile session switcher in docs).

#### `XPL-M7`: Raw Developer Errors (`error.localizedDescription`), SQLite `PRAGMA` Jargon, and Filesystem Paths Exposed to Users
- **Locations:**
  - iOS/iPadOS (26 call sites): `iOS/Sources/Store/SupporterStoreManager.swift:431, 451`, `iOS/Sources/Settings/MobileAppearanceSettingsView.swift:381`, `iOS/Sources/Settings/MobileStorageAndPrivacyView.swift:344`, `iOS/Sources/Sync/MacSyncPairingSheet.swift:338`, `iOS/Sources/Sync/MobileSyncManager.swift:376, 472, 503, 735`, `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:434, 509`, `iOS/Sources/Library/LibraryChange.swift:32, 34`, `iOS/Sources/Library/MobileLibraryStore.swift:547, 750, 776, 802`, `iOS/Sources/Import/MobileImportManager.swift:885`, `iOS/Sources/Intents/MobileIntentRouter.swift:228, 248, 271, 291, 314`, `iOS/Sources/Sync/MobileSyncBackgroundTasks.swift:291, 387`, `iOS/Sources/Playback/MobilePlaybackController.swift:921`.
  - macOS (118 call sites), notably: `Sources/SonoKeepUI/Settings/PreferencesView.swift:448, 1560, 1565, 2485, 2732, 2739, 2753, 2778`, `Sources/SonoKeepUI/Workbench/ImportExportView.swift:941, 1505, 1520`, `Sources/SonoKeepUI/Workbench/LibraryHealthView.swift:572`, `Sources/SonoKeepUI/Chrome/OnboardingSheetView.swift:361, 390, 435`.
- **Problem:** Unsanitized Foundation/POSIX/StoreKit/SQLite `error.localizedDescription` strings (e.g., `NSCocoaErrorDomain Code=260`, `NWError`, `SQLITE_BUSY`) are rendered directly in user alerts, banners, and toasts. In addition, raw developer jargon and full filesystem paths leak into success messages:
  - `PreferencesView.swift:2732`: `"PRAGMA integrity_check passed at \(time)."`
  - `ImportExportView.swift:1520`: `"SQLite PRAGMA integrity_check passed."`
  - `ImportExportView.swift:941`: `"Created SQLite backup in \(appState.appDataDirectory.appendingPathComponent("Backups").path)."`
  - `ImportExportView.swift:1505`: `"Saved backup to \(dest.path)."`
- **Exact Fix:** Add a shared `UserFacingErrorFormatter` in `SonoKeepCore` that maps known domain errors (`SyncError`, `StoreKitError`, `CocoaError`, `DatabaseError`) to calm, plain-English messages and logs full technical details via `os.Logger` only. Replace `PRAGMA integrity_check` with `"Library integrity check passed at \(time)."` and show folder/file display names (`dest.lastPathComponent`) instead of full raw `.path` strings in banners.

#### `XPL-M8`: Tag Editor Missing Discard Guard, Classical Field Parity, and Multi-Artist Display Separator Drift
- **Locations:**
  - `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:11-25, 153-155, 254-264`
  - `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:219-239, 1059-1110`
  - `iOS/Sources/Design/MobileDesignTokens.swift:634-645`
  - `Sources/SonoKeepCore/Models/Track.swift:915-932`
- **Problem:**
  1. `MobileTagEditorSheet.swift:153-155` has no `.interactiveDismissDisabled(hasUnsavedChanges)` and no discard confirmation on Cancel, unlike Mac `InspectorDrawerView.swift:219-239`, iOS `SmartPlaylistEditorView.swift:99-105`, and `MobileAlbumNoteEditorSheet` (`AlbumDetailView.swift:569-580`). An accidental swipe-down discards all batch edits silently.
  2. Multi-value fields (`Artist`, `Album Artist`, `Composer`, `Genre`) parse on `;` (`MobileLibraryStore.swift:222`) matching Mac `MultiValueChipEditor` (`InspectorDrawerView.swift:1298`), but `MobileTagEditorSheet` gives zero footer hint explaining `;` separation, and omits `Comment`, `Grouping`, `Work`, and `Movement` (even though iOS browses `Composers` and syncs classical libraries from Mac).
  3. `MobileDesignTokens.artistDisplayName(for:)` (`MobileDesignTokens.swift:638`, used in `IPadNowPlayingSplitView.swift:1020`) joins multiple artists with `", "` while `Track.artistDisplay` (`Track.swift:916`, used on Mac and iPhone) joins with `"; "`.
- **Exact Fix:** Add `.interactiveDismissDisabled(hasUnsavedChanges || isSaving)` and a `"Discard your tag changes?"` confirmation dialog on Cancel in `MobileTagEditorSheet.swift`. Add a section footer `"Separate multiple artists, composers, or genres with a semicolon (;)."` and consider an expandable `More Tags` section (`Comment`, `Grouping`, `Work`, `Movement`). Change `MobileDesignTokens.artistDisplayName(for:)` to delegate to `track.artistDisplay` (falling back to `track.albumArtistDisplay` / `"Unknown Artist"`) so multi-artist tracks display identically on Mac, iPhone, and iPad.

#### `XPL-M9`: Systemic Semantic Token Bypasses (Raw `.red`, `.green`, `.orange`, `.blue`, `.accentColor`, and `SKTokens.criticalColor`)
- **Locations:**
  - `iOS/Sources/Sync/MacSyncDetailView.swift:219, 399-401`
  - `iOS/Sources/Sync/MacSyncPairingSheet.swift:206, 294`
  - `iOS/Sources/Sync/MobileSyncScopeEditorView.swift:219`
  - `iOS/Sources/Store/SupporterView.swift:136`
  - `iOS/Sources/Library/SmartPlaylistEditorView.swift:199, 316, 336`
  - `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:247, 346`
  - `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:228, 238, 332`
  - `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:2334, 2362, 2489`
  - `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:3011`
  - `Sources/SonoKeepUI/Playlists/AutoDJAndQueueView.swift:729, 748`
  - `Sources/SonoKeepUI/Chrome/SKTokens.swift:455-456`
- **Problem:**
  1. `MacSyncDetailView.swift:219` paints `"In range"` with raw `.green`, violating SonoKeep's no-green status rule (`SKTokens.swift:26`, `DevicesSyncHubView.swift:2423`), and lines `399-401` use raw `.accentColor`, `.orange`, and `.red` instead of `palette` tokens.
  2. Seven mobile and Mac views use raw `.red` / `Color.red` or hardcoded `.blue` / `Color.accentColor`, bypassing custom accents and WCAG-verified `palette.criticalColor` / `palette.criticalTextColor`.
  3. `DevicesSyncHubView.swift:2334,2362,2489` reads `SKTokens.criticalColor` (which tracks system NSAppearance) instead of `palette.criticalTextColor` (which tracks forced-light `Paper` / forced-dark `Graphite`). On `Paper` theme while macOS is in Dark Mode, `SKTokens.criticalColor` resolves to bright coral `#FF736B` on cream `#F6F4EE` (**2.6:1** contrast).
  4. `SKTokens.swift:455-456` `cautionTextColor` only checks `[.darkAqua, .aqua]`, missing `.vibrantDark` and `.accessibilityHighContrastDarkAqua` (already handled by `SKTokens.isDarkAppearance` at line 58).
- **Exact Fix:** Inject `@Environment(\.mobileThemePalette) private var palette` (iOS) / `@Environment(\.skPalette) private var palette` (Mac) in all listed views; replace raw `.red` with `palette.criticalColor` / `palette.criticalTextColor`, `.orange` with `palette.cautionColor`, `.green` with `palette.primaryInk` (+ `checkmark.circle` glyph), `.blue`/`.accentColor` with `palette.accentColor` / `palette.accent`, and `SKTokens.criticalColor` with `palette.criticalTextColor`. Update `SKTokens.swift:456` to use `SKTokens.isDarkAppearance(appearance)`.

#### `XPL-M10`: Theme Naming Collision (`Graphite` vs `Graphite Dark`), `SupporterView` Duplication, and StoreKit `"free forever"` Drift
- **Locations:**
  - `Sources/SonoKeepCore/Models/LayoutAndPreferences.swift:732, 861`
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:621`
  - `iOS/Sources/Design/MobileDesignTokens.swift:171`
  - `iOS/Sources/Settings/MobileAppearanceSettingsView.swift:157, 177`
  - `iOS/Sources/Store/SupporterView.swift:154-396`
  - `iOS/SonoKeep.storekit:23`
- **Problem:**
  1. `SKThemePreset.braunGraphite.displayName` is `"Graphite"`, which matches macOS `PreferencesView.swift:621` (where it collides visually with the `"Graphite"` accent directly below it). On iOS, `MobileAppearanceSettingsView.swift:157` and `SupporterView.swift:260` override the visible text to `"Graphite Dark"`, while VoiceOver (`MobileAppearanceSettingsView.swift:177`) and `MobileThemePalette.activeThemeDisplayName` (`MobileDesignTokens.swift:171`) still announce `"Graphite"`.
  2. `SupporterView.swift` duplicates every appearance section from `MobileAppearanceSettingsView.swift` with mismatched headers (`"Accents"` / `"Themes"` vs `"Accent Color"` / `"Theme"` + `"Supporter Themes"`), swapped order (`App Icon` before `Now Playing Style` vs after), different swatch color source (`MobileCosmeticColors`), and a checkmark bug at `SupporterView.swift:157` (`cosmetics.supporterAccent == nil` instead of `cosmetics.activeSupporterAccent(entitlement:) == nil`).
  3. `iOS/SonoKeep.storekit:23` contains `"Every playback and sync feature is free forever."` (`"free forever"` is explicitly prohibited by `website/verify.mjs:140`!).
- **Exact Fix:**
  1. Standardize `SKThemePreset.braunGraphite.displayName` in `LayoutAndPreferences.swift:732` (either `"Graphite"` consistently on Mac + iOS, or `"Graphite Dark"` everywhere including Mac `PreferencesView` and VoiceOver) and remove the inline ternary overrides in `MobileAppearanceSettingsView.swift:157` and `SupporterView.swift:260`.
  2. Extract shared Appearance section views or let `SupporterView` focus cleanly on the Supporter summary, purchase/restore actions, and cosmetic previews without duplicating divergent pickers; fix `SupporterView.swift:157` to check `activeSupporterAccent(entitlement:) == nil`.
  3. Rewrite `iOS/SonoKeep.storekit:23` to `"Optional one-time purchase unlocking extra themes, accent colors, alternate app icons, and Now Playing styles. Every playback, library, and sync feature is included at no cost."`

---

### Minors

#### `XPL-m1`: Recurring Terminology Drift (`Songs` vs `Tracks`, `Loudness Leveling` vs `ReplayGain`, Destructive Removal & Mixed Values)
- **Locations:**
  - `Songs` vs `Tracks`: `Sources/SonoKeepUI/State/NavigationModels.swift:43`, `iOS/Sources/Settings/MobilePlaybackSettingsView.swift:104, 142, 227`, `iOS/Sources/CarPlay/CarPlayTemplateBuilder.swift:379, 386`, `iOS/Sources/Sync/MacSyncDetailView.swift:119`, `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:102, 376`, `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:963, 1144`.
  - `Loudness Leveling` vs `ReplayGain`: `iOS/Sources/Settings/MobilePlaybackSettingsView.swift:103` vs `Sources/SonoKeepUI/Settings/PreferencesView.swift:1682-1753`, `iOS/Sources/Playback/NowPlayingView.swift:341`, `iOS/Sources/Library/SmartPlaylistEditorView.swift:490`.
  - `Multiple Values` vs `Mixed`: `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:1006, 1242` vs `iOS/Sources/TagEditor/MobileTagEditorSheet.swift:299, 361, 384`.
  - Destructive verbs: `Sources/SonoKeepUI/Chrome/SidebarView.swift:578` vs `Sources/SonoKeepUI/Settings/PreferencesView.swift:1224`; `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:3017, 3020` (`Clear Note`) vs `iOS/Sources/Library/AlbumDetailView.swift:549, 574` (`Delete Note`); `iOS/Sources/Library/AlbumDetailView.swift:473` (`Remove from Device`) vs `iOS/Sources/Import/ImportHubView.swift:261` (`Unlink and Remove from Library`).
- **Exact Fix:** Adopt a short glossary across all 3 platforms: use `Songs` consistently in iOS/iPadOS/CarPlay user-facing copy (fixing `CarPlayTemplateBuilder.swift:379,386`, `QueueAndSavedQueuesSheet.swift:102,376`, `IPadNowPlayingSplitView.swift:963,1144`, `MacSyncDetailView.swift:119`, `MobilePlaybackSettingsView.swift:104,142,227`), label iOS loudness `"Loudness Leveling (ReplayGain)"` (or use `"ReplayGain"` on Mac with subtitle `"Loudness leveling"`), standardize batch placeholders to `"Multiple Values"` across Mac and mobile (`MobileTagEditorSheet.swift:299,361,384`), align Album Notes destructive action to `"Delete Note"` on both Mac and iOS, and align Mac source removal to `"Remove Source & Delete from Library"` in both `SidebarView` and `PreferencesView`.

#### `XPL-m2`: About, Charter, and GitHub CTA Parity Between Mac, iOS, and Website
- **Locations:**
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:2881, 2925`
  - `iOS/Sources/Settings/MobileSettingsView.swift:499-543`
  - `website/src/components/SiteFooter.tsx:33`
- **Problem:** Mac Settings labels its About promise card `"Your music and privacy"` (only matching `"charter"` in search keywords at `SettingsNavigation.swift:160`) and the button `"View on GitHub"`, whereas iOS (`MobileSettingsView.swift:504`) and Website (`SiteFooter.tsx:33`) say `"Star on GitHub"`. Meanwhile iOS Settings About omits the SonoKeep Charter summary (spreading it into `Storage & Privacy`).
- **Exact Fix:** Use `"SonoKeep Charter"` as the section header in Mac `AboutAndCharterSettingsPane` (and add a compact `"SonoKeep Charter"` link or card in iOS Settings About) and standardize the GitHub button/row label to `"Star on GitHub"` across Mac, iOS, and Website.

#### `XPL-m3`: `"Open iOS Settings"` Shown on iPadOS
- **Location:** `iOS/Sources/Sync/MacSyncPairingSheet.swift:105`
- **Problem:** Troubleshooting action displays `Label("Open iOS Settings", systemImage: "gearshape")` on both iPhone and iPad. On iPadOS, the OS is not iOS.
- **Exact Fix:** Change `MacSyncPairingSheet.swift:105` to `Label("Open Settings", systemImage: "gearshape")`.

#### `XPL-m4`: Exclamation Mark (`"Tags !"`) and Raw Unicode Dingbats (`⚠`, `✓`, `✕`) in Mac UI Chrome
- **Locations:**
  - `Sources/SonoKeepUI/Inbox/NewMusicInboxView.swift:1342` (`"Tags !"`)
  - `Sources/SonoKeepUI/Chrome/SKTokens.swift:673-689` (`✓`, `⚠`, `✕`)
  - `Sources/SonoKeepUI/Insights/CollectionInsightsView.swift:800, 855-856, 911` (`⚠`, `✓`)
  - `Sources/SonoKeepUI/Workbench/RipVerificationTabView.swift:38-48, 427-431` (`✓`, `✕`)
  - `Sources/SonoKeepUI/Player/SignalPathPopoverView.swift:224` (`✓ Bit-Perfect`)
- **Problem:** `NewMusicInboxView.swift:1342` displays `"Tags !"` (exclamation mark in UI chrome, inconsistent with `"Art missing"` six lines below). Several Mac views embed raw Unicode `⚠` (U+26A0), `✓`, and `✕` inside strings rather than using SF Symbols (`exclamationmark.triangle`, `checkmark`, `xmark`). Unqualified `⚠` can render inconsistently across system font fallbacks.
- **Exact Fix:** Change `"Tags !"` in `NewMusicInboxView.swift:1342` to `"Tags missing"` (or `"Tags incomplete"`). Replace raw `⚠`/`✓`/`✕` glyph prefixes in `SKIntegrityLabel`, `CollectionInsightsView`, `RipVerificationTabView`, and `SignalPathPopoverView` with inline `Image(systemName:)` SF Symbols (`exclamationmark.triangle`, `checkmark`, `xmark`) paired with clean text.

#### `XPL-m5`: Inconsistent Capitalization Across Buttons, Labels, and Empty States
- **Locations:**
  - `iOS/Sources/Home/MobileHomeView.swift:98`, `iOS/Sources/Library/MobileLibraryView.swift:61, 67`, `iOS/Sources/Import/EmptyLibraryView.swift:58` (`"From your Mac"` beside `"From Files"`)
  - `iOS/Sources/Sync/MacSyncDetailView.swift:409` (`"Entire Library"`) vs `iOS/Sources/Settings/MobileSettingsView.swift:583` (`"Entire library"`)
  - `Sources/SonoKeepUI/Inspector/InspectorDrawerView.swift:2960, 2981` (`"Where acquired"`, `"Personal notes"`) vs `iOS/Sources/Library/AlbumDetailView.swift:536, 541` (`"Where Acquired"`, `"Personal Notes"`)
  - `Sources/SonoKeepUI/Playlists/AutoDJAndQueueView.swift:709` & `iOS/Sources/CarPlay/CarPlayTemplateBuilder.swift:251` (`"Queue is Empty"`) vs `iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:154` & `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:988` (`"Queue Is Empty"`)
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:1224` (`"Remove Source & Delete From Library"`, capitalized `From`)
  - `iOS/Sources/iPad/IPadNowPlayingSplitView.swift:1062, 1165` (`"Queue Name"`) vs `1181` & `QueueAndSavedQueuesSheet.swift:91, 108` (`"Queue name"`)
- **Exact Fix:** Apply Apple HIG Title Case consistently to buttons, headings, and empty-state titles (`"From Your Mac"`, `"Queue Is Empty"`, `"Where Acquired"`, `"Personal Notes"`, `"Remove Source & Delete from Library"`, `"Entire Library"`), and sentence case to text-field placeholders (`"Queue name"`).

#### `XPL-m6`: App Version Number Drift Across Targets and Fallbacks
- **Locations:**
  - `iOS/project.yml:15` & `iOS/Sources/Settings/MobileSettingsView.swift:56` (`1.2.0`)
  - `scripts/package-app.sh:35`, `scripts/package-mas.sh:47`, `Sources/SonoKeepUI/Support/DiagnosticsExporter.swift:177` (`1.1.0`)
  - `Sources/SonoKeepUI/Settings/PreferencesView.swift:2792` (`"1.0"`)
- **Problem:** iOS/iPadOS ships as `1.2.0`, Mac packaging defaults to `1.1.0`, Mac About falls back to `1.0`, and Mac Diagnostics falls back to `1.1.0`.
- **Exact Fix:** Align `APP_VERSION` in `scripts/package-app.sh:35`, `scripts/package-mas.sh:47`, `PreferencesView.swift:2792`, `DiagnosticsExporter.swift:177`, `iOS/project.yml:15`, and public docs/website to the same release version (`1.2.0` if shipping Mac + iPhone + iPad together, or document per-platform versions explicitly).

#### `XPL-m7`: Stale `"iOS 26"` Code Comments and iPad Album Notes Sheet Sizing/Placeholder
- **Locations:**
  - `iOS/Sources/Design/MobileDesignTokens.swift:177` (`"Native iOS/iPadOS 26/27 design tokens"`)
  - `iOS/Sources/Playback/MiniPlayerBar.swift:4`, `iOS/Sources/Import/WiFiBrowserTransferView.swift:4`, `iOS/Sources/Import/EmptyLibraryView.swift:4`
  - `iOS/Sources/Library/AlbumDetailView.swift:541-545, 580-582`
- **Problem:** File doc comments still state `iOS 26` after the floor was lowered to `iOS 17.0`. Separately, `MobileAlbumNoteEditorSheet` lacks `.mobilePresentationSizingForm()` for iPad and has no placeholder text in `Personal Notes` `TextEditor` (Mac has `"Memories, pressing notes, first listen…"` at `InspectorDrawerView.swift:2992`).
- **Exact Fix:** Update doc comments to `"iOS 17.0+ / iPadOS 17.0+"` (noting iOS 26 progressive enhancements where applicable). Add `.mobilePresentationSizingForm()` and matching placeholder overlay to `MobileAlbumNoteEditorSheet`.

#### `XPL-m8`: Light-Theme `tertiaryInk` Falls Below WCAG AA 4.5:1
- **Locations:**
  - `Sources/SonoKeepUI/Chrome/SKTokens.swift:513` (`Paper` `ink.opacity(0.60)` -> **4.38:1** on `#F6F4EE`, **4.49:1** on `#FDFCF9`)
  - `iOS/Sources/Design/MobileDesignTokens.swift:469, 580, 604` (`Paper` **4.32:1**, `Nordic Frost` **4.23:1**, `Sepia Tape` **3.96:1**)
- **Problem:** Under normal contrast, light-theme `tertiaryInk` (`0.60` opacity) falls short of WCAG AA 4.5:1 for captions and metadata labels (especially `Sepia Tape` at 3.96:1).
- **Exact Fix:** Raise normal-contrast light `tertiaryInk` opacity from `0.60` to `0.65` on `Paper` / `Nordic Frost` and `0.68` on `Sepia Tape` (bringing all light themes above 4.6:1 while preserving clear visual hierarchy below `secondaryInk` at `0.72`).

---

### Polish

#### `XPL-p1`: Oxford Comma Drift Across Settings, Supporter, Search, and Website Copy
- **Locations:** `iOS/Sources/Settings/MobileAppearanceSettingsView.swift:7`, `iOS/Sources/Store/SupporterView.swift:84`, `iOS/Sources/Search/MobileSearchView.swift:100`, `Sources/SonoKeepUI/Settings/PreferencesView.swift:597, 2818, 2824`, `Sources/SonoKeepUI/Settings/SettingsNavigation.swift:46, 48`, `website/src/app/page.tsx:9, 36, 64` vs `iOS/Sources/Settings/MobileSettingsView.swift:431`, `iOS/Sources/Settings/MobilePlaybackSettingsView.swift:193`, `Sources/SonoKeepUI/Settings/SettingsNavigation.swift:38, 40, 42, 44`, `Sources/SonoKeepUI/Settings/PreferencesView.swift:2668`.
- **Exact Fix:** Standardize on the serial (Oxford) comma across all UI copy and website copy (`"Mac, iPhone, and iPad"`, `"library tools, and Wi-Fi sync"`, `"extra themes, accents, app icons, and Now Playing styles"`).

#### `XPL-p2`: Add Semantic Selection & Soft-Wash Tokens to `MobileThemePalette`
- **Locations:** `iOS/Sources/Design/MobileDesignTokens.swift:128-173`, `Sources/SonoKeepUI/Chrome/SKTokens.swift:269-361`.
- **Exact Fix:** Expose `accentSoftFill`, `selectionBackground`, and `selectionBorder` on `MobileThemePalette` (matching Mac `SKTokens.Palette`) and align `Paper`/`Graphite` hairline opacity between Mac (`0.14`/`0.13`) and iOS (`0.18`/`0.18` -> `0.15`) so selected pills, cards, and active rows feel cut from one design system across all 3 platforms.

#### `XPL-p3`: Confirmation Dialog Punctuation & Secondary Button Consistency
- **Locations:** `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:2249` (`"Unpair \(name)?"`) vs `iOS/Sources/Sync/MacSyncDetailView.swift:55` (`"Unpair \(name)"`); `iOS/Sources/Library/PlaylistsView.swift:419, 569` (no question mark) vs `AlbumDetailView.swift:573` & `SmartPlaylistEditorView.swift:99` (question mark).
- **Exact Fix:** Follow one convention across all destructive dialogs (concise question title `"Unpair \(name)?"` / `"Delete \"\(name)\"?"` with matching specific destructive verb and `"Cancel"` or `"Keep Editing"`).

#### `XPL-p4`: Honest Android `"Coming Soon"` & Open `SKS2` Visibility in Public Docs
- **Locations:** `Sources/SonoKeepUI/Devices/DevicesSyncHubView.swift:15, 24`, `docs/SKS2_PROTOCOL.md:1-15`, `README.md`, `website/src/data/compare.ts`, `website/src/data/faqs.ts`.
- **Exact Fix:** Add a brief, honest `"Android (Coming Soon)"` note alongside Mac, iPhone, and iPad in `README.md`, `website/src/data/compare.ts`, and `website/src/data/faqs.ts`, linking to `docs/SKS2_PROTOCOL.md` so Android, Linux, and NAS developers can see the open sync specification immediately.
