# SonoKeep Audiophile Forum Launch Drafts

> **DRAFTS ONLY - DO NOT POST AUTOMATICALLY.**
> Review, verify live release links (`https://sonokeep.com` and `https://github.com/yashashwi-s/sonokeep`), and confirm each forum's developer disclosure policy (including Head-Fi Member of the Trade / developer guidelines) before publishing manually.

These drafts follow strict community standards: upfront developer disclosure, verifiable engineering details only, zero hype or subjective sound-quality claims, zero fake reviews, and zero solicitation of upvotes or ratings.

---

## 1. Audio Science Review (ASR) Draft

- **Target Subforum:** Computer Based Audio / Software & OS (or Audio Hardware / Software Testing as appropriate)
- **Suggested Thread Title:** `[Developer Intro] SonoKeep: open-source native macOS local music player (CoreAudio HAL integer output, Hog Mode, DoP v1.1, 64-bit biquad DSP)`
- **Pre-Post Compliance Check:**
  - Confirm first paragraph discloses authorship and Apache-2.0 open-source status clearly.
  - Keep every claim strictly measurable (code paths, CoreAudio flags, numerical precision, benchmark hardware). Do not claim audible improvements from bit-perfect output over properly configured PCM playback.

### Post Body (Ready to Review)

```markdown
Full disclosure: I am the developer of SonoKeep, an open-source (Apache-2.0) native macOS local music library manager and CoreAudio audio player. It is free on the Mac App Store and built in Swift and AppKit with zero third-party SwiftPM dependencies. I am sharing the technical architecture here because I would genuinely appreciate code review and independent loopback measurements from members with hardware analyzers or digital bit-exact test rigs.

Repository: https://github.com/yashashwi-s/sonokeep
Project site: https://sonokeep.com

### 1. CoreAudio HAL Integer Output & Exclusive Hog Mode
Rather than routing audio exclusively through `AVAudioEngine.mainMixerNode` (which runs 32-bit float mixing), SonoKeep implements a direct CoreAudio `kAudioUnitSubType_HALOutput` output wrapper (`Sources/SonoKeepAudio/Engine/AudioHALOutputStream.swift`) bound explicitly to the selected `AudioDeviceID`:

- Requests interleaved packed signed-integer Linear PCM (`kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked`) in either 24-bit packed (`int24Packed`, 3 bytes/sample) or 32-bit packed (`int32Packed`, 4 bytes/sample with 24-bit PCM and DoP v1.1 words left-aligned in bits `31..8` and bits `7..0` zero-padded).
- Acquires Exclusive Hog Mode via `kAudioDevicePropertyHogMode` (`Sources/SonoKeepAudio/Devices/CoreAudioDeviceManager.swift`) and performs automatic per-track nominal sample-rate switching (`kAudioDevicePropertyNominalSampleRate`) when switching between e.g. 44.1 kHz, 96 kHz, and 192 kHz tracks.
- Reads back the live physical stream descriptor and nominal sample rate from CoreAudio HAL (`AudioHALVerifiedHardwareState`) rather than assuming a requested format succeeded.

### 2. Honest Signal Path Reporting (No Fake "Bit-Perfect" Badges)
In `Sources/SonoKeepAudio/Engine/SignalPathBuilder.swift`, the UI only displays a `Bit-Perfect` badge when every one of these verified conditions holds simultaneously:
1. Direct HAL output is active and Exclusive Hog Mode is held.
2. CoreAudio physical stream readback confirms signed-integer Linear PCM with bit depth >= source bit depth (or >= 24-bit for DoP).
3. Verified live hardware sample rate matches both decoded source rate and nominal output rate within `< 1.0 Hz`.
4. Source is stereo `<= 24-bit` PCM (or DoP), software volume is unity (`>= 0.9999`), and ReplayGain, EQ, headphone correction, crossfeed, and crossfade are all bypassed.

If any stage modifies samples (EQ, ReplayGain, software volume, crossfeed, or resampling), the Signal Path explicitly reports `Enhanced` or `Resampled` along with the active stage parameters.

### 3. Native DSD64 / DSD128 over PCM (DoP v1.1) & FIR Fallback
`Sources/SonoKeepAudio/DSP/DSDDecoder.swift` parses `.dsf` (LSB-first) and `.dff` (MSB-first) streams directly in Swift:
- **DoP v1.1 mode:** Encapsulates 16 MSB-first DSD bits per 24-bit PCM frame with alternating `0x05` / `0xFA` marker bytes at `dsdRate / 16` (`176.4 kHz` for DSD64, `352.8 kHz` for DSD128). Marker parity is carried cleanly across gapless DSD track handoffs (`AudioPlaybackEngine.swift`), and software volume, ReplayGain, EQ, crossfeed, and crossfade are automatically bypassed while DoP is active.
- **PCM fallback:** When a DAC does not support DoP or the user enables DSP, SonoKeep falls back transparently to a linear-phase Kaiser-windowed FIR low-pass DSD-to-PCM decimator (`8:1`, `16:1`, or `32:1`).

### 4. Transparent 64-Bit Float Biquad DSP & Lock-Free Render Path
When DSP is enabled:
- All biquad filter coefficients (`b0, b1, b2, a1, a2`), delay states (`z1, z2`), and smooth parameter ramps run in 64-bit IEEE 754 `Double` (`Sources/SonoKeepAudio/DSP/BiquadFilter.swift`) to avoid low-frequency coefficient quantization error.
- Render rings and filter scratch buffers are pre-allocated with zero real-time heap allocations on the audio callback thread.
- Includes a 10-band graphic/parametric EQ, AutoEQ / EqualizerAPO `ParametricEQ.txt` and `GraphicEQ.txt` import with automatic preamp headroom calculation (`EqualizerDSP.swift`), Bauer BS2B crossfeed (`700 Hz / 4.5 dB`, `700 Hz / 6.0 dB` CMoy, `650 Hz / 9.5 dB` J. Meier with `250 us` ITD in `CrossfeedDSP.swift`), and ReplayGain 2.0 with a soft-knee limiter (`ReplayGainProcessor.swift`).

### 5. Open-Source DR14-Compatible Scanner & Local Library Benchmarks
- `Sources/SonoKeepMetadata/Media/DynamicRangeScanner.swift` implements the 3.0-second block Pleasurize Music Foundation / TT DR14 calculation alongside peak dBFS, AES-17 RMS dBFS, ITU-R BS.1770-4 integrated LUFS, and Peak-to-Loudness Ratio (PLR). (Note: open-source implementation, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo.)
- Library metadata uses on-disk SQLite WAL + FTS5 (`28 MB` installed Universal app / `12 MB` download, `0.66 s` median cold launch on Apple M2 8 GB; against a real `429.6 MiB` 200,000-track DB in the Release MAS build: `2.4 ms` cold DB open, `0.95 s` full 200k track load on M2 / `1.51 s` Intel Rosetta, `0.14 to 0.42 ms` targeted FTS5 queries, `50 to 69 ms` broad genre/label search, `65 to 68 ms` warm median across 12 mixed queries, `~719 ms` worst-case 200k-row match, `304 MiB` steady physical footprint / `693 MiB` steady RSS on M2, `359 MiB` footprint under Rosetta, `0` idle network sockets). It also opens strictly read-only by default (`Library Only` mode) with opt-in atomic tag writes and `.sktagbak` rollback snapshots.

### Invitation for Independent Verification & Loopback Testing
I do not have an APx555 or hardware digital loopback analyzer on my desk, so I would welcome independent measurements from anyone here willing to test:
1. Bit-exactness verification via S/PDIF, AES/EBU, or USB capture (e.g., RME ADI-2 Pro bit-test files or digital loopback diff) across 44.1/48/88.2/96/176.4/192 kHz.
2. Hardware loopback verification of the 64-bit biquad EQ frequency/phase response, ReplayGain limiter behavior, and DSD64/128 DoP marker lock on external USB DACs.
3. Any CoreAudio HAL driver quirks (such as devices that reject `int24Packed` and require `int32Packed`, or DACs needing a longer settle delay after a sample-rate switch).

All source code and unit tests (223 tests in the default build; 223 executed, 205 passed, 18 non-MAS skipped, 0 failures in the Mac App Store build, plus the 200k-track release benchmark) are inspectable on GitHub. Bug reports, test captures, and critical feedback are very welcome.
```

