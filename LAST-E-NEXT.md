# For the next version: texts that stay English because the code must change first
Method: both InfoPlist.xcstrings and both AppShortcuts.xcstrings read in full, seven languages. All Swift literals of Sources/ and iOS compared by script with the catalogue of that app (Localizable.xcstrings), hits read at the place. Nothing built or run.

## Part 1: Info.plist and Siri

Clean: no language missing, every `${…}` correct, keys and English texts equal to Info.plist / iOS/project.yml / scripts/package-app.sh, Siri phrases equal to the `phrases:` in Swift, words equal to Localizable.xcstrings (Inbox, Year in Review, Sleep Timer, Queue, Love, Bookmark, EQ).

### 1.1 Share sheet name is English in all languages (confirmed in the project; not seen on a device)
File: iOS/ShareExtension/Info.plist and iOS/project.yml:293, key `CFBundleDisplayName`, old "Add to SonoKeep".
Why: this is the name under the icon in the share sheet. The target SonoKeepShareExtension takes only Localizable.xcstrings as a resource, no InfoPlist.xcstrings. iOS reads a localized display name only from InfoPlist.strings of the extension itself.
Fix: new file iOS/ShareExtension/InfoPlist.xcstrings with key `CFBundleDisplayName` (`path: ShareExtension` in project.yml picks it up):
- en: Add to SonoKeep
- de: Zu SonoKeep hinzufügen
- es: Añadir a SonoKeep
- fr: Ajouter à SonoKeep
- ja: SonoKeepに追加
- ko: SonoKeep에 추가
- zh-Hans: 添加到 SonoKeep

### 1.2 iPhone: local network text leaves out radio stations (minor, all seven languages)
File: iOS/Sources/Resources/InfoPlist.xcstrings (+ Info.plist, project.yml:89), key `NSLocalNetworkUsageDescription`.
Why: the iPhone app plays stations on the own network too (InternetRadioService.swift:273 allows IP and .local addresses). The Mac text names them. Only the end changes:
- en: old "connect to local music servers." → "connect to local music servers and radio stations."
- de: old "sich mit lokalen Musikservern zu verbinden." → "sich mit lokalen Musikservern und Radiosendern zu verbinden."
- es: old "conectarse a servidores de música locales." → "conectarse a servidores de música y emisoras de radio locales."
- fr: old "se connecter à des serveurs de musique locaux." → "se connecter à des serveurs de musique et des stations de radio locaux."
- ja: old "ローカルのミュージックサーバへの接続のために" → "ローカルのミュージックサーバやラジオ局への接続のために"
- ko: old "로컬 음악 서버에 연결하기 위해" → "로컬 음악 서버와 라디오 방송국에 연결하기 위해"
- zh-Hans: old "以及连接到本地音乐服务器。" → "以及连接到本地音乐服务器和电台。"

## Part 2: shown, but no entry (all Mac; file Sources/SonoKeepApp/Resources/Localizable.xcstrings)

These are plain Swift `String`s, so a catalogue entry alone changes nothing: the code must use `String(localized:)`.

### 2.1 Tag Workbench, no tracks: Sources/SonoKeepUI/Workbench/TagWorkbenchView.swift:355
`Text("No tracks in scope (\(scope == .selected ? "Selected" : "Current View")).")`: the sentence is translated, the word in brackets is not. German shows "Hier sind keine Titel (Selected)."
Second fault there: with scope "Library" (.entireLibrary) the bracket also says "Current View".
Fix: `String(localized: "Selected")`, `String(localized: "Current View")`, and "Library" (key exists) for the third case. New keys:
- `Selected`: en Selected | de Ausgewählt | es Selección | fr Sélection | ja 選択中 | ko 선택됨 | zh-Hans 已选
- `Current View`: en Current View | de Aktuelle Ansicht | es Vista actual | fr Vue actuelle | ja 現在の表示 | ko 현재 화면 | zh-Hans 当前视图

