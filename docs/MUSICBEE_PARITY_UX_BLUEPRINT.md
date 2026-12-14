# SonoKeep | Three-Wave UI/UX Blueprint

**Design direction:** Preserve the simplicity of an Apple-native music library on first launch. Let experienced listeners progressively expose the depth of a professional music workstation.

All three waves are approved for design development, subject to independent visual and interaction review after each wave. Implementation should stop at each review gate until the issues identified there are resolved.

## 0. Architecture decisions

I reviewed the [research report](/Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/musicbee_deep_dive.md), the requested UI sources, and the relevant playback, preference and rendering architecture.

Four findings materially affect implementation.

| Existing implementation | Design consequence |
|---|---|
| [MainWindowView](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepUI/Chrome/MainWindowView.swift:183) deliberately scopes search to the center pane | Preserve this behavior when moving the transport. |
| [AudioPlaybackEngine](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepAudio/Engine/AudioPlaybackEngine.swift:945) already protects matching albums, shared files, CUE sheets and DoP from crossfade | Expose the album preference and preserve mandatory safety exclusions. |
| [AppState](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepUI/State/AppState.swift:3134) already replenishes Auto-DJ below five upcoming tracks | Extend the existing refill lifecycle with explicit controls and configurable rules. |
| [GlobalHotkeyManager](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepIntegrations/MacOS/GlobalHotkeyManager.swift:154) already assigns seven global shortcuts | Preserve existing bindings and introduce additional commands unassigned. |

### Ownership of customization

| Surface | Responsibility |
|---|---|
| Studio → Look | Colors, typography, theme inheritance |
| Studio → Layout | Workspace geometry, panels, transport, browser, footer |
| Studio → Modes | Mini Player and Theater presentation |
| Studio → Starters | Curated combinations of existing settings |
| Preferences → Playback | Interaction behavior and playback defaults |
| Preferences → Shortcuts | Command assignments |
| Equalizer & Effects | Audio processing and routing |
| Inspector / Tag Workbench | Metadata inspection and file editing |
| File → Switch Library… | Library identity and switching |

Keep the existing four Studio sections. Avoid introducing a fifth section or a second customization window.

**Monetization principle:** Studio Pass governs presentation and workspace composition. Every new playback, keyboard, audio, metadata and library capability in Waves 2 and 3 remains free and independently accessible.

---

# Wave 1 | Deep Layout & Studio Pass Customisation

## A1. Transport placement

**Location:** Studio → Layout → Transport → Placement

Use a two-option segmented control, **Bottom | Top**, with matching placement icons. Update the Arranger diagram immediately when the selection changes.

### Window hierarchy

| Order | Top configuration | Bottom configuration |
|---|---|---|
| 1 | Native macOS toolbar | Native macOS toolbar |
| 2 | Transport | Workspace |
| 3 | Workspace | Preview bar, when active |
| 4 | Preview bar, when active | Transport |
| 5 | Optional status bar | Optional status bar |

The workspace retains its sidebar, center column, right panel and optional Studio editor. Within the center column, preserve workspace tabs, search, optional filter bar, Column Browser and library content in that order.

**Visual specifications**

- Retain existing Compact 60 pt and Studio 84 pt transport heights.
- Use one continuous transport background, 12 pt horizontal inset and a single separator facing library content.
- Keep Tahoe glass treatment confined to native toolbar controls. Avoid a second floating glass container.
- Leave search inside the center column. Never span search across the Inspector or Studio.
- Preserve the current 1,040 pt compact-width transition. Collapse secondary metadata and optional controls before reducing playback controls.
- Anchor popovers toward available content space. Top placement opens downward.
- Calculate toast, preview and content insets from actual visible chrome heights.

The transport should move as one view with uninterrupted playback, waveform position, keyboard focus and accessibility identity.

## A2. Tabbed and stacked right panels

Extend [StudioRightPanelSlot](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepCore/Design/StudioDesignSystem.swift:1277) into an ordered collection of modules with an active module, stable identity and per-module source.

Retain the existing maximum of two vertically stacked slots.

### Runtime presentation

