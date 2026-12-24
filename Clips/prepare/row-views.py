#!/usr/bin/env python3
"""Prints once a second how many row views of the song list the running app holds in memory: row-views.py LIBRARY.sqlite LOG [sudo]
The number comes from `heap`, a tool of macOS that looks at another process from outside and counts its objects by class.
Rows that are kept for reuse are counted too, they exist as well. If heap cannot answer, a question mark is printed, never an old number.
LOG gets the lines of heap that were counted and how long each look took."""
import re, sqlite3, subprocess, sys, time

library, log, *how = sys.argv[1:]
CLASS = "SonoKeepTableRowView"     # Sources/SonoKeepUI/Browser/TrackTableView.swift
# "   42   26880   640.0   SonoKeepUI.(SonoKeepTableRowView in _0A1B)   Swift   SonoKeepUI", or the name as the compiler writes it
LINE = re.compile(rf"^\s*(\d+)\s+\d+\s+[\d.]+\s+(?:\S*[.\d(])?{CLASS}(?: in \w+\))?\s+(?:Swift|ObjC)\b", re.M)


def count(text):
    """The number, or None if this is no list of heap or its line is not understood."""
    if not re.search(r"^\s*COUNT\s+BYTES\s+AVG\s+CLASS_NAME", text, re.M): return None
    found = LINE.findall(text)
    if len(found) == 1: return int(found[0])
    return None if found or CLASS in text else 0


def songs():
    try: return f"{sqlite3.connect(f'file:{library}?mode=ro', uri=True, timeout=5).execute('SELECT total_tracks FROM library_stats_totals').fetchone()[0]:,}"
    except (sqlite3.Error, TypeError): return "?"


def process():
    answer = subprocess.run(["pgrep", "-n", "-x", "SonoKeep"], capture_output=True, text=True).stdout.split()
    return answer[0] if answer else None


def main():
    # A title without the user's name, an empty window, no cursor.
    show = lambda text: print(text, end="", flush=True)
    show("\033]0;row views\a\033]7;\a\033[H\033[2J\033[3J\033[?25l waiting for the app")
    end = time.time() + 900; pid = None
    while not pid and time.time() < end: time.sleep(.5); pid = process()
    if not pid: return
    time.sleep(3)
    show(f"\033[3;6;40t\033[H\033[2J\033[3J")      # beside the app, now that the screen has its size
    show(f" songs {songs():>15}\n\n counted with heap:\n {CLASS}\n\n")
    with open(log, "w") as f:
        while process() == pid:
            begin = time.time()
            r = subprocess.run((["sudo", "-n"] if how == ["sudo"] else []) + ["heap", pid], capture_output=True, text=True, errors="replace")
            n, took = count(r.stdout), time.time() - begin
            show(f" {time.strftime('%H:%M:%S')} {'?' if n is None else format(n, ','):>12}\n")
            f.write(f"{time.strftime('%H:%M:%S')} {n} {took:.2f} s " + " / ".join(l.strip() for l in r.stdout.splitlines() if CLASS in l) + (" " + r.stderr.strip()[-300:] if n is None else "") + "\n"); f.flush()
            time.sleep(max(.5, 1 - took))


if __name__ == "__main__": main()
