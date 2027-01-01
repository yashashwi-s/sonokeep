import { say } from "@/lib/seo";
import { DEVICES, DEVICES_DETAIL, PORTABLE, PORTABLE_DETAIL, STREAMING_DETAIL } from "./launch";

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
  { id: "foobar", name: "foobar2000 Mac", groups: ["libraries"] },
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
  id: string;
  question: string;
  explanation: string;
  // Short name for the table with all players.
  capability: string;
  // An empty text means that nothing was found on the maker's own pages. It is shown as a dash.
  values: Record<PlayerId, string>;
}

// In the order that matters to somebody with their own music files.
export const COMPARE_ROWS = [
  {
    id: "flac",
    question: "Can I play all my files without converting them?",
    explanation: "SonoKeep plays MP3, AAC, ALAC (Apple Lossless), FLAC, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, DSF and DFF. All twelve are built in on the Mac. It plays the file you have, so no quality is lost in a conversion. WMA files don’t play, and neither do songs with copy protection, such as downloads from a subscription and some early iTunes purchases.",
    capability: "Formats",
    values: {
      sonokeep: "Yes. MP3, AAC, ALAC, FLAC, Ogg, Opus, WavPack, APE and DSD.",
      "apple-music": "No FLAC import. Apple Lossless works.",
      swinsian: "Yes. FLAC, Ogg, Opus, WavPack and APE.",
      fidelia: "FLAC, ALAC, MP3, AAC, WAV, AIFF, Ogg, Opus, DSD",
      pine: "Yes. FLAC, Ogg, Opus, WavPack, APE and WMA.",
      roon: "FLAC, ALAC, MP3, AAC, WAV, AIFF, Ogg and DSD",
      audirvana: "FLAC, ALAC, MP3, AAC, WAV, AIFF, APE, WavPack, DSD",
      foobar: "Yes. FLAC, Ogg, Opus, WavPack and APE.",
      musicbee: "Yes. FLAC, Ogg, Opus, WavPack and APE.",
      doppler: "FLAC, ALAC, WAV, AIFF, MP3 and AAC",
      colibri: "Yes. FLAC, Ogg, Opus, WavPack and APE.",
      "melody-haven": "FLAC, WavPack and APE, also inside ZIP and RAR",
      petrichor: "Yes. More than 40 file types.",
      tonal: "Any lossless format, repacked as .tonal",
      vespertine: "Yes, with surround and disc images",
      trove: "Yes. FLAC, Ogg, Opus, WavPack, APE and WMA.",
      "sonora-hifi": "FLAC, ALAC, MP3, AAC, WAV, AIFF, Ogg and DSD",
    },
  },
  {
    id: "edits",
    question: "What happens to my files when I fix a title?",
    explanation: `SonoKeep reads your music where it is, on your Mac, an external drive or a NAS. Your corrections are kept in its own library. If you turn on Safe Tag Writing, the edits you make from then on also go into the files. SonoKeep saves a .sktagbak backup of the old tags before each one and keeps up to 50 of them, so you can go back.${say(" Version 1.0 can remove lyrics stored inside a file when it writes to it, so wait for version 1.1 if yours have any.", "")} Edits to single tracks of a CUE sheet always stay in the library. Keep a separate backup of your music as well.`,
    capability: "Editing and your files",
    values: {
      sonokeep: "Files stay as they are unless you ask. Old tags are backed up.",
      "apple-music": "Can update tags in local files",
      swinsian: "Writes to the file. Can be turned off.",
      fidelia: "Writes to its library and to the file",
      pine: "Edits tags and covers. Backup not stated.",
      roon: "Edits stay in Roon. Files are not changed.",
      audirvana: "Writes to the file",
      foobar: "Writes to the file",
      musicbee: "Writes to the file",
      doppler: "Edits stay in Doppler. Files are not changed.",
      colibri: "No tag editor",
      "melody-haven": "",
      petrichor: "No tag editor, files are only read",
      tonal: "Repacks music into .tonal files",
      vespertine: "Tag editor with backup and revert",
      trove: "Edits stay in Trove. Pro can write to the file.",
      "sonora-hifi": "Tag editor with backup and restore",
    },
  },
  {
    id: "migration",
    question: "Can I bring my playlists and ratings?",
    explanation: "SonoKeep imports playlists, ratings, play counts and dates added from Apple Music, MusicBee, foobar2000 and Swinsian 3. They are matched to the music files you own, so songs from a streaming subscription stay with the subscription. You see a preview before you apply the import.",
    capability: "Moving in",
    values: {
      sonokeep: "Yes, from Apple Music, MusicBee, foobar2000 and Swinsian 3.",
      "apple-music": "iTunes and Music playlists (XML)",
      swinsian: "iTunes and Music, with play counts",
      fidelia: "Syncs with the Music app",
      pine: "",
      roon: "iTunes playlists (XML) and M3U",
      audirvana: "M3U playlists. Music app sync on Mac.",
      foobar: "",
      musicbee: "iTunes and Windows Media Player",
      doppler: "Apple Music songs, playlists and play counts",
      colibri: "",
      "melody-haven": "",
      petrichor: "M3U playlists",
      tonal: "",
      vespertine: "Apple Music playlists and play counts, M3U",
      trove: "M3U playlists, without ratings",
      "sonora-hifi": "M3U playlists and spreadsheets",
    },
  },
  {
    id: "inbox",
    question: "Can it put new downloads in the right folder?",
    explanation: "SonoKeep watches a folder you choose and unpacks a ZIP download, for example from Bandcamp or Qobuz, with one click. You set the rule for folder and file names, check the result and approve the move. To allow moves, turn on Safe Tag Writing in Settings. ⌘Z undoes a move in the same session.",
    capability: "New downloads",
    values: {
      sonokeep: "Yes. You can check every new path before anything moves.",
      "apple-music": "Auto-import folder",
      swinsian: "Watches folders",
      fidelia: "Watches library folders",
      pine: "",
      roon: "Watches folders",
      audirvana: "Updates chosen folders at each start",
      foobar: "Watches folders",
      musicbee: "Yes, with an inbox and auto-organize",
      doppler: "Adds new files from its Media Folder",
      colibri: "No",
      "melody-haven": "",
      petrichor: "Watches folders, never moves files",
      tonal: "",
      vespertine: "Watches folders. Can copy music into its own folder.",
      trove: "",
      "sonora-hifi": "Watches folders. Filing not stated.",
    },
  },
  {
    id: "cost",
    question: "What does it cost?",
    explanation: "SonoKeep is free on the Mac App Store, and its source code is public. Prices of the other players vary by region.",
    capability: "Price",
    values: {
      sonokeep: "Free. No account, no subscription.",
      "apple-music": "Free for local music. Streaming costs extra.",
      swinsian: "$34.95 once",
      fidelia: "Trial, then $99.99 once",
      pine: "Free",
      roon: "Subscription, or a lifetime license",
      audirvana: "Subscription (Studio) or one payment (Origin)",
      foobar: "Free",
      musicbee: "Free",
      doppler: "$30 once for Mac. iOS app sold separately.",
      colibri: "$19.99 once",
      "melody-haven": "$6.99 once (US store)",
      petrichor: "Free, donations welcome",
      tonal: "Free to try. $99.99 for unlimited discs.",
      vespertine: "Free, open source",
      trove: "Free core. Pro costs $9.99 once.",
      "sonora-hifi": "€7.99 a month, €59.99 a year or €249 once, plus VAT",
    },
  },
  {
    id: "duplicates",
    question: "I have this album twice. Which copy do I keep?",
    explanation: "SonoKeep compares format, bit depth, sample rate, tags and artwork, song by song. Once you have measured the dynamic range and run the integrity check, it uses those results too, so a CD rip that passes ranks above an upsampled 24-bit copy. It recommends one and you decide.",
    capability: "Duplicates",
    values: {
      sonokeep: "It ranks the copies by quality and tells you why.",
      "apple-music": "Finds duplicates. You compare them yourself.",
      swinsian: "Finds duplicates by rules you set",
      fidelia: "Ranks the copies and shows the best one",
      pine: "",
      roon: "Shows the best-quality version first",
      audirvana: "",
      foobar: "",
      musicbee: "Has a duplicates tool",
      doppler: "",
      colibri: "",
      "melody-haven": "",
      petrichor: "Can hide duplicates",
      tonal: "",
      vespertine: "Lists matching versions once",
      trove: "",
      "sonora-hifi": "Lists duplicates",
    },
  },
  {
    id: "analysis",
    question: "Is my hi-res file really hi-res?",
    explanation: "You start the check yourself, for one song or for the whole library. A spectrogram is a picture of the frequencies in a recording. A sharp cutoff can mean the file was made from an MP3 or upsampled from a lower rate. Some masters look similar, so take the result as a clue and check the rip log or the shop where you bought it. SonoKeep also reads EAC and XLD rip logs.",
    capability: "Hi-res check",
    values: {
      sonokeep: "It shows the spectrum and flags files worth a second look.",
      "apple-music": "",
      swinsian: "",
      fidelia: "",
      pine: "Shows waveform and spectrum",
      roon: "Shows dynamic range and waveform",
      audirvana: "Yes, while playing, up to 192 kHz",
      foobar: "Live spectrum display",
      musicbee: "",
      doppler: "",
      colibri: "",
      "melody-haven": "",
      petrichor: "",
      tonal: "",
      vespertine: "Yes. Flags lossy origin and upsampling.",
      trove: "",
      "sonora-hifi": "",
    },
  },
  {
    id: "scale",
    question: "Will it cope with a really big collection?",
    explanation: "We tested a catalog of 500,000 tracks on an Apple M2 with 8 GB of memory. 95 of 100 broad searches took no more than 2.28 milliseconds. For the other players, the table shows what their makers say.",
    capability: "Library size",
    values: {
      sonokeep: "Yes. Tested with 500,000 tracks on an 8 GB Mac.",
      "apple-music": "",
      swinsian: "Made for large libraries, no number given",
      fidelia: "Tested by its maker with 100,000 tracks",
      pine: "",
      roon: "100,000 tracks and more, by hardware",
      audirvana: "No size limit, says its maker (Origin)",
      foobar: "",
      musicbee: "",
      doppler: "",
      colibri: "",
      "melody-haven": "",
      petrichor: "Made for large libraries, no limit given",
      tonal: "20 discs free, more with the paid unlock",
      vespertine: "",
      trove: "",
      "sonora-hifi": "",
    },
  },
  {
    id: "browser",
    question: "How do I find one album among thousands?",
    explanation: "Each choice in the Column Browser shortens the next column, and you can type in a column to narrow it. The columns show genre, composer, album artist, album or year. You can also browse the same folders you see in Finder. Press ⇧⌘B to open it.",
    capability: "Browsing",
    values: {
      sonokeep: "Search, or narrow by genre, artist, album or year.",
      "apple-music": "Column browser, up to five categories",
      swinsian: "Column browser",
      fidelia: "Library and filter views",
      pine: "Artists, albums, genres and smart lists",
      roon: "Focus filters",
      audirvana: "Filter bar",
      foobar: "Album list and facets, in a layout you arrange",
      musicbee: "Column browser you can adapt",
      doppler: "Album and artist grid or list",
      colibri: "Playlists, no library",
      "melody-haven": "Albums, artists, favorites and playlists",
      petrichor: "Folder and library views",
      tonal: "By artist, composer, conductor, genre or label",
      vespertine: "Albums, artists, songs and genres, with filters",
      trove: "Songs, albums, artists, composers, genres, folders",
      "sonora-hifi": "Album grid and song list",
    },
  },
  {
    id: "classical",
    question: "Do the movements of a symphony stay together?",
    explanation: "The Classical view groups recordings by composer, work and movement, using the tags in your files, which you can correct in SonoKeep. CUE sheets work too, so a whole disc saved as one file still shows its separate tracks.",
    capability: "Classical",
    values: {
      sonokeep: "Yes. Browse by composer, work and recording.",
      "apple-music": "Work and movement tags",
      swinsian: "Tag columns",
      fidelia: "Work tags. Shuffle keeps movements together.",
      pine: "",
      roon: "Yes, with detailed classical credits",
      audirvana: "",
      foobar: "With formatting you write yourself",
      musicbee: "With columns you set up",
      doppler: "",
      colibri: "",
      "melody-haven": "",
      petrichor: "Composer list. Works not stated.",
      tonal: "Yes, with a web editor for credits",
      vespertine: "",
      trove: "Composer list. Works not stated.",
      "sonora-hifi": "Linked credits. Works not stated.",
    },
  },
  {
    id: "looks",
    question: "Can I set it up the way I like it?",
    explanation: "Switch between the four layouts with ⌃⌘1 to ⌃⌘4, or save one of your own. The themes are Paper, Graphite, Studio and Studio Mono. Text comes in four sizes, and you choose the columns of a song list.",
    capability: "Layouts and themes",
    values: {
      sonokeep: "Yes. Four layouts, four themes and four text sizes.",
      "apple-music": "Choice of columns, and a MiniPlayer",
      swinsian: "Panels can be hidden",
      fidelia: "Light or dark, five player sizes",
      pine: "Yes. Colors, layouts and player designs.",
      roon: "Light or dark, adjustable text size",
      audirvana: "Light or dark, adjustable text size",
      foobar: "Layout editor and dark mode",
      musicbee: "Yes. Skins and layouts.",
      doppler: "",
      colibri: "Light, dark and custom color themes",
      "melody-haven": "",
      petrichor: "Light or dark",
      tonal: "",
      vespertine: "Albums as a grid, CD cases or a record crate",
      trove: "Accent colors in a paid tier",
      "sonora-hifi": "VU meters and a hi-fi tower window",
    },
  },
  {
    id: "offline",
    question: "Does it work without the internet?",
    explanation: "SonoKeep needs no connection and no sign-in to play your files. Lyrics, cover and tag lookups and scrobbling do use the internet, and they stay off until you use them.",
    capability: "Offline and account",
    values: {
      sonokeep: "Yes. Your music plays offline, with no sign-in.",
      "apple-music": "Yes for local files. Streaming needs an account.",
      swinsian: "Yes, with a license file",
      fidelia: "Yes",
      pine: "Yes",
      roon: "Account, with an online check",
      audirvana: "Account needed",
      foobar: "Yes",
      musicbee: "Yes",
      doppler: "Yes, with a license key",
      colibri: "Yes",
      "melody-haven": "Yes",
      petrichor: "Yes",
      tonal: "Plays offline. Adding music needs its service.",
      vespertine: "Yes. No account for your own files.",
      trove: "Yes, no account",
      "sonora-hifi": "Yes, with a license check each month",
    },
  },
  {
    id: "rates",
    question: "Does my DAC get each song at its own sample rate?",
    explanation: "A DAC turns the digital file into sound. SonoKeep switches the DAC to the rate of each song, for example from 44.1 to 96 kHz. In Exclusive Mode, also called Hog Mode, only SonoKeep can use the DAC. The DAC and its driver have to support this. For bit-perfect playback you need Exclusive Mode and integer output, with volume changes, equalizer, crossfeed and ReplayGain off.",
    capability: "DAC output",
    values: {
      sonokeep: "Yes, up to 384 kHz. System sounds can be kept out.",
      "apple-music": "Plays lossless. Automatic switching not stated.",
      swinsian: "Yes, with hog mode",
      fidelia: "Yes, with hog mode",
      pine: "Yes, with exclusive mode",
      roon: "Yes, with exclusive mode",
      audirvana: "Yes, with exclusive access",
      foobar: "Exclusive mode. Rate switching not stated.",
      musicbee: "Yes, in exclusive mode",
      doppler: "",
      colibri: "Yes, with hog mode",
      "melody-haven": "",
      petrichor: "",
      tonal: "Yes, with bit-perfect output",
      vespertine: "Yes, up to 768 kHz, with exclusive mode",
      trove: "Exclusive mode. Rate switching not stated.",
      "sonora-hifi": "Yes, with exclusive mode",
    },
  },
  {
    id: "dsd",
    question: "Can I play my DSD albums?",
    explanation: "Your DSD albums play through any output, because SonoKeep converts them to PCM for it. If your DAC understands DoP (DSD over PCM), it can get the original DSD signal. Turn on Exclusive Mode and DSD over PCM for that. The DAC has to accept 176.4 kHz for DSD64 and 352.8 kHz for DSD128.",
    capability: "DSD",
    values: {
      sonokeep: "Yes, through any output. Up to DSD128 over DoP.",
      "apple-music": "No",
      swinsian: "Yes (DSF)",
      fidelia: "Yes, up to DSD512, with DoP",
      pine: "Yes, with SACD ISO and DoP",
      roon: "Yes, DoP and native",
      audirvana: "Yes, with SACD ISO, and DoP on the Mac",
      foobar: "",
      musicbee: "Yes (DSF)",
      doppler: "Not among its listed formats",
      colibri: "Yes, DSF and DFF, with DoP",
      "melody-haven": "Yes, with SACD ISO",
      petrichor: "Yes (DSF and DFF)",
      tonal: "Yes, with SACD ISO",
      vespertine: "Yes, up to DSD512, with SACD ISO",
      trove: "Yes, DSF and DFF, with DoP",
      "sonora-hifi": "Yes (DSF and DFF)",
    },
  },
  {
    id: "portable",
    question: "Can I take albums with me?",
    explanation: PORTABLE_DETAIL,
    capability: "On the go",
    values: {
      sonokeep: PORTABLE,
      "apple-music": "On Apple devices, by cable, Wi-Fi or Sync Library",
      swinsian: "On classic iPods, with conversion",
      fidelia: "With its iPhone app, sold separately",
      pine: "With its iOS remote, by download",
      roon: "With Roon ARC, also offline",
      audirvana: "Phone remote for control",
      foobar: "",
      musicbee: "On USB, Android and portable players",
      doppler: "On iPhone, with Doppler Transfer",
      colibri: "",
      "melody-haven": "With its iPhone and iPad app",
      petrichor: "",
      tonal: "",
      vespertine: "With its iPhone and iPad app",
      trove: "Pro sends songs to Apple Watch",
      "sonora-hifi": "With Sonora Connect (€6.99)",
    },
  },
  {
    id: "streaming",
    question: "Where does the music come from?",
    explanation: STREAMING_DETAIL,
    capability: "Streaming and other sources",
    values: {
      sonokeep: "Your own files, from your Mac, a drive or a NAS.",
      "apple-music": "Your files, and a catalog by subscription",
      swinsian: "Your files",
      fidelia: "Your files, radio, and Qobuz with an account",
      pine: "Your files and internet radio",
      roon: "Your files, radio, TIDAL, Qobuz and others",
      audirvana: "Your files. Studio adds streaming services.",
      foobar: "Your files and internet radio",
      musicbee: "Your files, podcasts and internet radio",
      doppler: "Your files",
      colibri: "Your files, online radio and network streams",
      "melody-haven": "Your files",
      petrichor: "Your files and internet radio",
      tonal: "Your files",
      vespertine: "Your files, and TIDAL in beta",
      trove: "Your files. Pro adds network and cloud drives.",
      "sonora-hifi": "Your files and network drives",
    },
  },
  {
    id: "platform",
    question: "Which devices does it run on?",
    explanation: DEVICES_DETAIL,
    capability: "Devices",
    values: {
      sonokeep: DEVICES,
      "apple-music": "Mac, iPhone, iPad, Windows and Android",
      swinsian: "macOS 10.13 or later",
      fidelia: "macOS 14 or later. iPhone app sold separately.",
      pine: "macOS 12 or later, with an iOS remote",
      roon: "Server for Mac, Windows and Linux, with phone apps",
      audirvana: "Mac, Windows and Linux",
      foobar: "macOS 11 or later",
      musicbee: "Windows only",
      doppler: "macOS 11 or later, iOS 26 or later",
      colibri: "macOS 10.13 or later",
      "melody-haven": "macOS 12 or later, iPhone and iPad",
      petrichor: "macOS 14 or later",
      tonal: "macOS 13.5 or later",
      vespertine: "macOS 14.4 or later, with an iPhone and iPad app",
      trove: "macOS 14, iOS 17 or later, iPad, Apple Watch",
      "sonora-hifi": "macOS 14, Apple silicon. iPhone and iPad app extra.",
    },
  },
] as const satisfies readonly CompareRow[];
export type RowId = typeof COMPARE_ROWS[number]["id"];

