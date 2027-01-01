# Part E: every word, seven languages

Branch `claude/all-wip-words`, from claude/all 92dbad20. Only texts change: no code, no key renamed or removed, same order. Take the newest state of the branch, not single commits.

## Finished
- **All texts of both apps** (10,138 different ones) were read in their place in the code in German, Spanish, French, Japanese, Korean and Simplified Chinese by one reader each. A second reader went through every correction and took back what was wrong. About 90 to 150 texts were corrected in each language: wrong meanings, two names for one thing, stiff sentences, translations that still followed an old English text.
- **English.** About 2,000 texts say in plain words what they mean. Before: "Atomic write failed", "No tracks in scope", "Inherits %@ defaults", "ZIP Central Directory entry truncated". About 900 of them were written and read twice in December and had never gone in. The rest is from today. Two fresh readers then tried to disprove all new English against the code: 46 objections, all taken in (for example, a skipped radio song leaves the station and only similar ones get rarer; that was wrong in all seven languages). Names of pages and functions stay. Only the shown English changes, the keys in the code stay.
- **Seven messages stood in English or were missing** in one of the two files. Three on the Mac (conversion and loudness in the App Store version) and four on the iPhone (two words of the key check, two notes about M4A and RF64 files) have all seven languages now. These are the only new keys.

## Proof
- `python3 scripts/check-words.py origin/claude/all` (new, runs without a Mac): valid JSON, no key gone, same order, seven languages filled, same placeholders, singular and plural alike, none of the words Apple refuses.
- The app's own two tests of the texts (placeholders, and names of buttons inside sentences) were rebuilt without a Mac and pass.
- English texts that the iPhone tests compare word by word were left as they are (five places).

## Safe for 1.1
Everything on the branch, as one piece, after a green check on the Mac and the iPhone.

## Only read, not seen
Nothing was built, and nobody has seen the new texts on a screen. Worth a look for the length: Sound & EQ, Workbench ▸ Duplicates, Travel Vault, the Studio on the iPhone.

## Open, for the next version (needs a second key in the code)
One English key has two meanings, so some languages are wrong in one place:
- "Peak": the busiest hour in the Listening Journal, and the signal peak in the ReplayGain table.
- "Scan": a button, and a scanned page of a booklet.
- "Skipped": songs skipped while listening, and files left out of an import (French).
- "Match": the start of "Match all of the following rules", and a table head (German).
- `waveM.deck.target` on the iPhone: the tuning switch, and the choice of a loop point.
- "No Recent Songs" in CarPlay means recently added songs.
