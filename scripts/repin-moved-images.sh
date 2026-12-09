#!/usr/bin/env bash
# Keep the Quadlet image pins pointed at the registry that still publishes them.
#
# An external project can move (rename its owner, leave an organisation, split a
# mirror): the pinned digest keeps resolving at the old registry, so a plain
# reachability check stays green while the image is already abandoned. That is
# how the audio stack spent a day on `ghcr.io/voicestudio-labs/voicestudio` after
# VoiceStudio moved back to `ghcr.io/debpalash/voicestudio`.
#
#   scripts/repin-moved-images.sh --check   # offline; fail on a known-moved repo
#   scripts/repin-moved-images.sh --write   # rewrite when the same tag@digest
#                                           # exists at the canonical registry
#
# `--check` is part of `just check`, so a regression fails CI without the
# network. `--write` is deliberate maintenance: it only rewrites when the
# canonical registry serves the exact same tag and digest, so it can never
# change the running version by accident. A moved project whose digest differs
# at the new registry is a version bump and stays manual.
#
# Adding a move: one line in MOVED_REPOS below, plus this header's reason.
set -euo pipefail

REPO_ROOT="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
UNIT_DIR="${REPO_ROOT}/files/system/etc/containers/systemd/users"

# old registry/repo -> canonical registry/repo
declare -A MOVED_REPOS=(
	["ghcr.io/voicestudio-labs/voicestudio"]="ghcr.io/debpalash/voicestudio"
)

usage() {
	sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit "${1:-0}"
}

mode="--check"
case "${1:-}" in
"" | --check) mode="--check" ;;
--write) mode="--write" ;;
-h | --help) usage 0 ;;
*) echo "unknown option: $1 (use --check or --write)" >&2; exit 2 ;;
esac

# Split "registry/repo:tag@sha256:..." into repo, tag and digest. The digest
# colon must not be mistaken for a tag separator, so the split is anchored on
# the last colon of the part before '@' and only when it carries no '/'.
split_ref() {
	local ref="$1"
	local left="${ref%@*}"
	DIGEST="${ref##*@}"
	TAG=""
	REPO="$left"
	if [[ "$left" == *:* && "${left##*:}" != */* ]]; then
		REPO="${left%:*}"
		TAG="${left##*:}"
	fi
}

rc=0
found=0
while IFS= read -r -d '' cfile; do
	while IFS= read -r img; do
		[[ -n "$img" ]] || continue
		split_ref "$img"
		canonical="${MOVED_REPOS[$REPO]:-}"
		[[ -n "$canonical" ]] || continue
		found=$((found + 1))
		new_ref="${canonical}"
		[[ -n "$TAG" ]] && new_ref+=":${TAG}"
		new_ref+="@${DIGEST}"

		if [[ "$mode" == "--check" ]]; then
			echo "❌ ${cfile#"${REPO_ROOT}/"} pins ${REPO}, which no longer publishes this project"
			echo "   canonical: ${canonical}"
			echo "   fix: scripts/repin-moved-images.sh --write   (or repin by hand: Image=${new_ref})"
			rc=1
			continue
		fi

		if command -v skopeo >/dev/null 2>&1 &&
			skopeo inspect --no-tags "docker://${new_ref}" >/dev/null 2>&1; then
			sed -i "s|^Image=${img}\$|Image=${new_ref}|" "$cfile"
			echo "repinned: ${cfile#"${REPO_ROOT}/"} ${REPO} -> ${canonical} (${TAG:-<none>}@${DIGEST})"
		else
			echo "❌ ${REPO} moved to ${canonical}, but ${new_ref} does not resolve there." >&2
			echo "   The move changed the digest; that is a version bump and needs a deliberate repin." >&2
			rc=1
		fi
	done < <(sed -n 's/^Image=//p' "$cfile")
done < <(find "$UNIT_DIR" -type f -name '*.container' -print0 2>/dev/null || true)

if [[ "$mode" == "--check" ]]; then
	if ((found == 0)); then
		echo "ok: no Quadlet pins a registry that moved"
	fi
	exit "$rc"
fi

((found > 0)) || echo "nothing to repin: no Quadlet pins a registry that moved"
exit "$rc"
