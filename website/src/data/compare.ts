export type PlayerId =
  | "sonokeep"
  | "apple-music"
  | "swinsian"
  | "fidelia"
  | "pine"
  | "roon"
  | "audirvana"
  | "foobar"
  | "musicbee"
  | "doppler"
  | "colibri"
  | "melody-haven"
  | "petrichor"
  | "tonal"
  | "vespertine"
  | "trove"
  | "sonora-hifi";

export interface ComparePlayer {
  id: PlayerId;
  name: string;
  groups: ("libraries" | "audiophile" | "mobile")[];
  isSonoKeep?: boolean;
}

export const COMPARE_PLAYERS: ComparePlayer[] = [
  { id: "sonokeep", name: "SonoKeep", groups: ["libraries", "audiophile", "mobile"], isSonoKeep: true },
  { id: "apple-music", name: "Apple Music", groups: ["libraries", "mobile"] },
  { id: "swinsian", name: "Swinsian 3", groups: ["libraries"] },
  { id: "fidelia", name: "Fidelia 2", groups: ["audiophile", "mobile"] },
  { id: "pine", name: "Pine Player", groups: ["audiophile"] },
  { id: "roon", name: "Roon", groups: ["audiophile", "mobile"] },
  { id: "audirvana", name: "Audirvana", groups: ["audiophile"] },
  { id: "foobar", name: "Foobar2000 Mac", groups: ["libraries"] },
  { id: "musicbee", name: "MusicBee", groups: ["libraries"] },
  { id: "doppler", name: "Doppler", groups: ["libraries", "mobile"] },
  { id: "colibri", name: "Colibri", groups: ["audiophile"] },
  { id: "melody-haven", name: "Melody Haven", groups: ["mobile"] },
  { id: "petrichor", name: "Petrichor", groups: ["libraries"] },
  { id: "tonal", name: "Tonal", groups: ["audiophile"] },
  { id: "vespertine", name: "Vespertine", groups: ["audiophile", "libraries"] },
  { id: "trove", name: "Trove", groups: ["mobile"] },
  { id: "sonora-hifi", name: "Sonora HiFi", groups: ["audiophile", "mobile"] },
];

export interface CompareRow {
  capability: string;
  values: Record<PlayerId, string>;
}

