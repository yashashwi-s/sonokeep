# SonoKeep Mac App Store Multi-Locale ASO Strategy

Complete App Store Connect optimization blueprint for SonoKeep (`audio.sonokeep.mac`, version `1.0.0`, macOS 13.0+). Every field below is verified for exact character counts, UTF-8 byte counts, zero repeated tokens across Name + Subtitle + Keywords, zero spaces after commas, and zero competitor or platform trademarks in keyword strings.

---

## 1. Category Strategy

| Slot | App Store Connect Category | Rationale |
| --- | --- | --- |
| **Primary** | `Music` (`public.app-category.music`) | Matches core product identity and primary search intent ("FLAC player", "local music player", "bit-perfect audio player"). Required for Music category browse charts and editorial audio featuring. |
| **Secondary** | `Utilities` | Outperforms `Entertainment` for high-intent Mac desktop buyers. `Entertainment` is dominated by streaming TV, casual media, and consumer subscriptions where local-library tools drown. `Utilities` aligns directly with Mac power-user searches for audio taggers, format converters, ReplayGain/DR14 scanners, CUE managers, library relinkers, and USB DAC tools, and offers higher conversion rates with less chart dilution. |

---

## 2. Storefront Cross-Indexing Map

App Store Connect indexes App Name, Subtitle, and Keywords across specific secondary locales per territory. Treat cross-indexed pairs as combined keyword real estate rather than repeating identical terms.

| Target Storefront | Primary Locale | Cross-Indexed Secondary Locale(s) | Strategic Role for SonoKeep |
| --- | --- | --- | --- |
| **United States** | `en-US` | `es-MX` (HOLD until Spanish UI ships) | Primary revenue and download anchor. Global fallback for storefronts without a dedicated localization. Pairing `es-MX` with zero keyword overlap against `en-US` doubles US keyword coverage once Spanish UI ships. |
| **United Kingdom & Ireland** | `en-GB` | `en-US` (fallback if `en-GB` missing) | Captures British spelling (`organiser`, `equaliser`, `catalogue`) and acts as the European/Commonwealth English anchor. |
| **Australia & New Zealand** | `en-AU` | `en-GB` | Dual-indexed with `en-GB` in Australia. `en-AU` keywords carry zero overlap with `en-GB` Name, Subtitle, or Keywords to maximize combined AU search coverage immediately at 1.0.0. |
| **Canada** | `en-CA` | `fr-CA` (HOLD until French UI ships) | Dual-language storefront. Ship `en-CA` at 1.0.0; pair with `fr-CA` (adapted from `fr-FR` below) once French UI ships. |
| **Germany, Austria, Switzerland** | `de-DE` | `en-GB` / `en-US` | Top European Mac audiophile, FLAC archive, and classical music territory (HOLD until German UI ships). |
| **Japan** | `ja` | `en-US` | High-density Hi-Res, DSD64/128, and external USB DAC Mac market (HOLD until Japanese UI ships). |
| **France, Belgium, Switzerland** | `fr-FR` | `en-GB` / `en-US` | Strong classical music and lossless desktop audio audience (HOLD until French UI ships). |

### Keyword Hygiene Rules Applied to Every Locale
- **Zero repeated words** across `Name` + `Subtitle` + `Keywords` within any single locale.
- **Zero spaces after commas** in the Keywords field (`word1,word2,word3`).
- **Zero competitor trademarks** in any keyword field (no third-party app or streaming brand names).
- **Zero platform trademarks** in any keyword field (Apple indexes macOS/Mac automatically; omitting them avoids trademark review flags and saves bytes).
- **Both character count and UTF-8 byte count <= 100** on every keyword string so App Store Connect validation passes cleanly across Latin and CJK scripts.

---

## 3. UI Language Honesty Rule

App Store Connect automatically lists every enabled metadata localization in the public **Languages** field of the Mac App Store product page. Adding a non-English metadata localization before the app UI is actually translated misleads users and risks App Review rejection under Guideline 2.3 (Accurate Metadata).

- **Wave 1 (Ship at 1.0.0 - English UI Only):** Enable ONLY `en-US`, `en-GB`, `en-AU`, and `en-CA`. All four display genuine English UI with zero false language claims.
- **Wave 2 (HOLD until `Localizable.xcstrings` ships matching UI translations):** Do NOT enable `de-DE`, `ja`, `fr-FR`, `fr-CA`, or `es-MX` in App Store Connect until the corresponding language catalog is compiled and QA-verified inside `SonoKeep.app`.

### Verified Character & Byte Count Summary

| Wave | Locale | Status | Name (<=30c) | Subtitle (<=30c) | Keywords Chars (<=100) | Keywords UTF-8 Bytes (<=100) | Promo Text (<=170c) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Wave 1 | `en-US` | Ready for 1.0.0 | 8 | 30 | 97 | 97 | 159 |
| Wave 1 | `en-GB` | Ready for 1.0.0 | 8 | 29 | 99 | 99 | 161 |
| Wave 1 | `en-AU` | Ready for 1.0.0 | 8 | 28 | 100 | 100 | 161 |
| Wave 1 | `en-CA` | Ready for 1.0.0 | 8 | 28 | 100 | 100 | 160 |
| Wave 2 | `de-DE` | HOLD (needs UI) | 8 | 29 | 98 | 98 | 152 |
| Wave 2 | `ja` | HOLD (needs UI) | 8 | 15 | 52 | 98 | 88 |
| Wave 2 | `fr-FR` | HOLD (needs UI) | 8 | 30 | 98 | 100 | 164 |
| Wave 2 | `es-MX` | HOLD (needs UI) | 8 | 29 | 99 | 99 | 165 |

