# AI Studio Audio — unit contract and operations

Reference for `files/system/etc/containers/systemd/users/aistudio-audio.container`, the
VoiceStudio (OmniVoice) Quadlet. It states what the image guarantees, what belongs to a
deployment's drop-ins, and the measured behaviour behind each claim. Host-wide policy — Atomic
State Policy, Boot Impact Policy, the `61300-61399` convention — lives in `AGENTS.md` and is
linked, not repeated here.

## What the image ships

| Aspect | Value |
| :--- | :--- |
| Unit | `aistudio-audio.container` → `aistudio-audio.service`, rootless Quadlet (user) |
| Port | `127.0.0.1:61386` → container `3900` |
| Network | `project-nomad_default`, aliases `aistudio-audio`, `audio`, `voicestudio`, `tts`, `voice`, `whisper` |
| GPU | `AddDevice=nvidia.com/gpu=all` (CDI) |
| Data | `/var/srv/audio/data` → `/app/omnivoice_data` |
| Deliverables | `%h/Music/AI_Studio` → `/app/omnivoice_data/output` |
| Boot | no `[Install]`; `ujust audio up` starts it, and only then |
| Analytics | `OMNIVOICE_ANALYTICS_DISABLED=1` |

The image reference is an exact version tag **plus** digest. That combination makes `ujust audio
up` offline-safe once the image is cached (the tag is never re-resolved), and it makes an upstream
release a deliberate one-line edit instead of a moving target. `Renovate` tracks the digest, so a
bump arrives as a pull request that someone reads, not as a silent merge.

## What belongs to the deployment

Anything personal — an API key, the tailnet origin, extra paths — is a **user drop-in** under
`~/.config/containers/systemd/aistudio-audio.container.d/`. Keeping the image unit generic is not
tidiness: a rebase never carries a secret, and a leaked key in a public image cannot be revoked by
editing a git history.

Two drop-ins exist on a deployment that uses the service over the tailnet:

| Drop-in | Sets | Why it is not in the image |
| :--- | :--- | :--- |
| `10-admin-key.conf` (mode `0600`) | `OMNIVOICE_API_KEY` | a secret cannot ship in a public image |
| `20-*-origin.conf` | `OMNIVOICE_ALLOWED_ORIGINS` | it names one deployment's tailnet FQDN |

Both are `[Container]` drop-ins, so the value lands in the generated `podman run` and is fixed at
start: adding or removing one requires `systemctl --user restart aistudio-audio.service`, not a
rebase.

## Exposure

The unit publishes on loopback only and is reachable over the tailnet through `tailscale serve`
(`ujust audio remote on`), which also gives it real TLS. `scripts/check-quadlet-ports.py` — run by
`just check` — parses the full `PublishPort=` syntax and fails any publish that is not
`127.0.0.1`, as well as anything landing in `61400-61499`, which belongs to the owner's projects.
`Network=host` units are reported for manual review instead; this unit is not one of them.

The container network aliases exist for in-stack callers (the Command Center and anything on
`project-nomad_default`) that should reach `http://audio:3900` without touching the host port.

## Auth model

Two independent layers, both configuration rather than code. The unit ships neither, so the base
deployment trusts its callers and the tailnet ACL is the boundary.

**Bearer** (`OMNIVOICE_API_KEY`) decides who may call the API. Measured against the running unit:

| Request | No credential | Wrong Bearer | Valid Bearer |
| :--- | :---: | :---: | :---: |
| `GET /health` | 200 | — | 200 |
| `GET /` (UI shell) | 200 | — | 200 |
| `GET /v1/models` | 401 | 401 | 200 |
| `GET /docs`, `GET /openapi.json` | 401 | — | 200 |
| `POST /model/unload/<engine>` (admin) | 401 | — | 200 |
| `POST /v1/audio/speech` | 401 | — | 400 (empty body) |

`DELETE /api/auth/session` answers 204 without any credential — it only clears the caller's own
session, which is how a UI signs out with an expired cookie. Gating is per route, so "the API
requires a key" is true of the data and model surfaces, not of the sign-out path.

**Origin allow-list** (`OMNIVOICE_ALLOWED_ORIGINS`) decides which browser page may make mutating
calls. It is a CSRF guard, evaluated only when a request carries an `Origin` header, which is why
`curl` and SDKs never see it:

| Request | Origin not allow-listed | Origin allow-listed |
| :--- | :---: | :---: |
| `POST /api/auth/session` (browser session exchange) | 403 | passes the origin check, then normal validation |
| `POST /v1/audio/speech` + valid Bearer | 403 | 400 (empty body) |
| `GET /v1/models` + valid Bearer | 200 | 200 |

