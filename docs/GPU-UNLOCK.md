# 🔓 GPU Unlock — tensor cores em taxa cheia (GA106M)

Estado vivo da capacidade opcional `gpu_unlock` nesta imagem. O resumo de agente
fica em `AGENTS.md`; aqui estão o desenho, a medição, o runbook e os limites.
Proveniência e assinatura: [`third-party-artifacts.md`](./third-party-artifacts.md).

## O que muda

Nos GeForce, a NVIDIA limita FP16/BF16/TF32 com **acumulação FP32** à metade da
taxa que o mesmo silício entrega em placas profissionais. O `gpu_unlock` remove o
limite **antes do driver `nvidia` carregar**, escrevendo os seletores de
velocidade (SS0 `0x88888888`, SS1 `0x8`) e fazendo FLR. Não é VBIOS flash nem
driver patchado.

O que **não** muda: FP32 puro, INT8/FP8/INT4, decode de LLM (memory-bound) e
games. As saídas são bit-idênticas; só a velocidade de matmul FP16/BF16/TF32 muda.

## Estado nesta máquina (medido em 2026-12-10)

| Item | Valor |
|---|---|
| GPU | `10de:2560` — GA106M RTX 3060 Mobile / Max-Q (Dell G15 5520) |
| Módulo | `gpu_unlock` 1.0.0, `/usr/lib/modules/7.3.6-ogc4.1.fc45.x86_64/extra/gpu_unlock.ko` |
| Assinatura | `PKCS#7`, `signer: silver-goggles kmod` (MOK inscrita) |
| Kernel log | `pci 0000:01:00.0: gpu_unlock: unlocked` |
| Firmware | 5/5 em `/etc/gpu-unlock/fw/gpu-unlock/610.43.03/` |
| Kargs | `firmware_class.path=/etc/gpu-unlock/fw`, `gpu_unlock.targets=0000:01:00.0` |
| Initramfs | `InitramfsEtc: /etc/gpu-unlock` |
| Driver | 620.85.02 (o firmware `610.43.03` é só a origem da extração; não é dependência do driver) |
| Energia | `Runtime D3: fine-grained`, `runtime_status=active` — enquanto acordada; `s2idle` com S0ix desliga a dGPU (ver Suspend/resume) |

## Medição

`ujust gpu-unlock bench` (cuBLAS `GemmEx`, N=8192, FP32 accumulate, melhor de 5),
`platform_profile=balanced`, AC:

O bench exige VRAM livre: com um modelo carregado no `llama-swap` (~5 GiB dos
6 GiB), os buffers FP32 de N=8192 não cabem e os casos finais falham. Pare
`ujust llama down` (e `ujust visual down`, se ativo) antes. N=4096 cabe, mas a
razão fica instável — 6,7 medido nesta máquina contra ~5,0 em 8192 —, então não
substitui a medição.