| Element | Specification |
|---|---|
| Width | Existing 270 pt minimum, 310 pt ideal, 420 pt maximum |
| Header | 36 pt, one visual row |
| Single module | Existing module picker, source indicator and close action |
| Multiple modules | Compact text tabs, active underline, trailing overflow menu |
| Splitter | Existing 7 pt interaction strip and 25% to 75% bounds |
| Default split | 44% upper pane, 56% lower pane |

Example configuration:

- Upper slot contains **Artwork**, **Lyrics** and **Info**.
- Lower slot contains **Up Next** and **Inspector**.

At narrow widths, use short labels and overflow. Keep the selected tab visible. Avoid horizontally compressed, unreadable labels.

### Interaction contract

- Click a tab to switch.
- Drag a tab horizontally to reorder. Show an insertion indicator.
- Drag between slots to move a module, with an explicit destination highlight.
- Right-click a tab for **Move to Other Pane**, **Follow Playing**, **Follow Selection** and **Close Tab**, where applicable.
- Close the last tab to remove that slot.
- Double-click the splitter to restore 44%.
- Provide keyboard equivalents for switching, moving and closing tabs.

Inspector always follows selection. Up Next always follows playback. Artwork, Lyrics and Track Info may follow either source.

Permit only one Inspector across the entire arrangement. Prevent duplicate modules within a slot. Preserve dirty Inspector drafts across switches and invoke the existing unsaved-change guard before destructive transitions.

### Studio Arranger

Retain **Hidden | One Pane | Split**.

Each selected pane expands into a compact ordered list containing its modules, source controls, drag handles and **Add Tab**. Preserve **Swap panes**.

The miniature diagram displays the active module plus a small count for additional tabs. Updating a tab must highlight the corresponding real pane.

Existing single-module layouts migrate to one-element collections without changing appearance.

## A3. Transport metadata templates

**Location:** Studio → Layout → Transport → Metadata

Keep Placement, Height and Seekbar visible. Put metadata and optional controls behind separate disclosures.

| Preset | Line 1 | Line 2 |
|---|---|---|
| Standard | Title | Artist · Album |
| Audiophile | Title | Artist · Format · Sample Rate · DR |
| Classical | Work · Movement | Composer · Conductor |
| Minimal | Title | Artist |
| Custom | Editable tokens | Editable tokens |

### Token editor

Use two wrapping token rows with an **Add Field** menu, removable chips and drag reordering. Support literal separators and a bounded selection of standard, custom and virtual fields.

- Preview against the current track or a representative sample.
- Remove separators surrounding missing values.
- Fall back to display title when Line 1 resolves empty.
- Truncate visually with a complete accessibility value.
- Suppress duplicate technical badges when equivalent fields already appear in the template.
- Reject executable expressions, unbounded nesting and unsupported tokens on import.

Keep the existing title emphasis and secondary metadata hierarchy. Evaluate metadata when track or configuration changes, never on playback progress ticks.

## A4. Optional Status Bar

**Location:** Studio → Layout → Status Bar, also available through View.

**Height:** 24 pt, with a single top hairline and subdued background.

| Leading | Center | Trailing |
|---|---|---|
| Track count, duration, file size | Active filter summary when applicable | Sidebar, Auto-DJ, ReplayGain, EQ, right panel |

Example:

`12 selected · 48 min · 1.2 GB`　 `Genre · Jazz`　 `Auto-DJ · RG Album · EQ`

Selection statistics take precedence over filtered results, then library totals. Compute all values against the same scope.

With the footer enabled, remove duplicated counts and totals from the toolbar subtitle. Retain transient scanning and important operational messages.

At narrow widths, collapse file size first, then filter details, then secondary switches into More.

Each switch opens or changes an existing free capability. The customizable footer itself requires Studio Pass.

## A5. Thumbnail Browser and A-Z Jump Bar

### Thumbnail Browser

**Location:** Studio → Layout → Filters → Presentation → Text | Thumbnails

Reuse the Column Browser's existing facet selections and placement.

| Mode | Treatment |
|---|---|
| Top | Horizontal thumbnail strip within the existing browser region |
| Left | Vertically scrolling visual facet list |
| Small | 40 pt artwork |
| Medium | 56 pt artwork, default |
| Large | 72 pt artwork |

