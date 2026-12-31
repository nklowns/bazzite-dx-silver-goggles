#!/usr/bin/env bash

# Hermetic CLI-contract tests for remaining image entry helpers:
#   - files/system/usr/bin/remote-suite
#   - files/system/usr/bin/lightpanda
#   - files/system/usr/bin/llama-models-fetch
# Help/version/invalid usage must exit correctly without probing/starting services.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
lib="${repo_root}/files/system/usr/libexec/bazzite-dx-cli"
remote_suite="${repo_root}/files/system/usr/bin/remote-suite"
lightpanda="${repo_root}/files/system/usr/bin/lightpanda"
llama_fetch="${repo_root}/files/system/usr/bin/llama-models-fetch"
udev_kbd="${repo_root}/files/system/usr/bin/udev-keyboard-handler"
webcam="${repo_root}/files/system/usr/bin/webcam-receiver"
bling_check="${repo_root}/files/system/usr/bin/bling-check"
g15_status="${repo_root}/files/system/usr/bin/g15-status"
kb_library_sync="${repo_root}/files/system/usr/libexec/kb-library-sync"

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

for cmd in systemctl flatpak tailscale ss podman; do
	cat >"${mock_bin}/${cmd}" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"${MOCK_LOG:?}"
exit 1
EOF
	chmod +x "${mock_bin}/${cmd}"
done

cat >"$tmp/catalog.json" <<'EOF'
{"models": [
  {"id": "active:keep", "repo": "active", "file": "keep.gguf", "sha256": "0000000000000000000000000000000000000000000000000000000000000001", "size": 4, "status": "promoted"},
  {"id": "retired:old", "repo": "retired", "file": "old.gguf", "sha256": "0000000000000000000000000000000000000000000000000000000000000002", "size": 4, "status": "retired"}
]}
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

run_contract() {
	local desc="$1" want_rc="$2" stream="$3" pattern="$4" bin="$5"
	shift 5
	: >"$log"
	local out="${tmp}/out" err="${tmp}/err" rc=0
	set +e
	env PATH="${mock_bin}:$PATH" \
		MOCK_LOG="$log" \
		BZ_DX_CLI_LIB="$lib" \
		BZ_DX_BUILD_INFO="$tmp/build-info" \
		LLAMA_MODELS_CATALOG="$tmp/catalog.json" \
		GGUF_ROOT="$tmp/gguf" \
		DEFAULT_WEBCAM_IP="" \
		HOME="$tmp/home" \
		timeout 5 "$bin" "$@" >"$out" 2>"$err"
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
	if [[ -s "$log" ]]; then
		fail_test "$desc (side effect: $(tr '\n' ' ' <"$log"))"
		return
	fi
	pass_test "$desc"
}

echo "Running hermetic CLI entrypoint tests..."

run_contract "remote-suite --help prints usage and exits 0 without probing" 0 stdout '^usage: remote-suite' "$remote_suite" --help
run_contract "remote-suite --version prints metadata" 0 stdout '^remote-suite 0123456 2026-12-23$' "$remote_suite" --version
run_contract "remote-suite unknown action exits 64 without probing" 64 stderr '^usage: remote-suite' "$remote_suite" --bogus

run_contract "lightpanda --help prints usage and exits 0 without podman" 0 stdout '^usage: lightpanda' "$lightpanda" --help
run_contract "lightpanda --version prints metadata" 0 stdout '^lightpanda 0123456 2026-12-23$' "$lightpanda" --version
run_contract "lightpanda bare -- without command exits 64 without podman" 64 stderr '^usage: lightpanda' "$lightpanda" --

run_contract "llama-models-fetch --help prints usage without catalog lookup" 0 stdout '^usage: llama-models-fetch' "$llama_fetch" --help
run_contract "llama-models-fetch --version prints metadata" 0 stdout '^llama-models-fetch 0123456 2026-12-23$' "$llama_fetch" --version
run_contract "llama-models-fetch --path without id exits 64" 64 stderr '^usage: llama-models-fetch' "$llama_fetch" --path

run_contract "udev-keyboard-handler --help exits 0 without sysfs scan" 0 stdout '^usage: udev-keyboard-handler' "$udev_kbd" --help
run_contract "udev-keyboard-handler --version prints metadata" 0 stdout '^udev-keyboard-handler 0123456 2026-12-23$' "$udev_kbd" --version
run_contract "udev-keyboard-handler unknown action exits 64" 64 stderr '^usage: udev-keyboard-handler' "$udev_kbd" --bogus