---

## 2. Head-Fi (Computer Audio Forum) Draft

- **Target Subforum:** Computer Audio (`https://www.head-fi.org/forums/computer-audio.46/`)
- **Suggested Thread Title:** `[Developer Intro] SonoKeep: free open-source native macOS player for large local FLAC/ALAC/DSD libraries (AutoEQ, Bauer crossfeed, read-only safety)`
- **Pre-Post Compliance Check:**
  - Check Head-Fi's current Member of the Trade (MOT) / developer disclosure guidelines before posting; disclose developer affiliation clearly in line 1.
  - Keep tone helpful, candid, and non-promotional. Do not ask for App Store ratings or link to paid services.

### Post Body (Ready to Review)

```markdown
Hi everyone, quick upfront disclosure: I built SonoKeep, an open-source (Apache-2.0) native macOS local music library manager and bit-perfect CoreAudio player. It is free on the Mac App Store with no subscriptions or feature paywalls, and I wanted to introduce it here and get feedback from Mac listeners who maintain large local lossless and DSD collections.

Website: https://sonokeep.com
Source code (Apache-2.0): https://github.com/yashashwi-s/sonokeep

### Why I Built It
I wanted a fast, native Swift/AppKit desktop library manager on macOS that behaves cleanly with large local FLAC, ALAC, and DSD folders on external SSDs or NAS mounts, gives direct USB DAC control with transparent Signal Path reporting, and never touches audio files on disk unless I explicitly ask it to.

### Key Details for Headphone & Desktop DAC Setups
- **Large Local FLAC / ALAC / DSD Archives:** The Mac App Store edition decodes 8 native formats out of the box with zero external binaries (`FLAC`, `ALAC`, `MP3`, `AAC`, `WAV`, `AIFF`, `DSF`, `DFF`; does not bundle or run FFmpeg, `fpcalc`, or Discord IPC). Indexes your existing folders in place without copying or reorganizing them. Built on on-disk SQLite WAL + FTS5 and a virtualized AppKit `NSTableView` (`28 MB` Universal installed app / `12 MB` download, `0.66 s` median cold launch, `0.95 s` full 200,000-track load on Apple M2, `1.51 s` Intel Rosetta).
- **Read-Only by Default + `.sktagbak` Rollback:** SonoKeep opens in `Library Only` mode so archival drives stay untouched. When you want to edit metadata, you can opt into `Safe Tag Writing`, which writes tags atomically and keeps compact `.sktagbak` tag-region rollback snapshots inside the app container so edits can be undone cleanly. CUE sub-track edits always remain library-only so shared album audio files are never overwritten.
- **Headphone DSP (AutoEQ + Bauer BS2B Crossfeed + 10-Band Parametric EQ):**
  - Import standard AutoEQ / EqualizerAPO `ParametricEQ.txt` or `GraphicEQ.txt` profiles directly (with automatic preamp headroom calculation to avoid digital clipping), alongside built-in Harman target profiles.
  - 10-band graphic and parametric EQ running in 64-bit double-precision biquads (`Double`) inside a lock-free audio render path.
  - Bauer stereophonic-to-binaural (`BS2B`) headphone crossfeed (`Default` 700 Hz / 4.5 dB, `CMoy` 700 Hz / 6.0 dB, and `J. Meier` 650 Hz / 9.5 dB with 250 us interaural time delay) for fatigue-free long listening sessions.
  - ReplayGain 2.0 with a soft-knee limiter and sample-accurate A-B looping.
- **Bit-Perfect USB DAC Output & DSD DoP v1.1:** Direct CoreAudio HAL signed-integer output (`24-bit` or `32-bit` packed) with Exclusive Hog Mode, automatic per-track hardware sample-rate switching, native DSD64/DSD128 over PCM (DoP v1.1) for `.dsf` and `.dff` files, and a live Signal Path inspector that verifies the actual hardware stream format and sample rate.
- **Classical Works, CUE Sheets & Library Migration:** Dedicated Classical browser (Composer, Work, Conductor, Movement), single-file and multi-file CUE sheet playback, Tag Workbench Action Groups, Library Health & Relinker, Acoustic Duplicate Finder, and import from Swinsian 3 and Apple Music XML.
- **Offline by Default & Open Source (Apache-2.0):** Zero accounts, zero telemetry, and zero idle network sockets. Optional Last.fm/ListenBrainz scrobbling and manual MusicBrainz/Cover Art Archive/LRCLIB lookups are disabled unless you turn them on. There is also a built-in Sample Library in first-run setup if you want to explore the UI before pointing it at your own music drive.

### What I Would Love Feedback On
If you try it with your desktop DAC/amp chain or a large classical/FLAC archive, I would really appreciate hearing:
1. How Exclusive Hog Mode and automatic sample-rate switching behave with your specific USB DAC on macOS 14.0 Sonoma or later (Apple Silicon & Intel).
2. Any edge cases with AutoEQ profile files, multi-disc Classical tagging, or CUE sheets.
3. Workflow rough edges if you are coming from Swinsian, MusicBee, foobar2000, Audirvana, or Colibri.

Happy to answer any technical questions about the audio engine, DSP pipeline, or metadata codecs.
```
