#!/usr/bin/env python3
"""check_width.py ALL.JSON TREES [LANGUAGE]  - texts in a frame of fixed width that will probably not fit there.
An estimate without a Mac: Inter in place of San Francisco, one em for each Chinese or Japanese sign, 0.9 for a Korean one.
Take an ALL.JSON made from trees with the corrections already in (apply.py --write), then the list shows the final texts."""
import json, os, re, sys, unicodedata
from PIL import ImageFont
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_parts import ident, SHORT
MAC = dict(largeTitle=26, title=22, title2=17, title3=15, headline=13, body=13, callout=12, subheadline=11, footnote=10, caption=10, caption2=10)
IOS = dict(largeTitle=34, title=28, title2=22, title3=20, headline=17, body=17, callout=16, subheadline=15, footnote=13, caption=12, caption2=11)
D = '/usr/share/fonts/opentype/inter/Inter-'
FONT = {b: ImageFont.truetype(D + ('SemiBold' if b else 'Regular') + '.otf', 100) for b in (0, 1)}

def width(s, size, bold):
    w = 0; latin = ''
    for c in s:
        if unicodedata.east_asian_width(c) in 'WF': w += size * (.9 if 'HANGUL' in unicodedata.name(c, '') else 1)
        else: latin += c
    return w + FONT[bold].getlength(latin) * size / 100

def main(src, trees, only=None):
    n = 0
    for x in json.load(open(src)):
        for path, line, s in x['places']:
            tree = next((t for t in sorted(os.listdir(trees), key=lambda t: t != ('iphone-ipad' if path.startswith('iOS') else 'mac-app')) if os.path.exists(f'{trees}/{t}/{path}')), None)
            rows = open(f'{trees}/{tree}/{path}', errors='replace').read().split('\n')
            if line > len(rows) or rows[line - 1].strip()[:60] != s[:60]: continue
            if not re.match(r'(Text|Button|Label|TableColumn)\(', s): continue
            block = s
            for r in rows[line:line + 8]:
                if not r.strip().startswith('.'): break
                block += r.strip()
            m = re.search(r'\.frame\((?:width|maxWidth): (\d+)', block)
            if s.startswith('TableColumn'):      # the first width a column gets, less the room for its edges
                m = re.search(r'\.width\((?:min: \d+, )?(?:ideal: )?(\d+)', '\n'.join(rows[line - 1:line + 14]).split('TableColumn', 2)[1])
            if not m: continue
            room = int(m[1]); ios = path.startswith('iOS'); f = re.search(r'\.font\(\.(\w+)(?:\(size: (\d+(?:\.\d+)?))?', block)
            size = float(f[2]) if f and f[2] else (IOS if ios else MAC).get(f[1] if f else 'body', 13)
            bold = int(bool(re.search('bold|headline', block))); one = 'lineLimit(1)' in block
            for file, l in x['files'].items():
                if (SHORT[file] == 'iPhone') != ios: continue
                en = width(l.get('en', {}).get('', x['key']), size, bold)
                for lang, forms in l.items():
                    if lang == 'en' or only and lang != only: continue
                    for form, t in forms.items():
                        w = width(t, size, bold)
                        # beside the English: where that is too wide as well, the text is meant to wrap
                        if w > room and en <= room: n += 1; print(f"{lang} #{ident(x)} {w:.0f}>{room}{' ONE LINE' if one else ''} | {x['key'][:50]} | {t[:70]} | {path.split('/')[-1]}:{line}")
    print(n, 'texts')
if __name__ == '__main__': main(*sys.argv[1:])
