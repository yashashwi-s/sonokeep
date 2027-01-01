import { LAUNCH, say, sayFixed, type FaqEntry } from "@/lib/seo";

const what: FaqEntry = {
  question: "What is SonoKeep?",
  answer: `SonoKeep is a free music player and library organizer for ${say("Mac", "Mac, iPhone and iPad")}. It plays the music files you own, such as FLAC, MP3, ALAC and WAV, from folders on your Mac, an external drive or a NAS. It works offline and needs no account.${say(` Apps for iPhone and iPad are coming ${LAUNCH}.`, "")}`,
};

const devices: FaqEntry = {
  question: "Can I get SonoKeep on iPhone or iPad?",
  answer: `${say(`SonoKeep for Mac is on the Mac App Store now. The iPhone and iPad apps are coming ${LAUNCH} and need`, "Yes. SonoKeep for Mac is on the Mac App Store now, and the iPhone and iPad apps are on the App Store. They need")} iOS 17 or iPadOS 17 or later. They sync with your Mac over your own Wi-Fi, without a cloud account, using the open SKS2 protocol. The source is on GitHub if you want to build them yourself.`,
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
    answer: "Your folders stay where they are. " + say("On Mac, edits to tags stay in your library by default. To add covers or write tags to your files, turn on Safe Tag Writing.", "On Mac, edits to tags and covers stay in your library by default. To write them to your files, turn on Safe Tag Writing.") + " SonoKeep saves a backup first.",
  },
  {
    question: "Can I bring my old playlists and ratings?",
    answer: "Yes. On Mac, import playlists, ratings, play counts and dates added from Apple Music, MusicBee, foobar2000 or Swinsian 3. What transfers depends on what the other app can export.",
  },
  {
    question: "How can I change the look of the player?",
    answer: `On Mac, pick one of four themes and four layouts, set the text size and save a layout of your own. ${say(`Version 1.1, coming ${LAUNCH}, adds`, "You can also choose")} accent colors, a sidebar you can reorder, row spacing and a Settings window you can search. ${say("The iPhone and iPad apps will have the same themes, and you can rearrange their Home shelves.", "On iPhone and iPad you can rearrange the Home shelves and use the same themes.")}`,
  },
  {
    question: "Can I use an external DAC?",
    answer: "Yes. Pick it as the output, and SonoKeep switches it to the sample rate of each song. Exclusive / Hog Mode keeps other apps off the DAC while you listen. If your DAC supports DoP, it can also play DSD64 and DSD128 files without conversion.",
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
    heading: "Sound and DACs",
    items: [
      {
        question: "How do I get bit-perfect playback?",
        answer:
          "Bit-perfect means that the DAC gets exactly the samples in the file. Choose your DAC in the output picker and turn on Bit-Perfect Mode and Exclusive / Hog Mode. In Settings ▸ Audio, set ReplayGain to Off. Leave the equalizer, headphone profile and crossfeed off and the volume at 100%. SonoKeep switches the DAC to the sample rate of each song, and the Signal Path tells you if something still changes the sound.",
      },
      {
        question:
          "Can I play DSD files, and can my DAC get the original signal?",
        answer:
          "Yes. DSF and DFF files play on any Mac, converted to PCM, and the equalizer works as usual. If your DAC understands DSD over PCM (DoP v1.1), turn on Exclusive / Hog Mode and DSD over PCM in Settings ▸ Audio. The DAC then gets the original DSD64 or DSD128 signal of a stereo recording. The equalizer, ReplayGain and SonoKeep’s volume have no effect while that is on.",
      },
      {
        question:
          "Why is the volume slider locked?",
        answer:
          "Turning the volume down in software changes the samples, so playback would no longer be bit-perfect. While SonoKeep has the DAC to itself, use the volume control on your DAC or amplifier. If SonoKeep’s own volume was lower before, press ⌘↑ until it is at 100%.",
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
          "SonoKeep has 12 built-in formats: MP3, AAC, FLAC, ALAC (Apple Lossless), WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, and DSD as DSF or DFF. You don’t need to install anything else. WMA files and songs with copy protection don’t play.",
      },
      {
        question: "How fast is SonoKeep on a 500,000-track library?",
        answer:
          "We tested a catalog of 500,000 tracks on an Apple M2 with 8 GB of memory. It opened in 20.1 ms. Half of the broad searches took 0.55 ms or less, and 95 percent took no more than 2.28 ms. The track list used 18.8 MiB of memory. The app itself is 41 MB installed.",
      },
      {
        question: "Does SonoKeep copy or reorganize my music folders?",
        answer:
          "Not unless you say so. SonoKeep reads your folders where they are. If you want help with new downloads, the New Music Inbox can move them into folders by your own rule. Safe Tag Writing has to be on for that. You can check every new path first, and ⌘Z undoes a move in the same session.",
      },
      {
        question: "What happens to my files when I edit tags?",
        answer:
          "Nothing, unless you want it. " + say("Your edits stay in SonoKeep’s own library. If you want them in the files too, or want to add covers, turn on Safe Tag Writing in Settings.", "Your edits and covers stay in SonoKeep’s own library. If you want them in the files too, turn on Safe Tag Writing in Settings.") + " SonoKeep saves the old tags in a .sktagbak backup before each change and keeps up to 50 of these, so you can bring them back." + say(" Version 1.0 can remove lyrics stored inside a file when it writes to it, so wait for version 1.1 if yours have any.", "") + " Keep a separate backup of your music as well.",
      },
      {
        question:
          "Can I change how SonoKeep looks?",
        answer:
          `${say("Today you", "You")} can pick one of four themes and four layouts, save a layout of your own, choose table columns and set the text size. ${say(`From version 1.1, coming ${LAUNCH}, you`, "You")} can also show, hide and reorder sidebar items, pick Compact, Standard or Comfortable row spacing, show the queue, lyrics, the cover or nothing on the right, and search Settings with ⌘F.`,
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
          "Any Mac with macOS 14.0 Sonoma or later. It is a Universal binary, so it runs on Apple silicon and Intel." + sayFixed(" On macOS 14 and 15 you need version 1.0.1, because version 1.0.0 closes right after opening there. If the App Store still shows 1.0.0, the update is waiting for Apple’s review.", ""),
      },
      {
        question:
          "Does SonoKeep integrate with Apple Music, Spotify, Qobuz, or Tidal?",
        answer:
          "No. SonoKeep plays the files you own and does not connect to streaming subscriptions. It can import playlists, ratings and play counts from the Music app, but songs from an Apple Music subscription don’t play in SonoKeep.",
      },
      {
        question:
          "Does SonoKeep collect anything about me?",
        answer:
          "No. There is no account, no tracking and no crash reporting. SonoKeep is offline by default. It goes online only for things you use: looking up tags, covers or lyrics, checking a rip, finding speakers when you open the output picker or the audio settings, and Last.fm or ListenBrainz if you use them." + say("", " The same goes for internet radio, your own OpenSubsonic server, a paired display and sync with your iPhone and iPad."),
      },
    ],
  },
];

export const ALL_FAQS: FaqEntry[] = FAQ_SECTIONS.flatMap((s) => s.items);
