#!/usr/bin/env python3
"""Find a button in an Android uiautomator dump.
Usage: python3 tools/uitap.py "Start sharing" [--contains] < ui.xml
Prints "x y" (center of the first match) and exits 0, or exits 1 if not found."""
import re
import sys

want = sys.argv[1].lower()
contains = "--contains" in sys.argv[2:]
xml = sys.stdin.read()

def attr(node, name):
    m = re.search(r' %s="([^"]*)"' % name, node)
    return m.group(1).lower() if m else None

for m in re.finditer(r"<node [^>]*>", xml):
    node = m.group(0)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node)
    if not b:
        continue
    for name in ("text", "content-desc"):
        v = attr(node, name)
        if v and ((v == want) or (contains and want in v)):
            x1, y1, x2, y2 = map(int, b.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
