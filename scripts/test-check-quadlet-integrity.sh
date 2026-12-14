#!/usr/bin/env bash
# Hermetic unit tests for scripts/check-quadlet-integrity.py.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="${ROOT}/scripts/check-quadlet-integrity.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

ok() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf '  [PASS] %s\n' "$name"
		pass=$((pass + 1))
	else
		printf '  [FAIL] %s (expected pass)\n' "$name" >&2
		fail=$((fail + 1))
	fi
}

bad() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf '  [FAIL] %s (expected failure)\n' "$name" >&2
		fail=$((fail + 1))
	else
		printf '  [PASS] %s\n' "$name"
		pass=$((pass + 1))
	fi
}

# 1. Valid unit with single-quoted JSON env
cat >"${TMP}/good.container" <<'EOF'
[Container]
Image=ghcr.io/example/app:1.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000001
Environment='ALLOWED_HOSTS=["localhost","127.0.0.1"]'
EOF
ok "single-quoted JSON env + digest passes" python3 "$CHECK" --units-only "${TMP}/good.container"

# 2. Unquoted JSON env fails (Quadlet strips bare double quotes)
cat >"${TMP}/bad-json.container" <<'EOF'
[Container]
Image=ghcr.io/example/app:1.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000001
Environment=ALLOWED_HOSTS=["localhost","127.0.0.1"]
EOF
bad "bare JSON double quotes in Environment= fails" python3 "$CHECK" --units-only "${TMP}/bad-json.container"

# 3. [Install] section fails
cat >"${TMP}/bad-install.container" <<'EOF'
[Container]
Image=ghcr.io/example/app:1.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000001
[Install]
WantedBy=default.target
EOF
bad "[Install] section fails" python3 "$CHECK" --units-only "${TMP}/bad-install.container"

# 4. Unpinned Image= fails
cat >"${TMP}/bad-pin.container" <<'EOF'
[Container]
Image=ghcr.io/example/app:latest
EOF
bad "unpinned Image= without @sha256 fails" python3 "$CHECK" --units-only "${TMP}/bad-pin.container"

# 5. Real repository passes full integrity + parity checks
ok "repository Quadlets + 90-verify + Renovate parity passes" bash -c "cd '$ROOT' && python3 '$CHECK'"

printf 'quadlet-integrity tests: %d passed, %d failed.\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
