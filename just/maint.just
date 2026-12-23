# ==============================================================================
# GROUP 1: Utility (Maintenance & CI)
# ==============================================================================

# Check Just syntax, workflows, pins, scripts and Quadlets
[group('Just')]
check:
    #!/usr/bin/env bash
    # A recipe with a shebang exits with the status of its LAST command, so the original
    # version of this reported success for everything except `just lint`. Measured: with
    # `{{{{.Names}}}}` written unescaped in a justfile, `just --fmt --check` printed
    #     error: unknown start of token '.'
    # and `just check` still exited 0. Justfile syntax, the workflow/action checks and the
    # zsh/fish parses were all being discarded the same way. Collect into rc and exit on it.
    set -uo pipefail
    rc=0
    # `< <(...)` rather than `find | while`: a pipe puts the loop in a subshell, where an
    # rc set inside the body dies with it. -print0/-d '' so a path with a space survives.
    while IFS= read -r -d '' file; do
    	echo "Checking syntax: $file"
    	just --unstable --fmt --check -f "$file" || rc=1
    done < <(find . -type f -name '*.just' -not -path './.git/*' -not -path './.claude/*' -print0)
    echo "Checking syntax: Justfile"
    just --unstable --fmt --check -f Justfile || rc=1
    # Pin consistency: image-versions.yaml is the single source of truth; the
    # Containerfile default exists only so a bare `podman build .` works.
    echo "Checking base pin consistency..."
    # yq -e fails when the entry is missing, and the non-empty check below
    # stops the comparison from passing vacuously against "ARG ...=".
    if ! want="$(yq -e -r '.images[] | select(.name == "bazzite-nvidia") | .image + ":" + .tag + "@" + .digest' image-versions.yaml 2>/dev/null)"; then
      echo "❌ image-versions.yaml has no 'bazzite-nvidia' entry"
      rc=1
    elif [[ -z "$want" ]]; then
      echo "❌ resolved base pin is empty"
      rc=1
    elif [ "$(grep -c '^ARG BASE_IMAGE_REF=' Containerfile)" -ne 1 ]; then
      echo "❌ Containerfile must contain exactly one '^ARG BASE_IMAGE_REF=' line"
      rc=1
    elif grep -qxF -- "ARG BASE_IMAGE_REF=${want}" Containerfile; then
      echo "ok: Containerfile matches ${want}"
    else
      echo "❌ Containerfile BASE_IMAGE_REF diverges from image-versions.yaml (${want})"
      rc=1
    fi

    # gpu-unlock pin has one owner: .github/gpu-unlock.env. Both kmod workflows
    # used to carry the same 40-hex ref with a "keep in sync" comment, which is
    # the exact shape of a silent drift.
    echo "Checking gpu-unlock pin source..."
    if [[ ! -r .github/gpu-unlock.env ]]; then
      echo "❌ .github/gpu-unlock.env missing"
      rc=1
    else
      if [[ "$(grep -cE '^GPU_UNLOCK_REF=[a-f0-9]{40}$' .github/gpu-unlock.env || true)" -ne 1 ]]; then
        echo "❌ .github/gpu-unlock.env must have exactly one 'GPU_UNLOCK_REF=<40 hex>' line"
        rc=1
      fi
      if ! grep -qE '^GPU_UNLOCK_DEVICES="0x[0-9a-f]{4}( 0x[0-9a-f]{4})*"$' .github/gpu-unlock.env; then
        echo "❌ GPU_UNLOCK_DEVICES must be a quoted list of 0x.... IDs"
        rc=1
      fi
      if grep -rnE 'GPU_UNLOCK_REF:[[:space:]]*[a-f0-9]{40}' .github/workflows/ 2>/dev/null; then
        echo "❌ a workflow hardcodes GPU_UNLOCK_REF; source .github/gpu-unlock.env instead"
        rc=1
      fi
    fi

    echo "Linting GitHub Actions workflows..."
    # `:z` (shared relabel), never `:Z`: the private relabel gives each container
    # its own MCS category, so two containers mounting this repo at the same time
    # relabel the tree under each other and shellcheck/actionlint fail with
    # "openBinaryFile: permission denied" for every file. Measured 2026-12-14 by
    # running two `podman run ... :Z` against the same checkout concurrently:
    # both failed; with `:z` both passed. That is the flake behind intermittent
    # `just check` failures (2 of 4 runs on an unchanged tree).
    if command -v actionlint >/dev/null 2>&1; then
      actionlint || rc=1
    elif [[ "${SKIP_NETWORK:-0}" == "1" ]]; then
      echo "SKIP: actionlint not installed and SKIP_NETWORK=1 (offline)."
    elif command -v "${PODMAN}" >/dev/null 2>&1; then
      ${PODMAN} run --rm -v "$PWD:/repo:ro,z" -w /repo docker.io/rhysd/actionlint:latest || rc=1
    else
      echo "❌ actionlint not available (brew install actionlint or a container engine)." >&2
      rc=1
    fi
    echo "Validating Renovate configuration..."
    renovate_configs=()
    while IFS= read -r -d '' f; do
    	renovate_configs+=("$f")
    done < <(find .github -maxdepth 1 -type f \( -name 'renovate.json' -o -name 'renovate.json5' \) -print0 2>/dev/null || true)
    if [ "${#renovate_configs[@]}" -gt 0 ]; then
    	if [[ "${SKIP_NETWORK:-0}" == "1" ]]; then
    		echo "SKIP: Renovate validation needs the network (SKIP_NETWORK=1)."
    	elif command -v "${PODMAN}" &>/dev/null; then
    		${PODMAN} run --rm -v "$PWD:/repo:ro,z" -w /repo \
    			ghcr.io/renovatebot/renovate:latest \
    			renovate-config-validator || rc=1
    	elif command -v npx &>/dev/null; then
    		npx --yes --package renovate renovate-config-validator "${renovate_configs[@]}" || rc=1
    	else
    		echo "SKIP: no container engine or npx available; cannot validate Renovate config." >&2
    	fi
    else
    	echo "No Renovate config found, skipping."
    fi
    echo "Running ShellCheck on Bash scripts..."
    just lint || rc=1
    echo "Checking Silver Goggles Quadlet & ujust guardrails..."
    if [[ ! -x files/system/usr/libexec/dx-svc ]]; then
        echo "❌ files/system/usr/libexec/dx-svc must exist and be executable"
        rc=1
    fi
    while IFS= read -r -d '' cfile; do
        if ! grep -qE '^Image=.*@sha256:[a-f0-9]{64}$' "$cfile"; then
            echo "❌ Quadlet image not pinned by @sha256 digest: $cfile"
            rc=1
        fi
    done < <(find files/system/etc/containers/systemd/users/ -type f -name '*.container' -print0 2>/dev/null || true)
    # Full podman publish syntax ([[ip]:][hostPort:]containerPort[/proto]): the
    # old inline match only saw "127.0.0.1:<port>", so PublishPort=61400:80,
    # [::1]:…, LAN IPs and Network=host units slipped through.
    echo "Checking Quadlet publish rules (loopback only, project range excluded)..."
    python3 scripts/check-quadlet-ports.py || rc=1
    echo "Checking Quadlet integrity (JSON env quoting, @sha256 pins, no [Install], verify/Renovate parity)..."
    python3 scripts/check-quadlet-integrity.py || rc=1
    # The image describes generic capabilities: a real home path, a local
    # project name or the real tailnet address belongs to the project that
    # needs it, not to files/system or the ujust recipes.
    echo "Checking the image layer for personal paths and project references..."
    python3 scripts/check-image-layer.py || rc=1
    if grep -rnE 'ss -tln[p]? .*grep -q .*:[0-9]+' files/justfiles/ files/system/usr/bin/ 2>/dev/null; then
        echo "❌ Unfiltered 'ss -tln | grep :<port>' found (false-positives on tailscale serve; use ss -tlnH 'src 127.0.0.1 sport = :<port>')"
        rc=1
    fi
    bash scripts/test-dx-svc.sh || rc=1
    bash scripts/test-dx-helpers.sh || rc=1
    bash scripts/test-gpu-unlock-status.sh || rc=1
    bash scripts/test-g15-power.sh || rc=1
    bash scripts/test-g15-boost.sh || rc=1
    bash scripts/test-ai-vram-purge.sh || rc=1
    bash scripts/test-cli-entrypoints.sh || rc=1
    bash scripts/test-kb-cli.sh || rc=1
    bash scripts/test-quadlet-ports.sh || rc=1
    bash scripts/test-check-quadlet-integrity.sh || rc=1
    bash scripts/test-check-image-layer.sh || rc=1
    python3 -c '
    import glob, os, re, sys
    from collections import defaultdict
    rc = 0
    rpms = defaultdict(list)
    for p in sorted(glob.glob("packages/*.txt")):
        seen = set()
        for i, line in enumerate(open(p), 1):
            s = line.split("#")[0].strip()
            if not s: continue
            if s in seen:
                print(f"❌ Duplicate RPM in {p}:{i}: {s}")
                rc = 1
            seen.add(s)
            rpms[s].append(os.path.basename(p))
    for pkg, files in sorted(rpms.items()):
        if len(set(files)) > 1:
            print(f"❌ Duplicate RPM across package lists: {pkg} ({files})")
            rc = 1
    disjoint = defaultdict(list)
    all_brew_names = set()
    for p in sorted(glob.glob("files/system/usr/share/ublue-os/homebrew/*.Brewfile")):
        name = os.path.basename(p)
        seen = set()
        for i, line in enumerate(open(p), 1):
            m = re.match(r"^\s*(brew|cask|flatpak)\s+\"([^\"]+)\"", line)
            if not m: continue
            kind, pkg = m.groups()
            short = pkg.split("/")[-1]
            if (kind, short) in seen:
                print(f"❌ Duplicate entry in {name}:{i}: {kind} {short}")
                rc = 1
            seen.add((kind, short))
            if kind in ("brew", "cask"):
                all_brew_names.add(short)
            # silver-goggles.Brewfile is intentionally a self-contained personal meta-suite.
            if name != "silver-goggles.Brewfile":
                disjoint[(kind, short)].append(name)
    for (kind, short), files in sorted(disjoint.items()):
        if len(files) > 1:
            print(f"❌ Duplicate entry across disjoint Brewfiles: {kind} {short} ({files})")
            rc = 1
    for pkg in sorted(set(rpms) & all_brew_names):
        print(f"❌ Package overlaps between packages/*.txt and Brewfiles: {pkg}")
        rc = 1
    sys.exit(rc)
    ' || rc=1
    if [[ "${SKIP_NETWORK:-0}" == "1" ]]; then
        echo "SKIP: Quadlet image accessibility needs the network (SKIP_NETWORK=1)."
    elif command -v skopeo >/dev/null 2>&1; then
        echo "Validating Quadlet container image accessibility..."
        while IFS= read -r -d '' cfile; do
            while IFS= read -r img; do
                if [ -n "$img" ]; then
                    ref=$(echo "$img" | sed -E 's/:[^@]+@/@/')
                    skopeo inspect --raw "docker://$ref" >/dev/null || {
                        echo "❌ Quadlet image unreachable: $img (in $cfile)"
                        rc=1
                    }
                fi
            done < <(grep -hoP '(?<=^Image=)\S+' "$cfile" 2>/dev/null || true)
        done < <(find files/system/etc/containers/systemd/users/ -type f -name '*.container' -print0 2>/dev/null || true)
    else
        echo "SKIP: skopeo not installed; cannot validate Quadlet image reachability." >&2
    fi
    if [ "$rc" -ne 0 ]; then
      echo "❌ just check: one or more validations failed (see above)."
    fi
    exit "$rc"

