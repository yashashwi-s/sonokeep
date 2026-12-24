#!/usr/bin/env python3
"""Puts the corrections of changes.json into the text files of a copy of the repository.

    python3 LANGUAGES/apply.py [TREE] [--write] [--language de] [--changes FILE]

Without --write nothing is changed, only reported. A correction is applied only where the old text is still there and
where the placeholders are the ones of the English text. "earlier" are
our own corrections of before, which some branches already took: they are replaced as well. The files keep their order and their JSON style."""
import argparse, collections, json, os, re, sys

TOKEN = re.compile(r'%%|%#@\w+@|%arg|\$\{\w+\}|%(?:(\d+)\$)?([-+0#]*\d*(?:\.\d+)?)((?:ll|l|h)?[@dufsgixX])')

def tokens(text):
    """The placeholders of a text with the number of the value each one shows, so %2$@ … %1$@ equals %@ … %@."""
    out, n = [], 0
    for m in TOKEN.finditer(text):
        if m[0] == '%%': continue
        if m[3]:
            if m[1]: at = int(m[1])
            else: n += 1; at = n
            out.append((at, m[2] + m[3]))
        else: out.append((0, m[0]))
    return collections.Counter(out)

def percent_ok(old, new): return ('%%' in old) == ('%%' in new) or old.count('%%') == new.count('%%')

def node_at(loc, form):
    """The holder and the key of one form, or None."""
    if not form: return (loc['stringUnit'], 'value') if 'stringUnit' in loc else None
    p = form.split('.'); cur = loc; i = 0
    while i < len(p):
        if p[i] == 'set': v = loc.get('stringSet', {}).get('values', []); k = int(p[i + 1]); return (v, k) if k < len(v) else None
        if p[i] == 'sub': cur = cur.get('substitutions', {}).get(p[i + 1])
        else: cur = cur.get('variations', {}).get(p[i], {}).get(p[i + 1])
        if cur is None: return None
        i += 2
    return (cur['stringUnit'], 'value') if 'stringUnit' in cur else None

def check(c, english):
    """What is wrong with a correction, or an empty text."""
    old, new, form = c['old'], c['new'], c.get('form', '')
    if not new.strip(): return 'the new text is empty'
    if re.search(r'(?<!%)% +(?:@|lld|ld|d|lf|f|llu|u)', new) and not re.search(r'(?<!%)% +(?:@|lld|ld|d|lf|f|llu|u)', old): return 'a percent sign, a space and this letter look like a placeholder'
    if english is not None and '%#@' in english: english = None      # there the numbers are in the forms below
    if '%#@' in new or '%arg' in new or 'sub.' in form or old is None: same = tokens(new) == tokens(old or '')
    else:
        same = tokens(new) == tokens(old)
        if english is not None and not same: same = tokens(new) == tokens(english)
        # a plural form that says "one song" without a number is allowed where the old one did so too
    if not same: return 'placeholders differ'
    if ('%' in TOKEN.sub('', new) and '%' not in TOKEN.sub('', old)) or new.count('%%') > old.count('%%'): return 'percent signs differ'      # leaving one out is allowed
    # a translation may leave out the English noun of a count ("%lld %@"), if the others keep their numbers
    if english is not None and tokens(new) - tokens(english) and 'sub.' not in form and 'plural' not in form and '%#@' not in new: return 'placeholders differ from the English text'
    return ''

def english_of(entry, key):
    loc = entry.get('localizations', {}).get('en')
    if loc is None: return key
    return loc.get('stringUnit', {}).get('value')

