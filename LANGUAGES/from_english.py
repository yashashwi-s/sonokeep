#!/usr/bin/env python3
"""from_english.py ALL.JSON  - the translations written for the clearer English texts are better beside the old English too, because a person who
uses the app in German never sees the English. Puts them into work/<language>/last-z-english.jsonl. work/en/keep.json lists the ones left out."""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from make_parts import ident, LANGS
D = {}
for x in json.load(open(sys.argv[1], encoding='utf-8')): D.setdefault(x['key'], []).append(x)
keep = {tuple(k) for k in json.load(open(f'{HERE}/work/en/keep.json'))} if os.path.exists(f'{HERE}/work/en/keep.json') else set()
rows = {l: [] for l in LANGS}
for c in json.load(open(f'{HERE}/english.json', encoding='utf-8')):
    x = next(x for x in D[c['key']] if x['kind'] == 'L' or len(D[c['key']]) == 1)
    for l, t in c['translations'].items():
        if (ident(x), l) in keep: continue
        have = set().union(*(f.get(l, {}) for f in x['files'].values())); form = c['form']
        if form not in have:
            if form == 'plural.other' and '' in have and l in ('ja', 'ko', 'zh-Hans'): form = ''
            elif form == 'plural.one' and have == {''}and l in ('ja', 'ko', 'zh-Hans'): continue
            elif not form and 'plural.other' in have: print(l, ident(x), 'has singular and plural:', t); continue
            elif not (form.startswith('plural.') and have == {''}): print(l, ident(x), 'no form', form, sorted(have)); continue
        rows[l].append({'id': ident(x), 'form': form, 'new': t, 'why': 'clearer: ' + c['why']})
for l, r in rows.items():
    open(f'{HERE}/work/{l}/last-z-english.jsonl', 'w', encoding='utf-8').write(''.join(json.dumps(q, ensure_ascii=False) + '\n' for q in r)); print(l, len(r))