export const COMPARE_ROWS: CompareRow[] = [
  {
    capability: "Supported OS",
    values: {
      sonokeep: "macOS 14 Sonoma+ Universal (Apple Silicon & Intel)",
      "apple-music": "macOS / iOS / Win",
      swinsian: "macOS (Intel & AS)",
      fidelia: "macOS 14+ (App Store) + iOS",
      pine: "macOS (App Store)",
      roon: "macOS / Win / Linux",
      audirvana: "macOS / Windows",
      foobar: "macOS",
      musicbee: "Windows only",
      doppler: "macOS & iOS",
      colibri: "macOS 10.13+ (App Store)",
      "melody-haven": "macOS / iOS / iPadOS / CarPlay (App Store)",
      petrichor: "macOS (MIT app; proprietary CrescendoKit engine)",
      tonal: "macOS (App Store)",
      vespertine: "macOS 14.4+ (Apple Silicon; Intel untested, direct download)",
      trove: "macOS 14+ / iOS 17+ / iPadOS / watchOS (App Store)",
      "sonora-hifi": "macOS 14+ (Apple Silicon only)",
    },
  },
  {
    capability: "Pricing",
    values: {
      sonokeep: "Free. Every feature in 1.1 is free, including all 5 accents (iPhone sync not yet in SonoKeep)",
      "apple-music": "Free app; paid streaming",
      swinsian: "$34.95 one-time license",
      fidelia: "Free trial + $99.99 unlock (optional Network IAP)",
      pine: "Free",
      roon: "Subscription or Lifetime",
      audirvana: "Subscription (Studio) or one-time (Origin)",
      foobar: "Free",
      musicbee: "Free",
      doppler: "$30 one-time (Mac) + separate iOS app",
      colibri: "$19.99 one-time",
      "melody-haven": "$6.99 one-time (Mac, US store)",
      petrichor: "Free (donationware)",
      tonal: "Free up to 20 discs, ~$99.99 full unlock",
      vespertine: "Free (open source, GPL-3.0-or-later)",
      trove: "Free core; $9.99 or $24.99 one-time Pro (US)",
      "sonora-hifi": "14-day trial; €7.99/mo, €59.99/yr, or €249 lifetime (+ VAT)",
    },
  },
  {
    capability: "Exclusive USB DAC Mode",
    values: {
      sonokeep: "Yes (CoreAudio HAL Hog)",
      "apple-music": "No",
      swinsian: "Not documented",
      fidelia: "Yes (Hog Mode)",
      pine: "Yes (Exclusive Mode)",
      roon: "Yes (CoreAudio / RAAT)",
      audirvana: "Yes (Direct Mode)",
      foobar: "Not documented",
      musicbee: "Yes (WASAPI / ASIO)",
      doppler: "Not documented",
      colibri: "Yes (Direct/Bit-Perfect + AirPlay 2)",
      "melody-haven": "Not documented",
      petrichor: "No (AVFoundation / CrescendoKit)",
      tonal: "Yes (bit-perfect DAC output)",
      vespertine: "Yes (CoreAudio Exclusive/Hog + Integer Mode)",
      trove: "Not documented",
      "sonora-hifi": "Yes (CoreAudio Exclusive Mode)",
    },
  },
  {
    capability: "Auto Sample-Rate Switch",
    values: {
      sonokeep: "Yes (per track)",
      "apple-music": "Partial (Lossless)",
      swinsian: "Yes",
      fidelia: "Yes",
      pine: "Yes",
      roon: "Yes",
      audirvana: "Yes",
      foobar: "Not documented",
      musicbee: "Yes (exclusive)",
      doppler: "Not documented",
      colibri: "Yes",
      "melody-haven": "Not documented",
      petrichor: "Not documented",
      tonal: "Yes",
      vespertine: "Yes (tested to 768 kHz PCM)",
      trove: "Not documented",
      "sonora-hifi": "Yes",
    },
  },
  {
    capability: "FLAC & Hi-Res PCM",
    values: {
      sonokeep: "Up to 384 kHz PCM and DSD128 DoP",
      "apple-music": "No FLAC (ALAC only)",
      swinsian: "Yes",
      fidelia: "Yes",
      pine: "Yes",
      roon: "Yes",
      audirvana: "Yes",
      foobar: "Yes",
      musicbee: "Yes",
      doppler: "Yes (FLAC/ALAC/WAV)",
      colibri: "Yes",
      "melody-haven": "Yes (incl. ZIP/RAR archives)",
      petrichor: "Yes",
      tonal: "Yes (repacks into .tonal files)",
      vespertine: "Yes (up to 768 kHz PCM, multichannel & disc images)",
      trove: "Yes",
      "sonora-hifi": "Yes",
    },
  },
  {
    capability: "DSD64 / DSD128",
    values: {
      sonokeep: "Native DoP v1.1",
      "apple-music": "No",
      swinsian: "Yes (DSF)",
      fidelia: "Yes (DSF/DFF)",
      pine: "Yes (DSF/DFF/SACD ISO)",
      roon: "Yes (DoP & Native)",
      audirvana: "Yes (DoP & Native)",
      foobar: "Limited on Mac port",
      musicbee: "Via plugin / PCM",
      doppler: "Not documented",
      colibri: "Yes (DSF/DFF)",
      "melody-haven": "Yes (DSF/DFF/SACD ISO)",
      petrichor: "Yes (DSF/DFF)",
      tonal: "Yes (DSF/SACD ISO)",
      vespertine: "Yes (DSD64 to DSD512, DSF/DFF/SACD ISO, DoP/PCM)",
      trove: "Yes (DSF/DFF, built-in decoder)",
      "sonora-hifi": "Yes (DSF/DFF)",
    },
  },
  {
    capability: "Ogg, Opus, WV, APE",
    values: {
      sonokeep: "Built-in (sandbox-native, no FFmpeg)",
      "apple-music": "No",
      swinsian: "Built-in",
      fidelia: "Built-in",
      pine: "Built-in",
      roon: "Built-in / FFmpeg",
      audirvana: "Built-in",
      foobar: "Built-in",
      musicbee: "Built-in",
      doppler: "Not documented",
      colibri: "Built-in",
      "melody-haven": "Built-in (WV/APE)",
      petrichor: "Built-in (40+ extensions)",
      tonal: "Imports WV/APE into .tonal",
      vespertine: "Built-in (Ogg, Opus, WV, APE, TTA, MPC)",
      trove: "Built-in (Ogg, Opus, WV, APE, WMA)",
      "sonora-hifi": "Ogg Vorbis (Opus, WV, APE not documented)",
    },
  },
  {
    capability: "Multi-Pane Column Browser",
    values: {
      sonokeep: "Yes (live type-to-filter)",
      "apple-music": "Basic 3-column",
      swinsian: "Yes (classic macOS)",
      fidelia: "Library + filter views",
      pine: "Playlist-focused",
      roon: "Focus filter UI",
      audirvana: "Basic filter bar",
      foobar: "Basic Mac layout",
      musicbee: "Yes (customizable)",
      doppler: "No (album/artist grid & list)",
      colibri: "Playlist-centric (no column browser)",
      "melody-haven": "Standard library views",
      petrichor: "Folder + library views",
      tonal: "Album/disc centric",
      vespertine: "Album grid & song views (no column browser documented)",
      trove: "Not documented",
      "sonora-hifi": "Album grid & song views (no column browser documented)",
    },
  },
  {
    capability: "Read-Only Default + Rollback",
    values: {
      sonokeep: "Read-only edits persist through rescans; Safe Tag Writing saves .sktagbak backups first",
      "apple-music": "Rewrites tags on edit",
      swinsian: "Direct file writes",
      fidelia: "Direct tag edits",
      pine: "Playback-focused",
      roon: "Non-destructive DB edits",
      audirvana: "Direct tag edits",
      foobar: "Direct tag edits",
      musicbee: "Direct tag edits",
      doppler: "Direct tag edits",
      colibri: "Read-only playback (no tag editor)",
      "melody-haven": "Not documented",
      petrichor: "Strictly read-only (no tag editor)",
      tonal: "Repacks into .tonal container",
      vespertine: "Tag editor with automatic backup & one-step revert",
      trove: "Pro: writes tags to files (backup not documented)",
      "sonora-hifi": "Tag editor with automatic backup & restore",
    },
  },
  {
    capability: "Classical Work / Movement",
    values: {
      sonokeep: "Dedicated Classical view",
      "apple-music": "Basic Work/Movement",
      swinsian: "Tag columns",
      fidelia: "Basic tags",
      pine: "Basic tags",
      roon: "Deep classical metadata",
      audirvana: "Basic tags",
      foobar: "Manual formatting",
      musicbee: "Customizable columns",
      doppler: "Basic",
      colibri: "Basic tags",
      "melody-haven": "Basic tags",
      petrichor: "Basic tags",
      tonal: "Strong classical metadata (web Tonal Editor)",
      vespertine: "Not documented",
      trove: "Not documented",
      "sonora-hifi": "Not documented",
    },
  },
  {
    capability: "Streaming (Qobuz / Tidal)",
    values: {
      sonokeep: "No (local library only)",
      "apple-music": "Apple Music only",
      swinsian: "No",
      fidelia: "No (local + network)",
      pine: "No",
      roon: "Yes (Qobuz / Tidal)",
      audirvana: "Studio edition only",
      foobar: "No",
      musicbee: "No",
      doppler: "No (local only)",
      colibri: "No",
      "melody-haven": "No (local/iCloud/NAS)",
      petrichor: "Internet radio",
      tonal: "No",
      vespertine: "No (local & SMB/NFS/WebDAV shares)",
      trove: "No (local + Pro SMB/WebDAV/Google Drive/MEGA)",
      "sonora-hifi": "No (local library only)",
    },
  },
  {
    capability: "Offline & Account",
    values: {
      sonokeep: "Offline by default, no account",
      "apple-music": "Apple ID centered",
      swinsian: "Offline, license file",
      fidelia: "Offline (App Store)",
      pine: "100% offline (App Store)",
      roon: "Account & cloud check",
      audirvana: "Account required",
      foobar: "100% offline",
      musicbee: "100% offline",
      doppler: "Offline, license key",
      colibri: "100% offline",
      "melody-haven": "Offline (App Store)",
      petrichor: "100% offline",
      tonal: "Offline playback (web metadata editor)",
      vespertine: "No account or telemetry; online only for updates and opt-in lookups",
      trove: "Offline, no account",
      "sonora-hifi": "Offline playback; monthly online license check, no account",
    },
  },
  {
    capability: "Portable / DAP Sync",
    values: {
      sonokeep: "Yes (DAP, SD, USB, car, Rockbox; iPhone sync is what's next, not in SonoKeep yet)",
      "apple-music": "Apple devices",
      swinsian: "Not documented",
      fidelia: "iOS companion app",
      pine: "Not documented",
      roon: "Roon ARC (mobile)",
      audirvana: "Not documented",
      foobar: "Not documented",
      musicbee: "Yes (USB / Android / DAP)",
      doppler: "iPhone (Doppler Transfer)",
      colibri: "Not documented",
      "melody-haven": "iCloud / Apple devices",
      petrichor: "Not documented",
      tonal: "Not documented",
      vespertine: "Not documented",
      trove: "Pro: send songs to Apple Watch (no device-to-device sync)",
      "sonora-hifi": "iPhone & iPad companion (Sonora Connect, sold separately)",
    },
  },
  {
    capability: "Fake-Lossless Spectrogram",
    values: {
      sonokeep: "Yes (built-in FFT spectrogram)",
      "apple-music": "No",
      swinsian: "Not documented",
      fidelia: "Not documented",
      pine: "Not documented",
      roon: "Not documented",
      audirvana: "Not documented",
      foobar: "Not documented",
      musicbee: "Via plugin",
      doppler: "Not documented",
      colibri: "Not documented",
      "melody-haven": "Not documented",
      petrichor: "Not documented",
      tonal: "Not documented",
      vespertine: "Yes (built-in lossy-origin and upsampling analysis)",
      trove: "Not documented",
      "sonora-hifi": "Not documented",
    },
  },
  {
    capability: "Watch Folder & Auto-Organize",
    values: {
      sonokeep: "Yes (Inbox, rule-based, atomic undo)",
      "apple-music": "Auto-import folder",
      swinsian: "Watch folders",
      fidelia: "Library folders",
      pine: "Not documented",
      roon: "Watch folders",
      audirvana: "Watch folders",
      foobar: "Watch folders",
      musicbee: "Yes (Inbox & Auto-Organize)",
      doppler: "Not documented",
      colibri: "No",
      "melody-haven": "Not documented",
      petrichor: "Folder watch",
      tonal: "Not documented",
      vespertine: "Not documented",
      trove: "Not documented",
      "sonora-hifi": "Watch folders (auto-organize not documented)",
    },
  },
  {
    capability: "Library Migration",
    values: {
      sonokeep: "MusicBee, foobar2000, Swinsian, Apple Music",
      "apple-music": "iTunes / XML",
      swinsian: "iTunes / Music XML",
      fidelia: "iTunes / Music library",
      pine: "Not documented",
      roon: "iTunes XML",
      audirvana: "Not documented",
      foobar: "Not documented",
      musicbee: "iTunes / WMP",
      doppler: "Not documented",
      colibri: "Not documented",
      "melody-haven": "Not documented",
      petrichor: "Not documented",
      tonal: "Not documented",
      vespertine: "Apple Music & M3U playlists/play counts",
      trove: "Not documented",
      "sonora-hifi": "Not documented",
    },
  },
];

