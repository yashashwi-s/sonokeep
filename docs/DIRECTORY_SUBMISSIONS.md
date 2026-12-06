# SonoKeep Directory Submissions & Search Indexing Playbook

Actionable submission kit for macOS software directories, open-source catalogs, curated GitHub lists, and search engine webmaster portals accepting `https://sonokeep.com` and/or `https://github.com/yashashwi-s/sonokeep`.

> **Scope Note:** Product Hunt and Show HN are intentionally excluded per launch strategy. All external PR diffs and API commands below are drafted locally for explicit developer review before submission or execution.

### Shared Launch Assets (Verified Paths)
- **Website:** `https://sonokeep.com`
- **GitHub Repository:** `https://github.com/yashashwi-s/sonokeep`
- **License:** Apache-2.0 (free on Mac App Store, no subscriptions, no desktop paywalls)
- **App Icon (1024px PNG):** `press-kit/icons/sonokeep-icon-1024.png` (and `website/assets/icon-512.png`)
- **Screenshots:** `press-kit/screenshots/01-dark-library.png`, `02-light-library.png`, `03-inspector-safe-tags.png`, `04-setup-or-palette.png`, `05-classical-view.png`, `06-signal-path-or-eq.png` (and `website/assets/screenshot-dark.png`, `website/assets/screenshot-light.png`)
- **Minimum OS:** macOS 14.0 Sonoma or later (Universal: `arm64` Apple Silicon & `x86_64` Intel)
- **Installed Size:** `28 MB` Universal `.app` bundle (`28,856 KiB`; `12 MB` / `12.3 MB` `.pkg` / `.zip` download)

---

## 1. AlternativeTo

- **Submission URL:** `https://alternativeto.net/manage-item/` (sign in, select "Suggest new application")
- **Submission Rules & Gatekeepers:**
  - Shipped release or open beta is required (no waitlist-only pages).
  - **Zero inline URLs and zero UTM parameters** inside the description body (links go only in the dedicated Official Website and GitHub fields).
  - Keep description neutral and factual (first-person hype is trimmed by moderators).
  - Map direct alternatives explicitly so SonoKeep appears on high-intent comparison pages.

### Ready-to-Paste Copy
- **Name:** `SonoKeep`
- **Official Website:** `https://sonokeep.com`
- **Source Code URL:** `https://github.com/yashashwi-s/sonokeep`
- **Platforms:** `macOS`
- **License:** `Open Source (Apache-2.0)` / `Free`
- **Categories:** `Audio & Music`, `Music Players`, `Music Library Managers`
- **Tags:** `flac`, `alac`, `dsd`, `bit-perfect`, `coreaudio`, `usb-dac`, `audio-player`, `music-library`, `tag-editor`, `equalizer`, `offline`
- **Map as Alternative To:** `MusicBee`, `Swinsian`, `foobar2000`, `Audirvana`, `Doppler`, `Colibri`
- **Description (zero inline URLs, zero UTM tags):**
```text
SonoKeep is a native macOS local music library manager and bit-perfect CoreAudio player written in Swift and AppKit with zero third-party SwiftPM packages. Designed for large local collections on internal SSDs, external drives, or NAS mounts, it uses an on-disk SQLite WAL and FTS5 catalog tested on 200,000-track libraries while opening in read-only Library Only mode by default.

Key features include direct CoreAudio HAL signed-integer output, Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64 and DSD128 over PCM (DoP v1.1), a live Signal Path inspector, 10-band graphic and parametric EQ in 64-bit double-precision biquads, AutoEQ headphone profile import, Bauer BS2B crossfeed, ReplayGain 2.0, dedicated Classical Works and Movements browsing, CUE sheet playback, and opt-in Safe Tag Writing backed by atomic writes and .sktagbak rollback snapshots. The Mac App Store edition plays 8 native formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) out of the box with zero external binaries (does not run FFmpeg, fpcalc, or Discord IPC). Offline by default with zero accounts and zero telemetry.
```

---

## 2. MacUpdate

- **Submission URL:** `https://www.macupdate.com/submit`
- **Submission Rules & Gatekeepers:**
  - **No version numbers, slogans, or jargon in the app title** (use `SonoKeep` only).
  - **Direct downloadable binary required:** Provide either a direct GitHub Release `.zip`/`.dmg` download URL (signed and notarized with Developer ID) or the live Mac App Store URL.
  - Provide clean macOS requirements (`macOS 14.0 or later`) and factual release notes.