export const VENDOR_SOURCES: {
  id: RivalId;
  label: string;
  href: string;
  secondary?: { label: string; href: string }[];
}[] = [
  {
    id: "apple-music", label: "Apple Music", href: "https://www.apple.com/apple-music/",
    secondary: [
      { label: "Lossless audio", href: "https://support.apple.com/en-us/118295" },
      { label: "Duplicates", href: "https://support.apple.com/guide/music/find-duplicate-items-mus4a9a2d6f1/mac" },
      { label: "Importing playlists", href: "https://support.apple.com/en-ca/guide/music/mus27cd5060f/mac" },
    ],
  },
  {
    id: "swinsian", label: "Swinsian", href: "https://swinsian.com/",
    secondary: [
      { label: "FAQ", href: "https://swinsian.com/support/faq/" },
      { label: "Version 3", href: "https://swinsian.com/blog/2025/08/19/swinsian-3/" },
      { label: "Changelog", href: "https://swinsian.com/support/changelog/" },
    ],
  },
  {
    id: "fidelia", label: "Fidelia 2", href: "https://apps.apple.com/us/app/fidelia/id416135376?mt=12",
    secondary: [
      { label: "iPhone app", href: "https://apps.apple.com/us/app/fidelia-hi-res-music-player/id6789964929" },
      { label: "User guide", href: "https://www.audiofile-engineering.com/fidelia/download/FideliaUserGuide.pdf" },
    ],
  },
  {
    id: "pine", label: "Pine Player", href: "https://apps.apple.com/us/app/pine-player/id1112075769?mt=12",
    secondary: [
      { label: "Remote", href: "https://apps.apple.com/jp/app/pine-player-remote/id6477774094?l=en-US&platform=mac" },
    ],
  },
  {
    id: "doppler", label: "Doppler", href: "https://brushedtype.co/doppler/",
    secondary: [
      { label: "File types", href: "https://brushedtype.co/docs/doppler/supported-file-types/" },
      { label: "Editing", href: "https://brushedtype.co/docs/doppler/edit-info/" },
      { label: "Media Folder", href: "https://brushedtype.co/docs/doppler/media-folder-explainer/" },
      { label: "Importing", href: "https://brushedtype.co/blog/doppler-for-mac-2-1/" },
    ],
  },
  {
    id: "colibri", label: "Colibri", href: "https://colibri-lossless.com/",
    secondary: [
      { label: "Themes", href: "https://colibri-lossless.com/themes/" },
    ],
  },
  {
    id: "melody-haven", label: "Melody Haven", href: "https://apps.apple.com/app/id6754305219",
  },
  {
    id: "petrichor", label: "Petrichor", href: "https://github.com/kushalpandya/Petrichor",
    secondary: [
      { label: "Wiki", href: "https://github.com/kushalpandya/Petrichor/wiki" },
    ],
  },
  {
    id: "roon", label: "Roon", href: "https://roon.app/",
    secondary: [
      { label: "Roon Server", href: "https://roon.app/en/how-roon-works" },
      { label: "Your files", href: "https://roon.app/en/music/organization" },
      { label: "Versions of an album", href: "https://help.roonlabs.com/portal/en/kb/articles/faq-how-does-roon-handle-multiple-versions-of-the-same-album" },
      { label: "Library size", href: "https://roon.app/en/nucleus/one" },
      { label: "Playlists", href: "https://help.roonlabs.com/portal/en/kb/articles/importing-playlists" },
    ],
  },
  {
    id: "audirvana", label: "Audirvana", href: "https://audirvana.com/",
    secondary: [
      { label: "Studio", href: "https://audirvana.com/audirvana-studio/" },
      { label: "AudioScan", href: "https://help.audirvana.com/en/support/solutions/articles/202000051116-what-does-the-audioscan-results-mean-" },
      { label: "Playlists", href: "https://help.audirvana.com/en/support/solutions/articles/202000071440-how-to-export-and-import-a-playlist-" },
      { label: "Browser", href: "https://audirvana.com/intuitive-multisource-browser" },
    ],
  },
  {
    id: "foobar", label: "foobar2000 Mac", href: "https://www.foobar2000.org/mac",
    secondary: [
      { label: "Formats", href: "https://www.foobar2000.org/formats" },
      { label: "Mac changelog", href: "https://www.foobar2000.org/changelog-mac" },
    ],
  },
  {
    id: "musicbee", label: "MusicBee", href: "https://getmusicbee.com/",
    secondary: [
      { label: "Tools", href: "https://musicbee.fandom.com/wiki/Tools_Menu" },
    ],
  },
  {
    id: "vespertine", label: "Vespertine", href: "https://vespertineapp.com/",
    secondary: [
      { label: "GitHub", href: "https://github.com/vespertineapp/Vespertine" },
      { label: "TIDAL beta", href: "https://github.com/vespertineapp/Vespertine/releases/tag/v1.4.2" },
    ],
  },
  {
    id: "trove", label: "Trove", href: "https://www.troveplayer.com/",
    secondary: [
      { label: "App Store", href: "https://apps.apple.com/app/id6795033590" },
      { label: "Exclusive mode", href: "https://troveplayer.com/guides/exclusive-pcm-mac" },
      { label: "Importing", href: "https://troveplayer.com/blog/foobar2000-alternative-mac" },
    ],
  },
  {
    id: "tonal", label: "Tonal", href: "https://ton.al/",
    secondary: [
      { label: "App Store", href: "https://apps.apple.com/us/app/tonal/id6449281141" },
      { label: "FAQ", href: "https://ton.al/faqs" },
    ],
  },
  {
    id: "sonora-hifi", label: "Sonora HiFi", href: "https://sonora-hifi.com/",
    secondary: [
      { label: "English", href: "https://sonora-hifi.com/en/" },
    ],
  },
];

export type RivalId = Exclude<PlayerId, "sonokeep">;
export const RIVALS = COMPARE_PLAYERS.filter((p): p is ComparePlayer & { id: RivalId } => p.id !== "sonokeep");

export function comparisonPath(id: RivalId) {
  const slug = id === "foobar" ? "foobar2000-mac" : id === "pine" ? "pine-player" : id;
  return "/compare/sonokeep-vs-" + slug;
}
