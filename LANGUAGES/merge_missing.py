#!/usr/bin/env python3
"""merge_missing.py ALL.JSON  - puts work/missing-mac.jsonl and missing-iphone.jsonl together to missing.json: words that are shown but never
translated, with translations. work/missing-<language>.jsonl holds a second reader's better ones: {"text", "new", "why"}."""
import glob, json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from apply import tokens
from make_parts import LANGS
from typography import tidy
load = lambda p: [json.loads(r) for r in open(p, encoding='utf-8') if r.strip()] if os.path.exists(p) else []
ch = {(c['file'], c['key'], c['language'], c['form']): c['new'] for c in json.load(open(f'{HERE}/changes.json', encoding='utf-8'))}
known = {}
for x in json.load(open(sys.argv[1], encoding='utf-8')):
    if x['kind'] == 'L': known[x['key']] = {f: {l: ch.get((f, x['key'], l, ''), t.get(l, {}).get('', '')) for l in LANGS} for f, t in x['files'].items()}
out = {}
for app in ('mac', 'iphone'):
    for r in load(f'{HERE}/work/missing-{app}.jsonl'):
        e = out.setdefault(r['text'], {'text': r['text'], 'places': [], 'translations': {}})
        e['places'].append({'app': app, **{k: r[k] for k in ('file', 'line', 'where', 'remark')}}); have = known.get(r['text'])
        if have: e['key_exists'] = [f.split('/')[0] for f in have]
        e['translations'] = {l: tidy(l, t) for l, t in (next(iter(have.values())) if have else r['translations']).items() if t}
for l in LANGS:
    for r in load(f'{HERE}/work/missing-{l}.jsonl'):
        if r['text'] in out: out[r['text']]['translations'][l] = tidy(l, r['new'])
        else: print(l, 'unknown text', r['text'])
for e in out.values():
    for l, t in e['translations'].items():
        if sorted(tokens(t).values()) != sorted(tokens(e['text']).values()): print(l, 'placeholders?', e['text'], '|', t)
json.dump(list(out.values()), open(f'{HERE}/missing.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1); print(len(out), 'texts')