---

## 4. Wave 1: Immediate Safe Metadata Locales (Ship at 1.0.0)

### 4.1 `en-US` (English - U.S.) [Primary Anchor]

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (30 / 30 chars):**
```text
Bit-Perfect Local Music Player
```
- **Keywords (97 chars / 97 bytes):**
```text
flac,alac,dsd,usb,dac,audiophile,hires,lossless,audio,library,tagger,eq,equalizer,cue,offline,dop
```
- **Promotional Text (159 / 170 chars):**
```text
Native macOS local music library and bit-perfect CoreAudio player. Exclusive USB DAC Hog Mode, DSD64/128 DoP, safe tag rollback, and fast 200,000-track search.
```
- **Description:**
```text
SonoKeep is a native macOS local music library manager and bit-perfect CoreAudio player built for listeners who own their audio files. Written in Swift and AppKit with zero third-party packages, SonoKeep stays fast on 200,000-track collections while keeping your files read-only and offline by default.

BIT-PERFECT USB DAC PLAYBACK
- Direct CoreAudio HAL integer output with Exclusive Hog Mode and automatic hardware sample-rate switching per track.
- Live Signal Path inspector showing every stage from source file to DAC hardware.
- Native DSD64 and DSD128 playback over PCM (DoP v1.1) for .dsf and .dff files.
- Real-time lock-free DSP: 10-band graphic and parametric EQ, parametric headphone profile import, Bauer stereophonic-to-binaural crossfeed, ReplayGain 2.0 with soft-knee limiter, and sample-accurate A-B looping.

BUILT FOR LARGE LOCAL LIBRARIES
- On-disk SQLite WAL and FTS5 catalog built for instant search and multi-pane Column Browser filtering across 200,000+ tracks.
- Indexes folders in place without copying or reorganizing files on internal SSDs, external drives, or NAS mounts.
- Native playback for 8 formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) plus 5 extended formats (Ogg Vorbis, Opus, WavPack, APE, WMA) via optional user-installed local FFmpeg.
- Dedicated Classical view (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheet playback, Smart Playlists, Virtual Tags, and standard library XML import.

READ-ONLY BY DEFAULT, SAFE WHEN YOU EDIT
- Opens in Library Only mode so archival drives stay untouched.
- Opt into Safe Tag Writing to edit metadata with atomic writes and compact .sktagbak rollback snapshots.
- Clean up collections with Tag Workbench Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, and an open-source DR14-compatible Dynamic Range scanner.

DESIGNED FOR MACOS
- Keyboard-first workflows with Command Palette (Cmd+K), customizable native toolbar, multi-tab browsing, menu bar mini player, and floating Mini Player (Opt+Cmd+M).
- Spotlight search integration, AppleScript support, Shortcuts App Intents, and sonokeep:// URLs.
- Offline by default with zero accounts, zero analytics, and zero telemetry. Optional scrobbling and manual metadata lookups stay off unless you choose them.

SonoKeep for macOS is free on the Mac App Store with no subscriptions and no desktop feature paywalls.
```
- **What's New (`1.0.0`):**
```text
Welcome to SonoKeep 1.0.0 for macOS.

- Bit-perfect CoreAudio HAL integer playback with Exclusive Hog Mode, automatic per-track hardware sample-rate switching, live Signal Path verification, and native DSD64/128 DoP v1.1.
- Real-time lock-free DSP: 10-band graphic and parametric EQ, AutoEQ headphone profile import, Bauer BS2B crossfeed, ReplayGain 2.0, and sample-accurate A-B looping.
- Fast on-disk SQLite WAL + FTS5 library with multi-pane Column Browser, Classical Works view, CUE sheet support, and built-in Sample Library for instant exploration.
- Read-only Library Only mode by default, plus opt-in Safe Tag Writing backed by atomic writes and .sktagbak rollback snapshots.
```

---

