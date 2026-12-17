# 🔎 Proveniência de imagens — o que um bump de digest traz de verdade

O Renovate só enxerga tag e digest. Em duas imagens pinadas aqui, o que muda de fato
mora em outro projeto:

| imagem | o que o repo do wrapper mostra | onde está o changelog real |
|---|---|---|
| `docker.io/yanwk/comfyui-boot:cu130-slim-v2` | commits que só atualizam `.github/current_comfyui_release.txt` (`v0.48.0 → v0.49.0`) | `Comfy-Org/ComfyUI` releases |
| `ghcr.io/mostlygeek/llama-swap:unified-cuda13-NNN` | release notes do wrapper Go (`llama-swap`), sem engines | commits das engines gravados no **config da imagem** e no upstream `ggml-org/llama.cpp` / `whisper.cpp` / `stable-diffusion.cpp` / `ik_llama.cpp` / `audio.cpp` |

Exemplos reais (2026-12-17):

- **PR #233 (ComfyUI):** o config da imagem não tem label de versão; `.created` da imagem
  (15/12 04:20Z) mapeia para o commit `79479828` de `current_comfyui_release.txt` → `v0.49.0`
  (pin antigo `dccff16` → `v0.47.0`). O changelog real é o release `Comfy-Org/ComfyUI v0.49.0`.
- **PR #238 (llama-swap unified):** `skopeo inspect --config` do digest `07348c97…` mostra no
  `history[].created_by` as engines: `LLAMA_COMMIT_HASH=c5278009` (fork `mg-llama.cpp`; pai
  upstream `6790357d` = `ggml-org/llama.cpp` 13/12), `WHISPER=c331e9ca` (igual), `SD=da52b0f2`,
  `IK=791709b2`, `AUDIO=68ee524f`. O fork está **1 commit à frente** (só progresso de load em
  `/health`) e 7 atrás do master upstream; os commits upstream entre os dois pins são 43.
  O `v283` do llama-swap só descreve mudanças do wrapper Go.

## Uso (local, sem CI, sem pull)

```bash
just upstream-provenance 238
just upstream-provenance 233
python3 scripts/upstream-provenance.py --from-ref '<ref-antigo>' --to-ref '<ref-novo>'
```

O script (`scripts/upstream-provenance.py`) só baixa o config OCI (KB) via
`skopeo inspect --config` e usa `gh api` para resolver commits/releases; **não puxa camadas
nem toca na GPU**. Ele imprime:

- hashes de engine antigo → novo e quais mudaram;
- para `llama.cpp`: commit do fork → pai upstream, commits upstream no intervalo e o delta
  do fork vs `ggml-org/llama.cpp` master;
- notas do release do wrapper (llama-swap) ou da versão mapeada do ComfyUI;
- veredito/gate sugerido.

## Gate sugerido

| mudança | gate |
|---|---|
| **wrapper-only** (hashes das engines iguais) | `just check` + smoke; merge rápido |
| **llama.cpp mudou** | `bench-perf`/`bench-serve` 4B/35B @32k/120k + T2 contra a linha E90; revisar commits upstream e o fork delta (vigiar `#34308`/`#34202`); só então promover o digest |
| **ComfyUI mudou** | smoke do AMS (1 workflow/imagem + VRAM) + conferir `comfyui/patches`; após o pull, validar `/default-comfyui-bundle/ComfyUI/comfyui_version.py` |
| **whisper/sd/ik/audio da unified** | informar; gate só se adotados (E95b) |

## Decisões (2026-12-17)

- **Manter a unified** como única imagem de produção: o fork `mg-llama.cpp` é upstream + 1
  commit com rebase automático a cada 6 h e a manutenção de build CUDA é do upstream do
  llama-swap. Não manter imagem própria em paralelo.
- **Convergência do bench:** para medir produção, `bench-perf`/`bench-serve` usam a imagem
  unified candidata (`CUDA_IMAGE=<unified> CUDA_BENCH=/usr/local/bin/llama-bench`,
  `CUDA_SERVER=/usr/local/bin/llama-server`); `ghcr.io/ggml-org/llama.cpp:full-cuda` fica só
  como instrumento de bancada do KLD (`llama-perplexity` não existe na unified), fixado no
  mesmo commit upstream quando rodar o teste.
- **Upstream:** ideias de pedir proveniência nas release notes/OCI labels (`mostlygeek/llama-swap`)
  e label `comfyui.version` (`YanWenKun/ComfyUI-Docker`) ficam **parked** no
  `.contrib/threads.md` (decisão do dono: sem ping agora).
- O fork `mg-llama.cpp` é force-pushado a cada rebase; commits antigos podem sumir da API
  (422) e o script cai num upstream aproximado pela data de build da imagem (`⚠ ... aproximado`).
- Exemplo adicional: a imagem `unified-cuda13-284` (build 16/12 08:00Z) continha
  `llama-swap: 283` no `/versions.txt` — mais uma razão para ler a proveniência pelo digest,
  não pelo NNN da tag.
- O verificador é um script local; não há workflow de CI/comentário em PR (decisão do dono).

## Primeiro uso real — update de 2026-12-17 (`unified-cuda13-284` + ComfyUI `5c48d4e`)

- **llama.cpp** (`284@7849edaf…`, `a95f988b`; pai upstream aprox. `3f4c934b`, 153 commits desde o
  282): `bench/candidate` na própria unified.
  - 35B: **34,2 t/s @32k** (prefill 696, 5 142 MiB), **24,2 t/s @120k** (prefill 637, 5 141 MiB),
    **T2 154/157** (idêntico ao E90 154/157). E90 tinha 42,2/26,5; a rodada pegou
    `load average ~3` com `msedge`/`chrome`/`kwin` ativos na CPU (E80 já vê ~12% de drift
    absoluto por contenção) — T2 igual, sem regressão de qualidade; repetir num host quieto
    antes de tratar a queda de decode como regressão do engine.
  - 4B: **79,4 t/s @32k** (prefill 2 301, 4 159 MiB), **T2 145/157** — igual ao baseline
    `cand-qwen3.5-4b-t2` (145/157), ~+3% decode e −294 MiB de VRAM contra a medição anterior.
  - A imagem `unified-cuda13-284` reporta `llama-swap: 283` no `/versions.txt` (tag mintada antes
    do build do release v284); o hash do fork `a95f988b` já não resolve na API (force-push/GC) e
    o script usa o upstream aproximado por data.
- **ComfyUI v0.49.1** (`5c48d4e`): o bundle da imagem tem `comfyui_version.py = 0.49.1`, mas o
  Quadlet monta `/var/srv/visual/ComfyUI:/root/ComfyUI` e o runtime reportou **0.46.0** em
  `/system_stats` — o bump da imagem troca base/deps, **não** o código ComfyUI em uso enquanto o
  source persistente não for atualizado (gate do AMS). O patch
  `qwen3vl-4b-top-p-mask.patch` faz `git apply --check` ok na `llama.py` da 0.49.1 (hunk
  deslocado ~+100 linhas). A imagem nova sobe e responde `/system_stats`, com o source 0.46.0
  montado; `ujust visual down` levou SIGKILL após 10 s de SIGTERM (status 137, `reset-failed`).
