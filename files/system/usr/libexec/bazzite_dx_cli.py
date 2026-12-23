"""Shared CLI contract helpers for Silver Goggles Python entry scripts.

Small helpers only: sysexits exit constants, argparse with EX_USAGE (64) and a
side-effect-free --version printing "<name> <short-sha> <YYYY-MM-DD>".
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

EX_OK = 0
EX_USAGE = 64
EX_DATAERR = 65
EX_NOINPUT = 66
EX_UNAVAILABLE = 69
EX_SOFTWARE = 70
EX_TEMPFAIL = 75
EX_PROTOCOL = 76
EX_NOPERM = 77
EX_CONFIG = 78


class DxArgumentParser(argparse.ArgumentParser):
    """argparse with sysexits usage errors (64 instead of 2)."""

    def error(self, message: str) -> None:
        self.print_usage(sys.stderr)
        self.exit(EX_USAGE, f"{self.prog}: error: {message}\n")


def version_string(name: str) -> str:
    """Return "<name> <short-sha> <YYYY-MM-DD>".

    Reads image build metadata first, then falls back to the checkout's git
    HEAD when running from the repository.
    """
    info = Path(os.environ.get("BZ_DX_BUILD_INFO", "/usr/share/ublue-os/silver-goggles/build-info"))
    sha = ""
    date = ""
    if info.is_file():
        try:
            for line in info.read_text(encoding="utf-8", errors="replace").splitlines():
                if line.startswith("IMAGE_REVISION="):
                    sha = line.split("=", 1)[1].strip().strip("\"'")
                elif line.startswith("IMAGE_CREATED="):
                    date = line.split("=", 1)[1].strip().strip("\"'")
        except OSError:
            pass
    if not re.fullmatch(r"[0-9a-fA-F]{7,}", sha) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}(T.*)?", date):
        caller = Path(sys.argv[0]).resolve().parent
        try:
            sha = subprocess.run(
                ["git", "-C", str(caller), "rev-parse", "--short", "HEAD"],
                capture_output=True, text=True, timeout=5,
            ).stdout.strip()
            date = subprocess.run(
                ["git", "-C", str(caller), "log", "-1", "--format=%cs"],
                capture_output=True, text=True, timeout=5,
            ).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            sha = date = ""
    if not re.fullmatch(r"[0-9a-fA-F]{7,}", sha):
        sha = "unknown"
    else:
        sha = sha[:7]
    date = date.split("T", 1)[0]
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        date = "unknown"
    return f"{name} {sha} {date}"


class _VersionAction(argparse.Action):
    def __init__(self, option_strings, dest, name: str, **kwargs):
        super().__init__(option_strings, dest, nargs=0, **kwargs)
        self._name = name

    def __call__(self, parser, namespace, values, option_string=None):
        print(version_string(self._name))
        parser.exit(EX_OK)


def add_version(parser: argparse.ArgumentParser, name: str) -> None:
    """Register --version without reading config or touching the host."""
    parser.add_argument(
        "--version",
        action=_VersionAction,
        name=name,
        help="print version and exit",
    )
