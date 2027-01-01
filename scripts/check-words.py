#!/usr/bin/env python3
"""Checks the texts of both apps without a Mac.

    python3 scripts/check-words.py            the files as they are here
    python3 scripts/check-words.py COMMIT     also compares them with a commit: no key gone, same order, no language lost

Valid JSON, all seven languages filled, the same placeholders as in English, singular and plural alike, and no words that
Apple refuses. Ends with an error when something is wrong."""
import json, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LANGUAGES = {'de', 'en', 'es', 'fr', 'ja', 'ko', 'zh-Hans'}
FILES = ['Sources/SonoKeepApp/Resources/Localizable.xcstrings', 'iOS/Sources/Resources/Localizable.xcstrings',
         'Sources/SonoKeepApp/Resources/AppShortcuts.xcstrings', 'iOS/Sources/Resources/AppShortcuts.xcstrings',
         'Packaging/InfoPlist.xcstrings', 'iOS/Sources/Resources/InfoPlist.xcstrings']
MARK = re.compile(r'%(?:(\d+)\$)?[-+0#]*\d*(?:\.\d+)?(@|lld|llu|ld|lu|lf|d|f|u|s|x|X)|(\$\{\w+\})')

def marks(text):
    """Number and kind of every placeholder, so that %2$@ … %1$@ equals %@ … %@."""
    found, n = set(), 0
    for m in MARK.finditer(text.replace('%%', '')):
        if m[3]: found.add(m[3]); continue
        if not m[1]: n += 1
        found.add((int(m[1] or n), m[2]))
    return found

def plural(node):
    forms = node['variations']['plural']
    if set(forms) != {'one', 'other'}: raise ValueError('needs the forms one and other')
    return [forms[f]['stringUnit']['value'] for f in ('one', 'other')]

def sentences(content):
    """Everything one language can show for a phrase."""
    if 'stringSet' in content: return [content['stringSet']['values']]
    if 'variations' in content: return [[t] for t in plural(content)]
    text = content['stringUnit']['value']
    rules = content.get('substitutions', {})
    if set(re.findall(r'%#@(\w+)@', text)) != set(rules): raise ValueError('counts do not fit: ' + text)
    shown = [text, text]
    for name, rule in rules.items():
        for i, form in enumerate(plural(rule)):
            if '%arg' not in form: raise ValueError('no %arg: ' + form)
            shown[i] = shown[i].replace(f'%#@{name}@', form.replace('%arg', f"%{rule['argNum']}${rule['formatSpecifier']}"))
    return [[t] for t in shown] if rules else [[text]]

problems, count = [], 0
for name in FILES:
    raw = (ROOT / name).read_text(encoding='utf-8')
    strings = json.loads(raw)['strings']
    if name.endswith('Localizable.xcstrings'):
        if raw.endswith('\n'): problems.append(f'{name}: ends with an empty line')
        for word in ('android', 'coming soon'):
            if word in raw.lower(): problems.append(f'{name}: says “{word}”')
    for key, entry in strings.items():
        places = entry.get('localizations') or {}
        if not places: continue          # the same in every language
        missing = LANGUAGES - set(places) - {'en'}
        if missing: problems.append(f'{name}: {key!r} lacks {sorted(missing)}')
        try:
            english = set().union(*(marks(t) for f in sentences(places['en'])[-1:] for t in f)) if 'en' in places else marks(key)
            for language, content in places.items():
                forms = sentences(content); count += len(forms)
                for form in forms:
                    for text in form:
                        if not text.strip() and key.strip(): problems.append(f'{name} {language}: {key!r} is empty')
                        if not marks(text) <= english: problems.append(f'{name} {language}: {key!r} has other placeholders: {text!r}')
                if len({frozenset(marks(t)) for f in forms for t in f}) > 1 and 'stringSet' not in content:
                    problems.append(f'{name} {language}: singular and plural of {key!r} have different placeholders')
        except (KeyError, ValueError) as error:
            problems.append(f'{name}: {key!r}: {error}')
    if len(sys.argv) > 1:
        before = json.loads(subprocess.run(['git', 'show', f'{sys.argv[1]}:{name}'], cwd=ROOT, capture_output=True, check=True).stdout)['strings']
        if list(before) != [k for k in strings if k in before]: problems.append(f'{name}: a key is gone or the order changed')
        for key in strings.keys() - before.keys(): print(f'new in {name}: {key!r}')
        for key in before.keys() & strings.keys():
            old, new = dict(before[key]), dict(strings[key])
            a, b = old.get('localizations', {}), new.get('localizations', {})
            if set(a) - set(b): problems.append(f'{name}: {key!r} lost a language')
print('\n'.join(problems))
print(f'{count} texts checked, {len(problems)} problems')
sys.exit(bool(problems))
