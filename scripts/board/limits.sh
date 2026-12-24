#!/bin/bash
# How much of the plan's limits is used, and what a run should do now. For the cloud runs:
#   scripts/board/limits.sh          one reading (a few seconds, costs next to nothing)
# The numbers come from the claude command line tool's own report. They count everything on the plan, all runs together.
cd /tmp
for i in 1 2 3; do
  info=$(timeout 90 claude -p 'Answer: ok' --model claude-opus-5-6 --system-prompt 'Answer with one word.' --tools '' \
    --strict-mcp-config --output-format stream-json --verbose --max-turns 1 2>&1 | grep '"unifiedWindows"' | tail -1)
  [ -n "$info" ] && break; sleep 5
done
INFO=$info python3 -I - <<'P'
import datetime as D, json, os, time
IST = D.timezone(D.timedelta(hours=5, minutes=30)); now = time.time()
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
if now >= 1798207200 and week >= 40:
    print('STOP: this project may use 40 % of this week. Save, push, answer the comments, end the run.'); raise SystemExit
if used + pace * 4 >= 96 and left > 3:
    s = int(min(left * 60 + 120, 7000)); go = now + left * 60 + 120
    print(f'WAIT: the window is nearly used up. Let every subagent save its work and stop, push everything now, start nothing new.\n'
          f'Last commit message: "docs: waiting for the new window [waits until {at(go)}] [skip ci]". Then run `sleep {s}` with run_in_background and timeout 7200000, end the turn, and go on in this session when it wakes you (this script first).'); raise SystemExit
if used + pace * 15 >= 94 and left > 15: print('SLOW: start no new subagents, let the running ones finish their point, push finished work.')
elif end < 90 and left > 10: print(f'MORE: there is room. Start {1 if end > 70 else 2} more subagent{"" if end > 70 else "s"} if independent work is open (all runs read the same number, so not more at once).')
else: print('KEEP: the pace is right.')
if pace: look = max(4, min(20, int((93 - used) / pace / 2) or 4))
print(f'Look again in {look} minutes.')
P
