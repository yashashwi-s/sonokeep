#!/usr/bin/env python3
"""make_earlier.py  - run after merge.py. Some branches took an earlier state of changes.json. This writes into every correction
which texts of ours stood at its place before ("earlier"), read from the history of this branch, so that apply.py replaces them
too, and adds the corrections taken back since ("the earlier correction is taken back")."""
import json, os, subprocess
P = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'changes.json')
git = lambda *a: subprocess.run(['git', '-C', os.path.dirname(P), *a], capture_output=True, text=True, check=True).stdout
spot = lambda c: (c['file'], c['key'], c['language'], c['form'])
TAKEN = 'the earlier correction is taken back'

now = [c for c in json.load(open(P, encoding='utf-8')) if c['why'] != TAKEN]
for c in now: c.pop('earlier', None)
at = {spot(c): c for c in now}; places = {k[:3] for k in at}
before, first = {}, {}
for commit in git('log', '--format=%H', '--', 'changes.json').split():      # newest first, so the oldest "old" stays
    for c in json.loads(git('show', commit + ':LANGUAGES/changes.json')):
        if c['why'] == TAKEN: continue
        for t in (c['new'], *c.get('also', {}).values()): before.setdefault(spot(c), {})[t] = None
        if not c.get('split'): first[spot(c)] = c
for (f, key, l, form), texts in list(before.items()):      # one text in the place of two forms that said the same
    if form.startswith('plural.') and (f, key, l, '') in at: before.setdefault((f, key, l, ''), {}).update(texts)
n = back = 0
for k, texts in before.items():
    c = at.get(k)
    if c:
        rest = [t for t in texts if t not in (c['new'], c['old']) and t not in c.get('also', {}) and t not in c.get('also', {}).values()]
        if rest: c['earlier'] = rest; n += 1
    elif k in first and k[:3] not in places:      # another form of the same text is corrected now: leave it alone
        o = first[k]; rest = [t for t in texts if t != o['old']]
        if rest: now.append({**{x: o[x] for x in ('file', 'key', 'language', 'form')}, 'old': rest[0], 'new': o['old'], 'why': TAKEN, 'earlier': rest[1:]}); back += 1
json.dump(now, open(P, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print(n, 'places had an earlier correction,', back, 'are taken back,', len(now), 'in all')
