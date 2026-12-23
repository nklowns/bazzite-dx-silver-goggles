#!/usr/bin/env bash
# Hermetic smoke tests for files/system/usr/libexec/dx-svc.
# Uses a temporary UNIT_DIR, GGUF_DIR, LLAMA_CFG and XDG_CONFIG_HOME — touches nothing on the host.
set -euo pipefail

REPO_ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
DX_SVC="${REPO_ROOT}/files/system/usr/libexec/dx-svc"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export XDG_CONFIG_HOME="${TMP}/config"
export HOME="${TMP}/home"
mkdir -p "$XDG_CONFIG_HOME" "$HOME" "${TMP}/units" "${TMP}/gguf/active" "${TMP}/gguf/retired" "${TMP}/gguf/candidate" "${TMP}/gguf/outside"

# Seed synthetic Quadlets
cat >"${TMP}/units/llama-swap.container" <<'EOF'
[Container]
Image=ghcr.io/mostlygeek/llama-swap:v274@sha256:0000000000000000000000000000000000000000000000000000000000000001
PublishPort=127.0.0.1:61383:8080
AddDevice=nvidia.com/gpu=all
EOF

cat >"${TMP}/units/aistudio-audio.container" <<'EOF'
[Container]
Image=ghcr.io/debpalash/voicestudio:0.6.0@sha256:0000000000000000000000000000000000000000000000000000000000000002
PublishPort=127.0.0.1:61386:3900
AddDevice=nvidia.com/gpu=all
EOF

cat >"${TMP}/units/mesh-searxng.container" <<'EOF'
[Container]
Image=docker.io/searxng/searxng:latest@sha256:0000000000000000000000000000000000000000000000000000000000000003
PublishPort=127.0.0.1:61387:8080
EOF

cat >"${TMP}/units/kb-openzim-mcp.container" <<'EOF'
[Container]
Image=ghcr.io/cameronrye/openzim-mcp:3.5.2@sha256:0000000000000000000000000000000000000000000000000000000000000004
PublishPort=127.0.0.1:61388:8000
EOF

# Seed synthetic GGUFs + llama-swap config + catalog.
# Classification is catalog-driven: only status=retired is removable; candidate/promoted and
# files outside the catalog must survive a --apply --gguf.
printf 'keep' >"${TMP}/gguf/active/keep.gguf"
printf 'drop' >"${TMP}/gguf/retired/old.gguf"
printf 'keep-candidate' >"${TMP}/gguf/candidate/new.gguf"
printf 'keep-outside' >"${TMP}/gguf/outside/misc.gguf"
cat >"${TMP}/llama.yaml" <<'EOF'
models:
  test:
    cmd: llama-server -m /models/gguf/active/keep.gguf
EOF
cat >"${TMP}/catalog.json" <<'EOF'
{"models": [
  {"id": "active:keep", "repo": "active", "file": "keep.gguf", "status": "promoted"},
  {"id": "retired:old", "repo": "retired", "file": "old.gguf", "status": "retired"},
  {"id": "candidate:new", "repo": "candidate", "file": "new.gguf", "status": "candidate"}
]}
EOF

# Mock bazzite-dx-serve
cat >"${TMP}/mock-serve" <<'EOF'
#!/usr/bin/env bash
echo "absent"
EOF
chmod +x "${TMP}/mock-serve"

export DX_SVC_UNIT_DIR="${TMP}/units"
export DX_SVC_SERVE_BIN="${TMP}/mock-serve"
export DX_SVC_GGUF_DIR="${TMP}/gguf"
export DX_SVC_LLAMA_CFG="${TMP}/llama.yaml"
export DX_SVC_LLAMA_CATALOG="${TMP}/catalog.json"

pass=0
fail=0
assert_ok() {
	local desc="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		echo "  ✔ $desc"
		pass=$((pass + 1))
	else
		echo "  ❌ $desc" >&2
		fail=$((fail + 1))
	fi
}

