#!/usr/bin/env python3
"""Keep personal references out of the image layer.

The image must describe generic capabilities. Paths that only exist on the
author's checkout (`/var/home/<user>/...`), names of the owner's local projects
and the real host/tailnet names belong in the project that needs them, never in
`files/system`, the `ujust` recipes or the package lists. The same rule already
applies to ports and Quadlet publishes; this makes it checkable instead of a
review convention.

Usage: scripts/check-image-layer.py [root ...]
Exit: 0 clean, 1 violation, 2 unreadable root.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

DEFAULT_ROOTS = (
    Path("files/system"),
    Path("files/justfiles"),
    Path("packages"),
    Path("build_files"),
)

# Host home directories the image may name. `$USER`, `*`, `[^/]+` and
# `YOUR_USER` are patterns/placeholders, and `linuxbrew` is Homebrew's own
# unprivileged user, not a person.
ALLOWED_HOME_USERS = {"$USER", "YOUR_USER", "your-user", "seu-usuario", "linuxbrew"}

HOME_RE = re.compile(r"/var/home/([\w.@-]+)")
PROJECT_RES = (
    re.compile(r"stemdeck", re.I),
    re.compile(r"pixlstash", re.I),
    re.compile(r"autonomous-media-studio", re.I),
    re.compile(r"fleshn", re.I),
    re.compile(r"mort-translator", re.I),
)
HOST_RES = (
    re.compile(r"drake-ayu"),
    re.compile(r"100\.108\.150\.113"),
)

BINARY_SUFFIXES = {".png", ".ico", ".jpg", ".jpeg", ".gif", ".webp", ".woff", ".woff2", ".ttf"}


def scan_file(path: Path) -> list[str]:
    if path.suffix.lower() in BINARY_SUFFIXES:
        return []
    try:
        text = path.read_text(errors="ignore")
    except OSError:
        return []
    problems: list[str] = []
    for number, line in enumerate(text.splitlines(), 1):
        for match in HOME_RE.finditer(line):
            user = match.group(1)
            if not user.startswith("$") and user not in ALLOWED_HOME_USERS:
                problems.append(f"{path}:{number}: personal home path /var/home/{user}")
        for regex in PROJECT_RES:
            if regex.search(line):
                problems.append(f"{path}:{number}: local project name ({regex.pattern})")
        for regex in HOST_RES:
            if regex.search(line):
                problems.append(f"{path}:{number}: real host/tailnet reference ({regex.pattern})")
    return problems


def main(argv: list[str]) -> int:
    roots = [Path(arg) for arg in argv[1:]] or list(DEFAULT_ROOTS)
    problems: list[str] = []
    for root in roots:
        if not root.exists():
            print(f"check-image-layer: {root} does not exist", file=sys.stderr)
            return 2
        if root.is_file():
            problems.extend(scan_file(root))
            continue
        for path in sorted(root.rglob("*")):
            if path.is_file() and not path.is_symlink():
                problems.extend(scan_file(path))
    for problem in problems:
        print(problem)
    if problems:
        print(f"check-image-layer: {len(problems)} reference(s) belong to a project, not the image", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
