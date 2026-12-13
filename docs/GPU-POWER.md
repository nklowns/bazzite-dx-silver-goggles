# ⚡ GPU Power & Profile — superfícies de controle (G15 5520 / RTX 3060)

O que controla **potência, clock e teto térmico** da dGPU nesta máquina, separando
o que foi medido do que ainda é hipótese. O sintoma de 45 W e o runbook ficam em
[`GPU-FINDINGS.md`](./GPU-FINDINGS.md) G-003; aqui está o mapa dos controles.

## Envelope do VBIOS (medido)

| campo | valor |
|---|---|
| `Default Power Limit` | 115 W |
| `Max Power Limit` | 130 W |
| `Min Power Limit` | 1 W |
| `Persistence Mode` | Enabled |
| `DynamicPowerManagement` | `2` (fine-grained) |
| `Runtime D3` | fine-grained, `runtime_status=active` |

O 115 W não é o teto do silício: é o **default de política** do modo
`performance` (G-Mode). O VBIOS aceita até 130 W, que é o orçamento que o
Windows usa via **Dynamic Boost**. Nesta máquina o Dynamic Boost não existe
(abaixo), então 130 W só é alcançável escrevendo a política.

## Modos térmicos = TGP

`platform-profile-0` e `-1` são acoplados nos dois sentidos; a classe
`low-power`/`quiet`/`cool` capa em 45 W e todo o resto mantém 115 W. Tabela
completa e reprodução em G-003.

O `performance` é o **G-Mode**: o doc do kernel (`alienware-wmi`) diz que o
perfil `performance` também liga o G-Mode, e é por isso que ele escreve
`fan_boost=100`. `custom` é o perfil indicado para controle manual de fan; aqui
ele mapeia para `balanced`/115 W.

## `nvidia-smi -pl` em mobile: aceita, mas assíncrona