assert_fail() {
	local desc="$1"
	shift
	if ! "$@" >/dev/null 2>&1; then
		echo "  ✔ $desc"
		pass=$((pass + 1))
	else
		echo "  ❌ $desc (expected failure)" >&2
		fail=$((fail + 1))
	fi
}

echo "Running dx-svc hermetic tests..."

# 1. Help & status
t_status_table() {
	local out
	out="$("$DX_SVC" status)"
	grep -q "searxng" <<<"$out" && grep -q "llama" <<<"$out"
}
t_alias_audio() {
	local out
	out="$("$DX_SVC" status audio)"
	grep -q "aistudio-audio.service" <<<"$out"
}
t_llama_local() {
	local out
	out="$("$DX_SVC" status)"
	grep "llama" <<<"$out" | grep "local-only" >/dev/null
}
t_openzim_local() {
	local out
	out="$("$DX_SVC" status)"
	grep "openzim-mcp" <<<"$out" | grep "local-only" >/dev/null
}
t_gpu_tag() {
	local out
	out="$("$DX_SVC" status)"
	grep "audio" <<<"$out" | grep "GPU" >/dev/null
}

assert_ok "status table renders all synthetic units" t_status_table
assert_ok "status resolves alias 'audio' -> aistudio-audio.service" t_alias_audio
assert_ok "llama-swap marked local-only in status table" t_llama_local
assert_ok "kb-openzim-mcp marked local-only in status table" t_openzim_local
assert_ok "GPU tag detected from AddDevice=nvidia.com/gpu" t_gpu_tag

cat >"${TMP}/build-info" <<'EOF'
IMAGE_VERSION=45.20261223.20261223
IMAGE_REVISION=0123456789abcdef0123456789abcdef01234567
IMAGE_CREATED=2026-12-23T15:00:00Z
EOF
t_help() {
	local out
	out="$("$DX_SVC" --help)"
	grep -q '^Uso: dx-svc' <<<"$out"
}
t_version() {
	local out
	out="$(BZ_DX_BUILD_INFO="${TMP}/build-info" "$DX_SVC" --version)"
	grep -qx 'dx-svc 0123456 2026-12-23' <<<"$out"
}
t_unknown() {
	local rc=0
	"$DX_SVC" --bogus >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 64 ]]
}
assert_ok "dx-svc --help exits 0 and prints usage" t_help
assert_ok "dx-svc --version prints metadata" t_version
assert_ok "dx-svc unknown action exits 64" t_unknown
t_unknown_service() {
	local rc=0
	"$DX_SVC" status nonexistent-svc >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 66 ]]
}
t_missing_target() {
	local rc=0
	"$DX_SVC" up </dev/null >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 64 ]]
}
t_remote_refused() {
	local rc=0
	"$DX_SVC" remote on llama >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 69 ]]
}
assert_ok "dx-svc unknown service exits 66" t_unknown_service
assert_ok "dx-svc missing target non-interactive exits 64" t_missing_target
assert_ok "dx-svc refused local-only remote exits 69" t_remote_refused

# 2. Security: unauthenticated local-only endpoints must be refused remote exposure
assert_fail "remote on llama is hard-refused (port 61383 has no auth)" "$DX_SVC" remote on llama
assert_fail "remote on openzim-mcp is hard-refused (port 61388 has no auth)" "$DX_SVC" remote on openzim-mcp

# 3. Unknown service fails cleanly
assert_fail "unknown service returns non-zero" "$DX_SVC" status nonexistent-svc

# 4. Offline mode toggle creates/removes env + Quadlet drop-ins
t_offline_on() {
	"$DX_SVC" offline on >/dev/null
	[[ -f "$XDG_CONFIG_HOME/dx-svc/offline.env" ]]
	grep -q "HF_HUB_OFFLINE=1" "$HOME/.config/containers/systemd/aistudio-audio.container.d/20-offline.conf"
}
t_offline_off() {
	"$DX_SVC" offline off >/dev/null
	[[ ! -f "$XDG_CONFIG_HOME/dx-svc/offline.env" ]]
	[[ ! -f "$HOME/.config/containers/systemd/aistudio-audio.container.d/20-offline.conf" ]]
}
assert_ok "offline on creates offline.env and 20-offline.conf drop-ins" t_offline_on
assert_ok "offline off removes offline.env and drop-ins" t_offline_off

