#!/usr/bin/env python3
"""make_second.py ALL.JSON OUT LANGUAGE  - only the new texts with their places, for the second reader."""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_parts import ident, one, SHORT
src, out, lang = sys.argv[1:4]
new = {}
for c in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'changes.json'))):
    if c['language'] == lang and c['why'] != 'typography only': new.setdefault(c['key'], {}).setdefault((c['form'], c['new']), []).append(SHORT[c['file']])
rows = []
for x in json.load(open(src)):
    if x['key'] not in new: continue
    if not any(new[x['key']][k] and any(SHORT[f] in new[x['key']][k] for f in x['files']) for k in new[x['key']]): continue
    r = [f"#{ident(x)}", 'en: ' + one(next(iter(x['files'].values())).get('en', {'': x['key']}).get('', x['key']))]
    r += [f"{lang}{'.' + f if f else ''} [{'+'.join(a)}]: {one(t)}" for (f, t), a in new[x['key']].items()]
    r += [f"@ {p[0].replace('Sources/', '').replace('SonoKeep', '')}:{p[1]} {p[2].replace(chr(34) + x['key'] + chr(34), '▪')[:85]}" for p in x['places'][:1]]
    rows.append('\n'.join(r))
os.makedirs(out, exist_ok=True); n = 220
for i in range(0, len(rows), n): open(f'{out}/{lang}-{i // n + 1}.txt', 'w').write('\n\n'.join(rows[i:i + n]) + '\n')
print(lang, len(rows), 'texts')
