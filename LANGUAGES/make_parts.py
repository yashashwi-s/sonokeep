#!/usr/bin/env python3
"""make_parts.py ALL.JSON OUT  - splits the reading list into parts of about 120 texts for each language."""
import hashlib, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
LANGS = ['de', 'es', 'fr', 'ja', 'ko', 'zh-Hans']
SHORT = {'Sources/SonoKeepApp/Resources/Localizable.xcstrings': 'Mac', 'iOS/Sources/Resources/Localizable.xcstrings': 'iPhone',
         'iOS/Sources/Resources/InfoPlist.xcstrings': 'iPhone-Info', 'Packaging/InfoPlist.xcstrings': 'Mac-Info',
         'Sources/SonoKeepApp/Resources/AppShortcuts.xcstrings': 'Mac-Siri', 'iOS/Sources/Resources/AppShortcuts.xcstrings': 'iPhone-Siri'}
ident = lambda x: hashlib.sha1((x['kind'] + x['key']).encode()).hexdigest()[:8]
one = lambda s: s.replace('\n', '⏎')

def area(x):
    p = x['places'][0][0] if x['places'] else '~'
    return p

def entry(x, lang):
    en = next((f['en'] for f in x['files'].values() if 'en' in f), {'': x['key']})
    rows = [f"#{ident(x)} [{'+'.join(SHORT[f] for f in x['files'])}]"]
    plain = en.get('')
    if plain != x['key'] or len(en) > 1: rows[0] += ' key: ' + one(x['key'])
    rows += [f"en{('.' + k) if k else ''}: {one(v)}" for k, v in en.items()]
    other = {f['en'].get('') for f in x['files'].values() if 'en' in f} - {plain, None}
    rows += [f'en(iPhone, ANOTHER TEXT, needs lines with "app"): {one(v)}' for v in other]
    groups = {}
    for f, l in x['files'].items(): groups.setdefault(json.dumps(l.get(lang, {})), []).append(SHORT[f])
    for text, fs in groups.items():
        tag = lang if len(groups) == 1 else f"{lang}({'+'.join(fs)})"
        rows += [f"{tag}{('.' + k) if k else ''}: {one(v)}" for k, v in json.loads(text).items()]
    used = set(); n = 0
    for f, line, s in x['places']:
        if f in used or n == 2: continue
        used.add(f); n += 1
        s = s.replace('"' + x['key'] + '"', '▪')
        rows.append(f"@ {f.replace('Sources/', '').replace('SonoKeep', '')}:{line} {s[:120]}")
    return '\n'.join(rows)

def main(src, out, size=9000):
    d = json.load(open(src)); assert len({ident(x) for x in d}) == len(d)
    d.sort(key=lambda x: (area(x), x['places'][0][1] if x['places'] else 0, x['key']))
    parts, cur, n = [], [], 0
    for x in d:
        c = len(entry(x, 'de'))
        if cur and n + c > size * 3: parts.append(cur); cur, n = [], 0
        cur.append(x); n += c
    parts.append(cur)
    for l in LANGS:
        os.makedirs(f'{out}/{l}', exist_ok=True)
        for i, p in enumerate(parts, 1): open(f'{out}/{l}/{i:03}.txt', 'w').write('\n\n'.join(entry(x, l) for x in p) + '\n')
    print(len(parts), 'parts', [len(p) for p in parts])
if __name__ == '__main__': main(sys.argv[1], sys.argv[2])
