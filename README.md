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

# Project N.O.M.A.D. (Offline Knowledge, AI & Maps)

[Project N.O.M.A.D.](https://www.projectnomad.us) (*Node for Offline Media, Archives, and Data*) is an offline-first knowledge server: Wikipedia and other ZIM archives via Kiwix, Khan Academy via Kolibri, offline maps, notes, and an AI assistant with RAG over your own documents. Upstream ships it as a Docker Compose stack for Debian; this image runs it as **rootless Podman Quadlet units**, and the differences below are deliberate.

## What runs, and where

| Unit | Container | Host port | Purpose |
| :--- | :--- | :--- | :--- |
| `nomad-admin.service` | `nomad_admin` | `61380` | Command Center (dashboard + API) |
| `nomad-mysql.service` | `nomad_mysql` | — | Application database |
| `nomad-redis.service` | `nomad_redis` | — | Job queue |
| `nomad-llama.service` | `nomad_llama_gpu` | `61383` | Optional: llama-swap + llama.cpp CUDA, OpenAI-compatible with structured `tool_calls` (see *nomad-llama* below) |

Units live in `/etc/containers/systemd/users/` and a systemd generator turns each `.container` into a `.service`. They are under `/etc` rather than `/usr` because **rootless Quadlet has no `/usr` search path** (`man podman-systemd.unit`); running them rootful to get `/usr/share/containers/systemd/` would forfeit the security property described under *Container socket access*.

All ports sit in this layer's reserved DX range **`61300-61399`** so nothing here squats a port a project's own dev server would want. Upstream defaults — `8080` for the Command Center and for llama-swap — are changed for that reason.

## nomad-llama — optional llama.cpp CUDA endpoint (bring your own models)

Ollama's `/v1` endpoint does not return structured `tool_calls`, which coding agents and MCP clients need. `nomad-llama` runs [llama-swap](https://github.com/mostlygeek/llama-swap) in front of llama.cpp's server, **CUDA build, in one container** (`ghcr.io/mostlygeek/llama-swap:unified-cuda13-NNN`, pinned by digest; the legacy `vNNN-cuda-bNNNNN` tags are rebuilt in place and their old digests disappear), so any OpenAI-compatible tool can point at it and models are loaded on demand. It is opt-in like the rest of the stack: `ujust llama up`.

Why not the distro's llama.cpp: the Homebrew build is Vulkan. Measured on the RTX 3060 Laptop, CUDA is +15% decode with the KV cache on the GPU, +40-50% with the KV cache in system RAM, and on MoE models with experts offloaded to the CPU Vulkan was 23 vs 31 tok/s and ran out of VRAM at 32k context.

**Plug interface** — the only things a user (or a dotfiles layer) has to provide:

| What | Where on the host | Inside the container |
| :--- | :--- | :--- |
| llama-swap config | `~/.config/llama-swap/config.yaml` (seeded from `/usr/share/nomad-llama/config.example.yaml`) | `/app/config.yaml` (ro, reloaded on in-place edits) |
| Weights catalog | `~/.config/llama-swap/catalog.json` (or `$LLAMA_MODELS_CATALOG`; example in `/usr/share/nomad-llama/`) | — (host tool `llama-models-fetch`) |
| GGUF weights | `/var/srv/nomad/gguf/<repo>/<file>` | `/models/gguf/<repo>/<file>` (ro) |
| Server binary | — | `/app/llama-server` (linked by the entrypoint to the image's `/usr/local/bin/llama-server`) |
| Endpoint | `http://127.0.0.1:61383/v1` | stack network: `http://llama:8080/v1` |

The default config serves a chat model on the GPU and `nomic-embed-text:v1.5` on the CPU (persistent group, never evicted by a model swap), so one endpoint covers agents, Vane and the Command Center's RAG. Vane is pre-wired with an OpenAI provider pointing at `http://llama:8080/v1`; `ujust vane-llama-sync` registers the served models in it (Vane does not discover models from a custom base URL). `ai-vram-purge` (GameMode) stops `nomad-llama` together with Ollama.

## The AI assistant is not a Supply Depot app, and that is not an oversight

The Command Center can install Ollama itself. On this image that path silently produces a **CPU-only** assistant, and the reason is worth knowing before you click it.

NOMAD detects an NVIDIA GPU by looking for an `nvidia` key in the container engine's runtime map, then creates the container with Docker's `DeviceRequests` API. Podman's docker-compatible API accepts that payload and discards it — measured on this host:

```
POST /v1.41/containers/create  HostConfig.DeviceRequests[{Driver:nvidia,Count:-1}]
  -> 201 Created, Warnings: []
  -> container logs: NO_NVIDIA_DEVICES
```

Docker, given the identical payload on the same host, injects the devices. Nothing errors and nothing warns; the UI reports *"NVIDIA container runtime detected"* either way. The only podman-side workaround that worked was a global device default in `containers.conf`, which hands a GPU to **every** container the engine starts — MySQL and Redis included.

So GPU inference runs as its own unit with a real CDI device, and NOMAD is pointed at it as an external endpoint. That path is supported upstream: `OllamaService` checks the `ai.remoteOllamaUrl` setting first and only falls back to the Supply Depot container when it is unset.

**The endpoint does not have to be Ollama.** Despite the name, `OllamaService` (`admin/app/services/ollama_service.ts` in the pinned image) talks to any OpenAI-compatible server:

| Command Center feature | How it reaches the backend | Against `nomad-llama` |
| :--- | :--- | :--- |
| Chat | always the OpenAI client at `<url>/v1` | works |
| Model list | `/api/tags`, falls back to `/v1/models` | works (fallback) |
| RAG embeddings | `/api/embed`, falls back to `/v1/embeddings`, model name fixed to `nomic-embed-text:v1.5` | works — the default `nomad-llama` config serves that name, vectors identical to Ollama's (cosine ≥ 0.99999), so an existing index stays valid |
| "Download model" | `/api/pull` | disabled by NOMAD itself with a notice; weights come from `ujust llama models-fetch` |
| GPU/thinking probes | `/api/ps`, `/api/show` | degrade to "no" without errors |

**Wiring it up, once:** `ujust llama up` (and `ujust llama models-fetch` for the weights), then in the Command Center go to **Settings → AI** and set the remote base URL to:

```
http://llama:8080
```

That is the container-network alias, not a host port, and **without** `/v1` — NOMAD appends it. The embedding model runs on the CPU in a persistent llama-swap group, so RAG indexing never competes with the chat model for VRAM.

### The Supply Depot will say "AI Assistant — Stopped". Leave it stopped.

That entry tracks the Ollama the Command Center manages itself, and it is genuinely not
running — deliberately. Your backend, nomad-llama, runs beside it,
outside NOMAD's registry, which is the only way it gets the GPU. The chat view is where the truth shows: it reports **Remote Connected**.

**Do not press Start on that card.** It would create an Ollama instance, CPU-only for the reason
above, listening on its own port and holding its own copy of the weights, competing for the
same 6 GB of VRAM the moment anything loads a model. Nothing warns you — both would appear to
work, one just answers slowly. The same applies to installing "AI Assistant" from the catalog.

This is the price of the arrangement, and it was accepted knowingly: NOMAD cannot show a
container it does not manage, and it cannot manage this one without taking the GPU away.

**The container is called `nomad_llama_gpu`, and the suffix is load-bearing.** `admin/constants/service_names.ts` reserves names such as `nomad_ollama` for the instances the Command Center manages itself, and the Command Center holds the container socket — so anything wearing one of its service names is a container it may stop, remove or recreate at will. This was learned the hard way: the first GPU unit of this image was named `nomad_ollama`, which handed it straight back to the orchestrator this arrangement exists to keep it away from — it answered the admin's probes and disappeared in the same second, leaving no stop reason in its own journal. The network alias (`llama`) is what the UI is configured with, so it stays stable; only the container name has to stay outside NOMAD's namespace.

Qdrant, which backs RAG search, is not in the management stack either — it is provisioned on demand as a Supply Depot app when you first use the knowledge base. It needs no GPU, so it is unaffected by the above.

## Storage layout

```
/var/srv/nomad/storage    ZIMs, maps, notes, uploads   (the Command Center's /app/storage)
/var/srv/nomad/mysql      database
/var/srv/nomad/redis      queue persistence
/var/srv/nomad/gguf       GGUF weights for nomad-llama (llama-models-fetch)
```

They are **siblings, not nested**. The Command Center resolves the host path behind its own `/app/storage` mount and rewrites every child app's bind to live underneath it, so a database inside `storage/` would be counted as offline content by the disk-usage view and the content browser — and be reachable by a content reset.

GGUF pruning is **catalog-driven**, not "not in the config". `ujust svc prune --gguf` only removes weights whose `status` is `retired` in `~/.config/llama-swap/catalog.json`; `candidate`, `promoted` and anything absent from the catalog are preserved and reported separately. The MTP graft donors and rollback copies are legitimately unreferenced by `config.yaml`, so "unreferenced" was never the same thing as "has no slot".

### Disk swap on a multi-device btrfs (measured, not assumed)

zram is a **speed** tier (compressed, priority 100), not capacity: when the incompressible set fills it, the next allocation is an OOM kill. A swapfile is the obvious overflow tier, and on this filesystem it **does work** — but only if every extent lands on **one device**. The btrfs docs are explicit:

> filesystem - must be only single device … It is possible to create swapfile on multi-device filesystem as long as the extents are on one device but this cannot be affected by user and depends on free space fragmentation and available unused space for new chunks.

`/var` here spans two devices (`nvme0n1p6` 1.33 TiB + `nvme0n1p2` 500 GiB), so the allocator is free to spread the file. The first 16 GiB attempt did exactly that:

```
BTRFS warning (device nvme0n1p6): swapfile must be on one device
swapon: /var/swap/swapfile: swapon failed: Argumento inválido
```

`btrfs inspect-internal map-swapfile` names the cause (`ERROR: file stored on multiple devices`); the kernel's `btrfs_swap_activate` compares the device of every extent map. Measured on 2026-12-13, creating → verifying → deleting and retrying:

| size | attempts | result |
| --- | --- | --- |
| 16 GiB | 8 | extents on both devices |
| 12 GiB | 8 | extents on both devices |
| **8 GiB** | **6** | single-device, `swapon` OK |
| 4 GiB | 3 | single-device, `swapon` OK |

So the image ships `dx-swapfile-create` (`/usr/libexec/dx-swapfile-create`): it creates **16G → 8G → 4G → 2G**, verifies each with `map-swapfile`, and retries; on a single-device filesystem the first 16 GiB attempt always wins. It runs only when the file is absent or invalid, so a normal boot costs one `map-swapfile` call. `var-swap-swapfile.swap` (`Priority=10`) then activates it through `swap.target`; a missing file means "no single-device allocation fit" and the unit is skipped instead of failed.

Known costs: balance and scrub **skip block groups that contain swapfile extents** (the docs call this amplified impact, "especially discouraged for root filesystem"), and the subvolume holding an active swapfile cannot be snapshotted. Verified live with 8 GiB active behind zram (70 GiB total swap).

Three properties are applied declaratively at boot, none of which `tmpfiles.d` can express, so they live in `bazzite-dx-groups`:

- **`chattr +C` (btrfs nodatacow)** on the database directories. MySQL and Redis do random writes inside large files, the pathological case for copy-on-write. This only works while the directory is **empty** — `+C` is inherited by new files and does nothing to existing ones — so it is set before first start or not at all. If you ever see the warning about a directory already having contents, the window has closed and the fix is recreating that store.
- **SELinux `container_file_t`** on the whole tree. An unlabelled bind is denied outright to a container. This cannot be solved with `:z` on our own volumes alone, because the Command Center generates binds for the apps it spawns and those carry no `:z`; labelling the root covers all of them.
- **`CACHEDIR.TAG`** in `storage/`, honoured by restic, borg, tar, duplicity and `rsync --exclude-caches`. ZIM archives and model weights are re-downloadable, so they are excluded from backups by convention rather than by an exclude list you would have to maintain.

### Rootless means the files are not yours, exactly

Containers write as *subordinate* UIDs: a file created by MySQL as uid 999 inside the container lands as uid 524287+ on the host. Your own account cannot read, `chown`, or even `rm` it. This is how user namespaces work, not a misconfiguration — and it is why deleting an old ZIM with `rm -rf` fails with *Permission denied*.

Use **`ujust nomad-shell`**, which drops you into `podman unshare bash`. Inside that namespace the files are owned by root and behave normally.

## Container socket access — an explicit security decision

`nomad_admin` mounts the podman socket and runs with **SELinux confinement disabled** (`SecurityLabelDisable=true`). Without it the bind is denied outright and the Command Center is an empty dashboard — orchestrating Supply Depot apps *is* what it does.

This is acceptable here specifically because the stack is **rootless**. The socket is the user's own `podman`, so a container that reaches it gains what the user already has rather than root on the machine. Under rootful Docker the same configuration would be handing out host root, and this layer would not ship it. That difference is the main reason the engine choice went to podman despite upstream testing only Docker.

MySQL and Redis are **not** exempted — they touch storage only, and the SELinux label above covers them.

A tighter alternative exists and was not taken: a custom SELinux module permitting `container_t` → `container_var_run_t:sock_file`, which would keep the rest of the confinement. Worth revisiting if this surface grows.

## Nothing starts at boot, and `enable` is the wrong verb here

Lingering is enabled for the desktop user on this image (`loginctl show-user $USER -p Linger` → `yes`). That changes what enabling a *user* unit means: without lingering an enabled unit starts at login, **with** lingering it starts at **boot**, with no login at all, and survives logout.

So `ujust nomad up` uses `systemctl --user start`, never `enable`. The stack runs until you stop it or reboot. This is a gaming machine as well as a workstation, and a permanently-resident MySQL, Redis, Node server and 6 GB inference engine is exactly the background cost that policy exists to prevent.

If you genuinely want NOMAD always-on, `systemctl --user enable nomad-admin.service` is yours to run deliberately.

## Secrets

`APP_KEY`, `MYSQL_ROOT_PASSWORD` and the database password are generated on first `nomad-up` into `/var/srv/nomad/.env` (mode `0600`) and **never overwritten**, so they survive image rebases. That matters more than it looks: MySQL only reads its credentials when initialising an empty data directory, so regenerating them later would leave the database on the old ones with *"Access denied"* as the only symptom.

`URL` starts at `http://localhost:61380` and is rewritten automatically by `ujust nomad remote on` — AdonisJS builds absolute links and CORS from it, and a stale value produces localhost URLs in a browser that arrived over the tailnet, which looks like an application bug.

## Image pinning

Digests are pinned **inline in the Quadlet units** and bumped by Renovate. There is no template and no render step: the file that ships is the file that is pinned. `ujust svc prefetch` pulls missing pinned images for offline use, and `ujust nomad update` pulls and restarts NOMAD — a version bump arrives through a rebase, not through that command.

Every tracked image has `sourceUrl` and `changelogUrl` set per package in `.github/renovate.json5`, so each PR row links to the project and to its release notes. Inline release notes are only embedded when the update carries a new version, which a `:latest@sha256:` digest bump never does — the tag is unchanged, so Renovate has no version to look up. Digest PRs therefore carry links (and an explicit note saying so) rather than an empty changelog section.

Where upstream publishes a version tag that maps 1:1 to a GitHub release tag, the Quadlet is pinned to that version instead of `:latest` (currently MediaMTX `1.22.1`, Trawl `2.0.0`, Project NOMAD `1.35.3`): a tag bump becomes a real version update and Renovate can embed the release notes. The tag must match the release (`v1.22.1` ↔ `1.22.1`), and the variant must be the same one the floating tag served — that is why images whose only versioned tags carry a suffix (`slim-`, `release-`, `-alpine`) or whose release cadence is per-commit (`nightly`, date tags) stay on their floating tag with a changelog link.

## `ujust` commands

| Command | Action |
| :--- | :--- |
| `ujust svc [status\|up\|down\|restart\|logs\|remote\|boot\|prefetch\|offline\|prune]` | Unified data-driven controller for all Quadlets (interactive `ugum` menu when called with no args; `ujust svc down gpu` frees 100% of VRAM) |
| `ujust nomad [status\|up\|down\|update\|shell\|remote\|loopback-apps\|firewall-on\|firewall-off]` | Manage the Project NOMAD stack |
| `ujust llama [status\|up\|down\|restart\|unload\|models-fetch\|fit\|which\|advisor]` | Manage `nomad-llama` (CUDA OpenAI API `:61383`) and GGUF weights |
| `ujust visual [status\|up\|down\|remote\|sync\|update\|pull-models\|animate\|purge]` | Manage AI Studio Visual (ComfyUI `:61384`) |
| `ujust audio [status\|up\|down\|remote\|portal\|purge\|pull-models]` | Manage AI Studio Audio (VoiceStudio `:61386`) |
| `ujust mesh [status\|up\|down\|remote\|canary\|recoll-index\|vane-llama-sync\|cdp-matrix]` | Manage Agent Mesh (SearXNG, Vane, Recoll, Tor, I2P, Trawl, Lightpanda) |

## What the firewall does and does not do here

`tailscale0` sits in firewalld's `trusted` zone, which accepts everything. That makes the firewall recipes above a LAN-only control — and it means **anything published on `0.0.0.0` is reachable by every device on your tailnet**, with no `tailscale serve` and no firewall rule.

This is not hypothetical. While the stack was briefly published on all interfaces, the log viewer and the model endpoint answered unauthenticated on the tailnet.

So the containers publish on `127.0.0.1` instead, and `ujust nomad remote on` is the one deliberate way out — which also gets you real TLS rather than plain HTTP. It is the same shape code-server and Cockpit already use. Nothing internal is affected: the Command Center talks to its apps over the container network, not through host ports.

**Supply Depot apps too.** The containers the Command Center spawns are not quadlets: they come from its seeder, which declares a host port with no `HostIp` for every app (`6333` for Qdrant, `8480` for Vaultwarden, `8410` for Filebrowser, …) — i.e. `0.0.0.0`. Measured: Qdrant, installed on demand by the knowledge base, answered unauthenticated on the tailscale IP. NOMAD itself never needs those host ports (it reaches its apps as `http://<service_name>:<port>` on the stack network), so `nomad-admin` runs `/usr/libexec/project-nomad-loopback-apps` after every start: the seeder rewrites the configs on each boot, and the hook re-applies `HostIp=127.0.0.1` before any install can happen, without marking the apps user-modified (upstream config changes still land). Containers created before that keep their old bind until `ujust nomad-loopback-apps` recreates them through NOMAD's own force-reinstall (data in `/var/srv/nomad/storage` is kept).

If you want to share NOMAD with specific machines rather than your whole tailnet, that is a Tailscale ACL decision. firewalld cannot express it.

---

# 🎨 Visual Studio (ComfyUI, FLUX.1 & LTX-Video)

The **Visual Studio** runs [ComfyUI](https://github.com/comfyanonymous/ComfyUI) with rootless GPU acceleration inside the shared `project-nomad_default.network` on port `61384`.

- **CyberRealistic V9 & SD 1.5**: Photorealistic 8K UHD avatars generated in sub-10s with DDR5 pinned cache.
- **LivePortrait Neural Animation**: 3D mesh deformation and lip synchronization driven by audio or reference video at ~9.7 FPS on RTX 3060.
- **Persistent SSD Environment**: All Python toolkits and custom nodes are preserved in `/var/srv/visual/site-packages-py313` on SSD, enabling sub-2s startup with **zero runtime pip installs at boot**.

### `ujust` commands (AI Studio Visual)

| Command | Action |
| :--- | :--- |
| `ujust visual up` / `down` / `status` | Start, stop (frees 6 GB VRAM) or inspect ComfyUI (`http://127.0.0.1:61384`) |
| `ujust visual purge` | Instant VRAM purge (unload GPU models without stopping container) |
| `ujust visual animate <img_8k> <audio_wav>` | Animate any portrait with speech and LivePortrait neural lip sync |
| `ujust visual boot on` / `off` | Opt-in/out of automatic boot startup via Quadlet drop-in |
| `ujust visual sync` / `install <pkg>` | Sync declarative `requirements.txt` (plus optional `/var/srv/visual/requirements.local.txt`) or install a package into `/var/srv/visual/site-packages-py313` using `PIP_USER=true` |
| `ujust visual container-shell` | Open interactive bash terminal inside the running container |
| `ujust visual remote on` / `off` | Expose or unpublish ComfyUI over Tailnet with TLS (`https://…:61384`) |

### User / Project Extension Points (without modifying the OS image)

- **Extra Python packages:** `/var/srv/visual/requirements.local.txt` (optional; automatically included by `ujust visual sync`, constrained by `/etc/aistudio-visual-constraints.txt` via `PIP_CONSTRAINT`/`UV_CONSTRAINT`).
- **Extra volumes, env vars, or `CLI_ARGS`:** user Quadlet drop-ins in `~/.config/containers/systemd/aistudio-visual.container.d/*.conf`.
- **Container pre-start hook:** `/var/srv/visual/user-scripts/pre-start.sh` (sourced before ComfyUI starts).
- **External `custom_nodes` & models:** ComfyUI's native `extra_model_paths.yaml` (or `--extra-model-paths-config` via a Quadlet drop-in).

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


