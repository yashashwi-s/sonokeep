#!/usr/bin/env python3
"""make_quotes.py ALL.JSON OUT  - with the corrections in: hints that name a button, menu or setting ("tap Try Again", "in Settings ▸ Sources")
by another name than the button itself has in that language."""
import collections, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_parts import ident, one, SHORT, LANGS
new = {(c['file'], c['key'], c['language'], c['form']): c['new'] for c in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'changes.json')))}
d = json.load(open(sys.argv[1])); os.makedirs(sys.argv[2], exist_ok=True)
names = collections.defaultdict(dict); CONTROL = re.compile(r'Button|Toggle|Label|Menu|Picker|Section|Tab|title|Title|case |return ')
for x in d:
    for f, t in x['files'].items():
        en = t.get('en', {}).get('', x['key']).rstrip('…')
        if re.fullmatch(r"[A-Z0-9][\w’'&–/+ -]{2,40}", en) and len(en.split()) < 7: names[f][en] = {l: new.get((f, x['key'], l, ''), t.get(l, {}).get('', '')).rstrip('… ') for l in LANGS}
VERB = r'(?:[Tt]ap|[Cc]lick|[Cc]hoose|[Uu]se|[Pp]ress|[Ss]elect|[Tt]urn on|[Tt]urn off|[Ee]nable|[Oo]pen|[Tt]urning on|[Ss]witch to|[Ii]n|▸|>)'
flat = lambda s: re.sub(r'[\s\u00a0\u202f„“”«»「」‘’\'"]+', '', s).lower()
for l in LANGS:
    rows = []
    for x in d:
        if x['kind'] != 'L': continue
        for f, t in x['files'].items():
            for form, en in (t.get('en') or {'': x['key']}).items():
                if len(en) < 18 or form not in t.get(l, {}): continue
                now = new.get((f, x['key'], l, form), t[l][form]); miss = []
                for m in re.finditer(VERB + r' (?:the )?[“"‘]?((?:[A-Z0-9][\w’\'-]*|&|and|to|for|in|on|as|of|by)(?: (?:[A-Z0-9][\w’\'-]*|&|and|to|for|in|on|as|of|by))*)', en):
                    w = m[1].split()
                    while w and ' '.join(w) not in names[f]: w.pop()
                    if not w or (len(w) == 1 and len(w[0]) < 4): continue
                    n = names[f][' '.join(w)][l]
                    if n and flat(n) not in flat(now): miss.append(f"{' '.join(w)} = {n}")
                if miss: rows.append(f"#{ident(x)} {form} [{SHORT[f]}]\nen: {one(en)}\n{l}: {one(now)}\nnames: {' | '.join(dict.fromkeys(miss))}")
    open(f'{sys.argv[2]}/{l}.txt', 'w').write('\n\n'.join(dict.fromkeys(rows)) + '\n'); print(l, len(set(rows)))