Artist, Album Artist, Album and Genre accept visual presentation. Other fields retain text presentation.

Use deterministic representative artwork, neutral placeholders and one-line labels. Preserve All, multi-selection, keyboard navigation and downstream facet resets.

Changing presentation must preserve the active filter.

### A-Z Jump Bar

**Location:** Studio → Layout → Center View → Show Alphabet Index

- Reserve a 20 pt trailing rail inside Tracks, Albums and Artists.
- Display available initials and `#` using the active sort field and locale.
- Highlight the current section using foreground contrast and a position indicator.
- Support click, drag scrubbing and keyboard navigation.
- Show a temporary enlarged letter while scrubbing.
- For insufficient vertical space, collapse into a smaller index with contextual expansion.
- Hide the rail for incompatible sorts, including duration, date and rating.

In Artists, align the rail with the artist list. In Albums, align it with the grid. In Tracks, respect grouping and current sort direction.

Use indexed section anchors keyed by query, source, sort and library revision. Jump directly to the destination page. Never load preceding pages merely to reach a later letter.

## A6. Typography and theme inheritance

### Installed fonts

**Location:** Studio → Look → Typography → Custom Fonts

Preserve the curated typography picker. Custom Fonts expands into three independent roles.

- **Headings**
- **Body**
- **Technical readouts**, restricted to suitable monospaced fonts

Provide System Default, searchable family selection, supported weights, and an actual track-row sample containing mixed scripts, numerals and technical metadata.

Guardrails:

- Maintain existing text-size and density preferences.
- Calculate row height using actual font metrics.
- Fall back per missing glyph or unavailable family.
- Preserve system fonts for native menus, alerts and operating-system controls.
- Keep technical values aligned with monospaced numerals.
- Include **Reset Typography**.

### Parent theme inheritance

Introduce version 2 of the theme document while continuing to read version 1.

| Field | Contract |
|---|---|
| `kind`, `version`, `name` | Existing document identity |
| `parentSkin` | Stable built-in skin identifier |
| `overrides` | Sparse, validated appearance overrides |
| `fonts` | Optional family and weight preferences |
| Light and dark variants | Independently optional token overrides |

For this wave, restrict inheritance to built-in parents. This avoids missing external dependencies and recursive theme resolution. Retain the existing 256 KB document limit.

**Studio UI:** Show **Based on Obsidian** with a parent picker, an overridden-fields summary, per-field reset and **Reset All Overrides**.

Resolve parent values first, then overrides, then accessibility adjustments. Retain the user's requested color separately from the rendered accessible result.

Display **Adjusted for readability** where the solver changes a requested value.

## A7. Secondary players and toolbar

| Feature | Implementation-ready interaction |
|---|---|
| Mini Player docking | Modes → Mini Player → Floating / Top Edge / Bottom Edge. Dock a 52 pt horizontal strip inside the selected display's visible frame. Keep title, playback, seek, volume and More. Respect the menu bar, Dock, display changes and existing Always on Top preference. |
| Undocking | Drag away from the edge or choose Float. Restore the last floating size and position. |
| Embedded Theater | Modes → Theater → Window / Workspace Tab. Open a dedicated Theater tab, retain workspace navigation and reuse the main transport. Hide library search and facets inside Theater. |
| Theater expansion | Expand to the existing full-window presentation. Escape returns to the originating tab. Preserve all four current stages, including Editorial Liner Notes. |
| Toolbar commands | Native Customize Toolbar offers configurable command items. Each item binds to a shared command identifier, with its existing SF Symbol, accessible name and enabled state. |

Allow up to four additional pinned command buttons, defaulting to zero. Use native toolbar overflow. Keep destructive and file-writing actions out of the quick-action catalog unless they retain their full confirmation flow.

Create the shared command catalog during Wave 1 so Wave 2 shortcuts and the existing Command Palette can consume it.

## A8. Mobile applicability

