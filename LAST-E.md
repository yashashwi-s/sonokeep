# Part E: every word, seven languages

Branch `claude/all-wip-words`. Only texts change: no code, no key renamed or removed, same order.

## State on 1 January, 19:05
- **Already in the finished forty-ninth version (5b638639):** everything up to 0ba5e1fd, described under "Afternoon".
- **New this evening, NOT in that version and never built:** the commits after it, based on claude/all 82f6dddb. Take the newest state of the branch as one piece, together with the next full check. The finished version does not need it.

## Evening
- In the afternoon about 2,000 English texts became plainer, but many translations still followed the old English ("transfer" for a sync, "database" for the library, ZIP error codes, "100 % offline & private"). One reader per language read all of these (about 2,000 each), and all short labels with a long translation.
- About 2,050 corrections: German 320, Spanish 253, French 455, Japanese 270, Korean 480, Chinese 280. Second readers read every one: 21 were taken back and about 75 written better. About 15 more in several languages were made at the end without a second reader.
- Wrong in meaning before, among others: Spanish, loop point back and forward could be read the other way round.
- Six English leftovers, among them: undoing a move now names "Snapshots & Undo", and "no more recordings" could be read as "no others".
- Permission texts and Siri phrases in seven languages: read, no language missing, nothing wrong. One small gap is in the list below.
- `LAST-E-NEXT.md`: texts that stay English in every language because the code has to change first, with the place and, where a new text is needed, all seven languages. The most visible: "Add to SonoKeep" in the iPhone's share sheet, and the reason why raw tags cannot be edited.

## Proof of the evening
- `python3 scripts/check-words.py origin/claude/all`: 86,651 texts, 0 problems.
- The test that sentences call buttons and pages by their names was rebuilt without a Mac: all ten sentences pass.
- No test in the repository contains one of the replaced texts word by word (searched by script).
- Nothing was built, and nobody has seen the new texts on a screen. Some German, Spanish, French and Korean labels are longer now, for example "Umgewandelte Dateien löschen" instead of "Cache leeren" (converted files on the Mac).

# Afternoon (in the forty-ninth version)

## Finished
- **All texts of both apps** (10,138 different ones) were read in their place in the code in German, Spanish, French, Japanese, Korean and Simplified Chinese by one reader each. A second reader went through every correction and took back what was wrong. About 90 to 150 texts were corrected in each language: wrong meanings, two names for one thing, stiff sentences, translations that still followed an old English text.
- **English.** About 2,000 texts say in plain words what they mean. Before: "Atomic write failed", "No tracks in scope", "Inherits %@ defaults", "ZIP Central Directory entry truncated". About 900 of them were written and read twice in December and had never gone in. The rest is from today. Two fresh readers then tried to disprove all new English against the code: 46 objections, all taken in (for example, a skipped radio song leaves the station and only similar ones get rarer; that was wrong in all seven languages). Names of pages and functions stay. Only the shown English changes, the keys in the code stay.
- **Seven messages stood in English or were missing** in one of the two files. Three on the Mac (conversion and loudness in the App Store version) and four on the iPhone (two words of the key check, two notes about M4A and RF64 files) have all seven languages now. These are the only new keys.

## Proof
- `python3 scripts/check-words.py origin/claude/all` (new, runs without a Mac): valid JSON, no key gone, same order, seven languages filled, same placeholders, singular and plural alike, none of the words Apple refuses.
- The app's own two tests of the texts (placeholders, and names of buttons inside sentences) were rebuilt without a Mac and pass.
- English texts that the iPhone tests compare word by word were left as they are (five places).

## Only read, not seen
This was built and tested as part of the forty-ninth version, but nobody has looked at the new texts on a screen. Worth a look for the length: Sound & EQ, Workbench ▸ Duplicates, Travel Vault, the Studio on the iPhone.

## Open, for the next version (needs a second key in the code)
One English key has two meanings, so some languages are wrong in one place:
- "Peak": the busiest hour in the Listening Journal, and the signal peak in the ReplayGain table.
- "Scan": a button, and a scanned page of a booklet.
- "Skipped": songs skipped while listening, and files left out of an import (French).
- "Match": the start of "Match all of the following rules", and a table head (German).
- `waveM.deck.target` on the iPhone: the tuning switch, and the choice of a loop point.
- "No Recent Songs" in CarPlay means recently added songs.
