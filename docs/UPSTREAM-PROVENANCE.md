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