export const VENDOR_SOURCES: {
  label: string;
  href: string;
  secondary?: { label: string; href: string };
}[] = [
  { label: "Swinsian", href: "https://swinsian.com/" },
  { label: "Fidelia 2", href: "https://apps.apple.com/us/app/fidelia/id416135376?mt=12" },
  { label: "Pine Player", href: "https://apps.apple.com/us/app/pine-player/id1112075769?mt=12" },
  { label: "Doppler", href: "https://brushedtype.co/doppler/" },
  { label: "Colibri", href: "https://colibri-lossless.com/" },
  { label: "Melody Haven", href: "https://apps.apple.com/app/id6754305219" },
  { label: "Petrichor", href: "https://github.com/kushalpandya/Petrichor" },
  { label: "Roon", href: "https://roon.app/" },
  { label: "Audirvana", href: "https://audirvana.com/" },
  { label: "foobar2000 Mac", href: "https://www.foobar2000.org/mac" },
  { label: "MusicBee", href: "https://getmusicbee.com/" },
  {
    label: "Vespertine",
    href: "https://vespertineapp.com/",
    secondary: { label: "GitHub", href: "https://github.com/vespertineapp/Vespertine" },
  },
  {
    label: "Trove",
    href: "https://www.troveplayer.com/",
    secondary: { label: "App Store", href: "https://apps.apple.com/app/id6795033590" },
  },
  { label: "Sonora HiFi", href: "https://sonora-hifi.com/" },
];

