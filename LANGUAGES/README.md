# Six languages

Corrections for the German, Spanish, French, Japanese, Korean and Simplified Chinese texts. Nothing here changes the app by itself.

- `words-<language>.md`: one name for each thing.
- `changes.json`: all corrections (made by `merge.py`, do not edit by hand).
- `apply.py`: `python3 LANGUAGES/apply.py TREE` reports, with `--write` it puts them in. Only where the old text is still there.
- `english.json`: better English originals, not applied. `missing.md`: words shown but never translated. `website-changes.json`: the website, not applied.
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
