# Third-party artifacts and kmod signing

Rule: the public image carries **only code and metadata**. Binaries under a
restrictive licence are generated locally, from a pinned manifest, with SHA-256
verification. This is an engineering policy, not legal advice.

## What goes where

| Artifact | Licence | Public image | Local only |
| --- | --- | --- | --- |
| `gpu_unlock.ko` (Zagitta/gpu-unlock, built and signed in CI) | GPL-2.0 | yes, via `build.yml` -> `kmod-sign.yml` -> `build_files/70-gpu-unlock.sh` (after the proof below) | n/a |
| NVIDIA firmware (`gsp_ga10x.bin`, booter, derived V67 image) | NVIDIA Driver License Agreement | never | generated from the pinned package (`firmware/artifacts-*.json` upstream) |
| `kmod.der` (public certificate) | n/a | yes, `files/system/etc/pki/silver-goggles/` | n/a |
| signing private key | secret | never | CI secret + encrypted offline backup |

Firmware provenance and the open licence question are in the upstream
`firmware/NOTICE.md`. Redistribution of the NVIDIA binaries is **not** claimed
and not done here.

## Signing key custody

- CI secret `KMOD_SIGNING_KEY` lives in the GitHub environment `kmod-signing`
  (deployment branch policy `main` only; no required reviewers, so automated buys run
  unattended). Only `kmod-sign.yml` reads it.
- `scripts/sign-kmod.sh` fails closed: empty secret, key not matching
  `kmod.der`, unsigned output, or an already-signed input are all errors. There is no
  unsigned fallback.
- Fork and PR runs have no access to the environment secret, so no module is signed.
- Offline backup: `~/mok.key.gpg` (symmetric AES256). Verify it by decrypting
  and comparing the public-key SHA-256 with `kmod.der`. Keep a second copy
  off the machine.

## Failure paths

| Situation | Action |
| --- | --- |
| Secret missing or empty | `sign-kmod.sh` exits 1; set it with `gh secret set KMOD_SIGNING_KEY -R <repo> --env kmod-signing < key.pem` |
| Key does not match `kmod.der` | exits 1 with both fingerprints; fix the secret, not the cert |
| `kernel-devel` for the base kernel unavailable | workflow fails at "Resolve kernel"; wait for the base to publish or pin an older base |
| Base kernel bumped | `kmod-sign.yml` builds against the pinned base digest on every image build, so the module follows the kernel. If the build or sign job fails, `build_files/70-gpu-unlock.sh` skips with a warning and the image ships **without** the unlock (`ujust gpu-unlock setup` then refuses) |
| Job runs on a PR / merge queue | the sign job is skipped (`github.ref` is not main); image builds without the unlock |
| Key leaked or lost | generate a new pair, commit the new `kmod.der`, `ujust enroll-silver-goggles-key` on each host, `mokutil --delete` the old one, rotate the secret |
| Annual hygiene | rotate the key and re-enrol |

## Updating the pinned source

The pin lives in `.github/gpu-unlock.env` and is read by both kmod workflows;
`just check` fails if a workflow hardcodes the ref again.
`scripts/verify-gpu-unlock-source.sh` refuses a ref whose source no longer
carries every ID in `GPU_UNLOCK_DEVICES`, and Renovate proposes bumps as pull
requests (never automerged). The upstream regression that keeps the pin at
1.0.0, the guard evidence and the bump checklist are in
[`GPU-UNLOCK.md`](./GPU-UNLOCK.md).

## Host delivery

`rpm-ostree initramfs-etc --track=/etc/gpu-unlock` plus the kargs
`firmware_class.path` and `gpu_unlock.targets`. This is the lightweight path
documented by `man rpm-ostree` (no dracut regeneration), and it is what keeps
the NVIDIA firmware out of the public image. It does **not** survive a switch to
bootc: the mechanism, the origin evidence and the exit path are in
[`GPU-UNLOCK.md`](./GPU-UNLOCK.md#rota-bootc-quando-o-gerenciador-mudar).

## Status & Proven Findings

The complete build, signing, staging, and host integration pipeline has been proven:

1. **Runner Containerization (`kmod-sign.yml`)**:
   - GitHub Actions' native `container:` keyword failed with `max depth exceeded` because Docker daemon's `overlay2` storage driver enforces a hard limit of 128 layers, and `bazzite-nvidia` contains exactly 128 layers.
   - Solved by running directly on `ubuntu-latest` with `hastd/free-disk-space` (~30 GB reclaimed) and executing the compilation and signing inside `podman run` (which uses Linux kernel overlayfs without Docker's 128-layer limitation).
   - Reusable workflow calls require `secrets: inherit` in `build.yml` for environment-scoped secrets (`KMOD_SIGNING_KEY`) to be accessible inside `kmod-sign.yml`.
   - The `kmod-signing` environment is restricted to `main` with no required reviewers to enable unattended automated builds.

2. **Image Module & Staging (`build_files/70-gpu-unlock.sh`)**:
   - `actions/download-artifact` downloads `gpu-unlock-kmod` into `files/system/usr/share/silver-goggles/kmod-staging`.
   - `build_files/70-gpu-unlock.sh` verifies matching `vermagic` and the PKCS#7 trailer, places `gpu_unlock.ko` into `/usr/lib/modules/<kver>/extra/`, executes `depmod -a`, and writes `05-gpu-unlock.conf` (force-loading before `nvidia.ko`).
   - Image ships pre-built and signed; `sig_enforce=Y` accepts the module without warnings.

3. **Host Firmware Delivery & `initramfs-etc`**:
   - `rpm-ostree initramfs-etc --track=/etc/gpu-unlock` injects the SHA-256 verified firmware directory into the pre-baked initramfs as an overlay.
   - **Crucial ostree finding**: `initramfs-etc` is incompatible with client-side initramfs regeneration (`Initramfs: regenerate`). Client regeneration must be disabled (`rpm-ostree initramfs --disable`), which returns the host to the pre-baked image initramfs and enables `/etc/gpu-unlock` overlay tracking.
   - Combined with kargs `firmware_class.path=/etc/gpu-unlock/fw` and `gpu_unlock.targets=0000:01:00.0`.
   - Managed via `ujust gpu-unlock setup`, `ujust gpu-unlock status`, and `ujust gpu-unlock remove`.
