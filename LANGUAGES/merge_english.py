#!/usr/bin/env python3
"""merge_english.py ALL.JSON TREE [TREE ...]  - puts work/en/*.jsonl together to english.json. Nothing is applied.
A line: {"id", "form", "new", "why", "translations": {"de": "..."} (only where the translation has to change too)}."""
import json, glob, os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from apply import tokens
from make_parts import ident
from typography import tidy
d = {ident(x): x for x in json.load(open(sys.argv[1], encoding='utf-8'))}; last, out, bad = {}, [], 0
for p in sorted(glob.glob(f'{HERE}/work/en/*.jsonl')):
    for row in open(p, encoding='utf-8'):
        if row.strip(): r = json.loads(row); k = r['id'], r.get('form') or ''; o = last.get(k, {}); last[k] = {**o, 'verdict': '', **r, 'translations': {**o.get('translations', {}), **r.get('translations', {})}}      # what a later line leaves out stays
for (i, form), r in last.items():
    if r.get('verdict') == 'no': continue
    x = d.get(i); en = x and next((f['en'] for f in x['files'].values() if 'en' in f), {'': x['key']}); old = en and en.get(form)
    if not r.get('new'): continue
    r['translations'] = {l: tidy(l, t) for l, t in r['translations'].items() if t}
    r['new'] = re.sub(r"(?<=\w)'(?=\w)", '’', r['new'])
    why = 'unknown id' if not x else 'no such form' if old is None else 'placeholders differ' if tokens(old) != tokens(r['new']) or any(tokens(t) != tokens(old) for t in r['translations'].values()) else ''
    if why: print(i, form, why); bad += 1; continue
    if old == r['new']: continue
    out.append({'files': list(x['files']), 'key': x['key'], 'key_changes': old == x['key'], 'form': form, 'old': old, 'new': r['new'], 'why': r.get('why', ''),
                'translations': r.get('translations', {}), 'places': [f'{p[0]}:{p[1]}' for p in x['places']]})
json.dump(out, open(f'{HERE}/english.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1); print(len(out), 'better originals,', bad, 'problems')