| Capability | iPhone | iPad |
|---|---|---|
| Theme inheritance | Yes | Yes |
| Custom fonts | Available device families | Available device families |
| Two-line metadata | Adaptive | Yes |
| Thumbnail facets | Defer | Wide layouts only |
| Alphabet index | Native list index | Native list index |
| Top transport and desktop footer | No | Preserve existing iPad dock model |
| Stacked workspace slots | No | Preserve existing split arrangements |
| Desktop edge docking | No | No |
| Embedded Theater | Existing Now Playing stages | Existing Now Playing split |
| Custom macOS toolbar buttons | No | No |

Respect Dynamic Type, 44 pt touch targets and safe areas. Imported desktop themes should retain unsupported values for round-trip export without forcing desktop geometry onto mobile.

## A9. Preview, revert and entitlement

Extend the existing [StudioState](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepUI/Studio/StudioState.swift:213) and [StudioPassPreviewBar](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepUI/Studio/StudioPassPreviewBar.swift:84).

- Preview new paid customization before requiring purchase.
- Keep the existing 42 pt preview bar with **Unlock**, **Keep Free Changes** when applicable, and **Revert**.
- Entitled users receive **Keep Changes** or **Save as Copy** for imported layouts and starters.
- Revert restores geometry, active tabs, typography, toolbar configuration, footer visibility and secondary-window placement.
- Closing Studio during a preview leaves the preview bar accessible.
- Preserve paid preferences on entitlement loss. Render safe free equivalents without deleting the saved customization.
- Reverting a visual preview must never restore an earlier playback position, queue or library selection.

---

# Wave 2 | Power Controls & Playback Mastery

**Everything in this wave is free.**

## B1. Double-click and middle-click behavior

Introduce Preferences → Playback, using the `play.circle` symbol.

First section, **Track Actions**.

| Double-click action | Result |
|---|---|
| Play From Here | Existing contextual playback behavior, default |
| Play Now, Keep Queue | Play clicked track and preserve upcoming items |
| Play Now, Replace Queue | Replace queue with clicked track |
| Play Next | Insert immediately after current track |
| Play Last | Append to queue |
| Play Album | Start the containing album in album order |

Show a one-line explanation beneath the picker. Queue-replacing choices must say what happens to upcoming tracks.

Apply this preference to ordinary track rows. Keep queue navigation, group headers and interactive rating cells context-specific.

### Middle-click

- A metadata cell applies an exact-value filter in the current workspace tab.
- A sidebar destination or playlist opens in a new workspace tab.
- Preserve unrelated filters and provide an individually removable filter chip.
- Escape clears the latest pivot when its filter control has focus.
- Ignore blank cells, unsupported fields and embedded buttons.

Expose the equivalent right-click actions with a discreet **Middle-click** hint. Add two independently configurable gesture toggles in Playback. Avoid onboarding banners and repeated tooltips.

## B2. Shortcuts

Introduce Preferences → Shortcuts, using `keyboard`.

Move the existing Global Hotkeys section from Integrations into this pane, preserving saved assignments.

### Layout

A search field and **All | Assigned | Conflicts** control sit above a grouped native table.

| Command | Shortcut | Scope |
|---|---|---|
| Play / Pause | ⌃⌥Space | Global |
| Add Bookmark | ⌘D | App |
| Rate 4½ Stars | Record Shortcut | App |
| Toggle Auto-DJ | Record Shortcut | App |

Provide at least 50 distinct assignable commands covering playback, seeking, speed, ratings, queue management, navigation, panels, layouts, bookmarks, EQ and listening modes.

### Recording

1. Select a shortcut cell.
2. Display **Press shortcut…**.
3. Capture a combination while suspending normal app shortcut dispatch.
4. Escape cancels. Delete clears.
5. Detect conflicts with app commands, existing global bindings and reserved combinations.
6. Offer **Replace Assignment** or **Cancel** for internal conflicts.
7. If macOS rejects global registration, retain the previous working binding and explain the failure.

Use a globe and text for global scope. Provide per-row reset and **Restore Defaults…** with confirmation.

Scope-sensitive commands must explain whether they target the current track, selected tracks or active workspace. Never let a global command silently modify an unrelated selection.

## B3. Half-star ratings and automatic exclusions

### Ratings

