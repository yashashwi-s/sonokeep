import type { Feature } from "./features";

// Everything here is in the source on GitHub and reaches the App Store with 1.1.
function item(id: string, title: string, benefit: string, details: string[], image?: string): Feature {
  return { id, title, benefit, details, image, upcoming: true };
}

export const STUDIO = [
  { id: "collecting", name: "Collecting", items: [
    item("record-rack", "Pick a record by its spine", "Flip through Record Rack, turn a sleeve over for the credits or browse by the color you remember.", [
      "Chromatic Archive sorts your covers by color. The album grid can show several editions as one album. Add the copy on your shelf in the Inspector, or read the credits on the Reverse Sleeve.",
      "Import a Discogs collection CSV to bring your physical shelf into the catalog. Keep a private note on each album and export your notes as Markdown."
    ], "rack"),
    item("sound-map", "Draw your next playlist", "Start in a quiet corner of Sound Map and draw a path toward something brighter and faster.", [
      "Sound Map places analyzed tracks by acoustic properties such as brightness and energy. Pin stops, reverse the route or reshape it before saving a playlist."
    ], "map"),
    item("session-lines", "Follow a musician across albums", "Find the other records in your collection that share a drummer, producer or label.", [
      "Session Lines builds a transit-style map from the credits in your library. Rich artist pages and the Home hub give you another way back into a discography."
    ], "lines"),
    item("queue-flow", "Arrange a queue by musical key", "Put songs next to each other whose keys fit, then undo the new order if you prefer the original.", [
      "Harmonic Flow analyzes Camelot keys and arranges the queue around compatible transitions. Undo and redo let you compare sequences."
    ], "flow"),
  ] },
  { id: "reference", name: "Listening lab", items: [
    item("reference-lab", "See how wide the stereo mix is", "Watch the two channels move together and see where frequencies build up over time.", [
      "The goniometer draws how wide the stereo image is and shows when the two channels work against each other. A moving spectrogram shows which frequencies you just heard. VU meters show the level, and the crossfeed plot how much of each channel reaches the other ear.",
      "The loudness meter reads in LUFS, as broadcasters do: this moment, the last three seconds and the whole song. It also shows the loudness range and the true peak (ITU-R BS.1770-4)."
    ]),
    item("hold-bench", "Freeze a moment in the recording", "Pause the scope and spectrum together to examine the same instant. Listen to the difference made by crossfeed.", [
      "Hold Bench stops the waveform and the spectrum at the same instant. Press Difference to hear only what crossfeed changes. When you move along the waveform, a magnifier enlarges the spot under your pointer."
    ], "scope"),
    item("mastering", "Tune a pair of headphones", "Drag a point on the EQ curve to soften a sharp peak, or adjust bass, warmth and treble with the Tone Console.", [
      "Mastering EQ shows the curve while you shape it, and reads and writes EqualizerAPO text files. Ear-Match Bench plays a slow sweep: mark the spots that sound too loud and turn them into filters.",
      "The sweep never gets louder than -24 dBFS. Still, start with the volume low: SonoKeep cannot know how loud your headphones are."
    ], "eq"),
    item("night", "Listen late without losing the bass", "Night Contour brings back the bass and treble that ears lose when music is quiet.", [
      "It follows the hearing curves of ISO 226:2023. You can trim the volume for each DAC in steps of 0.1 dB. If your EQ makes the music clip, one click lowers the level and leaves the curve alone.",
      "Hearing Dose estimates how much sound your ears had today, by NIOSH and WHO guidance. It is an estimate and depends on your equipment."
    ]),
    item("edition-compare", "Original or remaster?", "Switch between two editions at matched loudness so the louder one has less of an advantage.", [
      "Edition Compare lines up the two recordings, even when one runs slightly faster. It shows how loud each one is, how much its loudness varies and where bass or treble was changed.",
      "Mastering Atlas plots dynamics by release year. Pressing Forensics tells you whether two files hold exactly the same sound. The Vault Ledger checks your files again later and reports any that changed or broke."
    ], "compare"),
    item("rehearsal", "Practice the hard part", "Mark a tricky bar, give it a name and bring it up to speed one pass at a time.", [
      "In Rehearsal you save loops by name, set their ends exactly, match the tuning and let each pass run a little faster. In Annotated Folio you tie a moment in the music to a page of the PDF booklet, and jump back to it later."
    ], "rehearsal"),
  ] },
  { id: "workflow", name: "Mac shortcuts", items: [
    item("desktop", "Play something without importing it", "Option-drop a file for a quick listen, preview it with Needle Drop or press ⌥⌘R for a random album.", [
      "Quick Peek shows the playing song next to your pointer. Press ⇧⌘C to copy a song’s details, or choose one of three formats in the menu. The selection can follow the music, or the music your selection.",
      "Stop at a chosen track or after the album, fade out over three seconds, skip tracks rated one star or less in shuffle and prevent idle sleep during playback. Adjust lyrics in 100 ms steps."
    ]),
    item("automation", "Find the tracks you keep skipping", "List what you added this week or never played, and put one Smart Playlist inside another.", [
      "Type added:<7d, played:never, skipped:>0 or cue:yes in the search field. AppleScript can now read your playlists and the songs you have selected.",
      "When files are sorted into folders, a part of the name in square brackets is left out if its tag is empty. Covers, booklets, lyrics and rip logs move along with the album."
    ]),
    item("room-display", "Put the cover on your TV", "Pair a browser on your local network to show what’s playing without handing over playback controls.", [
      "Turn on the living-room display on the Mac and scan the QR code. That page can only show, not control. An iPad or iPhone can also fill a connected monitor or TV with Now Playing while you keep the controls in your hand."
    ]),
  ] },
  { id: "devices", name: "Sync & mobile", items: [
    item("direct-sync", "Bring a collection on a trip", "Plan what fits with Travel Vault. Copy originals or smaller versions from Mac to iPhone and iPad over local Wi-Fi.", [
      "SKS2 carries the music and the changes to your library. SKS3 carries notes, editions, bookmarks, practice loops, saved queues, hearing dose and play history.",
      "Both are encrypted and only work between devices you have paired. Changes and deletions from either device are merged when they meet again."
    ]),
    item("mobile-library", "Pick up where you left off on iPhone", "Reopen a paused session, undo a queue change or restore the mini-player after swiping it away.", [
      "Put tabs and Home shelves in your order, choose what a swipe on a song does and filter the search. If an import is cut off, try again without getting songs twice.",
      "Browse by composer, work, recording and movement. Explore Smart Playlists, Bookmarks, Discover, Insights and Year in Review. Read PDF booklets and opt into scrobbling if you like.",
      "With OpenSubsonic, pin albums to keep them offline and choose a smaller format for cellular than for Wi-Fi. Skip silence, let the music fade when you pause, or stop after a number of songs, an album or the queue."
    ]),
    item("mobile-lab", "Carry the listening lab in your pocket", "Inspect the waveform, compare pressings and keep separate EQ settings for each output.", [
      "Mastering EQ, Night Contour, Hearing Dose, Ear-Match, Pressing Forensics and Hold Bench are on iPhone and iPad too, with VU meters, the goniometer and the moving spectrogram.",
      "Sound Map, Session Lines, Record Rack, Chromatic Archive and Reverse Sleeve travel with you. Follow a score in Annotated Folio and set loops with haptic feedback on supported devices."
    ]),
    item("studio-link", "Control the Mac from your iPad", "Use Studio Link to see live meters, switch audio outputs, turn the EQ on or off and hand over the queue from the sofa.", [
      "The connection is encrypted and the meters move in time with the music. Play, pause, skip, set the volume, choose the Mac’s output and hand the queue over in either direction.",
      "On iPad you can keep a PDF booklet beside playback while you practice. Use multiple windows, drag and drop, Apple Pencil hover and Pencil Pro squeeze where supported. Some system features require newer hardware or iPadOS."
    ]),
    item("system-controls", "Play from the Lock Screen", "See the current track in the Dynamic Island or turn an idle phone into a StandBy display.", [
      "Interactive widgets, Live Activities and Shortcuts extend playback beyond the app. Control Center controls require iOS 18 or later. Availability depends on hardware and system version.",
      "The app speaks English, German, Spanish, French, Japanese, Korean and Simplified Chinese. On iPhone and iPad it needs iOS 17 or iPadOS 17 or later."
    ]),
  ] },
];
