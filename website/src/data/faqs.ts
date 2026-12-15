import type { FaqEntry } from "@/lib/seo";

const devices: FaqEntry = {
  question: "Can I get SonoKeep on iPhone or iPad?",
  answer: "Yes. SonoKeep 1.1 includes native iPhone and iPad apps for iOS 17.0 and iPadOS 17.0 or later, with Direct Wi-Fi Sync from your Mac over the open SKS2 protocol and zero cloud accounts. SonoKeep for Mac is on the Mac App Store now. The iPhone and iPad apps are coming soon to the App Store, and their source code is on GitHub.",
};

const browserPlayer: FaqEntry = {
  question: "What happens when I play my own file here?",
  answer: "Your browser plays the file directly from your device. This site never uploads it or saves a copy. Browser format support varies, so try an MP3 if a file won’t play.",
};

const price: FaqEntry = {
  question: "Is SonoKeep free?",
  answer: "Yes. Every playback, library, navigation, Audio Units/DSP, and Wi-Fi or DAP sync feature on Mac, iPhone, and iPad is free with no account or subscription, including all 5 core accents and 4 core themes. An optional $19.99 one-time Studio Pass (Universal Purchase across Mac, iPhone, and iPad with Apple Family Sharing, cosmetics only) unlocks extra Studio skins, custom accents, typography, Theater Mode, Now Playing stages, Home shelf styles, and alternate app icons, synced over local Wi-Fi.",
};

export const HOME_FAQS: FaqEntry[] = [
  price, devices, browserPlayer,
  {
    question: "Will SonoKeep move my music or change my files?",
    answer: "Your folders stay where they are. On Mac, edits to tags and artwork stay in your library by default. If you choose to write tags to disk, SonoKeep saves a backup first.",
  },
  {
    question: "Can I bring my old playlists and ratings?",
    answer: "Yes. On Mac, import playlists, ratings, play counts and dates added from Apple Music, MusicBee, foobar2000 or Swinsian 3. What transfers depends on what the other app can export.",
  },
  {
    question: "How can I change the look of the player?",
    answer: "On Mac, open the searchable Settings window to pick a theme and accent, reorder the sidebar, and save your favorite columns and row spacing as a layout. On iPhone and iPad, rearrange Home shelves, pin playlists, and match the same core themes and accents.",
  },
  {
    question: "Can I use an external DAC?",
    answer: "Yes. On Mac, Exclusive Mode can match your DAC to each track’s sample rate. With processing off, supported DACs can also play DSD64 and DSD128 over DoP.",
  },
];

export const FAQ_SECTIONS: {
  id: string;
  heading: string;
  surface?: boolean;
  items: FaqEntry[];
}[] = [
  {
    id: "faq-devices",
    heading: "iPhone, iPad and the web player",
    items: [devices, browserPlayer],
  },
  {
    id: "faq-audio-h2",
    heading: "Audio engine and USB DACs",
    items: [
      {
        question: "How does SonoKeep achieve bit-perfect playback on macOS?",
        answer:
          "SonoKeep uses CoreAudio HAL Exclusive Hog Mode to acquire exclusive ownership of your selected USB DAC and automatically switches its hardware nominal sample rate to match each track. When EQ and ReplayGain are off, audio frames stream directly without macOS mixer scaling or sample-rate conversion.",
      },
      {
        question:
          "How does DSD64/128 DoP v1.1 playback work, and what happens if I turn on EQ?",
        answer:
          "SonoKeep packs 1-bit DSD64 and DSD128 data from .dsf and .dff files into DoP v1.1 frames with intact markers. Because any digital gain or EQ change breaks DoP markers, enabling Parametric EQ or ReplayGain transparently switches the pipeline to 64-bit float PCM processing.",
      },
      {
        question:
          "Why can I not change software volume during bit-perfect playback?",
        answer:
          "Digital software attenuation alters sample bit values and breaks bit-exact delivery as well as DoP markers for DSD. Use your USB DAC or amplifier hardware volume control when running in bit-perfect mode.",
      },
    ],
  },
  {
    id: "faq-lib-h2",
    heading: "Library, formats, and tag safety",
    surface: true,
    items: [
      {
        question: "Which formats can I play on Mac?",
        answer:
          "The Mac App Store edition plays 12 built-in formats decoded in-process inside the sandbox with zero external binaries: FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE. It does not bundle or run FFmpeg, fpcalc, or Discord IPC.",
      },
      {
        question: "How fast is SonoKeep on a 500,000-track library?",
        answer:
          "Measured on an Apple M2 (8 GB) in the Release build against a 500,000-track SQLite WAL and FTS5 catalog backed by VirtualizedTrackStore: cold library open takes 20.1 ms, broad search runs in 0.55 ms median (2.28 ms p95), and the catalog store holds steady at 18.8 MiB physical memory, with SQLite-backed album scaling across 50,000 and 200,000-track libraries. The Universal app is 41 MB installed (17 MB download).",
      },
      {
        question: "Does SonoKeep copy or reorganize my music folders?",
        answer:
          "Not unless you say so. SonoKeep reads your folders where they are in read-only mode by default, and you can start playing while it finds the rest. When you want to file new downloads, the optional New Music Inbox moves albums by your own folder rule as a tracked move with rollback undo.",
      },
      {
        question: "How does read-only mode and Safe Tag Writing protect my files?",
        answer:
          "In read-only mode, your audio files are never touched, and edited tags and covers stay in SonoKeep through rescans and file changes. If you choose to write tags to disk with Safe Tag Writing, SonoKeep saves an atomic .sktagbak backup first so every edit is undoable.",
      },
      {
        question:
          "Can I customize the sidebar, columns, row density, and layouts?",
        answer:
          "Yes. In SonoKeep 1.1 you can search Settings with ⌘F, show, hide, and reorder sidebar items (with Folders visible by default), pick Compact, Standard, or Comfortable row density, choose per-layout columns, set the right side panel to Queue, Lyrics, Artwork/Inspector, or None, and save, rename, duplicate, delete, or reset named layouts (or jump between the 4 built-ins with ^⌘1 to ^⌘4). You also get Classical Works, single or multi-file CUE sheets, Digital Mixtape export, Streaming Playlist Matcher, Local Album Notes with Markdown export, library import from Apple Music, MusicBee, foobar2000 (.fpl and foo_playcount), and Swinsian 3, plus an open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo).",
      },
    ],
  },
  {
    id: "faq-sys-h2",
    heading: "Pricing, hardware, and privacy",
    items: [
      price,
      {
        question: "Which Macs and macOS versions does SonoKeep support?",
        answer:
          "SonoKeep ships as a Universal binary supporting both Apple Silicon (M1, M2, M3, and M4 series) and Intel Macs running macOS 14.0 Sonoma or later.",
      },
      {
        question:
          "Does SonoKeep integrate with Apple Music, Spotify, Qobuz, or Tidal?",
        answer:
          "No. SonoKeep is strictly a local offline music library and player built for files you own. It does not connect to streaming subscriptions or cloud music lockers.",
      },
      {
        question:
          "Does SonoKeep collect analytics, telemetry, or crash reports?",
        answer:
          "No. SonoKeep is offline by default with zero third-party SwiftPM packages, zero analytics trackers, zero accounts, and zero idle network sockets. Network calls happen only when you manually trigger metadata, artwork, lyrics, or opt-in AccurateRip lookups, open the output picker for local-network renderer discovery, or opt into Last.fm or ListenBrainz scrobbling in Settings.",
      },
    ],
  },
];

export const ALL_FAQS: FaqEntry[] = FAQ_SECTIONS.flatMap((s) => s.items);
