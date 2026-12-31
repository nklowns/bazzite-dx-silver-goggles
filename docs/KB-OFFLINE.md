# 📚 Offline Knowledge Base — arquitetura, contrato de prontidão e operação

A pilha que substituiu o Project N.O.M.A.D. (2026-12-14): quatro Quadlets rootless
na rede `dx-stack.network`, servindo chat com RAG, enciclopédias ZIM, mapas
vetoriais e documentos locais **sem depender de rede externa**. Este documento
consolida o que está medido; cada peça tem seu próprio comentário no Quadlet e o
`ujust kb` é a interface de operação.

## 1. Topologia

| serviço | porta (loopback) | imagem | função |
|---|---|---|---|
| `kb-chat` | `61380` | `open-webui:v0.14.3` (standard) | chat + ChromaDB + tools (`openzim`, `recoll`, `sovereign_research_mesh`) |
| `kb-kiwix` | `61381` | `kiwix-serve:4.0.0` | servidor ZIM (OPDS via `--library --monitorLibrary`) |
| `kb-maps` | `61382` | `martin:2.1.0` | PMTiles vetoriais + estilo/fontes offline (WebUI) |
| `kb-openzim-mcp` | `61388` | `openzim-mcp` | busca full-text nos ZIMs via MCP, `local-only` |
| `mesh-recoll` | `61389` | `recoll-webui` | índice Xapian dos workspaces, consumido por `recoll_local_search` |

Volume: `/var/srv/kb/zim` (15 ZIMs, **2,2 GiB**), `/var/srv/kb/maps`
(**32 MiB** — `pernambuco-agreste-rmr.pmtiles` + estilo + Noto Sans),
`/var/srv/kb/chat` (estado do Open WebUI). ZIMs e mapas são montados `:ro` e
ficam fora de backup (`CACHEDIR.TAG`).

Todos publicam em `127.0.0.1` apenas; `ujust kb remote on <svc>` é a única via
deliberada para o tailnet, via `tailscale serve`. `kb-openzim-mcp` e `llama-swap`
são **recusados** para exposição remota (sem autenticação).

## 2. Política de boot

`[Install]` é omitido de propósito em todos os Quadlets da pilha: o gerador do
podman ligaria a unit em `default.target.wants/` e, com lingering ligado, a KB
subiria no boot contra a Boot Impact Policy. Consequência prática: **depois de
reiniciar, nada da KB está no ar** até `ujust kb up` (ou `ujust kb up <svc>`).
`ujust svc boot on kb-*` existe para quem quiser mudar essa política por serviço.

## 3. Contrato de prontidão (o que custou caro)

Um serviço só é "pronto" quando responde o que o consumidor vai pedir — não
quando a porta abre. Três decisões, cada uma nascida de uma falha medida:

**(a) tor — `Notify=healthy` + startup healthcheck.** O tor abre `:9050` ~13 s
antes de ter circuito; o `check_tor_proxy()` do SearXNG (requisição a
`check.torproject.org/api/ip` via SOCKS, `searx/network/network.py`) derruba o
processo se essa requisição estoura. O diagnóstico inicial — `nc -z` como health
— só provava porta aberta. Hoje:

```ini
Notify=healthy
HealthStartupCmd=curl -sf -m 8 -o /dev/null --socks5-hostname 127.0.0.1:9050 https://check.torproject.org/api/ip
HealthStartupInterval=5s
HealthStartupRetries=24
HealthStartupSuccess=1
HealthCmd=nc -z 127.0.0.1 9050 || exit 1
HealthOnFailure=kill
```

O startup probe (equivalente ao `startupProbe` do Kubernetes, `podman-container.unit(5)`)
roda só durante o bootstrap; o probe regular volta a ser barato e local. READY=1
sai no primeiro circuito funcional, e o `After=mesh-tor.service` do SearXNG passa
a esperar por isso de verdade.

**(b) searxng — startup probe HTTP.** O `HealthInterval=30s` somava até 30 s de
latência gratuita sobre uma aplicação que responde em ~3 s; o startup probe de 3 s
elimina essa janela. O `After=` com o tor (agora notify) garante a ordem: no boot
antigo o searxng morria com `Invalid network configuration` e só voltava pelo
`RestartSec=10s` (`NRestarts=1`); hoje sobe uma vez (`NRestarts=0`).

**(c) estado medido (subida a frio, stop nos dois + `start mesh-searxng`)**

| versão | até `Started mesh-searxng` | reinícios |
|---|---|---|
| `1b45e4a` (tuning de restart, health de porta) | ~70 s | 1 |
| `b5acb5c` (circuito + notify, `HealthStartPeriod=60s`) | ~72 s | 0 |
| startup probes (atual) | **19 s** | 0 |

O custo frio real é o bootstrap do tor (~35–40 s); o resto era política de probe.

## 4. Verificação