Retain the existing 0 to 100 storage scale. Each half-star represents 10 points.

- Left half of star sets the lower half-step.
- Right half sets the full star.
- Hover previews the exact rating.
- Focused rating controls accept arrow keys in half-star increments, digits for whole stars and Delete to clear.
- VoiceOver announces values such as “Three and a half out of five.”
- Apply the same renderer and behavior to the table, Inspector, transport and rating menus.
- Preserve imported nonstandard numeric ratings until explicitly edited.

Support existing dot, heart and numeric Studio glyphs with equivalent half-step feedback.

### Ban terminology

**Use “Skip in Automation”** with `nosign`.

The inverse action is **Allow in Automation**.

Supporting text:

> Skipped in Shuffle and Auto-DJ. You can still play this track manually.

Show the indicator beside the track rating when active. Keep Love and rating independent.

Exclude marked tracks automatically from Shuffle and Auto-DJ. Add **Skipped in Automation** as a Smart Playlist rule, allowing explicit inspection or exclusion without silently changing existing Smart Playlist definitions.

Manual playback, explicit queue additions and ordinary album playback remain available. Provide Undo immediately after changing the flag.

## B4. Continuous Auto-DJ

Make the existing background refill behavior visible and configurable.

### Up Next header

Add one compact **Auto-DJ** control with `infinity`, followed by a disclosure for rules. Use the same state across the right panel, queue popover and full queue view.

The trigger opens a 320 pt rules popover.

| Setting | Initial value |
|---|---|
| Refill when upcoming tracks reach | 3 |
| Add per refill | 20 |
| Minimum rating | Any |
| Skip marked tracks | On, enforced |
| Artist separation | 3 tracks |
| Recently played exclusion | 24 hours |
| Source | Current seed or selected mix |

Display the next five eligible tracks with **Refresh Preview** and **Start Auto-DJ**.

Rules changes update the preview without disturbing the queue. Activation appends tracks. Manual queue entries retain priority.

Stop After Current takes precedence. Clearing or replacing the queue cancels outstanding refill work. Turning Auto-DJ off leaves already queued tracks intact.

When no candidates qualify, pause with **No matching tracks** and **Edit Rules**. Never silently loosen exclusions or enter a retry loop.

### Weighted Playlist Mixer

Place **Seed | Mixer** inside the existing Auto-DJ workspace.

Each source row contains a playlist or rule selector, percentage slider, editable percentage and remove action.

Example mix:

| Source | Weight |
|---|---:|
| Five-Star Favorites | 50% |
| Recently Added | 30% |
| Never Played | 20% |
| **Total** | **100%** |

Adjusting one weight redistributes the difference proportionally across remaining unlocked sources. Provide weight locks, equal distribution and precise numeric entry.

Show an inline proportional bar, five-track preview and a warning for unavailable or empty sources.

Use **Save Mix**, **Queue Preview** and **Start Auto-DJ** as distinct actions. Avoid duplicate tracks across overlapping sources. Explain when eligibility constraints prevent the requested distribution.

## B5. Crossfade, playback speed and bookmarks

### Smart crossfade

Retain the existing 0 to 12 second slider with 0.5-second increments.

Add **Skip crossfade on consecutive album tracks**, enabled by default.

Expose the same preference in Playback and the existing EQ transitions surface. Preserve the existing Audio preference route through a link or shared control.

Shared-file and CUE boundaries remain gapless. DoP and active bit-perfect paths bypass processing. Show the actual reason inline when unavailable.

### Playback speed

Place **Playback Speed** under the transport's More menu and Playback menu.

Use a compact popover containing:

- Presets of 0.5×, 0.75×, 1×, 1.25×, 1.5× and 2×.
- Continuous slider with 0.05× increments.
- **Preserve Pitch**, enabled by default.
- **Reset to 1×**.

Only display the speed value permanently when it differs from 1×. Explain unavailable processing on protected output paths.

### Track bookmarks

Use `bookmark` and **⌘D** for Add Bookmark.

Capture the current media timestamp immediately, then show a lightweight confirmation with **Rename** and **Undo**.

