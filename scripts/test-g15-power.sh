#!/usr/bin/env bash

# Hermetic tests for files/system/usr/bin/g15-power.
#
# The behaviour being locked down, measured on the G15 5520 on 2026-12-13:
# platform-profile-1=quiet/cool (what tuned-ppd applies for the PPD
# `power-saver` profile) caps the dGPU at 45 W, while `performance` and
# `balanced` keep 115 W. `nvidia-smi -pl` is not the lever on this mobile GPU;
# the PPD profile is. Every probe is mocked: nothing touches sysfs, D-Bus or the
# real GPU.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
bin="${repo_root}/files/system/usr/bin/g15-power"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mock_bin="${tmp}/bin"
sysfs="${tmp}/sysfs/platform-profile-0"
sysfs1="${tmp}/sysfs/platform-profile-1"
mkdir -p "$mock_bin" "$sysfs" "$sysfs1"
printf 'performance\n' >"$sysfs/profile"
printf 'performance\n' >"$sysfs1/profile"
printf 'performance\n' >"$tmp/ppd"
printf '115.00\n' >"$tmp/limit"
printf 'throughput-performance-bazzite\n' >"$tmp/tuned"
cat >"$tmp/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF

cat >"${mock_bin}/nvidia-smi" <<'EOF'
#!/usr/bin/env bash
cat "$MOCK_LIMIT_FILE"
EOF

cat >"${mock_bin}/tuned-adm" <<'EOF'
#!/usr/bin/env bash
printf 'Current active profile: %s\n' "$(cat "$MOCK_TUNED_FILE")"
EOF

cat >"${mock_bin}/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$MOCK_SYSTEMCTL_LOG"
exit 0
EOF

# Mirrors tuned-ppd: setting ActiveProfile also drives the thermal mode, so the
# fake sysfs and the fake enforced limit follow it exactly as the EC does.
cat >"${mock_bin}/busctl" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
[[ "${1:-}" == --timeout=* ]] && shift
if [[ "$1" == "get-property" ]]; then
	printf 's "%s"\n' "$(cat "$MOCK_PPD_FILE")"
	exit 0
fi
if [[ "$1" == "set-property" ]]; then
	[[ "${MOCK_SET_FAIL:-0}" == 1 ]] && exit 1
	val="${*: -1}"
	printf '%s\n' "$val" >"$MOCK_PPD_FILE"
	case "$val" in
	power-saver)
		printf 'quiet\n' >"$MOCK_PP_FILES/profile"
		printf 'quiet\n' >"$MOCK_PP1_FILES/profile"
		printf '45.00\n' >"$MOCK_LIMIT_FILE"
		printf 'powersave-bazzite\n' >"$MOCK_TUNED_FILE"
		;;
	performance)
		printf 'performance\n' >"$MOCK_PP_FILES/profile"
		printf 'performance\n' >"$MOCK_PP1_FILES/profile"
		printf '115.00\n' >"$MOCK_LIMIT_FILE"
		printf 'throughput-performance-bazzite\n' >"$MOCK_TUNED_FILE"
		;;
	esac
	exit 0