Reads are not origin-gated; writes are. Without the drop-in, a browser reaching the API through
`tailscale serve` gets 403 on the session exchange — which reads like "wrong key" and is not.

Two operational consequences follow, and both have cost time:

- With a key set, `ujust audio portal` prints `/docs`, which answers 401 until the credential is
  supplied. The UI shell itself loads (200) and asks for the key in its own field.
- A remote admin session needs **both** drop-ins. The key alone authenticates the API but leaves
  the browser's session exchange outside the allow-list.

## Verification

```bash
curl -s http://127.0.0.1:61386/health
podman ps --filter name=aistudio_audio --format '{{.Image}} {{.Status}}'
grep -E '^(Image|HostName)=' /etc/containers/systemd/users/aistudio-audio.container
```

`/health` answers before the engine is ready: for the first tens of seconds it reports
`device: unknown` and `engine: null`. That is lazy initialisation, not a CUDA failure — a second
read after warm-up reports `cuda (…)` and the engine name. The first read has already been
reported as a fault once; check twice before believing it.

`HostName=aistudio-audio` is a base-unit invariant, not a deployment preference: the secret store
derives its key from `<hostname>::<user>` when `/etc/machine-id` is empty, so a hostname that
changes with the container invalidates saved tokens.

Two traps that make verification lie:

- The `/etc` copy of the unit changes **only on rebase**, and a drop-in outranks it forever. To
  know whether a base-unit change landed, read the file — `systemctl --user cat` merges both and
  cannot tell them apart.
- Same-day builds can carry the same `Version:` label. Compare
  `container-image-reference-digest` from `rpm-ostree status --json`, never the version string.

## Data and deliverables

The data volume holds models, caches, the personas database and `site-packages`, so a container
recreate — including a version bump — keeps cloned voices and saved personas. Deliverables are
mounted separately at `${XDG_MUSIC_DIR:-$HOME/Music}/AI_Studio`, following the XDG contract the
rest of the studio uses; the image never writes into `$HOME` by another path.

GPU memory is held while a model is loaded. After the idle timeout the engine moves to system RAM —
measured: `/model/loaded` reports `device: cpu`, `vram_mb: 0`, and the container process keeps
~150 MiB of the card (533 MiB total including the desktop) where a warm engine held ~2.4 GiB. So
"idle" and "stopped" are different states: `ujust audio down` is what returns the whole card, and
the next request reclaims the VRAM on its own.

## Measured baseline and rollback

A pin is not accepted because the tag exists. TTS quality is measured against a fixed corpus before
a bump counts as validated, and the same protocol is used for both sides of a comparison: one voice
(`2f8d1c7e`), seed `42`, 12 pt-BR cases, Whisper large-v3-turbo plus Parakeet TDT v3 on CPU for WER,
CAM++ for speaker similarity.

| Pin | WER | SIM | RTF | peak VRAM |
| :--- | :--- | :--- | :--- | :--- |
| `0.6.0` (current) | 0.0152 | 0.8163 | 1.082 | 2889 MiB |
| `0.5.9` (rollback) | 0.0152 | 0.8163 | see caveat | 2589 MiB |

WER and SIM matched case by case, including the `sad` outlier at 0.5951, so the bump changed
neither transcription nor speaker identity. The RTF and VRAM columns are **not** a clean comparison:
`0.6.0` is the first pin where engine offload is a knob rather than a constant, one alignment metric
tracked upstream is absent from it, and peak VRAM moves with the offload setting alone. Compare a
future bump against the row for the pin it replaces, and re-measure rather than subtract.

Rollback is one line, and it does not depend on the tag still meaning what it meant:

```text
ghcr.io/voicestudio-labs/voicestudio:0.5.9@sha256:9482dc2487f6f735dff686b3a96b8c4e51cfdd2ea581aa694638239c9b4edebc
```

That reference resolves in the registry, and `podman image exists` tells you whether the local cache
can serve a rollback without network — check it rather than assuming, since a prune removes the
cache and not the digest. The registry behind the pin is a mirror of the upstream project: when a
mirror disappears, the digest is the only part that survives, which is why the pin carries it.

One trap belongs here rather than in the client that hit it: **a headroom guard that demands free
VRAM before every TTS call refuses work while the engine is already resident.** On a 6 GiB card two
long generations back to back leave ~2.9 GiB free; a client holding a ~3 GiB floor aborts the second
and reports a loaded LLM that is not there. `/model/loaded` is the probe — a warm engine has no
headroom to restore, so the check must treat "already resident" as satisfied instead of testing the
free pool unconditionally.