def apply(tree, changes, write=False, language=None, say=print):
    count = collections.Counter(); skipped = []
    by = collections.defaultdict(list)
    for c in changes:
        if not language or c['language'] == language: by[c['file']].append(c)
    for file, cs in sorted(by.items()):
        path = os.path.join(tree, file)
        if not os.path.exists(path): skipped += [(c, 'file missing') for c in cs]; continue
        raw = open(path, encoding='utf-8', newline='').read(); data = json.loads(raw)
        tail = raw[len(raw.rstrip('\n')):]; sep = (',', ' : ') if '" : ' in raw[:200] else (',', ': ')
        dump = lambda d: json.dumps(d, indent=2, ensure_ascii=False, separators=sep) + tail
        style = dump(data) == raw
        if not style: say(f'  note: {file} has a style of its own, its layout would change')
        plural = collections.defaultdict(list)
        for c in cs:
            entry = data['strings'].get(c['key']); form = c.get('form', '')
            if entry is None: skipped.append((c, 'key is gone')); continue
            loc = entry.get('localizations', {}).get(c['language'])
            if loc is None: skipped.append((c, 'language is missing')); continue
            why = check(c, None if form.startswith('set.') else english_of(entry, c['key']))
            if why: skipped.append((c, why)); continue
            if c.get('split'): plural[c['key'], c['language']].append((c, loc)); continue
            at = node_at(loc, form)
            if at is None and not form:      # our earlier correction made two forms of it, they say the same: one text again
                two = {v.get('stringUnit', {}).get('value') for v in loc.get('variations', {}).get('plural', {}).values()}
                if two and two <= {c['new'], *c.get('earlier', [])}:
                    loc.clear(); loc['stringUnit'] = {'state': 'translated', 'value': c['new']}; count['applied'] += 1; continue
            if at is None: skipped.append((c, 'form is gone')); continue
            also = c.get('also', {})
            if at[0][at[1]] in also and not check({**c, 'old': at[0][at[1]], 'new': also[at[0][at[1]]]}, None if form.startswith('set.') else english_of(entry, c['key'])): c = {**c, 'old': at[0][at[1]], 'new': also[at[0][at[1]]]}
            if at[0][at[1]] in c.get('earlier', []): c = {**c, 'old': at[0][at[1]]}
            if at[0][at[1]] == c['new'] or at[0][at[1]] in also.values(): count['already there'] += 1; continue
            if at[0][at[1]] != c['old']: skipped.append((c, 'the old text has changed')); continue
            at[0][at[1]] = c['new']; count['applied'] += 1
        for group in plural.values():       # one plain text becomes a singular and a plural
            loc = group[0][1]; cases = {c['form'].split('.')[1]: c['new'] for c, _ in group}
            now = {k: v.get('stringUnit', {}).get('value') for k, v in loc.get('variations', {}).get('plural', {}).items()}
            if now and all(now.get(k) == v for k, v in cases.items()): count['already there'] += len(group); continue
            ours = {c['form'].split('.')[1]: [c['new'], *c.get('earlier', [])] for c, _ in group}
            fits = now and set(now) == set(ours) and all(now[k] in ours[k] for k in now)
            plain = loc.get('stringUnit', {}).get('value')
            if not (fits or plain == group[0][0]['old'] or plain in sum(ours.values(), [])) or set(cases) != {'one', 'other'}:
                skipped += [(c, 'the old text has changed') for c, _ in group]; continue
            loc.clear(); loc['variations'] = {'plural': {k: {'stringUnit': {'state': 'translated', 'value': cases[k]}} for k in sorted(cases)}}
            count['applied'] += len(group)
        new = dump(data)
        if write and new != raw: open(path, 'w', encoding='utf-8', newline='').write(new)
    return count, skipped

if __name__ == '__main__':
    a = argparse.ArgumentParser(); a.add_argument('tree', nargs='?', default='.'); a.add_argument('--write', action='store_true')
    a.add_argument('--language'); a.add_argument('--changes', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'changes.json'))
    o = a.parse_args(); count, skipped = apply(o.tree, json.load(open(o.changes, encoding='utf-8')), o.write, o.language)
    print(('written: ' if o.write else 'would be written: ') + str(count['applied']) + f", already there: {count['already there']}, skipped: {len(skipped)}")
    for c, why in skipped: print(f"  skipped ({why}): {c['language']} {c['file'].split('/')[0]} {c['key'][:70]!r} {c.get('form', '')}")
