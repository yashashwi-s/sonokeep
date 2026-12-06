# SonoKeep Mac App Store Submission Pack & Post-Launch Runbook

This document covers pre-submission verification, signing, App Store Connect metadata, App Review notes, and post-launch operations for SonoKeep 1.0 (`audio.sonokeep.mac`).

---

## 1. Signing, Notarization & Archive Checklist

### Bundle & Target Verification

Verify these values match `Package.swift`, `Packaging/SonoKeep.entitlements`, and `scripts/package-app.sh` before cutting a release build:

| Field | Verified Value | Source |
| --- | --- | --- |
| Bundle Identifier | `audio.sonokeep.mac` | `scripts/package-app.sh` |
| Version / Build | `1.0.0` / `1` | `scripts/package-app.sh` |
| Minimum OS (`LSMinimumSystemVersion`) | `14.0` (macOS 14 Sonoma+) | `Package.swift` (`.macOS(.v14)`), `scripts/package-app.sh` |
| Category (`LSApplicationCategoryType`) | `public.app-category.music` | `scripts/package-app.sh` |
| Export Compliance (`ITSAppUsesNonExemptEncryption`) | `false` | `scripts/package-app.sh` |
| Scripting Definition (`OSAScriptingDefinition`) | `SonoKeep.sdef` (`NSAppleScriptEnabled = true`) | `scripts/package-app.sh` |
| Local Network Description | `SonoKeep looks for AirPlay speakers on your network.` | `scripts/package-app.sh` |
| App Store ID (set after ASC app creation) | `SonoKeepAppStoreID` (digits only, optional Info.plist key) | `ReviewPromptManager.swift` |

Note: Align any remaining marketing copy on `README.md` or `website/` that references macOS 15+ if distributing with `LSMinimumSystemVersion = 14.0`.

### Minimal Sandbox Entitlements (`Packaging/SonoKeep.entitlements`)

SonoKeep requests exactly 4 sandbox entitlements and zero temporary exceptions:

1. `com.apple.security.app-sandbox = true` (Mac App Store sandbox requirement)
2. `com.apple.security.files.user-selected.read-write = true` (user-selected music folders, playlist import/export, and opt-in Safe Tag Writing)
3. `com.apple.security.files.bookmarks.app-scope = true` (persistent security-scoped access to user-added local, external, and NAS music folders across launches)
4. `com.apple.security.network.client = true` (opt-in Last.fm/ListenBrainz scrobbling, manual MusicBrainz/Discogs/Cover Art Archive/LRCLIB lookups, and local-network audio renderer discovery)

### Path A: Mac App Store Build, Sign & Package

Replace `<TEAM_ID>`, `<APPLE_ID>`, and certificate names with your Apple Developer account values. Embed your Mac App Store distribution provisioning profile at `dist/SonoKeep.app/Contents/embedded.provisionprofile` before signing.

```bash
# 1. Build release app bundle
./scripts/package-app.sh release

# 2. (Optional) Inject the App Store numeric ID so Help -> Rate SonoKeep opens the store review sheet directly
/usr/libexec/PlistBuddy -c "Add :SonoKeepAppStoreID string <APP_STORE_NUMERIC_ID>" dist/SonoKeep.app/Contents/Info.plist

# 3. Embed Mac App Store provisioning profile
cp ~/Downloads/SonoKeep_MAS_Distribution.provisionprofile \
  dist/SonoKeep.app/Contents/embedded.provisionprofile

# 4. Sign the app bundle with Mac App Store distribution certificate and minimal entitlements
codesign --force --options runtime --timestamp \
  --entitlements Packaging/SonoKeep.entitlements \
  --sign "3rd Party Mac Developer Application: Yashashwi Singhania (<TEAM_ID>)" \
  dist/SonoKeep.app

# 5. Verify signature and entitlements
codesign --verify --deep --strict --verbose=2 dist/SonoKeep.app
codesign --display --entitlements :- dist/SonoKeep.app

# 6. Build the signed Mac App Store installer package (.pkg)
productbuild --component dist/SonoKeep.app /Applications \
  --sign "3rd Party Mac Developer Installer: Yashashwi Singhania (<TEAM_ID>)" \
  dist/SonoKeep-1.0.0-MAS.pkg

# 7. Validate and upload to App Store Connect (or upload via Apple Transporter)
xcrun altool --validate-app -f dist/SonoKeep-1.0.0-MAS.pkg -t macos \
  --apiKey <API_KEY_ID> --apiIssuer <API_ISSUER_ID>
xcrun altool --upload-app -f dist/SonoKeep-1.0.0-MAS.pkg -t macos \
  --apiKey <API_KEY_ID> --apiIssuer <API_ISSUER_ID>
```

