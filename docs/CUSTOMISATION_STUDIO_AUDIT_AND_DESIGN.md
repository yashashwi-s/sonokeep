# SonoKeep Customisation Studio

Design and implementation brief • 13 December 2026 • macOS 14+, iOS 17+, iPadOS 17+

**A listening scenario.** A listener browsing Beethoven wants to keep the recording in view while comparing movements. They open Customize, choose Album & Tracks, place Track Info above Lyrics and keep their existing Paper colors. Later, one click on Cobalt Midnight changes the palette without moving a single column. Both actions are reversible. Playback never restarts.

**First release priority.** Match swatches to active controls, keep selected rows visible during edits, name each save destination and make narrow windows readable. Ship those fixes for everyone. Put one live editor in the library. Build the paid offering around composing a workspace and choosing how music looks while playing.

[Audit](#1-in-depth-uiux-and-visual-audit) · [Research](#2-musicbee-plexamp-and-apple-native-customisation) · [Colors](#3-color-accent-skin-and-artwork-engine) · [Layouts and players](#4-structural-layouts-theater-and-mini-player) · [Studio](#5-live-customisation-studio-and-clarity-architecture) · [Studio Pass and delivery](#6-studio-pass-engineering-phases-and-release-criteria)

## 1. In-depth UI/UX and visual audit

### Evidence and limits

Baseline `545fcb9`. Inspected the eleven named Mac PNGs in `/tmp/sonokeep_mac_review_after/` and read the implementations below. Citations use unique filenames and one-based line numbers at this baseline. Mac paths are under `Sources/SonoKeepUI/` unless marked Core (`Sources/SonoKeepCore/Models/`) or App (`Sources/SonoKeepApp/`). Mobile paths are under `iOS/Sources/`. Mac images show content areas. Missing title bar controls in a capture cannot establish their absence from a running window. Mobile findings are source-based. No builds, app tests, simulators, purchase checks or performance measurements were run. Sections 3 to 6 specify proposed behavior and acceptance criteria.

### Why the accents feel wrong

| Evidence | What the implementation does | Consequence and repair |
|---|---|---|
| `appearance.png`, `graphite.png`, `paper.png` | Settings/PreferencesView.swift:754-779 paints the disk with `swatchColor` and its selected outline/check with `palette.accent`. Chrome/SKTokens.swift:78-108,130-140 sends the disk to the white-label button table. Lines 143-173,479-491 resolve a second table for foregrounds. | Dark Forest shows **#1E7B52** inside **#5AC595**. Dark Slate is #2F6EC0 vs #72AEF4. Dark Vermilion is #CD4711 vs #F57C44. The disk misrepresents the brighter active mark. Give the disk the same literal color as the live volume fill and active dot. Choose the button label independently. |
| Light swatches | SKTokens.swift:84-90,149-155 gives Vermilion #C2410E vs #BE3E0C, Slate #295D9B vs #265792 and Forest #1F6B49 vs #1B6242. | The two light values for each hue are close. Both have been made dark for text contrast. Simply swapping in today's foreground would make some disks darker still. Use separate, livelier color samples and show a real link beside them. |
| `albums.png` vs transport | Chrome/MainWindowView.swift:201 and Chrome/SKTokens.swift:242-252,868-875 propagate button tint broadly. Player/TransportBarView.swift:252,339,869 uses the foreground accent explicitly. Browser/AlbumGridView.swift:718-750,798-806 supplies an ordinary Type menu and a bordered Play button. | In the capture, Type and Play recede into dark chrome while the volume fill is bright. Inherited button tint is a risk for borderless controls. Use a foreground tint at container level, solid fill only in a button style that owns its label. Do not assert an exact composited native menu color from the source. |
| `tracks.png`, `narrow.png` | Browser/TrackTableView.swift:700-750 delegates Studio + System to AppKit. Other combinations use a neutral inactive background and draw the 2.5 pt rail only inside `if isEmphasized`. SKTokens.swift:295-344 removes accent from the inactive fill. Playing wash also excludes selection. | Opening an edit field makes the target row look unrelated. Keep a rail and separate speaker glyph in both focus states. Give keyboard focus its own outline. Retain AppKit's paired system selection and text colors where used. |
| `tracks.png`, three gray All markers | Browser/ColumnBrowserView.swift:819-858,879-888 tests `isFocused` for both fill and capsule. Empty selection means All. Non-system capsules become tertiary ink when focus moves. | This affects All and each selected value. Pin the marker to selection, reserve the outline for focus, keep a fixed marker gutter and label the clear action with its scope. |
| `tracks.png`, orange Save to Library | Inspector/InspectorDrawerView.swift:757-770 applies prominent style and tint even when no fields are dirty or a save is underway. Lines 357-391 offer a global writing change above a CUE restriction. | A peach rectangle still invites a click. Show a neutral disabled state with “No changes”, a progress state with “Saving to Library”, and a solid button only for an actionable edit. For a CUE-only selection say “CUE tracks save to Library only” and omit the irrelevant writing invitation. Preserve confirmation for eligible files. |
| `mono.png`, System | PreferencesView.swift:757-758 special-cases Mono. SKTokens.swift:225-257,479-481 substitutes monochrome ink or fill while other System variants combine control accent, link color and inherited tint. | System can look like another Graphite. Label the existing Mono override “Ink (theme default)”. Offer a distinct “System accent” choice that follows the OS. Never silently replace an explicit selection. |
| Mobile picker | Design/MobileDesignTokens.swift:253-315,321-375 repeats separate color tables and uses button fills for free and Supporter swatches. Lines 425-485 also resolve fixed vs adaptive schemes and entitlement. | A custom Mac-only patch leaves two inconsistent pickers. Resolve the same sRGB roles in Core for both UI frameworks, then bridge system colors locally. |

### Mac walkthrough

| Place | Comprehension gap | Change to ship |
|---|---|---|
| Appearance, Paper, Graphite, Mono | All four thumbnails repeat one diagram with the current accent. Paper fixes Light, Graphite fixes Dark, Studio and Mono adapt. Light Mono has #F4F4F3 and white against Paper's #F6F4EE and #FDFCF9. `mono.png` itself is dark. Light similarity follows from the Light thumbnail and tokens. The sample repeats two fictitious songs and Reset is at the lower edge. PreferencesView.swift:655-715,720-753,783-844 and SKTokens.swift:200-208,493-548. | Split Theme from Automatic / Light / Dark. Use a real cover, row, facet, panel edge and transport per thumbnail. Preview the chosen scheme. Expose Reset Look in the heading. Preserve the existing accurate density sample for empty libraries. |
| Toolbar | Chrome/MainToolbar.swift:60-108,212-244 already offers Layouts, Row Density, Right Panel, Theme, Accent, columns and sidebar from View. These direct pickers commit choices by name. The missing step is seeing how several choices fit together before saving. | Keep quick switches for familiar commands. Put “Customize Current View…” first, show the active layout name and route existing commands through the same preview-aware resolver. |
| Workspace | `workspace.png` starts with disabled Library, seven near-identical checkboxes, generic “Dynamic user items”, Customize Sidebar, then “Default Panel” bound to the current panel. The active layout scope appears later. PreferencesView.swift:887-969,974-1060,1115-1126. | Lead with “Editing Songs · This layout”. Use a clickable diagram. Label Library “Always shown”, use real counts, label the panel “Right side in Songs”. Keep Settings search as a direct route to each editor. |
| Named layouts | Chrome/ManageLayoutsSheet.swift:169-186,191-235 offers Apply, Update and Duplicate. State/AppState.swift:7132-7169,7387-7406 persists some changes already, treats secondary windows separately and guards inspector edits. | Choose one save model. Show “Saved to Songs” after a successful write, “This window only” in a secondary window, and “Save as Copy” when forking. Remove redundant Update where the same fields autosave. |
| Tracks and width | `tracks.png` clips artist, album, genre and work titles across adjoining columns. `narrow.png` ends at Year. The first row is bold like a playing title. MainWindowView.swift:84-88,126-139,631-648 reserves 180/480/270 pt minimum widths when all three columns are present, before separators. Core LayoutAndPreferences.swift:41-63 defines nine visible columns. TrackTableView.swift:1251,1587-1611,2783-2827 uses density and persists widths. | At 920 pt the three minima already exceed the window. Preserve Title, Artist, Time and the active sort cue. Offer “4 more columns” with Fit and Scroll choices. Show full values on hover, focus or touch details. Never persist responsive hiding as a user edit. |
| Albums | `albums.png` gives the anniversary strip most of the top row, compresses release type to “Type”, clips a Beethoven title and presents a slider with no visible size. AlbumGridView.swift:199,708-750,931-945,1081-1148 stores global zoom, 128 to 224 pt in 16 pt steps, with one-line title and artist. | “Release type · All”, visible sort direction, “Covers 160 pt”, two-line title option, per-layout zoom, editable captions. Make On This Day collapsible with a preference to show it again. Preserve the cover placeholder's aspect and identify the album even without art. |
| Sidebar | `empty.png` and `narrow.png` show truncated Portable & Folder Sync, empty section headers and a lone plus. In `tracks.png` a section meets the footer edge. Chrome/SidebarView.swift:110-131,190-225,267-278,530-545,711-757 puts customization in contextual menus and creation at the bottom. | Surface “Edit Sidebar” in Studio. Use “Portable Sync” with full help at small widths. Put “Add” beside plus, keep bottom scroll clearance, offer Hide empty sections with recoverable hidden items. Retain the active destination until the user navigates away. |
| Right side | Two rows of segments repeat Lyrics. Chrome/RightSidePanelView.swift:12-69,330-355 chooses one mode and prioritizes playing or selected lyrics. The nested Inspector edits tags, art and lyrics. | Name reading “Live Lyrics” and editing “Edit Lyrics”. Put “Playing” or “Selection · 3 tracks” beside each panel title. A queue always follows playback. Make close act on the named pane. Keep pending edits safe. |
| Transport | `narrow.png` loses stars. `tracks.png` puts love, rating and WAV detail far from the title. MainWindowView.swift:10,86,127,135,182 hardcodes 60 pt clearance. Player/TransportBarView.swift:29-48,129-178,421-481,855-872 drops rating below 1040 pt and mixes source format and live output cues. | Keep a compact metadata cluster with labeled overflow. Separate “File · WAV 16/44.1” from “Output · Built-in 48 kHz”. Make the route open the existing signal path. Use one measured dock height everywhere. |
| Empty library | `empty.png` has useful add/sample actions but an apparently available Play between dim skips. TransportBarView.swift:269-293,330 and AppState.swift:3106-3126 allow Play to choose a selection or first available row when stopped. | Resolve whether a playable item exists, including virtual rows, before disabling. When truly empty, show “Add music to play” and keep the two library actions. Offer a clearly labeled local sample preview with no automatic import. |
| General and Audio | `general.png` separates Library Only from the explanation below disabled ID3 and rating controls. `audio.png` has gray switches whose thumb position carries much of the meaning. Settings/PreferencesView.swift:424-490, Player/AudioDevicePickerView.swift:166-184,409-469,562-589. Exclusive and DoP can enable Bit-Perfect. Auto Sample-Rate is not explicitly disabled there. | Put “Requires Safe Tag Writing” by dependent controls. Show “On”, “Off”, “Unavailable on this device” and actual “Active” separately from requested settings. Explain coupled switches inline. Never infer a disabled route from a gray screenshot or let a theme change any audio choice. |

### iPhone and iPad walkthrough

| Place | Existing behavior and risk | Design response |
|---|---|---|
| iPhone Appearance | Settings/MobileSettingsView.swift:229-250 displays just the accent while VoiceOver gets theme too. Settings/MobileAppearanceSettingsView.swift:41-60,111-129,198-216,241-257,291-305 interleaves free and Supporter sections and sends locked taps to the store. Store/SupporterView.swift:38-48,109-160,207-242,383-426 repeats selectors. | One catalog, visible “Paper · Forest”, one “Studio Pass” badge on a paid tile, same preview action everywhere. The purchase view explains terms and restoration. It needs no second preference editor. |
| Alternate icons | Store/SupporterStoreManager.swift:402-407 reports success when the platform says alternate icons are unsupported. App/SonoKeepMobileApp.swift:520-527 then persists the result. Settings/MobileAppearanceSettingsView.swift:392-395 also records the choice in its fallback branch. The highlighted icon can disagree with the Home Screen. | On an unsupported device keep the real OS icon selected and show “Alternate icons unavailable on this device”. Never announce success on this branch. |
| Home | Home/MobileHomeView.swift:195-222,240-248,263-281 auto-adds Smart Playlists when none are pinned and puts Customize near the end. Home/HomeSectionEditorSheet.swift:10-18,67-78,114-141,176-210 already supports drafts, hiding, reordering and Smart Playlist / Genre pins. | Put Edit in the heading. Represent the implicit shelf as “Smart Playlists · Automatic” with an explicit Off state. Explain empty or missing choices in the editor. Preserve free pins. |
| iPhone Now Playing | Playback/NowPlayingView.swift:104-125,151-162,227-250,367-415,521-556,640-715 combines queue sheet, inline lyrics, one scrubber and four art treatments. An automatic 8% light / 14% dark wash has no user scope here. Playback/MobilePlaybackController.swift:1459-1490,1517-1558 already processes a 16 by 16 saturation-weighted mean off main. | Offer “Customize Player” in More. Stage changes should affect hierarchy and readable details. Keep Queue and Lyrics explicit. Preserve the single lyrics scroller at large type. Show art-matching state, source and fallback. |
| iPad workspace | iPad/IPadWorkspaceView.swift:182-225,432-469,509-547,563-635 has a balanced split, 220 to 320 pt sidebar, window actions and dock. Previous depends on width and text size, Repeat on expanded width, and Queue and Lyrics disappear from the dock at accessibility sizes. | Distinguish “Open Here” and “New Player Window”. Offer compact overflow so actions stay reachable at every size. Preview dock contents and restore each window's preferred arrangement after resize. |
| iPad Now Playing | Design/MobileDesignTokens.swift:96-108 switches at 680 pt or 900 pt at accessibility3+, with a 46% or 48% leading column clamped to 310 through 520 pt. iPad/IPadNowPlayingSplitView.swift:287-320,330-372,569-618,754-798,944-971 uses a palette canvas and split or stacked destinations. The iPhone wash is absent from this canvas. | Share the stage resolver, keep individual size rules, restore the selected panel across transitions, and disclose why a requested split is temporarily stacked. |

### Fifteen fixes in order of user impact

Ranked by risk to a person's work, frequency and reversibility. The ranking reflects design judgment. No usage frequency was measured.

| Rank | Fix | Observable acceptance condition |
|---:|---|---|
| 1 | Keep the edit target visible | Tab from a selected row to Tags. Its rail stays and the panel names that track. |
| 2 | State where edits go | A CUE selection never implies file writing. A clean form never looks ready to save. |
| 3 | Unify accent roles | A Forest disk, active indicator and filled progress segment share one resolved value. |
| 4 | Keep filtered context visible | “All genres” and selected facet values keep their marks when focus moves. Clearing tells which filters will clear. |
| 5 | Preview before purchase | A locked tile previews on the current album with no purchase dialog. Revert restores it. |
| 6 | Explain edit scope and saving | Every change identifies its window, layout or device. A failed write never reports Saved. |
| 7 | Make layouts visible | Toggling the right zone changes the real workspace and the diagram in one interaction. |
| 8 | Restore narrow-window legibility | At 920 pt the title, artist and time remain available, with overflow showing omitted fields. |
| 9 | Distinguish theme from brightness | Switching Paper to dark preserves Paper geometry, active layout and pinned accent. |
| 10 | Separate selection, playback and focus | Three simultaneous states are recognizable in grayscale and by VoiceOver. |
| 11 | Unify player and dock actions | Every hidden action is in More at compact and accessibility sizes. |
| 12 | Clarify audio status | File format, requested settings and actual output cannot be mistaken for one another. |
| 13 | Make Home predictable | Explicitly hiding the automatic shelf survives reopening Home. |
| 14 | Expose cover and caption controls | A long work title can wrap and zoom displays a value in points. |
| 15 | Make first use and recovery clear | Empty Play gives a reason, Reset only touches design, Undo returns to the previous arrangement. |

## 2. MusicBee, Plexamp and Apple-native customisation

### Research basis

- [MusicBee](https://getmusicbee.com/) explicitly supports making and sharing skins and lists Theater Mode and visualizers separately. Its [interface illustration](https://getmusicbee.com/img/hero_img/mb-hero-interface-min.png) shows the same music in a large library, a desktop strip and a compact queue. Its [collection view](https://getmusicbee.com/img/hero_img/hero-img-top-min.png) places track information below a list on the right, and its [skin illustration](https://getmusicbee.com/img/hero_img/hero-img-skin-min.png) preserves a recognizable waveform across colors. Organization, appearance and listening surface can each be chosen independently.
- [Plexamp's product page](https://www.plex.tv/plexamp/) and [Plex's walkthrough](https://www.plex.tv/blog/plex-pro-week-24-my-plexamp-music-journey/) document extracting key colors from album and artist artwork, visualizers and editing Home. Use the record as a source of color. Color matching the meters is a SonoKeep proposal.
- [Apple's Color guidance](https://developer.apple.com/design/human-interface-guidelines/color) calls for consistent color meaning, variants for contrast and scheme, native pickers and redundant cues. Use AppKit table semantics, native splitters, menus, undo and focus on Mac. Use Dynamic Type, accessible reorder actions and size-aware navigation on mobile.
- In a [Mac local player discussion](https://news.ycombinator.com/item?id=44515266), listeners ask for column browsing, customization and smart playlists. See also the repository's `research_notes/SonoKeep market and competitor audit/user_needs.md:40-69`. This is qualitative evidence. It does not establish a popularity ranking or willingness to pay for specific skins. The detailed MusicBee wiki was inaccessible. The setups below translate the requested workflows and observed examples, without claiming every exact arrangement is a verified MusicBee default.

### Translate the workflow

| Listener's job | Mac | iPhone | iPad |
|---|---|---|---|
| Keep a familiar desk while changing skins | Pick a theme with “Keep my accent” in Look. Save layout independently. | Same theme, compact thumbnail of the current song. | Preview in the focused scene before applying to this device. |
| Arrange panels visually | Hit a diagram zone, then choose content or move it with a handle. Add a second pane or sidebar cover. | Order the analogous Home shelves and player pages. The mini strip opens the selected stage. | Drag panel chips between side, lower split and dock. Offer Move commands. |
| Compare recordings without losing the cover | Album & Tracks with a fixed horizontal cover rail, composer's name, work and duration. | Grouped list with a sticky album summary. Tap for all tracks. | Pinned rail at wide sizes, sticky summary in a narrow split. |
| Build an archive | Select native fields, Custom Tags or Virtual Tags in Columns and Facets. Pin a custom cover caption. | Show the same field in a subtitle, detail row or filter sheet. | Use the same caption tokens and a collapsible filter rail. |
| Set information density | Zoom covers and change grouping, card captions or wave bar independently. | Pinch snaps to a column count. Provide a labeled size picker too. | Per-window grid zoom, keyboard commands, dock size and seek style. |
| Listen across the room | Theater uses album or local artist backdrop, lyrics, meters or liner notes. | Player stages swap the emphasis between art, text and signal. | Full-window stage or stage beside queue, with an optional separate window. |
| Keep control while working | Floating strip expands into a small deck with queue. | In-app bottom strip and system playback surfaces. | Dock and an optional player scene, respecting iPad window management. |
| Share a setup | Export theme and layout independently through Save and Share. | Open via Files, preview, choose supported parts. | Same importer with a mapping summary for Mac-only zones. |

**Design rule.** A theme may change the shape of a divider, never which divider exists. Layout owns structure. Listening Modes owns temporary presentations. A named starter is the only one-click action that deliberately combines them, with the changes shown first.

## 3. Color, accent, skin and artwork engine

### Surface contract

All hex values are opaque sRGB. Canvas is the space behind content. Surface is a table or card. Sidebar includes stationary navigation. Raised is a popover or editor. Hairline is decorative only. Text and Detail are the only default reading colors. Selection is a solid row background for the preset, paired with a separate accent rail. Do not put translucent layers between these pairs. Treat window chrome drawn by the OS as system-owned.

**Contrast arithmetic.** The last column is the minimum Text / Detail contrast, each against Canvas, Surface, Sidebar, Raised and Selection in that row. For each component divide by 255, then use c/12.92 for c ≤ 0.04045, otherwise ((c+0.055)/1.055)^2.4. L = 0.2126R + 0.7152G + 0.0722B. Ratio = (lighter L + 0.05)/(darker L + 0.05). The tables use calculated values rounded to two decimals. Compare unrounded values for acceptance. Across 200 text/background pairs, minima are 9.36:1 primary and 6.25:1 secondary. This exceeds [WCAG 2.2 normal text AA](https://www.w3.org/TR/WCAG22/#contrast-minimum) at 4.5:1. Decorative dividers and selection fills alone are not indicators. Use a 3:1 minimum for [meaningful edges and state marks](https://www.w3.org/TR/WCAG22/#non-text-contrast). These calculations cover the specified colors. Native controls and artwork composites still require visual verification.

#### Light

| Theme | Canvas | Surface | Sidebar | Raised | Hairline | Text | Detail | Selection | Min ratios |
|---|---|---|---|---|---|---|---|---|---|
| Studio | #F4F6F9 | #FFFFFF | #E8EDF3 | #FCFCFE | #D1D7DF | #17202B | #465260 | #D9E8FC | 13.22 / 6.41 |
| Paper | #F5EDDB | #FFFAF0 | #EBE0C8 | #FFFDF6 | #D3C5AA | #2C241C | #574C3C | #ECDDC0 | 11.39 / 6.26 |
| Graphite | #E5E9EB | #F2F5F6 | #D5DBDE | #FAFCFD | #BDC6CA | #161E23 | #394951 | #CFDDE5 | 12.07 / 6.69 |
| Obsidian | #FFFFFF | #FFFFFF | #F0F0F0 | #F8F8F8 | #CDCDCD | #070707 | #474747 | #DADADA | 14.41 / 6.65 |
| Vinyl | #FAEBCB | #FFF4DD | #F2D9AA | #FFF9E8 | #D7B981 | #302110 | #60431F | #FFDBAD | 11.31 / 6.59 |
| Cobalt | #EBF0FE | #F6F8FF | #DCE4FA | #FDFDFF | #BDCBEF | #101C41 | #354373 | #CEDCFF | 12.10 / 6.95 |
| Sage | #ECF2E8 | #F8FBF5 | #DAE7D5 | #FDFEFA | #B8CCB4 | #162A20 | #3A5142 | #CCE2D0 | 11.08 / 6.31 |
| Mono | #F8F8F8 | #FEFEFE | #DEDEDE | #FFFFFF | #999999 | #101010 | #393939 | #D4D4D4 | 12.84 / 7.79 |
| Copper | #F4E5DE | #FFF6F2 | #E9D3C8 | #FFFBFA | #D5B19F | #331D18 | #5B3D34 | #F5CEB9 | 10.84 / 6.67 |
| Frost | #E8F5F8 | #F6FBFE | #D3EAF0 | #FAFEFF | #AFCED8 | #102B36 | #34505E | #C5E6F1 | 11.23 / 6.50 |

#### Dark

| Theme | Canvas | Surface | Sidebar | Raised | Hairline | Text | Detail | Selection | Min ratios |
|---|---|---|---|---|---|---|---|---|---|
| Studio | #16191F | #20242C | #191E26 | #2B313C | #3B424F | #F3F6FB | #BEC8D6 | #293F59 | 9.94 / 6.37 |
| Paper | #201C16 | #2C261D | #252016 | #393126 | #554938 | #F9EED7 | #D9C8AB | #463924 | 9.75 / 6.84 |
| Graphite | #17191B | #222528 | #101214 | #30353A | #464D53 | #F2F5F7 | #C0C9D0 | #34414A | 9.58 / 6.25 |
| Obsidian | #000000 | #080808 | #000000 | #161616 | #303030 | #FFFFFF | #BDBDBD | #242424 | 15.52 / 8.26 |
| Vinyl | #20170E | #322416 | #271C10 | #42311D | #634B2A | #FFEFD3 | #E9C795 | #513619 | 9.80 / 6.91 |
| Cobalt | #0A1128 | #121F40 | #0D1734 | #1D2C55 | #33487E | #F1F5FF | #BACBFA | #233E72 | 9.61 / 6.49 |
| Sage | #111D17 | #1C2C22 | #16241D | #283C30 | #415E4C | #ECF8EE | #B8D5C1 | #294737 | 9.38 / 6.50 |
| Mono | #161616 | #202020 | #101010 | #303030 | #707070 | #F8F8F8 | #CDCDCD | #383838 | 11.04 / 7.38 |
| Copper | #201513 | #30211D | #271A16 | #402B23 | #664237 | #FDEDE6 | #E4C0AE | #513327 | 9.95 / 6.72 |
| Frost | #091C24 | #122B35 | #0B222C | #1B3945 | #385966 | #E7F9FF | #B9D8E3 | #214655 | 9.36 / 6.75 |

### Character beyond color

Use the same photograph, title and selection across the gallery. A theme changes paint, heading treatment, separators and artwork framing inside fixed layout bounds. User overrides for fonts, radius, chrome and accent win. Show a gallery caption such as “Warm paper · serif headings · ruled rows”. Opening a tile reveals the two schemes side by side.

| Key and public name | Defining detail | Default accent / type / cover |
|---|---|---|
| Studio · Studio | White list inset in a cool sidebar, quiet single separators, no border around every group | System / System / 8 pt |
| Paper · Warm Archival Paper | Warm margin around an ivory page, serif work headings, a single rule under each album title and small disc numerals | Vermilion / Editorial / 2 pt |
| Graphite · Anodized Graphite | Recessed dark rail, raised instrument strip, tabular times on aligned baselines, square section joins | Forest / Technical / 2 pt |
| Obsidian · Pure OLED Obsidian | True black listening canvas, no card shadows, artwork floats in open space, actions outlined on focus | Graphite / System / 8 pt |
| Vinyl · Vinyl Cream | Butter-colored sleeves, thick inset mat around covers, large rounded numerals and one warm control mark | Amber / Rounded / 2 pt |
| Cobalt · Cobalt Midnight | Navy stage, blue-gray navigation, fine chapter rails, two-level title and catalog-number hierarchy | Cobalt / Technical / 8 pt |
| Sage · Sage Listening Room | Muted green navigation, rounded album groups, borderless player deck with one soft seam | Sage / Rounded / 14 pt |
| Mono · Studio Mono Ink | Grayscale navigation, square covers, hard baseline rules and an outlined selection bracket. No chromatic control until explicitly chosen | Ink / Technical / 2 pt |
| Copper · Copper Tape | Umber footer, tabular side and track index, short tick marks on the timeline, unframed list | Copper / Technical / 2 pt |
| Frost · Nordic Frost | Pale cyan margin, open cards with a fine top edge and plain sans headings | Slate Blue / System / 14 pt |

Ink uses #202020 on Light and #ECECEC on Dark with opposite-polarity labels. Studio follows system appearance. Initial Paper and Vinyl tiles show Light, Graphite, Obsidian, Cobalt and Copper show Dark. A gallery thumbnail's sample mode never overrides a person's chosen brightness. Always show Automatic, Light and Dark as selectable. Preview “Automatic · Dark now” using the actual host scheme.

### One color resolver, five visible roles

Create a framework-independent value with sRGB components in Core. Resolve per window from theme, scheme, accessibility, accent source, scope and optional artwork seed. Pass a resolved value into both the AppKit coordinator and SwiftUI environment. Invalidate visible rows on scheme, focus and palette changes. Keep the track model and table identity intact.

| Accent | Light fill / label (ratio) | Dark fill / label (ratio) | Foreground Light / Dark | Min foreground Light / Dark |
|---|---|---|---|---|
| Vermilion | #E94F20 / #000000 (5.60) | #FF8653 / #000000 (8.79) | #982D09 / #FFA179 | 5.22 / 5.13 |
| Slate Blue | #4078D6 / #000000 (4.88) | #80B6FF / #000000 (10.05) | #174A91 / #9CCDFF | 5.84 / 6.08 |
| Forest | #169764 / #000000 (5.64) | #61D59B / #000000 (11.50) | #10593B / #88E8B6 | 5.64 / 6.88 |
| Graphite | #555B66 / #FFFFFF (6.83) | #C1C7D0 / #000000 (12.35) | #373B43 / #DCE0E6 | 7.58 / 7.65 |
| Amber | #E69C16 / #000000 (9.13) | #FFC258 / #000000 (13.11) | #714100 / #FFDA85 | 5.76 / 7.54 |
| Cobalt | #315BFF / #FFFFFF (5.16) | #839EFF / #000000 (8.30) | #2339AC / #B6C6FF | 6.29 / 6.04 |
| Rosewood | #CE455D / #000000 (4.63) | #FF8196 / #000000 (8.83) | #8D1E38 / #FFB2BF | 5.96 / 5.97 |
| Sage | #6D996D / #000000 (6.43) | #99D49B / #000000 (12.25) | #345831 / #B1E3AC | 5.48 / 6.98 |
| Copper | #CF7139 / #000000 (6.07) | #F89A63 / #000000 (9.79) | #81390F / #FFBA8C | 5.61 / 6.11 |
| Plum | #9852B7 / #FFFFFF (4.97) | #D6A0EE / #000000 (10.12) | #652684 / #EAC2FF | 6.55 / 6.59 |

The first two pairs are **swatch and fill / label** with label contrast in parentheses. The third gives **foreground** for small links and glyphs. The last gives its calculated minimum across the same 50 backgrounds per scheme. Minimum static foreground is 5.13:1. Minimum on-fill label is 4.63:1. System is resolved from the host at runtime, so it has no fixed hex.

| Role | Exact rule |
|---|---|
| swatch | 24 pt disk in a 44 pt touch target, with neutral border if needed. Match the source exactly. A 2 pt gap separates it from the selected check and outline. Show name and selected state in text. |
| fill + onFill | Use the swatch value for prominent fill, active dots and elapsed track. Choose the higher contrast of white and black for the label. Add a 1 pt foreground keyline if the fill is below 3:1 against its neighbor. Do not force white text. Where the OS owns the label, let it own the paired fill or provide a complete accessible button style. |
| foreground | Use the table's foreground for small icons and links. Underline links on focus and when Differentiate Without Color is enabled. Never propagate the prominent fill as window tint. |
| softWash | Mix fill into the destination at 8% Light or 12% Dark in encoded sRGB, rounded to 8-bit once. Use for hover, small chips and playing rows. Resolve to an opaque color and check the final text. Do not stack washes. |
| ring | Start with foreground. Draw a 2 pt outline separated by a 1 pt gap using the local surface, or preserve the native keyboard ring. Enforce 3:1 against adjacent surfaces. For selected rows use a separate 3 pt leading rail with rounded ends, 4 pt inset. |

**State precedence.** Idle row → optional zebra → playing wash → selected solid. Keep an independent speaker or pause glyph for the current track and a rail for selection. Inactive selection blends Selection 60% and Surface 40%, retains the same rail, loses only the focus outline. Use foreground as a rail keyline when fill lacks contrast. Reserve 8 pt on the leading edge even when unselected. In native Studio + System keep AppKit's text/background pair together, add the rail to the leading gutter with a contrasting boundary and avoid tinting selected text twice. Hover never overwrites selection. Disabled controls use a neutral surface and readable detail reason, no active-color fill. Destructive, warning, success and output integrity retain their own symbol and label.

**Custom Accent.** Look → Accent → Custom opens the platform color panel or picker, with wheel, brightness, RGB and a synchronized six-digit sRGB hex field. Accept optional # and either case, normalize on commit and reject alpha. Show the last valid color while typing, inline “Enter six hex digits”, a checkable Light/Dark preview and “Copy Hex”. Convert wide gamut to sRGB for storage. Preserve the entered disk. For derived text, search OKLCH lightness toward the contrasting pole, reducing chroma to fit gamut, until the rounded candidate clears 4.5:1 on every destination it serves. If no candidate works, use local primary ink. Show “Text adjusted for readability” and both values. Example: white on Paper gives a white disk, black button label and a dark boundary. Never turn the requested disk gray. Coalesce wheel motion into one undo action. Keep five recent colors locally.

**Accessibility overrides.** Increase Contrast targets 7:1 reading text and 4.5:1 meaningful edges. Fall back to primary or black/white as necessary. Reduce Transparency uses opaque local canvases. Differentiate Without Color adds checkmarks, current-track symbols and labeled controls. Reduce Motion freezes decorative animation. Keep focus visible and native menus keyboard navigable. Announce a changed selection once on commit. Never announce every color sample, meter update or elapsed second.

### Artwork matching and scope

Two controls answer different questions. **Match artwork** chooses the source treatment. **Accent scope** limits where it appears. Show a single summary, e.g. “Forest for lists · Indigo Sessions for the player”. Use “Full Atmosphere” only inside its named group. A locked manual accent remains stored underneath any temporary artwork value.

| Match artwork | Transport & Waveform | Controls & Selections (default) | Full Atmosphere |
|---|---|---|---|
| Off | Manual accent in player, theme default elsewhere | Manual accent on all interactive marks | Same plus manual wash on stage and chrome |
| Subtle Chrome Wash | Manual player marks, gentle art wash behind transport | Manual controls, wash in player and Now Playing header | Extend wash to sidebar header and right panel header |
| Full Atmosphere | Art-derived player marks, theme defaults elsewhere | Art-derived controls and rails, stable neutral surfaces | Art-derived marks, stage backdrop, header washes and meter colors |

- Default new installation is Off on Mac. Keep existing mobile Now Playing wash as a free Subtle treatment, confined to the player by default. Paid extensions can paint more chrome. Subtle uses the current 8% / 14% Light / Dark behind the player and half that on headers. Full uses at most 16% / 22% on the stage and 8% / 12% on headers. Lists, editor fields, error badges and route status remain stable. Recompute text after mixing, reduce wash until it passes, then fall back to flat canvas. Keep reading text over opaque backing when imagery varies spatially.
- Reuse decoded local artwork. Sample a 48 by 48 sRGB thumbnail on a cancellable utility task. Ignore transparent pixels, letterboxing and extreme lightness. Quantize into 24 hue bins, weight by population and chroma, choose a dominant and a related secondary at least 30 degrees apart. Avoid a single arithmetic mean of opposing hues. Fall back to the manual accent for low-chroma, missing, corrupt or placeholder art. Give users “Use this color” to pin the current seed without depending on the file.
- Cache seeds by artwork hash and algorithm version with a bounded least-recently-used cache of 256 entries, excluding decoded images. Derive per-scheme roles separately. Share in-flight requests and compare track ID, hash and generation before publishing. Do not repaint on row selection. Wait 180 ms after rapid skips, then crossfade the affected backgrounds for 240 ms or swap immediately under Reduce Motion. Keep small text on stable opaque surfaces across transitions. Pause retains the current palette, clearing the queue restores manual colors.
- Match meter bars to the resolved primary and secondary at a track boundary. Amplitude drives height only. No flashes, strobing, continuously changing hue or fabricated signal. No network artwork lookup for Studio.

### Type, row and cover details

- System uses the platform body and semibold title. Editorial Serif uses the system serif design for album, work and lyric headlines with system sans body. Technical Mono uses monospaced design for format, duration, track numbers and meter labels. Rounded applies to headers and player numerals. Use system script fallback, preserve bidirectional alignment, and keep titles readable in Japanese as in the captures.
- Preserve Core LayoutAndPreferences.swift:739-768,795-819. The table actually uses body 11, 13, 15 or 17 pt plus 7, 13 or 21 pt padding. Standard 13 pt produces 20, 26 or 34 pt rows. Use the density function and retire the older independent height property. Increase the row minimum for font ascent, descent and glyphs. Anchor by visible track ID through a density change. Mobile uses Dynamic Type and a minimum 44 pt tap target.
- Cover corner choices are Sharp Vinyl 2 pt, Classic 8 pt and Soft Squircle 14 pt with a continuous curve. Cap at 20% of edge for thumbnails. Preserve aspect ratio and full sleeve by default. One physical pixel keyline for a white cover on Paper. Use a stable placeholder with title and artist initials.
- Zebra Off / Subtle / Strong mixes primary ink into Surface at 0%, 3% or 6%. Alternate on track ordinal, excluding headers. Hairline uses one physical pixel. Soft Card uses an opaque raised surface, 10 pt continuous corner and 8 pt inner padding. Forbid stacked card backgrounds. Recheck all computed contrast.
- Stars, Dots, Hearts and Numbers share the existing 0 to 100 rating storage (TransportBarView.swift:1238-1243). Five steps map to 20-point increments with a separate Clear command. Changing glyph never rounds existing values in storage. Hearts use five outlined units labeled “Rating”. Love remains an independent single filled heart with its own accessible name. Numbers show e.g. “4/5”. Arrow keys and accessibility increment/decrement change one step.

## 4. Structural layouts, Theater and Mini Player

### Live panel arranger

Open View → Customize → Layout or choose Arrange Panels from the layout name. A diagram in the editor mirrors the actual proportions and selected zones. The library remains interactive. Example at desktop width:

```text
Editing Power Desk                            This layout
┌─────────────┬───────────────────────────┬─────────────────┐
│ Sidebar     │ Filters · Top             │ Track Info      │
│             │ Genre │ Artist │ Album    │ Selection       │
│             ├───────────────────────────┤                 │
│             │ Album & Tracks            ├───── 44% ───────┤
│             │ Cover │ Title       Time  │ Live Lyrics     │
│ Playing art │       │                   │ Playing         │
├─────────────┴───────┴───────────────────┴─────────────────┤
│ Transport · Studio                 Waveform        Output │
└───────────────────────────────────────────────────────────┘
Right side        [ One pane ] [ Split ✓ ] [ Hidden ]
Upper             Track Info                 Selection
Lower             Live Lyrics                Playing
                  Swap panes             Reset right side
```

1. Click a region to select its settings. Its outline appears in both diagram and library, with a short label. A separate eye control changes visibility. An empty slot says “Add lower pane”. Never use a single unlabeled click to do both selection and hiding.
2. Drag the zone's handle onto a highlighted target to Move or Swap. An insertion line previews top, bottom or side. Incompatible targets explain why, e.g. “The transport stays on the bottom edge”. Escape cancels. Keyboard arrows traverse zones, Space toggles visibility, Return opens choices. Provide equivalent Move, Swap, Show and Hide actions for VoiceOver and touch.
3. Layout owns sidebar visibility, browser placement and fields, presentation, columns, grouping, zoom, captions, pane stack and transport. Sidebar section order remains a device preference unless the user explicitly chooses “Override in this layout”. A hidden part is recoverable from the diagram. Always leave the library, navigation route and Play/Pause reachable.
4. Use actual content width after Studio and native chrome. Budget sidebar 180/210/280 pt, center minimum 480 pt, right 270/310/420 pt, plus measured dividers. Reserve 220 pt more for a left browser. First shrink rails within limits. Then move a left browser above, collapse the sidebar, and fold the right side into a named toolbar drawer in that order, stopping when it fits. Keep the just-edited zone open as a temporary drawer. Below 480 pt use a compact list. Never store automatic collapse as intent. Restore with 24 pt hysteresis. “Filters moved above tracks to fit · Show preferred layout” explains the first change.
5. Protect Inspector editing before any operation that removes or retargets it. Reuse AppState.swift:7387-7396. Keep the draft mounted where possible. Otherwise offer Save to the actual destination, Discard or Cancel before moving. Cancel restores the diagram. A layout preview never commits tags, changes playback or modifies the queue.

### Album & Tracks

Choose Tracks / Albums / Album & Tracks from the same view menu, retaining search and filters. In hybrid view the first 144 pt is a pinned album rail with 12 pt insets and a 120 pt square sleeve. A 28 pt header shows album, album artist, release year and track count. Disc headers precede their tracks. The default order is album artist, album, disc, track, stable ID. The menu distinguishes “Sort albums by” from “Sort tracks within albums by”. Group by canonical release identity, including compilations and disc normalization from Core AlbumGrouper.swift:244-294. Never merge by title alone.

- One vertical scroll owner. The rail moves vertically with the album and stays fixed during horizontal scrolling. Within a long group clamp the sleeve top between group start and group end minus sleeve height. For a short EP or single shrink to the available block with a 40 pt minimum, allocating a fixed-height summary if necessary. No overlap or empty cover-height spacer for every single. Below 560 pt center width switch to an inline 44 pt album summary. Restore rail width on expansion.
- Single click selects the album's **visible** rows and labels the count. Double click or the visible Play Album button starts from the first playable visible track in disc order. Return activates the focused album, Space keeps the current Play/Pause command. On touch, tap cover to expand, separate Play button to start. Context menu offers Play Next, Add to Queue and Show Entire Album if filtered. Say “3 of 12 tracks shown” before a subset action. An offline-only group offers Locate. Never skip from a filtered action into hidden tracks silently.
- Preserve per-track selection by ID and range semantics. The inspector receives the same selection as the table. Album selection across many tracks can be a query snapshot plus exclusions until a command needs IDs. Do not allocate an array of every track on click. CUE rows keep their own track IDs and durations.
- **Performance dependency.** TrackTableView.swift:193-202 disables virtualization when grouping is present and lines 1769-1790,1853 onward build grouped rows. Adding a cover to that code path will not meet the 500k requirement. Use indexed, generation-stamped row descriptors containing row kind, group ID, ordinal and group bounds. Materialize ordinals during background query preparation, page descriptors and fields, and use fixed row units for headers, singles and tracks. Compute visible ordinals arithmetically. Provide O(1) lookup for a resident descriptor and group bounds, O(visible rows + overscan) rendering and bounded page and thumbnail caches. Avoid a full row array per window, repeated OFFSET scans and per-row count queries. Sorting, indexing, paging and whole-group commands have their own costs. Never advertise all work as constant time.
- Keep the prior snapshot while a filter changes, show “Updating albums” after 200 ms, and ignore late generations. Restore the first visible track and offset on success. If absent, restore the closest surviving group. On failure keep the prior results clearly labeled with Retry. Reuse existing scroll and column edit protections. Only visible groups request art.

### Right side, sidebar and filters

**Stacked right side.** A vertical native split hosts one or two independently titled modules. Artwork, Track Info, Live Lyrics, Up Next and Inspector are choices. Start with Artwork or Track Info at 44% over Lyrics or Up Next. Inspector is single-instance and follows selection. Artwork, Track Info and Lyrics can follow Playing or Selection. Up Next always follows playback. A visible source chip states the actual source, including fallback “Selection · Nothing playing”. Synced scrolling runs only when the displayed track is the current track. Selecting a different track never seeks the playing song. Keep duplicate queue mutation controls out of the same stack.

Use a visible separator with 8 pt pointer hit region, adjustable by keyboard in 5% steps. Store split fraction clamped to 0.25 through 0.75 subject to 156 pt minimum for a summary and 220 pt for lyrics, list or editor. Below the combined minimum replace the split with named tabs while preserving both slot assignments and last focus. Double-click divider resets proportion. Closing one pane expands the other. A distinct Hide Right Side command hides both without losing contents.

**Sidebar bottom card.** Place above Add with 12 pt side margins. Modes Off / Compact (40 pt cover and two lines) / Sleeve (square up to 184 pt plus title and artist). A chevron collapses independently from the sidebar. A click reveals the playing row, a labeled expand control opens Now Playing. Use an idle “Nothing playing” compact state, never a fake record. Auto-collapse to Compact when less than 220 pt remains for navigation. The scroll view always clears the card, Add and transport.

**Column Browser.** Preserve the default Genre → Album Artist → Album. Browser/ColumnBrowserView.swift:85-90,115-127,398-445 caps display and addition at four, supports two minimum and clears downstream selections. Core LayoutAndPreferences.swift:3-17,217-229 only stores built-in facet enums. Change the cap in display, mutation, validation and migration together. Introduce ordered pane IDs referring to built-in fields, custom keys or virtual keys. Offer two through five distinct fields, drag order, per-pane search, count and visible “All genres” reset. Show All first with a persistent rail. OR within a pane, AND between panes. On a parent change clear downstream selections with a summary and undo, e.g. “Album Artist and Album cleared”. Reorder by stable ID, retain valid selections and explain any invalidated values.

Top mode uses 140 to 240 pt height and at least 144 pt per pane. Allow horizontal paging for extra panes, with a count of active offscreen filters. Left mode uses a 220 to 320 pt vertical rail with resizable stacked sections, only one additional scroll owner per list and collapsible headers showing selection counts. Keep active filters visible as removable tokens when the browser is hidden. Use a filter sheet on iPhone and collapsed iPad, with live counts and Clear All. No-results includes a specific “Clear Album filter” action.

**Columns and tags.** Expose the same searchable chooser from header menus and Studio, grouped into Track, People, Recording, Quality, Custom and Virtual. Display three real sample values, a missing-value count if available, visibility, drag order, width, alignment and sort availability. Preserve Title. Add Fit Visible Columns and Restore Widths. Reuse `virtual:<key>` from TrackTableView.swift:3325-3346,3986-3993 and Core VirtualTag.swift:3-42. Use `custom:<key>` for stored metadata. Virtual values are read-only, with “Edit Definition” linking to the existing free editor. Compute indexed distinct values and sort keys away from scrolling. Until ready show “Preparing filter” and keep the last valid results. Never fall back to sorting just a loaded page. No layout imports an executable expression or writes a tag.

### Cover zoom and caption template

Keep current 128 to 224 pt presets and stored zoom. Extend to 96 through 320 pt in 8 pt steps where space permits. Pinch and slider preserve the album under the pointer or the first visible album. Offer a numeric field, Reset to 160 pt and a preview at the current column count. On phone snap to one, two or three columns as width and text size allow.

Caption editor starts with a required album title, optional artist and one detail line. Toggle two-line title. Drag tokens into a line or pick Add Field. Show the current album and a sparse example together. A details menu always exposes full text. Support Year, Hi-Res, Format, Bitrate, Track Count, Disc Count, DR, Custom and Virtual Tags. Store arrays of field identifiers with a separator enum, no script. Example:

```text
Title    [Album]                               Beethoven: Symphony No. 9
Byline   [Album Artist]                        Berlin Studio Philharmonic
Details  [Year] · [Format] · [Track Count]     1984 · FLAC · 4 tracks
```

Omit missing tokens and adjacent separators. Use “Mixed” for conflicting formats or field values, a range for varying known bitrates, “Hi-Res” only when all tracks qualify, and measured album DR only when available. Never infer DR from bit depth or replace unknown with zero. Resolve album summaries outside the cell body. Show at most three detail tokens on small cards with the rest in accessible details. Title and artist take priority over badges.

### Transport customiser

Use a true-size dock preview. Compact starts at 60 pt, Studio at 84 pt with a second metadata line and larger controls. Grow for measured text. Use one inset source for library, sidebar, right pane, toasts and preview bar. Keep previous, play/pause, next, time, a seek target when supported and access to output. Reorder optional groups within Track, Playback and Utilities. Offer Album Art, Love, Rating, file badge, measured DR, Signal Path pill, shuffle/repeat, queue, EQ and volume. A hidden pill never hides access to the free route popover or a route fault. In exclusive mode a fixed-volume state explains the hardware control.

| Style | Drawing and interaction |
|---|---|
| Classic Bar | 4 pt rail, filled elapsed segment and 10 pt thumb on interaction. |
| Interactive Waveform Bar | Reuse Player/WaveformSeekbarView.swift:159-190 and TransportBarView.swift:855-872. Show real peaks, playhead and loop marks. Fall back to Classic while data is missing. |
| Minimal Thin Line | 2 pt visible line with the same 22 pt Mac or 44 pt touch target as the other styles. Time bubble on drag. |
| Live Mini-Spectrum | Put 24 live bands above an independent horizontal seek line. Bars indicate frequency, never elapsed time. Pointer position maps to the line. Use Classic when signal data is unavailable. |

All styles support keyboard and assistive seeking, elapsed/remaining toggle, labeled duration and a preview bubble. Commit once on release, cancel on Escape or track change. For live streams with no seek range show “Live” and disable seeking. At narrow widths send secondary badges, rating, extra utilities and then album art into More in that order, preserving the user's preferred order for restoration. Always expose a reason for unavailable actions.

### Theater Mode and floating Mini Player

**Theater Mode, ^⌘T.** Offer View → Theater Mode and a stage picker in Now Playing. Reuse the existing Focus workspace entry (MainWindowView.swift:118-124). Choose native full screen or borderless within the current window. Save window frame, toolbar, current tab, split state, scroll anchor and focus separately from the named layout. Escape exits the topmost chooser first, then Theater, restoring that snapshot. Mouse or keyboard reveals controls. Hide after 3 seconds of inactivity only when nothing is focused, hovered or being scrubbed and VoiceOver is off. Space toggles playback, left/right seeks when the timeline has focus. Preserve normal keyboard behavior in text controls.

| Stage | Composition | When content is missing |
|---|---|---|
| Album Stage | Center an uncropped sleeve up to 58% of available height, title and artist below, optional local artist or album image behind an opaque reading panel. Choose Solid, Album or Artist. | Use a flat skin background and typographic title. Never fetch a portrait implicitly. |
| Lyrics Cinema | Left third shows small sleeve and metadata. Right two thirds hold a readable lyric column up to 62 characters wide, active line marked by weight and a rail. Tap a timed line to seek. Manual scroll suspends follow until “Resume Sync”. | Plain lyrics remain scrollable. For missing lyrics show “No lyrics for this track”, Open Lyrics and Album Stage. |
| Hi-Fi Spectrum & Stereo VU Console | Two labeled L/R meters, 48 logarithmic bands, peak hold, file and output labels. Match art at track boundaries. Offer stationary level numbers or Off. | Show “Meters unavailable for this output” with route info on an unsupported path. Never simulate peaks or change bit-perfect mode. |
| Editorial Liner Notes | Sleeve and credits on the left. One reading column on the right with work, movement, personnel, release data and saved album notes. Keep scroll per album. | Hide missing fields. Offer “Add Album Note” via the free editor. Change no file in preview. |

**Mini Player, ⇧⌘M.** App/SonoKeepAppMain.swift:132-139,1224-1227 already opens a floating player via ⌥⌘M. Player/MenuBarMiniPlayerView.swift:616-678 creates a 280 by 248 pt nonactivating floating panel. Extend it, keep ⌥⌘M as a compatibility command and retain the independent menu-bar item. Verify shortcut conflicts in the app and system menus before release. One panel, one playback owner.

- Standard remains available. Micro strip starts at 320 by 56 pt with 40 pt cover, title, Play/Pause, Next, expand and More. At 260 pt shorten text and move Next into More. Compact deck starts at 320 by 224 pt with larger cover, seek, transport, route and optional rating. Expand Up Next below the same deck by 120 to 320 pt within the screen's visible frame.
- Pin button and Window menu expose “Always on Top”. Preserve existing floating behavior for migrated users. New windows default to normal level. Save style, pin, queue expansion and size per display. Clamp on display removal and never cover menu bar or Dock. Closing hides the panel without stopping audio. Offer keyboard focus without stealing focus on every track change. “Show Library” restores the main window.
- Do not change the active device or queue when switching surfaces. Avoid an extra always-on-top player over Theater unless explicitly requested.

### iPhone and iPad parity

**Now Playing Studio.** The same six stage IDs drive iPhone, iPad, and the related Mac presentations. Standard keeps the classic square cover and all controls. Full Bleed uses edge-to-edge artwork above an opaque metadata footer. Turntable places the original sleeve in a fixed label and a separate restrained disc surround, static under Reduce Motion. Technical puts file, route and optional live meters before secondary artwork. Lyrics prioritizes the synchronized text and Liner Notes prioritizes credits and notes. Free users always retain the existing lyrics, queue, notes and signal detail views. A stage changes presentation only.

On iPhone use More → Customize Player. Keep live artwork above a compact, resizable control tray. Stage, Timeline and Badges tabs show a selected check and a one-line description. All four seek styles share one scrub state. File, route, DR, rating and love are independent switches. Avoid a second format badge inside Technical. Restore the previous page on closing Queue or Lyrics. At accessibility sizes keep lyrics as the sole scrolling text region and move secondary controls to a labeled menu. Respect safe areas, landscape and Dynamic Type. No arbitrary desktop-style overlay or always-on-top window is promised on iOS.

**Home Shelf Builder.** Home → Edit shows a live outline of real shelves with add, reorder, hide, style and compact preview. Keep current Recently Added, Albums, Most Played, Loved, This Time Last Year, Smart Playlist, Genre and Saved Queues. Add Shelf opens a searchable chooser with counts and an example card. Prevent duplicate pins by stable identity. A missing playlist shows “Playlist unavailable · Relink or Remove” in Edit. An empty shelf says “Hidden until it has music”. Replace the implicit Smart Playlists fallback with Automatic / Show / Hide. Offer Standard, Compact Rows, Sleeve Grid and Featured Album where the content supports them. Provide accessible Move Up/Down and undo.

**iPad Split Workspace and Dock.** Library, Player and Reading are arrangements for the current scene. Library emphasizes navigation and the collection. Player uses art and Queue. Reading uses lyrics and details. Keep native column visibility. Store requested and effective arrangements separately by scene. Start with the existing 680/900 pt rules, then apply actual content minima. Allow a 35% to 65% split with at least 310 pt for the player and 300 pt for the companion. Switch to Player / Up Next / Saved / Lyrics tabs when constraints fail. Preserve the selected tab, playback and scroll anchors across Stage Manager resizing. Show “Stacked at this width” beside Split. Dock options are Standard / Compact / Studio, left cover, title, transport, queue, lyrics, route and a reorderable overflow. Always keep Play/Pause, expand and More. Touch, pointer and keyboard paths must agree.

**Icons.** Use the existing Default, Studio Dial, Reel to Reel, Monochrome and Vermilion Dial choices in Core MobileExperienceModels.swift:342-365. Preview on an in-app neutral Home Screen sample only. An explicit “Set App Icon” by an entitled user invokes the OS once. Check alternate-icon support and shipped assets. Persist only after success and reconcile with the OS on launch. Explain rejection inline. Revert in Studio never invokes an OS change. On Mac keep the installed app icon intact.

### Sharing and persistence format

Register two exported document types conforming to JSON. Use native Open, Save, Files and Share. Each extension is a single UTF-8 JSON document. Keep theme and layout independent. The examples are minimal version 1 documents. Missing optional fields inherit the documented defaults.

```json
{
  "kind": "sonokeeptheme",
  "version": 1,
  "name": "Reading Room",
  "skin": "paper",
  "scheme": "automatic",
  "accent": {"source": "custom", "srgb": "#169764"},
  "scope": "controls",
  "artwork": "off",
  "type": "editorial",
  "coverRadius": 2,
  "chrome": "hairline",
  "rating": "stars"
}
```

```json
{
  "kind": "sonokeeplayout",
  "version": 1,
  "name": "Recording Desk",
  "view": "albumTracks",
  "sidebar": {"visible": true, "artwork": "compact"},
  "browser": {"placement": "top", "fields": ["composer", "work", "virtual:decade"]},
  "columns": [{"id": "title", "width": 240}, {"id": "duration", "width": 60}],
  "panels": [{"content": "trackInfo", "source": "selection"}, {"content": "lyrics", "source": "playing"}],
  "split": 0.44,
  "covers": {"size": 160, "details": ["year", "format", "trackCount"]},
  "transport": {"height": "studio", "seek": "waveform", "extras": ["route", "love"]},
  "compact": {"view": "albumSummary", "dock": "standard"}
}
```

- **Defaults and scope.** Theme defaults to Studio, Automatic, theme accent, Controls, Off, theme type/radius, hairline and stars. Layout defaults to a new copy of Songs with standard dock, no sidebar art, equal split, 160 pt cover, year and format. Omitted groups in a partial import are labeled before applying. Save optional desktop, tablet and compact overrides separately. Map a left rail to Filters and the lower panel to a player tab on phone. Retain recognized inactive overrides on re-export. Never open a new window during import.
- **Validate before preview.** Enforce matching extension, kind and supported major version, 256 KiB maximum, depth 8, name length 1 to 80, finite numeric bounds, no duplicate keys, maximum 64 unique columns, 2 to 5 distinct active facets, 0 to 2 panes and 3 detail tokens. Reject out-of-range values or incompatible required content with the field name. Ignore unknown optional fields with a summary. Allow only known identifiers, numeric values, enumerated modes and inert text. Do not deserialize preferences, file paths, URLs, executable expressions or external assets.
- **Private by default.** Exclude library IDs, paths, tracks, art, notes, filters, playlist names, purchases, credentials and audio settings. A custom reference exports a placeholder by default, or an approved field key after review. Resolve missing keys with Map Field / Skip. Never create definitions automatically. Show “2 panels · 1 field needs mapping · 1 Studio Pass feature”. Offer Preview, Use Free Parts, Save as Copy and Cancel. Generate a fresh local UUID and suffix duplicate names. No silent overwrite or automatic purchase.

## 5. Live Customisation Studio and clarity architecture

### Entry, navigation and immediate feedback

**Mac.** Give the main toolbar a labeled Customize control with the sliders symbol. Also expose View → Customize, the command palette, context actions on columns, sidebar, covers and transport, and focused links from Settings → Appearance and Workspace. All reach the same editor and select the requested section. Keep Settings for device-level choices, audio, files and maintenance. Do not open a blocking preferences sheet to edit the library.

At sufficient width dock a 312 pt editor beside the live library, adjustable from 288 to 380 pt. Preserve the right panel as an editable subject. If docking would force a layout change, use a movable nonmodal utility panel or compact popover anchored away from the edited area. Offer “Move to other side” and “Hide controls”. The diagram reflects the actual available library width. Previewing an appearance only must never make the preferred layout appear to have changed because an inspector opened.

**iPhone.** Settings → Appearance, Home → Edit and Now Playing → Customize open a live editor at the correct page. Retain the actual view behind a bottom tray, with interaction above it. Start at about one third height and allow expansion. Pin a live sample above controls when the keyboard or large text leaves too little space. Collapse the tray to inspect the whole view. A full-screen color picker is transient and returns to the same song and scroll position. Avoid multiple stacked sheets.

**iPad.** Dock beside a wide library only when it fits. Otherwise anchor a movable popover or use the same compact tray. Tag the scope “This window” or “All windows on this iPad”. Opening Studio in a second scene creates another draft, never another audio owner.

| Section | Visible first | Advanced disclosure | Scope shown |
|---|---|---|---|
| Look | Theme, brightness, accent, match artwork | Scope, typography, size, spacing, cover corners, chrome, stripes and rating glyph | This device, all windows after commit |
| Layout | Active layout, diagram, view, right side | Sidebar, filters, columns, captions, dock, transport and Home shelves where available | Named layout, current scene, or Home on this device |
| Listening Modes | Now Playing stage, Theater, Mini Player where supported | Backdrop, secondary panel, seek style override, badge order, pin and queue | This mode on this device |

The editor header shows Back, the current subject, scope and Done. Below is one compact status line such as “Songs · Right side now shows Lyrics”. Avoid a toast for every drag. Mark the affected zone for 600 ms with an outline and caption, using a static cue under Reduce Motion. If the zone is offscreen, provide “Reveal change” without scrolling the listener away automatically. On a missing track, use a locally bundled sample clearly labeled Preview and never add it to the library. A long-running operation acknowledges immediately with a named pending state. Keep text input and focus stable.

**Example interaction.** With Midnight Blue playing, select Opening Sketch (Live) in Tracks. Open Layout → Right side → Split. The upper header reads “Track Info · Selection · Opening Sketch (Live)”. The lower header reads “Live Lyrics · Playing · Midnight Blue”. Clicking the upper pane's source chip switches it to Playing. The row stays selected, the player keeps its position and the two pane headings now agree. Undo restores Selection and the same field focus.

### Five one-click starter setups

Each tile uses the listener's current cover, shows the changed fields, an Included or Studio Pass label and one action, “Try setup”. It creates a reversible preview without replacing an existing named layout. Keep my accent and Keep my text size are on for users with explicit overrides. Applying a starter never starts playback, reorders a queue, edits a Smart Playlist or enters full screen unexpectedly.

| Setup | Look | Mac and wide iPad | Phone and narrow iPad | Access |
|---|---|---|---|---|
| Editorial Gallery | Paper Light, Vermilion, standard size, sharp covers | Albums at 192 pt, title and artist, standard year/format line, single Up Next, compact transport | Albums shelf first, Standard player, subtle wash | Included |
| MusicBee Power Desk | Graphite Dark, Forest, compact spacing, technical metadata | Album & Tracks, top Genre / Album Artist / Album, sidebar sleeve, Track Info over Up Next, Studio waveform | Pinned albums, grouped tracks, Technical player, Queue tab | Studio Pass |
| Minimal Hi-Fi Deck | Studio Automatic, Graphite accent, standard spacing | Tracks, no browser or right panel, compact Classic Bar with route access | Recently Added, Standard player, Classic Bar | Included |
| Classical Archive | Paper Light, Slate Blue, editorial titles, comfortable spacing | Left Composer / Work / Conductor / Album, Album & Tracks, movement and duration, Track Info over notes via Inspector, two-line work captions | Work and composer subtitles, Liner Notes, sticky album header | Studio Pass |
| Late-Night Vinyl | Vinyl Dark, Amber, artwork wash and rounded headings | Albums at 224 pt, sidebar Compact, Album Stage preference, Micro strip, thin seek line | Featured Album shelf, Turntable, dark player and reduced badge set | Studio Pass |

Keep the original Classic, Songs, Albums and Now Playing built-ins and shortcuts ^⌘1 through ^⌘4 from Core LayoutAndPreferences.swift:67-104,452-525. Starter setups are recipes. They do not replace or rename existing layouts. An included setup must resolve entirely through included settings. When a user's preferred fields require a paid feature, show that clearly before combining them with an included recipe.

### Persistence, reset and undo

1. **Separate values.** Keep committed preferences, a named workspace and per-mode preferences separate. A scene owns a temporary patch, its undo stack, an entry snapshot, a base revision and derived responsive layout. Resolve committed state → allowed edits → preview patch → responsive and accessibility constraints. Never feed fallback geometry back into saved intent. Style changes must not cause a new database query.
2. **Apply safely.** Free or owned direct edits provide immediate feedback and autosave after the gesture completes, coalescing bursts for 250 ms. Track successful revisions only. A saved starter or imported layout explicitly creates a named copy. A paid preview or recipe uses an isolated patch until Use or Save as Copy. Do not call AppState.swift:7418-7440 setters while sampling, because they write preferences immediately. Do not let an existing layout persistence callback serialize draft values. Route previews through a scoped resolver rather than writing to the app-wide appearance synchronizer in SKTokens.swift:817-848.
3. **Undo.** Integrate the existing customization undo path at AppState.swift:7403-7406,7423-7440,7460-7490. One gesture, starter, import or reset is one named undo group. ⌘Z and ⇧⌘Z use the focused responder. Text editors and unsaved tags keep their own undo history. Mobile provides visible Undo and Redo plus hardware shortcuts. Undo a saved change by writing its inverse through the same validation path. A reverted preview removes only its own history.
4. **Reset.** Each section offers Reset Look, Reset Panels, Reset Captions or Reset Player. Restore the current theme or layout baseline with a one-line summary. “Reset All Customisation” restores Studio, System, standard text and density, Songs, standard player and default Home arrangement. Preview the scope and confirm once, then allow Undo. Retain named copies, purchases, actual OS icon, library, imports, queues, playback, tags, audio, sync and credentials. Offer a separate explicit Restore Default Icon on mobile.
5. **Failure and concurrency.** A failed save keeps the local edit with “Couldn't save · Retry · Revert”. A second window editing the same revision merges disjoint keys. For a conflict show “Changed in another window” and offer Review, Keep Mine or Save Copy. Closing the editor removes an uncommitted preview with a clear “Close and Revert” action. Resume an in-memory preview after ordinary backgrounding, discard it on process exit. Persist no paid draft in restoration data.

### Migration and model ownership

- Add versioned, optional configuration to Core alongside LayoutAndPreferences.swift:207-229,349-421,1229-1245,1445-1464. Keep built-in IDs and the existing field defaults. Decode old values without rewriting originals on read. Store appearance, layout and mode revisions separately. Use a transactional write for cross-section actions or a journal that restores the last coherent revision if a write fails.
- Map `studio` to Studio Automatic, `braunPaper` to Paper Light, `braunGraphite` to Graphite Dark and `studioMono` to Mono Automatic. Preserve a selected accent including existing Mono + System as Ink. Let users explicitly select System later. Preserve density, zoom, sidebar order, sort, column order, browser order and each saved layout. Convert a single existing right mode to the upper slot. Never duplicate the queue.
- Map `midnightOLED`, `warmVinyl`, `nordicFrost`, `sepiaTape` to Obsidian Dark, Vinyl Dark, Frost Light and Copper Light. Keep the six existing paid accent IDs. Preserve all four player styles, alternate icon preferences and the free fallback behind a paid choice. Keep an existing Home order and pins intact. Do not turn on a new automatic shelf for an explicitly empty Home.
- Keep the existing free fallback values readable by earlier clients. Reconcile the new representation on load by version. Never serialize a new unknown raw enum value into a legacy required field. Device-specific layouts stay local unless deliberately shared. An entitlement shared through Apple never copies a person's preferences or library.

## 6. Studio Pass, engineering phases and release criteria

### Free and Studio Pass matrix

**Inclusion rule.** Everything necessary to hear, manage, protect, search, analyze, move or sync music stays free wherever supported. No track count cap, format gate, audio downgrade, trial clock or payment requirement for access to personal data. Platform and hardware limitations still apply. This matrix describes the proposed product split. Store availability still needs verification.

| Area | Included on supported devices | Studio Pass additions | Platform notes |
|---|---|---|---|
| Playback and hardware | All 12 formats, gapless, bit-perfect USB DAC, DoP DSD, sample-rate switching, exclusive output, EQ, DSP, ReplayGain, crossfade, routing and signal path | None | Mac, iPhone, iPad according to actual device capability |
| Library and ownership | Full 500k library engine, metadata, Safe Tag Writing, backups, search, Smart Playlists, Custom and Virtual Tags, analysis, lyrics, queues, local import and Direct Wi-Fi Sync | None | Preserve all current functional paths, including mobile CarPlay, widgets and Live Activities |
| Appearance | Studio, Paper, Graphite, Mono. Automatic, Light and Dark. System, Vermilion, Slate Blue, Forest and Graphite. Text size, spacing, stripes, accessible contrast, 2 pt and 8 pt cover choices | Obsidian, Vinyl, Cobalt, Sage, Copper and Frost. Amber, Cobalt, Rosewood, Sage, Copper, Plum. Wheel and hex, type pairing overrides, 14 pt squircle, custom chrome and rating glyphs | All three. Theme-native typography and framing always included with the selected theme |
| Artwork | Off and Subtle in the player, standard artwork and manual accent, readable fallback | Extended washes, Full Atmosphere, scope controls and pinning art colors | All three. Preserve today's mobile wash without payment |
| Workspace | Existing layouts, named saves, sidebar editor, top browser with 2 to 4 standard facets, virtual columns, single right side, basic visual arranger and standard grouping | Album & Tracks with pinned sleeve, stacked right side, sidebar art, left placement, fifth pane, custom and virtual facet layouts | Mac and wide iPad, with grouped summary and filter equivalents on compact devices. Tag computation and existing filtering stay free |
| Albums and transport | Existing cover zoom, two-line title, standard captions, Classic and current Interactive Waveform, compact bar, essential action visibility and overflow | Extended zoom, caption templates, Studio-height composition, group reordering, Thin Line and Mini-Spectrum | All three where supported. DR readings, love, rating, waveform data and route detail remain free |
| Listening surfaces | Standard Now Playing, existing Focus, lyrics, queue, signal details, existing menu-bar and floating player, pin control | Four Theater compositions, Micro and Compact deck with queue, five additional mobile stages and per-stage badge arrangements | Theater and floating window on Mac. Six mobile stages total, including Standard. iPad retains its standard separate player scene |
| Home and dock | Add, reorder, hide, Smart Playlist and Genre pins, standard Home cards, adaptive iPad split, accessible overflow | Shelf card styles, custom split proportions, dock composition and per-scene arrangements | iPhone and iPad. Desktop equivalent is the arranger |
| Icons | Default icon and restoring it | Bundled alternate icons | iPhone and iPad only |
| Sharing and starters | Preview, import, export free fields, Use Free Parts, Editorial Gallery and Minimal Hi-Fi Deck | Persist premium fields, MusicBee Power Desk, Classical Archive and Late-Night Vinyl | All three. Shareable documents contain no unlock credentials |

### Live preview and purchase

A Studio Pass tile carries a small text label and an accessible “Preview” hint. A tap changes the real window before asking for payment. The editor and playback remain interactive. Attach this bar above the dock or bottom safe area, with equal legibility and keyboard access for both actions:

> Previewing Studio Pass · Unlock · Revert

- The first paid action captures the committed baseline. Additional changes accumulate in memory. A disclosure lists “Using 3 Studio Pass options” and each changed item. Revert discards the patch, restores the exact baseline including selection and scroll unless the person deliberately navigated elsewhere, and never rewinds playback. “Keep Free Changes” validates and commits only the independent free subset. Returning all paid fields to included values removes the bar and offers Keep or Revert for remaining edits.
- No countdown, forced modal, repeated reminder, volume change, watermark, subscription or review prompt. No purchase screen on launch. In Theater reveal the bar with the normal controls. In Mini Player show a compact “Preview · Revert” and an accessible Unlock action in More. No OS icon change, external export of restricted values or shared scene mutation during preview.
- Only Unlock opens purchase details. Show “Studio Pass”, “One purchase for Mac, iPhone and iPad”, the selected additions, localized StoreKit price, Family Sharing availability, “Playback, library tools and sync stay free”, Buy Once, Restore Purchases and Cancel. Show cross-platform and family claims only after configuration is confirmed. If price is unavailable show Retry and Restore, never a hardcoded substitute. Cancel returns to the intact preview.
- After verified purchase or restoration, keep the design visible and offer “Keep this setup” or “Revert design”. Purchase and applying a design are separate choices. If approval arrives after the preview closed, unlock the catalog without applying a stale draft. Pending states explain approval and suppress repeat buys. An unverified or failed transaction offers Retry or Restore, with no lockout of ordinary music features.

### StoreKit and entitlement contract

Core MobileExperienceModels.swift:251-265,280-296,300-391 defines `audio.sonokeep.supporter`, free functional capabilities and the existing cosmetic catalog. The local `iOS/SonoKeep.storekit:16-31` fixture has a USD 14.99 non-consumable with Family Sharing enabled. Store/SupporterStoreManager.swift:211-265,276-314,331-377,390-427,441-451 already handles product load, cached state, verified current entitlements, updates, restore and alternate icons. Store/SupporterView.swift:109-160 describes the purchase. These local facts do not prove the production product, price, approval, Family Sharing or sale status.

1. **Preserve purchases.** Use Studio Pass as the display name for the existing non-consumable where the live product record permits. Keep its stable ID and accept verified individual and shared ownership. No second purchase for Supporter users. Share one StoreKit 2 entitlement service across the three Store builds, with platform-specific icon handling. Never infer ownership from an import or a preview flag.
2. **Verify distribution before launch.** `scripts/package-app.sh:601-602` and `iOS/project.yml:37` both use `audio.sonokeep.mac`. Confirm one App Store Connect app record containing the intended platform versions and non-consumable. [Apple's universal purchase guidance](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-platforms/) says separate app records cannot be merged. [Apple's Family Sharing guidance](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/turn-on-family-sharing-for-in-app-purchases/) explains eligibility, user sharing settings and that activation cannot be reversed. Verify current configuration before promising it. Do not change it as part of design work. For direct Mac distribution keep existing free behavior and omit unavailable Store actions until a supported entitlement route is verified.
3. **Lifecycle.** Start one updates listener early. Check signature, product, revocation and ownership. Reconcile current entitlements on launch, foreground, transaction updates and explicit Restore. Use AppStore.sync only for user-requested restoration. Deliver entitlement safely before finishing transactions, deduplicate deliveries and separate unknown/loading from verified absence. Use last verified state for offline continuity. Never treat a product lookup failure as a revocation. Avoid logging transaction IDs or library data.
4. **Loss of access.** On confirmed refund, revocation or end of family access, retain the person's premium settings dormant, use a safe included equivalent and show a single explanation in Studio with Restore. Preserve sidebar, standard columns and source data. Map dual panel to one, hybrid to Tracks, custom colors to last free accent and stage to Standard. Never mutate audio or files. Respect the OS icon until an explicit change. Restore dormant choices on renewed eligibility after checking for newer edits.

### Four implementation phases

Owners are proposed for future work. GPT Astra 6.3 High owns visual design, view implementation, interaction and visual audits. Gemini 4 Neon owns performance, persistence, entitlement, audio isolation and sequential build, render and test verification. Agree on the model and acceptance examples before either owner changes shared files.

| Phase | GPT Astra 6.3 High | Gemini 4 Neon | Exit criterion |
|---|---|---|---|
| 1. Trust and common color system | Repair swatches, table and facet states, inactive buttons and target labels. Implement four included skins, real thumbnails, scope labels, basic Studio shell and compact-width fallbacks. | Build shared token and scheme resolution, versioned preferences, baseline profiling, migration, undo transactions and entitlement interface. Inventory current product records and establish the free boundary. | Every original Mac capture has a corresponding review at the same size. Keyboard focus can leave a selected row without losing the edit target. All legacy free settings and purchases survive migration. |
| 2. Library composition | Deliver the visual arranger, Album & Tracks, two right panes, sidebar cover, browser placement, captions, column chooser, zoom, transport controls and starter previews. | Implement grouped row paging and album summaries, indexed facet values, generation cancellation, bounded artwork reuse, layout persistence and draft isolation. Profile 500k tracks and rapid sorts. | The album rail never covers adjacent rows. Switching filters, styles and windows preserves selection and scroll when valid. No UI action materializes a 500k-track array. Preview changes cannot leak into saved layouts. |
| 3. Listening and mobile | Deliver six additional skins, picker, scope UI, Theater, Mini Player variants, iPhone player and Home editors, iPad split and dock, alternate icon preview and accessibility variants. | Deliver cancellable artwork palette cache, read-only audio telemetry path, FFT/VU worker, visibility throttling, mobile state isolation and cross-platform entitlement listener. | No audio alteration, false telemetry or stale artwork on rapid skips. Mobile playback controls remain reachable at accessibility sizes. Scene changes preserve the one playback session. |
| 4. Sharing and sale readiness | Finish import mapping, comparison, Free Parts, preview bar, purchase details, restoration copy, visual regression review and product screenshots. | Finish document validation, rollback recovery, StoreKit sandbox lifecycle and ownership migration. Run Mac, iPhone and iPad verification sequentially, record measurements and recheck release configuration. | No purchase prompts outside explicit Unlock, no lost Supporter access, no regression to free functionality. Release evidence includes configuration, rendering, performance and hardware gaps. |

### Engineering budgets and handoff criteria

These are proposed targets. Record hardware, OS, fixture, build type, warm/cold state and percentiles alongside results. Report misses with traces before presenting them as achieved.

- **UI.** Aim for visible acknowledgment within 100 ms. At 60 Hz target p95 frame work below 16.7 ms and Studio's main-thread update below 4 ms. At 120 Hz target 8.3 ms per frame. Keep palette application to visible elements. Progress changes invalidate the time labels, scrubber and active lyric only. Meter frames invalidate one drawing surface. A tick must not rebuild Home, sidebar, table data source or all visible card bodies. Keep palette, transport clock, queue and library observations separate.
- **Large libraries.** Use 500k mixed tracks including singles, multidisc, compilation, CUE and long multilingual metadata. Begin with descriptor pages of 256 rows, at most eight resident pages per active query and two viewports of artwork prefetch. Bound decoded image memory by byte cost independent of library size. Count queries, page misses, main-thread stalls and cache growth through five full-range jumps. No disk access, image decode, full sort or expression evaluation in a scroll callback.
- **Audio.** Only when a meter is visible and permitted, copy already available PCM to a dedicated preallocated single-producer/single-consumer ring. The render path must never wait, allocate, take a lock, dispatch UI work, run an FFT or log. Drop analysis samples on overflow. Never consume or contend for the playback ring. No PCM conversion for DoP, encoded passthrough or any unsupported exclusive route. If safe observation is unavailable, use the documented fallback. A visual option must never insert DSP, alter samples or change route negotiation.
- **Worker and display.** Start with 2,048-frame Hann-windowed FFT, 50% overlap, bounded work and frequency bins limited by actual sample rate. Show independent left/right RMS with approximately 300 ms integration, explicit dBFS labels and separate peak hold. A VU-style scale needs a documented reference such as 0 VU = -18 dBFS. Do not label uncalibrated peaks as VU. Publish at up to 30 Hz in Theater, 15 Hz in the dock, static under Reduce Motion, stopped when hidden, backgrounded or idle. Flush stale frames on seek, rate change and track replacement. Compare output and underrun counters with visualizations on and off.
- **Future sequential review.** First Mac at 920, 1100, 1280 and 1440 pt widths, then one iPhone at a time in portrait and landscape, then one iPad at a time in narrow, split and full-window states. Match the eleven Mac references, add Light Mono, every skin in both modes, custom black/white/yellow, missing artwork, mixed script, VoiceOver, Increase Contrast, Differentiate Without Color, Reduce Motion, Reduce Transparency and largest text. Inspect focused, unfocused, selected, playing, both, disabled, waiting and failed states. Repeat with a real USB DAC and DoP-capable hardware before attesting route behavior.
- **Future commerce and recovery review.** Exercise free, Supporter, family member, purchase, cancel, pending, late approval, restore, unverified, offline, refund and revoked states. Reopen after force quit mid-preview. Import a valid free file, paid file on a free device, incompatible version, duplicate ID, missing tag and an oversized file. Confirm exports omit personal data. Verify a preview cannot write preferences, a global reset cannot change audio settings and a rejected icon change leaves the previous icon intact.

**Definition of done.** A listener can identify what is selected, what is playing, what will change, where it will be saved and how to undo it. They can reproduce their preferred desk, try every visual option on their music, decline the purchase and keep listening without interruption.