# Fix Just Syntax and Format scripts
[group('Just')]
fix:
    #!/usr/bin/env bash
    ignore=()
    while IFS= read -r -d '' p; do
        if [[ $p == */ ]]; then
            ignore+=(-not -path "./${p}*")
        else
            ignore+=(-not -path "./${p}")
        fi
    done < <(git ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null || true)
    find . -type f -name "*.just" -not -path "./.git/*" "${ignore[@]}" | while read -r file; do
    	echo "Fixing syntax: $file"
    	just --unstable --fmt -f "$file"
    done
    echo "Fixing syntax: Justfile"
    just --unstable --fmt -f Justfile
    echo "Formatting Bash scripts..."
    just format

# Verify a built image against the repository contract
[group('Build')]
verify img="localhost/{{ image_name }}:{{ default_tag }}":
    bash scripts/verify-image.sh "{{ img }}"

# Runs shell check on all scripts (ShellCheck for Bash, zsh -n for Zsh, fish -n for Fish)
[group('Utility')]
lint:
    #!/usr/bin/env bash
    set -eou pipefail
    # Ignored local state (.contrib, output, tool dirs, archives) is not shipped and
    # does not exist in CI; scanning it made this gate fail here and pass there.
    # Ask git which paths it ignores instead of naming them.
    ignore=()
    while IFS= read -r -d '' p; do
        if [[ $p == */ ]]; then
            ignore+=(-not -path "./${p}*")
        else
            ignore+=(-not -path "./${p}")
        fi
    done < <(git ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null || true)
    # 1. ShellCheck for Bash/Sh — containerized by default (hermetic build tooling);
    # host binary (dnf/brew) only as fallback. Batched in a single run so the
    # tool's exit code propagates (find -exec ';' silently swallows failures).
    echo "Running ShellCheck on Bash/Sh scripts..."
    mapfile -d '' bash_scripts < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.sh" -o -exec grep -qE '^#!.*(\<bash\>|\<sh\>)' {} \; \) -print0)
    if [ "${#bash_scripts[@]}" -eq 0 ]; then
        echo "No Bash/Sh scripts found."
    elif command -v "${PODMAN}" &>/dev/null; then
        printf '%s\n' "${bash_scripts[@]}"
        ${PODMAN} run --rm -v "$PWD:/mnt:z" -w /mnt docker.io/koalaman/shellcheck-alpine:v0.11.0 shellcheck "${bash_scripts[@]}"
    elif command -v shellcheck &>/dev/null; then
        printf '%s\n' "${bash_scripts[@]}"
        shellcheck "${bash_scripts[@]}"
    else
        echo "ERROR: no container engine and no shellcheck on host (install via brew or dnf)." >&2
        exit 1
    fi

    # 2. Zsh Syntax Check — zsh -n takes a single script, so loop (set -e propagates).
    # Missing interpreter is a hard error: find -exec used to swallow it and CI
    # stayed green while never checking anything.
    echo "Running syntax check on Zsh scripts..."
    mapfile -d '' zsh_files < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.zsh" -o -exec grep -qE '^#!.*\<zsh\>' {} \; \) -print0)
    if [ "${#zsh_files[@]}" -eq 0 ]; then
        echo "No Zsh scripts found."
    elif command -v zsh &>/dev/null; then
        for f in "${zsh_files[@]}"; do
            echo "$f"
            zsh -n "$f"
        done
    else
        echo "ERROR: zsh not available; cannot syntax-check ${#zsh_files[@]} Zsh script(s)." >&2
        exit 1
    fi

    # 3. Fish Syntax Check — same rules as Zsh above.
    echo "Running syntax check on Fish scripts..."
    mapfile -d '' fish_files < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.fish" -o -exec grep -qE '^#!.*\<fish\>' {} \; \) -print0)
    if [ "${#fish_files[@]}" -eq 0 ]; then
        echo "No Fish scripts found."
    elif command -v fish &>/dev/null; then
        for f in "${fish_files[@]}"; do
            echo "$f"
            fish -n "$f"
        done
    else
        echo "ERROR: fish not available; cannot syntax-check ${#fish_files[@]} Fish script(s)." >&2
        exit 1
    fi