### 4.2 `en-GB` (English - U.K.)

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (29 / 30 chars):**
```text
Lossless Audio & FLAC Library
```
- **Keywords (99 chars / 99 bytes):**
```text
alac,dsd,usb,dac,hires,audiophile,organiser,catalogue,tagger,equaliser,cue,classical,replaygain,dop
```
- **Promotional Text (161 / 170 chars):**
```text
Native macOS lossless music organiser and bit-perfect CoreAudio player. Exclusive USB DAC Hog Mode, DSD DoP, safe tag rollback, and instant 200,000-track search.
```
- **Description:**
```text
SonoKeep is a native macOS lossless music organiser and bit-perfect CoreAudio player built for listeners who keep local audio archives. Engineered in Swift and AppKit with zero third-party packages, SonoKeep scales cleanly to 200,000-track catalogues while keeping drives read-only and offline by default.

BIT-PERFECT USB DAC OUTPUT
- Direct CoreAudio HAL signed-integer output with Exclusive Hog Mode and automatic per-track sample-rate switching.
- Live Signal Path inspector verifying every stage from source file to DAC hardware.
- Native DSD64 and DSD128 over PCM (DoP v1.1) for .dsf and .dff recordings.
- Lock-free real-time DSP: 10-band graphic and parametric equaliser, parametric headphone profile import, Bauer crossfeed, ReplayGain 2.0 with soft-knee limiter, and sample-accurate A-B looping.

FAST LOCAL CATALOGUE & CLASSICAL BROWSING
- On-disk SQLite WAL and FTS5 index built for sub-millisecond targeted searches and multi-pane Column Browser filtering across 200,000+ tracks.
- Indexes existing folders in place on internal SSDs, external USB drives, or NAS shares without moving or copying files.
- Native support for 8 formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) plus 5 extended formats (Ogg Vorbis, Opus, WavPack, APE, WMA) via optional user-installed local FFmpeg.
- Dedicated Classical Works and Movements view (Composer, Work, Conductor, Movement), CUE sheet support, Smart Playlists, Virtual Tags, and standard library XML import.

READ-ONLY BY DEFAULT, SAFE TAG EDITING
- Starts in Library Only mode so archival folders are never altered unexpectedly.
- Opt into Safe Tag Writing for atomic metadata writes with compact .sktagbak rollback snapshots.
- Maintain large libraries with Tag Workbench Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, and an open-source DR14-compatible Dynamic Range scanner.

NATIVE MACOS CRAFT
- Command Palette (Cmd+K), multi-tab browsing, menu bar mini player, floating Mini Player (Opt+Cmd+M), Spotlight integration, AppleScript, and Shortcuts App Intents.
- Offline by default with zero accounts, zero telemetry, and zero tracking.

SonoKeep for macOS is free on the Mac App Store with no subscriptions and no desktop feature paywalls.
```
- **What's New (`1.0.0`):**
```text
Initial release of SonoKeep 1.0.0 for macOS.

- Bit-perfect CoreAudio HAL integer playback with Exclusive Hog Mode, automatic per-track sample-rate switching, live Signal Path verification, and native DSD64/128 DoP v1.1.
- Lock-free 64-bit double-precision biquad equaliser, AutoEQ headphone profile import, Bauer BS2B crossfeed, and ReplayGain 2.0.
- Instant SQLite WAL + FTS5 local music catalogue with Column Browser, Classical Works view, CUE sheets, and a built-in Sample Library.
- Read-only Library Only default with opt-in Safe Tag Writing and .sktagbak rollback snapshots.
```

---

### 4.3 `en-AU` (English - Australia) [Cross-Indexed with `en-GB`, Zero Keyword Overlap]

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (28 / 30 chars):**
```text
Hi-Res DAC & Music Organiser
```
- **Keywords (100 chars / 100 bytes, zero overlap with `en-GB` Name/Subtitle/Keywords):**
```text
wav,aiff,dsf,dff,bitperfect,exclusive,hog,parametric,crossfeed,binaural,converter,samplerate,nas,lrc
```
- **Promotional Text (161 / 170 chars):**
```text
Bit-perfect macOS audio player for external USB DACs and large local FLAC archives. Automatic sample-rate switching, 10-band parametric EQ, and read-only safety.
```
- **Description:**
```text
SonoKeep is a fast native macOS music organiser and bit-perfect CoreAudio player designed for external USB DACs and large local audio libraries. Built in Swift and AppKit with zero third-party packages, SonoKeep indexes 200,000-track collections on local drives and NAS mounts while leaving your files untouched by default.

DIRECT COREAUDIO HAL & USB DAC PLAYBACK
- Direct signed-integer CoreAudio HAL output with Exclusive Hog Mode and automatic per-track hardware sample-rate switching.
- Transparent live Signal Path inspector showing bit depth, sample rate, DSP status, and verified hardware format.
- Native DSD64/128 over PCM (DoP v1.1) for .dsf and .dff files, plus automatic Kaiser-windowed FIR DSD-to-PCM decimation when a DAC does not support DoP.
- Wait-free real-time DSP: 10-band parametric and graphic EQ, parametric headphone profile import, Bauer BS2B crossfeed, ReplayGain 2.0, and sample-accurate A-B looping.

BUILT FOR ARCHIVAL COLLECTIONS & NAS LIBRARIES
- On-disk SQLite WAL + FTS5 search with multi-pane Column Browser and virtualised AppKit table rendering.
- Plays 8 native formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) out of the box, plus 5 extended formats (Ogg Vorbis, Opus, WavPack, APE, WMA) via optional user-installed local FFmpeg.
- Includes Classical Works and Movements browsing, CUE sheet playback, synced LRC lyrics, batch format conversion, Smart Playlists, and standard library XML import.

READ-ONLY DEFAULT & ROLLBACK-SAFE TAGGING
- Opens in Library Only mode so external drives and NAS shares stay safe.
- Enable Safe Tag Writing when ready for atomic writes and compact .sktagbak rollback snapshots.
- Keep tags clean with Tag Workbench Action Groups, Library Health & Relinker, and Acoustic Duplicate Finder.

PRIVACY-FIRST MACOS INTEGRATION
- Offline by default with zero accounts, zero analytics, and zero idle network sockets.
- Full keyboard control with Command Palette (Cmd+K), Spotlight, AppleScript, Shortcuts App Intents, and Mini Player (Opt+Cmd+M).

Free on the Mac App Store with no subscriptions and no desktop feature paywalls.
```
- **What's New (`1.0.0`):**
```text
SonoKeep 1.0.0 launches on macOS.

- Direct CoreAudio HAL integer playback with Exclusive Hog Mode, automatic sample-rate switching, live Signal Path verification, and DSD64/128 DoP v1.1.
- 10-band parametric and graphic EQ, AutoEQ headphone profile import, Bauer crossfeed, ReplayGain 2.0, and synced LRC lyrics.
- Fast local and NAS library indexing for 200,000+ tracks, Classical Works view, CUE sheet playback, and batch format conversion.
- Read-only Library Only default plus opt-in Safe Tag Writing with .sktagbak rollback snapshots.
```

