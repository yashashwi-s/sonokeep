#!/usr/bin/env python3
"""check_branches.py TREE TREE [...]  - texts that differ between the trees although the English is the same. The reading lists
show only the text of the first tree, so run this on copies with the corrections in, and settle each one in work/variants.json."""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_lists import FILES, LANGS, forms
n = 0
for f in FILES:
    seen = {}
    for t in sys.argv[1:]:
        for key, v in json.load(open(os.path.join(t, f), encoding='utf-8'))['strings'].items():
            loc = v.get('localizations', {}); en = json.dumps(forms(loc['en']) if 'en' in loc else {'': key})
            for l in LANGS:
                for form, text in forms(loc.get(l, {})).items():
                    seen.setdefault((key, l, form, en), {}).setdefault(text, []).append(os.path.basename(t.rstrip('/')))
    for (key, l, form, en), texts in seen.items():
        if len(texts) > 1:
            n += 1; print(json.dumps({'file': f, 'key': key, 'language': l, 'form': form, 'texts': texts}, ensure_ascii=False))
print(n, 'texts differ', file=sys.stderr)
