#!/bin/bash
# How much of the plan's limits is used, and what a run should do now. For the cloud runs:
#   scripts/board/limits.sh          one reading (a few seconds, costs next to nothing)
# From 26 December to 1 January it also counts the day: the first reading of a day is kept on the branch claude/day, and
# every reading there is a sign of life of the daily run.
# The numbers come from the claude command line tool's own report. They count everything on the plan, all runs together.
REPO=$(git rev-parse --show-toplevel 2>/dev/null || echo /home/user/sonokeep); export REPO
# The owner sees the tokens of all cloud runs together with those of the Mac: tokens.sh counts them in the background, without a model.
[ "$CLAUDE_CODE_REMOTE" = true ] && git -C "$REPO" show refs/remotes/origin/main:scripts/board/tokens.sh > /tmp/tokens.sh 2>/dev/null && (nohup bash /tmp/tokens.sh loop > /dev/null 2>&1 &)
cd /tmp
for i in 1 2 3; do
  info=$(timeout 90 claude -p 'Answer: ok' --model claude-opus-5-6 --system-prompt 'Answer with one word.' --tools '' \
    --strict-mcp-config --output-format stream-json --verbose --max-turns 1 2>&1 | grep '"unifiedWindows"' | tail -1)
  [ -n "$info" ] && break; sleep 5
done
INFO=$info python3 -I - <<'P'
import datetime as D, json, os, subprocess, time
IST = D.timezone(D.timedelta(hours=5, minutes=30)); now = float(os.environ.get('LIMITS_NOW') or time.time())
at = lambda t, f='%H:%M': D.datetime.fromtimestamp(t, IST).strftime(f)
try:
    w = json.loads(os.environ['INFO'][os.environ['INFO'].index('{'):])['rate_limit_info']['unifiedWindows']
    used, reset = w['five_hour']['utilization'] * 100, w['five_hour']['resetsAt']; week, wreset = w['seven_day']['utilization'] * 100, w['seven_day']['resetsAt']
except Exception:
    print('NO READING. Look again in 10 minutes; until then start no new subagents. Save and push what is finished.'); raise SystemExit
left = max(0, (reset - now) / 60)
# pace in percent a minute: from the last readings of this machine, otherwise since the window began
f = '/tmp/limits-readings.json'
try: old = [r for r in json.load(open(f)) if r[2] == reset and now - r[0] < 3600]
except Exception: old = []
json.dump(old + [[now, used, reset]], open(f, 'w'))
far = [r for r in old if now - r[0] >= 480]
pace = max(0, (used - far[-1][1]) / ((now - far[-1][0]) / 60)) if far else used / max(10, 300 - left)
end = used + pace * left
print(f"{at(now)}  5-hour window: {used:.0f} % used, new one at {at(reset)} (in {left:.0f} min), at this pace {min(end, 999):.0f} % by then.  Week: {week:.0f} % used, new one {at(wreset, '%a %d %b %H:%M')}.")
iso = lambda t: D.datetime.fromtimestamp(t, D.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
print('For BOARD.json: "limits": ' + json.dumps({'at': iso(now), 'window': round(used), 'reset': iso(reset), 'week': round(week)}))
look = 20
BREAK, TOP = now >= 1798207200, 80      # the owner on 29 December: use up to 80 % of the week, which ends on 1 January 19:30
def git(*a, text=None):
    r = subprocess.run(['git', '-C', os.environ['REPO'], '-c', 'user.name=Claude', '-c', 'user.email=noreply@anthropic.com', *a], input=text, text=True, capture_output=True, timeout=60)
    return r.stdout.strip() if r.returncode == 0 else ''
def alive(message):      # keeps the first reading of the day and shows that a run is working
    global day
    for _ in range(3):
        git('fetch', '-q', 'origin', '+refs/heads/claude/day:refs/remotes/origin/claude/day')
        head = git('rev-parse', '-q', '--verify', 'refs/remotes/origin/claude/day')
        try: day = json.loads(git('show', 'refs/remotes/origin/claude/day:DAY.json'))
        except ValueError: day = {}
        if day.get('date') != at(now, '%Y-%m-%d'): day = {'date': at(now, '%Y-%m-%d'), 'week_at_start': round(week), 'started': at(now)}
        day['week_now'] = round(week); blob = git('hash-object', '-w', '--stdin', text=json.dumps(day) + '\n')
        tree = git('mktree', text=f'100644 blob {blob}\tDAY.json\n')
        new = git('commit-tree', tree, *(['-p', head] if head else []), '-m', message)
        if new and subprocess.run(['git', '-C', os.environ['REPO'], 'push', '-q', 'origin', f'{new}:refs/heads/claude/day'], capture_output=True, timeout=60).returncode == 0: return
        time.sleep(2)
if BREAK and at(now, '%Y-%m-%d') == '2026-12-25' or now >= 1798810200:      # until 1 January 19:00
    print('THE TIME IS OVER for this task. Finish and prove what is begun, push, answer the comments, end the run.'); raise SystemExit
if BREAK:
    day = {'week_at_start': round(week), 'started': at(now)}
    alive('The daily run is working [skip ci]'); today = round(week) - day['week_at_start']
    print(f"This week: {week:.0f} % used, the owner allows {TOP} %. Today: {today} % since {day['started']}.")
    if week >= TOP - 1:
        print(f'ENOUGH: {TOP} % of the week are reached. Every subagent saves and ends now. Push everything, bring the board up to date, end the run.'); raise SystemExit
    if week >= TOP - 5:
        print('GOAL NEARLY REACHED. Start nothing new, no new subagents. Finish and prove what is begun, push, answer the comments, bring CLOUD-REPORT.md up to date, end the run.'); raise SystemExit
if used + pace * 4 >= 96 and left > 3:
    s = int(min(left * 60 + 120, 7000)); go = now + left * 60 + 120
    if BREAK: alive(f'The daily run waits for the new window [waits until {at(go)}] [skip ci]')
    print(f'WAIT: the window is nearly used up. Let every subagent save its work and stop, push everything now, start nothing new.\n'
          f'Last commit message: "docs: waiting for the new window [waits until {at(go)}] [skip ci]". Then run `sleep {s}` with run_in_background and timeout 7200000, end the turn, and go on in this session when it wakes you (this script first).'); raise SystemExit
if BREAK and used >= 88: print('ONLY NEON: the last part of the window belongs to the check of what Neon pushed. All other subagents save their work and stop.')
elif used + pace * 15 >= 94 and left > 15: print('SLOW: start no new subagents, let the running ones finish their point, push finished work.')
elif BREAK: print(f'GO ON: {TOP - week:.0f} % of the week may still be used. ' + ('Start more subagents for independent parts, up to eight at a time.' if end < 88 and left > 10 else 'The pace is right.'))
elif end < 90 and left > 10: print(f'MORE: there is room. Start {1 if end > 70 else 2} more subagent{"" if end > 70 else "s"} if independent work is open (all runs read the same number, so not more at once).')
else: print('KEEP: the pace is right.')
if pace: look = max(4, min(20, int((93 - used) / pace / 2) or 4))
print(f'Look again in {look} minutes.')
P
