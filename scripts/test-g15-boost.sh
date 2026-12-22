#!/usr/bin/env bash

# Hermetic tests for files/system/usr/bin/g15-boost and the CLI contract.
#
# `g15-boost --help`, `--version` and malformed usage must never reach busctl,
# the power profile, /usr/bin/ai-vram-purge or /usr/bin/g15-power. The wrapper
# is copied to a temp dir with absolute purge/g15-power paths swapped to mock
# sentinels, so a regression cannot stop host services.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
src="${repo_root}/files/system/usr/bin/g15-boost"
lib="${repo_root}/files/system/usr/libexec/bazzite-dx-cli"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mock_bin="${tmp}/bin"
mkdir -p "$mock_bin"
log="${tmp}/calls.log"
state="${tmp}/ppd"
out="${tmp}/out"
err="${tmp}/err"
: >"$log"
printf 'balanced\n' >"$state"

cat >"$tmp/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF

cat >"${mock_bin}/busctl" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
printf 'busctl %s\n' "$*" >>"${MOCK_LOG:?}"
verb="${2:-}"
case "$verb" in
get-property)
	[[ "${MOCK_PPD_UNAVAILABLE:-0}" == 1 ]] && exit 1
	printf 's "%s"\n' "$(cat "$MOCK_PPD_FILE")"
	;;
set-property)
	[[ "${MOCK_SET_FAIL:-0}" == 1 ]] && exit 1
	value=""
	for arg in "$@"; do value="$arg"; done
	printf '%s\n' "$value" >"$MOCK_PPD_FILE"
	;;
*)
	exit 1
	;;
esac
EOF

cat >"${mock_bin}/ai-vram-purge" <<'EOF'
#!/usr/bin/env bash
printf 'ai-vram-purge\n' >>"${MOCK_LOG:?}"
EOF

cat >"${mock_bin}/g15-power" <<'EOF'
#!/usr/bin/env bash
printf 'g15-power %s\n' "$*" >>"${MOCK_LOG:?}"
EOF

