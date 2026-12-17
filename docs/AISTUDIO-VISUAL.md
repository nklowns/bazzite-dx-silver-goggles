# AI Studio Visual — unit contract and operations

Reference for `files/system/etc/containers/systemd/users/aistudio-visual.container`, the
ComfyUI Quadlet. It states what the image guarantees, what belongs to a deployment's drop-ins,
and how to validate an image update. Host-wide policy — Atomic State Policy, Boot Impact Policy,
the `61300-61399` port convention — lives in `AGENTS.md` and is linked, not repeated here.

## What the image ships

| Aspect | Value |
| :--- | :--- |
| Unit | `aistudio-visual.container` → `aistudio-visual.service`, rootless user Quadlet |
| Port | `127.0.0.1:61384` → container `8188` |
| Network | `dx_stack` (`dx-stack.network`), aliases `aistudio-visual`, `comfyui`, `visual` |
| GPU | `AddDevice=nvidia.com/gpu=all` (CDI) |
| Core | ComfyUI bundle at `/default-comfyui-bundle/ComfyUI` in the image |
| Runtime | Python 3.13, PyTorch/CUDA libraries and ComfyUI core shipped by the pinned image |
| Boot | no `[Install]`; `ujust visual up` starts it on demand |
| Exposure | loopback only; `ujust visual remote on` publishes through `tailscale serve` |

The image reference is an exact tag plus digest in `Image=`, tracked by Renovate. A bump is a
deliberate pull request that changes the image, not a moving runtime checkout.

## Image-owned core, persistent extensions

The image owns the ComfyUI code. The container entrypoint copies
`/default-comfyui-bundle/ComfyUI` to `/root/ComfyUI` at start and then serves it. The persistent
directory `/var/srv/visual/ComfyUI` is **not** mounted over `/root/ComfyUI`: it provides leaf data
and extension directories only. Mounting a persistent checkout over `/root/ComfyUI` would shadow
every image update and pin the runtime to old code; do not add that mount back in the image.

| Surface | Host path | Container path | Notes |
| :--- | :--- | :--- | :--- |
| Models | `/var/srv/visual/ComfyUI/models` | `/root/ComfyUI/models` | Persistent weights |
| Custom nodes | `/var/srv/visual/ComfyUI/custom_nodes` | `/root/ComfyUI/custom_nodes` | Persistent extension nodes |
| User state | `/var/srv/visual/ComfyUI/user` | `/root/ComfyUI/user` | Workflows, settings, databases |
| Input | `/var/srv/visual/ComfyUI/input` | `/root/ComfyUI/input` | Uploaded media |
| Output | `%h/Pictures/AI_Studio` | `/root/ComfyUI/output` | XDG deliverables |
| Scripts | `/var/srv/visual/user-scripts` | `/root/user-scripts` | Optional `pre-start.sh` is sourced by the image entrypoint |
| Extra Python | `/var/srv/visual/site-packages-py313` | `/root/.local/lib/python3.13/site-packages` | Extension layer only; on `PYTHONPATH` before image packages |
| Local sd.cpp | `/var/srv/visual/sdcpp` | `/root/sdcpp` | Read-only optional local build |
| Constraints | `/usr/share/bazzite-dx/aistudio-visual/constraints.txt` | `/etc/aistudio-visual-constraints.txt` | Extension package constraints only |

`files/system/usr/lib/tmpfiles.d/aistudio-visual.conf` creates the persistent tree and marks
`/var/srv/visual/ComfyUI` with Btrfs `+C` (nodatacow). The data paths survive image updates; the
ComfyUI code does not live there.

Because `site-packages-py313` sits on `PYTHONPATH`, a package installed there overrides the same
package in the image. Keep only extension dependencies there (custom nodes or local scripts).
Core-owned packages — ComfyUI itself, `comfy_*`, `torch*`, `numpy`, `triton`, NVIDIA/CUDA
packages — belong to the image and must not be pinned or installed into that layer.

## Deployment extension surface

Everything deployment-specific lives in a user drop-in under
`~/.config/containers/systemd/aistudio-visual.container.d/*.conf`, never by editing
`/etc/containers/systemd/users/aistudio-visual.container` directly. On an ostree host a local
`/etc` edit wins over every future image deployment; the image file should stay identical to the
shipped copy, and `ostree admin config-diff` should not show it as modified.

Typical drop-ins:

- mount extra model trees or custom-node directories;
- mount `extra_model_paths.yaml` at `/root/ComfyUI/extra_model_paths.yaml:ro` and pass
  `CLI_ARGS=... --extra-model-paths-config /root/ComfyUI/extra_model_paths.yaml`;
- set environment variables or extra `CLI_ARGS` for memory policy;
- enable opt-in autostart or remote exposure.

The image unit does not mount a default `extra_model_paths.yaml`; a host-side file at
`/var/srv/visual/ComfyUI/extra_model_paths.yaml` is not read unless a drop-in binds it into the
container.

Python extensions:

- `/var/srv/visual/requirements.local.txt` — optional project/extensions packages, read by
  `ujust visual sync`;
- `ujust visual install <pkg>` — installs one package into `site-packages-py313` and restarts the
  service when active;
- the OS `requirements.txt` is a small generic delta for extension packages; it must not pin
  image-owned core packages. `constraints.txt` constrains only extension packages.

## Recipes

`files/justfiles/70-aistudio-visual.just` routes lifecycle actions through
`/usr/libexec/dx-svc` and implements extension helpers:

