# Bazzite-DX-Silver-Goggles

> [!WARNING]
> I built this image for me. You may use it yourself, of course, but I provide no support. I strongly suggest learning how to customize your own image using the [ublue image template](https://github.com/ublue-os/image-template). Documentation for building your own image can be found in the [ublue image template](https://github.com/ublue-os/image-template).

**My system:** Dell G15 5520 Laptop, 12th Generation Intel Core i7-12700H, NVIDIA GeForce RTX 3060 6GB, 64GB DDR5 RAM
**Base image:** [Bazzite DX (KDE/NVIDIA)](https://bazzite.gg/) — _Slim edition: built specifically for my Dell G15 setup._

### Modifications:

- **Dell G15 (5520) Specific Tweaks**:
  - Install Dell management utilities (`smbios-utils-python`).
  - **Native Thermal & Power**: In-tree `alienware-wmi-wmax` platform profiles, `tuned-ppd`, and G-Mode support (`g15-boost`).
  - **RGB Lighting**: Full 4-zone keyboard control via native OpenRGB (AW-ELC `187c:0550`), persisting via hardware EEPROM without background daemons.
  - **State Integrity**: Masks `thermald` to prevent conflicts with native ACPI platform profiles.
  - **Declarative Tuning**: Boot-time Kernel Arguments via `bootc` (`/usr/lib/bootc/kargs.d/`).

---

# Architecture & Build Logic

This image is a **Developer Experience (DX) customization layer** over Bazzite. It is built by a plain [`Containerfile`](Containerfile) plus numbered scripts in [`build_files/`](build_files), the same pattern used by `bazzite`, `bazzite-dx` and `ublue-os/image-template`.

```mermaid
graph TD
    A[bazzite-nvidia-open base] --> B[Containerfile]
    B --> C[build_files/NN-*.sh]
    C --> C1[packages/*.txt]
    C --> C2[files/system overlay]
    C --> C3[kargs.d]
    C --> C4[ujust recipes]
    C --> C5[signing policy]
```

## Build Model

The build is orchestrated by `Containerfile`, which runs `build_files/build.sh`. Each step is a small script, executed in order:

- **Packages** live in `packages/{dx,hardware,casting}.txt`, one list per domain, including the reasons some packages are deliberately **not** installed.
- **Static state** lives in `files/system/`, which mirrors `/` and is copied verbatim.
- **Kernel arguments** go to `/usr/lib/bootc/kargs.d`, the official bootc pattern.
- **ujust recipes** are installed by `build_files/50-justfiles.sh`.
- **Signing** ships the public key and the container policy, so the host can verify its own updates.

There is no recipe generator and no custom schema: adding a package is one line, adding a file is one file.

## Enterprise Declarative Patterns

1. **Atomic Symlinks (`tmpfiles.d`)**: Managed via `L+` symlinks in `files/system/usr/lib/tmpfiles.d/`. The root filesystem is the single source of truth — no `flatpak override` commands.
2. **Global Environment (`environment.d`)**: Variables like `CHROME_EXTRA_FLAGS` are set in `files/system/usr/lib/environment.d/`, ensuring consistency between Wayland, X11, and terminal sessions.
3. **Service Orchestration**:
   - Services are enabled or masked in `build_files/20-services.sh` (`systemctl -f enable` / `systemctl -f mask`), so the image state is explicit. Presets are only used when a package ships one.
   - Conflicting services are **masked in-image** (symlinked to `/dev/null`) for absolute determinism:
     - `thermald.service`: Prevents aggressive userspace RAPL throttling, allowing native EC/PROCHOT and platform-profile thermal management.
     - `systemd-udev-settle.service`: Fixes boot hangs with VFIO/IOMMU kargs.

---

# Installation & Deployment

### Installation

Install any atomic Fedora (Silverblue, Kinoite, Bazzite, Aurora, etc.) and run:

```bash
rpm-ostree rebase ostree-image-signed:docker://ghcr.io/nklowns/bazzite-dx-silver-goggles:latest
```

### Local Development

| Category        | Commands                                                                                         |
| --------------- | ------------------------------------------------------------------------------------------------ |
| **Check**       | `just check` (Just syntax, actionlint, Renovate, pin consistency, ShellCheck, Quadlets)           |
| **Build**       | `just build`, `just build-nocache`                                                               |
| **Apply**       | `just rebase-local` (full image rebase)                                                          |
| **Safety**      | `just rollback-local`, `just rebase-official`                                                     |

---

# Flatpak Overrides

Flatpak permissions are managed declaratively. Override files are named after the **Flatpak App ID** (e.g., `com.google.Chrome`) and use **KeyFile format**, placed in `files/system/usr/share/flatpak/overrides/`.

**Example (`files/system/usr/share/flatpak/overrides/com.google.Chrome`):**

```ini
[Environment]
CHROME_EXTRA_FLAGS=--ozone-platform=x11
```

These overrides are synced as atomic symlinks via `tmpfiles.d` using the `L+` pattern during build/boot.

---

# Validation & Health Checks

1. **Verify Flatpak permissions:**

   ```bash
   flatpak info --show-permissions com.google.Chrome
   ```

   Look for the `[Environment]` section synced via `tmpfiles.d`.

2. **Graphical verification (Flatseal):**
   - Open **Flatseal** → **Google Chrome**.
   - The variable `CHROME_EXTRA_FLAGS` should be visible in the **"Environment"** section.

3. **Status health check:**

   ```bash
   just status   # Image config, local images, tooling versions
   just g15-status   # Dell G15 hardware health
   ```

---

# Local LLM & DX Quadlet Services (`llama-swap` + `dx_stack`)

Rootless Podman Quadlet units ship under `/etc/containers/systemd/users/` and share the `dx-stack.network` (`dx_stack`) OCI network. They live under `/etc` rather than `/usr` because **rootless Quadlet has no `/usr` search path** (`man podman-systemd.unit`). All services bind `127.0.0.1` in the reserved DX range **`61300-61399`** and are strictly opt-in (`start`, never `enable`).

## `llama-swap` — local llama.cpp CUDA endpoint (`:61383`)

Ollama's `/v1` endpoint does not emit structured `tool_calls` reliably, and Homebrew's `llama.cpp` is a Vulkan build (measured slower on the RTX 3060 Laptop and OOMs on 35B MoE at 32k context). `llama-swap.container` runs [llama-swap](https://github.com/mostlygeek/llama-swap) in front of `llama-server` (**CUDA 13 unified image**, `ghcr.io/mostlygeek/llama-swap:unified-cuda13-NNN`, pinned by digest) inside a single rootless container with native CDI GPU access (`AddDevice=nvidia.com/gpu=all`). Start on demand with `ujust llama up`.

**Plug interface** — the only things a user (or a dotfiles layer) provides:

| What | Where on the host | Inside the container |
| :--- | :--- | :--- |
| llama-swap config | `~/.config/llama-swap/config.yaml` (seeded from `/usr/share/llama-swap/config.example.yaml`) | `/app/config.yaml` (ro, reloaded on in-place edits) |
| Weights catalog | `~/.config/llama-swap/catalog.json` (or `$LLAMA_MODELS_CATALOG`; example in `/usr/share/llama-swap/`) | — (host tool `llama-models-fetch`) |
| GGUF weights | `/var/srv/llama/gguf/<repo>/<file>` | `/models/gguf/<repo>/<file>` (ro) |
| Server binary | — | `/app/llama-server` (linked by the entrypoint to `/usr/local/bin/llama-server`) |
| Endpoint | `http://127.0.0.1:61383/v1` | stack network: `http://llama:8080/v1` |

The default config serves chat models on the GPU (one at a time in 6 GB VRAM) and `nomic-embed-text:v1.5` on the CPU (`CUDA_VISIBLE_DEVICES=`, persistent group, never evicted by a chat swap). Vane is pre-wired with an OpenAI provider at `http://llama:8080/v1`; `ujust mesh vane-llama-sync` registers the served models in it. `ai-vram-purge` (GameMode) stops `llama-swap` together with the other GPU Quadlets.

## Storage layout

```
/var/srv/llama/gguf       GGUF weights for llama-swap (llama-models-fetch, +C, CACHEDIR.TAG)
/var/srv/redis            Agent Mesh Redis persistence (SearXNG DB 1, Trawl DB 2, +C)
/var/srv/kb/{zim,maps,chat} Offline Knowledge Base (Kiwix ZIMs, Martin PMTiles, Open WebUI state, +C)
/var/srv/visual           AI Studio Visual (ComfyUI)
/var/srv/audio            AI Studio Audio (VoiceStudio)
```

GGUF pruning is **catalog-driven**, not "not in the config". `ujust svc prune --gguf` only removes weights whose `status` is `retired` in `~/.config/llama-swap/catalog.json`; `candidate`, `promoted` and anything absent from the catalog are preserved and reported separately. The MTP graft donors and rollback copies are legitimately unreferenced by `config.yaml`, so "unreferenced" was never the same thing as "has no slot". The measured split, the shard rule and the refusal on a missing catalog are in [`docs/STORAGE.md`](./docs/STORAGE.md) §6.

### Disk swap and the two-device btrfs

`/var` is one btrfs spanning **two partitions of the same NVMe** (`nvme0n1p6` 1.33 TiB + `nvme0n1p2` 500 GiB). That is deliberate: the space is exactly the old Windows partitions (`128 MiB MSR + 500 GiB NTFS + 128 MiB recovery`) recreated as one p2 and added with `btrfs device add`, because `/boot` sits between p2 and p6 and p6 cannot be grown left. `Data,single` across two partitions of one SSD: no RAID, no redundancy to lose either way, and wear leveling is the controller's job for the whole drive.

A swapfile works on this filesystem only when **every extent lands on one device** — the kernel rejects the rest with `swapfile must be on one device`, and `swapon` only says `EINVAL`. The image ships `dx-swapfile-create` (16G → 8G → 4G → 2G, each verified with `btrfs inspect-internal map-swapfile`) and activates the result at `Priority=10` behind zram. Measured on 2026-12-13: 16G and 12G never landed on one device, 8G did on the sixth attempt; **8 GiB is active**.

The forensic timeline, the full measurement table, consolidation math (it would take ~300 GiB of deletions and still leave p2 as a separate partition) and the operational runbook are in [`docs/STORAGE.md`](./docs/STORAGE.md).

Three properties are converged declaratively at boot by `bazzite-dx-groups` from `/usr/lib/tmpfiles.d/*.conf`:

- **`chattr +C` (btrfs nodatacow)** on database/model directories (`h /var/srv/... +C`).
- **SELinux `container_file_t`** on every `/var/srv/<root>` tree declared in `tmpfiles.d`.
- **`CACHEDIR.TAG`** in bulk re-downloadable trees (`/var/srv/llama/gguf`, `/var/srv/visual`, `/var/srv/audio`), honoured by restic, borg, tar and `rsync --exclude-caches`.

## Nothing starts at boot, and `enable` is the wrong verb here

Lingering is enabled for the desktop user on this image (`loginctl show-user $USER -p Linger` → `yes`). With lingering, an enabled user unit starts at **boot** with no login and survives logout. All `ujust ... up` recipes therefore use `systemctl --user start`, never `enable`; opt in to boot autostart explicitly via `ujust svc boot on <service>`.

## Image pinning

Digests are pinned **inline in the Quadlet units** and bumped by Renovate. There is no template and no render step: the file that ships is the file that is pinned. `ujust svc prefetch` pulls missing pinned images for offline use.

Every tracked image has `sourceUrl` and `changelogUrl` set per package in `.github/renovate.json5`. Where upstream publishes a version tag that maps 1:1 to a GitHub release tag (currently MediaMTX `1.22.1`, Trawl `2.0.0`), the Quadlet is pinned to that version so Renovate embeds release notes.

## `ujust` commands

| Command | Action |
| :--- | :--- |
| `ujust svc [status\|up\|down\|restart\|logs\|remote\|boot\|prefetch\|offline\|prune]` | Unified data-driven controller for all Quadlets (interactive `ugum` menu when called with no args; `ujust svc down gpu` frees 100% of VRAM) |
| `ujust llama [status\|up\|down\|restart\|unload\|models-fetch\|fit\|which\|advisor]` | Manage `llama-swap` (CUDA OpenAI API `:61383`) and GGUF weights |
| `ujust kb [status\|up\|down\|restart\|remote\|zim-fetch\|zim-update\|zim-sync\|zim-list\|maps-fetch\|backup\|verify-e2e]` | Manage Offline Knowledge Base (Open WebUI `:61380`, Kiwix `:61381`, Martin `:61382`, OpenZIM MCP `:61388`). Architecture, readiness contract and measured boot costs: [`docs/KB-OFFLINE.md`](./docs/KB-OFFLINE.md) |
| `ujust visual [status\|up\|down\|remote\|sync\|install\|versions\|pull-models\|build-sdcpp\|animate\|purge]` | Manage AI Studio Visual (ComfyUI `:61384`); contract and validation gate: [`docs/AISTUDIO-VISUAL.md`](./docs/AISTUDIO-VISUAL.md) |
| `ujust audio [status\|up\|down\|remote\|portal\|purge\|pull-models]` | Manage AI Studio Audio (VoiceStudio `:61386`) |
| `ujust mesh [status\|up\|down\|remote\|canary\|recoll-index\|vane-llama-sync\|cdp-matrix]` | Manage Agent Mesh (Redis, SearXNG, Vane, Recoll, Tor, I2P, Trawl, WARP, Lightpanda) |

## What the firewall does and does not do here

`tailscale0` sits in firewalld's `trusted` zone, which accepts everything. **Anything published on `0.0.0.0` is reachable by every device on your tailnet**, with no `tailscale serve` and no firewall rule. All Quadlets therefore publish on `127.0.0.1` only (`scripts/check-quadlet-ports.py` enforces this in CI), and `ujust svc remote on <service>` is the single deliberate way onto the tailnet with real TLS. `llama-swap` (`:61383`) and `kb-openzim-mcp` (`:61388`) have no authentication and are hard-refused from remote exposure.

---

# 🎨 Visual Studio (ComfyUI)

The **Visual Studio** runs [ComfyUI](https://github.com/comfyanonymous/ComfyUI) with rootless GPU acceleration inside the shared `dx-stack.network` on port `61384`. The pinned image owns the ComfyUI core and its CUDA/Python runtime; persistent storage under `/var/srv/visual` holds user data and optional extensions only. Contract, validation gate and troubleshooting: [`docs/AISTUDIO-VISUAL.md`](./docs/AISTUDIO-VISUAL.md).

### `ujust` commands (AI Studio Visual)

| Command | Action |
| :--- | :--- |
| `ujust visual up` / `down` / `status` | Start, stop or inspect ComfyUI (`http://127.0.0.1:61384`) |
| `ujust visual purge` | Restart the container to release GPU memory/model state |
| `ujust visual animate <image> [audio] [driving_video] [output]` | Run the animation helper from `/var/srv/visual/user-scripts` |
| `ujust visual boot on` / `off` / `status` | Opt-in/out of automatic boot startup via Quadlet drop-in |
| `ujust visual sync` / `install <pkg>` | Install the OS extension delta plus optional `/var/srv/visual/requirements.local.txt`, or one package, into `/var/srv/visual/site-packages-py313` |
| `ujust visual versions` | Show the pinned image, the running ComfyUI version from `/system_stats`, and extension package versions |
| `ujust visual container-shell` | Open interactive bash terminal inside the running container |
| `ujust visual remote on` / `off` | Expose or unpublish ComfyUI over Tailnet with TLS (`https://…:61384`) |

### User / Project Extension Points (without modifying the OS image)

- **Persistent data:** `/var/srv/visual/ComfyUI/{models,custom_nodes,user,input}` are leaf mounts inside `/root/ComfyUI`; `/var/srv/visual/user-scripts` holds helper scripts such as `pre-start.sh` (sourced before ComfyUI starts), and `/var/srv/visual/sdcpp` holds an optional local `sd-cli` build.
- **Extra Python packages:** `/var/srv/visual/requirements.local.txt` (optional; automatically included by `ujust visual sync`, constrained by `/etc/aistudio-visual-constraints.txt` via `PIP_CONSTRAINT`/`UV_CONSTRAINT`). Core package versions follow the pinned image; do not install core-owned packages into the persistent site-packages layer.
- **Extra volumes, env vars, or `CLI_ARGS`:** user Quadlet drop-ins in `~/.config/containers/systemd/aistudio-visual.container.d/*.conf`.
- **External `custom_nodes` & models:** ComfyUI's native `extra_model_paths.yaml` (or `--extra-model-paths-config`), bind-mounted via a Quadlet drop-in.

---

# 🎙️ AI Studio Audio (VoiceStudio / OmniVoice & OpenAI API)

The **AI Studio Audio** stack provides a complete, modern open-source studio DAW and standard OpenAI-compatible endpoints (`/v1/audio/speech` and `/v1/audio/transcriptions`). Powered by **VoiceStudio** (`ghcr.io/debpalash/voicestudio`, digest pinned in the Quadlet), accelerated via NVIDIA CUDA on RTX 3060 Mobile GPU with smart offload into 64GB DDR5 system RAM:

1. **🎙️ VoiceStudio DAW & Studio UI (`:61386`)**: Full Web UI studio for multi-speaker synthesis, voice cloning, audiobooks (`.m4b`), video dubbing, and Demucs stem separation.
2. **🗣️ OpenAI Speech API (`/v1/audio/*`)**: Drop-in compatible endpoints for speech synthesis and Whisper speech-to-text.
3. **⚡ GPU CUDA Acceleration**: Accelerated via Container Device Interface (CDI `nvidia.com/gpu=all`) with dynamic VRAM purge.
4. **📁 Strict XDG Output Directory Compliance**:
   - Visual Outputs (8K Portraits & MP4 Videos): `${XDG_PICTURES_DIR:-$HOME/Pictures}/AI_Studio/`
   - Acoustic Outputs (WAV & MP3 Audio): `${XDG_MUSIC_DIR:-$HOME/Music}/AI_Studio/`

**Privacy.** The unit sets `OMNIVOICE_ANALYTICS_DISABLED=1`, hard-disabling the product's opt-in
analytics and opt-in failure reports so no usage metadata leaves the host regardless of consent
state.

**Auth & exposure.** The unit ships without an API key, so a base deployment trusts its callers and
the tailnet ACL is the boundary. A deployment can turn auth on with two user drop-ins —
`OMNIVOICE_API_KEY` for Bearer on the API, `OMNIVOICE_ALLOWED_ORIGINS` for the browser session
exchange behind `tailscale serve` — and both the request matrix and the traps are in
[`docs/AISTUDIO-AUDIO.md`](./docs/AISTUDIO-AUDIO.md).

### `ujust` commands (AI Studio Audio)

| Command | Action |
| :--- | :--- |
| `ujust audio up` / `down` / `status` | Start, stop (frees GPU VRAM) or inspect VoiceStudio (`:61386`) |
| `ujust audio purge` | Purge GPU VRAM without disabling the service |
| `ujust audio portal` | Display VoiceStudio Web UI and API access URLs |
| `ujust audio boot on` / `off` | Opt-in/out of automatic boot startup via Quadlet drop-in |
| `ujust audio remote on` / `off` | Expose or unpublish VoiceStudio over Tailnet with TLS (`:61386`) |


