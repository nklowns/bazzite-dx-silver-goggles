#!/usr/bin/env bash

# Hermetic tests for files/system/usr/bin/ai-vram-purge CLI safety and dispatch.
# The real script is copied to a temp dir with /usr/libexec/dx-svc swapped for a
# mock, so help/version/invalid usage can never stop host services.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
src="${repo_root}/files/system/usr/bin/ai-vram-purge"
lib="${repo_root}/files/system/usr/libexec/bazzite-dx-cli"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mock_bin="${tmp}/bin"
mkdir -p "$mock_bin"
log="${tmp}/calls.log"
: >"$log"
cat >"$tmp/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF

cat >"${mock_bin}/dx-svc" <<'EOF'
#!/usr/bin/env bash
printf 'dx-svc %s\n' "$*" >>"${MOCK_LOG:?}"
EOF
cat >"${mock_bin}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"${MOCK_LOG:?}"
EOF
chmod +x "${mock_bin}"/*

purge="${tmp}/ai-vram-purge"
sed -e "s#/usr/libexec/dx-svc#${mock_bin}/dx-svc#g" "$src" >"$purge"
chmod +x "$purge"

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
	local desc="$1" want_rc="$2" want_stream="$3" pattern="$4"
	shift 4
	: >"$log"
	local out="${tmp}/out" err="${tmp}/err" rc=0
	set +e
	env PATH="${mock_bin}:$PATH" \
		MOCK_LOG="$log" \
		BZ_DX_CLI_LIB="$lib" \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		timeout 5 "$purge" "$@" >"$out" 2>"$err"
	rc=$?
	set -e
	if [[ "$rc" != "$want_rc" ]]; then
		fail_test "$desc (rc=$rc, expected $want_rc)"
		return
	fi
	local haystack="$out"
	[[ "$want_stream" == stderr ]] && haystack="$err"
	if [[ -n "$pattern" ]] && ! grep -q -- "$pattern" "$haystack"; then
		fail_test "$desc (missing '$pattern' on $want_stream)"
		return
	fi
	if [[ -s "$log" ]]; then
		fail_test "$desc (side effect: $(tr '\n' ' ' <"$log"))"
		return
	fi
	pass_test "$desc"
}

echo "Running hermetic ai-vram-purge tests..."

run_case "--help prints usage to stdout and exits 0 without stopping services" 0 stdout '^usage: ai-vram-purge' --help
run_case "-h prints usage to stdout and exits 0 without stopping services" 0 stdout '^usage: ai-vram-purge' -h
run_case "--version prints image revision and date without side effects" 0 stdout '^ai-vram-purge 0123456 2026-12-23$' --version
run_case "unexpected argument exits 64 without stopping services" 64 stderr 'unexpected argument: down' down

: >"$log"
rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$log" BZ_DX_CLI_LIB="$lib" \
	timeout 5 "$purge" >"${tmp}/out" 2>"${tmp}/err" || rc=$?
if [[ "$rc" -eq 0 ]] && grep -qx 'dx-svc down gpu' "$log"; then
	pass_test "no arguments delegates to dx-svc down gpu"
else
	fail_test "no arguments delegates to dx-svc down gpu (rc=$rc, log=$(tr '\n' ' ' <"$log"))"
fi

# Without dx-svc it falls back to stopping the three GPU units directly.
fallback="${tmp}/ai-vram-purge-fallback"
sed -e "s#/usr/libexec/dx-svc#${tmp}/missing-dx-svc#g" "$src" >"$fallback"
# Also neutralize the relative fallback by running from a directory with no libexec sibling.
mkdir -p "${tmp}/isolated"
cp "$fallback" "${tmp}/isolated/ai-vram-purge"
chmod +x "${tmp}/isolated/ai-vram-purge"
: >"$log"
rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$log" BZ_DX_CLI_LIB="$lib" \
	timeout 5 "${tmp}/isolated/ai-vram-purge" >"${tmp}/out" 2>"${tmp}/err" || rc=$?
if [[ "$rc" -eq 0 ]] &&
	grep -q 'systemctl --user stop aistudio-visual.service' "$log" &&
	grep -q 'systemctl --user stop aistudio-audio.service' "$log" &&
	grep -q 'systemctl --user stop llama-swap.service' "$log"; then
	pass_test "fallback stops aistudio-visual, aistudio-audio and llama-swap"
else
	fail_test "fallback stops the three GPU services (rc=$rc, log=$(tr '\n' ' ' <"$log"))"
fi

echo "ai-vram-purge tests: $pass passed, $fail failed."
[[ "$fail" -eq 0 ]]
