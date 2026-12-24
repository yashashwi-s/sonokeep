# For the writers and the second readers

SonoKeep is a native Mac, iPhone and iPad player for music files people own. Its texts should read as if somebody who loves music and writes well had written them in your language. Apple's editors in your country will judge the app by them.

## What you get
Reading lists `parts/<language>/NNN.txt`, about 130 texts each, in the order of the source, so texts that stand together on a screen stand together here. One entry:

    #1a2b3c4d [Mac+iPhone]         id, and in which app it is shown
    en: Double-click track          English (en.plural.one and so on where it has forms)
    fr: Double-clic sur une piste   the text now; fr(Mac) and fr(iPhone) where the two differ
    @ UI/Settings/X.swift:28 ...    where it is shown; ▪ stands for the text itself, ⏎ for a line break

From the place you see what it is: button, menu, title, hint, error, unit. When you doubt, open the file: Mac source in the tree `mac-app` (Sources/SonoKeep<Name>), iPhone in the tree `iphone-ipad` (iOS/). Do not change any of these files.

## What you write
For every part read, one file `work/<language>/NNN.jsonl` (also when it is empty: it shows that the part is read). One line for each correction, nothing for good texts:

    {"id": "1a2b3c4d", "form": "", "new": "the whole new text", "why": "three to eight plain English words"}

`form` is empty for a plain text, otherwise what follows the language in the list: `plural.one`, `sub.count.plural.other`, `set.0`. A plain text with a number that needs singular and plural: two lines with `plural.one` and `plural.other` (only with %lld or %d, exactly one of them; never with %@). The line `why` stays short.
Corrections for things you see later in a part already finished go into `work/<language>/fix-<your part numbers>.jsonl`, same format; the last word counts.
English originals that are unclear, clumsy or inconsistent: `work/<language>/english.jsonl`, lines {"id", "new", "why"}: only real faults. The translation then has to fit the better English.
Words in the source you notice that are shown but not translated: `work/<language>/missing.jsonl`, lines {"file", "line", "text"}.

## Rules
- Placeholders stay exactly: %@, %lld, %1$@, %%, %arg, %#@count@, ${applicationName}. If the order changes, number them all (%2$@ … %1$@). A text that is only `%#@count@` is not touched, its forms are. `%@ tracks` and `1 track` belong together: the number is put in place of %@.
- Correct what is wrong, stiff, literal, inconsistent, too long, or still English. Do not change what is good, and do not swap one good word for another. A change must be plainly better for a native reader. As a rule 5 to 20 of 100 texts need one.
- One thing has one name in the whole app: `words-<language>.md` decides. When you find two names for one thing, take the one in the word list everywhere.
- German uses du, Spanish tú, French vous, Japanese です/ます, Korean 합니다 style, Chinese 你. Menus and buttons the way Apple writes them on the Mac and iPhone today.
- Hints explain, they do not advertise. No exclamation marks. No words of praise that the English does not have.
- Buttons, menus, table heads, chips, segments: not longer than the old text by more than a fifth, rather shorter.
- Typography: „…“ and a space before … in German; « … » and a space before : ; ! ? % in French (the merge makes these spaces non-breaking by itself, so do NOT write lines only for that); «…» in Spanish; full-width ： ； ？ （ ） 、。 in Japanese and Chinese; “…” in Chinese and Korean.
- The singular and the plural of one text have the same placeholders ("%lld Titel", never "Ein Titel"). Tests of the app expect these to stay: German "1 Wiedergabe", "1 von 5 Titeln", "2 Stunden 1 Minute 0 Sekunden"; Spanish "Jazz: 1 pista", "1 de 5 pistas", "1 pista, 2 discos"; French "1 sélectionné", "1 piste sur 5", "0 seconde".
- A text that starts or ends with a space or a line break keeps it. Look at the place: some texts are parts of a sentence or are compared with other text.
- Formats and names stay: FLAC, ReplayGain, CUE, Last.fm, AirPlay, Studio Pass and so on. `Android (Coming Soon)` stays as it is.
- Errors say what happened and what one can do. No fear, no jargon where a normal word exists. But experts read the sound pages: the right term there.
- No other models, nothing is pushed, committed or written outside `LANGUAGES/work/<language>/` and `LANGUAGES/words-<language>.md`.

## Limits
Run `bash scripts/board/limits.sh` at the start, before each third part and at the latest every 20 minutes. At WAIT or STOP: finish the file you are in, report in three lines (which parts are read, how many corrections, what is open) and end. At SLOW go on with your own part.

# For the second reader
You get only new texts and their places (`second/<language>-N.txt`), not the old texts and not the reasons. Do not look the reasons up in `work/`. Read each text as a native speaker who uses the app: does it sound natural, is it right for the English, does it fit the place (button, menu, title, hint, error), does it keep to `words-<language>.md`?
Write only what you do not agree with to `work/<language>/second.jsonl`, one line each:

    {"id": "1a2b3c4d", "form": "", "verdict": "better", "new": "the whole better text", "why": "short, in English"}
    {"id": "1a2b3c4d", "form": "", "verdict": "no", "why": "short, in English"}

`better`: the text is not good and you have a plainly better one. `no`: it is wrong or unnatural and you have no better one; then the old text stays. Taste alone is no reason. If only the Mac or the iPhone text is meant, add "app": "Mac" or "iPhone".