- Draw small bookmark ticks on waveform and classic seekbars.
- Reveal name and timestamp on hover.
- Clicking a marker seeks to its location.
- Group nearby markers at compressed widths.
- Provide a searchable bookmarks list in the transport menu and Inspector → Details.
- Allow rename, delete and jump.
- Store bookmarks in the library, with stable track identity and CUE-relative positions.

Adding a bookmark must never pause playback or force a naming dialog.

---

# Wave 3 | Audiophile & Archivist Power Tools

**Everything in this wave is free.**

## C1. Audio Units effect chain

Extend [EQAndDSPView](/Users/yashashwisinghania/MusicBee/Sources/SonoKeepUI/Player/EQAndDSPView.swift:103).

Retain the compact EQ popover's existing controls. Add an **Effects Chain…** entry that opens the full Equalizer & Effects workspace.

### Full workspace

Use **Equalizer | Audio Units | Routing** as the primary navigation.

The Audio Units page contains:

1. Signal-path status and master bypass.
2. Ordered effect chain.
3. **Add Audio Unit…**
4. Combined reported latency and processing status.

Each effect row is approximately 48 pt high.

| Leading | Center | Trailing |
|---|---|---|
| Drag handle, bypass control | Effect name and manufacturer | Wet percentage, Open Editor, More |

**Add Audio Unit…** opens a searchable manufacturer-grouped picker showing AUv2/AUv3 type, compatibility and availability.

Opening an editor creates a separate native utility window for that instance. Provide a generic parameter editor when a custom view is unavailable.

### Safety boundaries

- Support bypass per instance and across the chain.
- Wet/dry mixing requires correctly compensated paths. Disable unsupported combinations with an explanation.
- Validate compatibility before insertion.
- Never perform plugin discovery, validation or editor creation on the audio render thread.
- A failed plugin should enter a disabled state with **Retry** and **Remove**.
- Prefer isolated hosting where supported. Clearly communicate limitations of in-process legacy units.
- Restore crashed or repeatedly failing plugins bypassed.
- Show latency warnings and provide a safe recovery path for overloads.

When protected output is active, display a single persistent contextual banner:

> Audio Units bypassed during Exclusive Output.

or

> Audio Units bypassed during DSD playback.

Retain configuration while bypassed. Never silently disable a user's protected output mode to activate an effect.

## C2. Per-device and per-genre Auto-EQ

**Location:** Equalizer & Effects → Routing.

Use two editable rule sections, **Output Devices** and **Genres**, followed by the manual fallback preset.

### Resolution order

| Priority | Source |
|---|---|
| 1 | Explicit device profile |
| 2 | Matching genre rule |
| 3 | Manual preset |

An explicit device profile can select a preset, disable EQ or defer to genre rules.

For tracks with multiple genres, use the first matching rule in the visible rule order. Allow drag reordering.

Show a single status pill in the EQ header:

`Device · USB DAC · Reference`

`Genre · Jazz · Warm`

`Manual · Flat`

`Bypassed · DSD`

Clicking it reveals why that rule won. Preserve the manual preset separately so automated routing never overwrites it.

Keep headphone correction distinct from genre equalization. Signal Path should describe both when active.

## C3. Raw Tag Inspector

Place **Raw Tags** behind a disclosure in Inspector → Details. Add a full-width Raw Tags tool to Tag Workbench for advanced editing.

Retain the existing four Inspector tabs to avoid overcrowding narrow panels.

### Presentation

| Frame | Meaning | Raw value | Encoding / format |
|---|---|---|---|
| TIT2 | Title | Blue in Green | ID3v2.4 UTF-8 |
| TXXX | Custom field | Catalog number | ID3v2.4 UTF-8 |
| ALBUMARTIST | Album artist | Miles Davis | Vorbis UTF-8 |

Narrow Inspector uses a stacked frame list with a selected-frame detail area. Workbench uses a sortable table.

Show actual frame identifiers, occurrence order, duplicate frames, encoding, container version and binary payload size. Allow copying values without entering edit mode.

### File safety