---

### 4.4 `en-CA` (English - Canada)

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (28 / 30 chars):**
```text
Offline FLAC Player & Tagger
```
- **Keywords (100 chars / 100 bytes):**
```text
alac,dsd,aiff,wav,dac,usb,lossless,hires,audiophile,library,catalogue,metadata,cue,equalizer,gapless
```
- **Promotional Text (160 / 170 chars):**
```text
Fast native macOS music library and bit-perfect USB DAC player for local FLAC, ALAC, and DSD collections. Read-only by default with safe .sktagbak tag rollback.
```
- **Description:**
```text
SonoKeep is an offline-first macOS music library manager, bit-perfect CoreAudio player, and safe metadata tagger for listeners who own their recordings. Built natively in Swift and AppKit with zero third-party packages, it handles 200,000-track libraries smoothly while keeping files read-only until you opt into editing.

BIT-PERFECT PLAYBACK & USB DAC CONTROL
- Direct CoreAudio HAL integer playback with Exclusive Hog Mode and automatic hardware sample-rate switching on every track change.
- Live Signal Path inspector confirming source format, DSP bypass or processing state, and verified hardware output.
- Native DSD64 and DSD128 over PCM (DoP v1.1) for .dsf and .dff albums, plus gapless playback across matching tracks.
- Lock-free real-time DSP: 10-band graphic and parametric equalizer, parametric headphone profile import, Bauer crossfeed, ReplayGain 2.0, and sample-accurate A-B looping.

LOCAL LIBRARY & METADATA WORKBENCH
- SQLite WAL + FTS5 catalog with instant search, multi-pane Column Browser, Classical Works and Movements view, Smart Playlists, and Virtual Tags.
- Native playback for 8 formats (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) plus 5 extended formats (Ogg Vorbis, Opus, WavPack, APE, WMA) via optional user-installed local FFmpeg.
- Full single-file and multi-file CUE sheet support, plus standard library XML import.
- Opens in read-only Library Only mode; opt into Safe Tag Writing for atomic edits with compact .sktagbak rollback snapshots, Tag Workbench Action Groups, Library Health & Relinker, and Acoustic Duplicate Finder.

NATIVE MACOS WORKFLOWS
- Command Palette (Cmd+K), multi-tab browsing, menu bar mini player, floating Mini Player (Opt+Cmd+M), Spotlight search, AppleScript, and Shortcuts App Intents.
- Zero accounts, zero tracking, and zero background telemetry. Optional scrobbling and manual metadata lookups stay disabled unless enabled by you.

SonoKeep for macOS is free on the Mac App Store with no subscriptions and no desktop feature paywalls.
```
- **What's New (`1.0.0`):**
```text
Welcome to SonoKeep 1.0.0 for macOS.

- Bit-perfect CoreAudio HAL integer playback, Exclusive Hog Mode, per-track hardware sample-rate switching, gapless handoff, and DSD64/128 DoP v1.1.
- 10-band parametric and graphic equalizer, AutoEQ headphone profiles, Bauer BS2B crossfeed, and ReplayGain 2.0.
- Fast 200,000-track local library with Column Browser, Classical Works view, CUE sheet playback, and a built-in Sample Library.
- Read-only Library Only mode by default plus opt-in Safe Tag Writing with .sktagbak rollback snapshots.
```

---

## 5. Wave 2: Next-Wave Localized Storefronts (HOLD Until UI Ships)

> **STRICT RELEASE GATE:** Do NOT activate any locale in Section 5 inside App Store Connect until `Localizable.xcstrings` ships complete, QA-verified UI strings for that language. Enabling metadata without localized UI violates the UI Language Honesty Rule.

