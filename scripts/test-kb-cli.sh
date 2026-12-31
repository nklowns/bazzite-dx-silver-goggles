#!/usr/bin/env bash

# Hermetic CLI-contract tests for the Python KB helpers:
#   - files/system/usr/bin/kb-maps-fetch
#   - files/system/usr/bin/kb-zim-fetch
# Help/version/usage errors must use sysexits and never touch the network or host state.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
maps_fetch="${repo_root}/files/system/usr/bin/kb-maps-fetch"
zim_fetch="${repo_root}/files/system/usr/bin/kb-zim-fetch"
kb_library_sync="${repo_root}/files/system/usr/libexec/kb-library-sync"
cli_lib="${repo_root}/files/system/usr/libexec/bazzite-dx-cli"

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

# kb-library-sync: Kiwix 4 OPDS library generation/migration, with podman mocked.
echo "Running kb-library-sync OPDS tests..."
mock_bin="${tmp}/mock-bin"
mkdir -p "$mock_bin"
podman_log="${tmp}/podman.log"
: >"$podman_log"
cat >"${mock_bin}/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG:?}"
vol=""
while [[ $# -gt 0 ]]; do
	if [[ "$1" == "-v" ]]; then
		vol="$2"
		shift 2
	else
		shift
	fi
done
zim_dir="${vol%:/data:rw}"
cat >"${zim_dir}/.library.xml.tmp" <<'FEED'
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"></feed>
FEED
EOF
chmod +x "${mock_bin}/podman"

# Zero ZIMs: writes an empty OPDS feed without invoking podman.
mkdir -p "${tmp}/zim-empty"
env PATH="${mock_bin}:$PATH" MOCK_LOG="$podman_log" BZ_DX_CLI_LIB="$cli_lib" \
	BZ_DX_BUILD_INFO="$tmp/build-info" KB_ZIM_DIR="${tmp}/zim-empty" \
	KB_KIWIX_UNIT="${tmp}/missing-unit.container" \
	timeout 5 "$kb_library_sync" >"${tmp}/out" 2>"${tmp}/err"
if grep -q '<feed' "${tmp}/zim-empty/library.xml" &&
	grep -q '</feed>' "${tmp}/zim-empty/library.xml" &&
	! grep -q '<library' "${tmp}/zim-empty/library.xml" &&
	[[ ! -s "$podman_log" ]]; then
	pass_test "kb-library-sync seeds an empty OPDS feed without podman"
else
	fail_test "kb-library-sync seeds an empty OPDS feed without podman"
fi

# Existing ZIMs: replaces legacy XML with OPDS from kiwix-manage using the unit image.
mkdir -p "${tmp}/zim-data"
printf 'zim-a' >"${tmp}/zim-data/a.zim"
printf 'zim-b' >"${tmp}/zim-data/b.zim"
printf '<library version="1.0"></library>\n' >"${tmp}/zim-data/library.xml"
cat >"${tmp}/kiwix.container" <<'EOF'
[Container]
Image=ghcr.io/kiwix/kiwix-serve:4.0.0@sha256:0000000000000000000000000000000000000000000000000000000000000001
EOF
env PATH="${mock_bin}:$PATH" MOCK_LOG="$podman_log" BZ_DX_CLI_LIB="$cli_lib" \
	BZ_DX_BUILD_INFO="$tmp/build-info" KB_ZIM_DIR="${tmp}/zim-data" \
	KB_KIWIX_UNIT="${tmp}/kiwix.container" \
	timeout 5 "$kb_library_sync" >"${tmp}/out" 2>"${tmp}/err"
if grep -q '<feed' "${tmp}/zim-data/library.xml" &&
	! grep -q '<library' "${tmp}/zim-data/library.xml" &&
	grep -q 'kiwix-manage' "$podman_log" &&
	grep -q '/data/.library.xml.tmp add /data/a.zim /data/b.zim' "$podman_log" &&
	grep -q 'kiwix-serve:4.0.0' "$podman_log"; then
	pass_test "kb-library-sync migrates legacy XML to OPDS with the unit image"
else
	fail_test "kb-library-sync migrates legacy XML to OPDS with the unit image"
fi

# Failure keeps the previous library intact and returns EX_SOFTWARE.
printf '<library version="1.0"></library>\n' >"${tmp}/zim-data/library.xml"
cat >"${mock_bin}/podman" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "${mock_bin}/podman"
rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$podman_log" BZ_DX_CLI_LIB="$cli_lib" \
	BZ_DX_BUILD_INFO="$tmp/build-info" KB_ZIM_DIR="${tmp}/zim-data" \
	KB_KIWIX_UNIT="${tmp}/kiwix.container" \
	timeout 5 "$kb_library_sync" >"${tmp}/out" 2>"${tmp}/err" || rc=$?
if [[ "$rc" -eq 70 ]] && grep -q '<library version' "${tmp}/zim-data/library.xml"; then
	pass_test "kb-library-sync failure returns 70 and preserves the existing library"
else
	fail_test "kb-library-sync failure returns 70 and preserves the existing library (rc=$rc)"
fi

# Missing ZIM directory returns EX_UNAVAILABLE (69).
rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$podman_log" BZ_DX_CLI_LIB="$cli_lib" \
	BZ_DX_BUILD_INFO="$tmp/build-info" KB_ZIM_DIR="${tmp}/does-not-exist" \
	timeout 5 "$kb_library_sync" >"${tmp}/out" 2>"${tmp}/err" || rc=$?
if [[ "$rc" -eq 69 ]] && grep -q 'does not exist' "${tmp}/err"; then
	pass_test "kb-library-sync missing ZIM directory exits 69"
else
	fail_test "kb-library-sync missing ZIM directory exits 69 (rc=$rc)"
fi

echo "KB CLI tests: $pass passed, $fail failed."
[[ "$fail" -eq 0 ]]
