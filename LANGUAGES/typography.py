#!/usr/bin/env python3
"""The part of the typography a machine can do safely: spaces that must not break, quotation marks, full-width signs."""
import re
N = '\u00a0'
PH = r'%(?:\d+\$)?(?:lld|@|d)|%arg|\d'
JK = r'ぁ-んァ-ヴー一-龥々'

def tidy(lang, t):
    t = re.sub(r'\bEarMatch\b', 'Ear-Match', re.sub(r'(?<![\w-])A-B(?![\w-])', 'A–B', t))      # one name in every language
    if lang == 'fr':
        t = re.sub(r"(?<=[A-Za-zÀ-ÿ])'(?=[A-Za-zÀ-ÿ%])", '’', t)
        t = re.sub(r'(?<=\S) (?=[:;!?»](?:[\s,.)»]|$))', N, t)
        t = re.sub(r'« (?=\S)', '«' + N, t)
    if lang == 'de': t = re.sub(r'(?<=[a-zäöüß]{2})(?: )?…$', N + '…', t)
    if lang in ('de', 'fr', 'es'): t = re.sub(r'(\d|%lld|%@|%arg|%\d\$(?:lld|@)) (?=%%|%(?![\d@dlha.]))', lambda m: m[1] + N, t)
    if lang == 'ja': t = re.sub(r'(?<=[A-Za-z]) (?=(?:を|の|が|に|は|と|で|から|へ|も|または|バイパス中))', '', t)
    if lang in ('ja', 'zh-Hans'):
        H = JK if lang == 'ja' else '一-龥'
        t = re.sub(rf'(?<=[{H}])([:;?])(?: |(?=$|\n|[{H}%]))', lambda m: {':': '：', ';': '；', '?': '？'}[m[1]], t)
    return t

if __name__ == '__main__':
    import json, sys, collections
    d = json.load(open(sys.argv[1])); n = collections.Counter(); shown = collections.defaultdict(list)
    for x in d:
        if x['kind'] == 'S': continue
        for f, l in x['files'].items():
            for lang in ('de', 'es', 'fr', 'ja', 'ko', 'zh-Hans'):
                for t in l.get(lang, {}).values():
                    if tidy(lang, t) != t: n[lang] += 1; shown[lang].append((t, tidy(lang, t)))
    print(n)
    import random; random.seed(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
    for k, v in shown.items():
        for a, b in random.sample(v, min(8, len(v))): print(k, repr(a[:90]), '->', repr(b[:90]))
