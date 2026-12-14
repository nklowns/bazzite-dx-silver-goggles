#!/usr/bin/env python3
"""Validate Quadlet invariants beyond port rules.

Enforces four declarative contracts across files/system/etc/containers/systemd/users/*.container:
1. No [Install] section (Boot Impact Policy under user lingering).
2. Every Image= is pinned by @sha256: digest (Offline-Safe Policy).
3. Any Environment= carrying a JSON array/object ([...] or {...}) must wrap the
   KEY=VALUE pair in single quotes (Environment='KEY=[...]') so Quadlet/systemd
   does not strip bare double quotes at unit-generation time.
4. Parity: every .container unit is registered in build_files/90-verify.sh and
   tracked in .github/renovate.json5 (unless --units-only is passed for unit tests).

Usage: scripts/check-quadlet-integrity.py [--units-only] [unit-dir ...]
Exit: 0 clean, 1 violation, 2 unreadable input.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

DEFAULT_DIR = Path("files/system/etc/containers/systemd/users")
VERIFY_FILE = Path("build_files/90-verify.sh")
RENOVATE_FILE = Path(".github/renovate.json5")

ENV_JSON_UNQUOTED_RE = re.compile(r"^Environment=([A-Za-z_][A-Za-z0-9_]*)=([\[{].*[\]}])$")


def check_unit(path: Path) -> list[str]:
    errors: list[str] = []
    lines = path.read_text(encoding="utf-8").splitlines()
    has_image = False
    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if line == "[Install]":
            errors.append(f"L{lineno}: [Install] section forbidden (violates Boot Impact Policy)")
        elif line.startswith("Image="):
            has_image = True
            img = line.split("=", 1)[1].strip()
            if "@sha256:" not in img:
                errors.append(f"L{lineno}: Image={img} is not pinned by @sha256: digest")
        elif line.startswith("Environment="):
            m = ENV_JSON_UNQUOTED_RE.match(line)
            if m and '"' in m.group(2):
                var = m.group(1)
                errors.append(
                    f"L{lineno}: Environment={var}=... contains bare JSON double quotes; "
                    f"wrap in single quotes (Environment='{var}=...')"
                )
    if not has_image:
        errors.append("missing Image= directive")
    return errors


def check_parity(files: list[Path], verify_path: Path, renovate_path: Path) -> list[str]:
    errors: list[str] = []
    verify_txt = verify_path.read_text(encoding="utf-8") if verify_path.is_file() else ""
    renovate_txt = renovate_path.read_text(encoding="utf-8") if renovate_path.is_file() else ""
    for path in files:
        name = path.name
        if verify_txt and name not in verify_txt:
            errors.append(f"{path}: missing from {verify_path}")
        if renovate_txt:
            img_m = re.search(r"^Image=([^:@\s]+)", path.read_text(encoding="utf-8"), re.M)
            img_repo = img_m.group(1) if img_m else ""
            covered = (
                name in renovate_txt
                or (img_repo and img_repo in renovate_txt)
                or (name.startswith("kb-") and "kb-*.container" in renovate_txt)
                or (name.startswith("rustdesk-") and "rustdesk-*.container" in renovate_txt)
            )
            if not covered:
                errors.append(f"{path}: missing Renovate tracking in {renovate_path} ({img_repo})")
    return errors


def main(argv: list[str]) -> int:
    units_only = False
    args: list[str] = []
    for a in argv[1:]:
        if a == "--units-only":
            units_only = True
        else:
            args.append(a)

    targets = [Path(a) for a in args] or [DEFAULT_DIR]
    files: list[Path] = []
    for t in targets:
        if t.is_dir():
            files.extend(sorted(t.glob("*.container")))
        elif t.is_file():
            files.append(t)
        else:
            print(f"❌ not found: {t}", file=sys.stderr)
            return 2
    if not files:
        print("❌ no .container files found", file=sys.stderr)
        return 2

    failed = False
    for path in files:
        for err in check_unit(path):
            print(f"❌ {path}: {err}")
            failed = True

    if not units_only:
        for err in check_parity(files, VERIFY_FILE, RENOVATE_FILE):
            print(f"❌ parity: {err}")
            failed = True

    if not failed:
        mode = "units-only" if units_only else "units + verify/Renovate parity"
        print(f"ok: {len(files)} Quadlet unit(s) passed integrity checks ({mode})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
