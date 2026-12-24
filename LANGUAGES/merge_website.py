#!/usr/bin/env python3
"""merge_website.py OVERVIEW.TS  - puts work/<language>/website*.jsonl together to website-changes.json. Nothing is applied.
A line: {"path", "old", "new", "why"}; "old" is the whole text between the quotation marks. The last line for a path wins."""
import json, glob, os, re, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from make_parts import LANGS
from typography import tidy
src = open(sys.argv[1], encoding='utf-8').read(); out, bad = [], 0
start = {l: re.search(r"^  (?:%s|\"%s\"|'%s'): launch" % ((l.lower(),) * 3), src, re.M | re.I).start() for l in LANGS}
hole = lambda s: sorted(re.findall(r'\$\{\w+\}', s))
for l in LANGS:
    end = min([p for p in start.values() if p > start[l]] + [len(src)]); block = src[start[l]:end]; last = {}
    for p in sorted(glob.glob(f'{HERE}/work/{l}/website*.jsonl')):
        for row in open(p, encoding='utf-8'):
            if row.strip(): r = json.loads(row); last[r['path']] = r
    for r in last.values():
        old, new = r['old'], tidy(l, r['new']); n = sum(block.count(q + old + q) for q in '"`')
        why = 'old text found %d times' % n if n != 1 else 'placeholders differ' if hole(old) != hole(new) else 'quotation mark inside' if '"' in new and '"' + old + '"' in block else ''
        if why: print(l, r['path'], why); bad += 1; continue
        if old != new: out.append({'file': 'website/src/data/overview.ts', 'language': l, 'path': r['path'], 'old': old, 'new': new, 'why': r.get('why', '')})
    print(l, sum(c['language'] == l for c in out))
json.dump(out, open(f'{HERE}/website-changes.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1); print(len(out), 'corrections,', bad, 'problems')
