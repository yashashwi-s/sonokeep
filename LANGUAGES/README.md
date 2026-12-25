# Six languages

Corrections for the German, Spanish, French, Japanese, Korean and Simplified Chinese texts. Nothing here changes the app by itself.

- `words-<language>.md`: one name for each thing.
- `changes.json`: all corrections (made by `merge.py`, do not edit by hand).
- `apply.py`: `python3 LANGUAGES/apply.py TREE` reports, with `--write` it puts them in. Only where the old text is still there.
- `english.json`: better English originals, not applied. `missing.md`: words shown but never translated. `website-changes.json`: the website, not applied.
- `check_tree.py TREE`: the app's own test of the translations, without a Mac. `make_second.py`: lists for a second reader.
- `writers.md`: the rules for writers and second readers. `work/<language>/NNN.jsonl`: what each writer found; a file means that part is read.

## How to go on
    for b in mac-app iphone-ipad sound-library; do mkdir -p T/$b; git archive origin/claude/$b Sources iOS Packaging | tar x -C T/$b; done
    git archive origin/main Sources iOS Packaging | tar x -C T/main      (after mkdir)
    python3 -I LANGUAGES/make_lists.py T T/mac-app T/iphone-ipad T/sound-library T/main      makes T/all.json
    python3 -I LANGUAGES/make_parts.py T/all.json T/parts      makes the 73 parts for each language
    python3 -I LANGUAGES/merge.py T/all.json      makes changes.json
    python3 LANGUAGES/make_earlier.py      always after merge.py: our own earlier corrections, which some branches already took
The ids stay the same, but new texts shift the parts: to go on, compare ids, not part numbers. The parts of 24 December come from mac-app 5c41c28, iphone-ipad 649a490, sound-library ffe4d48, main 469e274.

## Unfinished work on other branches
None.

## The other scripts
`make_twins.py` same English, different translation. `make_quotes.py` hints that name a button by another name than the button has. `merge_english.py`, `merge_missing.py` and `merge_website.py` make `english.json`, `missing.json` and `website-changes.json`. `from_english.py` puts the translations written for the clearer English into the main list too, because nobody who uses the app in German sees the English. Order: merge_english, from_english, merge, make_earlier, sync_english, merge_missing. `sync_english.py` brings later decisions into `english.json`. `check_width.py` estimates which texts are wider than their frame. `check_branches.py` lists texts that differ between branches after all corrections (the reading lists show only the first branch).
A reader's file `last-NAME.jsonl` gets its second reader in `verdict-last-NAME.jsonl`; `last*` files win in alphabetical order, so a newer round takes a name further back (`last-zzzzzz-late` is the newest).

## For the branch that puts everything together
claude/all 0a857c9f has all corrections that fit there except six places. Run `python3 LANGUAGES/apply.py TREE --write` once more.

## Where things stand
25 December, 01:15 (Indian time). Every text of the four branches is read twice in all six languages (mac-app adb4dde, iphone-ipad e66bce4, sound-library 6073018, main 11fe693), names are compared, and all 1,484 texts with a name or number in them were checked beside the source. On copies of the three branches about 16,400 places go in, 117 to 199 are left out because the text is not on that branch, `check_tree.py` finds no problem, a second go changes nothing.
- `english.json`: 844 clearer originals, read twice, not applied. A new English text is a new key in the source and in both text files; `places` lists the lines. Before applying, look for tests that compare the old words, and check the width of “Saved Queues (%lld)”.
- `missing.json`: 172 words never translated, with translations; the source has to be changed as well. `missing.md`: the same as a table, sentences the source glues together, and the promise of DSD on the iPhone that the app does not keep.
- `website-changes.json`: 50 corrections, not applied.
- `work/variants.json`: where the iPhone branch has another old text already.
Open: seeing the texts on a real screen; texts added after the commits above (compare ids).
01:55: 95 texts new since then on mac-app b2b99f5, iphone-ipad 3874171, sound-library 0a1a833, all e2d3add and audiophile 78e4bd6 are read twice (`fix-late.jsonl`, `second-late.jsonl` in `work/<language>/`). At 02:00 no branch had newer texts. The 50 website corrections still fit main and claude/website. The English originals of the 95 new texts were only read beside the translations, not worked through for english.json.


03:00: only one text was new on the branches (“Various Artists” on the iPhone, good in all six). Texts that belong together and 361 words used in several places were compared: 30 corrections in `work/<language>/last-zz-pairs.jsonl`. **Open: no second reader has seen these yet** (the limits allowed no new subagents). Three words that need a second key are at the end of `missing.md`.
Trees in this order: mac-app, iphone-ipad, sound-library, main, audiophile, all. Never claude/all first: it already has our corrections, and merge.py would take them for the old texts.

05:45: third reading by new readers of all 10,044 texts in all six languages, with the corrections in (`last-zzz-third`, `last-zzzz-rest-1` and `-2`, `last-zzzzz-names` and `-scan`, `last-zzzzzz-late`), each file with its second reader. The 30 corrections of 03:00 have a second reader now. Read up to mac-app c33dc75, iphone-ipad d9a1900, sound-library d8a7783, main 11fe693, audiophile 3a47acf, all 394a8fe. The website branch has new comparison pages, but only in English; the 50 website corrections still fit.
The 45 texts that still differ between the branches are almost all buttons the iPhone work shortened on purpose: its text stays.
Open, all in the source: the end of `missing.md` (words that need two keys, frames too narrow, numbers with words around them, songs counted twice after a scan). Nothing has been seen on a real screen.
The captions of the store videos (claude/store 2ba279e) were read too, once: natural in all six languages.