fi
exit 1
EOF
chmod +x "${mock_bin}"/*

run_g15() {
	local rc=0
	local -a args=("${arg:-status}")
	[[ -n "${arg2:-}" ]] && args+=("$arg2")
	[[ -n "${arg3:-}" ]] && args+=("$arg3")
	out="$(env PATH="${mock_bin}:${PATH}" \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		G15_POWER_SYSFS="$tmp/sysfs" \
		G15_POWER_INTERVAL=0.1 \
		G15_POWER_MAX_ITERATIONS="${MOCK_MAX_ITER:-0}" \
		G15_POWER_STATE_DIR="$tmp/state" \
		G15_POWER_SYSTEMCTL="$mock_bin/systemctl" \
		MOCK_SYSTEMCTL_LOG="$tmp/systemctl.log" \
		MOCK_LIMIT_FILE="$tmp/limit" \
		MOCK_PPD_FILE="$tmp/ppd" \
		MOCK_TUNED_FILE="$tmp/tuned" \
		MOCK_PP_FILES="$sysfs" \
		MOCK_PP1_FILES="$sysfs1" \
		"$bin" "${args[@]}" 2>&1)" || rc=$?
	return $rc
}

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

expect() {
	local name="$1" want_rc="$2" want_text="$3"
	shift 3
	local rc=0
	arg="${1:-status}"
	arg2="${2:-}"
	arg3="${3:-}"
	run_g15 >/dev/null 2>&1 || rc=$?
	if [[ "$rc" -ne "$want_rc" ]]; then
		printf '  [FAIL] %s (exit %s, want %s)\n' "$name" "$rc" "$want_rc" >&2
		printf '%s\n' "$out" | sed 's/^/      /' >&2
		fail=$((fail + 1))
		return
	fi
	if [[ -n "$want_text" ]] && ! grep -qF -- "$want_text" <<<"$out"; then
		printf '  [FAIL] %s (missing %q)\n' "$name" "$want_text" >&2
		printf '%s\n' "$out" | sed 's/^/      /' >&2
		fail=$((fail + 1))
		return
	fi
	printf '  [PASS] %s\n' "$name"
	pass=$((pass + 1))
}

reset_state() {
	printf 'performance\n' >"$sysfs/profile"
	printf 'performance\n' >"$sysfs1/profile"
	printf 'performance\n' >"$tmp/ppd"
	printf '115.00\n' >"$tmp/limit"
	printf 'throughput-performance-bazzite\n' >"$tmp/tuned"
}

echo "Running hermetic g15-power tests..."

reset_state
expect "status healthy exits 0" 0 "OK — tensor cores" status

reset_state
printf 'quiet\n' >"$sysfs/profile"
printf 'quiet\n' >"$sysfs1/profile"
printf 'power-saver\n' >"$tmp/ppd"
printf '45.00\n' >"$tmp/limit"
printf 'powersave-bazzite\n' >"$tmp/tuned"
expect "status capped exits 65" 65 "CAPPED" status
expect "check capped names the thermal path" 65 "thermal profile quiet/cool" check
expect "check capped points at restore" 65 "g15-power restore" check

reset_state
printf 'quiet\n' >"$sysfs1/profile"
printf '45.00\n' >"$tmp/limit"
expect "restore returns 115 W" 0 "115.00 W" restore
if [[ "$(cat "$tmp/ppd")" == performance ]]; then
	pass_test "restore sets PPD performance"
else
	fail_test "restore sets PPD performance"
fi

reset_state
printf 'quiet\n' >"$sysfs/profile"
printf 'quiet\n' >"$sysfs1/profile"
printf 'power-saver\n' >"$tmp/ppd"
printf '45.00\n' >"$tmp/limit"
MOCK_MAX_ITER=2 expect "guard restores a capped profile" 0 "restored:" guard
if [[ "$(cat "$tmp/ppd")" == performance ]]; then
	pass_test "guard leaves PPD performance"
else
	fail_test "guard leaves PPD performance"
fi
if [[ "$(cat "$tmp/limit")" == "115.00" ]]; then
	pass_test "guard leaves the limit at 115 W"
else
	fail_test "guard leaves the limit at 115 W"
fi

# A quiet sysfs profile with PPD still on performance is a different origin than
# PPD power-saver; the log line must report what it actually saw, not assume.
reset_state
printf 'quiet\n' >"$sysfs1/profile"
printf 'performance\n' >"$tmp/ppd"
printf '45.00\n' >"$tmp/limit"
MOCK_MAX_ITER=2 expect "guard reports the PPD it saw" 0 "ppd=performance" guard

# Writing platform-profile-0 low-power alone drives platform-profile-1 to cool
# on the real hardware, but the two can lag; the guard must catch either side.
reset_state
printf 'low-power\n' >"$sysfs/profile"
printf 'performance\n' >"$sysfs1/profile"
printf 'performance\n' >"$tmp/ppd"
printf '45.00\n' >"$tmp/limit"
MOCK_MAX_ITER=2 expect "guard catches a pp0-only cap" 0 "restored:" guard
if grep -q '"pp0":"low-power"' "$tmp/state/restores.jsonl" 2>/dev/null; then
	pass_test "guard records the restore as JSONL"
else
	fail_test "guard records the restore as JSONL"
fi

# A rejected/timed-out PPD call is still a restore event: the benchmark must
# not treat the window as clean just because the limit did not move.
reset_state
printf 'quiet\n' >"$sysfs1/profile"
printf '45.00\n' >"$tmp/limit"
MOCK_SET_FAIL=1 MOCK_MAX_ITER=2 expect "guard records a failed restore" 0 "could not be set" guard
if grep -q '"ok":false' "$tmp/state/restores.jsonl" 2>/dev/null; then
	pass_test "failed restore is JSONL"
else
	fail_test "failed restore is JSONL"
fi

reset_state
printf '[N/A]\n' >"$tmp/limit"
expect "unreadable limit is not healthy" 65 "CAPPED" status

# Held leases: release must drop only the caller's hold, and the unit must
# stop only when the last lease is gone. This is the fix for the incident where
# a release from one agent stopped another agent's guard.
rm -rf "$tmp/state" "$tmp/systemctl.log"
mkdir -p "$tmp/state"
expect "hold owns a lease" 0 "hold: bench" hold bench
if [[ -f "$tmp/state/leases/bench.json" ]]; then
	pass_test "lease file exists for bench"
else
	fail_test "lease file exists for bench"
fi
expect "hold carries a note" 0 "hold: bench" hold bench planner+fetch
if grep -q '"owner":"bench"' "$tmp/state/leases/bench.json" &&
	grep -q '"note":"planner+fetch"' "$tmp/state/leases/bench.json"; then
	pass_test "lease records owner and note"
else
	fail_test "lease records owner and note"
fi
expect "second hold coexists" 0 "leases: bench other" hold other
printf '115.00\n' >"$tmp/limit"
expect "status lists the leases" 0 '"owner":"other"' status
expect "release one keeps the other" 0 "still held by: other" release bench
if grep -q -- '--user stop' "$tmp/systemctl.log"; then
	fail_test "release of one hold does not stop the unit"
else
	pass_test "release of one hold does not stop the unit"
fi
expect "release without a name refuses" 64 "held by: other" release
expect "release unknown lease exits 66" 66 "no lease for 'ghost'" release ghost
expect "release the last stops the unit" 0 "no holders left" release other
if grep -q -- '--user stop' "$tmp/systemctl.log"; then
	pass_test "last release stops the unit"
else
	fail_test "last release stops the unit"
fi
expect "release --force clears everything" 0 "released all" release --force

# CLI contract: help/version are side-effect free and exit 0; usage errors use
# sysexits before touching sysfs, D-Bus or systemd.
reset_state
: >"$tmp/systemctl.log"
expect "help exits 0" 0 "usage: g15-power" --help
expect "-h exits 0" 0 "usage: g15-power" -h
expect "version prints image revision and date" 0 "g15-power 0123456 2026-12-23" --version
expect "unknown action exits 64" 64 "unknown action" --bogus
if [[ ! -s "$tmp/systemctl.log" ]] && [[ "$(cat "$tmp/ppd")" == performance ]] && [[ "$(cat "$tmp/limit")" == "115.00" ]]; then
	pass_test "help/version/usage errors do not touch state or systemd"
else
	fail_test "help/version/usage errors touched state or systemd"
fi

# Unsupported host: no platform-profile-1 exits EX_UNAVAILABLE (69).
reset_state
rm -f "$sysfs1/profile"
expect "status without platform-profile-1 exits 69" 69 "No platform-profile-1" status
printf 'performance\n' >"$sysfs1/profile"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0)) || exit 1
