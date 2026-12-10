#!/usr/bin/env bash

# Fail unless the pinned gpu-unlock source still carries the GPU device IDs this
# image depends on.
#
# Why this exists: the 2.0 refactor rebuilt the allowlist from pci.ids and
# dropped the GA106M laptop IDs (Zagitta/gpu-unlock#212, #312, #329). A bump to
# such a ref compiles, signs and loads, and the unlock silently never happens:
# verify-image only checks that a signed module exists.
#
# The grep is a heuristic (an ID inside a comment also matches). The behavioral
# backstop is the host-side check in files/system/usr/libexec/gpu-unlock-status,
# which requires a 'gpu_unlock: unlocked' line for the current boot.
set -euo pipefail

repo_root="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
src="${1:-}"
[[ -n "$src" ]] || {
	echo "usage: $0 <gpu-unlock checkout>" >&2
	exit 2
}
[[ -e "$src/.git" ]] || {
	echo "not a git checkout: $src" >&2
	exit 2
}

# shellcheck source=../.github/gpu-unlock.env
# shellcheck disable=SC1091
source "${repo_root}/.github/gpu-unlock.env"
: "${GPU_UNLOCK_REF:?GPU_UNLOCK_REF missing from .github/gpu-unlock.env}"
: "${GPU_UNLOCK_DEVICES:?GPU_UNLOCK_DEVICES missing from .github/gpu-unlock.env}"

head_sha="$(git -C "$src" rev-parse HEAD)"
[[ "$head_sha" == "$GPU_UNLOCK_REF" ]] || {
	echo "gpu-unlock: HEAD ${head_sha} is not the pinned GPU_UNLOCK_REF ${GPU_UNLOCK_REF}" >&2
	exit 1
}

missing=0
for id in $GPU_UNLOCK_DEVICES; do
	if git -C "$src" grep -q -e "$id" -- kernel/gpu_unlock; then
		echo "gpu-unlock: ok, pinned source carries ${id}"
	else
		echo "gpu-unlock: FAIL, pinned source does not carry ${id}" >&2
		missing=1
	fi
done

if ((missing)); then
	echo "gpu-unlock: refusing a module that cannot unlock this GPU." >&2
	echo "gpu-unlock: keep the pin, or patch the device table before bumping." >&2
	exit 1
fi
