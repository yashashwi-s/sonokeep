import { LAUNCH } from "@/lib/seo";
import type { COMPARE_ROWS, RivalId } from "./compare";

export type Decision = {
  focus: string;
  answer: string;
  question: string;
  explanation: string;
  test: string;
  features: (typeof COMPARE_ROWS[number]["id"])[];
  link: string;
  related: RivalId;
};

export const DECISIONS: Record<RivalId, Decision> = {
  "apple-music": {
    focus: "FLAC albums or a streaming library",
    answer: "Apple Music suits a mix of streaming and synced devices. SonoKeep plays your own FLAC albums on Mac and keeps edits local by default.",
    question: "What happens to the songs I’ve downloaded?",
    explanation: "A file you bought or ripped can move with you. A song saved for offline listening through an Apple Music subscription still depends on that service. Importing the playlist into SonoKeep cannot unlock the recording. You can keep Apple Music for those tracks and use SonoKeep for the albums you own.",
    test: "Pick a playlist with a purchased album and a subscription release. Locate the files in Finder. Import just that playlist and check which tracks resolve before moving the rest of your history.",
    features: ["streaming", "flac", "migration", "offline", "portable"],
    link: "library-import", related: "doppler",
  },
  swinsian: {
    focus: "Editing tags across a large collection",
    answer: "Swinsian 3 offers pattern-based editing and support for older Macs. SonoKeep saves edits in its library first and backs up tags before writing to disk.",
    question: "Can both apps leave my original files alone?",
    explanation: "Yes. Swinsian writes edits to files by default, with a preference to change that behavior. SonoKeep starts in library-only mode. A correction survives a rescan, but another player will still see the old tag. When you choose to write the change, SonoKeep saves a .sktagbak snapshot first.",
    test: "Try one compilation with inconsistent album artist names. Correct two tracks, rescan, then open the copies in another player. Check whether the correction appears everywhere you want it.",
    features: ["platform", "browser", "edits", "classical", "inbox"],
    link: "tag-workbench", related: "musicbee",
  },
  musicbee: {
    focus: "Moving a Windows collection to Mac",
    answer: "MusicBee runs on Windows. SonoKeep is a native Mac alternative that can import MusicBee playlists and listening history, including ratings and play counts.",
    question: "Will the move keep my ratings and playlists?",
    explanation: "What transfers depends on the library data you export and whether the Mac can locate the audio. A Windows drive letter and a Mac volume name can point to the same recordings using different paths. Plug-ins, skins and panel arrangements need separate replacements.",
    test: "Keep the Windows library intact. Copy one album and a playlist to the Mac, then import your MusicBee data. Check a five-star song, its play count and its order in the playlist before copying the whole drive.",
    features: ["platform", "migration", "browser", "portable", "inbox"],
    link: "library-import", related: "swinsian",
  },
  doppler: {
    focus: "Taking your albums to an iPhone",
    answer: `Doppler moves albums from a Mac to an iPhone today, over Wi-Fi or USB. SonoKeep is a free Mac library with a column browser and DAC output, and its iPhone app is coming ${LAUNCH}.`,
    question: "Which one can I take on a flight?",
    explanation: `Today, Doppler. Its transfer tool copies music and playlists over Wi-Fi or USB, and the current iPhone app needs iOS 26 or later. SonoKeep’s iPhone and iPad apps will run on iOS 17 and later and sync albums, playlists, play counts and edits over your own Wi-Fi from ${LAUNCH}. Until then, SonoKeep can fill SD cards, USB drives and portable players from the Mac.`,
    test: "Transfer a multi-disc album, disconnect the phone from the network and play the first song on disc two. Check that the track order and artwork survived the trip.",
    features: ["platform", "portable", "flac", "browser", "cost"],
    link: "portable-sync", related: "trove",
  },
  roon: {
    focus: "One Mac or music in several rooms",
    answer: "Roon Server coordinates playback across a home and Roon ARC takes it outside. SonoKeep works directly with the music on your Mac without a separate server.",
    question: "Do I need a second computer to use Roon?",
    explanation: "No. Roon Server can run on your Mac. It manages the library while other apps control playback, so its availability matters when you listen elsewhere. Roon ARC can also download selections for offline use. SonoKeep keeps browsing, editing and local playback together on the Mac.",
    test: "List the places you listen, then check the exact models of your receivers against Roon’s supported outputs. If everything goes to one pair of headphones, compare the library tools before investing in a server setup.",
    features: ["platform", "offline", "streaming", "portable", "classical"],
    link: "audio-engine", related: "audirvana",
  },
  audirvana: {
    focus: "Network audio and streaming editions",
    answer: "Audirvana Studio combines streaming and local music. Origin focuses on local files. SonoKeep is free and includes library cleanup and direct USB playback on Mac.",
    question: "Which edition matters if my music lives on a network drive?",
    explanation: "Storing albums on a network drive and sending sound to a network receiver are two different jobs. Origin can index music folders on a NAS. Studio adds streaming services and supports UPnP and DLNA playback. For a converter connected straight to your Mac, SonoKeep can request exclusive access and follow the track’s sample rate.",
    test: "Draw the route from storage to speakers. Try a track from the actual shared folder and change sample rates mid-playlist. Check the receiver’s display to see what it receives.",
    features: ["cost", "streaming", "exclusive", "rates", "dsd"],
    link: "audio-engine", related: "roon",
  },
  foobar: {
    focus: "Keeping playlists and play counts",
    answer: "foobar2000 for Mac is a compact playlist player with Mac-specific components. SonoKeep imports foobar2000 data and adds album browsing and file organization.",
    question: "Can my Windows foobar2000 setup come with me?",
    explanation: "A playlist, a collection of play counts and a custom interface travel differently. SonoKeep reads M3U8 and XSPF playlists and foo_playcount data. A Windows component or layout won’t transfer with the playlist. Check the foobar2000 Mac component list for the add-ons you rely on.",
    test: "Export a small playlist with repeated tracks and a song you play often. Check the order and play count after import. Then try an unusual file type from your archive on the Mac.",
    features: ["platform", "migration", "codecs", "browser", "inbox"],
    link: "library-import", related: "musicbee",
  },
  fidelia: {
    focus: "Plug-ins, headphone correction and Qobuz",
    answer: "Fidelia 2 hosts Audio Unit plug-ins and integrates Qobuz. SonoKeep includes headphone profiles, equalization and library management for local music.",
    question: "Do I need plug-ins to correct my headphones?",
    explanation: "Both apps can use AutoEQ profiles. If you already depend on a particular room correction or convolution plug-in, Fidelia offers three Audio Unit slots. SonoKeep’s built-in controls include graphic and parametric EQ, ReplayGain and crossfeed. Processing changes the digital signal in either case.",
    test: "Use one familiar track at matched volume. Compare the same headphone profile with correction off and on. For a separate bit-perfect test, bypass processing and check the output path.",
    features: ["streaming", "exclusive", "dsd", "portable", "cost"],
    link: "headphones", related: "audirvana",
  },
  pine: {
    focus: "Disc images and playlist playback",
    answer: "Pine Player opens SACD ISO images and offers an iOS remote. SonoKeep handles DSF and DFF files and builds a searchable Mac library around them.",
    question: "Will a player that supports DSD open my disc image?",
    explanation: "Check the extension first. An ISO is a disc image that may contain an entire release, while a DSF or DFF file carries audio. Pine Player lists SACD ISO support. SonoKeep’s built-in format list covers DSF and DFF, so plan around individual audio files if your archive contains both.",
    test: "Take one album in the form you actually store it. Check whether you can choose a track, read the titles and play through a transition before comparing output settings.",
    features: ["dsd", "exclusive", "browser", "edits", "platform"],
    link: "formats", related: "vespertine",
  },
  colibri: {
    focus: "A playlist window or an indexed collection",
    answer: "Colibri suits opening folders and CUE sheets for a listening session. SonoKeep adds a persistent Mac library, editable credits and classical browsing.",
    question: "What if each live concert is one long recording?",
    explanation: "A CUE sheet gives the player track boundaries without splitting the audio. Colibri can open the sheet for playback. SonoKeep also lets you work with the track entries inside the library. Corrections to a CUE sub-track stay in the catalog so the one shared recording is protected.",
    test: "Open the CUE sheet beside its audio file and jump to the encore. Check the transition into the next track. Then close the app and see how easily you can find the concert again by performer.",
    features: ["platform", "browser", "classical", "edits", "exclusive"],
    link: "classical-cue", related: "pine",
  },
  "melody-haven": {
    focus: "Playing music straight from an archive",
    answer: "Melody Haven plays ZIP and RAR archives on Apple devices. SonoKeep stages ZIP downloads on Mac so you can review and organize the extracted tracks.",
    question: "Should I keep albums zipped?",
    explanation: "Keeping the archive intact can be useful when you listen from iCloud Drive or a shared folder. Melody Haven supports direct archive playback. If you want individual files for a car USB drive or a second player, SonoKeep’s Inbox lets you preview the destination of each track before filing it.",
    test: "Choose a download with a booklet, cover and two discs. Check the playing order inside the archive, then compare it with the folder paths you would use on a USB drive.",
    features: ["flac", "platform", "portable", "inbox", "streaming"],
    link: "inbox", related: "doppler",
  },
  petrichor: {
    focus: "Folder browsing and local radio",
    answer: "Petrichor combines folder browsing with internet radio. SonoKeep builds stations from songs on your Mac and can save corrections to your library.",
    question: "Does radio work without an internet connection?",
    explanation: "Petrichor can open live internet stations, which require a network. SonoKeep’s Sonic Radio picks tracks you already have. It uses artist, genre, era and ratings for smaller collections. Once at least 10,000 tracks and the starting song have been analyzed, it can also compare the sound of the tracks.",
    test: "Disconnect from Wi-Fi and pick a song you know well. Decide whether you want a station of familiar local albums or a live broadcast that introduces music outside your collection.",
    features: ["offline", "streaming", "edits", "browser", "inbox"],
    link: "sonic-radio", related: "foobar",
  },
  tonal: {
    focus: "Classical credits and complete discs",
    answer: "Tonal builds a disc collection around shared metadata and its web editor. SonoKeep groups works and movements while leaving the original files in your folders.",
    question: "Where will my corrections to a composer’s name live?",
    explanation: "Tonal separates its community-curated catalog information from embedded file tags. Its browser editor can update shared credits. SonoKeep stores changes in your own catalog by default. For supported standalone files, you can later write tags to disk with a backup.",
    test: "Choose two performances of the same work by different conductors. Look for the composer, compare the recordings and check where a change to one credit will appear.",
    features: ["classical", "edits", "offline", "dsd", "cost"],
    link: "classical-cue", related: "swinsian",
  },
  vespertine: {
    focus: "Surround sound and room correction",
    answer: "Vespertine covers multichannel playback, disc images and room correction. SonoKeep focuses on local library migration, editing and portable copies.",
    question: "What matters more than the maximum sample rate?",
    explanation: "For a surround recording, first check the container, channel layout and physical connection. Vespertine documents SACD and DVD-Video images and distinguishes HDMI testing from multichannel USB hardware. SonoKeep supports DSF and DFF playback over DoP on compatible converters. Those formats alone don’t establish surround support.",
    test: "Use a channel identification track through your actual receiver. Confirm that each speaker plays its own channel. For a stereo collection, try both players with the same rip and compare the tools for inspecting it.",
    features: ["platform", "dsd", "rates", "analysis", "edits"],
    link: "spectral-integrity", related: "pine",
  },
  trove: {
    focus: "Apple Watch and offline transfers",
    answer: `Trove Pro sends songs to an Apple Watch for listening without a phone. SonoKeep fills USB drives, SD cards and portable players from the Mac. Its iPhone and iPad apps are coming ${LAUNCH}.`,
    question: "Does moving a playlist also copy its music?",
    explanation: "Trove’s Library Sync tool moves playlists, favorites and ratings between Mac and iPhone. The audio files need to be imported or downloaded on each device. Sending a song to the watch is a separate Pro feature. SonoKeep’s Portable Sync writes audio files and relative playlists to mounted storage.",
    test: "For a run without your phone, put one album on the watch, leave the phone behind and try the first and last tracks. For a dedicated music player, check that the exported playlist opens after ejecting the card.",
    features: ["platform", "portable", "offline", "cost", "codecs"],
    link: "portable-sync", related: "doppler",
  },
  "sonora-hifi": {
    focus: "Mac compatibility and remote listening",
    answer: `Sonora HiFi needs a Mac with Apple silicon and has a companion app for iPhone and iPad. SonoKeep is free and runs on Intel and Apple silicon Macs. Its iPhone and iPad apps are coming ${LAUNCH}.`,
    question: "Can I listen away from the Mac?",
    explanation: `Sonora Connect links an iPhone or iPad to the Mac library. It keeps played tracks in a cache at home and streams from the Mac when you are out. SonoKeep’s iPhone and iPad apps will keep full copies on the device, synced over your own Wi-Fi, from ${LAUNCH}. Today SonoKeep fills SD cards, USB drives and portable players, so you can switch the Mac off and keep listening.`,
    test: "Check About This Mac for the processor first. For a home stereo, decide whether you want a phone as a remote. For travel, try your chosen setup with the Mac asleep.",
    features: ["platform", "portable", "offline", "rates", "exclusive"],
    link: "portable-sync", related: "roon",
  },
};