O NVML manda o índice de política desktop (`0x01`), que o GSP-RM deixa sem mapa
neste mobile; `-pl` imprime "not supported". Remapeando para `0x08` (o mesmo que
o [`power_set_nvml_fixer`](https://github.com/F7FF/power_set_nvml_fixer) faz),
a escrita é aceita. Duas ressalvas medidas:

1. **A aplicação é assíncrona.** Descer 115 → 100 W apareceu em ~1 s; voltar
   100 → 115 W levou dezenas de segundos, com o comando já tendo impresso
   "All done" e lido 100 W. Quem usar `-pl` precisa de polling do
   `enforced.power.limit`.
2. **Ela não é a alavanca do cap de 45 W.** O cap de 45 W é o modo térmico
   (`quiet`/`cool`); reescrever o limite de política não o desfaz.

## 130 W: aceito na política, sem ganho no burst

Com o perfil em `performance`, `-pl 130` via índice `0x08` é aceito e o
`enforced.power.limit` fica em **130.00 W** (medido no idle, estável por 8 s).
Sob carga, um A/B alternado (115, 130, 115, 130) de GEMM cuBLAS N=8192, com
`fan_boost=100`:

| braço | FP16 / FP32 acc | BF16 / FP32 acc |
|---|---|---|
| 115 W #1 | 49.58 | 53.86 |
| **130 W #1** | 49.11 | 53.57 |
| 115 W #2 | 50.59 | 51.89 |
| **130 W #2** | 50.42 | 50.11 |

A variância entre dois runs no **mesmo** 115 W (BF16 53.86 vs 51.89, ~3,8%) é
maior que qualquer diferença entre 115 e 130. O `dmon` (amostra de 1 s) viu
`pclk` ~2002–2010 MHz em todos os braços e potência máxima de 38–89 W: os
kernels de ~22 ms não sustentam carga suficiente para o limite de política ser
o binding. **Conclusão do burst:** 130 W não compra throughput de GEMM curto;
o teto é clock/térmico, não a política.

Cuidado: o A/B rodou enquanto o probe do bench usava CPU/rede (Lightpanda); a
carga concorrente não muda a conclusão (GPU-side), mas é uma ressalva de ruído.

## 130 W no sustentado: honrado, mas termicamente contraproducente

Burn CUDA contínuo (loop de FMA por `clock64`, ~6 min por braço; não é burst),
`performance`/`fan_boost=100`, telemetria de 1 s:

| braço | potência média | pico | clock médio | clock pico | temp máx | `SW thermal` | `SW power cap` |
|---|---|---|---|---|---|---|---|
| 115 W | 107,7 W | 115,0 W | 1889 MHz | 1987 MHz | 87,0 °C | 217 amostras | 160 |
| **130 W** | 104,3 W | **126,3 W** | 1866 MHz | 1972 MHz | 87,1 °C | **327** | 2 |

O EC **honra** acima de 115 W: o pico de 126,3 W é real. Mas o teto térmico de
~87 °C vira o binding: o braço de 130 W passou muito mais tempo em
`SW thermal slowdown` e entregou clock médio e potência média **menores** que o
de 115 W. Ou seja, os ~11 W extras viram calor e throttling, não throughput.
**130 W não é um modo útil nesta máquina**; o 115 W do G-Mode é o teto prático.
Não shipar um `g15-power max` sem antes mudar o sistema de arrefecimento.

## Dynamic Boost / NVPCF: bloqueado pelo firmware

`nvidia-powerd` sai com:

```
ERROR! SBIOS support not found for NVPCF GET_SUPPORTED function, exiting !!
ERROR! NVPCF SBIOS support for 2x & 1x not found!!
```

O dispositivo ACPI `NVDA0820:00` existe, mas está **sem driver** e com
`MODALIAS=` vazio (`/sys/bus/acpi/devices/NVDA0820:00`). A Dell confirma que o
BIOS do G15 5520 (1.31.0) não expõe o NVPCF ao Linux; é a mesma classe do
relato da comunidade Dell para Advanced Optimus/Dynamic Boost. Sem NVPCF não há
`+15/25 W` do Dynamic Boost: os 130 W do VBIOS só aparecem se a política for
escrita, e não há garantia de que o EC honre isso sob carga sustentada.

`nvidia-powerd.service` fica `enabled` mas sai com status 0; não é um daemon
residente. `cardwired` o reinicia no boot. Mascarar é opcional e só remove ruído.

## Superfícies secundárias

- **Clock lock (`-lgc`/`-lmc`)**: suportado (`nvidia-smi --help`). Candidato a
  metodologia de bench: trava a faixa de clock e tira a variância de boost. Não
  medido ainda nesta máquina; `-rgc` desfaz. `SUPPORTED_CLOCKS` lista
  2100 MHz / 7001 MHz como máximos.
- **RAPL (CPU)**: `constraint_0` (long_term) 115 W, `constraint_1` (short_term)
  115 W, `peak_power` 215 W. O adaptador é 240 W; CPU+GPU juntos podem encostar
  no orçamento. Candidato: capar PL1 durante janelas GPU-only para liberar
  margem térmica. Não medido; escrita pode ser bloqueada por firmware.
- **RTD3 / runtime PM**: `power/control=auto`, `DynamicPowerManagement=2`.
  Persistence já está ligado. Para uma janela de bench, `power/control=on`
  evitaria ciclos de suspend/resume e latência de wake, ao custo de idle power;
  não medido.
- **Backlight**: `nvidia_wmi_ec_backlight` é o único caminho de brilho do painel
  (o painel interno é da iGPU). Não mexer; não é alavanca de potência.

## Testes pendentes (decisivos)

1. **`-lgc`**: travar 1500/1800 MHz e medir BF16/estabilidade; comparar com o
   boost livre.
2. **RAPL**: verificar se `constraint_0_power_limit_uw` é gravável; capar PL1 e
   medir a temperatura/clock da GPU sob burn.
3. **RTD3 off**: medir idle power e latência de primeira chamada com
   `power/control=on`.

O sustentado 115 vs 130 W já foi feito (tabela acima).

## Recomendações

- Para **medir**, o estado é `performance` + guard + `g15-power check`; o teto
  útil é 115 W e o `42–45 W` é regressão de perfil, não hardware.
- **Não** shipar 130 W como default: sem teste sustentado, é um ganho não
  provado com risco térmico.
- **Não** depender de `nvidia-powerd`: o firmware não expõe NVPCF.
- Se o teste sustentado mostrar 130 W honorável e estável, o caminho é um
  comando opt-in (`g15-power max`) com timeout e telemetria, nunca o boot.

## Referências

- [`GPU-FINDINGS.md`](./GPU-FINDINGS.md) G-003 — o cap de 45 W, matriz e guarda.
- Kernel: `Documentation/admin-guide/laptops/alienware-wmi.rst` (performance =
  G-Mode; `custom` para fan manual).
- Dell community: G15 5520 sem NVPCF exposto no Linux (Dynamic Boost/Advanced
  Optimus).
- `power_set_nvml_fixer` — remap do índice de política `0x01` → `0x08`.
- `docs/GPU-UNLOCK.md` — o outro eixo (tensor cores), independente deste.