`ujust kb verify-e2e` roda 13 checagens contra a pilha ao vivo: `/health` do
chat, catálogo OPDS do Kiwix, `/health` do Martin **+ tile vetorial real**
(`pernambuco-agreste-rmr/13/3267/4286`, Belo Jardim) **+ glyphs**
(`font/Noto Sans Regular/0-255`, seguindo o redirect do Martin), `/healthz` do
openzim, `/json` do recoll no host, `mesh-tor` **saudável por circuito** (não por
porta), recusa de exposição remota do openzim e os quatro caminhos internos do
`dx-stack` (`openzim`, `kiwix`, `recoll`, `llama`).

Por que tile e glyph, e não só `/health`: o Martin responde 200 com o PMTiles
ilegível — o mapa sai em branco. E o health de porta do tor respondia 200 com o
proxy inutilizável. Healthcheck que não exercita o caminho do consumidor não é
verificação, é ruído verde.

## 5. Conteúdo e atualização

| comando | efeito |
|---|---|
| `ujust kb zim-fetch <preset>` | presets curados (`wiki-pt-mini`, `archwiki`, `mdn`, `python`, …) ou busca no OPDS `library.kiwix.org` |
| `ujust kb zim-update [--dry-run]` | revalida os 15 ZIMs contra o OPDS e re-sincroniza a `library.xml` |
| `ujust kb zim-sync` | regenera `/var/srv/kb/zim/library.xml` em formato OPDS via `kb-library-sync`/`kiwix-manage` (o Kiwix recarrega sozinho via `--monitorLibrary`) |
| `ujust kb maps-fetch <preset\|--bbox …\|url>` | extrai região de PMTiles por HTTP Range (Protomaps daily), reinicia o Martin |
| `ujust kb backup [dest]` | tarball enxuto (`zstd` se houver) de `chat` + `library.xml`; ZIMs/PMTiles ficam fora |

O kit atual é "vital de pegada mínima": 12 DevDocs compactos (~29 MiB) + 3
referências grandes, ~2,3 GiB no total — ~1,2% de `/var`, que precisa manter
10–15% de folga.

O Kiwix 4 removeu o formato XML legado de biblioteca; `library.xml` agora é um
feed OPDS gerado por `kiwix-manage` (via `/usr/libexec/kb-library-sync`). Um host
que ainda tenha o XML antigo é migrado automaticamente antes de `kb-kiwix`
subir (`ujust kb up`) ou por `ujust kb zim-sync`.

## 6. Armadilhas registradas

- **Kiwix 4 não lê o `library.xml` legado.** O formato antigo
  (`<library version="1.0">`) faz `kiwix-serve` sair com erro; o seed do
  `tmpfiles.d` e o `dx-svc` já usam OPDS, e `kb-library-sync` reconstrói o
  arquivo a partir dos ZIMs quando detecta o formato antigo. Não volte a semear
  `<library>` manualmente.
- **Healthcheck de porta não é readiness.** Vale para tor (circuito) e para
  qualquer serviço cujo consumidor valida algo além do socket.
- **`After=` só ordena de verdade quando a unidade é `notify`.** Sem
  `Notify=healthy`, o systemd considera pronto no spawn do processo, e a ordem
  vira coincidência de milissegundos.
- **Startup probe ≠ `HealthStartPeriod`.** O start period é carência (falhas não
  contam); o startup probe é o gate, com intervalo curto e READY só no sucesso.
- **`HealthOnFailure=kill` integra com systemd**: container doente vira restart,
  em vez de proxy morto servindo erro.
- **Martin é distroless**: sem shell/curl, não há `HealthCmd`; a prova é externa
  (`verify-e2e`) e o `Restart=on-failure` cobre o resto.
- **Martin redireciona** `/font/<stack>/<range>.pbf` → `/font/<stack>/<range>`
  (301); checar sem `-L` valida o redirect, não os bytes.
- **SearXNG valida o tor no boot, não por busca.** Um searxng que sobe antes do
  circuito crash-loopa até o tor ficar pronto — ordenar é mais barato que
  reiniciar.
- **Consulta full-text não é healthcheck.** `recoll /json?query=…` levou **17 s**
  logo depois de um boot (indexação em andamento), com o endpoint vivo e
  respondendo 200 em 0,8 s sem query. Verificação usa `/json` sem query; quem
  mede latência de busca precisa de um índice parado.
- **Open WebUI `slim` quebra RAG** (503, `open-webui#36343`); a pilha usa a
  imagem standard.

## 7. Limites conhecidos

- KB fora do boot por política (acima) — scripts que a consomem precisam de
  `ensure` com orçamento frio (o `mesh-search` paga `MESH_SEARXNG_COLD_TIMEOUT`).
- `kb-openzim-mcp` sem autenticação: local-only, nunca exposto.
- Nenhum dos serviços tem HA ou retenção: o backup enxuto + os ZIMs rebaixáveis
  do OPDS são a recuperação.