If packaging via an Xcode project wrapper instead of `package-app.sh`:

```bash
xcodebuild archive \
  -scheme SonoKeep \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -archivePath dist/SonoKeep.xcarchive

xcodebuild -exportArchive \
  -archivePath dist/SonoKeep.xcarchive \
  -exportPath dist/MASExport \
  -exportOptionsPlist Packaging/ExportOptions-MAS.plist
```

### Path B: Direct Distribution (Developer ID + Notarization)

Use this workflow for direct website or GitHub Releases builds outside the Mac App Store:

```bash
# 1. Build release app bundle
./scripts/package-app.sh release

# 2. Sign with Developer ID Application + hardened runtime + sandbox entitlements
codesign --force --options runtime --timestamp \
  --entitlements Packaging/SonoKeep.entitlements \
  --sign "Developer ID Application: Yashashwi Singhania (<TEAM_ID>)" \
  dist/SonoKeep.app

# 3. Verify Gatekeeper signature
codesign --verify --deep --strict --verbose=2 dist/SonoKeep.app

# 4. Archive for notarization
ditto -c -k --keepParent dist/SonoKeep.app dist/SonoKeep-1.0.0.zip

# 5. Submit to Apple Notary Service (store credentials once with: xcrun notarytool store-credentials "sonokeep-notary")
xcrun notarytool submit dist/SonoKeep-1.0.0.zip \
  --keychain-profile "sonokeep-notary" \
  --wait

# 6. Staple ticket and verify Gatekeeper acceptance
xcrun stapler staple dist/SonoKeep.app
spctl --assess --type execute --verbose=4 dist/SonoKeep.app
```

---

## 2. Private API & Privacy Manifest Verification

### Privacy Manifest (`Sources/SonoKeepApp/Resources/PrivacyInfo.xcprivacy`)

| Manifest Key | Value | Reason |
| --- | --- | --- |
| `NSPrivacyTracking` | `false` | Zero cross-app tracking or ad SDKs |
| `NSPrivacyTrackingDomains` | `[]` | No tracking domains contacted |
| `NSPrivacyCollectedDataTypes` | `[]` | Developer collects zero data |
| `NSPrivacyAccessedAPICategoryUserDefaults` | `CA92.1` | Read/write app-owned preferences inside the app container only |
| `NSPrivacyAccessedAPICategoryFileTimestamp` | `C617.1`, `3B52.1` | Check track modification timestamps for incremental folder scanning inside container and user-granted folders |

Not declared (zero usage in codebase):
- `NSPrivacyAccessedAPICategoryDiskSpace`
- `NSPrivacyAccessedAPICategorySystemBootTime`
- `NSPrivacyAccessedAPICategoryActiveKeyboards`

### Static Binary & Dependency Verification

SonoKeep compiles with zero third-party SwiftPM packages (`Package.swift` links only system `libsqlite3`) and zero `PrivateFrameworks` or `dlopen` calls. Run these checks against the release binary before upload:

```bash
# Verify PrivacyInfo.xcprivacy XML syntax
plutil -lint Sources/SonoKeepApp/Resources/PrivacyInfo.xcprivacy

# Confirm PrivacyInfo.xcprivacy is bundled inside SonoKeep.app
find dist/SonoKeep.app -name "PrivacyInfo.xcprivacy"

# Confirm zero links against PrivateFrameworks
otool -L dist/SonoKeep.app/Contents/MacOS/SonoKeep | grep -i PrivateFrameworks || echo "PASS: Zero PrivateFrameworks"

# Confirm zero private dynamic symbol loading
grep -rn "PrivateFrameworks\|dlopen" Sources/ || echo "PASS: Zero PrivateFrameworks/dlopen in Sources"
```

---

## 3. App Privacy Labels (App Store Connect)

SonoKeep itself collects zero data, operates zero developer-owned servers, embeds zero analytics or crash-reporting SDKs, and opens zero network connections at launch or while idle.