### Ready-to-Paste Copy
- **App Title:** `SonoKeep`
- **Version:** `1.0.0`
- **Category:** `Music & Audio -> MP3 & Audio` (or `Music Players`)
- **License / Price:** `Free (Open Source, Apache-2.0)`
- **System Requirements:** `macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel)`
- **Website URL:** `https://sonokeep.com`
- **Download URL:** `https://github.com/yashashwi-s/sonokeep/releases/download/v1.0.0/SonoKeep-macOS-universal.zip`
- **Short Summary (1-2 sentences):**
```text
Native macOS local music library manager and bit-perfect CoreAudio player with Exclusive USB DAC Hog Mode, DSD64/128 DoP, 10-band parametric EQ, Classical Works browsing, and read-only default safety with .sktagbak tag rollback.
```
- **Full Description:**
```text
SonoKeep is a native Swift and AppKit local music library manager and bit-perfect CoreAudio player built for Mac listeners who own their audio files. At 28 MB installed (12 MB download) with zero third-party SwiftPM packages and zero external binaries, SonoKeep scales cleanly to 200,000-track collections using an on-disk SQLite WAL + FTS5 catalog (0.95 s full 200k track load on M2, 1.51 s Intel Rosetta; 50 to 69 ms broad search and 0.14 to 0.42 ms scoped search; 304 MiB steady footprint) and virtualized AppKit table rendering.

Audio Playback & DSP:
- Direct CoreAudio HAL signed-integer output with Exclusive Hog Mode and automatic per-track hardware sample-rate switching.
- Live Signal Path inspector verifying source format, DSP state, and hardware stream output.
- Native DSD64 and DSD128 over PCM (DoP v1.1) for .dsf and .dff files, with automatic Kaiser-windowed FIR PCM fallback.
- Lock-free real-time DSP: 10-band graphic and parametric EQ (64-bit double-precision biquads), AutoEQ headphone profile import, Bauer BS2B crossfeed, ReplayGain 2.0 with soft-knee limiter, and sample-accurate A-B looping.

Library Management & File Safety:
- Read-only Library Only mode by default so archival drives and NAS mounts remain untouched.
- Opt-in Safe Tag Writing with atomic writes and compact .sktagbak rollback snapshots.
- 8 native formats with zero external binaries on the Mac App Store: FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, and DFF (does not run FFmpeg, fpcalc, or Discord IPC).
- Multi-pane Column Browser, Classical Works and Movements view, CUE sheet playback, Tag Workbench Action Groups, Acoustic Duplicate Finder, open-source DR14-compatible Dynamic Range scanner, and Swinsian 3 / Apple Music XML import.
- Offline by default with zero accounts, zero analytics, and zero telemetry.
```
- **What's New (`1.0.0`):**
```text
Initial 1.0.0 release featuring CoreAudio HAL integer playback, Exclusive Hog Mode, automatic hardware sample-rate switching, DSD64/128 DoP v1.1, 64-bit parametric EQ, AutoEQ import, Bauer crossfeed, SQLite WAL + FTS5 200k-track catalog, Classical Works browsing, and opt-in Safe Tag Writing with .sktagbak rollback snapshots.
```

---

## 3. Softpedia

- **Submission URL:** `https://win.softpedia.com/contact_submit.shtml` (select macOS category)
- **Submission Rules & Gatekeepers:**
  - **Direct binary download URL required** (signed/notarized `.zip` or `.dmg` on GitHub Releases, or direct Mac App Store link; Softpedia tests binaries for malware/adware before listing).
  - **Strict Original-Code & Active-Maintenance Policy:** Softpedia explicitly rejects thin web wrappers, broken download URLs, unmaintained scripts, and low-effort AI-generated code without real engineering maintenance. Emphasize in the developer note that SonoKeep is a 6-module native Swift/AppKit/CoreAudio desktop application with 223 automated unit/integration tests, custom binary tag codecs (FLAC/Vorbis, ID3v2.3/2.4, MP4, WAV/AIFF, DSF/DFF), and ongoing maintenance on GitHub.
  - Standard free queue can take up to 30 days.

