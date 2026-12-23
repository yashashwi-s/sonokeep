#!/usr/bin/env python3
"""Prints the crash reports macOS wrote in the last hours, so a crashed test explains itself in the log.

Usage: scripts/print-crash-reports.py [process name ...]     without names: every process
"""
import glob
import json
import os
import sys
import time

FOLDERS = ["~/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"]
MAX_AGE_SECONDS = 3 * 3600
MAX_REPORTS = 5


def newest_reports(names):
    found = []
    for folder in FOLDERS:
        for path in glob.glob(os.path.join(os.path.expanduser(folder), "*.ips")):
            written = os.path.getmtime(path)
            if time.time() - written > MAX_AGE_SECONDS:
                continue
            if not names or any(os.path.basename(path).lower().startswith(name.lower()) for name in names):
                found.append((written, path))
    return [path for _, path in sorted(found, reverse=True)]


def print_frames(thread, images, limit):
    for frame in thread.get("frames", [])[:limit]:
        image = images[frame["imageIndex"]].get("name", "?") if frame.get("imageIndex", -1) < len(images) else "?"
        place = frame.get("symbol") or f"offset {frame.get('imageOffset', 0):#x}"
        if frame.get("sourceFile"):
            place += f"  ({frame['sourceFile']}:{frame.get('sourceLine', '?')})"
        print(f"    {image:<28} {place}")


def print_report(path):
    with open(path, errors="replace") as file:
        header, _, body = file.read().partition("\n")
    try:
        report = json.loads(body)
    except ValueError:
        print(f"=== {path} can't be read: {header[:200]}")
        return
    exception = report.get("exception", {})
    print(f"\n=== {report.get('procName')} crashed at {report.get('captureTime')}: "
          f"{exception.get('type')} {exception.get('signal', '')} {exception.get('subtype', '')}")
    print("    Reason:", (report.get("termination") or {}).get("indicator"), report.get("asi") or "")
    images = report.get("usedImages", [])
    for index, thread in enumerate(report.get("threads", [])):
        title = f"Thread {index} {thread.get('name') or ''} {thread.get('queue') or ''}".rstrip()
        if thread.get("triggered"):
            print(f"  {title}  <- crashed")
            print_frames(thread, images, 60)
        elif any(frame.get("sourceFile") for frame in thread.get("frames", [])):
            # What SonoKeep's own code was doing elsewhere at that moment. A crash often needs two threads.
            print(f"  {title}")
            print_frames(thread, images, 20)


def main():
    names = sys.argv[1:]
    # macOS writes a report some seconds after the crash.
    for _ in range(6):
        reports = newest_reports(names)
        if reports:
            time.sleep(5)
            reports = newest_reports(names)
            break
        time.sleep(5)
    else:
        print("No crash report was written: the tests failed without a crash.")
        return
    for path in reports[:MAX_REPORTS]:
        print_report(path)


main()
