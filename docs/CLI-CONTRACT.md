# CLI contract (Silver Goggles image entrypoints)

Small, verifiable convention for scripts that users and agents invoke from the
image. It follows `sysexits(3)` and keeps `--help`/`--version` side-effect free.
Internal hooks, systemd/udev helpers and interactive `ujust` backends are listed
under "Outside the contract" below; they keep their own protocol.

## Exit codes

| code | name | meaning |
|---|---|---|
| 0 | EX_OK | ok / ready / help / version |
| 64 | EX_USAGE | unknown flag, missing value/argument, invalid subcommand |
| 65 | EX_DATAERR | verification failed or capped/inactive verdict |
| 66 | EX_NOINPUT | required catalog, lease, target or input not found |
| 69 | EX_UNAVAILABLE | host dependency/service missing, unsafe or blocked state |
| 70 | EX_SOFTWARE | internal or runtime command failure |
| 75 | EX_TEMPFAIL | temporary failure / lock timeout |
| 76 | EX_PROTOCOL | delegated protocol violation |
| 77 | EX_NOPERM | permission denied |
| 78 | EX_CONFIG | invalid configuration |

Passthrough wrappers (`g15-boost`) return the wrapped command's exit status
unchanged. Hooks and interactive pickers may use their provider/UI protocol
outside this table.

## Every in-contract entrypoint

- `-h`/`--help` prints usage on stdout and exits 0 without modifying host state,
  stopping services, reading a catalog, or starting a browser/container.
- `--version` prints `<name> <short-sha> <YYYY-MM-DD>` on stdout and exits 0.
  Metadata comes from `/usr/share/ublue-os/silver-goggles/build-info` (written
  at image build time); a checkout falls back to git HEAD.
- Unknown options, missing values and invalid actions exit 64.
- A missing host dependency exits 69 with the exact fix command when applicable.
- Passthrough wrappers stop option parsing at the first non-option or `--`;
  flags after the command belong to the child.
- Destructive commands (`g15-boost` with a command, `ai-vram-purge` without
  arguments) still stop GPU services by design. Only `-h/--help` and `--version`
  are side-effect free.

In-contract scripts:

- `/usr/bin/ai-vram-purge`
- `/usr/bin/bling-check`
- `/usr/bin/g15-boost`
- `/usr/bin/g15-power`
- `/usr/bin/g15-status`
- `/usr/bin/kb-maps-fetch`
- `/usr/bin/kb-zim-fetch`
- `/usr/bin/lightpanda`
- `/usr/bin/llama-models-fetch`
- `/usr/bin/remote-suite`
- `/usr/bin/udev-keyboard-handler`
- `/usr/bin/webcam-receiver`
- `/usr/libexec/bazzite-dx-serve`
- `/usr/libexec/dx-svc`
- `/usr/libexec/gpu-unlock-status`
- `/usr/libexec/kb-library-sync`

`ujust` recipes use 64 for invalid actions/usage errors and print help with 0.

Shared helpers:

- `files/system/usr/libexec/bazzite-dx-cli`: bash constants (`DX_EX_*`),
  `dx_cli_version`, `dx_cli_usage_error`, `dx_cli_require`.
- `files/system/usr/libexec/bazzite_dx_cli.py`: Python `DxArgumentParser`
  (argparse errors exit 64), `add_version` and `version_string`.

Hermetic tests run from `just check`: `scripts/test-g15-boost.sh`,
`scripts/test-g15-power.sh`, `scripts/test-ai-vram-purge.sh`,
`scripts/test-cli-entrypoints.sh`, `scripts/test-kb-cli.sh`,
`scripts/test-dx-svc.sh`, `scripts/test-dx-helpers.sh`,
`scripts/test-gpu-unlock-status.sh`. `scripts/verify-image.sh` checks the
installed `--help`/`--version` behavior in a built image.

## Outside the contract

These are intentionally not CLI entrypoints; do not apply sysexits or intercept
`--help` there:

- Provider/hook and one-shot provisioning scripts: `files/system/etc/profile.d/*`,
  `files/system/usr/share/ublue-os/user-setup.hooks.d/*`, `files/system/etc/libvirt/hooks/qemu`,
  `/usr/libexec/bazzite-dx-groups`, `/usr/libexec/bazzite-dx-recoll-index`,
  `/usr/libexec/agent-mesh-bootstrap-env`, `/usr/libexec/aistudio-visual-preflight`,
  `/usr/libexec/dx-swapfile-create`, `/usr/libexec/g15-sensors-exporter`,
  `/usr/libexec/udisks-ignore-root`, remote watchers, `bazzite-dx-rustdesk-audio-fix`,
  `bazzite-dx-sunshine-apps`, `bazzite-dx-virt-lib`.
- Interactive `ujust` backends that source `/usr/lib/ujust/ujust.sh` and use
  `Choose` menus: `/usr/libexec/bazzite-dx-macos-utils`,
  `/usr/libexec/bazzite-dx-win-utils`, `/usr/libexec/bazzite-dx-virt-setup`,
  `/usr/libexec/bazzite-dx-kvmfr-setup`, `/usr/libexec/bazzite-dx-manage-vfio`.
  Their parent `ujust` recipe handles usage (64) and help (0).
- Desktop/session helpers: `/usr/bin/bazzite-dx-display-wake`, `smart-idle-checker`,
  `rustdesk-wrapper`, `gamemode-nested`, `gamescope-session`,
  `/usr/bin/krunner-dx-workspaces`, `g15-sensors-exporter`.
- Developer utilities under `scripts/` are repo tooling, not installed image
  commands; they keep their own diagnostics and test-failure exit codes.
