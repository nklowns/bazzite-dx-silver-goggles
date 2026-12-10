#!/usr/bin/env python3
"""Validate the publish rules of the image's Quadlet units.

From AGENTS.md ("Reserved Port Range"):

* every ``PublishPort=`` binds ``127.0.0.1`` and names an explicit host port;
* no image unit publishes in ``61400-61499`` (the owner's project range);
* a ``Network=host`` unit cannot carry ``PublishPort=`` (podman ignores it) and
  is reported because its ports come from the application config, where this
  checker cannot see them.

The earlier inline check only matched ``PublishPort=127.0.0.1:<port>``, so
``PublishPort=61400:80`` (all interfaces), ``[::1]:…``, ``192.168.x.y:…`` and
``Network=host`` units all slipped through. This parses the full podman syntax
``[[ip]:][hostPort:]containerPort[/proto]``.

Usage: scripts/check-quadlet-ports.py [unit-dir ...]
Exit: 0 clean (warnings allowed), 1 violation, 2 unreadable input.
"""
from __future__ import annotations

import sys
from pathlib import Path

PROJECT_RANGE = range(61400, 61500)
LOOPBACK = "127.0.0.1"
DEFAULT_DIR = Path("files/system/etc/containers/systemd/users")


def split_publish(spec: str) -> tuple[str, str, str] | None:
    """Return ``(host_ip, host_port, container_port)`` or None when unparseable.

    podman publishes with ``[[ip]:][hostPort:]containerPort[/protocol]``; the
    host port may be omitted (random) and the IP may be a bracketed IPv6.
    """
    spec = spec.strip()
    if "/" in spec:
        spec = spec.rsplit("/", 1)[0]
    ip = host_port = container = ""
    if spec.startswith("["):
        end = spec.find("]")
        if end < 0:
            return None
        ip = spec[1:end]
        rest = spec[end + 1 :].lstrip(":")
        parts = rest.split(":")
    else:
        parts = spec.split(":")
        if len(parts) == 3:
            ip, host_port, container = parts
            return ip, host_port, container
    if len(parts) == 2:
        host_port, container = parts
    elif len(parts) == 1:
        container = parts[0]
    else:
        return None
    return ip, host_port, container


def check_file(path: Path) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    lines = path.read_text(encoding="utf-8").splitlines()
    codes = [line.strip() for line in lines if line.strip() and not line.lstrip().startswith(("#", ";"))]
    network_host = any(line == "Network=host" for line in codes)
    publishes = [line.split("=", 1)[1] for line in codes if line.startswith("PublishPort=")]

    if network_host:
        if publishes:
            errors.append("Network=host together with PublishPort (podman ignores the publish)")
        warnings.append("Network=host: ports come from the app config; review the binds by hand")

    for spec in publishes:
        parsed = split_publish(spec)
        if parsed is None:
            errors.append(f"unparseable PublishPort={spec}")
            continue
        ip, host_port, _container = parsed
        if ip != LOOPBACK:
            errors.append(
                f"PublishPort={spec} binds {ip or 'all interfaces'} (must be {LOOPBACK})"
            )
        if not host_port.isdigit():
            errors.append(f"PublishPort={spec} has no explicit host port (random host port)")
        elif int(host_port) in PROJECT_RANGE:
            errors.append(f"PublishPort={spec} uses the project range 61400-61499")
    return errors, warnings


def main(argv: list[str]) -> int:
    targets = [Path(arg) for arg in argv[1:]] or [DEFAULT_DIR]
    files: list[Path] = []
    for target in targets:
        if target.is_dir():
            files.extend(sorted(target.glob("*.container")))
        elif target.is_file():
            files.append(target)
        else:
            print(f"❌ not found: {target}", file=sys.stderr)
            return 2
    if not files:
        print(f"❌ no .container files under {', '.join(str(t) for t in targets)}", file=sys.stderr)
        return 2

    failed = False
    for path in files:
        errors, warnings = check_file(path)
        for warning in warnings:
            print(f"⚠️  {path}: {warning}")
        for error in errors:
            print(f"❌ {path}: {error}")
            failed = True
    if not failed:
        print(f"ok: {len(files)} Quadlet unit(s) publish loopback only, outside 61400-61499")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