### 5.1 `de-DE` (German - Germany) - HOLD until `Localizable.xcstrings` ships UI strings for this language

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (29 / 30 chars):**
```text
Bitperfekter FLAC Musikplayer
```
- **Keywords (98 chars / 98 bytes):**
```text
alac,dsd,usb,dac,hires,verlustfrei,audiophil,musik,bibliothek,tagger,equalizer,klassik,offline,cue
```
- **Promotional Text (152 / 170 chars):**
```text
Nativer macOS-Musikplayer mit bitperfekter USB-DAC-Ausgabe, DSD64/128-DoP, sicherer Tag-Bearbeitung mit Rollback und schneller Suche über 200.000 Titel.
```
- **Description:**
```text
SonoKeep ist eine native macOS-Musikbibliothek und ein bitperfekter CoreAudio-Player für lokale Audiosammlungen. Entwickelt in Swift und AppKit ohne Drittanbieter-Pakete bleibt SonoKeep selbst bei 200.000 Titeln reaktionsschnell und arbeitet standardmäßig offline und schreibgeschützt.

BITPERFEKTE USB-DAC-WIEDERGABE
- Direkte CoreAudio-HAL-Integerausgabe mit Exclusive Hog Mode und automatischer Abtastraten-Umschaltung pro Titel.
- Live-Signalpfad-Inspektor von der Quelldatei bis zur verifizierten DAC-Hardware.
- Natives DSD64 und DSD128 über PCM (DoP v1.1) für .dsf- und .dff-Dateien.
- Echtzeit-DSP ohne Locks: 10-Band-Grafik- und parametrischer Equalizer, AutoEQ-Kopfhörerprofile, Bauer-Crossfeed, ReplayGain 2.0 mit Soft-Knee-Limiter und samplegenaues A-B-Looping.

FÜR GROSSE LOKALE BIBLIOTHEKEN
- Lokaler SQLite-WAL- und FTS5-Katalog für blitzschnelle Suche und mehrspaltigen Spaltenbrowser über 200.000 Titel.
- Indiziert vorhandene Ordner direkt auf internen SSDs, externen Laufwerken oder NAS-Freigaben, ohne Dateien zu verschieben.
- 8 native Formate (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) plus 5 erweiterte Formate (Ogg Vorbis, Opus, WavPack, APE, WMA) über optionales lokales FFmpeg.
- Klassik-Ansicht (Komponist, Werk, Dirigent, Satz), CUE-Sheets, intelligente Wiedergabelisten, virtuelle Tags sowie Import aus Swinsian 3 und Apple Music XML.

STANDARDMÄSSIG SCHREIBGESCHÜTZT, SICHER BEIM EDITIEREN
- Startet im reinen Bibliotheksmodus, sodass Archivlaufwerke unberührt bleiben.
- Optionales sicheres Tag-Schreiben nutzt atomare Schreibvorgänge und kompakte .sktagbak-Wiederherstellungspunkte.
- Tag-Workbench mit Aktionsgruppen, Bibliotheksprüfung und akustische Duplikatsuche.

Kostenlos im Mac App Store ohne Abonnements, ohne Benutzerkonto und ohne Telemetrie.
```
- **What's New (`1.0.0`):**
```text
Erstveröffentlichung von SonoKeep 1.0.0 für macOS (mit vollständiger deutscher Benutzeroberfläche).

- Bitperfekte CoreAudio-HAL-Ausgabe mit Exclusive Hog Mode, automatischer Abtastraten-Umschaltung, Live-Signalpfad und DSD64/128 DoP v1.1.
- 10-Band-Parametrischer Equalizer, AutoEQ-Import, Bauer-Crossfeed und ReplayGain 2.0.
- Schnelle lokale Bibliothek für über 200.000 Titel, Klassik-Ansicht, CUE-Sheets und integrierte Beispielbibliothek.
- Schreibgeschützter Standardmodus plus sicheres Tag-Schreiben mit .sktagbak-Rollback.
```

---

