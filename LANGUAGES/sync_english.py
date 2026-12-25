#!/usr/bin/env python3
"""sync_english.py ALL.JSON  - run last. The translations in english.json get what later readers (work/<language>/last-zz*.jsonl) decided."""
import glob, json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from make_parts import ident, LANGS
late = {(l, r['id'], r.get('form') or '') for l in LANGS for p in glob.glob(f'{HERE}/work/{l}/last-zz*.jsonl') for r in map(json.loads, filter(str.strip, open(p, encoding='utf-8'))) if not r.get('app')}
ids = {}
for x in json.load(open(sys.argv[1], encoding='utf-8')): ids.setdefault(x['key'], []).append(ident(x))
new = {(c['key'], c['language'], c['form']): c['new'] for c in json.load(open(f'{HERE}/changes.json', encoding='utf-8')) if 'taken back' not in c['why']}
P = f'{HERE}/english.json'; E = json.load(open(P, encoding='utf-8')); n = 0
for e in E:
    for l, t in e['translations'].items():
        s = new.get((e['key'], l, e['form']))
        if s and s != t and any((l, i, e['form']) in late for i in ids.get(e['key'], [])): e['translations'][l] = s; n += 1
json.dump(E, open(P, 'w', encoding='utf-8'), ensure_ascii=False, indent=1); print(n, 'translations brought up to date')
