#!/bin/bash
# Counts the tokens of this cloud machine for the owner, who wants to see them together with those of the Mac.
#   scripts/board/tokens.sh         counts once and sends the numbers
#   scripts/board/tokens.sh loop    in the background: again every ten minutes while this machine lives
# It reads the transcripts of the claude command line tool, subagents included, and keeps only time, model and token
# numbers of each answer, no text. The numbers go encrypted (files.pub) to one file per machine on the branch claude/tokens.
# It asks no model anything, so it costs nothing.
[ "$CLAUDE_CODE_REMOTE" = true ] || { echo "only for the cloud machines"; exit 1; }
export REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null || echo /home/user/sonokeep)}
if [ "$1" = loop ]; then
  exec 9> /tmp/tokens.lock; flock -n 9 || exit 0
  while :; do timeout 300 bash "$0" >> /tmp/tokens.log 2>&1; sleep 600; done
fi
python3 -I - <<'P'
import gzip, glob, hashlib, json, os, subprocess, sys, tempfile, time
from datetime import datetime
repo = os.environ['REPO']; ref = 'refs/heads/claude/tokens'
rows, models, count, main = {}, [], {}, None
for f in glob.glob(os.path.expanduser('~/.claude/projects/**/*.jsonl'), recursive=True):
    for line in open(f, errors='ignore'):
        if '"usage"' not in line: continue
        try: d = json.loads(line); m = d['message']; u = m['usage']; when = datetime.fromisoformat(d['timestamp'].replace('Z', '+00:00')).timestamp()
        except Exception: continue
        if d.get('type') != 'assistant' or not m.get('id') or not m.get('model') or m['model'] == '<synthetic>': continue
        if m['model'] not in models: models.append(m['model'])
        n = lambda k, o=u: int((o or {}).get(k) or 0)
        row = [round(when), models.index(m['model']), n('input_tokens'), n('cache_read_input_tokens'), n('cache_creation_input_tokens'),
               n('ephemeral_1h_input_tokens', u.get('cache_creation')), n('output_tokens')]
        key = hashlib.sha256(m['id'].encode()).hexdigest()[:12]; old = rows.get(key)
        if not old or row[6] >= old[6]: rows[key] = row
        s = d.get('sessionId')
        if s: count[s] = count.get(s, 0) + 1
if not rows: print('no tokens yet'); sys.exit()
main = max(count, key=count.get)
text = json.dumps({'session': main, 'models': models, 'rows': [[k, *r] for k, r in sorted(rows.items(), key=lambda x: x[1][0])]}, separators=(',', ':')).encode()
mark, now = '/tmp/tokens.sent', hashlib.sha256(text).hexdigest()
if os.path.exists(mark) and open(mark).read() == now: print('nothing new'); sys.exit()
env = {**os.environ, 'GIT_INDEX_FILE': tempfile.mktemp()}
def git(*a, data=None, check=True):
    r = subprocess.run(['git', '-C', repo, '-c', 'user.name=Claude', '-c', 'user.email=noreply@anthropic.com', *a], input=data, capture_output=True, env=env, timeout=120)
    if check and r.returncode: raise RuntimeError(r.stderr.decode()[-300:])
    return r.stdout
work = tempfile.mkdtemp(); p = lambda n: os.path.join(work, n)
open(p('pub'), 'wb').write(git('show', 'refs/remotes/origin/main:scripts/board/files.pub'))
open(p('key'), 'w').write(os.urandom(32).hex() + '\n'); open(p('text'), 'wb').write(gzip.compress(text))
subprocess.run(['openssl', 'pkeyutl', '-encrypt', '-pubin', '-inkey', p('pub'), '-pkeyopt', 'rsa_padding_mode:oaep', '-in', p('key'), '-out', p('key.enc')], check=True)
subprocess.run(['openssl', 'enc', '-aes-256-ctr', '-pbkdf2', '-pass', 'file:' + p('key'), '-in', p('text'), '-out', p('text.enc')], check=True)
key = open(p('key.enc'), 'rb').read(); sealed = len(key).to_bytes(2, 'big') + key + open(p('text.enc'), 'rb').read()
blob = git('hash-object', '-w', '--stdin', data=sealed).decode().strip()
off = git('hash-object', '-w', '--stdin', data=b'{ "git": { "deploymentEnabled": false } }\n').decode().strip()
for i in range(8):      # several machines write there: whoever was slower takes the newer state and tries again
    head = git('ls-remote', 'origin', ref).decode().split('\t')[0]
    git('read-tree', '--empty')
    if head: git('fetch', '-q', '--depth=1', 'origin', head); git('read-tree', head)
    git('update-index', '--add', '--cacheinfo', f'100644,{blob},{main}.bin', '--cacheinfo', f'100644,{off},website/vercel.json')
    new = git('commit-tree', git('write-tree').decode().strip(), '-m', 'Numbers for the board [skip ci]').decode().strip()
    try: git('push', '-q', f'--force-with-lease={ref}:{head}', 'origin', f'{new}:{ref}')
    except RuntimeError as e: print('again:', str(e)[-160:]); time.sleep(3 + 4 * i + os.getpid() % 5); continue
    open(mark, 'w').write(now); print(time.strftime('%H:%M'), len(rows), 'answers sent,', len(sealed), 'bytes'); break
P