export const PLAYER_TRADEOFFS: { name: string; summary: string }[] = [
  {
    name: "Roon",
    summary:
      "Best for synchronized multi-room RAAT hardware endpoints and integrated Qobuz or Tidal editorial browsing if you are comfortable running a core and paying a subscription.",
  },
  {
    name: "Swinsian 3",
    summary:
      "A mature native macOS library player ($34.95 one-time) with classic AppKit browsing, auto sample-rate switching, DSF support, and older macOS version support.",
  },
  {
    name: "Fidelia 2",
    summary:
      "A Mac App Store audiophile player ($99.99 unlock) with Hog Mode, AU plugin hosting, DSD playback, and an iPhone companion app.",
  },
  {
    name: "Pine Player",
    summary:
      "A free Mac App Store playlist player with Exclusive Mode, auto sample-rate switching, and SACD ISO / DSD support for minimal playback without a library database.",
  },
  {
    name: "Audirvana",
    summary:
      "Strong fit for listeners who want UPnP/DLNA network streaming, software upsampling, or Qobuz and Tidal integrated alongside local audio files.",
  },
  {
    name: "Doppler",
    summary:
      "Best for a clean macOS and iOS interface with straightforward Wi-Fi and USB iPhone syncing via Doppler Transfer for FLAC, ALAC, and WAV collections.",
  },
  {
    name: "Colibri",
    summary:
      "A focused, 100% offline Mac App Store player ($19.99 one-time, macOS 10.13+) for listeners who want playlist-centric Direct/Bit-Perfect USB DAC output, AirPlay 2 multi-room, auto sample-rate switching, DSD, and built-in extended codecs without a library database.",
  },
  {
    name: "Melody Haven",
    summary:
      "Strong multi-device Apple ecosystem reach across macOS, iOS, iPadOS, and CarPlay ($6.99 on Mac, US store), with playback from local folders, iCloud, NAS, ZIP/RAR archives, and SACD ISO files.",
  },
  {
    name: "Petrichor",
    summary:
      "A free macOS player (MIT-licensed app shell with proprietary CrescendoKit audio engine) offering strictly read-only playback across 40+ file extensions (including DSD), folder views, and built-in internet radio.",
  },
  {
    name: "Tonal",
    summary:
      "Tailored for album and classical collectors who want bit-perfect DAC output, SACD ISO import, and deep classical metadata via the web Tonal Editor inside self-contained .tonal containers.",
  },
  {
    name: "Foobar2000 Mac",
    summary:
      "Lightweight, 100% offline free player with built-in decoding for wide legacy and lossless formats and a minimal playlist-driven interface.",
  },
  {
    name: "MusicBee",
    summary:
      "Best for free local library curation on Windows with deep plugin customization. SonoKeep imports MusicBee libraries directly and brings that library-first discipline natively to macOS 14 Sonoma+ Universal (Apple Silicon & Intel).",
  },
  {
    name: "Apple Music",
    summary:
      "Best for streaming catalog convenience, Dolby Atmos mixes, and iCloud Library sync across Apple devices, even though it skips FLAC and exclusive USB DAC Hog mode.",
  },
  {
    name: "Vespertine",
    summary:
      "Best if you want a free, open-source player for multichannel surround and SACD or DVD-Video disc images, with room correction.",
  },
  {
    name: "Trove",
    summary:
      "Best if you want one app on iPhone, iPad, Mac, and Apple Watch, including Watch playback without your phone.",
  },
  {
    name: "Sonora HiFi",
    summary:
      "Best if you want an analog hi-fi look with VU meters and an iPhone/iPad companion for remote control and listening away from the Mac (sold separately), on Apple Silicon, with a subscription or €249 lifetime license.",
  },
  {
    name: "SonoKeep",
    summary:
      "Best if you want a free, read-only-by-default library for Mac with customizable sidebar, density, columns, and named layouts, imports from Apple Music, MusicBee, foobar2000, or Swinsian 3, and USB DAC bit-perfect playback.",
  },
];