06:00: no new texts on any branch since the third reading (mac-app 9c10c57, iphone-ipad 3c03467, sound-library d8a7783, audiophile 8180d35, all cb6b469, main 11fe693). The corrections were put into copies of the five claude branches again: `check_tree.py` finds no problem. Every text the shared code looks up was compared with both text files: what the iPhone file lacks is used on the Mac only, and what neither has are product names, formats and examples, or is listed in `missing.md` already.
06:10: the two new texts of claude/audiophile 80b4453 (“The headphone correction is not included.”, “Turned down by %@ dB, so that no peak is cut off”) are read by two readers, 7 corrections in `last-zzzzzzz-peaks.jsonl` (now the newest). Tried on copies of the five branches: no problem, a second go changes nothing.
06:55: six new texts (four on audiophile 8095ed7, two on mac-app a21b0d9) are read by two readers, corrections in `last-zzzzzzzz-morning.jsonl` (now the newest). iphone-ipad 530fa90, sound-library 783ebe7 and all 1b6c852 have nothing new. No new untranslated words since 06:00. Tried on copies of the five branches: no problem, a second go changes nothing.
07:00: the English originals of all texts added since 24 December are worked through too: four more proposals (`work/en/zzzz-morning.jsonl`). The hearing-dose footer now says “one seventh of the weekly limit” in de, es, fr, zh-Hans (ja and ko already did).
07:55: three new texts, all on iphone-ipad efd0707 (“Already on your shelf: …”, “iPad Workspace”, “Show”), read in six languages, 3 corrections in `last-zzzzzzzzz-forenoon.jsonl` (now the newest), each with a second reader. Nothing new on mac-app ab2e5e6, sound-library 911996c, audiophile 68f256b, all 3dd0c3a, main; no new untranslated words, no new website or store video texts. Tried on copies of all six branches: no problem.
08:55: seven new texts (five on mac-app b7159300, two on iphone-ipad ca5b411a) are read by two readers, 16 corrections in `last-zzzzzzzzzz-noon.jsonl` (now the newest), two better English originals in `work/en/zzzzz-noon.jsonl`. Nothing else new on sound-library 235d5aea, audiophile d19a738b, all 855235e4, main; no new untranslated words; the 50 website corrections still fit. Tried on copies of all six branches: no problem.
10:25: one new text (audiophile 4bf95de7, the equalizer that makes music louder), corrected in fr, ja, ko in `last-zzzzzzzzzzz-louder.jsonl` (now the newest); a second reader agrees with all six languages. Nothing new on mac-app 37fa1510, iphone-ipad e4dc09bb, sound-library 007eb64e, audiophile b914f090, all e6c4bb7f, main; no new untranslated words, no new captions in the store videos. Tried on copies of all branches: no problem.
11:00: five new texts (three on mac-app ea55a0e9: the CUE time that cannot be read, two about duplicates left in place; two on iphone-ipad cac57c7b “B has to come after A.” and “Redo”) are read in six languages, 8 corrections in `last-zzzzzzzzzzzz-drives.jsonl` (now the newest) and two French spaces; a second reader agrees with all 30 translations. The Korean “%@는” in the two texts about duplicates needs our “트랙 %@개” for the count, so put all corrections in together. Nothing new on sound-library 888eeabe, audiophile 971fae74, all 0a857c9f, main; no new untranslated words. Tried on copies of all six branches: no problem, a second go changes nothing. On the combined branch six places are still to go in.
12:00: twelve new texts (seven on mac-app 18b24d99: removing a library, the card near the pointer with its new shortcut; five on iphone-ipad 42a23349: replacing a preset, turning off scrobbling, a shelf file without copies) are read in six languages, corrections in `last-zzzzzzzzzzzzz-libraries.jsonl` (now the newest); a second reader agrees with all of them. “Removed” on the Mac is now said of a library only, so Spanish and French have the feminine singular. mac-app translated “Open Live Customisation Studio…” itself: our names stay, the old text of the other branches is in `variants.json`. One better English original (`work/en/zzzzzz-libraries.jsonl`). Nothing new on sound-library ae702f3b, audiophile 52dcf14d, all 1d2f3c84, main; no new untranslated words, no new website texts. Tried on copies of all six branches: no problem, a second go changes nothing. On the combined branch eleven places are still to go in.
13:00: 80 new texts, all on iphone-ipad 40a856aa, are read in six languages, 111 corrections in `last-zzzzzzzzzzzzzz-iphone.jsonl` (now the newest), points of the second readers already in them. Not taken over: names compared with the uncorrected files (智能淡入淡出, ‘이전/다음 노래’, Ambiente are our names). German says “wischen” for swipe everywhere now. Three better English originals (`work/en/zzzzzzz-iphone.jsonl`), two old German iPhone texts in `variants.json`. Nothing new on mac-app b832285f, sound-library e50d41f2, audiophile, all, main and the five neon branches; no new untranslated words. Tried on copies of all six branches: no problem, a second go changes nothing. On the combined branch 22 places are still to go in. Open: the exact name of “Media & Apple Music” in the iPhone's Settings is confirmed for Chinese only.
