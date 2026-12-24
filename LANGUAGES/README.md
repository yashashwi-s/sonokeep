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
The ids stay the same, but new texts shift the parts: to go on, compare ids, not part numbers. The parts of 24 December come from mac-app 5c41c28, iphone-ipad 649a490, sound-library ffe4d48, main 469e274.

## Unfinished work on other branches
None.

## Where things stand
All six languages are read once; German, Spanish, French, Japanese and Korean twice. Tried on copies of the three branches on 24 December: about 13,950 places are put in, 45 to 91 are skipped because the text is new or gone there, and the check finds no problem.
Open: second reader for Chinese; an own pass over the English originals (`english.json`); the website (`website-changes.json`); texts that were added on the branches since 24 December, 17:50 (compare ids).
