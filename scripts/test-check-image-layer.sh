#!/usr/bin/env bash
# Hermetic tests for scripts/check-image-layer.py.
set -euo pipefail

ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
CHECK="${ROOT}/scripts/check-image-layer.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
assert_ok() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf '  [PASS] %s\n' "$name"
		pass=$((pass + 1))
	else
		printf '  [FAIL] %s\n' "$name"
		fail=$((fail + 1))
	fi
}
assert_fail() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf '  [FAIL] %s (expected a failure)\n' "$name"
		fail=$((fail + 1))
	else
		printf '  [PASS] %s\n' "$name"
		pass=$((pass + 1))
	fi
}

mkdir -p "${TMP}/good/files/system" "${TMP}/bad-home/files/system" \
	"${TMP}/bad-project/files/justfiles" "${TMP}/bad-host/files/system"

cat >"${TMP}/good/files/system/ok.sh" <<'EOF'
echo "${XDG_DATA_HOME:-$HOME/.local/share}"
/var/home/$USER/workspace
/var/home/YOUR_USER/workspace
/var/home/linuxbrew/.linuxbrew/bin
/var/home/[^/]+/Pictures
EOF
printf '%s\n' 'source /var/home/alice/dev/project/run.sh' >"${TMP}/bad-home/files/system/bad.sh"
printf '%s\n' '# deploy StemDeck on 61401' >"${TMP}/bad-project/files/justfiles/66.just"
printf '%s\n' 'curl http://100.108.150.113:61380/' >"${TMP}/bad-host/files/system/bad.sh"

assert_ok "placeholders, \$USER, linuxbrew and regex paths pass" \
	python3 "$CHECK" "${TMP}/good"
assert_fail "a real home directory fails" \
	python3 "$CHECK" "${TMP}/bad-home"
assert_fail "a local project name fails" \
	python3 "$CHECK" "${TMP}/bad-project"
assert_fail "a real tailnet address fails" \
	python3 "$CHECK" "${TMP}/bad-host"
assert_ok "the image tree is clean" \
	python3 "$CHECK" "${ROOT}/files/system" "${ROOT}/files/justfiles" "${ROOT}/packages" "${ROOT}/build_files"

printf 'check-image-layer tests: %d passed, %d failed.\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
