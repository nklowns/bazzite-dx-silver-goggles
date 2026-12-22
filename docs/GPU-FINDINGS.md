# 🔬 GPU Findings — NVIDIA dGPU (GA106M) & Saída HDMI

Registro **grepável** de sintoma → causa → solução para a dGPU nesta imagem.
Escopo: fatos do **domínio** (comportamento do driver, topologia da placa, política
de energia) que a imagem pode codificar de forma declarativa.

> **Como usar**: bateu um erro? `rg -i "<trecho literal do erro>" docs/GPU-FINDINGS.md`.
> Cada achado guarda o texto exato do sintoma para o grep casar.
>
> **Como escrever**: um achado por seção, id `G-NNN` **imutável**, sempre com
> Sintoma / Causa / Solução declarativa / Detecção rápida / Estado.
>
> **O que NÃO entra aqui.** Achado que depende de um usuário, de um caminho em
> `$HOME` ou de ferramenta pessoal (ex.: sessão Waydroid instalada como override
> local) vive no ledger do harness do usuário. Aqui fica só o que a imagem pode
> afirmar sobre hardware e driver.

> **Unlock**: a capacidade opcional `gpu_unlock`, a medição e o runbook estão em
> [`GPU-UNLOCK.md`](./GPU-UNLOCK.md).

**Topologia medida neste host (Dell G15 5520, RTX 3060 Mobile, `10DE:2560`).**
O painel interno é da **iGPU**: `card1-eDP-1` (`i915`, `8086:46a6`). A saída
**HDMI é da dGPU**: `card0-HDMI-A-1` (`nvidia`, `01:00.0`). Consequência prática:
qualquer coisa que derrube a dGPU leva o HDMI junto, sem tocar no painel interno.

| Saída | Card / driver | Dono |
|---|---|---|
| `eDP-1` (painel interno) | `card1` / `i915` | Intel Iris Xe |
| `HDMI-A-1` | `card0` / `nvidia` | RTX 3060 Mobile |
| `DP-1`, `DP-2` | `card1` / `i915` | USB-C / DP alt mode |

---

## Índice

