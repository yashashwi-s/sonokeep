import type { Feature } from "./features";

function item(id: string, title: string, benefit: string, details: string[], image?: string): Feature {
  return { id, title, benefit, details, image };
}

export const STUDIO = [
  { id: "collecting", name: "Collecting", items: [
    item("record-rack", "Pick a record by its spine", "Flip through Record Rack, turn a sleeve over for the credits or browse by the color you remember.", [
      "Chromatic Archive sorts artwork by color. Collapse multiple editions in the album grid, then open Archive Editions to catalog a pressing or read its Reverse Sleeve.",
      "Import a Discogs collection CSV to bring your physical shelf into the catalog. Keep a private note on each album and export your notes as Markdown."
    ], "rack"),
    item("sound-map", "Draw your next playlist", "Start in a quiet corner of Sound Map and draw a path toward something brighter and faster.", [
      "Sound Map places analyzed tracks by acoustic properties such as brightness and energy. Pin stops, reverse the route or reshape it before saving a playlist."
    ], "map"),
    item("session-lines", "Follow a musician across albums", "Find the other records in your collection that share a drummer, producer or label.", [
      "Session Lines builds a transit-style map from the credits in your library. Rich artist pages and the Home hub give you another way back into a discography."
    ], "lines"),
    item("queue-flow", "Arrange a queue by musical key", "Smooth the change between two songs, then undo the new order if you prefer the original.", [
      "Harmonic Flow analyzes Camelot keys and arranges the queue around compatible transitions. Undo and redo let you compare sequences."
    ], "flow"),
    item("stages-detail", "Turn Now Playing into a tape deck", "Choose Open Reel, Cassette Deck, vinyl or the SK-07 jog disc. Try the first minute with the built-in offline listening flight.", [
      "Drag the machined disc to scrub. Switch to Libretto for word-by-word Enhanced LRC lyrics. Living Lookbook, five artwork frames and eight archival inks change the presentation.",
      "Choose a 300 ms ballistic VU meter or sample peaks. Faces include Nagra Silver, Phosphor Scope and Sapphire Glass."
    ], "reel"),
  ] },
  { id: "reference", name: "Listening lab", items: [
    item("reference-lab", "See how wide the stereo mix is", "Watch the two channels move together and see where frequencies build up over time.", [
      "Reference Lab combines a 45° mid/side goniometer, Pearson phase correlation and a real-time waterfall spectrogram. The crossfeed plot shows how much of each channel reaches the opposite ear.",
      "Read momentary, short-term and integrated LUFS, loudness range and 4× oversampled true peak using ITU-R BS.1770-4 and EBU R128 metering."
    ], "meters"),
    item("hold-bench", "Freeze a moment in the recording", "Pause the scope and spectrum together to examine the same instant. Listen to the difference made by crossfeed.", [
      "Hold Bench freezes synchronized oscilloscope and FFT frames. Audition the left-minus-right difference signal, or use the Spectral Scrub Loupe to inspect a short passage."
    ], "scope"),
    item("mastering", "Tune a pair of headphones", "Drag a point on the EQ curve to soften a sharp peak, or adjust bass, treble and tilt with the Tone Console.", [
      "Mastering EQ includes notch, band-pass and all-pass filters, interactive response plots and EqualizerAPO text import and export. Save resonance pins with Ear-Match Sweep Bench.",
      "The sweep is limited to -24 dBFS. Start with low hardware volume. Digital signal level alone cannot tell you how loud your headphones are."
    ], "eq"),
    item("night", "Listen late without losing the bass", "Night Contour adjusts the balance at lower volumes. Check for clipping and reduce the level before processing.", [
      "The contour follows ISO 226:2023. Fine digital trim is adjustable per DAC in 0.1 dB steps. The clipping panel can lower upstream gain without changing the EQ curve.",
      "Hearing Dose estimates exposure using NIOSH and WHO guidance. Results depend on calibration and playback equipment."
    ]),
    item("edition-compare", "Original or remaster?", "Switch between two editions at matched loudness so the louder one has less of an advantage.", [
      "Edition Compare aligns recordings with sub-sample precision, compensates for speed drift and computes BS.1770-4 loudness, crest factor, amplitude histograms and third-octave differences.",
      "Mastering Atlas plots dynamics by release year. Pressing Forensics compares decoded multichannel PCM bit for bit. The Vault Integrity Ledger uses SHA-256 checksums to flag changes to archived files."
    ], "compare"),
    item("rehearsal", "Practice the hard part", "Mark a tricky bar, give it a name and bring it up to speed one pass at a time.", [
      "Gatefold combines named practice loops, fine loop handles, tuning correction and progressive speed training. Track Marginalia links a timestamp to a page in the PDF booklet. Reopen the note in Annotated Folio to jump back."
    ], "rehearsal"),
  ] },
  { id: "workflow", name: "Mac shortcuts", items: [
    item("desktop", "Play something without importing it", "Option-drop a file for a quick listen, preview it with Needle Drop or press ⌥⌘R for a random album.", [
      "QuickPeek shows track details. Use ⇧⌘C to copy track info with one of three presets. Follow the playing song with the cursor or have playback follow the selection.",
      "Stop at a chosen track or after the album, fade out over three seconds, skip tracks rated one star or less in shuffle and prevent idle sleep during playback. Adjust lyrics in 100 ms steps."
    ]),
    item("automation", "Find the tracks you keep skipping", "Combine filters, exclude a match with NOT or save the search as a Smart Playlist.", [
      "Try added:<7d, played:never, skipped:>0 or cue:yes. Nest Smart Playlists with cycle checks. AppleScript can address individual tracks by unique ID through SonoKeep.sdef.",
      "Tag Workbench supports conditional path blocks in square brackets and writes MP4, Ogg, Opus and APEv2 tags. File Organizer keeps companion files together. Batch conversion limits parallel jobs."
    ]),
    item("room-display", "Put the cover on your TV", "Pair a browser on your local network to show what’s playing without handing over playback controls.", [
      "Enable the living-room display on Mac and scan the QR code. The browser uses a dedicated read-only token. On iPad, a separate external display scene supports up to 4K output on compatible hardware."
    ]),
  ] },
  { id: "devices", name: "Sync & mobile", items: [
    item("direct-sync", "Bring a collection on a trip", "Plan what fits with Travel Vault. Copy originals or smaller versions from Mac to iPhone and iPad over local Wi-Fi.", [
      "SKS2 transfers music and library changes. SKS3 syncs companion data including notes, editions, bookmarks, practice loops, saved queues, hearing dose and play history between paired devices.",
      "SKS3 uses peer-bound TLS 1.2 PSK sessions, channel binding and pages under 4 MiB in both directions. Updated records, deletions and linked items merge when devices reconnect."
    ]),
    item("mobile-library", "Pick up where you left off on iPhone", "Reopen a paused session, undo a queue change or restore the mini-player after swiping it away.", [
      "Reorder tabs and Home shelves, set song swipe actions and filter search results before the result limit. Import Receipts track shared files including DSD and let you retry without duplicating tracks.",
      "Browse by composer, work, recording and movement. Explore Focus Browser, Smart Playlists, Bookmarks Hub, Discover Lab, Listening Insights and Year in Review. Read PDF booklets and opt into scrobbling if you like.",
      "With OpenSubsonic, pin albums for offline use separately from the rolling cache. Choose different transcoding profiles for cellular and Wi-Fi. Skip silence, adjust the pause fade from 12 to 500 ms or set a sleep timer by song count, album or queue."
    ]),
    item("mobile-lab", "Carry the listening lab in your pocket", "Inspect the waveform, compare pressings and keep separate EQ settings for each output.", [
      "Mobile includes spectral waveforms, Mastering EQ with upstream headroom, Night Contour, Hearing Dose, DAC trim, Ear-Match, Pressing Forensics and Hold Bench. View VU meters, stereo phase or the waterfall.",
      "Sound Map, Session Lines, Record Rack, Chromatic Archive, Open Reel, SK-07, Reverse Sleeve and Libretto travel with you. Follow a score in Annotated Folio and set loops with haptic feedback on supported devices."
    ]),
    item("studio-link", "Control the Mac from your iPad", "Use Studio Link to see live meters, switch audio outputs, change the EQ or hand off the queue from the sofa.", [
      "Studio Link sends meter updates at up to 30 Hz over a paired TLS 1.2 PSK connection. Control transport, volume and Mac HAL output, with queue handoff in both directions.",
      "The iPad Practice Workstation docks a PDF booklet beside playback. Use multiple windows, drag and drop, Apple Pencil hover and Pencil Pro squeeze where supported. Some system features require newer hardware or iPadOS."
    ]),
    item("system-controls", "Play from the car or Lock Screen", "Browse folders in CarPlay, see the current track in the Dynamic Island or turn an idle phone into a StandBy display.", [
      "CarPlay includes alphabetical, folder, genre and composer browsing, bookmarks and playback rate. Interactive widgets, Live Activities and Shortcuts extend playback beyond the app. Control Center controls require iOS 18 or later. Availability depends on hardware and system version.",
      "The app includes seven localizations. The iPhone and iPad source builds require iOS 17 or iPadOS 17 or later."
    ]),
  ] },
];