### 5.2 `ja` (Japanese - Japan) - HOLD until `Localizable.xcstrings` ships UI strings for this language

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (15 / 30 chars):**
```text
ハイレゾFLAC音楽プレーヤー
```
- **Keywords (52 chars / 98 UTF-8 bytes):**
```text
alac,dsd,dac,usb,ロスレス,オーディオ,イコライザ,タグ編集,クラシック,cue,dop
```
- **Promotional Text (88 / 170 chars):**
```text
macOSネイティブのローカル音楽ライブラリ管理とビットパーフェクトUSB DAC再生アプリ。排他モード、DSD64/128 DoP、安全なタグ復元、20万曲の高速検索に対応。
```
- **Description:**
```text
SonoKeepは、ローカル音源を所有するリスナーのために設計されたmacOSネイティブの音楽ライブラリ管理・ビットパーフェクトCoreAudioプレーヤーです。SwiftとAppKitで外部パッケージを使わずに構築され、20万曲規模のライブラリでも軽快に動作し、初期状態ではオフラインかつ読み取り専用で安全に動作します。

ビットパーフェクトUSB DAC再生
- CoreAudio HALの直接整数出力、排他モード(Exclusive Hog Mode)、曲ごとのハードウェアサンプルレート自動切替に対応。
- ソースファイルからDACハードウェアまでの経路を確認できるリアルタイム・シグナルパス表示。
- .dsf / .dffファイルのDSD64およびDSD128 DoP v1.1ネイティブ出力に対応。
- ロックフリーDSP: 10バンドグラフィック/パラメトリックイコライザ、AutoEQヘッドホンプロファイル読み込み、Bauerクロスフィード、ReplayGain 2.0、サンプル精度のA-Bループを搭載。

大規模ローカルライブラリとクラシック管理
- SQLite WAL + FTS5カタログとマルチペインのカラムブラウザにより、20万曲超のコレクションを高速検索。
- 内蔵SSD、外付けドライブ、NAS上のフォルダをファイル移動なしでそのままインデックス化。
- 標準8形式(FLAC、ALAC、MP3、AAC、WAV、AIFF、DSF、DFF)に加え、ローカルFFmpeg連携で5形式(Ogg Vorbis、Opus、WavPack、APE、WMA)に対応。
- クラシック専用ビュー(作曲家、作品、指揮者、楽章)、CUEシート再生、スマートプレイリスト、Swinsian 3およびApple Music XMLインポートに対応。

読み取り専用デフォルトと安全なタグ編集
- 初期設定はライブラリ専用モードのため、大切なアーカイブファイルを意図せず書き換えません。
- 安全なタグ書き込みを有効にすると、アトミック書き込みと.sktagbakロールバック機能で安心して編集できます。

アカウント不要、テレメトリなし、サブスクリプションなしでMac App Storeから無料で利用できます。
```
- **What's New (`1.0.0`):**
```text
SonoKeep 1.0.0 for macOS(日本語UI対応版)をリリースしました。

- CoreAudio HAL直接整数出力、排他モード、自動サンプルレート切替、シグナルパス表示、DSD64/128 DoP v1.1対応。
- 10バンドパラメトリックイコライザ、AutoEQインポート、Bauerクロスフィード、ReplayGain 2.0搭載。
- 20万曲対応の高速ローカルライブラリ、クラシック作品ビュー、CUEシート、サンプルライブラリ収録。
- 読み取り専用デフォルトと.sktagbak復元機能付きの安全なタグ編集。
```

---

### 5.3 `fr-FR` (French - France) - HOLD until `Localizable.xcstrings` ships UI strings for this language

> Note for Canada (`fr-CA`): Once French UI ships, copy this `fr-FR` localization to `fr-CA` and replace any overlapping English terms in `fr-CA` Keywords with French equivalents not present in `en-CA` (`numerique,sans,perte,repertoire,pistes,pochettes,paroles,conversion`) to maximize dual-language Canadian indexing.

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (30 / 30 chars):**
```text
Lecteur FLAC Audio Bit-Perfect
```
- **Keywords (98 chars / 100 UTF-8 bytes):**
```text
alac,dsd,dac,usb,hires,audiophile,musique,locale,bibliothèque,tags,égaliseur,classique,cue,offline
```
- **Promotional Text (164 / 170 chars):**
```text
Gestionnaire local de musique macOS et lecteur CoreAudio bit-perfect. Mode exclusif USB DAC, DSD64/128 DoP, édition sûre des tags avec rollback et recherche rapide.
```
- **Description:**
```text
SonoKeep est un gestionnaire de bibliothèque musicale locale et un lecteur CoreAudio bit-perfect natif pour macOS, conçu pour les audiophiles qui possèdent leurs fichiers. Développé en Swift et AppKit sans dépendance externe, SonoKeep reste fluide sur plus de 200 000 pistes tout en fonctionnant hors ligne et en lecture seule par défaut.

LECTURE BIT-PERFECT POUR DAC USB
- Sortie entière directe CoreAudio HAL avec mode exclusif (Hog Mode) et changement automatique de fréquence d'échantillonnage par piste.
- Inspecteur Signal Path en direct affichant chaque étape du fichier source jusqu'au DAC.
- Lecture native DSD64 et DSD128 sur PCM (DoP v1.1) pour fichiers .dsf et .dff.
- DSP temps réel sans verrou : égaliseur graphique et paramétrique 10 bandes, import de profils casque AutoEQ, crossfeed Bauer BS2B, ReplayGain 2.0 et boucle A-B précise à l'échantillon.

CONÇU POUR LES GRANDES BIBLIOTHÈQUES LOCALES
- Catalogue SQLite WAL + FTS5 avec recherche instantanée et navigateur en colonnes multi-volets.
- Indexe vos dossiers sur SSD interne, disque externe ou NAS sans déplacer ni copier vos fichiers.
- 8 formats natifs (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) et 5 formats étendus (Ogg Vorbis, Opus, WavPack, APE, WMA) via FFmpeg local optionnel.
- Vue Classique dédiée (Compositeur, Oeuvre, Chef, Mouvement), feuilles CUE, listes intelligentes, tags virtuels et import Swinsian 3 / Apple Music XML.

LECTURE SEULE PAR DÉFAUT ET ÉDITION SÛRE DES TAGS
- Démarre en mode Bibliothèque uniquement afin de protéger vos archives.
- L'écriture sécurisée des tags utilise des écritures atomiques et des sauvegardes .sktagbak réversibles.

Gratuit sur le Mac App Store, sans abonnement, sans compte et sans télémétrie.
```
- **What's New (`1.0.0`):**
```text
Lancement de SonoKeep 1.0.0 pour macOS (avec interface complète en français).

- Sortie CoreAudio HAL bit-perfect, mode exclusif USB DAC, changement automatique de fréquence d'échantillonnage, Signal Path en direct et DSD64/128 DoP v1.1.
- Égaliseur paramétrique et graphique 10 bandes, profils casque AutoEQ, crossfeed Bauer et ReplayGain 2.0.
- Catalogue rapide pour plus de 200 000 pistes, vue Classique, feuilles CUE et bibliothèque d'exemple intégrée.
- Mode lecture seule par défaut et écriture sécurisée des tags avec retour arrière .sktagbak.
```