| ID | Título | Severidade | Estado |
|---|---|---|---|
| [G-001](#g-001) | `nvUpdateFlipEvoHwState` NULL deref no shutdown → tela preta e host travado | 🔴 Alta | 🔬 Aberto (mitigação conhecida) |
| [G-002](#g-002) | `NV_ERR_RESET_REQUIRED` derruba o HDMI e só sai com ciclo completo de energia | 🔴 Alta | 🔬 Aberto (gatilho em investigação) |
| [G-003](#g-003) | `Current Power Limit` cai para 45 W e o decode fica 3–4× mais lento (perfil térmico `quiet`/`cool`) | 🟡 Média | ✅ Resolvido (guarda + `ujust g15-power`) |

---

<a id="g-001"></a>
## G-001 — `nvUpdateFlipEvoHwState` NULL deref no shutdown → tela preta e host travado

**Sintoma.** Ao reiniciar com o driver `615.78.08` (open), o KWin é morto
(`SIGKILL` depois de `plasma-plasmashell.service: State 'stop-sigterm' timed out`)
e o kernel toma page fault; a tela fica preta e a máquina não responde ao reboot:

```
BUG: unable to handle page fault for address: 0000000000005320
Oops: 0000 [#1] SMP NOPTI
RIP: 0010:nvUpdateFlipEvoHwState+0x69f/0xb50 [nvidia_modeset]
Call Trace: nvSetDispModeEvo → nvKmsIoctl → ApplyModeSetConfig →
            nv_drm_atomic_apply_modeset_config → drm_atomic_commit →
            drm_client_modeset_commit → __drm_fb_helper_restore_fbdev_mode_unlocked →
            drm_fbdev_client_restore → drm_client_dev_restore → drm_release
note: kwin_w:traceq0[4281] exited with irqs disabled
Fixing recursive fault but reboot is needed!
```

**Causa.** `nvidia-drm.fbdev=Y` (default do driver, não é karg desta imagem) cria
um cliente fbdev, mas a dGPU **não tem CRTC/saída conectada no boot** — o log
mostra `nvidia 0000:01:00.0: [drm] Cannot find any crtc or sizes` e **nenhum
`/dev/fb*` existe**. No `drm_release` do último fd (compositor encerrando), o
restore do fbdev é chamado com config vazia e o driver dereferencia NULL
(`CR2=0x5320`). Sem cliente fbdev, esse caminho de código não existe.

**Solução declarativa (não aplicada ainda — decisão do dono).**
`files/system/usr/lib/modprobe.d/zz-nvidia-drm.conf` com
`options nvidia_drm modeset=1 fbdev=0`. Preferir modprobe.d a karg: nesta imagem
kargs declarados em `/usr/lib/bootc/kargs.d` só convergem via `ujust dx kargs`
no host rpm-ostree. Não se perde nada aqui: o painel interno é `i915`, e o fbdev
da dGPU nem chega a inicializar.

**Detecção rápida.**

```bash
cat /sys/module/nvidia_drm/parameters/fbdev      # Y = caminho do bug armado
ls /dev/fb* 2>/dev/null                          # vazio + fbdev=Y = config sem CRTC
journalctl -k -b -1 | rg -i 'nvUpdateFlipEvoHwState|Fixing recursive fault'
```

**Estado.** Aberto. Bug do driver (não do kernel: ocorre em `nvidia_modeset`,
com `[nvidia_modeset]` no RIP). Re-testar após update do driver.

---

<a id="g-002"></a>
## G-002 — `NV_ERR_RESET_REQUIRED` derruba o HDMI e só sai com ciclo completo de energia

**Sintoma.** A segunda tela (HDMI) para de funcionar sem erro de desktop e não
volta com reboot. No kernel, repetidamente:

```
NVRM: GPU0 vaspaceapiConstruct_IMPL: Could not construct VA space. Status 62
NVRM: GPU0 nvAssertFailedNoLog: Assertion failed: NV_OK == status @ gpu_vaspace.c:4921
```

**Causa.** `Status 62` = `NV_ERR_RESET_REQUIRED`: a GPU tomou uma exceção fatal e
o driver passa a recusar qualquer novo contexto/VA space. Com o HDMI na dGPU
(G-001), a saída morre junto. **Reboot a quente não reseta a dGPU** — só o corte
de energia (power cycle real, incluindo o `EC`) devolve a placa ao estado normal.

No caso medido em 2026-11-13, o reset-required apareceu 20 ms depois de um
crash-loop do guest Waydroid (`com.android.settings`, `RenderThread sig=6`), com
o binder de 1 MB esgotado (`binder_alloc_buf size 32 failed, no address space`) e
34.725 falhas de VA space no mesmo boot. O guest só usa a dGPU
(`waydroid.cfg: drm_device = /dev/dri/renderD129`), e o tombstone da sessão mostra
a assinatura do estado quebrado: `surfaceflinger` abortando em
`SkiaGLRenderEngine::chooseEglConfig` com `no suitable EGLConfig found, giving up`.
**A ordem exata (app primeiro vs. GPU primeiro) ficou indeterminada** porque os
tombstones do incidente foram rotacionados; o que está provado é que, com a GPU
em 62, o guest entra em loop e amplifica o dano.

**Solução declarativa.** Nenhuma confirmada. O que é fato e reversível:
(1) não contar com warm reboot — power cycle é o único reset; (2) não rodar
sessão Waydroid concorrente com trabalho de GPU (llama/Comfy) até o gatilho
primário ser identificado.

**Detecção rápida.**

```bash
cat /sys/class/drm/card0-HDMI-A-1/status        # disconnected com cabo plugado = suspeita
wc -c < /sys/class/drm/card0-HDMI-A-1/edid      # 0 B = sem EDID
rg -c 'monitor_present\s+1' /proc/asound/card0/eld#*   # ELD prova que o sink respondeu
journalctl -k -b -1 | rg -c 'Status 62'         # >0 = GPU precisou de reset
```

Um monitor conectado e saudável responde nas **duas** vias: EDID de 256 B no
conector e `monitor_present 1` / `eld_valid 1` no ELD do codec HDMI da NVIDIA.
Se o ELD responde e o conector diz `disconnected`, o problema é do lado da dGPU,
não do cabo.

**Estado.** Aberto. Gatilho primário em investigação com o agente
`waydroid@bazzite-dx-silver-goggles` (Paseo), registrado no ledger do harness.

---

<a id="g-003"></a>
## G-003 — `Current Power Limit` cai para 45 W e o decode fica 3–4× mais lento

**Sintoma.** `nvidia-smi -q -d POWER` mostra `Current Power Limit: 45.00 W`
enquanto `Requested` e `Default` continuam `115.00 W`, sem `SW Power Cap` nem
`HW Slowdown`. A dGPU não está quente (44 °C), o perfil está em `performance`
quando se olha depois, e tudo volta sozinho mais tarde. Carga de decode
(token/s) cai 3–4×; uma linha de benchmark a 45 W não é comparável com a série
de 115 W, mesmo com o mesmo `args_hash`.

**Causa (medida em 2026-12-13).** Não é brake de EC nem limite do `nvidia-smi`:
é o **modo térmico da Dell**, exposto em dois provedores de `platform-profile`
que são **acoplados nos dois sentidos** — escrever em um move o outro. Matriz
completa, GPU ociosa e AC:

| escrita | `platform-profile-0` | `platform-profile-1` | limite |
|---|---|---|---|
| `pp0=low-power` | `low-power` | `cool` | **45 W** |
| `pp1=cool` | `low-power` | `cool` | **45 W** |
| `pp0=quiet` / `pp1=quiet` | `quiet` | `quiet` | **45 W** |
| `pp0=balanced` / `pp1=balanced` | `balanced` | `balanced` | **115 W** |
| `pp0=balanced-performance` | `balanced-performance` | `performance` | **115 W** |
| `pp0=custom` | `custom` | `balanced` | **115 W** |
| `pp0=performance` / `pp1=performance` | `performance` | `performance` | **115 W** |

A regra é a classe, não o nome do arquivo: qualquer `low-power`/`quiet`/`cool`
em **qualquer** dos dois capa a dGPU em 45 W; todo o resto mantém 115 W. O
`tuned-ppd` espelha o PPD: `performance`/`balanced` → `throughput`/`balanced`,
`power-saver` → `powersave-bazzite` → `quiet` (com fallback de `low-power`).
Qualquer coisa que ponha o PPD em `power-saver` — o widget do KDE, um script, um
`tuned-adm` esquecido — faz o próximo apply cair em `quiet` e capar a GPU. O
flag `PerformanceDegraded` (`high-operating-temperature`) acompanha, mas é
derivado e não é a causa.

**O que não resolve.** `sudo nvidia-smi -pl 115` imprime
`Changing power management limit is not supported for GPU ...` neste mobile: o
NVML manda o índice de política desktop (`0x01`), que o GSP-RM deixa sem mapa
(`NV_ERR_NOT_SUPPORTED`). `nvidia-smi -pm 1` já estava ligado e não muda nada. O
shim que remapeia para `0x08`/`0x03` escreve de fato o limite, mas o cap de
45 W **não vem do limite de política**: vem do modo térmico, então reescrever o
limite não o desfaz.

**Solução declarativa (sem root).** O `tuned-ppd` serve o perfil e o polkit
deixa a sessão local trocá-lo, igual ao `g15-boost`. A imagem passa a trazer:

```bash
ujust g15-power status     # limite, perfis e veredito (exit 65 se capado)
ujust g15-power check      # gate de benchmark: exit 0 em >= 110 W, 65 com a causa (sysexits)
ujust g15-power restore    # volta o PPD para performance e espera o limite subir
ujust g15-power hold bench "planner+fetch" # lease JSON por dono na janela
ujust g15-power release bench  # remove só o seu lease; a unit para quando não sobra nenhum
ujust g15-power release --force # limpeza de lease órfão
```

O `check` é o que o harness de benchmark deve chamar antes de cada linha; o
`hold <nome> [nota]` é **lease por dono** (um `release` de outro agente não
derruba a sua guarda) e mantém a guarda viva durante a janela; o lease fica em
`${XDG_RUNTIME_DIR}/g15-power/leases/<nome>.json` com
`{owner,pid,comm,since,note}` e o `status` lista os holders e registra no journal cada vez que
alguém tentar derrubar o perfil (perfil de sysfs **antes** do restore, PPD
observado e os dois provedores). Ele também grava uma linha JSON por restore em
`${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/g15-power/restores.jsonl`
(`{"ts","epoch","profile","pp0","ppd","ok"}`), para uma linha de benchmark
contar restores dentro da própria janela sem parsear o journal. O leitor tem de
usar o **mesmo** diretório: um runner sem `XDG_RUNTIME_DIR` que caia em `/tmp`
lê outro arquivo e conta zero. `ok:false` registra um restore que o PPD rejeitou
ou cujo D-Bus expirou — também é evento de restore, e a janela não é limpa. Nenhuma unit é
habilitada no boot: `hold` é `systemctl --user start` e `release` é `stop`.

**Latência do modo térmico (medida).** A troca de perfil leva **0,7–1,3 s**
para aparecer no `Current Power Limit` (2026-12-13, GPU ociosa: `performance` →
`power-saver` em 1,32 s; `power-saver` → `performance` em 0,74 s). A guarda de
1 s expõe no máximo ~2,3 s; por isso o gate de bench é o `check` antes da linha,
e o `restore` só retorna depois de reler o limite, não depois de um sleep fixo.

**Hold do PPD não substitui a guarda (testado).** `HoldProfile` do
`net.hadess.PowerProfiles` não segura contra um `Set` direto: o spec do PPD
cancela o hold quando o `ActiveProfile` muda "pelo usuário", e um cliente
qualquer conta como isso. Medido: hold de `performance` adquirido por um cliente
persistente, `Set power-saver` em outro cliente → 45 W na hora, hold cancelado.
Por isso a guarda é polling (`g15-power guard`), não hold. O poll tem timeout de
2 s no D-Bus: o `tuned-ppd` pode segurar a resposta enquanto aplica um perfil
(observado: 25 s), e uma guarda que bloqueia ali para de guardar.

**Sobre o `nvidia-smi -pl` (medido).** O shim que remapeia o índice de política
`0x01` para `0x08` escreve de fato, mas a aplicação é **assíncrona**: descer de
115 W para 100 W apareceu em ~1 s, enquanto voltar de 100 W para 115 W levou
dezenas de segundos e o `nvidia-smi` já havia impresso "All done" e lido 100 W
logo depois. Qualquer ferramenta que use `-pl` precisa **polling do
`enforced.power.limit`**, não confiar no retorno do comando. Isso reforça a
escolha do perfil como alavanca: é o que o EC aplica de forma determinística.

Teto de 130 W (aceito na política, sem ganho no burst), Dynamic Boost/NVPCF
bloqueado pelo firmware e as demais superfícies (RTD3, RAPL, `-lgc`):
[`GPU-POWER.md`](./GPU-POWER.md).

**Detecção rápida.**

```bash
nvidia-smi --query-gpu=enforced.power.limit --format=csv,noheader   # 45.00 W = capado
cat /sys/class/platform-profile/platform-profile-1/profile          # quiet/cool = causa
busctl --system get-property net.hadess.PowerProfiles \
  /net/hadess/PowerProfiles net.hadess.PowerProfiles ActiveProfile  # power-saver = origem
ujust g15-power check
```

**Estado.** Resolvido como capacidade da imagem (`/usr/bin/g15-power`,
`g15-power-hold.service` e `scripts/test-g15-power.sh`). O gatilho que põe o PPD
em `power-saver` em produção não foi identificado; a guarda registra a transição
no journal para atribuí-lo na próxima ocorrência.

