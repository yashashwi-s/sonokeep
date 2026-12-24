#!/usr/bin/env python3
"""make_twins.py ALL.JSON OUT  - with the corrections in: texts whose English is the same (apart from capitals, "…", ":" and ".")
but whose translations differ, for a last look at "one thing has one name"."""
import collections, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_parts import ident, one, SHORT, LANGS
new = {(c['file'], c['key'], c['language'], c['form']): c['new'] for c in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'changes.json')))}
norm = lambda s: re.sub(r'[\s.:…!?：。，]+$', '', s).strip().lower()
d = json.load(open(sys.argv[1])); os.makedirs(sys.argv[2], exist_ok=True)
for l in LANGS:
    g = collections.defaultdict(lambda: collections.defaultdict(list))
    for x in d:
        for f, t in x['files'].items():
            old = t.get(l, {}).get(''); 
            if old is None: continue
            now = new.get((f, x['key'], l, ''), old); en = t.get('en', {}).get('', x['key'])
            g[norm(en)][norm(now)].append((ident(x), SHORT[f], en, now, x['places'][0] if x['places'] else ('?', 0, '')))
    rows = []
    for e, v in sorted(g.items()):
        if len(v) < 2: continue
        r = ['== ' + e[:120]]; seen = set()
        for t in v.values():
            for i, app, en, now, p in t:
                if (i, now) in seen: continue
                seen.add((i, now)); r.append(f"#{i} [{app}] {one(en)} → {one(now)}   @ {p[0].replace('Sources/', '')}:{p[1]} {p[2][:80]}")
        rows.append('\n'.join(r))
    open(f'{sys.argv[2]}/{l}.txt', 'w').write('\n\n'.join(rows) + '\n'); print(l, len(rows))
