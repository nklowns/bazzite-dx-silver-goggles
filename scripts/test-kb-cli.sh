#!/usr/bin/env bash

# Hermetic CLI-contract tests for the Python KB helpers:
#   - files/system/usr/bin/kb-maps-fetch
#   - files/system/usr/bin/kb-zim-fetch
# Help/version/usage errors must use sysexits and never touch the network or host state.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
maps_fetch="${repo_root}/files/system/usr/bin/kb-maps-fetch"
zim_fetch="${repo_root}/files/system/usr/bin/kb-zim-fetch"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF

pass=0
fail=0
pass_test() {
	printf '  [PASS] %s\n' "$1"
	pass=$((pass + 1))
}
fail_test() {
	printf '  [FAIL] %s\n' "$1" >&2
	fail=$((fail + 1))
}

run_case() {
	local desc="$1" want_rc="$2" stream="$3" pattern="$4" script="$5"
	shift 5
	local out="${tmp}/out" err="${tmp}/err" rc=0
	set +e
	env PYTHONDONTWRITEBYTECODE=1 \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		KB_MAPS_DIR="$tmp/maps" \
		KB_ZIM_DIR="$tmp/zim" \
		timeout 5 python3 "$script" "$@" >"$out" 2>"$err"
	rc=$?
	set -e
	if [[ "$rc" != "$want_rc" ]]; then
		fail_test "$desc (rc=$rc, expected $want_rc)"
		return
	fi
	local haystack="$out"
	[[ "$stream" == stderr ]] && haystack="$err"
	if ! grep -q -- "$pattern" "$haystack"; then
		fail_test "$desc (missing '$pattern' on $stream)"
		return
	fi
	pass_test "$desc"
}

echo "Running hermetic KB CLI tests..."

run_case "kb-maps-fetch --help exits 0" 0 stdout '^usage: kb-maps-fetch' "$maps_fetch" --help
run_case "kb-maps-fetch --version prints metadata" 0 stdout '^kb-maps-fetch 0123456 2026-12-23$' "$maps_fetch" --version
run_case "kb-maps-fetch unknown option exits 64" 64 stderr '^usage: kb-maps-fetch' "$maps_fetch" --bogus
run_case "kb-maps-fetch unknown preset exits 64" 64 stderr 'Preset ou URL desconhecido' "$maps_fetch" does-not-exist

run_case "kb-zim-fetch --help exits 0" 0 stdout '^usage: kb-zim-fetch' "$zim_fetch" --help
run_case "kb-zim-fetch --version prints metadata" 0 stdout '^kb-zim-fetch 0123456 2026-12-23$' "$zim_fetch" --version
run_case "kb-zim-fetch unknown option exits 64" 64 stderr '^usage: kb-zim-fetch' "$zim_fetch" --bogus

echo "KB CLI tests: $pass passed, $fail failed."
[[ "$fail" -eq 0 ]]
