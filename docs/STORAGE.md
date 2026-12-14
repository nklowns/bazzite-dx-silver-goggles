# 💾 Storage — btrfs multi-device, swap e ciclo de vida dos GGUFs

O que este host tem, o que foi medido, como operar e o que **não** fazer. O layout de
partições não é acidente: é o resultado de aproveitar a partição do Windows depois de
apagá-la, e ele é mantido de propósito (§3). O swap em disco usa um swapfile cuja
restrição é **por extent**, não por filesystem (§4). O prune de pesos é guiado pelo
catálogo, não pelo `config.yaml` (§6).

## 1. Layout atual (medido em 2026-12-13)

| peça | tamanho | conteúdo |
|---|---|---|
| `nvme0n1` | 2 TB (Samsung 990 PRO) | GPT, 0,13 GiB não alocados |
| `nvme0n1p1` | 500 MiB | EFI (vfat) |
| `nvme0n1p2` | 500,25 GiB | **btrfs devid 2**, GPT `8300`, flags `hidden` + `no_automount`, nome vazio |
| `nvme0n1p5` | 1,86 GiB | `/boot` ext4 |
| `nvme0n1p6` | 1,33 TiB | **btrfs devid 1** |

Filesystem: `6209e4d1-1458-42b1-b5aa-2979976f3dfe`, `Data,single` + `Metadata,DUP`,
montado em `/var` (e `/` via composefs). Uso: **1,61 TiB usados**, 194,67 GiB livres.

| device | tamanho | data | metadata | não alocado |
|---|---|---|---|---|
| p6 | 1,33 TiB | 1,27 TiB | 48 GiB | 7 GiB |
| p2 | 500,25 GiB | 482 GiB | 10 GiB | 8,25 GiB |

Swap: `zram0` (62,5 GiB lógicos, prio **100**) + `/var/swap/swapfile` (8 GiB, prio **10**).
`systemd-oomd` ativo; `user-.slice.d/10-oomd-swap.conf` define `ManagedOOMSwap=kill`, então
pressão de swap também entra no critério de kill.

## 2. Linha do tempo — como o btrfs virou dois devices

O `journal.log` do Anaconda preserva o estado **antes** da instalação (2026-03-03):

| partição | tamanho | conteúdo |
|---|---|---|
| p1 | 500 MiB | EFI (Windows + Bazzite) |
| p2 | 128 MiB | MSR (Microsoft Reserved) |
| p3 | 500 GiB | **NTFS, Windows C:** (`60B43C6A…`) |
| p4 | 128 MiB | Recovery do Windows |
| p5 | 1,86 GiB | `/boot` ext4 (Bazzite) |
| p6 | 1,33 TiB | btrfs root (Bazzite) |

O instalador reformatou a p6 (a UUID mudou de `08ac8b19…` para `6209e4d1…`), mantendo o
dual-boot. Depois, as três partições do Windows foram apagadas e o intervalo exato delas
foi recriado como **uma** p2:

```
128 MiB (MSR) + 500 GiB (NTFS) + 128 MiB (recovery) = 500,25 GiB  ← tamanho atual da p2
```

A p2 foi então adicionada ao filesystem com `btrfs device add`, e recebeu `hidden` +
`no_automount` (o helper `udisks-ignore-root` da imagem também ignora membros do root
multi-device por `ID_FS_UUID`; as duas proteções convivem).

Não há registro do comando exato em histórico de shell, sessões de agente ou journal
(rotacionado). A prova é aritmética: o intervalo atual da p2 é exatamente a soma das três
partições antigas.

**Por que assim e não estendendo a p6:** a p5 (`/boot`) está **entre** a p2 e a p6. Não
existe `parted` que estenda a p6 para a esquerda por cima de uma partição montada; adicionar
o espaço liberado como segundo device foi a única forma de usar 100% do disco sem mover o
`/boot` ou reinstalar.

## 3. Dois devices é um problema? Não.

- `Data,single`: cada chunk mora em **um** device. Não é RAID0 (striping) nem RAID1
  (espelho). Não há redundância a perder — é um SSD só, e a falha do disco leva o fs
  inteiro de qualquer maneira.
- Os dois "devices" são **partições do mesmo NVMe**. O wear leveling é do controlador no
  disco físico; contar partições não muda endurance. NVMe não tem penalidade de seek.
- btrfs suporta multi-device; a imagem já trata o caso do udisks montar o root por cima de
  `/` (`99-udisks-ignore-root.rules` + `udisks-ignore-root`).
- Custos reais: swapfile exige extents num device só (§4); `btrfs device remove` precisa de
  espaço no device restante (§5); balance/scrub operam por device.

## 4. Swap em disco

### 4.1 Por que existe

zram é tier de **velocidade** (comprimido, prio 100), não de capacidade. Quando o conjunto
incompressível enche, a próxima alocação é OOM kill. O swapfile de prioridade 10 é o
overflow: só é tocado depois do zram, e transforma o penhasco em degradação.

### 4.2 A restrição é por extent

O docs do btrfs é explícito:

> filesystem - must be only single device … It is possible to create swapfile on
> multi-device filesystem as long as the extents are on one device but this cannot be
> affected by user and depends on free space fragmentation and available unused space for
> new chunks.

O kernel (`btrfs_swap_activate`) compara o device de **cada extent map**; se dois extents
caem em devices diferentes:

```
BTRFS warning (device nvme0n1p6): swapfile must be on one device
swapon: /var/swap/swapfile: swapon failed: Argumento inválido
```

`btrfs inspect-internal map-swapfile` é o verificador barato: imprime
`ERROR: file stored on multiple devices` quando o arquivo não serve. Ele retorna exit 0
mesmo no erro — a checagem é pelo texto, não pelo código de saída.

### 4.3 Medição (2026-12-13)

Criar → verificar com `map-swapfile` → apagar → repetir, no fs de dois devices:

| tamanho | tentativas | resultado |
|---|---|---|
| 16 GiB | 8 + 12 (duas rodadas) | extents nos dois devices em todas |
| 12 GiB | 8 + 12 | extents nos dois devices em todas |
| **8 GiB** | **6** | single-device → `swapon` OK |
| 4 GiB | 3 | single-device → `swapon` OK |

Num segundo teste (script), o 8 GiB não saiu em 6 tentativas e o fallback de 4 GiB saiu na
3ª — a alocação depende da fragmentação do momento. Em filesystem de um device só, o
primeiro 16 GiB sempre passa.

**Lição de método:** o primeiro `swapon` falhou e a conclusão inicial foi "inviável". Era
errado: a restrição é por extent, e o docs previa o caso. Medir de novo com tamanhos
menores e verificação por extent resolveu.

### 4.4 Implementação

| peça | caminho | função |
|---|---|---|
| helper | `/usr/libexec/dx-swapfile-create` | cria `/var/swap/swapfile` tentando 16G → 8G → 4G → 2G (3/10/6/6 tentativas), verifica com `map-swapfile`, recria se o arquivo existente não for single-device, `chmod 0600` |
| oneshot | `/usr/lib/systemd/system/dx-swapfile-create.service` | roda o helper antes do `swap.target`, `DefaultDependencies=no`, `After=local-fs.target` |
| swap | `/usr/lib/systemd/system/var-swap-swapfile.swap` | `What=/var/swap/swapfile`, `Priority=10`, `Wants`/`After` do oneshot, `ConditionPathExists` do arquivo |
| ativação | `/usr/lib/systemd/system/swap.target.wants/var-swap-swapfile.swap` | symlink no `/usr` (sem `systemctl enable`) |

Se nenhum tamanho couber num device só, o helper remove o arquivo e sai 1; o `.swap` tem
`ConditionPathExists`, então é **skipado** em vez de falhar. Num boot normal o helper só
roda `map-swapfile` (dezenas de ms) e o `.swap` ativa o arquivo existente.

### 4.5 Verificação

```sh
swapon --show
sudo btrfs inspect-internal map-swapfile /var/swap/swapfile  # sem "ERROR" = serve
journalctl -k | grep -i swapfile                              # motivo de uma recusa
systemctl status var-swap-swapfile.swap dx-swapfile-create.service
```

### 4.6 Custos e limites

- **8 GiB, não 16:** o allocator só entregou 8 GiB em um device neste fs; 16/12 GiB não
  saíram em 8+12 tentativas cada. Dois swapfiles de 8 GiB (um por device) chegariam a
  16 GiB, mas dobram o impacto de manutenção — não adotado.
- **balance/scrub** pulam block groups que contêm extents do swap (o docs chama de impacto
  amplificado, "especially discouraged for root filesystem"). O efeito é limitado aos
  block groups tocados, mas eles podem conter dados de outros arquivos.
- **Snapshot** do subvolume com swapfile ativo falha; `/var` está no subvol 5 (root) e o
  host não usa snapshots de btrfs.
- Se o arquivo for apagado, a próxima criação pode cair em 4G ou 2G; o helper tenta de novo
  a cada boot, mas não há garantia de 8G.

### 4.7 Desligar / remover

```sh
sudo systemctl disable --now var-swap-swapfile.swap 2>/dev/null || sudo swapoff /var/swap/swapfile
sudo rm /var/swap/swapfile
# opcional: não recriar no boot (mask do oneshot)
sudo systemctl mask dx-swapfile-create.service
```

### 4.8 Alternativas descartadas

| alternativa | por quê não |
|---|---|
| swap sobre loop (`losetup` + arquivo) | funciona, mas swap-over-loop pode travar sob pressão (recursão do filesystem) em vez de matar um processo; desnecessário agora |
| `dm-linear` sobre a cauda da p2 | exigiria `btrfs resize` + mapping persistente; resolve, mas adiciona um device-mapper no boot para ganhar 8 GiB que o swapfile já dá |
| partição de swap real | exigiria encolher a p2 e editar a tabela com o fs montado; risco moderado para um ganho que o swapfile cobre |
| aceitar o penhasco de OOM | o swapfile de 8 GiB já reduz o risco sem mudar o layout |

