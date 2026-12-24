import { LAUNCH, type FaqEntry } from "@/lib/seo";

const what: FaqEntry = {
  question: "What is SonoKeep?",
  answer: `SonoKeep is a free music player and library organizer for Mac. It plays the music files you own, such as FLAC, MP3, ALAC and WAV, from folders on your Mac, an external drive or a NAS. It works offline and needs no account. Apps for iPhone and iPad are coming ${LAUNCH}.`,
};

const devices: FaqEntry = {
  question: "Can I get SonoKeep on iPhone or iPad?",
  answer: `SonoKeep for Mac is on the Mac App Store now. The iPhone and iPad apps are coming ${LAUNCH} and need iOS 17 or iPadOS 17 or later. They sync with your Mac over your own Wi-Fi, without a cloud account, using the open SKS2 protocol. The source is already on GitHub if you want to build them yourself.`,
};

const browserPlayer: FaqEntry = {
  question: "What happens when I play my own file here?",
  answer: "Your browser plays the file directly from your device. This site never uploads it or saves a copy. Browser format support varies, so try an MP3 if a file won’t play.",
};

const price: FaqEntry = {
  question: "Is SonoKeep free?",
  answer: "Yes. Playback, library tools, tagging, audio processing and sync are free. You don’t need an account or subscription.",
};

export const HOME_FAQS: FaqEntry[] = [
  what, price, devices, browserPlayer,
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
    answer: `On Mac, pick one of four themes and four layouts, set the text size and save a layout of your own. Version 1.1, coming ${LAUNCH}, adds accent colors, a sidebar you can reorder, row spacing and a Settings window you can search. On iPhone and iPad you can rearrange the Home shelves and use the same themes.`,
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
    heading: "The basics",
    items: [what, devices, browserPlayer],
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
          "Not unless you say so. SonoKeep reads your folders where they are, in read-only mode by default. When you want to file new downloads, the optional New Music Inbox moves albums by your own folder rule as a tracked move with rollback undo.",
      },
      {
        question: "How does read-only mode and Safe Tag Writing protect my files?",
        answer:
          "In read-only mode, your audio files are never touched. Edited tags and covers are kept in SonoKeep’s own library. If you choose to write tags to disk with Safe Tag Writing, SonoKeep saves an atomic .sktagbak backup first so every edit is undoable.",
      },
      {
        question:
          "Can I customize the sidebar, columns, row density, and layouts?",
        answer:
          `Today you can switch between four layouts, save your own, choose table columns and set the text size. From version 1.1, coming ${LAUNCH}, you can also show, hide and reorder sidebar items, pick Compact, Standard or Comfortable row spacing, set the right side panel to Queue, Lyrics, Artwork/Inspector or None, and search Settings with ⌘F.`,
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
          "SonoKeep ships as a Universal binary for Apple silicon and Intel Macs with macOS 14.0 Sonoma or later. On macOS 14 and 15 you need version 1.0.1, because version 1.0.0 closes right after opening on those two. If the App Store still shows 1.0.0, the update is waiting for Apple’s review.",
      },
      {
        question:
          "Does SonoKeep integrate with Apple Music, Spotify, Qobuz, or Tidal?",
        answer:
          "No. SonoKeep plays the files you own and does not connect to streaming subscriptions. It can import playlists, ratings and play counts from the Music app, but songs from an Apple Music subscription only play in Apple’s app.",
      },
      {
        question:
          "Does SonoKeep collect analytics, telemetry, or crash reports?",
        answer:
          "No. SonoKeep is offline by default with zero third-party SwiftPM packages, zero analytics trackers, zero accounts, and zero idle network sockets. Network access is optional. It includes metadata and artwork lookups, the output picker, Last.fm or ListenBrainz scrobbling, OpenSubsonic, paired displays and direct sync with your devices.",
      },
    ],
  },
];

export const ALL_FAQS: FaqEntry[] = FAQ_SECTIONS.flatMap((s) => s.items);