### Honest Apple Guideline Analysis for Opt-In Scrobbling

Apple's App Privacy Details guidelines evaluate data transferred off-device to third-party services. SonoKeep includes optional **Last.fm** and **ListenBrainz** scrobbling:
- Disabled by default.
- Requires the user to enter their own Last.fm account credentials or ListenBrainz user token (stored locally in macOS Keychain).
- When enabled, transmits track title, artist, album, and playback timestamp directly from the user's Mac to Last.fm or ListenBrainz while playing music.

You have two compliant ways to fill out **App Store Connect -> App Privacy**:

| Option | App Store Connect Selection | When to Choose |
| --- | --- | --- |
| **Option A (Recommended)** | Declare **Usage Data -> Product Interaction** marked **Not Linked to User**, **Not Used for Tracking**, and **Optional** (enabled only when user opts into scrobbling). | Safest against App Review pushback. Accurately discloses that play history leaves the device when a user turns on Last.fm or ListenBrainz, while making clear it is unlinked and non-tracking. |
| **Option B (Strict Transfer Exception)** | Select **Data Not Collected** and note in App Review Information that scrobbling is an off-by-default, user-initiated transfer to user-owned third-party accounts with zero developer server involvement. | Accurate under Apple's optional user-directed disclosure rules, though an automated or conservative reviewer may request Option A during review. |

### Transient Lookups & Local Network Traffic

- **MusicBrainz, Discogs, Cover Art Archive, and LRCLIB:** Triggered only when the user manually requests metadata, artwork, or lyrics for a selected track or album. Requests are transient and ephemeral, send only search query terms (track/artist/album/duration), and store no user profile on developer infrastructure.
- **Bonjour / SSDP Renderer Discovery:** Runs on the user's local network only when the user opens the output picker. No discovery traffic leaves the LAN.

---

## 4. Export Compliance, Age Rating & Live URLs

### Export Compliance

- `ITSAppUsesNonExemptEncryption`: `false` (already set in `Info.plist`).
- Justification: SonoKeep uses only standard Apple macOS HTTPS/TLS (`URLSession`) for opt-in metadata lookups and optional scrobbling. It implements no proprietary or non-exempt encryption algorithms.

### Age Rating

- Target rating: **`4+`**
- Set all App Store Connect content rating questionnaire items (Violence, Mature Themes, Gambling, Unrestricted Web Access, User-Generated Content, etc.) to **`None` / `No`**.

### App Store Connect URLs

Verify all three URLs return HTTP 200 before submitting:

- **Marketing URL:** `https://www.sonokeep.com`
- **Support URL:** `https://www.sonokeep.com/support`
- **Privacy Policy URL:** `https://www.sonokeep.com/privacy`

Note: Once custom DNS for `sonokeep.com` is live and verified, update all three URLs in App Store Connect to `https://sonokeep.com`, `https://sonokeep.com/support`, and `https://sonokeep.com/privacy`.

---

## 5. App Store Listing Copy (Ready to Paste)

### App Name & Reservation Steps

- **App Name:** `SonoKeep` (8 / 30 characters)
- **Reservation steps in App Store Connect:**
  1. Sign in to `https://appstoreconnect.apple.com` and open **Apps -> + -> New App**.
  2. Select platform **macOS**, enter Name **`SonoKeep`**, Primary Language **English (U.S.)**, Bundle ID **`audio.sonokeep.mac`**, and SKU **`sonokeep-mac-1`**.
  3. Save to lock the name and generate the numeric Apple ID.
  4. Copy the numeric Apple ID into `SonoKeepAppStoreID` in `Info.plist` for the Mac App Store release build.

### Subtitle (30 / 30 characters)

```text
Bit-Perfect Local Music Player
```

### Promotional Text (159 / 170 characters)

```text
Native macOS local music library and bit-perfect CoreAudio player. Exclusive USB DAC Hog Mode, DSD64/128 DoP, safe tag rollback, and fast 200,000-track search.
```

### Keywords (99 / 100 characters)

No spaces after commas; avoids repeating words already indexed from App Name and Subtitle (`sonokeep`, `bit`, `perfect`, `local`, `music`, `player`).

