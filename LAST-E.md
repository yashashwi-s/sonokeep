# Part E: every word, seven languages

Branch `claude/all-wip-words`, from claude/all 92dbad20. Only the values of the texts change: no code, no key, no order.

## Finished
- **English.** More than 900 texts a listener could not understand ("Atomic write failed", "sidecar", "stage", "Inherits tokens") say now what they mean. They were written and read twice in December but never went in. The keys stay as they are, only the shown English changes. Straight quotation marks became curly ones, and spelling is American everywhere.

## Proof
`python3 scripts/check-words.py origin/claude/all`: valid JSON, same keys in the same order, all seven languages filled, same placeholders.

## Open
- The six other languages are being read now.

Not built and not seen on a screen: **only read**. This part has no check of its own.