### Ready-to-Paste Copy
- **Product Name:** `SonoKeep`
- **Version:** `1.0.0`
- **OS Support:** `macOS 14.0 or later`
- **License:** `Freeware / Open Source (Apache License 2.0)`
- **Homepage URL:** `https://sonokeep.com`
- **Direct Download URL:** `https://github.com/yashashwi-s/sonokeep/releases/download/v1.0.0/SonoKeep-macOS-universal.zip`
- **Source Repository URL:** `https://github.com/yashashwi-s/sonokeep`
- **Short Description:**
```text
Native macOS local music library manager and bit-perfect CoreAudio player supporting FLAC, ALAC, DSD64/128 DoP, Exclusive USB DAC Hog Mode, 10-band parametric EQ, and rollback-safe tag editing.
```
- **Detailed Description & Reviewer Note:**
```text
SonoKeep is a native macOS desktop music library manager and bit-perfect CoreAudio player written in Swift and AppKit across six SwiftPM modules (SonoKeepCore, SonoKeepAudio, SonoKeepMetadata, SonoKeepIntegrations, SonoKeepUI, SonoKeepApp) with zero third-party SwiftPM dependencies, zero external binaries, and 223 automated unit and integration tests.

Core capabilities:
- Direct CoreAudio HAL 24-bit/32-bit signed-integer output, Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/128 DoP v1.1, and live Signal Path hardware verification.
- Real-time lock-free DSP with 64-bit double-precision biquad 10-band graphic/parametric EQ, AutoEQ profile import, Bauer BS2B crossfeed, and ReplayGain 2.0.
- 8 native audio formats on the Mac App Store (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) with zero external binaries (does not bundle or run FFmpeg, fpcalc, or Discord IPC).
- On-disk SQLite WAL + FTS5 catalog engineered for 200,000-track local and NAS collections, multi-pane Column Browser, Classical Works view, CUE sheet engine, and Swinsian 3 / Apple Music XML import.
- Read-only Library Only default plus opt-in Safe Tag Writing with native tag codecs (FLAC/Vorbis, ID3v2.3/2.4, MP4, WAV/AIFF, DSF/DFF), atomic writes, and .sktagbak rollback snapshots.
- Sandboxed macOS app with zero accounts, zero adware, zero telemetry, and active open-source maintenance on GitHub.
```

---

## 4. SaaSHub

- **Submission URL:** `https://www.saashub.com/submit`
- **Submission Rules & Gatekeepers:**
  - **Live custom domain required:** Must submit `https://sonokeep.com` (SaaSHub rejects free subdomains like `*.vercel.app` and unreleased waitlists).
  - **Competitor mapping is mandatory:** Listings without active competitors are pushed to the bottom of the review queue.
  - **Domain email verification:** Submitting or verifying with an email address on `@sonokeep.com` (if configured) expedites editorial review.

### Ready-to-Paste Copy
- **Product Name:** `SonoKeep`
- **Website URL:** `https://sonokeep.com`
- **GitHub URL:** `https://github.com/yashashwi-s/sonokeep`
- **One-Line Tagline:** `Native macOS local music library manager and bit-perfect CoreAudio player.`
- **Pricing Model:** `Free / Open Source (Apache-2.0)`
- **Categories:** `Music Players`, `Audio Players`, `Music Organizers`
- **Competitors / Alternatives to Map:** `Swinsian`, `MusicBee`, `Audirvana`, `Roon`, `foobar2000`, `Doppler`, `Colibri`
- **Description:**
```text
SonoKeep is a free, open-source (Apache-2.0) native macOS local music library manager and bit-perfect CoreAudio player built in Swift and AppKit with zero third-party packages. It combines direct CoreAudio HAL integer playback, Exclusive USB DAC Hog Mode, automatic per-track sample-rate switching, DSD64/128 DoP v1.1, 64-bit double-precision 10-band parametric EQ with AutoEQ import, and Bauer BS2B crossfeed with an on-disk SQLite WAL + FTS5 catalog tested on 200,000 tracks. SonoKeep opens read-only by default to protect local and NAS archives and supports opt-in Safe Tag Writing with .sktagbak rollback snapshots. Offline by default with zero accounts and zero telemetry.
```

---

## 5. OpenAlternative

- **Submission URL:** `https://openalternative.co/submit` (homepage: `https://openalternative.co/`)
- **Submission Rules & Gatekeepers:**
  - Must be an active **public open-source repository** (`https://github.com/yashashwi-s/sonokeep`) with a clear OSI-approved license (`Apache-2.0`) and a live custom website (`https://sonokeep.com`).
  - Must clearly position itself as an open-source alternative to well-known proprietary tools.

