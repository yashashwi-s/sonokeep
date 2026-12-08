import type { FaqEntry } from "@/lib/seo";

export const HOME_FAQS: FaqEntry[] = [
  {
    question:
      "Can I browse by albums, song lists, or folders, and import from Apple Music or MusicBee?",
    answer:
      "Yes. SonoKeep lets you switch between artwork-first album grids, dense song tables with a multi-pane Column Browser, your own folder tree, and Classical Works. You can also import playlists, ratings, play counts, skip counts, and Date Added from Apple Music, MusicBee, foobar2000, and Swinsian 3.",
  },
  {
    question: "Which audio formats does SonoKeep play on the Mac App Store?",
    answer:
      "The Mac App Store edition plays 12 built-in formats decoded in-process inside the sandbox with zero external binaries: FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE.",
  },
  {
    question: "Does SonoKeep modify or reorganize my music folders?",
    answer:
      "Not unless you ask. Folders open in read-only Library Only mode by default. Opt-in Safe Tag Writing captures atomic .sktagbak rollback snapshots before editing tags, and the optional New Music Inbox files new downloads by your own rule as a tracked move with rollback undo.",
  },
  {
    question: "How does SonoKeep achieve bit-perfect USB DAC playback?",
    answer:
      "SonoKeep talks directly to CoreAudio HAL with Exclusive Hog Mode and automatic hardware sample-rate switching per track. With DSP bypassed, PCM and DSD64/128 (via DoP v1.1) stream untouched without macOS mixer resampling.",
  },
  {
    question: "How fast is SonoKeep on a 500,000-track library?",
    answer:
      "Measured on an Apple M2 (8 GB) in the Release build against a 500,000-track library: cold catalog open takes 20.1 ms, broad search runs in 0.55 ms median (2.28 ms p95), and the All Tracks catalog list holds steady at 18.8 MiB physical memory (opening album browse views uses around 304 MiB at 200,000 tracks). The Universal app is 41 MB installed (17 MB download).",
  },
  {
    question: "Is SonoKeep free?",
    answer:
      "Yes. SonoKeep is coming free to the Mac App Store for macOS 14.0 Sonoma or later (Universal: Apple Silicon and Intel), including Portable and Folder Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods. iPhone and Android companion sync are coming soon.",
  },
  {
    question: "Does SonoKeep collect data or need an account?",
    answer:
      "No. SonoKeep is offline by default with no account, zero telemetry, zero third-party packages, and zero idle network sockets. It goes online only when you manually trigger metadata, artwork, lyrics, or opt-in AccurateRip lookups, open the output picker for local-network renderer discovery, or opt into Last.fm or ListenBrainz scrobbling in Settings.",
  },
];

export const FAQ_SECTIONS: {
  id: string;
  heading: string;
  surface?: boolean;
  items: FaqEntry[];
}[] = [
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
        question: "Which audio formats does SonoKeep play on the Mac App Store?",
        answer:
          "The Mac App Store edition plays 12 built-in formats decoded in-process inside the sandbox with zero external binaries: FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, and APE. It does not bundle or run FFmpeg, fpcalc, or Discord IPC.",
      },
      {
        question: "How fast is SonoKeep on a 500,000-track library?",
        answer:
          "Measured on an Apple M2 (8 GB) in the Release build against a 500,000-track SQLite WAL and FTS5 catalog backed by VirtualizedTrackStore: cold library open takes 20.1 ms, broad search runs in 0.55 ms median (2.28 ms p95), and the catalog store holds steady at 18.8 MiB physical memory. The Universal app is 41 MB installed (17 MB download).",
      },
      {
        question: "Does SonoKeep copy or reorganize my music folders?",
        answer:
          "Not unless you ask. SonoKeep indexes your existing folder hierarchy in place in Library Only mode by default. When you want to file new downloads, the optional New Music Inbox moves albums by your own folder rule as a tracked move with rollback undo.",
      },
      {
        question: "How does Safe Tag Writing protect my files?",
        answer:
          "Tag writing is opt-in. Once you enable Safe Tag Writing, SonoKeep captures atomic .sktagbak rollback snapshots before modifying tags so you can undo batch tag edits cleanly.",
      },
      {
        question:
          "Does SonoKeep support album grids, song lists, Classical Works, CUE sheets, and library import?",
        answer:
          "Yes. SonoKeep lets you browse by artwork-first album grids, dense song lists with a multi-pane Column Browser, your folder tree, a dedicated Classical view grouped by Composer, Work, Conductor, and Movement, and single or multi-file CUE sheets. It also includes built-in import from Apple Music (incremental re-import that never overwrites custom artwork), MusicBee, foobar2000 (.fpl and foo_playcount), and Swinsian 3, plus an open-source DR14-compatible Dynamic Range score (Pleasurize Music Foundation algorithm, not officially certified by PMF or MAAT Digital, and does not use the trademarked DR logo).",
      },
    ],
  },
  {
    id: "faq-sys-h2",
    heading: "Pricing, hardware, and privacy",
    items: [
      {
        question: "What is the pricing for macOS, portable sync, and mobile?",
        answer:
          "SonoKeep for macOS is coming free to the Mac App Store with no subscriptions. Every playback, library, tagging, and sync feature is free, including Portable and Folder Sync for DAPs, SD cards, USB drives, car drives, and Rockbox iPods. iPhone and Android companion sync are coming soon.",
      },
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
