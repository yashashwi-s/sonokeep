import { STUDIO } from "./studio";

export interface Feature {
  id: string;
  title: string;
  benefit: string;
  details: string[];
  image?: string;
  guide?: { label: string; href: string };
}

export const FEATURES: { id: string; name: string; items: Feature[] }[] = [
  {
    id: "collection", name: "Your library",
    items: [
      {
        id: "library-import", title: "Bring your playlists and ratings",
        benefit: "Point SonoKeep at your music folders. Start listening while it finds the rest, then import your history from your old player.",
        details: [
          "Import from Apple Music, MusicBee, foobar2000 or Swinsian 3. Playlists, ratings, play counts and dates added depend on what the source can export. You’ll need local audio files for the songs.",
          "The foobar2000 importer supports .fpl playlists and foo_playcount data. Streaming Playlist Matcher also matches exported CSV, TXT, M3U, or M3U8 playlists against tracks you already own locally.",
        ],
        guide: { href: "/guides/musicbee-alternatives-mac", label: "Moving from MusicBee to Mac" },
      },
      {
        id: "browse", title: "Find a song when you forget its name",
        benefit: "Start with the genre, narrow it to an artist and pick the album. Or browse the same folders you use in Finder.",
        details: [
          "Press ⇧⌘B for the Column Browser. Filter by Genre, Composer, Album Artist, Album or Year. Type in a column to narrow the choices in the next one. Open another tab with ⌘T.",
          "Smart Playlists update as your library changes. The example below uses sample tracks. Pick a genre to see the list change.",
        ],
      },
      {
        id: "classical-cue", title: "Keep a symphony together",
        benefit: "Choose a composer and a work, then pick a recording. Play movements in order, even when the entire disc is one audio file.",
        details: [
          "Classical view groups works, conductors and movements. A CUE sheet marks where each track starts in a long recording. The CUE Sheet Editor handles single-file and multi-file .cue sheets.",
          "Edits to individual CUE tracks stay in the library to protect the audio file they share.",
        ],
      },
      {
        id: "craft", title: "Save a layout for each way you listen",
        benefit: "Keep a wall of covers for browsing and a tight song list for sorting. Switch between them without rebuilding your view.",
        details: [
          "Reorder or hide sidebar items, choose columns and set Compact, Standard or Comfortable spacing. Keep Queue, Lyrics or Artwork and Inspector on the right, or hide the panel. Save named layouts and switch between the four presets with ⌃⌘1 through ⌃⌘4.",
          "Choose Paper, Graphite Dark, Studio, or Studio Mono in the searchable Mac Settings window (⌘F). The five accents are System, Vermilion, Slate Blue, Forest, and Graphite. Adjust text across four sizes with ⌘= and ⌘-, write private Local Album Notes (exportable to Markdown), or open a digital booklet with ⌥⌘B.",
        ],
      },
    ],
  },
  {
    id: "file-care", name: "File safety",
    items: [
      {
        id: "tag-workbench", title: "Fix a typo without changing the recording",
        benefit: "Correct titles, reunite albums split across artist names or fill in missing covers. By default, the changes live in SonoKeep.",
        details: [
          "Tags are the names, credits and other details stored with a track. Open the Inspector with ⌥⌘I or preview a batch edit in Tag Workbench. Library edits and selected artwork survive rescans.",
          "Opt into Safe Tag Writing to change the files themselves. SonoKeep saves a .sktagbak snapshot before each write so you can roll it back. Back up your music separately too.",
        ],
      },
      {
        id: "inbox", title: "File a new download in the right place",
        benefit: "Drop a Bandcamp or Qobuz ZIP into a watched folder. See where every song will go before you move anything.",
        details: [
          "New Music Inbox stages archives and folders. Build destination paths with rules such as {albumartist}/{year} - {album}/{disc}{track:02} {title}. Review the paths, then approve the move.",
          "The session log tracks filing operations. Use ⌘Z to undo a move in that session.",
        ],
      },
      {
        id: "library-health", title: "Decide which copy to keep",
        benefit: "Compare two copies of the same record by sound quality, credits and artwork before you clear any space.",
        details: [
          "The Duplicate Matrix compares format, bit depth, sample rate, spectral analysis and a DR14-compatible dynamic range score. A larger number on a file label does not guarantee a better recording.",
          "Library Health reads EAC and XLD rip logs offline. AccurateRip checks are optional and use an online reference. The dynamic range score is an independent implementation without PMF or MAAT certification.",
        ],
      },
      {
        id: "scale", title: "Search a large collection",
        benefit: "Keep browsing while the library grows. Save a backup of the catalog separately from your audio files.",
        details: [
          "In a release build on an Apple M2 with 8 GB of memory, the 500,000-track test catalog opened cold in 20.1 ms. Broad searches took 0.55 ms at the median and 2.28 ms at the 95th percentile.",
          "The SQLite WAL catalog uses FTS5 for full-text search. The track store used 18.8 MiB of steady physical memory. This measures the store alone. The File menu creates a point-in-time database backup.",
        ],
      },
    ],
  },
  {
    id: "sound", name: "Sound & formats",
    items: [
      {
        id: "formats", title: "Play your files as they are",
        benefit: "Open a FLAC download, an old MP3 or a lossless CD rip directly. All 12 formats are built in on Mac.",
        details: [
          "FLAC, ALAC (Apple Lossless), MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack and APE decode in the app without a separate FFmpeg installation.",
          "DSF and DFF can carry DSD audio. For DSD64 or DSD128 output over DoP v1.1, the converter must accept a 176.4 or 352.8 kHz carrier respectively.",
        ],
        guide: { href: "/guides/dsd-dop-mac", label: "Check your setup for DSD playback" },
      },
      {
        id: "audio-engine", title: "Let an external converter follow each song",
        benefit: "Your Mac’s speakers work as usual. If you use a USB audio converter, SonoKeep can switch its settings to match the recording.",
        details: [
          "A digital-to-analog converter (DAC) turns digital samples into sound. Exclusive Hog Mode requests sole use of a compatible output through CoreAudio HAL, keeping system sounds out of that device.",
          "Up to 384 kHz PCM and DSD128 DoP on supported hardware. For bit-perfect PCM, use a matching sample rate, integer output and no volume or sound processing. Check the live Signal Path for resampling or changes to the samples.",
        ],
        guide: { href: "/guides/bit-perfect-mac", label: "Verify bit-perfect output" },
      },
      {
        id: "headphones", title: "Tame harsh treble or bring out the bass",
        benefit: "Adjust the sound for your headphones and even out the volume between albums. Switch the adjustments off to hear the original.",
        details: [
          "Use the 10-band graphic or parametric equalizer (EQ), import AutoEQ headphone profiles and try Bauer crossfeed. ReplayGain 2.0 uses album or track gain with a soft-knee limiter.",
          "Equalization and gain changes alter the digital samples. Switch them off when checking for bit-perfect playback.",
        ],
      },
      {
        id: "spectral-integrity", title: "Look inside a recording",
        benefit: "A file marked high resolution can still come from a compressed copy. A picture of the frequencies can give you clues.",
        details: [
          "Open the spectrogram with ⇧⌘Y. A sudden high-frequency cutoff can suggest an earlier lossy conversion or upsampling. Mastering choices can produce similar patterns, so use this as evidence alongside rip logs and source information.",
          "Choose 2048, 4096 or 8192 samples for the FFT window, linear or logarithmic frequency scales, and a channel. Hover for frequency and dB readings or export the image as a PNG.",
        ],
      },
    ],
  },
  {
    id: "playback", name: "Daily listening",
    items: [
      {
        id: "sonic-radio", title: "Start a station from one song",
        benefit: "Pick a track and let SonoKeep find related music you already own, including old favorites you haven’t played in years.",
        details: [
          "Metadata Radio uses genre, era, artist, composer and ratings. With at least 10,000 analyzed tracks and an analyzed starting song, Sonic Radio can compare 24 audio characteristics locally.",
          "Choose Familiar, Balanced or Discover to adjust how far the station wanders from your starting track.",
        ],
      },
      {
        id: "repeat", title: "Replay the solo or fall asleep to a record",
        benefit: "Repeat a few seconds, resume a long concert or ask the player to stop at the end of the album.",
        details: [
          "Seek in the waveform, set start and end markers for a sample-accurate A-B loop, or set a timed sleep timer. Gapless buffering keeps adjacent tracks together on continuous recordings.",
        ],
      },
      {
        id: "insights", title: "See what you actually listened to",
        benefit: "Look back at your most played albums, artists and listening days. The history stays on your Mac.",
        details: [
          "Year in Review uses local play history to build calendars and exportable PNG cards. Collection Insights groups tracks by format, sample rate, bit depth, dynamic range, spectral status and storage. Select a bar to open the matching tracks.",
        ],
      },
      {
        id: "portable-sync", title: "Fill a car USB drive or a portable player",
        benefit: "Choose the music you want to take. Make smaller copies for a card or drive while keeping the originals on your Mac.",
        details: [
          "Portable Sync handles mounted music players, SD cards, USB drives and Rockbox iPods. Choose AAC at 256 or 320 kbps or 16-bit, 44.1 kHz ALAC. Export FAT32-safe names, cover.jpg and relative .m3u8 playlists.",
          "A .sonokeep-sync-manifest.json file tracks previous copies so unchanged files can be skipped. For iPhone and iPad (iOS/iPadOS 17.0+), Direct Wi-Fi Sync uses the open SKS2 protocol with up to 512 GB custom limits and bidirectional play counts. You can also export a playlist as a portable Digital Mixtape with cover art and liner notes.",
        ],
      },
    ],
  },
  ...STUDIO,
];

export const GUIDES = [
  ["/guides/bit-perfect-mac", "How to check for bit-perfect audio"],
  ["/guides/hog-mode-explained", "When to use Exclusive Hog Mode"],
  ["/guides/dsd-dop-mac", "DSD64 and DSD128 over DoP"],
  ["/guides/musicbee-alternatives-mac", "Switching from MusicBee to Mac"],
  ["/guides/sonokeep-vs-swinsian-doppler-colibri", "Swinsian, Doppler and Colibri compared"],
  ["/changelog", "What’s new in the source build"],
] as const;