### 2.2 Integrity check, song cut off: Sources/SonoKeepMetadata/Media/AudioIntegrityVerifier.swift:308 and :366
`detail: String(format: "Truncated stream: decoded %.1fs vs header %.1fs", …)`. Shown in AudioIntegrityVerifierView.swift:101 and in the vault list, PressingForensicsView.swift:586. All other results of the same check are translated.
Fix: `String(localized: "Truncated stream: decoded \(shownNumber("%.1f", a)) s vs header \(shownNumber("%.1f", b)) s")`
Key: `Truncated stream: decoded %@ s vs header %@ s`
- en: Cut off: only %@ of %@ seconds are there
- de: Abgeschnitten: nur %@ von %@ Sekunden vorhanden
- es: Cortado: solo hay %@ de %@ segundos
- fr: Coupé : seulement %@ secondes sur %@
- ja: 途中で切れています：%2$@秒のうち%1$@秒のみ
- ko: 잘림: %2$@초 중 %1$@초만 있음
- zh-Hans: 文件不完整：%2$@ 秒中仅有 %1$@ 秒

### 2.3 Raw Tag Inspector, why a file cannot be edited: Sources/SonoKeepMetadata/Formats/RawTagInspectorCodec.swift
Shown in Wave3RawTagViews.swift:62 (Inspector), :325 (banner), :657 (tooltip on the lock). No sentence of this file is translated.
a) Line 123, seen by everybody in Library Only mode: "Read-Only Library Mode is active. Enable Safe Tag Writing in Settings to edit raw frames."
   No new text needed: `String(localized: "Read-Only Library Mode is active. Enable Safe Tag Writing in Settings.")` exists in seven languages.
b) Line 127, key as Xcode forms it: `%@ containers are inspectable read-only in this build. Byte-preserving raw editing is verified for FLAC, Ogg/Opus, MP3 ID3v2.3/v2.4, MP4/M4A, and APEv2.`
   - en: Raw tags of %@ files can only be viewed. You can edit them in FLAC, Ogg/Opus, MP3 (ID3v2.3/v2.4), MP4/M4A and APEv2.
   - de: Rohtags von %@ lassen sich nur ansehen. Bearbeiten kannst du sie in FLAC, Ogg/Opus, MP3 (ID3v2.3/v2.4), MP4/M4A und APEv2.
   - es: Las etiquetas sin procesar de %@ solo se pueden ver. Puedes editarlas en FLAC, Ogg/Opus, MP3 (ID3v2.3/v2.4), MP4/M4A y APEv2.
   - fr: Les tags bruts de %@ sont en lecture seule. Vous pouvez les modifier en FLAC, Ogg/Opus, MP3 (ID3v2.3/v2.4), MP4/M4A et APEv2.
   - ja: %@の生タグは表示のみ可能です。編集できるのはFLAC、Ogg/Opus、MP3（ID3v2.3/v2.4）、MP4/M4A、APEv2です。
   - ko: %@의 원본 태그는 보기만 할 수 있습니다. 편집은 FLAC, Ogg/Opus, MP3(ID3v2.3/v2.4), MP4/M4A, APEv2에서 가능합니다.
   - zh-Hans: %@ 的原始标签只能查看。可编辑的格式有 FLAC、Ogg/Opus、MP3（ID3v2.3/v2.4）、MP4/M4A 和 APEv2。
c) Line 74, key: `File is offline or unavailable at this path. Connect the volume or relocate the file to inspect raw frames.`
   - en: The file can’t be found. Connect its drive or locate the file to see its raw tags.
   - de: Die Datei ist nicht auffindbar. Schließe ihr Laufwerk an oder suche die Datei, um ihre Rohtags zu sehen.
   - es: No se encuentra el archivo. Conecta su unidad o localiza el archivo para ver sus etiquetas sin procesar.
   - fr: Fichier introuvable. Connectez son disque ou localisez le fichier pour voir ses tags bruts.
   - ja: ファイルが見つかりません。生タグを表示するには、ドライブを接続するか、ファイルの場所を指定してください。
   - ko: 파일을 찾을 수 없습니다. 원본 태그를 보려면 드라이브를 연결하거나 파일 위치를 지정하세요.
   - zh-Hans: 找不到文件。请连接其所在磁盘或重新定位文件，以查看原始标签。