| Action | Purpose |
| :--- | :--- |
| `status`, `up`, `down`, `restart`, `logs`, `prefetch` | Common lifecycle delegated to `dx-svc` |
| `remote <on\|off\|status>` | Tailnet exposure through `tailscale serve` |
| `boot <on\|off\|status>` | Opt-in autostart drop-in |
| `purge` | Restart the container to release GPU memory/model state |
| `sync` | Install the OS extension delta plus `requirements.local.txt` into `site-packages-py313` |
| `install <pkg>` | Install an extension package into `site-packages-py313` |
| `versions` | Show the pinned image, the running ComfyUI version from `/system_stats`, and extension packages |
| `pull-models` | Download the small starter model set into the persistent models tree |
| `build-sdcpp` | Build local `sd-cli` into `/var/srv/visual/sdcpp` |
| `animate` | Run the animation helper from `/root/user-scripts` |
| `shell`, `container-shell` | Rootless storage namespace or shell inside the running container |
| `audio-nodes` | Clone the optional audio custom nodes and install their Python dependencies |
| `fix-perms` | Restore ownership under `/var/srv/visual` |

There is no `update` or `pkg-sync` action: the ComfyUI core and its dependencies change only
with the pinned image. `ujust visual sync` is for the persistent extension layer, not for
upgrading the ComfyUI core.

## Preflight

`ExecStartPre=/usr/libexec/aistudio-visual-preflight` runs a short-lived container from the same
`Image=` before the service starts. It imports `comfy.utils`, `comfy.storage` and
`comfy.model_management` from `/default-comfyui-bundle/ComfyUI` — the bundle path that exists in
the image before the entrypoint copies it to `/root/ComfyUI`.

- Healthy start: one import check, exits 0, no pip activity.
- Missing extension package: installs the package into `site-packages-py313` (up to 3 attempts /
  30 s) and exits so the service starts.
- Image-owned packages (`torch*`, `functorch`, `numpy`, `triton`, exact `nvidia`/`cuda`) are
  never installed into the persistent layer; the preflight warns and hands off instead.
- Preflight validates imports against the image core; it does not patch or replace the core.

If the image layout changes and `/default-comfyui-bundle/ComfyUI` moves, update the preflight
workdir and `sys.path` with the image; targeting `/root/ComfyUI` fails before the entrypoint has
copied the bundle.

## Update model and validation gate

A ComfyUI update arrives as an image digest bump (Renovate PR → CI `just check` → signed image
publish → host `rpm-ostree` deployment → reboot). Persistent data and extension drop-ins remain;
the ComfyUI core in `/root/ComfyUI` is replaced on the next start.

Validation for an image bump:

1. CI and provenance: `just check`, signed publish; review the mapped upstream core release and
   dependency changes (`docs/UPSTREAM-PROVENANCE.md`).
2. Host deployment: confirm `rpm-ostree status` shows the new deployment; check `ostree admin
   config-diff` for unexpected `/etc` drift; confirm drop-ins remain as intended.
3. Core smoke on the new deployment: `ujust visual up`; verify the preflight fast path in
   `journalctl --user -u aistudio-visual.service`; check
   `curl -sf http://127.0.0.1:61384/system_stats` reports the expected `comfyui_version` and that
   every `comfy_package_versions` entry has `installed == required`, with no version warnings;
   run `ujust visual versions`.
4. Extension layer: run the deployment's own custom-node/workflow validation against live
   `/object_info`, smoke one image and one video workflow, confirm `site-packages-py313` holds no
   core-owned package shadowing the image, and verify local core patches/extensions are delivered
   through the drop-in/extension mechanism rather than by editing a host ComfyUI checkout.
5. Idempotence and cleanup: `ujust visual sync` produces no core pins; `POST /free` and/or
   `ujust visual down` after tests; check `nvidia-smi` and `systemctl --user --failed`.

Host-level checks after a reboot are separate from this unit: rootless Podman DNS/network
namespace state and any local `/etc` drift can affect container startup even when the visual
image is correct.

## Troubleshooting

| Symptom | Likely cause and check |
| :--- | :--- |
| `/system_stats` reports an older ComfyUI than the image bundle | A drop-in or legacy mount still covers `/root/ComfyUI`, or the host has not rebooted into the new deployment. Inspect `podman inspect aistudio_visual --format '{{json .Mounts}}'`, drop-ins and `rpm-ostree status`. |
| Preflight warns “workdir … does not exist” or skips validation | The preflight refers to `/root/ComfyUI` instead of the image bundle; use `/default-comfyui-bundle/ComfyUI` for `--workdir` and `sys.path`. |
| Python core package mismatch or `comfy_package_versions` warnings | A core-owned package is installed in `site-packages-py313` and shadows the image. Remove it from the extension layer; keep core versions image-owned. |
| Custom node fails to import | Check the preflight/service journal; add only the missing extension dependency to `requirements.local.txt` or the node requirements, never a core package pin. |
| Port `61384` closed / connection refused | On-demand unit is inactive. Run `ujust visual up` and `ujust visual status`; remote access additionally needs `ujust visual remote on`. |
| GPU out of memory or VRAM contention | Other GPU services or local models are resident. Check `nvidia-smi` and `ujust svc status`; stop/swap other GPU units or adjust `CLI_ARGS` in a drop-in. |
| Old ComfyUI source files remain under `/var/srv/visual/ComfyUI` | That directory is a data root, not the runtime source. Only the leaf subdirectories are mounted; host-side core patches there have no effect. Move customization to extensions/drop-ins and clean old source files when convenient, preserving the data subdirectories. |
