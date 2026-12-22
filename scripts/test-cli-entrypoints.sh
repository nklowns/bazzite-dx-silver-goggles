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

for cmd in systemctl flatpak tailscale ss podman jq; do
	cat >"${mock_bin}/${cmd}" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"${MOCK_LOG:?}"
exit 1
EOF
	chmod +x "${mock_bin}/${cmd}"
done
# jq must work for llama-models-fetch --list/catalog checks, so only log side effects for others.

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

echo "CLI entrypoint tests: $pass passed, $fail failed."
[[ "$fail" -eq 0 ]]