# Runs formatting on all scripts (shfmt for Bash/Zsh, fish_indent for Fish)
[group('Utility')]
format:
    #!/usr/bin/env bash
    set -eoux pipefail
    ignore=()
    while IFS= read -r -d '' p; do
        if [[ $p == */ ]]; then
            ignore+=(-not -path "./${p}*")
        else
            ignore+=(-not -path "./${p}")
        fi
    done < <(git ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null || true)
    # 1. shfmt for Bash/Sh — containerized by default (hermetic build tooling);
    # host binary (dnf/brew) only as fallback. Batched: one container per tool,
    # exit code propagates (find -exec ';' silently swallows failures).
    echo "Formatting Bash/Sh scripts..."
    mapfile -d '' bash_scripts < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.sh" -o -exec grep -qE '^#!.*(\<bash\>|\<sh\>)' {} \; \) -print0)
    if [ "${#bash_scripts[@]}" -eq 0 ]; then
        echo "No Bash/Sh scripts found."
    elif command -v "${PODMAN}" &>/dev/null; then
        printf '%s\n' "${bash_scripts[@]}"
        ${PODMAN} run --rm -v "$PWD:/mnt:z" -w /mnt --entrypoint shfmt docker.io/mvdan/shfmt:v3.13.1 -w "${bash_scripts[@]}"
    elif command -v shfmt &>/dev/null; then
        printf '%s\n' "${bash_scripts[@]}"
        shfmt --write "${bash_scripts[@]}"
    else
        echo "ERROR: no container engine and no shfmt on host (install via brew or dnf)." >&2
        exit 1
    fi

    # 2. shfmt for Zsh
    echo "Formatting Zsh scripts..."
    mapfile -d '' zsh_scripts < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.zsh" -o -exec grep -qE '^#!.*\<zsh\>' {} \; \) -print0)
    if [ "${#zsh_scripts[@]}" -eq 0 ]; then
        echo "No Zsh scripts found."
    elif command -v "${PODMAN}" &>/dev/null; then
        printf '%s\n' "${zsh_scripts[@]}"
        ${PODMAN} run --rm -v "$PWD:/mnt:z" -w /mnt --entrypoint shfmt docker.io/mvdan/shfmt:v3.13.1 -ln=zsh -w "${zsh_scripts[@]}"
    elif command -v shfmt &>/dev/null; then
        printf '%s\n' "${zsh_scripts[@]}"
        shfmt -ln=zsh --write "${zsh_scripts[@]}"
    else
        echo "ERROR: no container engine and no shfmt on host (install via brew or dnf)." >&2
        exit 1
    fi

    # 3. fish_indent for Fish (part of the fish package) — loop so a failure
    # propagates via set -e; missing tool is a hard error, not a silent skip.
    echo "Formatting Fish scripts..."
    mapfile -d '' fish_files < <(/usr/bin/find . -type f -not -path "./.git/*" "${ignore[@]}" \( -iname "*.fish" -o -exec grep -qE '^#!.*\<fish\>' {} \; \) -print0)
    if [ "${#fish_files[@]}" -eq 0 ]; then
        echo "No Fish scripts found."
    elif command -v fish_indent &>/dev/null; then
        for f in "${fish_files[@]}"; do
            echo "$f"
            fish_indent --write "$f"
        done
    else
        echo "ERROR: fish_indent not available (install fish); cannot format ${#fish_files[@]} Fish script(s)." >&2
        exit 1
    fi

# Proveniência de um PR de imagem: digest -> commits das engines upstream (só config do registry + GitHub)
[group('Utility')]
upstream-provenance PR:
    python3 scripts/upstream-provenance.py --pr {{ PR }}

# Clean Repo
[group('Utility')]
clean:
    #!/usr/bin/env bash
    set -euxo pipefail
    touch _build
    find *_build* -exec rm -rf {} \;
    rm -f previous.manifest.json
    rm -f changelog.md
    rm -f output.env
    rm -rf output/

# Sudo Clean Repo
[group('Utility')]
[private]
sudo-clean:
    just sudoif just clean

# sudoif bash function
[group('Utility')]
[private]
sudoif command *args:
    #!/usr/bin/bash
    function sudoif(){
        if [[ "${UID}" -eq 0 ]]; then
            "$@"
        elif [[ "$(command -v sudo)" && -n "${SSH_ASKPASS:-}" ]] && [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
            /usr/bin/sudo --askpass "$@" || exit 1
        elif [[ "$(command -v sudo)" ]]; then
            /usr/bin/sudo "$@" || exit 1
        else
            exit 1
        fi
    }
    sudoif {{ command }} {{ args }}