```text
flac,alac,dsd,usb,dac,audiophile,hires,lossless,audio,library,tagger,eq,equalizer,cue,offline,macos
```

### Full Description (Ready to Paste)

```text
SonoKeep is a native macOS music library manager and bit-perfect CoreAudio player built for listeners who own their audio files. Designed in Swift and AppKit with zero third-party packages, SonoKeep stays fast on 200,000-track collections while keeping your files read-only and offline by default.

BIT-PERFECT USB DAC PLAYBACK
- Direct CoreAudio HAL output with Exclusive Hog Mode and automatic hardware sample-rate switching per track.
- Live Signal Path inspector showing every stage from source file to DAC hardware.
- Native DSD64 and DSD128 playback over PCM (DoP v1.1) for .dsf and .dff files.
- Real-time lock-free DSP: 10-band graphic and parametric EQ, parametric headphone profile import, Bauer crossfeed, ReplayGain 2.0 with soft-knee limiter, and sample-accurate A-B looping.

BUILT FOR LARGE LOCAL LIBRARIES
- On-disk SQLite WAL and FTS5 catalog engineered for instant search and multi-pane Column Browser filtering across 200,000+ tracks.
- Indexes your existing folders in place without copying, moving, or reorganizing files on internal SSDs, external drives, or NAS mounts.
- Native playback for 8 formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) plus 5 extended formats (Ogg Vorbis, Opus, WavPack, APE, WMA) via optional user-installed local FFmpeg.
- Dedicated Classical view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheet playback, Smart Playlists, Virtual Tags, and standard library XML import.

READ-ONLY BY DEFAULT, SAFE WHEN YOU EDIT
- Opens in Library Only mode so archival drives remain untouched.
- Opt into Safe Tag Writing to edit tags with atomic writes and compact .sktagbak rollback snapshots.
- Clean up collections with Tag Workbench Action Groups, Library Health & Relinker, and Acoustic Duplicate Finder.

DESIGNED FOR MACOS
- Keyboard-first workflows with Command Palette (Cmd+K), native customizable toolbar, multi-tab browsing, menu bar mini player, and floating Mini Player (Opt+Cmd+M).
- Spotlight search integration, AppleScript support, Shortcuts App Intents, and sonokeep:// URLs.
- Offline by default with zero accounts, zero analytics, and zero telemetry. Optional scrobbling and manual metadata lookups stay off unless you choose to use them.

SonoKeep for macOS is Free on the Mac App Store with no subscriptions and no desktop feature paywalls.
```

---

## 6. App Review Notes (Ready to Paste)

Paste the block below into **App Store Connect -> App Review Information -> Notes**:

```text
Thank you for reviewing SonoKeep!

1. NO ACCOUNT OR SIGN-IN REQUIRED
SonoKeep is a local offline music library manager and audio player. No account, login, or subscription is required to use any feature.

2. IMMEDIATE TESTING WITH THE BUILT-IN SAMPLE LIBRARY
You do not need your own audio files to test SonoKeep:
- On first launch, the "SonoKeep · Library Setup" sheet opens on Step "1. Folders".
- Click "Load Sample Library" to generate a self-contained playable library inside the app container (real audio files, Classical Works/Movements, non-Latin Japanese tags, synced LRC lyrics, embedded cover artwork, a CUE sheet album, playlists, and intentional Library Health examples).
- Click "Play Sample" to dismiss setup and start playback immediately.
- If you dismiss onboarding first, you can also load it anytime via File -> Load Sample Library or the empty-state "Load Sample Library" button.

3. READ-ONLY DEFAULT & SAFE TAG WRITING
- By default, SonoKeep runs in "Library Only" mode and never modifies audio files on disk.
- Users can add folders via standard macOS open panels (security-scoped bookmarks).
- Opting into "Safe Tag Writing" in Settings -> File Safety writes tags atomically and stores compact .sktagbak rollback snapshots inside the app container so edits can be undone. CUE sub-track edits always remain library-only.

4. LOCAL NETWORK & OPTIONAL NETWORK ACCESS
- SonoKeep makes zero network calls on launch or while idle.
- Local network access (Bonjour / SSDP) runs only when the user opens the audio output picker to discover local AirPlay, OpenHome, or Cast renderers.
- Metadata, artwork, and lyrics lookups run only on explicit user action.
- Scrobbling is disabled by default and requires user-supplied credentials in Settings.

5. AUDIO OUTPUT, EXCLUSIVE HOG MODE & SIGNAL PATH
- Playback, the live Signal Path inspector, 10-band graphic and parametric EQ, BS2B crossfeed, ReplayGain 2.0, and Exclusive Hog Mode can be tested directly on the Mac's built-in audio output using the Sample Library.
- When an external USB DAC is connected, SonoKeep additionally supports automatic per-track hardware sample-rate switching and native DSD64/DSD128 over PCM (DoP v1.1).

6. OPTIONAL USER-SELECTED LOCAL FFMPEG (EXTENDED FORMATS)
- SonoKeep natively decodes and plays all 8 primary formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) using Apple CoreAudio and built-in Swift parsers with zero external binaries or third-party dependencies.
- SonoKeep never bundles, downloads, or installs FFmpeg or any executable code.
- In Settings -> Audio, advanced users who already have FFmpeg installed on their Mac may optionally select their local ffmpeg executable via a standard macOS file picker (stored as a security-scoped bookmark) solely to decode 5 additional legacy formats (Ogg Vorbis, Opus, WavPack, APE, WMA). All core features work without FFmpeg.
```