| State | Allowed behavior |
|---|---|
| Read-Only | Inspect, search, copy, export report |
| Safe Tag Writing | Stage supported additions, edits and deletions |
| Unsupported frame | Preserve and inspect, editing disabled |
| Offline or CUE-derived track | Explain the source restriction and disable unsafe writes |

Require an explicit **Review Changes** step showing the file, frame identifier, occurrence and before/after values.

Only enable **Write Changes** after successful validation and rollback snapshot preparation. Verify the resulting tags, preserve unrelated frames, and expose **Undo** through existing Snapshots & Undo.

Never present a normalized metadata reconstruction as an exact raw-frame read. If a format cannot round-trip safely, keep that operation read-only.

## C4. Multi-Library Switcher

**Entry points:** File → Switch Library… and Preferences → Library & Backups → Manage Libraries…

Use a native 560 pt sheet containing current library, recent libraries, and **New Library…**, **Open Existing…**, **Duplicate…** and **Back Up…**.

Each row shows the library name, abbreviated path, track count and last-opened date. Mark the current library with a checkmark.

Avoid a permanent library selector in the main toolbar.

### Switching sequence

1. Validate the destination, database compatibility and access permissions.
2. Resolve unsaved Inspector and Workbench edits.
3. Identify active scans, writes, sync operations and playback.
4. If playback is active, offer **Stop Playback and Switch** or **Cancel**.
5. Save the current library session and safely release resources.
6. Open the destination and restore its own workspace, queue and selection.
7. If opening fails, restore the previous library with an actionable error.

Prefer an in-process reload. If a restart is technically required, label the action **Restart and Switch** before committing.

Keep ratings, history, bookmarks, playlists, exclusions, library sources and Auto-DJ state isolated. Keep device preferences, application appearance, shortcut bindings and purchase entitlement application-wide.

Duplicate and Backup must explain whether they include music files. Default to copying the catalog and associated library data while retaining existing media references.

---

# Cross-wave anti-clutter contract

## First-run state

Preserve the existing starting-view chooser and user-selected layouts.

| Setting | First-run behavior |
|---|---|
| Appearance | Studio, system accent, standard text and density |
| Songs layout | Sidebar visible, existing text Column Browser, right panel hidden |
| Transport | Bottom, Compact 60 pt, waveform, standard metadata |
| Status bar, alphabet index, thumbnails | Off |
| Tabbed right panels | Off |
| Custom fonts and parent overrides | None |
| Additional toolbar commands | None |
| Mini Player | Existing Standard floating presentation, docking off |
| Theater | Existing full-window behavior |
| Double-click | Existing contextual playback |
| Global shortcuts | Existing seven defaults preserved, additional assignments empty |
| Continuous Auto-DJ | Inactive until explicitly started |
| Crossfade | Off, album protection enabled |
| Playback speed | 1× |
| Audio Units and Auto-EQ | Empty and inactive |
| Raw Tags | Collapsed, Read-Only |
| Library switching | Existing library, no first-run management prompt |

## Non-negotiable design rules

1. Every permanent new control must earn its place through frequent use or explicit user customization.
2. Use existing Studio design tokens, typography hierarchy and native macOS control semantics.
3. Maintain text contrast of at least 4.5:1 and meaningful control boundaries of at least 3:1. Preserve the existing Increase Contrast targets of 7:1 and 4.5:1.
4. Never communicate selected, excluded, active, bypassed or destructive state through color alone.
5. Use one primary action per sheet or popover.
6. Keep secondary operations behind contextual menus and disclosures.
7. Respect keyboard navigation, VoiceOver, Reduce Motion and increased text sizes.
8. Preserve complete functionality at 920 × 600 pt through responsive disclosure and overflow.
9. Keep all library-wide aggregation, indexing, rule evaluation and thumbnail preparation off the main thread.
10. Isolate playback progress updates from workspace, settings and metadata invalidation.

---

# Review gates and required renders

Extend [WorkspaceRenderTests](/Users/yashashwisinghania/MusicBee/Tests/SonoKeepUITests/WorkspaceRenderTests.swift) and preserve existing baseline screens.

Each wave must arrive with its changed UI source, PNG renders, interaction evidence and performance evidence. Static PNGs alone cannot establish behavioral correctness.