### Ready-to-Paste Copy
- **Name:** `SonoKeep`
- **Website URL:** `https://sonokeep.com`
- **Repository URL:** `https://github.com/yashashwi-s/sonokeep`
- **Open-Source Alternative To:** `Swinsian`, `Audirvana`, `Roon`, `Doppler`, `Apple Music`
- **Description:**
```text
Open-source (Apache-2.0) native macOS local music library manager and bit-perfect CoreAudio player built in Swift and AppKit with zero third-party SwiftPM packages. Features direct CoreAudio HAL signed-integer USB DAC output, Exclusive Hog Mode, automatic per-track sample-rate switching, native DSD64/128 DoP v1.1, 10-band 64-bit parametric EQ with AutoEQ import, Bauer BS2B crossfeed, Classical Works browsing, CUE sheet playback, SQLite WAL + FTS5 search for 200,000+ tracks, and read-only default safety with .sktagbak tag rollback. Offline by default with zero accounts and zero telemetry.
```

---

## 6. Curated Awesome-Mac GitHub List PR Diffs (Ready for User Approval)

> **Approval Gate:** Do NOT open external pull requests until the user reviews and approves each diff below and confirms the public GitHub repository (`https://github.com/yashashwi-s/sonokeep`) and live site (`https://sonokeep.com`) are publicly accessible.

### 6.1 `jaywcjlove/awesome-mac`

- **Target Repository:** `https://github.com/jaywcjlove/awesome-mac`
- **Target File:** `README.md`
- **Target Section:** `## Audio and Video Tools` (alphabetical placement directly between `Songtide` and `SoundCloud for macOS`)
- **Format Notes:** Verified against live `README.md`: bullet `* [Name](URL) - Description ending with period. [![][OSS]](GitHubURL) ![][FREE]`. Append ` [![][APP]](https://apps.apple.com/app/id<APP_STORE_ID>?platform=mac)` once the Mac App Store page is live. Also update `README-zh.md` only if requested by repo PR template.

```diff
--- a/README.md
+++ b/README.md
@@ -1,4 +1,5 @@
 * [Sonar](https://github.com/can4hou6joeng4/Sonar) - Native music player with synchronized lyrics and menu bar and notch playback controls. [![][OSS]](https://github.com/can4hou6joeng4/Sonar) ![][FREE]
 * [Songtide](https://songtide.dcoded.dev) - Native YouTube Music app with an equalizer, visualizer and synced lyrics. [![][OSS]](https://github.com/dcoded-dev/songtide) ![][FREE]
+* [SonoKeep](https://sonokeep.com) - Native local music library manager and bit-perfect CoreAudio player with USB DAC Hog Mode, DSD64/128 DoP, 10-band parametric EQ, AutoEQ import, Classical Works browsing, and safe .sktagbak tag rollback. [![][OSS]](https://github.com/yashashwi-s/sonokeep) ![][FREE]
 * [SoundCloud for macOS](https://github.com/jettsba/SoundCloud-for-macOS) - Unofficial lightweight SoundCloud app for macOS. [![][OSS]](https://github.com/jettsba/SoundCloud-for-macOS) ![][FREE]
```

### 6.2 `serhii-londar/open-source-mac-os-apps`

- **Target Repository:** `https://github.com/serhii-londar/open-source-mac-os-apps`
- **Target File:** `applications.json` (do NOT edit `README.md` manually; the repo generates README from `applications.json`)
- **Placement:** Alphabetically directly between `Songtide` and `SpaceMap` inside the `"applications"` array.
- **Schema Check:** Verified against live `applications.json`: keys sorted alphabetically (`categories`, `icon_url`, `languages`, `official_site`, `repo_url`, `screenshots`, `short_description`, `title`); `short_description` ends with a period; `categories` uses valid lowercase IDs `["audio", "music"]`; asset URLs point to verified committed files on `main`.

```diff
--- a/applications.json
+++ b/applications.json
@@ -1,6 +1,22 @@
     {
       "categories": [
         "audio",
         "music"
       ],
       "title": "Songtide"
     },
+    {
+      "categories": [
+        "audio",
+        "music"
+      ],
+      "icon_url": "https://raw.githubusercontent.com/yashashwi-s/sonokeep/main/website/assets/icon-512.png",
+      "languages": [
+        "swift"
+      ],
+      "official_site": "https://sonokeep.com",
+      "repo_url": "https://github.com/yashashwi-s/sonokeep",
+      "screenshots": [
+        "https://raw.githubusercontent.com/yashashwi-s/sonokeep/main/press-kit/screenshots/01-dark-library.png",
+        "https://raw.githubusercontent.com/yashashwi-s/sonokeep/main/press-kit/screenshots/03-inspector-safe-tags.png"
+      ],
+      "short_description": "Native macOS local music library manager and bit-perfect CoreAudio player with Exclusive USB DAC Hog Mode, DSD64/128 DoP, 10-band parametric EQ, AutoEQ import, and rollback-safe tag editing.",
+      "title": "SonoKeep"
+    },
     {
       "categories": [
         "system",
```