### 60-Second App Review Demo Video Shot List

Record at 1920x1080 (60 fps) with QuickTime Player, no background music other than DAC output (or clean caption overlays), and attach to App Review Information:

| Time | Shot | What to Show on Screen |
| --- | --- | --- |
| `0:00 - 0:10` | Launch & Output Selection | Open SonoKeep with an external USB DAC connected. Open the output device popover and select the USB DAC with **Exclusive Hog Mode** and **Automatic Sample-Rate Switching** enabled. |
| `0:10 - 0:25` | 44.1 kHz Playback & Signal Path | Play a 44.1 kHz / 16-bit lossless track. Open the **Signal Path** popover to show direct integer CoreAudio HAL output with zero mixer scaling or resampling. |
| `0:25 - 0:40` | Automatic Sample-Rate Switch | Skip to a 96 kHz / 24-bit or 192 kHz / 24-bit track. Show the Signal Path and macOS Audio MIDI Setup (side by side) switching hardware sample rate automatically without interruption. |
| `0:40 - 0:52` | Real-Time DSP Toggle | Toggle Parametric EQ on briefly to show Signal Path updating transparently to 64-bit float DSP processing, then toggle EQ off to return to bit-perfect output. |
| `0:52 - 1:00` | Read-Only Default & Sample Library | Show `Settings -> File Safety` in default Library Only mode and confirm playback continues cleanly on built-in speakers after disconnecting the USB DAC. |

---

## 7. Post-Launch Operations Runbook

### Weekly Xcode Organizer Crash & Hang Triage

Every Monday (and daily during launch week):

1. Open **Xcode -> Window -> Organizer -> Crashes** and **Hangs** for `audio.sonokeep.mac`.
2. Export top crash signatures and match against archived `.dSYM` bundles stored for each shipped release tag.
3. Classify and resolve against these SLAs:
   - **P0 (Crash on launch, database corruption, audio engine deadlock):** Reproduce and ship hotfix within 24 to 48 hours.
   - **P1 (USB DAC Hog Mode edge case, tag parser failure on specific file, CUE/importer bug):** Reproduce with minimal test fixture, add regression test, ship within 7 days.
   - **P2 (Non-blocking UI glitch, minor accessibility polish):** Batch into the next scheduled minor release.
4. Keep every release archive (`.xcarchive` + `.dSYM`) in an immutable release folder tagged by `CFBundleShortVersionString` + `CFBundleVersion`.

### Maintenance Release Cadence

Ship small, focused updates on a steady schedule (every 4 to 8 weeks) rather than letting the listing go dormant:
- Bundle DAC compatibility quirks, tag codec edge cases, and small workflow improvements into point releases (`1.0.1`, `1.0.2`, `1.1.0`).
- Test against each new macOS developer beta (CoreAudio HAL behavior, SwiftUI/AppKit toolbar updates, sandbox changes) at least 4 weeks before public macOS releases.
- Write concrete, plain-English "What's New" release notes naming exact fixes (never generic "bug fixes and performance improvements").

### Rating Prompt Verification (`Sources/SonoKeepUI/Support/ReviewPromptManager.swift`)