---

### 5.4 `es-MX` (Spanish - Mexico) - HOLD until `Localizable.xcstrings` ships UI strings for this language

> **US Cross-Indexing Design:** `es-MX` cross-indexes directly into the United States (`en-US`) Mac App Store. Every keyword below has **zero overlap** with `en-US` Name, Subtitle, or Keywords, adding 14 net-new indexed terms in the US storefront while remaining 100% natural Mexican Spanish for Mexico and LATAM users.

- **Name (8 / 30 chars):**
```text
SonoKeep
```
- **Subtitle (29 / 30 chars):**
```text
Reproductor FLAC y Biblioteca
```
- **Keywords (99 chars / 99 bytes, zero overlap with `es-MX` Name/Subtitle AND zero overlap with `en-US`):**
```text
musica,sin,perdida,audiofilo,ecualizador,etiquetas,clasica,disco,sonido,resolucion,wav,aiff,lrc,nas
```
- **Promotional Text (165 / 170 chars):**
```text
Biblioteca musical local nativa para macOS y reproductor CoreAudio bit-perfect. Modo exclusivo USB DAC, DSD64/128 DoP, edición segura de etiquetas y búsqueda rápida.
```
- **Description:**
```text
SonoKeep es un gestor nativo de biblioteca musical local y reproductor CoreAudio bit-perfect para macOS, creado para quienes conservan sus propios archivos de audio. Escrito en Swift y AppKit sin paquetes externos, mantiene gran velocidad con más de 200,000 pistas y funciona sin conexión y en modo solo lectura por defecto.

REPRODUCCIÓN BIT-PERFECT PARA DAC USB
- Salida directa CoreAudio HAL en enteros con modo exclusivo (Hog Mode) y cambio automático de frecuencia de muestreo por pista.
- Inspector de Ruta de Señal (Signal Path) en tiempo real desde el archivo original hasta el hardware DAC.
- Reproducción nativa DSD64 y DSD128 sobre PCM (DoP v1.1) para archivos .dsf y .dff.
- DSP en tiempo real sin bloqueos: ecualizador gráfico y paramétrico de 10 bandas, perfiles de audífonos AutoEQ, crossfeed Bauer BS2B, ReplayGain 2.0 y bucle A-B preciso.

HECHO PARA GRANDES COLECCIONES LOCALES
- Catálogo SQLite WAL + FTS5 con búsqueda instantánea y navegador de columnas para bibliotecas de más de 200,000 pistas.
- Indexa tus carpetas en discos internos, externos o NAS sin copiar ni mover tus archivos.
- 8 formatos nativos (FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF) y 5 formatos extendidos (Ogg Vorbis, Opus, WavPack, APE, WMA) mediante FFmpeg local opcional.
- Vista de Música Clásica (Compositor, Obra, Director, Movimiento), hojas CUE, listas inteligentes, letras LRC sincronizadas e importación de Swinsian 3 y Apple Music XML.

SOLO LECTURA POR DEFECTO Y EDICIÓN SEGURA
- Inicia en modo Solo Biblioteca para proteger tus discos de archivo.
- Activa la Escritura Segura de Etiquetas cuando quieras editar con guardados atómicos y respaldos .sktagbak reversibles.

Gratis en la Mac App Store, sin suscripciones, sin cuentas y sin telemetría.
```
- **What's New (`1.0.0`):**
```text
Estreno de SonoKeep 1.0.0 para macOS (con interfaz completa en español).

- Salida bit-perfect CoreAudio HAL con modo exclusivo USB DAC, cambio automático de frecuencia de muestreo, inspector de señal y DSD64/128 DoP v1.1.
- Ecualizador paramétrico y gráfico de 10 bandas, importación AutoEQ, crossfeed Bauer y ReplayGain 2.0.
- Biblioteca rápida para más de 200,000 pistas, vista Clásica, soporte CUE y biblioteca de muestra integrada.
- Modo solo lectura por defecto y edición segura de etiquetas con reversión .sktagbak.
```

---

## 6. Six-Screen Mac App Store Visual Storyboard (2880x1800 Retina PNGs + Optional 30s Preview Video)

### Capture & Production Specs
- **Dimensions:** `2880x1800` pixels (16:10 Retina, App Store Connect native Mac screenshot size).
- **Format:** PNG, sRGB IEC61966-2.1 color profile, no transparency/alpha channel (`sips` / Preview flatten).
- **Framing:** Clean solid or subtle gradient macOS wallpaper backdrop with a generous margin, crisp window drop shadow, short 1-line top headline (44-52 pt SF Pro Display Semibold) + optional 1-line subcaption (24-28 pt SF Pro Text Regular). Never cover UI controls with callouts.
- **Data Hygiene:** Populate with realistic, non-copyright-infringing or Sample Library tracks, complete hi-res badges (`96 kHz / 24-bit`, `FLAC`, `DSD64`), rich album artwork, and zero placeholder "Track 1" rows.

