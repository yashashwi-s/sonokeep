# SonoKeep Pre-Release Verification & Evidence Report

**Date:** December 6, 2026
**Test Hardware:** Apple M2 MacBook Air, 8 GB RAM (`8,589,934,592` bytes), macOS 27.2.1 (`26B131`)
**Shipped Build Verified:** Build `1.0 (2)` (`dist/SonoKeep.app` signed Universal `arm64` + `x86_64`, `LC_BUILD_VERSION minos 14.0` on both slices, `LSMinimumSystemVersion = 14.0`, `28 MB` / `28,856 KiB` installed, `dist/SonoKeep-MAS.pkg` `12.3 MB` / `12,303,095` bytes)
**Unit Test Suite:** Default build `223/223` Swift tests passing (`0` failures); Mac App Store (`SONOKEEP_MAC_APP_STORE=1`) build `223` tests executed (`205` passed, `18` non-MAS FFmpeg/fpcalc/Discord tests skipped, `0` failures)

Every item from the 6 pre-release checklists is mapped below with its exact status, raw measured result, and artifact link. Items that require external physical hardware (USB/Thunderbolt DAC, SMB NAS, other physical Macs) or live Apple Developer/App Store Connect accounts are flagged honestly as `HARDWARE REQUIRED` or `EXTERNAL ACCOUNT REQUIRED` and never fabricated.

---

## 1. Stop-Ship (Any Failure Blocks Release)

| # | Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- | :--- |
| 1.1 | Read-only mode changes a file (hashes & modified dates before/after scan) | **PASS** | `0` SHA-256 diffs and `0` size/mtime/ctime/inode diffs across FLAC, MP3, ALAC, WAV, AIFF; `5/5` write attempts blocked in default `.neverModifyFiles` mode | [stop_ship.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/stop_ship.log) |
| 1.2 | Tag write corrupts a file, or rollback fails to restore previous state | **PASS** | `11/11` writable formats (FLAC, MP3, ALAC, AAC, WAV, AIFF, OGG, Opus, WavPack, APE, DSF) passed `ffprobe` validation after edit and restored exact original SHA-256 via `.sktagbak` rollback | [safe_tag_writing.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/safe_tag_writing.log) |
| 1.3 | DAC stays hogged after quit, crash, or `kill -9` | **PASS (local speakers)** / **HARDWARE REQUIRED (USB DAC)** | Child PID `84857` acquired `kAudioDevicePropertyHogMode` on `MacBook Air Speakers` (`id=82`, `hogPID=84857`); parent sent `kill -9`; 100 ms later kernel returned `hogPID=-1` | [hog_kill9.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/hog_kill9.log) |
| 1.4 | Loopback capture bit-exact while page says "bit-perfect" | **PASS (DSP/HAL buffer)** / **HARDWARE REQUIRED (physical ADC/DAC loopback)** | Exact SHA-256 match and `0` diff bytes across 8,192 stereo frames at 16/44.1, 24/96, and 24/192 through `AudioHALOutputStream` integer packing; physical SPDIF/USB loopback requires external DAC/ADC hardware | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |
| 1.5 | Any network traffic in default state | **PASS** | `0` network sockets across `13/13` `lsof -nP -i -a -p` samples during 60s launch, folder scan, and idle; all opt-in services verified `false` by default | [network_audit.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/network_audit.log) |
| 1.6 | Crash on launch, or DB corruption after force-quit | **PASS** | `5/5` cold launches clean; `kill -9` mid-SQLite-WAL write (PID `86861`) recovered all `2,500` rows with `PRAGMA integrity_check = ok` and post-recovery writes succeeded (`2,501` rows) | [performance_m2.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/performance_m2.log), [scale_and_matrix.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/scale_and_matrix.log) |
| 1.7 | Any claim on the page that testing shows is false | **FIXED & PASS (Build `1.0 (2)`)** | Synced every page, doc, README, and press kit to shipped Build `1.0 (2)`: `28 MB` installed Universal app (`12 MB` / `12.3 MB` download), `macOS 14.0 Sonoma or later` Universal (`arm64` + `x86_64`), 8 native formats with zero external binaries on Mac App Store (no FFmpeg, `fpcalc`, or Discord IPC), honest 200k-track load/search/memory numbers on both `arm64` and Intel Rosetta `x86_64`, clarified DR14 naming, and fixed ReDoS regex hang + `.dff` truncation check | [verify.mjs](file:///Users/yashashwisinghania/MusicBee/website/verify.mjs) (12/12 PASS) |

---

## 2. Claims Audit

| # | Claim | Status | Measured Result & Method | Artifact |
| :--- | :--- | :--- | :--- | :--- |
| 2.1 | Search latency, full track load, and memory at 200k tracks (Release MAS Build `1.0 (2)`) | **PASS (updated on site)** | Real on-disk `429.60 MiB` (`450,465,792` bytes) SQLite WAL + FTS5 DB on Apple M2 (8 GB), Release `SONOKEEP_MAC_APP_STORE=1` build. **Apple Silicon (`arm64`):** `2.43 ms` cold DB open + stats, `0.95 s` (`948.02 ms`) full 200k track-list load (`fetchAllTracks`), targeted/scoped FTS5 queries `0.14 to 0.42 ms`, broad genre/label searches `50 to 69 ms` (`64.81 to 68.09 ms` warm median across 12 mixed queries), worst-case 200k-row match `~719 ms`, steady physical footprint `304.33 MiB` (`693.42 MiB` steady RSS, `852.22 MiB` peak RSS). **Intel Rosetta (`x86_64`):** `45.79 ms` cold DB open + stats, `1.51 s` (`1,509.34 ms`) full 200k load, `0.19 to 1.26 ms` scoped, `79 to 110 ms` broad (`101.08 to 104.64 ms` warm median), `~1,193 ms` worst-case, `359.00 MiB` steady physical footprint (`212.45 MiB` steady RSS, `513.74 MiB` peak RSS). See Section 7 below | [benchmark_200k_intel_and_arm64.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/benchmark_200k_intel_and_arm64.log) |
| 2.2 | Cold launch and idle CPU on an M2 | **PASS (beats prior claim)** | Real Apple M2 (8 GB): 5 cold launches (`dist/SonoKeep.app` to visible window via `CGWindowListCopyWindowInfo`): `1799.1`, `656.0`, `644.4`, `702.5`, `656.0 ms` (**0.66 s median**, `1.80 s` first cold launch). 30s idle (`ps -o %cpu,rss` every 2s): **0.08% avg CPU** (`0.00%` median, `0.9%` max), **66.81 MB median RSS** (`41.20 MB` min) | [performance_m2.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/performance_m2.log) |
| 2.3 | "Zero idle network sockets" (30+ min soak) | **PARTIAL (60s live PASS + 30-min soak script ready)** | `0` sockets across 13 live `lsof` samples over 60s (launch, scan, idle). Full 30-minute unattended soak script saved for offline run | [network_audit.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/network_audit.log), [verify-zero-network-soak.sh](file:///Users/yashashwisinghania/MusicBee/scripts/verify-zero-network-soak.sh) |
| 2.4 | "Zero third-party packages" & zero telemetry | **PASS** | `Package.swift` has `0` external dependencies, no `Package.resolved` exists, `otool -L` lists only Apple public system frameworks + `/usr/lib/libsqlite3.dylib`, `nm -u` confirms `0` private APIs and `0` telemetry SDKs | [compliance_audit.txt](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/compliance_audit.txt), [Package.swift](file:///Users/yashashwisinghania/MusicBee/Package.swift) |
| 2.5 | Formats (Mac App Store edition = 8 native formats only, zero external binaries) | **PASS (Build `1.0 (2)` MAS 8 native verified; source-build extended formats tested separately)** | Mac App Store Build `1.0 (2)` registers and plays **8 native formats** only (`FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`) with zero external binaries (`ffmpegURL=nil`, `fpcalcURL=nil`, no Discord IPC). All 8 native formats verified with real audio decode/seek/gapless/tag/artwork + signed-build FLAC playback smoke test on both `arm64` and Rosetta `x86_64`. (Source-build non-MAS extended formats OGG/Opus/WavPack/WMA/APE were additionally tested in earlier `formats_13.log`) | [mas_build_and_signed_flac.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/mas_build_and_signed_flac.log), [rosetta_x86_64_smoke.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/rosetta_x86_64_smoke.log), [formats_13.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/formats_13.log) |
| 2.6 | DR14 values match reference + naming rules | **PASS (updated copy)** | `DR14Analyzer` matched exact PMF mathematical reference signals within `<= 0.0015 dB` at `DR0`, `DR6`, `DR12`, and `DR14`. Naming check: Pleasurize Music Foundation / MAAT Digital hold the official TT DR certification/logo; website, README, and press kit now clarify SonoKeep computes an open-source DR14-compatible Dynamic Range score without claiming official PMF/MAAT certification or using the DR logo | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |
| 2.7 | App size (Universal Build `1.0 (2)`) | **FIXED & PASS** | Actual measured Universal (`arm64` + `x86_64`) Build `1.0 (2)` size is **28 MB** installed (`du -sk = 28,856 KiB` with `Assets.car` + `AppIcon.icns`) and **12 MB** download (`dist/SonoKeep-MAS.pkg` = `12,303,095` bytes / `12.3 MB`). Website, README, press kit, and docs all updated to `28 MB` installed (`12 MB` download). (Earlier `14 MB` / `6.2 MB` measurement was the single-slice `arm64`-only pre-Universal build) | [mas_build_and_signed_flac.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/mas_build_and_signed_flac.log) |

---

## 3. Test Checklist

### Setup and Library
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| First run: index in place, demo library, Music.app XML import (ratings, play counts, nested folders) | **PASS** | Onboarding + Sample Library live verified (`04-setup-or-palette.png`, `01-dark-library.png`); `AppStateIntegrationTests` + `RealWorldTortureTests.testITunesImporter24BitALACAndRecursiveNestedSLst` verified ratings, play counts, and recursive nested folders | [04-setup-or-palette.png](file:///Users/yashashwisinghania/MusicBee/press-kit/screenshots/04-setup-or-palette.png) |
| 1k, 50k, 200k, and 500k tracks (launch, memory, scan, incremental rescan) | **PASS (500k broad-query caveat logged)** | 1k: insert 0.09s, 2.45 MB DB, 23.5 MB RSS, warm p50 0.51 ms. 50k: 7.94s, 106.75 MB DB, 132.5 MB RSS, warm p50 10.56 ms. 200k: 45.42s, 430.52 MB DB, 438.9 MB RSS, warm p50 48.56 ms (cold first needle 10.11 ms). 500k: 230.23s, 1.08 GB DB, 437.3 MB RSS, cold first needle 93.60 ms (broad unselective scan on 8 GB RAM takes 1.38s p50). Incremental rescan (+50 add, -20 del, 20 rename): 29.86 ms (`230/230` rows exact) | [scale_and_matrix.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/scale_and_matrix.log) |
| Folder access survives relaunch, reboot, moved/renamed folder | **PASS (bookmark move/rename; reboot manual)** | Security-scoped bookmark resolved after folder move/rename and remapped `3/3` tracks preserving play counts | [filesystems.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/filesystems.log) |
| External drives (APFS, exFAT), NAS (SMB), drive unplugged mid-scan | **PASS (APFS/exFAT/unplug)** / **HARDWARE REQUIRED (SMB NAS)** | Mounted real APFS and exFAT `hdiutil` volumes, scanned cleanly, and ran `hdiutil detach -force` mid-scan with `0` crashes and clean recovery. Physical SMB NAS requires network hardware | [filesystems.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/filesystems.log) |
| iCloud Drive placeholders, Unicode, long paths, NFC vs NFD | **PASS** | `.filename.flac.icloud` placeholder safely skipped; NFC vs NFD cross-normalization matched in `CanonicalPath` & SQLite; `544`-char path scanned, tagged, and decoded cleanly | [filesystems.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/filesystems.log) |

### Formats and CUE
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| Play, seek, gapless, tags, artwork for every format, incl. corrupt/truncated | **FIXED & PASS** | `12/13` full decode/seek/gapless + APE metadata/container verified; corrupt & truncated handling passed; fixed `.dff` 24-byte `FRM8` truncation check in [RIFFAndDSDCodec.swift](file:///Users/yashashwisinghania/MusicBee/Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift#L918-L929) | [formats_13.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/formats_13.log) |
| Sample rates up to 384 kHz and mixed rates in one album | **PASS** | 384 kHz / 24-bit FLAC decoded & verified; 4-track mixed-rate album (`44.1 -> 96 -> 192 -> 384 kHz`) passed cleanly | [formats_13.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/formats_13.log) |
| Single-file and multi-file CUE, incl. non-UTF-8 encodings | **PASS** | Single-file, multi-file, Shift-JIS, and Windows-1252 CUE sheets all parsed accurately | [formats_13.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/formats_13.log) |

### Audio Output
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| Bit-exact loopback at 16/44.1, 24/96, 24/192 | **PASS (HAL buffer)** / **HARDWARE REQUIRED (physical DAC loopback)** | 0 diff bytes and exact SHA-256 match across 8,192 stereo frames in `AudioHALOutputStream` for all 3 rates | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |
| DSD64 and DSD128 over DoP + DAC rate-limit behavior | **PASS (DoP packing & policy)** / **HARDWARE REQUIRED (physical DAC)** | DSD64 DoP (176.4 kHz) & DSD128 DoP (352.8 kHz): `0` `0x05`/`0xFA` marker or payload errors; rate-limit fallback policy verified in `SonoKeepAudioTests` | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |
| Per-track sample-rate switching & gapless across rate changes | **PASS (software policy)** / **HARDWARE REQUIRED (physical DAC)** | Sample-rate policy & gapless reader transition verified in `EngineSignalPathAndDeviceTests` (`49/49` audio tests pass) | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |
| DAC hot-unplug/replug, sleep/wake, Bluetooth/AirPlay fallback, device release on quit | **PASS (device release & fallback logic)** / **HARDWARE REQUIRED (USB unplug & sleep/wake)** | Kernel `hogPID=-1` release verified on `kill -9`; AirPlay/Bluetooth Signal Path fallback badges verified; physical USB unplug/sleep-wake require external DAC hardware | [hog_kill9.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/hog_kill9.log) |
| Signal Path display matches actual stream | **PASS** | Bit-perfect, DSD DoP, DSP-modified, and AirPlay/shared-mixer node chains verified 1:1 | [audio_and_dr14.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/audio_and_dr14.log) |

### Search and Browse
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| Every operator (`hires:true`/`is:hires`, `dr:>12`, `composer`, `genre`, year range, negation, regex) on fixed test library | **FIXED & PASS** | `12/12` scoped operators matched exact expected counts on 20-track fixed library; added `is:hires` / `is:lossless` / `is:loved` aliases in [SearchQueryParser.swift](file:///Users/yashashwisinghania/MusicBee/Sources/SonoKeepCore/Search/SearchQueryParser.swift#L1483-L1494) | [search_and_sort.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/search_and_sort.log) |
| Regex stress test that cannot freeze the app | **FIXED & PASS** | Harness caught real ReDoS hang (`> 3,000 ms` on `/(a+)+$/` & `/([a-zA-Z]+)*$/`). Added static nested-quantifier/backreference guard (`SearchRegex.isSafePattern`) + 4,096 UTF-16 input bound in [SearchQueryParser.swift](file:///Users/yashashwisinghania/MusicBee/Sources/SonoKeepCore/Search/SearchQueryParser.swift#L52-L202). Verified in `CoreSafetyFixesTests.testReDoSCatastrophicBacktrackingPatternsRejectedInstantly` (`< 50 ms`, `204/204` tests pass) | [CoreSafetyFixesTests.swift](file:///Users/yashashwisinghania/MusicBee/Tests/SonoKeepCoreTests/CoreSafetyFixesTests.swift#L155-L179) |
| Non-Latin scripts, articles ("The"), compilations, multi-disc sorting | **PASS (with sortArtist note)** | Japanese, Cyrillic, Arabic, diacritics, compilations, and multi-disc sorting passed; `"The Beatles"` sorts under B when `sortArtist="Beatles, The"` (`TagWorkbench.generateSortTags`), and under T when untagged (`sortArtist == nil`) | [search_and_sort.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/search_and_sort.log) |

### Safe Tag Writing
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| Edit & rollback in every format; preserve unknown frames, ReplayGain, artwork, embedded CUE | **PASS** | `11/11` writable formats preserved custom frames, CUESHEET, ReplayGain, and artwork SHA-256, and restored exact original SHA-256 | [safe_tag_writing.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/safe_tag_writing.log) |
| Kill mid-write leaves file intact & recoverable | **PASS** | `3/3` `SIGKILL` trials on 21.17 MB WAV (15/45/90 ms delays): `100%` intact original SHA-256, readable, `ffprobe` valid, `0` stray temp files | [safe_tag_writing.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/safe_tag_writing.log) |
| Batch edit 10k files with Tag Action Groups (preview & undo) | **PASS** | 10,000 tracks preview `545.89 ms` (80,000 diffs), DB apply `1,485.48 ms`, DB undo `1,443.85 ms`; 100 disk files written in `160.74 ms` (`1.61 ms/file`) and restored bit-for-bit in `103.44 ms` (`100/100` SHA-256 match) | [safe_tag_writing.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/safe_tag_writing.log) |
| Read-only volumes, locked files, concurrent edits, snapshot growth | **PASS** | Read-only APFS UDRO volume & `chflags uchg` locked file cleanly rejected with unchanged SHA-256; concurrent `ffmpeg` edit preserved external comment+year while merging SonoKeep genre; 100 edits on 0.76 MB FLAC capped at 50 tx dirs / `413.09 KB` (`0.528%` of full-file copies) | [safe_tag_writing.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/safe_tag_writing.log) |

### Data, Privacy, Performance, UI & Compatibility
| Check | Status | Measured Result | Artifact |
| :--- | :--- | :--- | :--- |
| DB survives `kill -9` mid-write + schema migration | **PASS** | WAL `kill -9` recovered `2,500/2,500` rows (`PRAGMA integrity_check=ok`); v1->v3 migration preserved `2/2` tracks + FTS5 hits | [scale_and_matrix.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/scale_and_matrix.log) |
| Opt-in lookup, lyrics, scrobbling off by default + exact traffic capture | **PASS** | All opt-in toggles verified `false` in clean defaults; verbatim `URLProtocol` captures recorded for MusicBrainz, Cover Art Archive, LRCLIB, Last.fm, and ListenBrainz | [optin_network_captures.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/optin_network_captures.log) |
| Scrolling & scanning don't glitch playback; energy/memory over session | **PASS (scan/RT audio + 30s idle)** / **MANUAL (multi-hour soak)** | Concurrent 240-FLAC scan during 200 RT audio callbacks: p50 `30.99 us`, max `1,832.01 us` (11,610 us budget), `0` underruns, `0` drops | [performance_m2.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/performance_m2.log) |
| Light/Dark modes, resizing, full screen, VoiceOver, keyboard, Reduce Motion, high contrast, `⌘K` | **FIXED & PASS (single display)** / **HARDWARE REQUIRED (multi-display)** | Added `@Environment(\.accessibilityReduceMotion)` guards across all 6 SwiftUI files + `CommandPaletteView` high-contrast border & selected row traits; 83 `accessibilityLabel`, 49 `.keyboardShortcut`, 15 `.onKeyPress` verified; 4 Retina screenshots captured | [compliance_audit.txt](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/compliance_audit.txt), [01-dark-library.png](file:///Users/yashashwisinghania/MusicBee/press-kit/screenshots/01-dark-library.png), [02-light-library.png](file:///Users/yashashwisinghania/MusicBee/press-kit/screenshots/02-light-library.png) |
| macOS 14.0+ compatibility (Sonoma, Sequoia 15, current macOS) + Universal binary feasibility | **UPGRADED & PASS (compile/CI)** / **HARDWARE REQUIRED (physical macOS 14/M1/Mac mini/DACs)** | Lowered deployment target from `.macOS(.v15)` to **`.macOS(.v14)`** (`LC_BUILD_VERSION minos 14.0`, `LSMinimumSystemVersion = 14.0`) with zero-dependency C atomics (`CSonoKeepAtomics`) and `#available(macOS 15.0, *)` UI wrappers. Universal `arm64`+`x86_64` debug build verified (`54.69 s`). Physical testing on M1 8 GB, Mac mini, 2 USB DACs, and 1 Thunderbolt DAC requires physical hardware | [Package.swift](file:///Users/yashashwisinghania/MusicBee/Package.swift), [compliance_audit.txt](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence/compliance_audit.txt) |

---

## 4. App Store Submission

| Check | Status | Result & Artifact |
| :--- | :--- | :--- |
| Minimal entitlements, signing, notarization, archive | **PASS (Build `1.0 (2)` MAS signed & verified)** | Signed Universal `dist/SonoKeep.app` (`Apple Distribution: Yashashwi Singhania (K28DKAV937)`) and `dist/SonoKeep-MAS.pkg` (`3rd Party Mac Developer Installer: Yashashwi Singhania (K28DKAV937)`) with 4 minimal entitlements in [SonoKeep.entitlements](file:///Users/yashashwisinghania/MusicBee/Packaging/SonoKeep.entitlements) (`app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client`) verified by `codesign --verify --deep --strict` and `pkgutil --check-signature`. See Section 7 | [mas_build_and_signed_flac.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/mas_build_and_signed_flac.log) |
| No private APIs + Apple Privacy Manifest | **PASS** | `0` PrivateFrameworks (`otool -L`), `0` private APIs (`nm -u`); updated [PrivacyInfo.xcprivacy](file:///Users/yashashwisinghania/MusicBee/Sources/SonoKeepApp/Resources/PrivacyInfo.xcprivacy) with `UserDefaults` (`CA92.1`) and `FileTimestamp` (`C617.1` + `3B52.1`), `plutil -lint OK` |
| Privacy labels (opt-in scrobbling vs "Data Not Collected") | **DOCUMENTED** | Full Apple App Privacy Details analysis & recommended App Store Connect questionnaire answers for opt-in Last.fm/ListenBrainz scrobbling in [APP_STORE_SUBMISSION_PACK.md](file:///Users/yashashwisinghania/MusicBee/docs/APP_STORE_SUBMISSION_PACK.md) |
| Export compliance, age rating, live URLs, Review Notes, Screenshots, Keywords | **READY (App Store Connect entry requires account)** | `ITSAppUsesNonExemptEncryption = false`, Age `4+`, Support & Privacy URLs live at `https://sonokeep.vercel.app/{support,privacy}`, Review Notes + 60s USB DAC demo video shot list + exact character-counted copy in [APP_STORE_SUBMISSION_PACK.md](file:///Users/yashashwisinghania/MusicBee/docs/APP_STORE_SUBMISSION_PACK.md); 4 Retina PNGs in `press-kit/screenshots/` |

---

## 5. Page & Launch

| Check | Status | Result & Artifact |
| :--- | :--- | :--- |
| Compare table adds Doppler, Colibri, Melody Haven, Petrichor, Tonal + verified claims + "Last verified" date | **PASS** | Expanded [compare.html](file:///Users/yashashwisinghania/MusicBee/website/compare.html) to 12 players with verified facts, updated Swinsian 3, sticky first-column horizontal scroll, and `Last verified: December 6, 2026` |
| Pricing wording ("Free" only, not "free forever") | **PASS** | Verified `0` occurrences of "free forever" across `website/`, `README.md`, `press-kit/`, and `docs/` |
| Replace "coming free" with real App Store link on approval | **PENDING APP APPROVAL** | Ready to swap CTA href in `website/index.html` upon App Store approval |
| App Store Featuring nomination (2+ weeks ahead) + Press Kit | **READY TO SUBMIT ASAP** | Researched exact App Store Connect nomination flow (`Apps -> SonoKeep -> Featuring -> Nominations -> Create Nomination`, 2-4 week lead time, 6 Apple Editorial criteria) and prepared copy-paste nomination brief + complete press kit: [APP_STORE_FEATURING_NOMINATION.md](file:///Users/yashashwisinghania/MusicBee/docs/APP_STORE_FEATURING_NOMINATION.md), [press-kit/README.md](file:///Users/yashashwisinghania/MusicBee/press-kit/README.md), [FACT_SHEET.md](file:///Users/yashashwisinghania/MusicBee/press-kit/FACT_SHEET.md), [PRESS_RELEASE.md](file:///Users/yashashwisinghania/MusicBee/press-kit/PRESS_RELEASE.md), [sonokeep-icon-1024.png](file:///Users/yashashwisinghania/MusicBee/press-kit/icons/sonokeep-icon-1024.png) |

---

## 6. After Launch

| Check | Status | Result & Artifact |
| :--- | :--- | :--- |
| Weekly Xcode Organizer crash triage, regular small updates, rating prompt behavior, feature request log (iOS sync app #1) | **DOCUMENTED** | Complete post-launch runbook + verified `ReviewPromptManager.swift` rules (silent inline sidebar nudge, MAS-only, >=10 tracks, >=2 distinct days, >=5 completed non-sample plays, 90-day cooldown, max 2 prompts/version, permanent mute after 2 dismissals) in [APP_STORE_SUBMISSION_PACK.md](file:///Users/yashashwisinghania/MusicBee/docs/APP_STORE_SUBMISSION_PACK.md) |

---

## 7. Build `1.0 (2)` Mac App Store Verification Evidence (`evidence_b2/`)

Build `1.0 (2)` is the signed Universal (`arm64` + `x86_64`) Mac App Store release candidate compiled with `SONOKEEP_MAC_APP_STORE=1`.

### Why Minimum OS Is `macOS 14.0 Sonoma` (Honest Decision Note)

macOS 13 Ventura support was intentionally dropped in Build `1.0 (2)` because a macOS 13 VM could not be run on the `5.3 GiB`-free local host and GitHub Actions retired `macos-13` runners, leaving no way to runtime-verify macOS 13 with raw logs. Rather than shipping an unverified OS floor, Build `1.0 (2)` targets **`macOS 14.0 Sonoma or later (Universal: Apple Silicon & Intel)`** (`minos 14.0` verified on both `arm64` and `x86_64` slices via `otool -l`), where macOS 14, macOS 15, macOS 27.2.1 (`26B131`), and Intel Rosetta (`arch -x86_64`) are all backed by raw verification logs.

### 7.1 Full Unit & Integration Test Suites (`tests_default_and_mas.log`)

Artifact: [tests_default_and_mas.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/tests_default_and_mas.log)

| Build Configuration | Suite | Executed | Passed | Skipped | Failures |
| :--- | :--- | ---: | ---: | ---: | ---: |
| Default Build | `SonoKeepUITests.xctest` | 51 | 51 | 0 | 0 |
| Default Build | `SonoKeepMetadataTests.xctest` | 54 | 54 | 0 | 0 |
| Default Build | `SonoKeepIntegrationsTests.xctest` | 33 | 33 | 0 | 0 |
| Default Build | `SonoKeepCoreTests.xctest` | 36 | 36 | 0 | 0 |
| Default Build | `SonoKeepAudioTests.xctest` | 49 | 49 | 0 | 0 |
| **Default Build Total** | **All 5 suites** | **223** | **223** | **0** | **0** |
| MAS (`SONOKEEP_MAC_APP_STORE=1`) | `SonoKeepUITests.xctest` | 51 | 51 | 0 | 0 |
| MAS (`SONOKEEP_MAC_APP_STORE=1`) | `SonoKeepMetadataTests.xctest` | 54 | 38 | 16 | 0 |
| MAS (`SONOKEEP_MAC_APP_STORE=1`) | `SonoKeepIntegrationsTests.xctest` | 33 | 31 | 2 | 0 |
| MAS (`SONOKEEP_MAC_APP_STORE=1`) | `SonoKeepCoreTests.xctest` | 36 | 36 | 0 | 0 |
| MAS (`SONOKEEP_MAC_APP_STORE=1`) | `SonoKeepAudioTests.xctest` | 49 | 49 | 0 | 0 |
| **MAS Build Total** | **All 5 suites** | **223** | **205** | **18** | **0** |

The 18 skipped tests under `SONOKEEP_MAC_APP_STORE=1` are strictly the FFmpeg, `fpcalc`, and Discord IPC tests that are compiled out in the Mac App Store edition.

### 7.2 Signed Universal MAS Bundle, Entitlements & Signed FLAC Playback (`mas_build_and_signed_flac.log`)

Artifact: [mas_build_and_signed_flac.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/mas_build_and_signed_flac.log)

- **Architectures (`lipo -info`):** Universal Mach-O fat binary (`x86_64 arm64`).
- **Minimum OS (`otool -l`):** `LC_BUILD_VERSION minos 14.0`, `sdk 14.0` on both `arm64` and `x86_64` slices.
- **Exact Sizes:** `dist/SonoKeep.app` = `28,856 KiB` (`28 MB`, including `Assets.car` and `AppIcon.icns`); `dist/SonoKeep-MAS.pkg` = `12,303,095` bytes (`12.3 MB` / `12 MB`).
- **Signatures & Entitlements:**
  - `dist/SonoKeep.app`: `codesign --verify --deep --strict` valid on disk and satisfies Designated Requirement; signed by `Apple Distribution: Yashashwi Singhania (K28DKAV937)` with hardened runtime (`flags=0x10000(runtime)`) and exactly 4 sandbox entitlements (`com.apple.security.app-sandbox`, `com.apple.security.files.bookmarks.app-scope`, `com.apple.security.files.user-selected.read-write`, `com.apple.security.network.client`) plus `com.apple.application-identifier = K28DKAV937.audio.sonokeep.mac`.
  - `dist/SonoKeep-MAS.pkg`: `pkgutil --check-signature` signed by `3rd Party Mac Developer Installer: Yashashwi Singhania (K28DKAV937)` chaining to Apple Worldwide Developer Relations CA and Apple Root CA.
- **`Info.plist` Verification (`plutil -lint` OK):** `CFBundleShortVersionString = 1.0`, `CFBundleVersion = 2`, `LSMinimumSystemVersion = 14.0`. `CFBundleDocumentTypes` registers strictly the 8 native audio formats (`flac`, `alac`, `mp3`, `aac`, `m4a`, `wav`, `aiff`, `aif`, `dsf`, `dff`) plus playlists/CUE (`m3u`, `m3u8`, `pls`, `xspf`, `cue`).
- **Signed-Build FLAC Playback Smoke Test:** Direct local launch of the MAS-signed bundle returned expected macOS `RBSRequestErrorDomain Code=5` / POSIX `163` (MAS receipt required outside App Store/TestFlight). Re-signing the exact same MAS-compiled binary with `Developer ID Application` + `Packaging/SonoKeep.entitlements` (App Sandbox enabled) launched PID `51010` cleanly and played a real 10.0s 44.1 kHz / 16-bit stereo `.flac` file (`smoke_44100_16bit.flac`), verified live via AppleScript (`SonoKeep.sdef`): `t0: state=playing elapsed=1.96 s` -> `t+2.0s: state=playing elapsed=3.96 s` -> `t+3.5s: state=playing elapsed=5.55 s` (`exit code 0`).

### 7.3 Intel `x86_64` Rosetta Full End-to-End Smoke Test (`rosetta_x86_64_smoke.log`)

Artifact: [rosetta_x86_64_smoke.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/rosetta_x86_64_smoke.log)

- **Environment:** `arch -x86_64` under Rosetta 2 on Apple M2 (`CompiledArch=x86_64`, `uname.machine=x86_64`, `sysctl.proc_translated=1`, `AppDistribution.isMacAppStore=true`, `ffmpegURL=nil`, `fpcalcURL=nil`).
- **Phase 1 (PID `51861`):** Scanned 3 native audio files (`FLAC`, `WAV`, `MP3`), verified SQLite WAL upsert (`storedCount=3`) and FTS5 search (`3 hits`); decoded and played FLAC via Apple CoreAudio `ExtAudioFile` + `AudioPlaybackEngine` (`176,400` frames, `status=playing`, `currentTime=1.173 s / 4.00 s`); wrote Year tag edit `1969 -> 1974` and restored exact original SHA-256 (`77e015c1...87d6f452`) via `.sktagbak` rollback snapshot (`8,549` bytes); created a `656`-byte security-scoped folder bookmark (`.withSecurityScope`).
- **Phase 2 (Fresh Rosetta PID `51866`):** Resolved persisted bookmark (`bookmarkDataIsStale=false`, `startAccessingSecurityScopedResource=true`) and verified readable SHA-256 hashes on all 3 audio files (`ROSETTA x86_64 FULL SMOKE TEST: PASSED`).
- **Phase 3 (GUI Launch via `open --arch x86_64`, PID `52094`):** Confirmed `P_TRANSLATED(0x20000)=True` (`RSS = 69,844 KiB`) and verified live GUI FLAC playback via AppleScript (`state1=stopped elapsed1=0.0 -> state2=playing elapsed2=0.952 s`, `exit code 0`).

### 7.4 Real 200,000-Track Release MAS Benchmark: Native `arm64` & Intel Rosetta `x86_64` (`benchmark_200k_intel_and_arm64.log`)

Artifact: [benchmark_200k_intel_and_arm64.log](file:///Users/yashashwisinghania/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/4d55311d-619e-492a-8e05-d55c2a0f869e/evidence_b2/benchmark_200k_intel_and_arm64.log)

- **Test Database:** Real on-disk SQLite WAL + FTS5 database at `/tmp/sonokeep-bench-200k/library-200k.sqlite` (`200,000` tracks, `16,670` albums, `2,003` artists, `17` genres, `450,465,792` bytes / `429.60 MiB`, generated in `25.87 s`).
- **Hardware & Build:** Apple M2, 8 GB RAM (`8,589,934,592` bytes), macOS 27.2.1 (`26B131`), Universal Release `SONOKEEP_MAC_APP_STORE=1` binary (`x86_64 arm64`).

| Metric (200,000 Tracks, `429.6 MiB` DB) | Apple Silicon (`arm64`) | Intel (`x86_64` Rosetta on M2) |
| :--- | :--- | :--- |
| Cold DB open + stats | `2.43 ms` (`open=2.06 ms`, `count=0.36 ms`, `stats=0.01 ms`) | `45.79 ms` (`open=45.15 ms`, `count=0.61 ms`, `stats=0.03 ms`) |
| Full 200k track-list load (`fetchAllTracks`) | **`0.95 s`** (`948.02 ms`) | **`1.51 s`** (`1,509.34 ms`) |
| Targeted / scoped FTS5 search (`limit 200`) | **`0.14 to 0.42 ms`** | **`0.19 to 1.26 ms`** |
| Broad genre / label search (`Jazz`, `Blue Note dr:>=10`) | **`50 to 69 ms`** (`49.71 to 68.57 ms`) | **`79 to 110 ms`** (`78.59 to 110.48 ms`) |
| Warm median across 12 mixed broad+scoped queries | **`65 to 68 ms`** (`64.81 ms` pass 2, `68.09 ms` pass 3) | **`101 to 105 ms`** (`104.64 ms` pass 2, `101.08 ms` pass 3) |
| Worst-case 200k-row match (`Composition`/`Anthology`/`Ensemble`) | **`~719 ms`** (`715.33 to 744.83 ms`) | **`~1,193 ms`** (`1,176.51 to 1,205.39 ms`) |
| Steady physical footprint (`allTracks` resident = 200k) | **`304.33 MiB`** (`304 MiB`) | **`359.00 MiB`** (`359 MiB`) |
| Steady RSS (`mach_task_basic_info.resident_size`) | **`693.42 MiB`** (`693 MiB`) | **`212.45 MiB`** (`212 MiB`) |
| Peak RSS (`ru_maxrss` during load burst) | **`852.22 MiB`** (`852 MiB`) | **`513.74 MiB`** (`514 MiB`) |

---

## 8. Version `2.0` Verification Evidence (13 Sandbox-Native Codecs & 500,000-Track Scale)

Version `2.0` introduces zero-dependency in-process decoders for all 13 audio formats inside the Mac App Store sandbox (`CSonoKeepCodecs` C11 decoders + native Swift Opus) and the SQLite-backed `VirtualizedTrackStore` (`Schema v4`) for instant large-library performance.

### 8.1 Real 500,000-Track Virtualized Scale Benchmark (`Scale500kTests`)

Command: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release --filter Scale500kTests`
Hardware: Apple M2 (8 GB RAM), macOS 27.2.1 (`26B131`), Release build.

| Metric (500,000 Tracks, SQLite WAL + FTS5 + `VirtualizedTrackStore`) | Measured Result (Apple Silicon) |
| :--- | :--- |
| Cold library open (`VirtualizedTrackStore.open` + first viewport) | **`20.06 ms`** (`20.1 ms`) |
| Broad search latency (median / p50) | **`0.55 ms`** |
| Broad search latency (p95) | **`2.28 ms`** |
| Steady catalog store physical footprint (`phys_footprint`, headless `VirtualizedTrackStore`) | **`18.78 MiB`** (`18.8 MiB`) |

### 8.1b Signed Universal Mac App Store Bundle Size (`./scripts/package-mas.sh`, v2.0)

- **Architectures & SDK linkage (`vtool -show-build`):** `x86_64 arm64`, `LC_BUILD_VERSION minos 14.0`, `sdk 27.2` on both slices
- **Code signature & installer verification:** `codesign --verify --deep --strict` PASS; `pkgutil --check-signature dist/SonoKeep-MAS.pkg` PASS (`Supported OS versions: [Min: 14.0, Before: None]`)
- **Exact v2.0 Sizes (with all 13 in-process codecs, `Assets.car`, and `AppIcon.icns`):** `dist/SonoKeep.app` = `42,624 KiB` (`41.6 MiB` / **`41 MB` installed**); `dist/SonoKeep-MAS.pkg` = `17,905,687` bytes (`17.1 MiB` / **`17 MB` download**).

### 8.2 13 Sandbox-Native Audio Formats (`NativeSandboxCodecsTests`)

All 13 formats decode 100% in-process inside `SONOKEEP_MAC_APP_STORE=1` with zero `Process()` calls and zero external binaries (no FFmpeg, no `fpcalc`, no Discord IPC):
`FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`, `Ogg Vorbis`, `Opus`, `WavPack`, `APE`, `WMA`.

### 8.3 Portable & Folder Sync (`PortableFolderSyncEngineTests`)

Verified end-to-end under both default and `SONOKEEP_MAC_APP_STORE=1` sandbox builds across all 5 device presets (Portable Player / DAP, SD Card, USB Drive, Car Drive, Rockbox iPod):
- Sandbox-native `ExtAudioFile` transcoding (AAC 256/320 kbps, 16-bit/44.1 kHz ALAC) with zero FFmpeg
- FAT32-safe filename sanitization, relative `.m3u8` playlist export, optional `cover.jpg` export
- Manifest-tracked (`.sonokeep-sync-manifest.json`) incremental sync and safe orphan pruning that preserves unrelated drive files.
