# vim: set ft=make :
# ==============================================================================
# GROUP: services — Agent Mesh (SearXNG, Vane, Recoll, Tor, I2P, Trawl, Lightpanda)
#
# Common lifecycle delegates to /usr/libexec/dx-svc. Domain-specific actions
# (canary, recoll-index, vane-llama-sync, cdp-matrix) live here.
# ==============================================================================

# Gerenciar Agent Mesh. Opções: status | up [svc] | down [svc] | logs <svc> | remote <on|off|status> [svc] | boot <on|off|status> <svc> | prefetch [svc] | canary | recoll-index | vane-llama-sync | cdp-matrix
[group('services')]
mesh ACTION="" *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    DX_SVC="/usr/libexec/dx-svc"
    [[ -x "$DX_SVC" ]] || DX_SVC="{{ justfile_directory() }}/../system/usr/libexec/dx-svc"
    OPT="{{ ACTION }}"
    if [[ -z "$OPT" ]]; then
        if [[ -t 0 && -t 1 ]] && command -v ugum >/dev/null 2>&1; then
            OPT="$(ugum choose --header "Agent Mesh:" \
                "status" "up" "down" "logs" "remote" "prefetch" \
                "canary" "recoll-index" "vane-llama-sync" "cdp-matrix")" || exit 0
        else
            OPT="status"
        fi
    fi

    # shellcheck disable=SC2086
    set -- {{ ARGS }}
    case "$OPT" in
    status)
        if [[ -n "${1:-}" ]]; then
            "$DX_SVC" status "$1"
        else
            for s in searxng tor i2p recoll vane lightpanda trawl warp; do
                "$DX_SVC" status "$s"
                echo
            done
            ujust mesh cdp-matrix
        fi
        ;;
    up) "$DX_SVC" up "${1:-mesh}" ;;
    down) "$DX_SVC" down "${1:-mesh}" ;;
    restart) "$DX_SVC" restart "${1:-searxng}" ;;
    logs) exec "$DX_SVC" logs "${1:-}" ;;
    prefetch) "$DX_SVC" prefetch "${1:-mesh}" ;;
    remote)
        sub="${1:-status}"
        svc="${2:-}"
        if [[ -n "$svc" ]]; then
            "$DX_SVC" remote "$sub" "$svc"
        else
            "$DX_SVC" remote "$sub" searxng
            "$DX_SVC" remote "$sub" vane
        fi
        ;;
    boot)
        sub="${1:-status}"
        svc="${2:-}"
        "$DX_SVC" boot "$sub" "$svc"
        ;;
    recoll-index)
        INDEXER="/usr/libexec/bazzite-dx-recoll-index"
        [[ -x "$INDEXER" ]] || INDEXER="{{ justfile_directory() }}/../system/usr/libexec/bazzite-dx-recoll-index"
        "$INDEXER" "$@"
        echo "✅ Indexação incremental concluída."
        ;;
    vane-llama-sync)
        VANE="http://127.0.0.1:61385"
        MODELS="$(curl -sf -m 5 http://127.0.0.1:61383/v1/models)" || { echo "❌ llama-swap não responde (ujust llama up)" >&2; exit 1; }
        CFG="$(curl -sf -m 5 "$VANE/api/config")" || { echo "❌ Vane não responde (ujust mesh up vane)" >&2; exit 1; }
        PID="$(jq -r '.values.modelProviders[] | select(.type=="openai") | .id' <<<"$CFG" | head -1)"
        [[ -n "$PID" ]] || { echo "❌ Vane sem provider OpenAI." >&2; exit 1; }
        jq -r '.data[] | "\(if .meta.llamaswap.task == "embedding" then "embedding" else "chat" end) \(.id)"' <<<"$MODELS" | while read -r kind id; do
            if jq -e --arg id "$id" --arg k "$kind" '.values.modelProviders[] | select(.type=="openai")
                | (if $k=="embedding" then .embeddingModels else .chatModels end) | any(.key==$id)' <<<"$CFG" >/dev/null; then
                echo "  = $kind $id"
            else
                jq -n --arg id "$id" --arg k "$kind" '{key:$id, name:($id+" (llama-swap)"), type:$k}' |
                    curl -sf -m 10 -X POST "$VANE/api/providers/$PID/models" -H 'Content-Type: application/json' -d @- >/dev/null
                echo "  + $kind $id"
            fi
        done
        echo "✅ Vane sincronizado com o llama-swap."
        ;;
    canary)
        SEARXNG_URL="http://127.0.0.1:61387"
        if ! curl -sf "$SEARXNG_URL/healthz" >/dev/null 2>&1; then
            echo "❌ SearXNG não responde em $SEARXNG_URL. Rode 'ujust mesh up searxng'." >&2
            exit 1
        fi
        echo "=== 🐤 SEARXNG ENGINES CANARY TEST ==="
        printf "%-18s | %-10s | %-8s | %s\n" "MOTOR" "STATUS" "TEMPO" "RESULTADOS"
        echo "-----------------------------------------------------------------"
        test_engine() {
            local name="$1" query="${2:-linux kernel}" start_ts end_ts elapsed resp count unresp
            start_ts="$(date +%s%3N)"
            resp="$(curl -s -m 12 -G "$SEARXNG_URL/search" --data-urlencode "q=${query}" -d "format=json" --data-urlencode "engines=${name}" 2>/dev/null || echo "{}")"
            end_ts="$(date +%s%3N)"
            elapsed=$((end_ts - start_ts))
            count="$(jq -r '((.results // []) | length) + ((.infoboxes // []) | length)' <<<"$resp" 2>/dev/null || echo "0")"
            unresp="$(jq -r 'if .unresponsive_engines then (.unresponsive_engines | map(.[0]) | join(",")) else "" end' <<<"$resp" 2>/dev/null || echo "")"
            if [[ "$count" -gt 0 ]]; then
                printf "%-18s | \033[32m%-10s\033[0m | %-6dms | %d resultados\n" "$name" "OK" "$elapsed" "$count"
            elif [[ "$unresp" == *"$name"* ]]; then
                printf "%-18s | \033[31m%-10s\033[0m | %-6dms | BLOQUEADO / ERRO\n" "$name" "FALHA" "$elapsed"
            else
                printf "%-18s | \033[33m%-10s\033[0m | %-6dms | 0 resultados (vazio)\n" "$name" "AVISO" "$elapsed"
            fi
        }
        test_engine "brave"
        test_engine "google cse"
        test_engine "duckduckgo"
        test_engine "bing"
        test_engine "yandex" "локальный LLM"
        test_engine "naver" "로컬 LLM"
        test_engine "wikipedia"
        test_engine "github" "antigravity"
        test_engine "arxiv" "quantum computing"
        test_engine "openalex" "quantum computing"
        test_engine "hackernews" "antigravity"
        test_engine "lemmy posts" "linux"
        test_engine "marginalia" "personal computers"
        test_engine "mwmbl" "open source"
        test_engine "zenn" "LLM"
        test_engine "qiita" "LLM"
        test_engine "v2ex" "LLM"
        test_engine "opennet" "linux"
        echo "-----------------------------------------------------------------"
        ;;
    canary-warp)
        SEARXNG_URL="http://127.0.0.1:61387"
        if ! curl -sf "$SEARXNG_URL/healthz" >/dev/null 2>&1; then
            echo "❌ SearXNG não responde em $SEARXNG_URL. Rode 'ujust mesh up searxng'." >&2
            exit 1
        fi
        if ! systemctl --user is-active --quiet mesh-warp.service; then
            echo "⏳ Subindo mesh-warp.service sob demanda para o A/B..."
            # `start` blocks until the unit is READY (Notify=healthy + startup
            # healthcheck through the proxy), so no port polling is needed and
            # none is wanted: :40000 answers ~2 s before WARP carries traffic.
            systemctl --user start mesh-warp.service
        fi
        echo "=== ⚖️  A/B CANARY: DIRETO vs WARP (e Trawl shadow) ==="
        printf "%-18s | %-22s | %-22s\n" "ALVO" "DIRETO" "WARP / SHADOW"
        echo "---------------------------------------------------------------------"
        probe_sx() {
            local eng="$1" q="$2" t0 t1 ms resp cnt unresp
            t0="$(date +%s%3N)"
            resp="$(curl -s -m 14 -G "$SEARXNG_URL/search" --data-urlencode "q=${q}" -d "format=json" --data-urlencode "engines=${eng}" 2>/dev/null || echo "{}")"
            t1="$(date +%s%3N)"
            ms=$((t1 - t0))
            cnt="$(jq -r '((.results // []) | length) + ((.infoboxes // []) | length)' <<<"$resp" 2>/dev/null || echo "0")"
            unresp="$(jq -r 'if .unresponsive_engines then (.unresponsive_engines | map(.[0]) | join(",")) else "" end' <<<"$resp" 2>/dev/null || echo "")"
            if [[ "$cnt" -gt 0 ]]; then
                printf "OK (%2d, %4dms)" "$cnt" "$ms"
            elif [[ -n "$unresp" ]]; then
                printf "ERR (%4dms)" "$ms"
            else
                printf "0res (%4dms)" "$ms"
            fi
        }
        compare_pair() {
            local label="$1" direct_eng="$2" shadow_eng="$3" query="${4:-linux kernel}"
            local r_dir r_sh
            r_dir="$(probe_sx "$direct_eng" "$query")"
            r_sh="$(probe_sx "$shadow_eng" "$query")"
            printf "%-18s | %-22s | %-22s\n" "$label" "$r_dir" "$r_sh"
        }
        compare_pair "duckduckgo" "duckduckgo" "duckduckgo warp" "linux kernel"
        compare_pair "google cse" "google cse" "google cse warp" "linux kernel"
        compare_pair "naver" "naver" "naver warp" "로컬 LLM"
        compare_pair "v2ex" "v2ex" "v2ex warp" "LLM"
        compare_pair "stackoverflow" "stackoverflow" "stackoverflow trawl" "python asyncio"
        # Direct vs WARP probe on Reddit Pullpush API
        t0="$(date +%s%3N)"; code_d="$(curl -s -o /dev/null -w '%{http_code}' -m 8 'https://api.pullpush.io/reddit/search/submission/?q=linux&size=1' || echo 000)"; ms_d=$(($(date +%s%3N) - t0))
        t0="$(date +%s%3N)"; code_w="$(curl -s -o /dev/null -w '%{http_code}' -m 8 --socks5-hostname 127.0.0.1:40000 'https://api.pullpush.io/reddit/search/submission/?q=linux&size=1' || echo 000)"; ms_w=$(($(date +%s%3N) - t0))
        printf "%-18s | HTTP %-3s (%4dms)      | HTTP %-3s (%4dms)\n" "pullpush.io" "$code_d" "$ms_d" "$code_w" "$ms_w"
        echo "---------------------------------------------------------------------"
        ;;
    warp-rotate)
        if ! systemctl --user is-active --quiet mesh-warp.service; then
            # Blocks until ready (startup healthcheck through the proxy); polling
            # :40000 would return while the tunnel is still being established.
            systemctl --user start mesh-warp.service
        fi
        before="$(curl -s -m 8 --socks5-hostname 127.0.0.1:40000 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep -E '^(ip|warp|colo)=' | tr '\n' ' ' || true)"
        podman exec mesh_warp warp-cli --accept-tos disconnect >/dev/null 2>&1 || true
        sleep 1
        podman exec mesh_warp warp-cli --accept-tos connect >/dev/null 2>&1 || true
        sleep 2
        after="$(curl -s -m 8 --socks5-hostname 127.0.0.1:40000 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep -E '^(ip|warp|colo)=' | tr '\n' ' ' || true)"
        echo "WARP antes : ${before:-indisponível}"
        echo "WARP depois: ${after:-indisponível}"
        ;;
    trawl-warp)
        TRAWL_ENV="/var/srv/trawl/trawl.env"
        MODE="{{ ARGS }}"
        MODE="${MODE:-status}"
        case "$MODE" in
            on)
                mkdir -p /var/srv/trawl
                touch "$TRAWL_ENV"
                grep -vE '^PROXY_URL=' "$TRAWL_ENV" > "${TRAWL_ENV}.tmp" || true
                echo "PROXY_URL=socks5://warp:1080" >> "${TRAWL_ENV}.tmp"
                cat "${TRAWL_ENV}.tmp" > "$TRAWL_ENV" && rm -f "${TRAWL_ENV}.tmp"
                systemctl --user start mesh-warp.service
                systemctl --user restart mesh-trawl.service
                echo "✅ Trawl Tier 3 isolado via WARP (PROXY_URL=socks5://warp:1080)."
                ;;
            off)
                if [[ -f "$TRAWL_ENV" ]]; then
                    grep -vE '^PROXY_URL=socks5://warp:1080$' "$TRAWL_ENV" > "${TRAWL_ENV}.tmp" || true
                    cat "${TRAWL_ENV}.tmp" > "$TRAWL_ENV" && rm -f "${TRAWL_ENV}.tmp"
                fi
                systemctl --user restart mesh-trawl.service
                echo "✅ Trawl voltou ao egress direto (rollback concluído)."
                ;;
            status)
                if [[ -f "$TRAWL_ENV" ]] && grep -q '^PROXY_URL=socks5://warp:1080$' "$TRAWL_ENV"; then
                    echo "trawl-warp: ON (PROXY_URL=socks5://warp:1080)"
                else
                    echo "trawl-warp: OFF (egress direto)"
                fi
                ;;
            *)
                echo "Uso: ujust mesh trawl-warp <on|off|status>" >&2
                exit 64
                ;;
        esac
        ;;
    cdp-matrix)
        echo "=== 🌐 BROWSER AUTOMATION CDP MATRIX ==="
        check_port() {
            local name="$1" port="$2" profile="$3"
            if ss -tlnH "src 127.0.0.1 sport = :${port}" 2>/dev/null | grep -q .; then
                printf '  [✔] %-14s :%-5d ATIVO    (%s)\n' "$name" "$port" "$profile"
            else
                printf '  [ ] %-14s :%-5d inativo  (%s)\n' "$name" "$port" "$profile"
            fi
        }
        check_port "Google Chrome" 9222 "~/.config/google-chrome-cdp"
        check_port "Microsoft Edge" 9223 "~/.config/microsoft-edge-cdp"
        check_port "Mozilla Firefox" 9224 "~/.mozilla/firefox-cdp (--no-remote)"
        check_port "Lightpanda" 9225 "In-Memory Zig Headless (zero profile)"
        ;;
    verify-e2e)
        echo "=== ✅ AGENT MESH E2E INVARIANTS CHECK ==="
        fail=0
        pass() { printf '  [PASS] %s\n' "$1"; }
        err()  { printf '  [FAIL] %s\n' "$1"; fail=1; }

        if curl -sf http://127.0.0.1:61387/healthz >/dev/null 2>&1; then
            cfg="$(curl -s -m 8 http://127.0.0.1:61387/config)"
            shadow_leak="$(jq -r '[.engines[] | select((.categories | index("general")) and (.name | test("warp|trawl")))] | length' <<<"$cfg")"
            shadow_cnt="$(jq -r '[.engines[] | select((.categories | index("shadow")) and .enabled)] | length' <<<"$cfg")"
            brave_on="$(jq -r '[.engines[] | select(.name == "brave")][0].enabled // false' <<<"$cfg")"
            [[ "$shadow_leak" == "0" ]] && pass "SearXNG shadow isolation (general_has_shadow=0, active_shadows=$shadow_cnt)" || err "SearXNG shadow leaked into general ($shadow_leak)"
            [[ "$brave_on" == "true" ]] && pass "SearXNG Brave API enabled" || err "SearXNG Brave API disabled"
        else
            err "SearXNG offline on 127.0.0.1:61387"
        fi

        if curl -sf http://127.0.0.1:8191/health >/dev/null 2>&1; then
            t1="$(podman inspect mesh_trawl 2>/dev/null | jq -r '.[0].Config.Env[]?' | grep '^TIER1_TRANSPORT=' || true)"
            [[ "$t1" == "TIER1_TRANSPORT=wreq" ]] && pass "Trawl healthy ($t1)" || err "Trawl missing TIER1_TRANSPORT=wreq (got: ${t1:-none})"
        else
            err "Trawl offline on 127.0.0.1:8191"
        fi

        if grep -q 'LIGHTPANDA_DISABLE_TELEMETRY=true' /usr/bin/lightpanda 2>/dev/null; then
            pass "Lightpanda wrapper disables telemetry"
        else
            err "Lightpanda wrapper missing LIGHTPANDA_DISABLE_TELEMETRY=true"
        fi

        if systemctl --user cat mesh-warp.service 2>/dev/null | grep -q 'Wants=mesh-warp-sleep.timer' \
            && systemctl --user cat mesh-warp.service 2>/dev/null | grep -q 'SuccessExitStatus=137' \
            && systemctl --user cat mesh-warp-sleep.timer 2>/dev/null | grep -q 'OnActiveSec=1800'; then
            pass "mesh-warp.service auto-sleep wired (mesh-warp-sleep.timer, OnActiveSec=1800, clean stop)"
        else
            err "mesh-warp.service missing mesh-warp-sleep.timer auto-sleep wiring"
        fi

        if systemctl --user is-active --quiet mesh-recoll.service; then
            if curl -sf -m 8 "http://127.0.0.1:61389/json?query=test&page=1&highlight=0" >/dev/null 2>&1; then
                pass "Recoll paginated /json query healthy"
            else
                err "Recoll /json query failed"
            fi
        else
            pass "Recoll in standby (skipped)"
        fi

        exit "$fail"
        ;;
    help | -h | --help)
        echo "Uso: ujust mesh <status|up [svc]|down [svc]|restart [svc]|logs <svc>|remote <on|off|status> [svc]|boot <on|off|status> <svc>|prefetch [svc]|canary|canary-warp|warp-rotate|trawl-warp <on|off|status>|verify-e2e|recoll-index|vane-llama-sync|cdp-matrix>"
        ;;
    *)
        echo "❌ Ação desconhecida para mesh: '$OPT'" >&2
        exit 64
        ;;
    esac
