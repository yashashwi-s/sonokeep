#!/usr/bin/env python3
"""merge.py ALL.JSON  - puts the writers' lines (work/<language>/NNN.jsonl) together to changes.json.
"last*.jsonl" are decisions after the second reader and win over everything, except for the lines its own second reader marks in verdict-last*.jsonl. A line: {"id": "1a2b3c4d", "form": "", "new": "...", "why": "..."}. A second reader's file work/<language>/second.jsonl has lines
{"id", "form", "verdict": "ok"|"no"|"better", "new"}; "no" keeps the old text, "better" puts another one in its place."""
import collections, glob, json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from apply import check
from make_parts import ident, LANGS, SHORT
from typography import tidy

def lines(p):
    for n, l in enumerate(open(p, encoding='utf-8'), 1):
        if l.strip():
            try: yield json.loads(l)
            except ValueError as e: print('BROKEN LINE', p, n, e)

def main(src, only=None):
    d = {ident(x): x for x in json.load(open(src, encoding='utf-8'))}
    out, bad = [], 0
    for lang in LANGS:
        work = collections.OrderedDict()
        for p in sorted(glob.glob(f'{HERE}/work/{lang}/[0-9]*.jsonl')) + sorted(glob.glob(f'{HERE}/work/{lang}/fix*.jsonl')):
            for r in lines(p): work[(r['id'], r.get('form') or '') + ((r['app'],) if r.get('app') else ())] = {**r, 'new': tidy(lang, r['new'])}
        for p in sorted(glob.glob(f'{HERE}/work/{lang}/second*.jsonl')):
            for r in lines(p):
                k = (r['id'], r.get('form') or '') + ((r['app'],) if r.get('app') else ())
                if k not in work and k[:2] in work: work[k] = {**work[k[:2]], 'app': r['app']} if r.get('app') else work[k[:2]]
                if k not in work and r.get('new'): work[k] = {**r, 'new': tidy(lang, r['new'])}; continue
                if k not in work: print(lang, 'second reader: no new text', *k); bad += 1; continue
                if r['verdict'] == 'no': work[k] = {**work[k], 'keep': True}
                elif r['verdict'] == 'better' and r.get('new'): work[k] = {**work[k], 'new': tidy(lang, r['new'])}
        for p in sorted(glob.glob(f'{HERE}/work/{lang}/last*.jsonl'), key=lambda p: p.replace('.jsonl', '')):      # decisions after the second reader, last.jsonl first
            v = p.replace('/last', '/verdict-last')      # what the second reader of this file did not agree with
            verdict = {(r['id'], r.get('form') or '', r.get('app') or ''): r for r in lines(v)} if os.path.exists(v) else {}
            mine = [(r['id'], r.get('form') or '', r.get('app') or '') for r in lines(p)]
            for k in verdict:
                if k not in mine: print(lang, os.path.basename(v), 'no such text', *k); bad += 1
            for r in lines(p):
                k = (r['id'], r.get('form') or '') + ((r['app'],) if r.get('app') else ())
                o = verdict.get((k + ('',))[:3])
                if o and o['verdict'] == 'no': continue
                if o and o.get('new'): r = {**r, 'new': o['new']}
                for o in [o for o in work if o[:2] == k[:2] and len(k) == 2]: del work[o]
                work[k] = {**r, 'new': tidy(lang, r['new'])}
        n = 0
        for (i, form, *app), r in sorted(work.items(), key=lambda w: len(w[0])):      # a line with "app": "Mac" or "iPhone" counts for that file only
            x = d.get(i)
            if not x: print(lang, 'unknown id', i); bad += 1; continue
            hit = False
            for f, l in x['files'].items():
                if app and SHORT[f] != app[0]: continue
                # the same name in the source can stand for two different texts on the Mac and the iPhone: the list showed the first one
                mine, first = (v.get('en', {}).get('', '').lower() for v in (l, next(iter(x['files'].values()))))
                if not app and mine and first and mine != first: hit = True; continue
                if app: out[:] = [c for c in out if (c['file'], c['key'], c['language'], c['form']) != (f, x['key'], lang, form)]
                have = l.get(lang, {}); split = False
                old = have.get(form)
                if old is None and form.startswith('plural.') and list(have) == ['']: old, split = have[''], True
                if old is None: continue
                hit = True
                if r.get('keep'): continue
                if old == r['new'] and not split: continue
                c = {'file': f, 'key': x['key'], 'language': lang, 'form': form, 'old': old, 'new': r['new'], 'why': r.get('why', '')}
                if split: c['split'] = True
                why = check(c, None if form.startswith('set.') else l.get('en', {'': x['key']}).get(''))
                if why: print(lang, i, form, why, '|', old, '|', r['new']); bad += 1; continue
                out.append(c); n += 1
            if not hit: print(lang, i, 'has no form', repr(form)); bad += 1
        # spaces that must not break and full-width signs, in every text the writers left as it was
        done, m = {(c['file'], c['key'], c['form']) for c in out if c['language'] == lang}, 0
        for x in d.values():
            if x['kind'] == 'S': continue
            for f, l in x['files'].items():
                for form, old in l.get(lang, {}).items():
                    new = tidy(lang, old)
                    if new == old or (f, x['key'], form) in done: continue
                    c = {'file': f, 'key': x['key'], 'language': lang, 'form': form, 'old': old, 'new': new, 'why': 'typography only'}
                    if check(c, None): print(lang, 'typography breaks', old); bad += 1; continue
                    out.append(c); m += 1
        print(lang, len(work), 'texts corrected in', n, 'places, typography in', m, 'more')
    # one plain text and singular/plural for the same place: only one of them can count
    spot = lambda c: (c['file'], c['key'], c['language'])
    split, plain = ({spot(c) for c in out if c.get('split')}, {spot(c) for c in out if not c['form']})
    out[:] = [c for c in out if spot(c) not in split & plain or bool(c.get('split')) == (c['language'] in ('de', 'es', 'fr'))]
    # another branch has another old text already: "also" says what it becomes there
    at = {(c['file'], c['key'], c['language'], c['form']): c for c in out}
    for v in json.load(open(f'{HERE}/work/variants.json', encoding='utf-8')):
        c = at.get((v['file'], v['key'], v['language'], v['form']))
        if c and v['old'] != c['old']: c.setdefault('also', {})[v['old']] = tidy(v['language'], v['new'])
        if not c and v['old'] != v['new'] and v.get('alone', True): out.append({'file': v['file'], 'key': v['key'], 'language': v['language'], 'form': v['form'], 'old': v['old'], 'new': tidy(v['language'], v['new']), 'why': 'only the iPhone branch has this old text'})
    if not only: json.dump(out, open(f'{HERE}/changes.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(len(out), 'corrections,', bad, 'problems')
if __name__ == '__main__': main(*sys.argv[1:])
