# vim: set ft=make :
# ==============================================================================
# GROUP: services — llama-swap + llama.cpp CUDA (:61383)
#
# Common lifecycle (up/down/restart/status/logs/boot/prefetch) delegates
# to /usr/libexec/dx-svc. Domain-specific actions live here.
# ==============================================================================

# Gerenciar llama-swap (CUDA OpenAI API :61383). Opções: status | up | down | restart | logs | boot | prefetch | unload | models-fetch | fit | which | advisor
[group('services')]
llama ACTION="" *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    DX_SVC="/usr/libexec/dx-svc"
    [[ -x "$DX_SVC" ]] || DX_SVC="{{ justfile_directory() }}/../system/usr/libexec/dx-svc"
    OPT="{{ ACTION }}"
    if [[ -z "$OPT" ]]; then
        if [[ -t 0 && -t 1 ]] && command -v ugum >/dev/null 2>&1; then
            "$DX_SVC" status llama
            echo
            OPT="$(ugum choose --header "llama-swap (RTX 3060 6GB):" \
                "status" "up" "down" "restart" "unload" "logs" "boot" "prefetch" \
                "models-fetch" "fit" "which" "advisor")" || exit 0
        else
            OPT="status"
        fi
    fi

    case "$OPT" in
    status)
        "$DX_SVC" status llama
        CFG="$HOME/.config/llama-swap/config.yaml"
        printf '%-14s %s\n' "config:" "$([[ -e "$CFG" ]] && readlink -f "$CFG" || echo 'ausente (ujust llama up cria)')"
        if systemctl --user is-active --quiet llama-swap.service 2>/dev/null; then
            curl -s -m 5 http://127.0.0.1:61383/v1/models | jq -r '"modelos:       " + ([.data[].id] | join(", "))' 2>/dev/null || true
            curl -s -m 5 http://127.0.0.1:61383/running | jq -r '"carregado:     " + ([.running[]? | "\(.model) (\(.state))"] | join(", ") | if . == "" then "nenhum" else . end)' 2>/dev/null || true
        fi
        llama-models-fetch --list 2>/dev/null | sed 's/^/pesos:         /' || true
        ;;
    up)
        "$DX_SVC" up llama {{ ARGS }}
        curl -s -m 5 http://127.0.0.1:61383/v1/models | jq -r '"   modelos: " + ([.data[].id] | join(", "))' 2>/dev/null || true
        ;;
    down) "$DX_SVC" down llama ;;
    restart) "$DX_SVC" restart llama ;;
    logs) exec "$DX_SVC" logs llama ;;
    prefetch) "$DX_SVC" prefetch llama ;;
    boot)
        sub="${1:-status}"
        "$DX_SVC" boot "$sub" llama
        ;;
    unload | vram-purge)
        if systemctl --user is-active --quiet llama-swap.service 2>/dev/null; then
            curl -s -m 30 -X POST http://127.0.0.1:61383/api/models/unload -o /dev/null && echo "🧹 llama-swap: modelos descarregados."
        else
            echo "ℹ️  llama-swap já está parado."
        fi
        nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>/dev/null | sed 's/^/   VRAM: /' || true
        ;;
    models-fetch)
        llama-models-fetch {{ ARGS }}
        ;;
    fit)
        if command -v llmfit >/dev/null 2>&1; then
            llmfit {{ ARGS }}
        elif command -v uvx >/dev/null 2>&1; then
            uvx llmfit {{ ARGS }}
        else
            echo "❌ Nem llmfit nem uvx encontrados." >&2
            exit 1
        fi
        ;;
    which)
        if command -v whichllm >/dev/null 2>&1; then
            whichllm {{ ARGS }}
        elif command -v uvx >/dev/null 2>&1; then
            uvx whichllm@latest {{ ARGS }}
        else
            echo "❌ Nem whichllm nem uvx encontrados." >&2
            exit 1
        fi
        ;;
    advisor)
        cat <<'EOF'
    ================================================================================
    🧠 DIRETRIZES DE LLM: DELL G15 5520 (RTX 3060 6GB + 64GB DDR5 + i7-12700H)
    Backend: llama-swap + llama.cpp CUDA — ujust llama up
    ================================================================================
    • 4B híbrido denso (Qwen3.5-4B Q4_K_M): tudo na VRAM, ~80-114 tok/s, 48k ctx.
    • 35B MoE experts na CPU (Qwen3.6-35B-A3B Q4_K): --n-cpu-moe 40, KV q8_0 na GPU,
      --moe-cache-mib 1024 --moe-cache-cpu-share 0.99, 128k ctx (~114k efetivo), ~5.1 GiB VRAM.
    • Regras: CUDA (não Vulkan), KV q8_0 + -fa on, -t 6 -C 0x555 (sem --cpu-strict), -np 1 explícito.
    • Ferramentas: ujust llama fit | ujust llama which | ujust llama models-fetch
    ================================================================================
    EOF
        ;;
    help | -h | --help)
        echo "Uso: ujust llama <status|up|down|restart|logs|boot <on|off|status>|prefetch|unload|models-fetch|fit|which|advisor>"
        ;;
    *)
        echo "❌ Ação desconhecida para llama: '$OPT'" >&2
        exit 64
        ;;
    esac