## 5. Consolidar para um device ou partição única

**Para um fs de um device:** `btrfs device remove /dev/nvme0n1p2 /var` precisa que a p6
absorva os 482 GiB de dados da p2. A p6 tem 7 GiB livres; mesmo com `balance` liberando os
~190 GiB de chunks vazios, sobra apagar **~300 GiB**. Inventário dos maiores consumidores:

| caminho | tamanho |
|---|---|
| `~/.local/share/Steam` | 304 GiB |
| `~/.local/share/containers` | 185 GiB |
| `~/dev` | 181 GiB |
| `/var/srv/visual` | 160 GiB |
| `/var/srv/llama/gguf` (GGUF weights) | 127 GiB |
| `~/Downloads` | 80 GiB |
| podman reclaimable | ~115 GiB |

Mesmo depois da evacuação, a p2 não volta para a p6: a p5 (`/boot`) continua no meio. Ela
ficaria uma partição livre de 500 GiB (swap real, scratch ou segundo fs).

**Para uma partição única no disco inteiro:** só com wipe + reinstalação (p1 EFI, p2
`/boot`, p3 btrfs no resto). A imagem é declarativa, mas há ~1,6 TiB de dados para
backup/restore. Não é correção online.

**Decisão (2026-12-13): manter os dois devices.** O layout usa 100% do disco, não perde
redundância (não havia), e o único custo prático (extents do swap) está resolvido. Se um dia
reinstalar, nascer com uma partição só.

## 6. Prune de GGUF — guiado pelo catálogo

O critério antigo era "GGUF não referenciado no `config.yaml`". Isso é errado: doadores do
enxerto MTP, cópias de rollback e shards multipart são legitimamente não referenciados. No
disco de 2026-12-13, esse critério apontava **~83 GiB**; o correto aponta **29 GiB**.

Regra nova (`dx-svc prune`):

- só remove `status: retired` em `models/catalog.json`;
- `candidate` e `promoted` são preservados e listados;
- arquivo fora do catálogo é preservado e listado;
- catálogo ausente ou inválido **recusa** a classificação;
- shards `...-00001-of-00002.gguf` seguem o veredito do irmão (normalização do sufixo);
- `--gguf` só age junto com `--apply`; no TTY, o `ugum` lista apenas os retired.

Estado medido (dry-run de 2026-12-14, com o `dx-svc` novo já bootado):

```
Retired no catálogo — removíveis: 2 (29 GiB)
  15GiB  AtomicChat/LFM2.5-24B-A2B-Uncensored-GGUF/LFM2.5-24B-A2B-Uncensored-AD-Q4_K_M.gguf
  15GiB  ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
Preservados (candidate/promoted no catálogo): 11 (55 GiB)
Fora do catálogo (preservados): 2 (1,2 GiB) — registre no catálogo antes de remover:
  testing/rerankers/bge-reranker-v2-m3-Q8_0.gguf
  testing/rerankers/qwen3-reranker-0.6b-q8_0.gguf
```

Os dois rerankers fora do catálogo são deliberados: são pesos de teste do cross-encoder
(não têm persona), então o prune os preserva até que alguém decida registrá-los.

Operação:

```sh
ujust svc prune                 # dry-run: classifica e mostra os três grupos
ujust svc prune --apply         # interativo (ugum) para escolher retired
ujust svc prune --apply --gguf  # não interativo: remove todos os retired
```

Testes herméticos em `scripts/test-dx-svc.sh` cobrem classificação, recusa sem catálogo e
`--apply --gguf` removendo só retired. O host rebaseou para a imagem com o `dx-svc` novo em
2026-12-14; o dry-run acima é a execução real dele, não a do script de teste.

## 7. Runbook rápido

```sh
# layout e uso
sudo btrfs filesystem show /var
sudo btrfs device usage /var
sudo btrfs filesystem usage -T /var
sgdisk -p /dev/nvme0n1

# swap
swapon --show
sudo btrfs inspect-internal map-swapfile /var/swap/swapfile
sudo btrfs device stats /var

# recriar o swapfile se inválido/ausente
sudo /usr/libexec/dx-swapfile-create
sudo systemctl start var-swap-swapfile.swap
```

## 8. Referências

- btrfs docs — Swapfile: <https://btrfs.readthedocs.io/en/latest/Swapfile.html>
- kernel `fs/btrfs/inode.c` → `btrfs_swap_activate` (checagem por extent map)
- `btrfs-progs` ≥ 6.1 (`btrfs filesystem mkswapfile`, `inspect-internal map-swapfile`)
- systemd: `systemd.swap(5)`, `swap.target`, `systemd-oomd` (`ManagedOOMSwap`)
- evidência do layout: `/var/log/anaconda/journal.log` (2026-03-03)
- commits da imagem: `fbf393f` (swap + prune), `e105f1a` (revert do swap "inviável"),
  `e5c98cf` (retry medido), `b68bbfa` (units em `/usr`), `8740b01` (orçamento de tentativas)
