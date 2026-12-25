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

## Plain texts the first list did not see
Found on 25 December by following plain texts to the screen: 172 different ones. They are ordinary strings in the source, so a new line in the text file alone does nothing: the source needs `String(localized:)` at that place. **All six translations are ready in `missing.json`** (“key exists”: the text file has the words already, only the source has to use them). “Various Artists”, “Unknown Artist” and “Unknown Album” are also stored and compared in English: translate them only where they are shown. Not read by a second reader yet where nothing else is said in README.md.
| App | Place | Text | Where it is seen |
|---|---|---|---|
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2507 | Track Title | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2508 | Lead Artist | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2514 | Track Number (key exists) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2515 | Disc Number (key exists) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2516 | Recording Date | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2517 | Year (ID3v2.3) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2518 | Original Release Year | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2519 | Tempo (BPM) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2521 | Grouping / Work | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2522 | Movement Name | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2523 | Movement Number | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2524 | Record Label / Publisher | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2527 | Compilation Flag | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2534 | User-Defined Text | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2536 | Unsynchronised Lyrics | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2537 | Synchronised Lyrics | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2538 | Embedded Picture | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2539 | Private Binary Frame | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2540 | General Encapsulated Object | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2541 | Unique File Identifier | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2542 | Popularimeter (Rating/Plays) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2543 | Encoded By | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2544 | Encoding Software / Settings | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2545 | Raw ID3 Frame | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2560 | Total Tracks | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2562 | Total Discs | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2566 | Classical Work | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2571 | Catalog Number | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2573 | Barcode / UPC | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2579 | Synced Lyrics (LRC) (key exists) | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2580 | ReplayGain Track Gain | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2581 | ReplayGain Track Peak | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2582 | ReplayGain Album Gain | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2583 | ReplayGain Album Peak | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2584 | MusicBrainz Recording ID | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2585 | MusicBrainz Release ID | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2586 | MusicBrainz Artist ID | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2587 | Discogs Release ID | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2588 | Embedded Cover Artwork | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2589 | Custom Vorbis Comment | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2610 | Gapless Playback Flag | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2611 | Freeform Custom Atom | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2612 | MP4 Metadata Atom | column Meaning in the raw tag table (Tag Workbench) and list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2011 | Binary (%@ B) | column Raw Value in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2486 | Embedded Artwork (%@ B) | column Raw Value in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1474 | JPEG Artwork (%@ B) | column Raw Value in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1474 | PNG Artwork (%@ B) | column Raw Value in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2035 | UTF-8 (Multi-Value) | column Encoding in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:59 | CUE Sheet Sub-Track | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:71 | Offline File | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:82 | Unreadable File | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:108 | %@ (No Raw Frame Parser) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:622 | FLAC (Unreadable Header) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1018 | ID3v2.4 (No Existing Tag Header) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1977 | APEv2 (No Existing Tag) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1989 | APEv2 (Unreadable Tag) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1731 | Ogg (Unreadable or Missing Comment Header) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2047 | APEv2 (%@ items) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1524 | MP4 / M4A ilst (%@ atoms) | line above the list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:62 | CUE sub-tracks share a single backing audio file on disk; raw tag editing is disabled to protect the album image. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:74 | File is offline or unavailable at this path. Connect the volume or relocate the file to inspect raw frames. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:85 | Could not read raw bytes from disk. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:110 | %@ has no verified raw frame writer. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:118 | Read-Only Library Mode is active. Enable Safe Tag Writing in Settings to edit raw frames. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:122 | %@ containers are inspectable read-only in this build. Byte-preserving raw editing is verified for FLAC, Ogg/Opus, MP3 ID3v2.3/v2.4, MP4/M4A, and APEv2. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:624 | FLAC metadata block table is unreadable or truncated; raw editing is disabled. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:637 | File contains multiple FLAC VORBIS_COMMENT blocks; raw editing is disabled to preserve block structure. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:641 | FLAC VORBIS_COMMENT block contains malformed or truncated comment entries; raw editing is disabled for safety. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:863 | File contains stacked ID3v2 headers; raw editing is disabled to preserve secondary headers. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:935 | ID3v2.4 tag uses non-syncsafe frame sizes; raw editing is disabled for safety. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1357 | MP4 file is missing a moov atom; raw editing is disabled. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1744 | Ogg container has invalid page CRC32 checksums; raw editing is disabled for safety. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1756 | Ogg Vorbis Comment block contains malformed or non-UTF-8 entries; raw editing is disabled for safety. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1991 | APEv2 tag block is malformed or truncated; raw editing is disabled. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1999 | APEv2 tag contains malformed or non-UTF-8 entries; raw editing is disabled for safety. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1740 | Chained or multiplexed Ogg streams are read-only in Raw Tag Inspector. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1998 | Legacy APEv1 tags are read-only in Raw Tag Inspector. | banner above the raw tag table, and text of an empty list Raw Tags in the inspector |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:691 | Binary artwork blocks are preserved verbatim; edit artwork from the Artwork tab. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1787 | Embedded Ogg picture comments are preserved verbatim; edit artwork from the Artwork tab. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1059 | Binary or structured ID3 frame preserved verbatim on write. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1518 | Binary or structured MP4 atom preserved verbatim on write. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2041 | Binary or multi-value APEv2 item preserved verbatim on write. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2183 | DSF trailing ID3 containers are read-only in Raw Tag Inspector. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2195 | %@ containers are read-only in Raw Tag Inspector. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:2228 | Legacy ID3v1 tags are read-only in Raw Tag Inspector. | help tag of the lock beside a frame in the raw tag table |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:369 | File changed on disk since inspection: %@ (#%@) no longer exists. | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:374 | File changed on disk since inspection: %@ (#%@) value no longer matches the reviewed before-value. | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:388 | File changed on disk since inspection: %@ (#%@) description no longer matches. | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:753 | Invalid Vorbis Comment field name '%@'. | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1212 | ID3v2 frame ID must be 4 uppercase ASCII characters (got '%@'). | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift:1247 | Adding raw binary frame '%@' is not supported; use text frames (T*, TXXX, COMM, USLT, W*). | red error line above the raw tag table after Write Changes |
| Mac | Sources/SonoKeepMetadata/Health/LibraryHealthScanner.swift:68 | Flagged corrupt | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Health/LibraryHealthScanner.swift:73 | Corrupt container | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:32 | WAV RIFF header declares %@ bytes but file has %@ bytes | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:580 | AIFF FORM header declares %@ bytes but file has %@ bytes | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:925 | DSF declares %@ bytes but file has %@ bytes | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:99 | ID3v2 tag declares %@ bytes but file is only %@ bytes | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:55 | WAV data chunk truncated: declares %@ bytes but only %@ bytes available | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:2171 | MP3 Xing header declares %@ audio bytes but only %@ bytes present | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:2192 | MP3 VBRI header declares %@ bytes but only %@ present | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:993 | DSF audio data chunk truncated (declares %@ samples/ch, only %@ samples/ch available on disk) | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:58 | WAV chunk '%@' truncated | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:596 | AIFF chunk '%@' truncated (declares %@ bytes, %@ available) | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:119 | WAV missing fmt chunk | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:119 | WAV missing data chunk | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:652 | AIFF missing COMM chunk | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:652 | AIFF missing SSND chunk | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:963 | DSF missing data chunk | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:999 | DSF missing or truncated data chunk header | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:135 | No valid MPEG audio frame sync found | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:139 | MP3 contains no audio frame data | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/ID3TagCodec.swift:2205 | First MPEG frame extends past end of file | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift:357 | MP4 missing moov atom | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift:363 | MP4 missing mdat audio data atom | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/FLACVorbisCodec.swift:719 | FLAC metadata block type %@ truncated (declared %@ bytes, remaining %@) | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/FLACVorbisCodec.swift:745 | Invalid FLAC STREAMINFO length (%@) | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/FLACVorbisCodec.swift:760 | FLAC missing STREAMINFO block | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/FLACVorbisCodec.swift:774 | Invalid FLAC audio frame sync at offset %@ | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/FLACVorbisCodec.swift:778 | FLAC missing audio frames after metadata blocks | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac | Sources/SonoKeepMetadata/Formats/OggOpusCodec.swift:199 | Ogg BOS page CRC32 mismatch | detail line of the finding Corrupt or Truncated Files in Library Health |
| Mac and iPhone | Sources/SonoKeepCore/Models/AlbumGrouper.swift:264 | Various Artists | album artist of compilations: albums, artists, inspector, Gatefold (Mac and iPhone) |
| Mac and iPhone | Sources/SonoKeepCore/Models/AlbumGrouper.swift:277 | Unknown Artist (key exists) | artist of albums without artist tags; also NewMusicInboxService.swift:1192 |
| Mac | Sources/SonoKeepCore/Database/LibraryDatabase+Tracks.swift:3014 | Unknown Composer | line above the work in the Classical browser |
| Mac | Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:370 | Selected (key exists) | Tag Workbench, line when there are no tracks to work on |
| Mac | Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:370 | Current View | Tag Workbench, line when there are no tracks to work on |
| Mac | Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:1921 | Loudness analysis failed. | Tag Workbench, error after "Could not scan …:" |
| Mac | Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:2108 | Could not rewrite audio gain. | Tag Workbench, error after "Permanent gain failed on …:" |
| Mac | Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:277 | File restore failed. | Duplicates, error after "Could not restore …:" |
| Mac | Sources/SonoKeepUI/Workbench/DuplicateQualityMatrixView.swift:299 | Database error. | Duplicates, error after "Could not restore the library entries:" |
| Mac | Sources/SonoKeepUI/Settings/RemoteControlSettingsCard.swift:39 | Running on port %@ | VoiceOver label of the server status in Settings, Remote Control |
| Mac | Sources/SonoKeepUI/Studio/StudioCollectionGallery.swift:78 | Archival Study (key exists) | sample song title on the Studio collection cards while the library is empty |
| Mac | Sources/SonoKeepAudio/Devices/CoreAudioDeviceManager.swift:847 | Audio Device %@ | name in the list of output devices where the system gives none |
| iPhone | iOS/Sources/Home/MobileDiscoverView.swift:433 | Destination song | Sonic Discover, Journey: title of the song chooser for the last song |
| iPhone | iOS/Sources/Home/MobileDiscoverView.swift:433 | Seed song | Sonic Discover, Song Radio: button caption (line 254) and title of the song chooser |
| iPhone | iOS/Sources/Home/MobileDiscoverView.swift:433 | Seed artist | Sonic Discover, Artist Radio: button caption (line 254) and title of the chooser |
| iPhone | iOS/Sources/Home/MobileDiscoverView.swift:537 | Song Radio | Sonic Discover: middle choice of the mix switch (Deep Cuts, Song Radio, Artist Radio) |
| iPhone | iOS/Sources/Home/MobileDiscoverView.swift:537 | Artist Radio (key exists) | Sonic Discover: right choice of the mix switch |
| iPhone | iOS/Sources/Settings/MobileAppearanceSettingsView.swift:31 | iPad Workspace | Appearance on the iPad: tab beside Look, Home, Player, Library |
| iPhone | iOS/Sources/Design/MobileAppearanceCoordinator.swift:5 | Show | Choice between Automatic, Show and Hide for the Home shelves (HomeSectionEditorSheet.swift:64, MobileAppearanceSettingsView.swift:419) |
| iPhone | Sources/SonoKeepCore/WaveN/WaveNCollectorModels.swift:173 | Verified (key exists) | Pressing Forensics, Vault Integrity Ledger: filter button (MobilePressingForensicsView.swift:255) and state of each check (753) |
| iPhone | Sources/SonoKeepCore/WaveN/WaveNCollectorModels.swift:175 | Mismatch (key exists) | Pressing Forensics, Vault Integrity Ledger: filter button (MobilePressingForensicsView.swift:255) and state of each check (753) |
| iPhone | Sources/SonoKeepCore/WaveN/WaveNCollectorModels.swift:177 | Unverified | Pressing Forensics, Vault Integrity Ledger: filter button (MobilePressingForensicsView.swift:255) and state of each check (753) |
| iPhone | Sources/SonoKeepCore/Models/AlbumGrouper.swift:541 | Unknown Album (key exists) | Title of the album that holds songs without an album tag: album grid, album page, search |
| iPhone | Sources/SonoKeepCore/WaveM/SoundMapBuilder.swift:882 | brighter → | Sound Map: caption below the map (MobileSoundMap.swift:86), name of the horizontal axis |
| iPhone | Sources/SonoKeepCore/WaveM/SoundMapBuilder.swift:883 | brighter ↑ | Sound Map: caption below the map (MobileSoundMap.swift:86), name of the vertical axis |
| iPhone | Sources/SonoKeepCore/WaveM/SoundMapBuilder.swift:949 | Brightness (key exists) | Sound Map: caption below the map (MobileSoundMap.swift:86) in the mode brightness × energy |
| iPhone | Sources/SonoKeepCore/WaveM/SoundMapBuilder.swift:956 | Energy (key exists) | Sound Map: caption below the map (MobileSoundMap.swift:86) in the mode brightness × energy |
| iPhone | iOS/Sources/Remote/MobileRemoteControlView.swift:543 | All tracks | VoiceOver, Mac remote: value of the repeat button when the whole list is repeated |
| iPhone | iOS/Sources/Remote/MobileRemoteControlView.swift:543 | Off (key exists) | VoiceOver, Mac remote: value of the repeat button when repeat is off |
| iPhone | iOS/Sources/Library/AlbumsGridView.swift:730 | by %@ | VoiceOver: album in the grid, “Title, by Artist, 1973, Album, 9 songs” |
| iPhone | iOS/Sources/Library/AlbumsGridView.swift:449 | Grid (key exists) | VoiceOver: value of the button “Album view” |
| iPhone | iOS/Sources/Library/AlbumsGridView.swift:449 | Record Rack (key exists) | VoiceOver: value of the button “Album view” |
| iPhone | Sources/SonoKeepCore/Design/EditionCompareLayout.swift:358 | Edition B is %@ LU louder | VoiceOver, Edition Compare: summary of the gauges and of the loudness timeline |
| iPhone | Sources/SonoKeepCore/Design/EditionCompareLayout.swift:358 | Edition B is %@ LU quieter | VoiceOver, Edition Compare: summary of the gauges and of the loudness timeline |
| iPhone | Sources/SonoKeepCore/Design/StudioWaveG4Models.swift:569 | %@ Copy (key exists) | Name of a duplicated look in Appearance ▸ My Profiles (Duplicate) |
| iPhone | iOS/ShareExtension/Info.plist:8 | Add to SonoKeep | Name of SonoKeep in the share sheet of other apps (Files, Mail …) |
| iPhone | iOS/Sources/App/Info.plist:47 | SonoKeep Theme | Kind of an exported file in the Files app (Get Info) |
| iPhone | iOS/Sources/App/Info.plist:59 | SonoKeep Layout | Kind of an exported file in the Files app (Get Info) |
| iPhone | Sources/SonoKeepCore/Models/Track.swift:40 | Unknown (key exists) | Name of the format where it is not known: Years & Formats, song details; also the sample rate in CollectionIntelligence.swift:503 |
| iPhone | Sources/SonoKeepIntegrations/Subsonic/OpenSubsonicClient.swift:260 | Untitled Album (key exists) | OpenSubsonic servers: album for which the server sends no name |
| iPhone | Sources/SonoKeepCore/Database/LibraryDatabase.swift:461 | This library was made by a newer version of SonoKeep. Update SonoKeep to open it. Nothing in it was changed. | Full page when the library can’t be opened (MobileDatabaseRecoveryView), below “Details” |
| iPhone | Sources/SonoKeepMetadata/Formats/MP4TagCodec.swift:1083 | SonoKeep plays this fragmented M4A file but doesn't write tags into it. Your edits stay in the library. | Message when tags can’t be written into the file (tag editor) |
| iPhone | Sources/SonoKeepMetadata/Formats/RIFFAndDSDCodec.swift:155 | SonoKeep plays RF64 WAV files but doesn't write tags into them. Your edits stay in the library. | Message when tags can’t be written into the file (tag editor) |
| iPhone | Sources/SonoKeepMetadata/Formats/OggOpusCodec.swift:409 | Chained or multiplexed Ogg streams cannot be safely rewritten. | Message when tags can’t be written into the file (tag editor), rare Ogg files |
| iPhone | Sources/SonoKeepAudio/Engine/AudioDecoder.swift:260 | Unable to read audio frames from %@. | Message in the player when a song stops because its file can’t be read further |
| iPhone | Sources/SonoKeepAudio/Engine/AudioDecoder.swift:391 | Unable to seek within %@. | Message in the player when jumping in a damaged song fails |
| iPhone | Sources/SonoKeepAudio/Engine/AudioDecoder.swift:360 | AAC audio stream in %@ contains no decodable frames. | Message in the player when a damaged song can’t be started |
| iPhone | Sources/SonoKeepAudio/Engine/AudioDecoder.swift:173 | Unable to seek to the CUE start position in %@. | Message in the player when a song of a CUE sheet can’t be started |
| iPhone | Sources/SonoKeepAudio/Engine/AudioDecoder.swift:149 | Unable to configure PCM audio format for %@. | Message in the player when a damaged song can’t be started |
| iPhone | Sources/SonoKeepSync/SyncServiceEndpoints.swift:1064 | Invalid Studio Link response. | Studio Link and Mac Remote: red error line when the Mac answers with something unreadable (other app version) |
| iPhone | Sources/SonoKeepAudio/iOS/MobileAudioEngine.swift:1809 | iPhone Speaker | Name of the output (player, Signal Path, EQ per output) while the system reports none; also line 1374 |
| iPhone | iOS/Sources/Playback/MobileAlbumSessionController.swift:348 | Lossless Direct | Album session; only on claude/all and claude/audiophile, where the key got lost from both text files. claude/iphone-ipad still has it |

## The iPhone promised DSD and refused it
Settled on claude/iphone-ipad (ea018b3): the app now plays the DSD files it takes in, so the texts stay. Its check on a Mac is still open.

## Sentences the source glues together
Here a translated sentence gets an English word, an internal name or a wrong form put into it, so no translation can make it right (newest Mac work, below Sources/).
| Place | What is put in |
|---|---|
| SonoKeepAudio/Analysis/SpectralIntegrityAnalyzer.swift:807 | “high confidence” |
| SonoKeepCore/Analytics/EditionCompareModels.swift:396; SonoKeepCore/Design/EditionCompareLayout.swift:358 | “louder”, “quieter”: two whole sentences are needed |
| SonoKeepUI/Browser/RecordRackView.swift:503, 504 | “Owned”, “owned physically” |
| SonoKeepUI/Browser/Wave2PowerViews.swift:872 | “percent” |
| SonoKeepUI/Player/Wave4DSPLabView.swift:538 | “ (end cut off)” |
| SonoKeepUI/Settings/RemoteControlSettingsCard.swift:39 | “Running on port …”, “Off” |
| SonoKeepUI/Studio/StudioLook.swift:528 | “playing artwork” |
| SonoKeepMetadata/Media/ArtworkManager.swift:184, 212; SonoKeepMetadata/Workbench/TagWorkbench.swift:427, 794; SonoKeepAudio/Engine/SignalPathBuilder.swift:176–183 | internal names such as frontCover, titleCase, the ReplayGain mode |
| SonoKeepUI/Browser/AlbumGridView.swift:1310, 1312 | “Album Artist”: the words are in the text file but are not looked up |
| SonoKeepUI/Browser/ColumnBrowserView.swift:90, 1538 | a field name in the singular after “All” (“All Genre”) |
| SonoKeepIntegrations/Sync/MacCompanionSyncServer.swift:1915 and 1919 | says it twice: “3 unsupported files not supported” |
| SonoKeepUI/Player/EQAndDSPView.swift:879 | “during Exclusive Output output” |
| SonoKeepUI/Player/ABXComparatorView.swift:664 | “Choose Reference A search” |
| Rarely seen: SonoKeepUI/Player/TransportBarView.swift:1866; SonoKeepUI/Inspector/InspectorDrawerView.swift:3033; SonoKeepUI/Devices/DevicesSyncHubView.swift:1919; iOS/Sources/Playback/QueueAndSavedQueuesSheet.swift:277 | “track”, “lyrics file”, “Device”, “Change” |

Numbers with a point in every language (German, Spanish and French want a comma): SpectralIntegrityAnalyzer.swift:801–806 and 1048, SonoKeepMetadata/Health/DuplicateQualityRanker.swift:291, SonoKeepCore/Models/Wave2PowerModels.swift:486.

More of the kind “glued together”: SonoKeepUI/Workbench/TagWorkbenchView.swift:474 (“ · Built-in”, “ · Custom”), SonoKeepUI/Workbench/AutoTagWizardView.swift:435 (“ · Dur -”), SonoKeepUI/Player/AirPlayAndVolumeControls.swift:678, iOS/Sources/Remote/StudioLinkConsoleView.swift:1028 (“Mac Output”). One singular sentence for several values: SonoKeepUI/Workbench/LibraryHealthView.swift:671 (folders), SonoKeepUI/Workbench/RipVerificationTabView.swift:128 (“on track 3, 5”).

## One English word in two places that need two translations
One key can hold only one text. Each of these needs a key of its own in one of the two places (for example with `String(localized: "eq.filter", defaultValue: "Filter")`).

| Word | Place that is right now | Place that is wrong now, and what it should say |
|---|---|---|
| Filter (iPhone) | iOS/Sources/Library/SongsListView.swift:820, the list is filtered | iOS/Sources/Playback/PerRouteEQSheet.swift:749, the kind of filter in the equalizer: Filtertyp / Tipo de filtro / Type de filtre / フィルタの種類 / 필터 유형 / 滤波器类型. The Mac's text “Filter Type” has exactly these |
| Scan | SonoKeepUI/Workbench/LibraryHealthView.swift:123, DuplicateQualityMatrixView.swift:614, a button | SonoKeepMetadata/Media/DigitalBookletDiscovery.swift:39, a scanned page: Scan / Escaneo / Numérisation / スキャン画像 / 스캔 이미지 / 扫描件 |
| Match | SonoKeepUI/Playlists/SmartPlaylistEditorSheet.swift:521, “Match all of the following rules” | SonoKeepUI/Workbench/LibraryHealthView.swift:745, head of a column: Treffer / Coincidencia / Correspondance / 一致 / 일치 / 匹配 |
| Back | SonoKeepUI/Chrome/MainWindowView.swift:1468, ImportWizardSheet.swift:862, a button | SonoKeepUI/Inspector/InspectorDrawerView.swift:2823, the back cover beside “Front”: Rückseite / Contraportada / Verso / 裏面 / 뒷면 / 背面 |
| Peak | SonoKeepUI/Workbench/TagWorkbenchView.swift:1739, the peak of the sound | SonoKeepUI/Playlists/ListeningJournalView.swift:91, the hour with the most music: Aktivste Stunde / Hora punta / Heure de pointe / ピーク時間 / 피크 시간 / 高峰时段 |
| Match | SonoKeepUI/Workbench/LibraryHealthView.swift:747 (German) | SonoKeepUI/Playlists/SmartPlaylistEditorSheet.swift:521 in German: Entspricht (then “allen / einer / keiner der folgenden Regeln”) |
| Skipped | SonoKeepUI/Workbench/ImportExportView.swift:980, files left out | ListeningJournalView.swift:148 and iOS/Sources/Ecosystem/MobileRadioAndJournalViews.swift:396, 423, songs passed over. Only French differs: Passé, the number Passés |
| Current | AutoTagWizardView.swift:485, WorkbenchSharedComponents.swift:633, the value of today | SonoKeepUI/Settings/Wave3LibraryManagerView.swift:294, the library in use. Only French differs: Actuelle |
| Style | SmartPlaylistEditorSheet.swift:953, WorkbenchSharedComponents.swift:43, the tag | MenuBarMiniPlayerView.swift:603, CustomisationStudioView.swift:224, the look of the mini player. Only Chinese differs: 样式 |
| Studio | AlbumMetadataEnricher.swift:18, a studio album | iOS/Sources/Settings/MobileAppearanceSettingsView.swift:64, the page for the look of the app. Only Chinese differs: 工作室 |
| Live | AlbumMetadataEnricher.swift:19, a live album | MenuBarMiniPlayerView.swift:148, a radio station, only spoken by VoiceOver. No new key is needed: `String(localized: "LIVE")` has the right words already |
| Loved | iPhone and CarPlay, the list of loved songs | InspectorDrawerView.swift:1482 and 1484, MainWindowView.swift:1577, TransportBarView.swift:421, the state of one song: Favorit / Favorita / Aimé / お気に入り / 좋아요 표시됨 / 已喜爱 |
| Resolution (Mac) | CoverMatchPreviewSheet.swift:324, a picture | CollectionInsightsView.swift:838 and 903, bits and sample rate. Only Japanese and Korean differ: 音質 / 음질 |
| Scanning… | everywhere else, a folder scan | SonoKeepUI/Player/HarmonicDialView.swift:252, progress of “Analyze All”. Only German differs: Wird analysiert … |
| Pattern: | the pattern for file names | SonoKeepUI/Workbench/TagWorkbenchView.swift:1052, a regular expression. Only French differs: Motif : |
| Binary | PreferencesView.swift:2027, the path of a program | SonoKeepMetadata RawTagInspectorCodec.swift:686 and others, not translated at all: Binärdaten / Datos binarios / Données binaires / バイナリデータ / 이진 데이터 / 二进制数据 |

## Too narrow for the translations
Estimated with `check_width.py`, not seen on a screen. No shorter word fits all places of these texts, so the frame has to grow (or `minWidth` in the place of `width`):
| Place | Text | Has | Needs |
|---|---|---|---|
| SonoKeepUI/Settings/PreferencesView.swift:1814, the crossfade value | Off: Desactivado, Désactivé | 46 | 78 |
| SonoKeepUI/Browser/Wave2PowerViews.swift:399, how far apart an artist may come | Off: Desactivado, Désactivé | 58 | 78 |

## Counted twice after a scan
Read in the source, not run: SonoKeepUI/State/AppState.swift:7770–7780 and 7868–7877. An unchanged song that was offline and is back goes into `pendingBatch` (so into `importedCount`) and is added to `skippedUnchangedCount` as well. The message after the scan then names a total that is too high, up to twice the real one when a whole drive comes back.

## Numbers with words around them, never looked up
`shownNumber("…")` and `String(format: "…")` do not look for a translation. Texts with only a unit (dB, kHz, LUFS) are fine as they are; these have words in them. Best: `String(localized: "… \(shownNumber("%.1f", x)) …")`.
| Place (Mac) | Text | What to use |
|---|---|---|
| SonoKeepUI/Insights/EditionComparePanels.swift:927 | Top 0.5 dB: A … · B … | new key “Top 0.5 dB: A %@ · B %@”: Obere 0,5 dB: A %@ · B %@ / 0,5 dB superiores: A %@ · B %@ / 0,5 dB supérieurs : A %@ · B %@ / 上位0.5 dB：A %@ · B %@ / 상위 0.5 dB: A %@ · B %@ / 顶部 0.5 dB：A %@ · B %@ |
| SonoKeepUI/Player/Wave4DSPLabView.swift:271, spoken by VoiceOver | … decibels | the text “%@ decibels” is there in all six languages |
| SonoKeepUI/Chrome/SKTokens.swift:1007 and 1012 | LOSSY? · … kHz, LOSSY · … kHz | “LOSSY?” and “LOSSY” are there; put the number behind them |
| SonoKeepCore/Models/SpectralAndSonicModels.swift:119, 135, 137 | HI-RES ✓, LOSSY · … kHz, LOSSY | “HI-RES” and “LOSSY” are there |
| SonoKeepMetadata/Media/AudioIntegrityVerifier.swift:305 and 362 | Truncated stream: decoded …s vs header …s | new key, one of the details of a damaged file: Unvollständige Datei: %@ s dekodiert, %@ s angegeben / Archivo incompleto: %@ s decodificados de %@ s / Fichier incomplet : %@ s décodées sur %@ s / 途中で切れたファイル：%@秒をデコード（本来は%@秒） / 불완전한 파일: %@초 디코딩됨(원래 %@초) / 文件不完整：已解码 %@ 秒，标称 %@ 秒 |
