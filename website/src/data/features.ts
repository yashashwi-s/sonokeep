import { LAUNCH, say } from "@/lib/seo";
import { STUDIO } from "./studio";

export interface Feature {
  id: string;
  title: string;
  benefit: string;
  details: string[];
  // Not in the Mac App Store version yet.
  upcoming?: boolean;
  image?: string;
  guide?: { label: string; href: string };
}

export const FEATURES: { id: string; name: string; items: Feature[] }[] = [
  {
    id: "collection", name: "Your library",
    items: [
      {
        id: "library-import", title: "Bring your playlists and ratings",
        benefit: "Point SonoKeep at your music folders, then import your history from your old player.",
        details: [
          "Import from Apple Music, MusicBee, foobar2000 or Swinsian 3. Playlists, ratings, play counts and dates added depend on what the source can export. You’ll need local audio files for the songs.",
          "From foobar2000, bring M3U8 or XSPF playlists and foo_playcount data. You see a preview before you apply it.",
          say(`Coming ${LAUNCH}: start listening while the scan runs, import foobar2000’s own .fpl playlists, and match exported CSV, TXT, M3U or M3U8 playlists against songs you already own.`, "Start listening while the scan runs, import foobar2000’s own .fpl playlists, and match exported CSV, TXT, M3U or M3U8 playlists against songs you already own."),
        ],
        guide: { href: "/guides/move-music-library-to-mac", label: "Move your library step by step" },
      },
      {
        id: "browse", title: "Find a song when you forget its name",
        benefit: "Start with the genre, narrow it to an artist and pick the album. Or browse the same folders you use in Finder.",
        details: [
          "Press ⇧⌘B for the Column Browser. Filter by Genre, Composer, Album Artist, Album or Year. Pick an entry and the next columns show only what fits. Start typing to find a name in a long column. Open another tab with ⌘T.",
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
          "Switch between the four built-in layouts with ⌃⌘1 through ⌃⌘4, or save your own. Pick a theme: Paper, Graphite, Studio or Studio Mono. Adjust text across four sizes with ⌘= and ⌘-, or open a digital booklet with ⌥⌘B.",
          say(`Coming ${LAUNCH}: reorder or hide sidebar items, set Compact, Standard or Comfortable row spacing, choose what sits on the right, pick an accent color and search Settings with ⌘F. Private album notes can be exported as Markdown.`, "Reorder or hide sidebar items, set Compact, Standard or Comfortable row spacing, choose what sits on the right, pick an accent color and search Settings with ⌘F. Private album notes can be exported as Markdown."),
        ],
      },
    ],
  },
  {
    id: "file-care", name: "File safety",
    items: [
      {
        id: "tag-workbench", title: "Fix a typo without changing the recording",
        benefit: "Correct titles, reunite albums split across artist names or fill in missing covers. " + say("By default, tag changes live in SonoKeep. To add covers, turn on Safe Tag Writing.", "By default, the changes live in SonoKeep.") + "",
        details: [
          "Tags are the names, credits and other details stored with a track. Open the Inspector with ⌥⌘I or preview a batch edit in Tag Workbench. Library edits leave the files alone.",
          "Opt into Safe Tag Writing to change the files themselves. SonoKeep saves a .sktagbak snapshot before each write so you can roll it back. Back up your music separately too.",
        ],
      },
      {
        id: "inbox", title: "File a new download in the right place",
        benefit: "Drop a Bandcamp or Qobuz ZIP into a watched folder. See where every song will go before you move anything.",
        details: [
          "New Music Inbox stages archives and folders. Build destination paths with rules such as {albumartist}/{year} - {album}/{disc}{track:02} {title}. Review the paths, turn on Safe Tag Writing in Settings and approve the move.",
          "Undo a move with ⌘Z or the Undo button.",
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
          "DSF and DFF can carry DSD audio. For DSD64 or DSD128 output over DoP v1.1, the converter must accept a 176.4 or 352.8 kHz carrier respectively. Turn on Exclusive / Hog Mode and DSD over PCM in Settings ▸ Audio. The equalizer, ReplayGain and SonoKeep’s volume have no effect while DoP is active.",
        ],
        guide: { href: "/guides/dsd-dop-mac", label: "Check your setup for DSD playback" },
      },
      {
        id: "audio-engine", title: "Let an external converter follow each song",
        benefit: "Your Mac’s speakers work as usual. If you use a USB audio converter, SonoKeep can switch its settings to match the recording.",
        details: [
          "A digital-to-analog converter (DAC) turns digital samples into sound. Exclusive Hog Mode requests sole use of a compatible output through CoreAudio HAL, keeping system sounds out of that device.",
          "Up to 384 kHz PCM and DSD128 DoP on supported hardware. For bit-perfect playback, turn on Bit-Perfect Mode and Exclusive / Hog Mode, set ReplayGain to Off in Settings ▸ Audio (it starts on Auto), leave the equalizer, headphone profile and crossfeed off and keep the volume at 100%. The Signal Path shows whether anything still changes the samples.",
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
        guide: { href: "/guides/check-lossless-audio-mac", label: "Check whether a FLAC is really lossless" },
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
        benefit: "Choose playlists or take your whole library. Make smaller copies for a card or drive while keeping the originals on your Mac.",
        details: [
          "Portable Sync handles mounted music players, SD cards, USB drives and Rockbox iPods. Choose AAC at 256 or 320 kbps or 16-bit, 44.1 kHz ALAC. Export FAT32-safe names, cover.jpg and relative .m3u8 playlists.",
          "A .sonokeep-sync-manifest.json file tracks previous copies so unchanged files can be skipped.",
          say(`Coming ${LAUNCH}: Direct Wi-Fi Sync with iPhone and iPad over the open SKS2 protocol, and Digital Mixtape, which exports a playlist as a folder with cover art and liner notes.`, "Direct Wi-Fi Sync with iPhone and iPad over the open SKS2 protocol, and Digital Mixtape, which exports a playlist as a folder with cover art and liner notes."),
        ],
        guide: { href: "/guides/copy-music-to-sd-card-usb-mac", label: "Copy music to an SD card or USB drive" },
      },
    ],
  },
  ...STUDIO,
];

// Listed on /guides and at the end of the features page.
export const GUIDES = [
  ["/guides/play-flac-on-mac", "How to play FLAC files on a Mac", "Why the Music app refuses them, what already works in the Finder, and how to keep a FLAC library without converting."],
  ["/guides/move-music-library-to-mac", "Move your playlists and ratings", "Export from Apple Music, MusicBee, foobar2000 or Swinsian and see a preview before anything reaches your new library."],
  ["/guides/leave-sonokeep", "How to leave SonoKeep", "Take your playlists, ratings and play counts to another player. No account to close, nothing to cancel."],
  ["/guides/check-lossless-audio-mac", "Is this FLAC really lossless?", "Read a spectrogram, know what a cutoff at 16 or 20 kHz means, and when not to trust it."],
  ["/guides/copy-music-to-sd-card-usb-mac", "Copy music to an SD card or USB drive", "Playlists that still work in the car, names that FAT32 accepts and smaller copies for a small card."],
  ["/guides/musicbee-alternatives-mac", "MusicBee alternatives for Mac", "Bring your playlists and ratings from Windows, and see eight Mac players side by side."],
  ["/guides/sonokeep-vs-swinsian-doppler-colibri", "Swinsian, Doppler and Colibri compared", "Library, tags, new downloads, DAC output and price next to SonoKeep."],
  ["/guides/bit-perfect-mac", "Set up bit-perfect audio", "How to stop macOS from resampling your music, and how to check it on the DAC’s own display."],
  ["/guides/hog-mode-explained", "What Hog Mode does", "One app gets the DAC to itself. When that helps and when to leave it off."],
  ["/guides/dsd-dop-mac", "Play DSD files on a Mac", "DSF, DFF and DoP, and which carrier rate your DAC needs."],
] as const;