### Screenshot Sequence (6 Screens)

| # | Screen Title | Mode & View | What Must Be Visible Inside the Window | Top Headline Overlay (<=42 chars) | Subcaption Overlay (<=78 chars) |
| --- | --- | --- | --- | --- | --- |
| **1** | **Main Library & Column Browser** | Dark Mode, Main Window | Multi-pane Column Browser (Genre, Artist, Album) above virtualized `NSTableView` track list with format/sample-rate/bit-depth/DR columns, active playback bar with waveform/progress, and sidebar showing Library, Classical, Playlists, and Smart Playlists. | `Fast Native Library for 200,000 Tracks` | `Column Browser, instant FTS5 search, and bit-perfect CoreAudio playback.` |
| **2** | **Safe Tag Editor & Inspector** | Dark Mode, Track Inspector + Safe Tag Drawer | Populated `96 kHz / 24-bit FLAC` track selected with embedded album artwork, full metadata fields (Title, Artist, Album Artist, Composer, Year, ReplayGain, DR score), clear `Library Only` vs `Safe Tag Writing (.sktagbak)` badge, and undo/rollback history status. | `Read-Only by Default. Safe When You Edit.` | `Atomic tag writes with compact .sktagbak rollback snapshots keep archives safe.` |
| **3** | **Classical Browser** | Dark Mode, Classical Works View | Dedicated Classical hierarchy showing Composer, Work, Conductor, and Movement grouping (e.g., multi-movement concerto/symphony with opus/catalog metadata), artwork, and clean movement numbering. | `Built for Classical Works & Movements` | `Browse by Composer, Work, Conductor, and Movement without broken album sorting.` |
| **4** | **Signal Path & Audio Output / 10-Band Parametric EQ** | Dark Mode, Signal Path Popover + EQ/DSP Console | Side-by-side or cleanly arranged Signal Path popover (showing Source -> Decoder -> DSP -> Output -> Verified Hardware Rate / Direct HAL / Exclusive Hog Mode) alongside the 10-band Parametric EQ curve, AutoEQ headphone profile selector, and Bauer BS2B crossfeed toggle. | `Bit-Perfect USB DAC & 64-Bit DSP` | `Exclusive Hog Mode, per-track sample-rate lock, DSD DoP, and AutoEQ profiles.` |
| **5** | **Albums Grid / Library (Light Mode)** | Light Mode, Albums Grid | Crisp macOS Light Mode appearance showcasing high-resolution album cover grid with format badges (`FLAC`, `ALAC`, `DSD64`), year/artist labels, clean native sidebar, and bottom transport bar. | `Native macOS Craft in Light & Dark Mode` | `Swift and AppKit UI at 14 MB installed, with zero Electron bloat or tracking.` |
| **6** | **First-Run Library Setup & `Cmd+K` Command Palette** | Dark Mode, Command Palette (`Cmd+K`) or Setup Sheet | Clean keyboard-first Command Palette (`Cmd+K`) showing instant jump-to-track, output switching, and Library Setup / Sample Library entry points (or split showcase of First-Run `1. Folders` read-only setup + `Cmd+K` palette). | `Keyboard-First Speed. Offline Forever.` | `Jump anywhere with Cmd+K, import folders in place, and stay 100% offline.` |

### Optional 30-Second Mac App Store Preview Video Storyboard

- **Specs:** `1920x1080` (or `2880x1800` scaled to Apple's accepted Mac preview spec `1920x1080`), 30 fps, H.264 / ProRes 422 HQ, 18 to 30 seconds total duration, crisp on-screen action with zero external marketing hype slides (Apple requires preview videos to show real captured app footage).
- **Audio:** Clean quiet ambient acoustic/classical license-free sample (or mute-friendly pacing that reads cleanly with sound off in App Store browse).

| Time | Scene | On-Screen Action |
| --- | --- | --- |
| `0:00 - 0:05` | Launch & Instant Search | Open SonoKeep in Dark Mode; type a scoped query in the search bar and watch the Column Browser and track list filter instantaneously. |
| `0:05 - 0:11` | Bit-Perfect Signal Path | Start a `96 kHz / 24-bit` FLAC track; click the Signal Path badge to reveal Direct HAL integer output, Exclusive Hog Mode, and verified sample-rate match. |
| `0:11 - 0:17` | Parametric EQ & AutoEQ | Open the EQ console, adjust a parametric band smoothly on the real-time curve, and toggle an AutoEQ headphone profile + Bauer crossfeed. |
| `0:17 - 0:23` | Classical & Safe Tag Inspector | Switch to Classical Works view (Composer -> Work -> Movement), then open the Inspector showing `96 kHz / 24-bit` metadata and `.sktagbak` rollback safety. |
| `0:23 - 0:30` | Light Mode & `Cmd+K` Finish | Flip smoothly to Light Mode Albums Grid, summon `Cmd+K` Command Palette, and end cleanly on the playing library view. |