d) Line 62, key: `CUE sub-tracks share a single backing audio file on disk; raw tag editing is disabled to protect the album image.`
   - en: The tracks of a CUE sheet share one audio file, so their raw tags can’t be edited.
   - de: Die Titel eines CUE-Sheets teilen sich eine Audiodatei. Ihre Rohtags lassen sich deshalb nicht bearbeiten.
   - es: Las pistas de una hoja CUE comparten un archivo de audio, así que sus etiquetas sin procesar no se pueden editar.
   - fr: Les morceaux d’une feuille CUE partagent un même fichier audio : leurs tags bruts ne sont pas modifiables.
   - ja: CUEシートの曲は1つのオーディオファイルを共有しているため、生タグは編集できません。
   - ko: CUE 시트의 트랙은 오디오 파일 하나를 함께 쓰므로 원본 태그를 편집할 수 없습니다.
   - zh-Hans: CUE 表中的曲目共用一个音频文件，因此无法编辑其原始标签。
e) Lines 700, 1068, 1527, 1796, 2050, tooltip on the lock ("Binary … preserved verbatim …"): `String(localized: "Binary frame preserved verbatim")` is already used as the fallback in Wave3RawTagViews.swift:657; use that key.
f) The rest are about damaged or unusual files: lines 85, 115, 633, 646, 650, 681, 867–976, 1366, 1372, 1378, 1404, 1742–1765, 2000, 2192, 2204, 2237. Proposal: one sentence for the reader, the technical text to the log. New key `The tags of this file have an unusual or damaged structure. SonoKeep leaves them unchanged.` Not for 85 (read error), 115, 2192, 2204 and 2237 (format is read-only): there text b fits better.
   - en: as the key
   - de: Die Tags dieser Datei sind ungewöhnlich aufgebaut oder beschädigt. SonoKeep lässt sie unverändert.
   - es: Las etiquetas de este archivo tienen una estructura inusual o dañada. SonoKeep no las modifica.
   - fr: Les tags de ce fichier ont une structure inhabituelle ou endommagée. SonoKeep les laisse tels quels.
   - ja: このファイルのタグは構造が特殊か、破損しています。SonoKeepは変更を加えません。
   - ko: 이 파일의 태그는 구조가 특이하거나 손상되었습니다. SonoKeep은 태그를 변경하지 않습니다.
   - zh-Hans: 此文件的标签结构异常或已损坏。SonoKeep 会保持其不变。

### 2.4 Library Health, damaged files: Sources/SonoKeepMetadata/Health/LibraryHealthScanner.swift:68 and :73
The card (LibraryHealthView.swift:427) lists "song: reason" for the first three files. The reason is English: the fallbacks "Flagged corrupt" / "Corrupt container" and every `corruptionReason` set in Formats/ (ID3TagCodec 99, 136, 140, 2295, 2316, 2338; FLACVorbisCodec 783–851; MP4TagCodec 362, 368; RIFFAndDSDCodec 32–1216; OggOpusCodec 83, 124, 300, 429), for example "WAV missing data chunk".
Fix: the reasons are saved with the track, so do not translate them where they are set. Show `String(localized: "Corrupt audio file")` instead, which exists in seven languages (de Beschädigte Audiodatei). No new key.

## Looked at and left out
- DuplicateQualityRanker.swift:431 puts the same English reason into "Corrupt audio file (%@)", but no view was found that shows these warnings.
- iOS: every user-facing string found has an entry. Left without one: numbers with units, product names, names of sample music.
- "Track not found" (MobilePlaybackController.swift:3985): UserFacingErrorFormatter replaces it with a translated sentence.
- "Added to library" / "Already in library (identical audio)" (Wi-Fi transfer): only in the JSON answer, the page never shows it.
- Strings of SignalPathBuilder, AudioUnitChainHost, SafeTagWriter missing in the iOS catalogue: the iPhone app does not use that code path.
- "plain lyrics and synced lyrics" (MobileTagEditorSheet.swift:226): only compared, never shown.
- SessionLineSearch.statusSummary, SoundMapBuilder feature names, "Heard in Full Index": no view reads them.
- ABX protocol: exported text file.
- Fallbacks "lyrics file" (InspectorDrawerView.swift:3213), "Device" (DevicesSyncHubView.swift:1954): the dialog opens only when the name is there.
- File kinds in Info.plist ("Audio File", "SonoKeep Theme", "SonoKeep Layout"): have no translation; whether the system shows them could not be checked here.