## Wave 1 review

| Required PNG | Size |
|---|---|
| `w1_default_baseline.png` | 1280 × 780 |
| `w1_top_transport.png` | 1280 × 780 |
| `w1_top_narrow.png` | 920 × 600 |
| `w1_stacked_tabs.png` | 1440 × 900 |
| `w1_arranger_tabs.png` | 1580 × 920 |
| `w1_metadata_editor.png` | 1440 × 900 |
| `w1_thumbnail_index.png` | 1280 × 800 |
| `w1_status_selection.png` | 1280 × 780 |
| `w1_font_inheritance.png` | 1440 × 900 |
| `w1_locked_preview.png` | 1280 × 780 |
| `w1_docked_mini.png` | 1280 × 52 |
| `w1_embedded_theater.png` | 1280 × 800 |
| `w1_toolbar_overflow.png` | 920 × 600 |

**Acceptance**

- Default workspace retains its existing visual simplicity.
- No duplicate search, transport, status or navigation chrome.
- Narrow panels remain readable.
- Revert restores complete visual configuration.
- Free-tier fallback preserves saved premium configurations.
- Version 1 documents migrate safely.
- Jump navigation reaches unloaded sections without sequential page loading.

## Wave 2 review

Required PNGs:

- `w2_playback_preferences.png`
- `w2_shortcuts_table.png`
- `w2_shortcut_conflict.png`
- `w2_half_rating_exclusion.png`
- `w2_autodj_rules.png`
- `w2_weighted_mixer.png`
- `w2_speed_popover.png`
- `w2_bookmarks_waveform.png`
- `w2_crossfade_bypass.png`

Render Preferences at 840 × 600 and 780 × 540, full workspace screens at 1280 × 800, and popovers at their actual presentation dimensions.

**Acceptance**

- All new controls are reachable without Studio Pass.
- Existing shortcut assignments survive migration.
- Conflicts are explained before replacement.
- Ratings agree across table, Inspector and transport.
- Queue preservation is deterministic.
- Auto-DJ never overrides manual additions or silently relaxes exclusions.
- Bookmarks remain accurate at altered playback speeds.
- Album and protected-output transitions behave as advertised.

## Wave 3 review

Required PNGs:

- `w3_au_chain.png`
- `w3_au_picker.png`
- `w3_au_bypassed.png`
- `w3_au_failure.png`
- `w3_eq_routing.png`
- `w3_raw_tags_readonly.png`
- `w3_raw_tags_edit.png`
- `w3_raw_tag_confirmation.png`
- `w3_library_manager.png`
- `w3_library_switch_playing.png`
- `w3_library_recovery.png`

**Acceptance**

- The EQ popover remains compact.
- Active routing and bypass reasons are unambiguous.
- Plugin failures have a tested recovery route.
- Read-Only mode exposes no effective file-writing path.
- Raw-tag writes demonstrate rollback and preservation of unrelated frames.
- Switching libraries cannot contaminate data or silently interrupt playback.

## Verification across every wave

Require representative light, dark, monochrome, custom-accent, increased-contrast and large-text renders. Include long metadata, missing artwork, empty libraries, offline tracks and multilingual text.

For the 200,000-track library, require profiling of cold navigation, scrolling, filtering, alphabet jumps, Studio changes and queue replenishment. Target responsive input within 100 ms, sustained smooth scrolling on reference hardware and no synchronous main-thread library scans.

Actual native toolbar integration, desktop docking, plugin editor windows and hardware output changes require live interaction evidence in addition to the render harness.

### Review verdicts

- **PASS** permits progression to the next wave.
- **CHANGES REQUIRED** identifies specific visual or interaction defects for correction.
- **BLOCKED** applies to data safety, audio safety, entitlement leakage, inaccessible controls or material performance regressions.

**Implementation may begin with Wave 1.** The first review should prioritize the default workspace, top transport composition, narrow-window behavior and Studio preview recovery before evaluating the more elaborate configurations.

This blueprint is a read-only architecture review. No files were edited, no code was written, and no builds, tests, simulators or Git operations were performed. Runtime behavior and visual acceptance remain to be verified against the implementation.
