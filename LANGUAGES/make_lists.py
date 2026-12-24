#!/usr/bin/env python3
"""Reading lists: every text of the apps with the place where it is shown.
make_lists.py OUT TREE [TREE ...]   (a TREE is an unpacked copy of a branch, the first one wins)"""
import collections, json, os, re, sys

LANGS = ['de', 'es', 'fr', 'ja', 'ko', 'zh-Hans']
FILES = ['Sources/SonoKeepApp/Resources/Localizable.xcstrings', 'iOS/Sources/Resources/Localizable.xcstrings',
         'iOS/Sources/Resources/InfoPlist.xcstrings', 'Packaging/InfoPlist.xcstrings',
         'Sources/SonoKeepApp/Resources/AppShortcuts.xcstrings', 'iOS/Sources/Resources/AppShortcuts.xcstrings']

def forms(node, path=''):
    """All texts below a localization as {form: text}; '' is the plain one."""
    out = {}
    if 'stringUnit' in node: out[path] = node['stringUnit']['value']
    for i, v in enumerate(node.get('stringSet', {}).get('values', [])): out[f'set.{i}'] = v
    for kind, cases in node.get('variations', {}).items():
        for case, sub in cases.items(): out.update(forms(sub, f'{path}.{kind}.{case}'.strip('.')))
    for name, sub in node.get('substitutions', {}).items(): out.update(forms(sub, f'{path}.sub.{name}'.strip('.')))
    return out

def literals(src):
    """(offset, text) of each Swift string literal, an interpolation counts as one mark."""
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith('//', i): i = src.find('\n', i); i = n if i < 0 else i; continue
        if src.startswith('/*', i): j = src.find('*/', i); i = n if j < 0 else j + 2; continue
        if c == '"':
            text, inner, end = read(src, i); yield i, text
            yield from inner
            i = end; continue
        i += 1

def read(src, i):
    start, tri = i, src.startswith('"""', i)
    q = '"""' if tri else '"'; i += len(q); buf, inner = [], []
    while i < len(src):
        if src.startswith(q, i): i += len(q); break
        if src[i] == '\\':
            e = src[i + 1:i + 2]
            if e == '(':
                depth, i = 1, i + 2
                while i < len(src) and depth:
                    if src[i] == '"': t, more, k = read(src, i); inner.append((i, t)); inner += more; i = k; continue
                    depth += (src[i] == '(') - (src[i] == ')'); i += 1
                buf.append('\0'); continue
            if e == 'u':
                m = re.match(r'\\u\{([0-9A-Fa-f]+)\}', src[i:i + 12])
                if m: buf.append(chr(int(m[1], 16))); i += m.end(); continue
            buf.append({'n': '\n', 't': '\t', '\n': ''}.get(e, e)); i += 2; continue
        if src[i] == '\n' and not tri: break
        buf.append(src[i]); i += 1
    t = ''.join(buf)
    if tri:
        lines = t.split('\n')[1:]; pad = len(lines[-1]) if lines and not lines[-1].strip() else 0
        t = '\n'.join(l[pad:] for l in lines[:-1])
    return t, inner, max(i, start + 1)

norm = lambda s: re.sub(r'%%|%(?:\d+\$)?[-+0#]*\d*(?:\.\d+)?(?:ll|l|h)?[@dufsgixX]|\$\{\w+\}|%arg', lambda m: '%' if m[0] == '%%' else '\0', s)

def main(out, trees):
    entries, order = {}, []
    for tree in trees:
        for f in FILES:
            for key, v in json.load(open(os.path.join(tree, f)))['strings'].items():
                loc = v.get('localizations', {})
                e = entries.setdefault((key, 'S' if 'Shortcuts' in f else 'I' if 'InfoPlist' in f else 'L'), {'files': {}})
                e['files'].setdefault(f, {l: forms(loc[l]) for l in LANGS + ['en'] if l in loc})
    by = collections.defaultdict(list)
    for (key, kind) in entries: by[norm(key)].append((key, kind))
    seen = set()
    for tree in trees:
        for root in ('Sources', 'iOS'):
            for d, _, names in sorted(os.walk(os.path.join(tree, root))):
                for name in sorted(names):
                    if not name.endswith('.swift') or '/Tests' in d: continue
                    p = os.path.join(d, name); rel = os.path.relpath(p, tree); src = open(p, errors='replace').read(); rows = src.split('\n')
                    starts = [0]
                    for r in rows: starts.append(starts[-1] + len(r) + 1)
                    import bisect
                    for off, text in literals(src):
                        hits = by.get(text, [])
                        if re.search(r'countText\([^"]*$', src[max(0, off - 90):off]):      # counts are put together: "1 file", "%@ files"
                            hits = hits + by.get('1 ' + text, []) + by.get('\0 ' + text, []) + by.get('\0 ' + text + 's', []) + by.get('\0 ' + re.sub('y$', 'ies', text), [])
                        if not text.startswith('wave') and re.match(r'[a-z]+(\.\w+)+$', text): hits = hits + by.get('waveM.' + text, []) + by.get('waveN.' + text, [])
                        for k in hits:
                            line = bisect.bisect_right(starts, off); s = rows[line - 1].strip()[:170]
                            if (k, rel, s) in seen: continue
                            seen.add((k, rel, s)); entries[k].setdefault('places', []).append((rel, line, s))
    allkeys = sorted(entries, key=lambda k: (entries[k].get('places', [('~', 0, '')])[0][:2], k))
    dump = []
    for n, k in enumerate(allkeys):
        e = entries[k]; dump.append({'id': n + 1, 'key': k[0], 'kind': k[1], 'files': e['files'], 'places': e.get('places', [])})
    json.dump(dump, open(os.path.join(out, 'all.json'), 'w'), ensure_ascii=False)
    print(len(dump), 'texts,', sum(not d['places'] for d in dump), 'without a place')

if __name__ == '__main__': main(sys.argv[1], sys.argv[2:])