run_contract "webcam-receiver --help prints usage" 0 stdout '^usage: webcam-receiver' "$webcam" --help
run_contract "webcam-receiver --version prints metadata" 0 stdout '^webcam-receiver 0123456 2026-12-23$' "$webcam" --version
run_contract "webcam-receiver unknown option exits 64" 64 stderr '^usage: webcam-receiver' "$webcam" --bogus
run_contract "webcam-receiver missing host exits 64" 64 stderr '^usage: webcam-receiver' "$webcam"

run_contract "bling-check --help prints usage" 0 stdout '^usage: bling-check' "$bling_check" --help
run_contract "bling-check --version prints metadata" 0 stdout '^bling-check 0123456 2026-12-23$' "$bling_check" --version
run_contract "bling-check unexpected arg exits 64" 64 stderr '^usage: bling-check' "$bling_check" --bogus

run_contract "g15-status --help prints usage" 0 stdout '^usage: g15-status' "$g15_status" --help
run_contract "g15-status --version prints metadata" 0 stdout '^g15-status 0123456 2026-12-23$' "$g15_status" --version
run_contract "g15-status unexpected arg exits 64" 64 stderr '^usage: g15-status' "$g15_status" --bogus

run_contract "kb-library-sync --help prints usage" 0 stdout '^usage: kb-library-sync' "$kb_library_sync" --help
run_contract "kb-library-sync --version prints metadata" 0 stdout '^kb-library-sync 0123456 2026-12-23$' "$kb_library_sync" --version
run_contract "kb-library-sync unexpected arg exits 64" 64 stderr '^usage: kb-library-sync' "$kb_library_sync" --bogus

# llama-models-fetch data/environment errors use sysexits too.
missing_catalog_rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$log" BZ_DX_CLI_LIB="$lib" \
	LLAMA_MODELS_CATALOG="$tmp/missing.json" GGUF_ROOT="$tmp/gguf" HOME="$tmp/home" \
	timeout 5 "$llama_fetch" --list >"${tmp}/out" 2>"${tmp}/err" || missing_catalog_rc=$?
if [[ "$missing_catalog_rc" -eq 66 ]] && grep -q 'catalog not found' "${tmp}/err"; then
	pass_test "llama-models-fetch missing catalog exits 66"
else
	fail_test "llama-models-fetch missing catalog exits 66 (rc=$missing_catalog_rc)"
fi
unknown_id_rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$log" BZ_DX_CLI_LIB="$lib" \
	LLAMA_MODELS_CATALOG="$tmp/catalog.json" GGUF_ROOT="$tmp/gguf" HOME="$tmp/home" \
	timeout 5 "$llama_fetch" --path does-not-exist >"${tmp}/out" 2>"${tmp}/err" || unknown_id_rc=$?
if [[ "$unknown_id_rc" -eq 66 ]] && grep -q 'unknown id' "${tmp}/err"; then
	pass_test "llama-models-fetch unknown id exits 66"
else
	fail_test "llama-models-fetch unknown id exits 66 (rc=$unknown_id_rc)"
fi
mkdir -p "$tmp/gguf/active"
printf 'not-the-weight' >"$tmp/gguf/active/keep.gguf"
corrupt_rc=0
env PATH="${mock_bin}:$PATH" MOCK_LOG="$log" BZ_DX_CLI_LIB="$lib" \
	LLAMA_MODELS_CATALOG="$tmp/catalog.json" GGUF_ROOT="$tmp/gguf" HOME="$tmp/home" \
	timeout 5 "$llama_fetch" --verify active:keep >"${tmp}/out" 2>"${tmp}/err" || corrupt_rc=$?
if [[ "$corrupt_rc" -eq 65 ]] && grep -q 'missing or corrupt' "${tmp}/out"; then
	pass_test "llama-models-fetch --verify corrupt exits 65"
else
	fail_test "llama-models-fetch --verify corrupt exits 65 (rc=$corrupt_rc)"
fi

echo "CLI entrypoint tests: $pass passed, $fail failed."
if grep -rnE '\bexit 2\b' "${repo_root}/files/justfiles" "${repo_root}/files/system/usr/share/ublue-os/just" >/dev/null 2>&1; then
	fail_test "ujust recipes still use legacy exit 2 for usage errors"
else
	pass_test "ujust recipes use sysexits (no legacy exit 2 usage errors)"
fi
[[ "$fail" -eq 0 ]]
