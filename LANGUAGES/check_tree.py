#!/usr/bin/env python3
"""check_tree.py TREE  - what the app's own test of the translations asks (testEveryTranslationFitsItsPhrase), without a Mac."""
import json, re, sys
PH = re.compile(r'%(?:(\d+)\$)?[-+0 #]*\d*(?:\.\d+)?(@|lld|ld|d|lf|f|llu|u)')
def ph(t): return {(m[1] or str(i)) + m[2] for i, m in enumerate(PH.finditer(t.replace('%%', '')), 1)}
val = lambda p: p['stringUnit']['value']
def forms(p):
    pl = p['variations']['plural']; assert set(pl) == {'one', 'other'}, 'plural forms'
    return [val(pl['one']), val(pl['other'])]
def sentences(c):
    if 'variations' in c: return forms(c)
    s = val(c)
    if 'substitutions' not in c: assert '%#@' not in s, 'open substitution'; return [s]
    r = [s, s]
    for name, rule in c['substitutions'].items():
        assert f'%#@{name}@' in s, 'substitution not used'
        for i, f in enumerate(forms(rule)):
            assert '%arg' in f, 'no %arg'; r[i] = r[i].replace(f'%#@{name}@', f.replace('%arg', f"%{rule['argNum']}${rule['formatSpecifier']}"))
    return r
bad = 0
for f in ('Sources/SonoKeepApp/Resources/Localizable.xcstrings', 'iOS/Sources/Resources/Localizable.xcstrings'):
    for key, e in json.load(open(f'{sys.argv[1]}/{f}'))['strings'].items():
        L = e.get('localizations') or {}
        if not L: continue
        try:
            v = {l: sentences(c) for l, c in L.items()}; want = ph((v.get('en') or [key])[-1])
            for l, fs in v.items():
                assert all(fs), l + ' empty'; assert all(ph(x) <= want for x in fs), f'{l} placeholders {fs}'; assert len({frozenset(ph(x)) for x in fs}) == 1, f'{l} singular and plural differ {fs}'
        except AssertionError as x: bad += 1; print(f[:3], repr(key[:80]), x)
print(bad, 'problems')
