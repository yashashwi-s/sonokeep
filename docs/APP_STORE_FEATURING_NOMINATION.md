# SonoKeep App Store Featuring Nomination Guide

Submit this nomination to Apple Editorial as soon as the App Store Connect record and build screenshots are ready.

---

## 1. Exact Submission Path & Requirements

- **Portal:** `https://appstoreconnect.apple.com`
- **Navigation Path:** `Apps` -> `SonoKeep` -> `Featuring` -> `Nominations` -> `Create Nomination`
- **Required App Store Connect Role:** `Account Holder`, `Admin`, `App Manager`, or `Marketing`
- **Prerequisites:**
  - App record created in App Store Connect (`audio.sonokeep.mac`)
  - Target launch date chosen
  - Mac App Store product page metadata and screenshots uploaded (or ready to attach)

---

## 2. Lead-Time Calendar

| Milestone | Recommended Timing | Action |
| --- | --- | --- |
| **Submit Featuring Nomination** | **2 to 4 weeks** before Mac App Store launch (or **6 to 8 weeks** if aligning with a seasonal wave or major macOS release) | Submit the nomination form in App Store Connect with final screenshots and a working TestFlight/review build. |
| **Submit App for Review** | **10 to 14 days** before launch | Upload signed `.pkg`, attach the 60-second USB DAC demo video, and set release mode to **Manually release this version**. |
| **Approval & Press Embargo Check** | **5 to 7 days** before launch | Confirm App Review approval, verify live press kit links (`press-kit/`), and double-check `https://sonokeep.com/support` and `https://sonokeep.com/privacy`. |
| **Launch Day** | Day 0 | Release version manually in App Store Connect once approved, verify store link works, and publish launch notes. |

---

## 3. Nomination Form Fields (Copy-Paste Ready)

### Core Fields

- **Internal Name:** `SonoKeep 1.0 macOS Launch`
- **Nomination Type:** `App Launch`
- **Platforms:** `macOS`
- **Regions / Markets:** `Global` (English primary)
- **Target Publish Date:** `[INSERT LAUNCH DATE, AT LEAST 2 TO 4 WEEKS OUT]`

### The Story / Description Pitch

Paste into the **Story / Description** field (concise, concrete, editorial-ready):

```text
SonoKeep is a native macOS music library manager and bit-perfect CoreAudio player built from scratch for listeners who own large local audio collections. Written entirely in Swift, AppKit, SwiftUI, CoreAudio HAL, and SQLite FTS5 with zero third-party packages and zero external binaries, SonoKeep ships as a 28 MB Universal binary (12 MB download) for macOS 14.0 Sonoma or later (Apple Silicon and Intel), plays 8 native formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF), and stays responsive on 200,000-track libraries (0.95 s full track load on M2, 0.14 to 0.42 ms targeted search, 50 to 69 ms broad search, 304 MiB steady physical footprint).

Collectors with archival FLAC, ALAC, WAV, AIFF, and DSD libraries often face a difficult tradeoff on Mac: aging software, subscription cloud players, or tools that silently alter audio files and resample output through the system mixer. SonoKeep solves both audio fidelity and library stewardship in one native Mac app:

- Bit-perfect hardware playback: Direct CoreAudio HAL output with Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/DSD128 over PCM (DoP v1.1), a live Signal Path inspector, and real-time lock-free DSP (10-band parametric EQ, AutoEQ import, crossfeed, ReplayGain 2.0).
- Archival file safety: Indexes existing folder trees in place in Read-Only Default (Library Only) mode so external SSDs and NAS mounts stay untouched. Opt-in Safe Tag Writing uses atomic writes with compact .sktagbak rollback snapshots.
- Deep macOS craft and accessibility: Native AppKit NSTableView track browser, multi-pane Column Browser, dedicated Classical Works and Movements view, CUE sheet support, native Cmd+K Command Palette, full VoiceOver labels, Reduce Motion support, and Light/Dark appearance parity.
- Offline-first privacy: Zero accounts, zero analytics, zero third-party SDKs, and zero idle network connections. Free on the Mac App Store with no subscriptions or desktop paywalls.
```

### Mac-Specific Craft Highlights

Paste into **Additional Details / Platform Highlights** (or include in editorial notes):

```text
SonoKeep is designed specifically for macOS desktop workflows rather than ported from mobile or web frameworks:

- Menu Bar & Floating Mini Players: Persistent Menu Bar Mini Player plus a compact Floating Mini Player (Opt+Cmd+M) for quick playback control without leaving other apps.
- Native Window & Toolbar Craft: Customizable macOS toolbar (sonokeep-main), multi-tab browsing (Cmd+T), multiple browser windows (Shift+Cmd+N), native AppKit NSTableView virtualization, and Finder drag-and-drop into playlists and queues.
- Keyboard-First Productivity: Built-in Cmd+K Command Palette, instant Cmd+F library filtering, Cmd+I Get Info, Shift+Cmd+B Column Browser, Shift+Cmd+T Tag Workbench, and a searchable Cmd+/ Keyboard Shortcuts catalog.
- macOS Automation & System Integration: Full AppleScript scripting dictionary (SonoKeep.sdef), Shortcuts App Intents, Spotlight track indexing, sonokeep:// URL routing, and persistent security-scoped folder bookmarks under strict App Sandbox (4 minimal entitlements).
- Zero-Friction Evaluation: Includes a 1-click built-in Sample Library in first-run setup (with playable multi-genre tracks, Classical works, CUE album, synced lyrics, and Library Health examples) so editors can test every workflow immediately without external audio files.
```

### Helpful Links to Include

- **Website:** `https://sonokeep.com`
- **Support:** `https://sonokeep.com/support`
- **Privacy Policy:** `https://sonokeep.com/privacy`
- **Source Code:** `https://github.com/yashashwi-s/sonokeep`
- **Developer:** `https://yashashwi.me`

---

## 4. Pre-Nomination Readiness Gate

Complete every check before clicking **Submit Nomination** in App Store Connect:

- [ ] **Zero crashes or hangs:** Clean launch, Sample Library generation, playback, Classical view, Tag Workbench, and Library Health verified with zero crashes on macOS 14 Sonoma and current macOS.
- [ ] **Store screenshots polished:** High-resolution macOS screenshots uploaded in App Store Connect showing Library/Album browsing, Signal Path & USB DAC playback, Classical Works/Movements, and Tag Workbench (crisp typography, legible in Light and Dark mode, zero placeholder text).
- [ ] **Public press kit accessible with no login gate:** `press-kit/` assets (1024x1024 app icon, screenshots, fact sheet, press release) are publicly reachable via GitHub or `sonokeep.com` with no authentication required.
- [ ] **Support and Privacy pages live:** `https://sonokeep.com/support` and `https://sonokeep.com/privacy` return HTTP 200, render cleanly on desktop and mobile, and list clear developer contact details (`support@sonokeep.com` / `https://yashashwi.me`).
- [ ] **1-click Sample Library verified:** Fresh install opens onboarding where clicking `Load Sample Library` -> `Play Sample` starts audio playback cleanly in under 5 seconds.
- [ ] **Privacy Manifest & Entitlements clean:** `PrivacyInfo.xcprivacy` bundled in app; `Packaging/SonoKeep.entitlements` limited to the 4 minimal sandbox keys; `ITSAppUsesNonExemptEncryption = false`.