# 5. GGUF prune is catalog-driven: dry-run classifies, missing catalog refuses, --apply --gguf
#    removes only status=retired (candidate/promoted and outside-catalog survive).
t_prune_classify() {
	local out
	out="$("$DX_SVC" prune)"
	grep -q "Retired no catálogo — removíveis: 1" <<<"$out" &&
		grep -q "retired/old.gguf" <<<"$out" &&
		grep -q "Preservados (candidate/promoted no catálogo): 1" <<<"$out" &&
		grep -q "candidate/new.gguf" <<<"$out" &&
		grep -q "Fora do catálogo (preservados): 1" <<<"$out" &&
		grep -q "outside/misc.gguf" <<<"$out" &&
		! grep -q "active/keep.gguf" <<<"$out" &&
		[[ -f "$DX_SVC_GGUF_DIR/retired/old.gguf" ]]
}
t_prune_no_catalog() {
	local out
	out="$(DX_SVC_LLAMA_CATALOG="${TMP}/missing.json" "$DX_SVC" prune --apply --gguf)" || return 1
	grep -q "Catálogo ausente" <<<"$out" &&
		[[ -f "$DX_SVC_GGUF_DIR/retired/old.gguf" ]] &&
		[[ -f "$DX_SVC_GGUF_DIR/candidate/new.gguf" ]] &&
		[[ -f "$DX_SVC_GGUF_DIR/outside/misc.gguf" ]]
}
t_prune_apply_catalog() {
	"$DX_SVC" prune --apply --gguf >/dev/null || return 1
	[[ ! -f "$DX_SVC_GGUF_DIR/retired/old.gguf" ]] &&
		[[ -f "$DX_SVC_GGUF_DIR/candidate/new.gguf" ]] &&
		[[ -f "$DX_SVC_GGUF_DIR/outside/misc.gguf" ]] &&
		[[ -f "$DX_SVC_GGUF_DIR/active/keep.gguf" ]]
}
assert_ok "prune dry-run classifies retired vs candidate vs outside-catalog" t_prune_classify
assert_ok "prune --apply --gguf refuses to classify without a catalog" t_prune_no_catalog
assert_ok "prune --apply --gguf removes only catalog-retired weights" t_prune_apply_catalog

t_prune_multitag_force() {
	local mockdir="${TMP}/mock-bin" log="${TMP}/rmi.log" udir="${TMP}/units-multitag"
	mkdir -p "$mockdir" "$udir"
	cat >"${udir}/sample.container" <<'EOF'
[Container]
Image=docker.io/example/orphan:old@sha256:0000000000000000000000000000000000000000000000000000000000000005
EOF
	cat >"${mockdir}/podman" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
ps | image) exit 0 ;;
images) echo "imgdeadbeef|docker.io/example/orphan|old|1GiB" ;;
rmi)
	printf '%s\n' "$*" >>"${MOCK_RMI_LOG:?}"
	[[ "${2:-}" == "-f" ]] || { echo 'Error: image has multiple tags' >&2; exit 125; }
	;;
esac
exit 0
EOF
	chmod +x "${mockdir}/podman"
	DX_SVC_UNIT_DIR="$udir" PATH="${mockdir}:$PATH" MOCK_RMI_LOG="$log" "$DX_SVC" prune --apply >/dev/null 2>&1 || return 1
	grep -q '^rmi -f imgdeadbeef$' "$log"
}
assert_ok "prune --apply force-removes an orphan image carrying multiple tags" t_prune_multitag_force

# 6. Offline fast-fail on missing image
assert_fail "up --offline fails fast when image is not cached" "$DX_SVC" up audio --offline

echo "dx-svc tests: ${pass} passed, ${fail} failed"
[[ "$fail" -eq 0 ]]
