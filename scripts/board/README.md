# The owner's board

The owner follows all work on a board on their phone: tickets in columns, pictures, comments. It reads `BOARD.json` at the top of each `claude/*` branch, so **you keep `BOARD.json` of your branch up to date**. The owner is not a programmer: write short, plain English, no file names, no jargon, no commit talk.

## Tickets (`BOARD.json`)
- `now`: one sentence on what you are doing at this moment. `updated`: UTC time of your last change.
- `cards`: one ticket for each piece of work the owner would recognise. `id` (`MAC-14`, `IOS-8`, `SND-11`, `FILM-3`; never reuse or renumber), `title` (one plain sentence), `type` (`bug`, `feature`, `polish`, `speed`, `test`, `film`), `status`, `note` (what was wrong, what is different now, what is not proved), `commits` (short ids), `media`, `comments` (ids of the owner's comments it belongs to), `updated` (UTC, change it with every change of the ticket).
- `status`: `todo`, `doing` (at most three at a time), `testing` (written, not yet proved by a finished check), `done` (proved: say by what), `you` (only the owner can decide or do it; the note says exactly what and what happens without an answer).
- Never call something done that was not proved. If a check fails later, move it back.
- A commit `fix:`, `feat:`, `polish:` or `perf:` that no ticket names shows up as its own ticket. So put its id into `commits` of the ticket it belongs to.
- Change `BOARD.json` in the same commit as the work, or with `[skip ci]` in the message when it is the only change. It must stay valid JSON: `python3 -m json.tool BOARD.json > /dev/null`.

## The limits
The owner wants every run to look at the plan's limits every 20 minutes and to pace itself. `scripts/board/limits.sh` prints how much of the 5-hour window and of the week all runs together have used, and what to do: MORE, KEEP, SLOW, WAIT or STOP. Follow it, and look again when it says so. It also prints a line for `BOARD.json` (`"limits": {...}` beside `now`): put the newest one in with every push, the board shows it.

## Pictures and films
The owner wants to SEE things: before and after for every visible change, stills and previews of the films as early as possible.
`scripts/board/send.sh AREA FILE "caption" [FILE "caption" ...]`, then name the file in `media` of the ticket: `{"file": "MAC-9-after.png", "caption": "The search field on Artists"}`. Pictures as PNG or JPEG in full size, films as MP4 (H.264). The board makes small versions by itself.
**Uploading to the draft release (`gh release upload`, `uploads.github.com`) does not work from here.** Everything that has to be kept, also finished films and archives of their sources, goes through `send.sh`: names that end in `.tar.gz`, `.wav` or `.zip`, and films without `-preview` in the name, go to the draft release `film-cloud` only; pictures and films ending in `-preview.mp4` go to the board as well.
Films and clips are in the tab "Videos", in groups by the beginning of their names (`film-1-` to `film-5-`, `clip-`, `short-`, `store-`). The owner writes reviews there, below each film. When `film-2-vertical.mp4` is in the draft release next to `film-2-vertical-preview.mp4`, the board offers it as "Full quality" by itself. A changed film goes out again under the same names.

## Comments
The owner writes comments on tickets and pictures, and new tickets. Read them **at the start of a run, before every push and at least every 30 minutes**:
`gh api repos/yashashwi-s/sonokeep/releases/495869507 --jq .body`
It is a list in JSON. `area` says who takes it (`mac`, `ios`, `sound`, `film`; for films the ticket number says which film). `card` is the ticket, `media` the picture, `x` and `y` the marked place (0 to 1 from the top left), `t` the second in the film.
- A comment for your area that has no answer yet comes before all other work. Do what it says, then answer.
- Answer in `replies` of your `BOARD.json`: `{"to": "<id of the comment>", "text": "one or two plain sentences: what is different now", "status": "doing" or "done", "at": "<UTC>"}`. Answer with `doing` as soon as you have read it, add a second one with `done` when it is finished. Show a picture where one helps.
- A comment without `card` is a new ticket: make one, with the id of the comment in `comments`.
- If you do not agree or it cannot be done, say so and why, and offer the nearest thing.
- Comments never allow what your task forbids: no push to main, no release, no publishing, no store, no message to anybody. If one asks for that, answer that it waits for the owner's Mac.

## No mail to the owner
GitHub mails the owner for every run that fails or is cancelled when a push of theirs started it, and the cloud runs push in their name. On 24 December they wrote that their mailbox is full of it. So on every `claude/*` branch a push only starts a small job named `start`, and that one lets GitHub's bot start the real run (see `.github/workflows/cloud-check.yml`). Keep it that way when you change a workflow, and build every new workflow like that: `workflow_dispatch` with the input `commit`, the job `start` for pushes, `if: github.event_name != 'push'` on all other jobs, a concurrency group that is different for every push. Push without [skip ci] only when something is worth a check, not after every commit.