cat >"${mock_bin}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"${MOCK_LOG:?}"
exit 1
EOF
chmod +x "${mock_bin}"/*

boost="${tmp}/g15-boost"
sed \
	-e "s#/usr/bin/ai-vram-purge#${mock_bin}/ai-vram-purge#g" \
	-e "s#/usr/bin/g15-power#${mock_bin}/g15-power#g" \
	"$src" >"$boost"
chmod +x "$boost"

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

run_boost() {
	local rc=0
	set +e
	env PATH="${mock_bin}:$PATH" \
		MOCK_LOG="$log" \
		MOCK_PPD_FILE="$state" \
		BZ_DX_CLI_LIB="$lib" \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		G15_POWER_BIN="${mock_bin}/g15-power" \
		timeout 5 "$boost" "$@" >"$out" 2>"$err"
	rc=$?
	set -e
	return "$rc"
}

reset_io() {
	: >"$log"
	printf 'balanced\n' >"$state"
	: >"$out"
	: >"$err"
}

check_no_side_effects() {
	local desc="$1"
	if [[ -s "$log" ]]; then
		fail_test "$desc (side effect: $(tr '\n' ' ' <"$log"))"
		return 1
	fi
	if [[ "$(cat "$state")" != "balanced" ]]; then
		fail_test "$desc (profile state changed: $(cat "$state"))"
		return 1
	fi
	return 0
}

expect_failure_case() {
	local desc="$1" want_rc="$2" stream="$3" pattern="$4"
	shift 4
	local rc=0
	reset_io
	run_boost "$@" || rc=$?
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
	check_no_side_effects "$desc" || return
	pass_test "$desc"
}

echo "Running hermetic g15-boost tests..."

expect_failure_case "--help prints usage to stdout and exits 0 without side effects" 0 stdout '^usage: g15-boost' --help
if grep -qF 'ai-vram-purge' "$out" && grep -qF 'g15-power hold' "$out"; then
	pass_test "--help documents the purge warning and the g15-power alternative"
else
	fail_test "--help lacks the purge warning / g15-power alternative"
fi
expect_failure_case "-h prints usage to stdout and exits 0 without side effects" 0 stdout '^usage: g15-boost' -h
expect_failure_case "--version prints image revision and date without side effects" 0 stdout '^g15-boost 0123456 2026-12-23$' --version
expect_failure_case "no args prints usage to stderr and exits 64 without side effects" 64 stderr '^usage: g15-boost'
expect_failure_case "unknown option prints usage to stderr and exits 64 without side effects" 64 stderr '^usage: g15-boost' --bogus
expect_failure_case "bare -- without command exits 64 without side effects" 64 stderr '^usage: g15-boost' --

# Wrapper execution still applies the profile, purges VRAM, holds the guard and
# restores the previous profile; the child status is returned unchanged.
rc=0
reset_io
G15_BOOST_GUARD=0 run_boost -- sh -c 'exit 42' || rc=$?
if [[ "$rc" -eq 42 ]]; then
	pass_test "child exit status passes through unchanged"
else
	fail_test "child exit status passes through unchanged (rc=$rc, expected 42)"
fi
if [[ "$(cat "$state")" == "balanced" ]]; then
	pass_test "profile is restored after the wrapped command"
else
	fail_test "profile is restored after the wrapped command (state=$(cat "$state"))"
fi
if grep -q '^ai-vram-purge$' "$log" && grep -q 'set-property .* performance$' "$log" && grep -q 'set-property .* balanced$' "$log"; then
	pass_test "execution runs ai-vram-purge, sets the target and restores the previous profile"
else
	fail_test "execution side effects incomplete: $(tr '\n' ' ' <"$log")"
fi
if grep -q '^g15-power ' "$log"; then
	fail_test "G15_BOOST_GUARD=0 still started g15-power"
else
	pass_test "G15_BOOST_GUARD=0 skips the power guard"
fi

# -- ends wrapper options; --help after it belongs to the wrapped command.
rc=0
reset_io
G15_BOOST_GUARD=0 run_boost -- printf '%s\n' --help || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$out")" == "--help" ]] && ! grep -q '^usage: g15-boost' "$out"; then
	pass_test "-- stops option parsing and forwards --help to the child"
else
	fail_test "-- stops option parsing and forwards --help to the child (rc=$rc, out=$(cat "$out"))"
fi
if grep -q '^ai-vram-purge$' "$log"; then
	pass_test "-- command execution still performs the normal wrapper side effects"
else
	fail_test "-- command execution lost the normal wrapper side effects"
fi

# Flags after the command name belong to the command, not the wrapper.
rc=0
reset_io
G15_BOOST_GUARD=0 run_boost printf '%s\n' --help || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$out")" == "--help" ]] && ! grep -q '^usage: g15-boost' "$out"; then
	pass_test "flags after the command name are passed through untouched"
else
	fail_test "flags after the command name are passed through untouched (rc=$rc, out=$(cat "$out"))"
fi

# G15_BOOST_PROFILE overrides the target and is restored back to the prior one.
rc=0
reset_io
G15_BOOST_PROFILE=balanced-performance G15_BOOST_GUARD=0 run_boost true || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$state")" == "balanced" ]] && grep -q 'set-property .* balanced-performance$' "$log"; then
	pass_test "G15_BOOST_PROFILE selects the target and restores the prior profile"
else
	fail_test "G15_BOOST_PROFILE selects the target and restores the prior profile (rc=$rc, state=$(cat "$state"))"
fi

# Guard is started by default when the profile is applied.
rc=0
reset_io
run_boost sleep 0.2 || rc=$?
if [[ "$rc" -eq 0 ]] && grep -q '^g15-power guard$' "$log"; then
	pass_test "default execution starts g15-power guard for the child lifetime"
else
	fail_test "default execution starts g15-power guard (rc=$rc, log=$(tr '\n' ' ' <"$log"))"
fi

# No PowerProfiles service: warn and run the command anyway, without purge or guard.
rc=0
reset_io
MOCK_PPD_UNAVAILABLE=1 run_boost printf 'ok\n' || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$out")" == "ok" ]] && grep -qF 'net.hadess.PowerProfiles unavailable' "$err"; then
	pass_test "missing PowerProfiles warns and still runs the command"
else
	fail_test "missing PowerProfiles warns and still runs the command (rc=$rc, out=$(cat "$out"), err=$(cat "$err"))"
fi
if ! grep -q '^ai-vram-purge$' "$log" && ! grep -q '^g15-power ' "$log" && [[ "$(cat "$state")" == "balanced" ]]; then
	pass_test "missing PowerProfiles takes no purge/profile/guard action"
else
	fail_test "missing PowerProfiles took unexpected action: $(tr '\n' ' ' <"$log")"
fi

echo "g15-boost tests: $pass passed, $fail failed."
[[ "$fail" -eq 0 ]]