| caso | run 1 | run 2 | run 3 | travado (issue #86) | destravado (#86) |
|---|---|---|---|---|---|
| FP16 / FP32 acc | 42.80 | 49.45 | 48.27 | 26.22 | 41.01 |
| BF16 / FP32 acc | 50.57 | 52.13 | 50.36 | 26.46 | 42.42 |
| TF32 / FP32 acc | 26.13 | 26.11 | 26.09 | 12.95 | 21.81 |
| FP32 (controle) | 10.22 | 10.24 | 10.04 | 8.36 | 8.46 |

Comparação entre sessões não é honesta (clocks e driver mudam). A prova
independente de clock é a **razão BF16/FP32**: travado `26.46/8.36 = 3.17`,
destravado `42.42/8.36 = 5.07`, aqui `50.36/10.04 = 5.02`. A razão medida é a do
estado destravado.

A issue [#86](https://github.com/Zagitta/gpu-unlock/issues/86) é esta mesma
máquina e traz o A/B completo: +56 % FP16, +60 % BF16, +68 % TF32, FP32
inalterado. Carga sustentada acima de ~6 min cai para o limite de 45 W da
plataforma, com ou sem unlock — o ganho é de rajada.

## Pipeline

```
CI (kmod-sign.yml)                         imagem                     host
Zagitta/gpu-unlock @ pin ──build──┐        /usr/lib/modules/<kver>/   /etc/gpu-unlock (firmware)
  guard de device-ID ─────────────┤   →    extra/gpu_unlock.ko   →    + kargs + initramfs-etc
  assina com MOK ─────────────────┘        (assinado, vermagic ok)    → módulo roda antes do nvidia
```

O firmware NVIDIA é **gerado localmente** a partir do pacote pinado e entregue
por `rpm-ostree initramfs-etc --track=/etc/gpu-unlock` (caminho leve do
`rpm-ostree`, sem regenerar initramfs). Ele nunca entra na imagem pública.

## Por que o pin está congelado

O pin é `990a14e9` (1.0.0), o último commit que carrega os IDs `0x2520`/`0x2560`
(PR #160). O upstream 2.0 reconstruiu a allowlist em `recipes.c` e **removeu os
dois**: a regressão está em
[#212](https://github.com/Zagitta/gpu-unlock/pull/212),
[#312](https://github.com/Zagitta/gpu-unlock/issues/312) e
[#329](https://github.com/Zagitta/gpu-unlock/pull/329); a correção alternativa
(aceitar cards por endereço) é o
[#394](https://github.com/Zagitta/gpu-unlock/pull/394). Enquanto nenhum mesclar,
subir o pin compila, assina, carrega — e não destrava nada.

O pin vive em [`.github/gpu-unlock.env`](../.github/gpu-unlock.env)
(`GPU_UNLOCK_REPO`, `GPU_UNLOCK_REF`, `GPU_UNLOCK_DEVICES`), fonte única lida
pelos dois workflows.

## Guardas

1. **Device-ID no CI** — `scripts/verify-gpu-unlock-source.sh` falha se o source
   pinado não carregar cada ID de `GPU_UNLOCK_DEVICES`. Provou valor no PR #232
   do Renovate: ele propôs `7eb51bc` (HEAD 2.0) e o job falhou com
   `pinned source does not carry 0x2520`, com `publish` em `skipped`.
2. **Compile em todo PR** — `kmod-compile-test.yml` é reutilizável e
   `build.yml` o roda em `pull_request`; um bump de base não passa sem compilar
   contra o kernel novo.
3. **Estado no host** — `/usr/libexec/gpu-unlock-status` exige módulo carregado,
   kmod do kernel atual, chave inscrita, firmware completo, overlay rastreado e
   a linha `gpu_unlock: unlocked` **neste boot**. `ujust gpu-unlock status` e
   `ujust dx doctor` usam o mesmo script.
4. **Funcional** — `ujust gpu-unlock bench` mede a razão BF16/FP32.
5. **Renovate** — `git-refs` propõe o bump como PR, `automerge: false`; o guard
   e o compile decidem.

## Runbook

```bash
ujust gpu-unlock status        # exit 0 = ativo; 65 = configurado e quebrado (sysexits)
ujust gpu-unlock bench         # verificação funcional (puxa ~3 GB na 1ª vez)
ujust gpu-unlock setup         # firmware + kargs + initramfs-etc (cold boot depois)
ujust gpu-unlock remove        # desfaz kargs e overlay
```

| Sintoma | Causa provável | Ação |
|---|---|---|
| `-- karg -- not set` / `not configured` | opt-in nunca rodou | `ujust gpu-unlock setup` + poweroff |
| `module: NOT loaded` | chave MOK não inscrita ou kernel sem o `.ko` | `ujust enroll-silver-goggles-key`; conferir `modinfo` |
| `this boot: NO 'gpu_unlock: unlocked' line` | card não casou na tabela (pin 2.0), ou unlock falhou | conferir o pin com o guard; `journalctl -k -b \| grep gpu_unlock` |
| `unlock failed (-16)` / `EBUSY` | `nvidia` carregou antes | conferir `05-gpu-unlock.conf` antes do `99-nvidia.conf` |
| `firmware: MISSING` | `/etc/gpu-unlock` ausente ou overlay não aplicado | `ujust gpu-unlock setup` |
| `initramfs: NOT tracked` | `rpm-ostree initramfs --enable` reativado, ou deploy migrado para bootc | re-track; ver seção bootc |
| gain desaparece após idle/suspend | RTD3 desligou a dGPU; em `s2idle`, S0ix também desliga | conferir `/proc/driver/nvidia/gpus/*/power`; se a tela externa/HDMI caiu junto, ver Suspend/resume |
| HDMI/DP externo some após suspender; `nvidia-smi` diz `GPU requires reset` | resume do `gpu_unlock` falhou no booter antes do `nvidia` | reiniciar o host; reaplicar `ujust gpu-unlock setup` para ativar a mitigação; ver Suspend/resume |

## Suspend/resume — limitação conhecida (Dell G15 + driver 620.85.02)

Medido em 2026-12-31 com o pin atual (`990a14e`, driver `620.85.02`, kernel
`7.3.9-ogc1.1.fc45`):

1. O Bazzite carrega `NVreg_EnableS0ixPowerManagement=1` e
   `NVreg_DynamicPowerManagement=0x02` em `/usr/lib/modprobe.d/nvidia-power.conf`.
   No `s2idle`, o S0ix **desliga a dGPU**; os seletores voltam ao valor de
   fábrica (`SS0=0x45031014`, `SS1=0x4` em vez de `0x88888888`/`0x8`).
2. No retorno, o notifier `PM_POST_SUSPEND` do `gpu_unlock` tenta reaplicar o
   unlock antes de o `nvidia` resumir o GSP-RM. Neste driver o booter Falcon
   falha (`early PLM failed`, `falcon_hs error=-5`,
   `gpu_unlock: unlock after resume failed (-5)`), o módulo retém os buffers
   DMA ("firmware did not stop") e a GPU fica em `GPU requires reset`.
3. O `nvidia-modeset` então reporta `Failed detecting connected display
   devices`. Na G15 o HDMI (e o DP) pendem da dGPU (`card0-HDMI-A-1`); a tela
   interna (`eDP-1`) está no iGPU Intel e continua funcionando, então o sintoma
   externo é "o HDMI sumiu".

**Recuperação:** reiniciar o host (`systemctl reboot`). Depois do boot o HDMI
volta, `gpu_unlock-status` volta a dizer `VERDICT: OK` e os seletores são
reaplicados. Antes de reiniciar, `nvidia-smi --query-gpu=temperature.gpu,display_active
--format=csv` mostra `[GPU requires reset]`/`N/A` — o `gpu-unlock-status` pode
continuar dizendo `unlocked` porque só verifica a linha do log do boot.

**Mitigação no `ujust gpu-unlock setup`:** o setup agora acrescenta dois kargs
(removidos pelo `remove`):

- `nvidia.NVreg_EnableS0ixPowerManagement=0` — mantém a dGPU alimentada no
  `s2idle`; os seletores não são resetados e o resume não reexecuta a transação
  que falha no booter. Custo: a dGPU não desliga na suspensão (mais consumo na
  bateria dormindo; `NVreg_DynamicPowerManagement=0x02` do Bazzite continua
  valendo). O karg vence o `options nvidia ... =1` de
  `/usr/lib/modprobe.d/nvidia-power.conf` porque o `modprobe`/`kmod` anexa as
  opções de `/proc/cmdline` depois das de `modprobe.d`.
- `gpu_unlock.resume=0` — fallback: se a dGPU perder energia mesmo assim, o
  módulo não tenta re-unlock no `PM_POST_SUSPEND`; o resume do `nvidia` segue
  normal e HDMI/DP continuam funcionando, mas o ganho BF16 só volta no próximo
  boot.

O `ujust gpu-unlock status` mostra `suspend: mitigation active (S0ix off,
resume re-unlock off)` quando os dois kargs estão no boot atual. Ainda é preciso
**rodar de novo `ujust gpu-unlock setup` + cold boot** em hosts já configurados
para aplicar os kargs novos, e validar um ciclo real de suspend/resume depois
disso. Sem a mitigação (ou antes de reaplicar o setup), a política segue: não
suspender (`s2idle`); isso é uma limitação do resume do `gpu_unlock` neste
driver, não do cabo/porta HDMI. Upstream relacionado:
https://github.com/Zagitta/gpu-unlock/issues/426 (este caso),
https://github.com/Zagitta/gpu-unlock/issues/43,
https://github.com/Zagitta/gpu-unlock/issues/311,
https://github.com/Zagitta/gpu-unlock/issues/230 e o PR aberto
https://github.com/Zagitta/gpu-unlock/pull/404. O 3.0.0-beta menciona
correções de resume/runtime PM, mas removeu os IDs GA106M (ver "Por que o pin
está congelado"). O PR #404 (segurar runtime PM) não resolve este caso sozinho:
ele evita o D3 durante o uso, mas o wedge acontece no resume do `s2idle` antes
do `nvidia`; portar o resume do 3.0.0-beta exigiria readicionar os IDs GA106M
em `recipes.c` e não é um bump de pin.

## Riscos conhecidos

- **Laptop + RTD3**: o upstream avisa que a dGPU desligada perde o unlock. Aqui
  está `fine-grained` e ativa; `resume` cobre S3, **não** hibernação nem runtime
  D3. O Bazzite define `NVreg_DynamicPowerManagement` fora desta camada. Em
  `s2idle`, o `EnableS0ixPowerManagement=1` do Bazzite também desliga a dGPU e
  dispara a falha de resume descrita acima.
- **`firmware_class.path` é karg global**: muda a busca de firmware de todos os
  drivers, não só do `gpu_unlock`.
- **`/boot`**: 81 MB de firmware em `/etc/gpu-unlock`, ~81 MB por deployment no
  store de overlays. Com 1,8 G de `/boot`, três deployments ficam em ~45 %.
  `ujust dx doctor` avisa acima de 80 %.
- **EAC Linux v2**: a chave MOK desta camada não é aceita; unlock e anticheat são
  mutuamente exclusivos neste host (ver `AGENTS.md`).
- **Cadeia de confiança**: o firmware executado pelo FWSEC vem de `/etc` mutável
  e é verificado por hash apenas no `setup`; o módulo é assinado, o dado não.

## Rota bootc (quando o gerenciador mudar)

A imagem **já é** bootc-format (`bootc container lint` no `Containerfile`), mas o
host é rpm-ostree e o Fedora 45 ainda não migrou (roadmap
`atomic-desktops#26`). O risco real é que `initramfs-etc` não sobrevive a um
deploy bootc: o origin bootado é

```ini
[origin]
container-image-reference=ostree-image-signed:docker://…

[rpmostree]
initramfs-etc=/etc/gpu-unlock;
```

bootc marca origin com `[rpmostree]` como incompatível e grava o origin novo via
`origin_from_imageref()`, que emite só `[origin]`. O overlay não é herdado; o
módulo fica em `/usr` e o firmware não vai para o initramfs — perda silenciosa.

O caminho compatível é o que o bootc documenta: **imagem derivada local** com o
firmware em `/usr/lib/firmware/gpu-unlock/610.43.03/`. A licença NVIDIA permite
uso local, não redistribuição, então isso nunca entra no GHCR.

## Referências

- Upstream: <https://github.com/Zagitta/gpu-unlock>
- Medição A/B desta máquina: <https://github.com/Zagitta/gpu-unlock/issues/86>
- Falha de resume neste host: <https://github.com/Zagitta/gpu-unlock/issues/426>
- Regressão GA106M: #212, #312, #329; alternativa #394
- `bootc` e initramfs: <https://bootc.dev/bootc/bootc-initramfs.7.html>
- `rpm-ostree` initramfs-etc: `man rpm-ostree`
