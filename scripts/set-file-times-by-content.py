#!/usr/bin/env python3
"""Gives every source file a modification time made from its content.

A fresh checkout stamps all files with the current time, and the Swift compiler then takes every one of them for changed
and rebuilds everything, even with last time's build folder in place. With these times only files that really changed
count as changed.
"""
import os
import subprocess

files = subprocess.check_output(["git", "ls-files", "-s", "-z", "Package.swift", "Sources", "Tests"])
for entry in filter(None, files.split(b"\0")):
    details, path = entry.split(b"\t", 1)
    content = int(details.split()[1][:7], 16)
    time = 978_307_200 + content  # 1 January 2001 and up to eight years later
    os.utime(path, (time, time), follow_symlinks=False)
