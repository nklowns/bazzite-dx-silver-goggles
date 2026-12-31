#!/usr/bin/env bash

# Hermetic tests for files/system/usr/libexec/gpu-unlock-status.
#
# The real-world trap being locked down: `mokutil --test-key` exits 1 when the
# key IS enrolled, and `grep -c` exits 1 with no match. Under `set -euo
# pipefail` an unguarded pipeline killed the old inline recipe right after the
# key line, so the happy path reported failure and printed nothing else.
#
# Every probe is mocked; nothing touches the real /proc, /etc or journal.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
status_bin="${repo_root}/files/system/usr/libexec/gpu-unlock-status"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mock_bin="${tmp}/bin"
mkdir -p "$mock_bin" "$tmp/modules/6.0.0/extra" "$tmp/fw/gpu-unlock/610.43.03"
touch "$tmp/modules/6.0.0/extra/gpu_unlock.ko"

fw_files=(booter_load_ga102.bin gsp_boot_ga102.bin gsp_boot_desc_ga102.bin gsp_ga10x.bin v67-ga102-610.43.03.bin)
: >"$tmp/manifest"
for name in "${fw_files[@]}"; do
	: >"$tmp/fw/gpu-unlock/610.43.03/${name}"
	printf '%064d  %s\n' 0 "$name" >>"$tmp/manifest"
done

printf '%s\n' 'ro quiet gpu_unlock.targets=0000:01:00.0 firmware_class.path=/etc/gpu-unlock/fw' >"$tmp/cmdline"
printf '%s\n' 'ro quiet gpu_unlock.targets=0000:01:00.0 firmware_class.path=/etc/gpu-unlock/fw gpu_unlock.resume=0 nvidia.NVreg_EnableS0ixPowerManagement=0' >"$tmp/cmdline-mitigated"
printf '%s\n' 'ro quiet quiet' >"$tmp/cmdline-empty"
cat >"$tmp/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF

cat >"${mock_bin}/lsmod" <<'EOF'
#!/usr/bin/env bash
echo "Module                  Size  Used by"
[[ "${MOCK_NO_MODULE:-0}" == 1 ]] || echo "gpu_unlock             77824  0"
EOF

cat >"${mock_bin}/mokutil" <<'EOF'
#!/usr/bin/env bash
# Mirrors the real tool: exit 1 when the key is enrolled.
if [[ "${MOCK_NO_KEY:-0}" == 1 ]]; then
	echo "Failed to test key: key is not enrolled"
	exit 0
fi
echo "This key is already enrolled"
exit 1
EOF

cat >"${mock_bin}/journalctl" <<'EOF'
#!/usr/bin/env bash
[[ "${MOCK_NO_UNLOCK:-0}" == 1 ]] || echo "pci 0000:01:00.0: gpu_unlock: unlocked"
EOF

cat >"${mock_bin}/rpm-ostree" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_NO_TRACK:-0}" == 1 ]]; then
	echo "State: idle"
else
	echo "           InitramfsEtc: /etc/gpu-unlock"
fi
EOF

cat >"${mock_bin}/modinfo" <<'EOF'
#!/usr/bin/env bash
echo "silver-goggles kmod"
EOF
chmod +x "${mock_bin}"/*

pass=0
fail=0
ok() {
	local name="$1"
	shift
	if "$@"; then
		printf '  [PASS] %s\n' "$name"
		pass=$((pass + 1))
	else
		printf '  [FAIL] %s\n' "$name" >&2
		fail=$((fail + 1))
	fi
}

# run_status <cmdline> <script-arg> [env assignment...]
run_status() {
	local cmdline="$1"
	local sarg="$2"
	shift 2
	local sargs=()
	[[ -n "$sarg" ]] && sargs=("$sarg")
	local rc=0
	out="$(env PATH="${mock_bin}:${PATH}" \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		GPU_UNLOCK_CMDLINE="$cmdline" \
		GPU_UNLOCK_MODULES_DIR="$tmp/modules" \
		GPU_UNLOCK_FW_ROOT="$tmp/fw" \
		GPU_UNLOCK_KEY="$tmp/kmod.der" \
		GPU_UNLOCK_MANIFEST="$tmp/manifest" \
		GPU_UNLOCK_KVER=6.0.0 \
		"$@" "$status_bin" "${sargs[@]}" 2>&1)" || rc=$?
	return $rc
}

expect() {
	local name="$1" want_rc="$2" want_text="$3" cmdline="$4" sarg="$5"
	shift 5
	local rc=0
	run_status "$cmdline" "$sarg" "$@" >/dev/null 2>&1 || rc=$?
	if [[ "$rc" -ne "$want_rc" ]]; then
		printf '  [FAIL] %s (exit %s, want %s)\n' "$name" "$rc" "$want_rc" >&2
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

echo "Running hermetic gpu-unlock-status tests..."

expect "not configured exits 0" 0 "not configured" "$tmp/cmdline-empty" ""
expect "healthy host exits 0" 0 "VERDICT: OK" "$tmp/cmdline" ""
expect "healthy host still prints the mokutil section" 0 "key:         enrolled" "$tmp/cmdline" ""
expect "missing suspend mitigation is reported" 0 "mitigation NOT active" "$tmp/cmdline" ""
expect "active suspend mitigation is reported" 0 "mitigation active (S0ix off, resume re-unlock off)" "$tmp/cmdline-mitigated" ""
expect "mitigated host still exits 0" 0 "VERDICT: OK" "$tmp/cmdline-mitigated" ""
expect "module missing exits 65" 65 "NOT loaded" "$tmp/cmdline" "" MOCK_NO_MODULE=1
expect "no unlock line this boot exits 65" 65 "NO 'gpu_unlock: unlocked' line" "$tmp/cmdline" "" MOCK_NO_UNLOCK=1
expect "initramfs-etc untracked exits 65" 65 "NOT tracked" "$tmp/cmdline" "" MOCK_NO_TRACK=1
expect "key not enrolled exits 65" 65 "NOT enrolled" "$tmp/cmdline" "" MOCK_NO_KEY=1
expect "--check healthy exits 0" 0 "gpu-unlock: active" "$tmp/cmdline" "--check"
expect "--check broken exits 65" 65 "configured but NOT active" "$tmp/cmdline" "--check" MOCK_NO_MODULE=1
expect "--help exits 0" 0 "usage: gpu-unlock-status" "$tmp/cmdline" "--help"
expect "--version prints metadata" 0 "gpu-unlock-status 0123456 2026-12-23" "$tmp/cmdline" "--version"
expect "unknown option exits 64" 64 "usage: gpu-unlock-status" "$tmp/cmdline" "--bogus"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0)) || exit 1