Verified behavior from `ReviewPromptManager.swift`, `AppState.swift`, and `SidebarView.swift`:

- **Does NOT ask immediately after a library import.** It intentionally waits for multi-day real listening before surfacing a quiet inline card ("Rate SonoKeep" with "Write a Review" and "Not Now") in the sidebar footer. It never opens a modal dialog or steals window focus.
- **Mac App Store gating:** Active only when `Contents/_MASReceipt/receipt` exists (`ReviewPromptManager.isAppStoreBuild()`) and automated/test suppression flags are absent (`XCTestConfigurationFilePath`, `SONOKEEP_SCREENSHOT_PATH`, `SONOKEEP_SUPPRESS_ONBOARDING`, or in-memory state).
- **Exact trigger conditions (`Configuration.standard`):**
  1. Library has at least `10` tracks (`minimumLibraryTracks = 10`).
  2. App has been active on at least `2` distinct calendar days (`minimumDistinctDays = 2`).
  3. User has completed at least `5` non-sample track plays (`minimumCompletedPlaysWithDays = 5`), each lasting at least `30.0` seconds (`minimumPlayDurationSeconds = 30.0`). Sample Library tracks never increment this counter (`isSampleLibraryTrack == true` is ignored).
  4. UI is quiet: primary window only, not scanning, no active sheet, and Command Palette closed (`AppState.shouldShowSilentReviewNudge`).
- **Cooldown & mute rules:**
  - `90`-day cooldown (`cooldownDays = 90`) after any nudge click or dismissal.
  - Maximum `2` prompts per `CFBundleShortVersionString` (`maxPromptsPerVersion = 2`).
  - Permanent mute after `2` "Not Now" dismissals (`maxDismissalsBeforePermanentMute = 2`).
  - Clicking "Write a Review" (or `Help -> Rate SonoKeep...`) opens `https://apps.apple.com/app/id<SonoKeepAppStoreID>?action=write-review` when `SonoKeepAppStoreID` is set in `Info.plist` and sets `hasRated = true` (permanent mute). If `SonoKeepAppStoreID` is missing, it falls back to `AppStore.requestReview(in:)` without setting `hasRated = true` so silent StoreKit suppression does not permanently lock out reviews.
- **Post-launch verification checklist:**
  - Confirm `SonoKeepAppStoreID` is populated in the signed MAS build's `Info.plist`.
  - Test `Help -> Rate SonoKeep...` on a TestFlight or Mac App Store build to verify it opens the App Store write-review sheet.
  - Keep unit tests for `ReviewPromptManager` passing before every release.

### Feature Request Intake & Backlog Tracking

Track incoming feedback from GitHub Issues (`https://github.com/yashashwi-s/sonokeep`), App Store reviews, and direct support messages (`https://yashashwi.me`) in a single backlog table. Review monthly and promote items with high repeat demand that fit SonoKeep's local-first architecture.

| Priority | Request | Source / Demand | Status | Architectural Notes |
| --- | --- | --- | --- | --- |
| **#1 (Expected Top Request)** | **iOS Companion Sync App** | Planned roadmap / expected launch feedback | Planned (separate paid iOS app) | Local Wi-Fi / USB sync of playlists, ratings, play counts, and lossless/transcoded albums from macOS SonoKeep library; zero cloud locker required. |
| #2 | Additional USB DAC quirks & sample-rate lock profiles | Support / Hardware reports | Triage per device | Capture exact DAC model, macOS version, and Signal Path diagnostics. |
| #3 | Extended tag / importer edge cases (Swinsian, Apple Music XML, multi-disc Classical) | GitHub Issues / Email | Triage per fixture | Require anonymized sample tag header or XML snippet + regression test. |
| Out of Scope | Streaming service logins (Spotify, Apple Music streaming, Qobuz, Tidal) | General requests | Declined by design | Politely explain SonoKeep is built strictly for local offline files you own. |

#### Intake Template for New Requests

```markdown
- Date: YYYY-MM-DD
- Source: App Store Review / GitHub Issue / Email
- User Setup: macOS version, Apple Silicon chip, library size, USB DAC (if relevant)
- Request Summary:
- Fits Local-First Scope?: Yes / No
- Priority: P0 / P1 / P2 / Backlog
```
