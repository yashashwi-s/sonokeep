#!/usr/bin/env python3
"""find_missing.py TREE  - texts in the source that look shown but are in no text file."""
import bisect, json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_lists import literals, norm, FILES
SHOWN = re.compile(r'(?:\b(?:Text|Label|Button|Toggle|Picker|Menu|Section|TextField|SecureField|LabeledContent|Stepper|DisclosureGroup|Link|GroupBox|ProgressView|Gauge|TableColumn|ContentUnavailableView|CommandMenu|Tab|LocalizedStringKey|LocalizedStringResource|NSMenuItem|IntentDescription|IntentDialog)\((?:title: |localized: |stringLiteral: )?|String\(localized: |NSLocalizedString\(|\.(?:help|navigationTitle|accessibilityLabel|accessibilityHint|accessibilityValue|alert|confirmationDialog|navigationSubtitle|badge)\((?:Text\()?|\b(?:title|subtitle|message|label|help|detail|prompt|placeholder|hint|caption|description|footer|header|name|text|toast|errorDescription|informativeText|messageText|statusMessage)\s*[:=]\s*)$')
def main(tree):
    known = {'Sources': set(), 'iOS': set()}
    for f in FILES:
        for k, v in json.load(open(os.path.join(tree, f)))['strings'].items():
            known['iOS' if f.startswith('iOS') else 'Sources'].add(norm(k))
    n = 0
    for root in ('Sources', 'iOS'):
        for d, _, names in sorted(os.walk(os.path.join(tree, root))):
            for name in sorted(names):
                if not name.endswith('.swift') or '/Tests' in d or '/Walk' in d: continue
                p = os.path.join(d, name); src = open(p).read(); nl = [m.start() for m in re.finditer('\n', src)]
                ok = known['iOS'] if root == 'iOS' else known['Sources']
                for off, t in literals(src):
                    if not SHOWN.search(src[max(0, off - 60):off]) or t in ok: continue
                    if not re.search(r'[A-Za-z]{3,}', t) or re.fullmatch(r'[a-z0-9]+([._/-][A-Za-z0-9\0]+)*|[a-z]+[A-Z]\w*', t): continue
                    line = bisect.bisect(nl, off) + 1; n += 1
                    print(f"{os.path.relpath(p, tree)}:{line}\t{t.replace(chr(0), '…').replace(chr(10), '⏎')[:110]}\t{src.split(chr(10))[line-1].strip()[:110]}")
    print(n, file=sys.stderr)
main(sys.argv[1])
