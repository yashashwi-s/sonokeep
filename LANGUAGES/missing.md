# Words that are shown but never translated

Found with `find_missing.py` on the newest Mac and iPhone work of 24 December. Names (AirPlay, Discogs, MusicBrainz, ReplayGain, SHA-256), formats and units (`192 kbps`, `BPM`, `LUFS`), search words (`artist:`, `year:1970..1979`) and the songs of the sample library are the same in every language on purpose and are not listed.

## Not in the text file, so English in every language
| Place | Text | Remark |
|---|---|---|
| Sources/SonoKeepUI/Support/DiagnosticsExporter.swift:314 and 315 | Export Local Diagnostics; Export | title and button of the save window, not marked for translation at all |
| Sources/SonoKeepAudio/Devices/CoreAudioDeviceManager.swift:1015 | iPhone/iPad Output | name of the output where the system gives none |
| Sources/SonoKeepMetadata/Media/FormatConverter.swift:105 | Native CoreAudio conversion failed: … | error, marked but in no text file |
| Sources/SonoKeepMetadata/Media/FormatConverter.swift:771 | External FFmpeg conversion is disabled in Mac App Store builds. | error, marked but in no text file |
| Sources/SonoKeepMetadata/Media/ReplayGainScanner.swift:335 | Permanent audio gain baking is unavailable in Mac App Store builds. | error, marked but in no text file |
| Sources/SonoKeepUI/Workbench/CueAndConverterView.swift:857 and 858 | Track 1, Track 2, Artist | example rows of a new CUE sheet |
| Sources/SonoKeepUI/State/AppState+WaveN.swift:1134 | SonoKeep EarMatch Notches | name written into the exported filter file |
| iOS/Sources/WaveN/MobileEarMatchView.swift:73 | SonoKeep Ear-Match (…) | name of an equalizer preset the person sees later |
| Sources/SonoKeepUI/Player/AirPlayAndVolumeControls.swift:913 | AirPlay CoreAudio · … | “CoreAudio” says nothing to a listener, the sample rate alone is enough |
| Sources/SonoKeepUI/Player/HarmonicDialView.swift:127 (newest Mac work, also in the iPhone work) | tagged; unmeasured | VoiceOver reads them in English; the neighbours “high”, “moderate” and “low” are translated |

## Marked, but not in the iPhone's own text file
Shared parts that the iPhone app contains too. If an iPhone can show them, they are English there.
| Place | Text |
|---|---|
| Sources/SonoKeepIntegrations/Radio/InternetRadioService.swift | macOS blocks stations that use http://. … |
| Sources/SonoKeepMetadata/Inbox/NewMusicInboxService.swift | Watch folder not found: …; Could not unpack “…”: …; Check “…” before filing it. … |

## Quotation marks written into the source
The marks “…” stand around a folder name in the source itself, so no translation can change them: German wants „…“, Spanish and French «…», Japanese 「…」. Better: put the marks into the text that is translated.
| Place | What |
|---|---|
| Sources/SonoKeepUI/State/AppState.swift:7661 (newest Mac work) | name of a folder in which nothing was found |
| Sources/SonoKeepUI/Chrome/LibraryEmptyStateView.swift:31 (newest Mac work) | names of folders that are not connected |