---

## 7. Search Engine & Webmaster Submission Checklist

Run this checklist immediately after `https://sonokeep.com` is deployed live and all 13 pages return HTTP 200.

### 7.1 Google Search Console (`https://search.google.com/search-console`)

1. **Add Property:** Choose **Domain** property (`sonokeep.com`) and verify ownership via DNS `TXT` record at your registrar/DNS provider (covers apex, `www`, and HTTPS cleanly).
2. **Submit Sitemap:** Open **Indexing -> Sitemaps**, enter `https://sonokeep.com/sitemap.xml`, and click **Submit**. Confirm status reports `Success` with `13` discovered URLs.
3. **URL Inspection -> Request Indexing (All 13 Verified Pages):**
   Inspect each URL below in Google Search Console and click **Request Indexing** (Google enforces a daily manual quota of roughly 10 to 12 requests per property; submit the priority pages first and finish any remainder the next day):
   1. `https://sonokeep.com/`
   2. `https://sonokeep.com/features`
   3. `https://sonokeep.com/compare`
   4. `https://sonokeep.com/guides/bit-perfect-mac`
   5. `https://sonokeep.com/guides/hog-mode-explained`
   6. `https://sonokeep.com/guides/dsd-dop-mac`
   7. `https://sonokeep.com/guides/musicbee-alternatives-mac`
   8. `https://sonokeep.com/guides/sonokeep-vs-swinsian-doppler-colibri`
   9. `https://sonokeep.com/faq`
   10. `https://sonokeep.com/support`
   11. `https://sonokeep.com/changelog`
   12. `https://sonokeep.com/press-kit`
   13. `https://sonokeep.com/privacy`
4. **Post-Crawl Check (Day 3 to Day 7):** Review **Page Indexing** and **Core Web Vitals** in GSC to confirm zero canonical mismatches, zero `www` redirect loops, and clean mobile/desktop rendering.

### 7.2 Bing Webmaster Tools (`https://www.bing.com/webmasters`) & IndexNow

1. **Instant Verification via GSC Import:** Sign in to `https://www.bing.com/webmasters`, click **Import from Google Search Console**, authorize read access, and import `sonokeep.com` automatically without adding a second DNS record.
2. **Submit Sitemap:** In Bing Webmaster Tools, open **Sitemaps -> Submit sitemap** and submit `https://sonokeep.com/sitemap.xml`.
3. **Verify IndexNow Key File Live:** Confirm `https://sonokeep.com/4d55311d619e492a8e05d55c2a0f869e.txt` returns HTTP `200` with exact body `4d55311d619e492a8e05d55c2a0f869e` (already committed at `website/4d55311d619e492a8e05d55c2a0f869e.txt`).
4. **Ping IndexNow API for All 13 Pages (Run Locally After Live Deploy):**

```bash
curl -i -X POST "https://api.indexnow.org/indexnow" \
  -H "Content-Type: application/json; charset=utf-8" \
  -d '{
    "host": "sonokeep.com",
    "key": "4d55311d619e492a8e05d55c2a0f869e",
    "keyLocation": "https://sonokeep.com/4d55311d619e492a8e05d55c2a0f869e.txt",
    "urlList": [
      "https://sonokeep.com/",
      "https://sonokeep.com/features",
      "https://sonokeep.com/compare",
      "https://sonokeep.com/faq",
      "https://sonokeep.com/support",
      "https://sonokeep.com/privacy",
      "https://sonokeep.com/changelog",
      "https://sonokeep.com/press-kit",
      "https://sonokeep.com/guides/bit-perfect-mac",
      "https://sonokeep.com/guides/hog-mode-explained",
      "https://sonokeep.com/guides/dsd-dop-mac",
      "https://sonokeep.com/guides/musicbee-alternatives-mac",
      "https://sonokeep.com/guides/sonokeep-vs-swinsian-doppler-colibri"
    ]
  }'
```

Expected response: `HTTP/2 200` or `HTTP/2 202` (accepted by Bing, Yandex, Seznam, Naver, and participating IndexNow search engines).
