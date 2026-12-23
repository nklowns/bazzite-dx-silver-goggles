# vim: set ft=make :
# ==============================================================================
# GROUP: services — Offline Knowledge Base Stack (Open WebUI, Kiwix, Martin, OpenZIM MCP)
#
# Common lifecycle (up/down/restart/status/logs/remote/boot/prefetch) delegates
# to /usr/libexec/dx-svc. Domain-specific ZIM management lives here.
# ==============================================================================

# Gerenciar Knowledge Base offline (chat/kiwix/maps/openzim-mcp). Opções: status | up [svc] | down [svc] | restart [svc] | logs <svc> | remote <on|off|status> [svc] | boot <on|off|status> <svc> | prefetch [svc] | zim-sync | zim-list | zim-fetch [preset|query|url] | zim-update [--dry-run] | maps-fetch [url] | backup [dest] | verify-e2e
[group('services')]
kb ACTION="" *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    DX_SVC="/usr/libexec/dx-svc"
    [[ -x "$DX_SVC" ]] || DX_SVC="{{ justfile_directory() }}/../system/usr/libexec/dx-svc"
    ZIM_FETCH="/usr/bin/kb-zim-fetch"
    [[ -x "$ZIM_FETCH" ]] || ZIM_FETCH="{{ justfile_directory() }}/../system/usr/bin/kb-zim-fetch"
    MAPS_FETCH="/usr/bin/kb-maps-fetch"
    [[ -x "$MAPS_FETCH" ]] || MAPS_FETCH="{{ justfile_directory() }}/../system/usr/bin/kb-maps-fetch"
    ZIM_DIR="/var/srv/kb/zim"
    MAPS_DIR="/var/srv/kb/maps"
    OPT="{{ ACTION }}"
    if [[ -z "$OPT" ]]; then
        if [[ -t 0 && -t 1 ]] && command -v ugum >/dev/null 2>&1; then
            OPT="$(ugum choose --header "Knowledge Base (KB Stack):" \
                "status" "up" "down" "restart" "logs" "remote" "boot" "prefetch" "zim-fetch" "zim-update" "zim-sync" "zim-list" "maps-fetch" "backup" "verify-e2e")" || exit 0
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
            for s in kb-chat kb-kiwix kb-maps kb-openzim-mcp; do
                "$DX_SVC" status "$s"
                echo
            done
        fi
        ;;
    up) "$DX_SVC" up "${1:-kb}" ;;
    down) "$DX_SVC" down "${1:-kb}" ;;
    restart) "$DX_SVC" restart "${1:-kb-kiwix}" ;;
    logs) exec "$DX_SVC" logs "${1:-}" ;;
    prefetch) "$DX_SVC" prefetch "${1:-kb}" ;;
    remote)
        sub="${1:-status}"
        svc="${2:-}"
        if [[ -n "$svc" ]]; then
            "$DX_SVC" remote "$sub" "$svc"
        else
            "$DX_SVC" remote "$sub" kb-chat
            "$DX_SVC" remote "$sub" kb-kiwix
            "$DX_SVC" remote "$sub" kb-maps
        fi
        ;;
    boot)
        sub="${1:-status}"
        svc="${2:-}"
        "$DX_SVC" boot "$sub" "$svc"
        ;;
    zim-list)
        if [[ ! -d "$ZIM_DIR" ]]; then
            echo "❌ $ZIM_DIR não existe — verifique: systemctl status bazzite-dx-groups.service" >&2
            exit 1
        fi
        shopt -s nullglob
        zims=("$ZIM_DIR"/*.zim)
        if [[ ${#zims[@]} -eq 0 ]]; then
            echo "ℹ️  Nenhum arquivo .zim em $ZIM_DIR."
            echo "   Baixe arquivos em https://library.kiwix.org/ e salve em $ZIM_DIR, depois rode: ujust kb zim-sync"
        else
            ls -lh "${zims[@]}"
        fi
        ;;
    zim-sync)
        if [[ ! -d "$ZIM_DIR" ]]; then
            echo "❌ $ZIM_DIR não existe — verifique: systemctl status bazzite-dx-groups.service" >&2
            exit 1
        fi
        UNIT_FILE="/etc/containers/systemd/users/kb-kiwix.container"
        [[ -f "$UNIT_FILE" ]] || UNIT_FILE="{{ justfile_directory() }}/../system/etc/containers/systemd/users/kb-kiwix.container"
        KIWIX_IMG="$(grep -m1 '^Image=' "$UNIT_FILE" | cut -d= -f2-)"
        shopt -s nullglob
        zims=("$ZIM_DIR"/*.zim)
        tmp_lib="$ZIM_DIR/.library.xml.tmp"
        rm -f "$tmp_lib"
        if [[ ${#zims[@]} -eq 0 ]]; then
            printf '<library version="1.0"></library>\n' > "$tmp_lib"
            mv -f "$tmp_lib" "$ZIM_DIR/library.xml"
            echo "📚 library.xml atualizado (0 arquivos .zim em $ZIM_DIR)."
        else
            args=()
            for z in "${zims[@]}"; do
                args+=("/data/$(basename "$z")")
            done
            podman run --rm --user 0:0 --entrypoint kiwix-manage \
                -v "$ZIM_DIR:/data:rw" \
                "$KIWIX_IMG" \
                /data/.library.xml.tmp add "${args[@]}"
            mv -f "$tmp_lib" "$ZIM_DIR/library.xml"
            echo "📚 library.xml atualizado com ${#zims[@]} arquivo(s) .zim (kiwix-serve recarrega via --monitorLibrary)."
        fi
        ;;
    zim-fetch)
        if [[ ! -d "$ZIM_DIR" ]]; then
            echo "❌ $ZIM_DIR não existe — verifique: systemctl status bazzite-dx-groups.service" >&2
            exit 1
        fi
        "$ZIM_FETCH" "$@"
        # Re-index library.xml automatically unless this was a listing/search/dry-run
        if [[ $# -gt 0 && "$1" != "--presets" && "$1" != "--search" && "$1" != "-h" && "$1" != "--help" && " $* " != *" --dry-run "* ]]; then
            ujust kb zim-sync
        fi
        ;;
    maps-fetch)
        if [[ ! -d "$MAPS_DIR" ]]; then
            echo "❌ $MAPS_DIR não existe — verifique: systemctl status bazzite-dx-groups.service" >&2
            exit 1
        fi
        "$MAPS_FETCH" "$@"
        if [[ $# -gt 0 && "$1" != "list" && "$1" != "--presets" && "$1" != "-h" && "$1" != "--help" && " $* " != *" --dry-run "* ]]; then
            if systemctl --user is-active --quiet kb-maps.service 2>/dev/null; then
                systemctl --user restart kb-maps.service
                echo "🔄 kb-maps reiniciado para carregar os mapas atualizados."
            fi
        fi
        ;;
    zim-update)
        if [[ ! -d "$ZIM_DIR" ]]; then
            echo "❌ $ZIM_DIR não existe — verifique: systemctl status bazzite-dx-groups.service" >&2
            exit 1
        fi
        "$ZIM_FETCH" --update "$@"
        if [[ " $* " != *" --dry-run "* ]]; then
            ujust kb zim-sync
        fi
        ;;
    backup)
        if [[ ! -d /var/srv/kb/chat ]]; then
            echo "❌ /var/srv/kb/chat não existe." >&2
            exit 1
        fi
        dest_dir="${1:-$HOME/.local/share/kb-backups}"
        mkdir -p "$dest_dir"
        chmod 0700 "$dest_dir"
        ts="$(date +%Y%m%d-%H%M%S)"
        if command -v zstd >/dev/null 2>&1; then
            archive="$dest_dir/kb-state-${ts}.tar.zst"
            tar --zstd -cf "$archive" -C /var/srv/kb chat zim/library.xml 2>/dev/null || tar --zstd -cf "$archive" -C /var/srv/kb chat
        else
            archive="$dest_dir/kb-state-${ts}.tar.gz"
            tar -czf "$archive" -C /var/srv/kb chat zim/library.xml 2>/dev/null || tar -czf "$archive" -C /var/srv/kb chat
        fi
        chmod 0600 "$archive"
        echo "✅ Backup enxuto salvo em $archive ($(du -h "$archive" | cut -f1)) — ZIMs/PMTiles excluídos (CACHEDIR.TAG)."
        ;;
    verify-e2e)
        rc=0
        echo "=== 🔍 KB Stack E2E Verification ==="
        check_step() {
            local label="$1"
            shift
            if "$@" >/dev/null 2>&1; then
                printf '  ✔ %s\n' "$label"
            else
                printf '  ❌ %s\n' "$label" >&2
                rc=1
            fi
        }
        check_step "kb-chat (:61380) /health" curl -sf -m 5 http://127.0.0.1:61380/health
        check_step "kb-kiwix (:61381) OPDS catalog" curl -sf -m 5 http://127.0.0.1:61381/catalog/v2/entries
        check_step "kb-maps (:61382) /health" curl -sf -m 5 http://127.0.0.1:61382/health
        # A health endpoint can be green while the PMTiles source is unreadable
        # (missing extract, style/font 404 falls back to a blank map). Fetch a real
        # vector tile from the shipped extract; skipped when that extract is absent.
        if [[ -f "$MAPS_DIR/pernambuco-agreste-rmr.pmtiles" ]]; then
            check_step "kb-maps tile pernambuco-agreste-rmr/13/3267/4286 (Belo Jardim)" \
                curl -sf -m 8 -o /dev/null http://127.0.0.1:61382/pernambuco-agreste-rmr/13/3267/4286
            # Without glyphs every label on the map renders as nothing; Martin
            # 301-redirects the versioned path to the canonical stack name, so
            # follow it (-L) or the check passes on a redirect, not on bytes.
            check_step "kb-maps glyphs (Noto Sans Regular 0-255)" \
                curl -sfL -m 8 -o /dev/null "http://127.0.0.1:61382/font/Noto%20Sans%20Regular/0-255"
        fi
        check_step "kb-openzim-mcp (:61388) /healthz" curl -sf -m 5 http://127.0.0.1:61388/healthz
        if systemctl --user is-active --quiet mesh-recoll.service 2>/dev/null; then
            # `/json` without a query, not `?query=harness`: a real query cost 17 s
            # while recoll was indexing (measured 2026-12-14, right after a boot),
            # so gating on it makes verification race the indexer. That the
            # endpoint answers JSON is the contract worth asserting here.
            check_step "mesh-recoll (:61389) /json host-side" curl -sf -m 8 -o /dev/null http://127.0.0.1:61389/json
        fi
        # tor binds :9050 long before it has a circuit, so a live unit proves
        # nothing: the container's health check is the SOCKS request that
        # searxng itself makes at startup. Unhealthy here means searxng can only
        # survive by crash-looping.
        if systemctl --user is-active --quiet mesh-tor.service 2>/dev/null; then
            check_step "mesh-tor health (SOCKS circuit, not just :9050)" \
                bash -c 'podman inspect mesh_tor | jq -e ".[0].State.Health.Status == \"healthy\""'
        fi
        check_step "kb-openzim-mcp remote hard-refused (local-only)" bash -c "! '$DX_SVC' remote on openzim-mcp 2>/dev/null"
        if podman container exists kb_chat 2>/dev/null; then
            check_step "kb_chat -> openzim-mcp:8000/healthz (dx_stack)" \
                podman exec kb_chat python3 -c "import urllib.request; urllib.request.urlopen('http://openzim-mcp:8000/healthz', timeout=5)"
            check_step "kb_chat -> kiwix:8080/ (dx_stack)" \
                podman exec kb_chat python3 -c "import urllib.request; urllib.request.urlopen('http://kiwix:8080/', timeout=5)"
            # recoll_local_search is useless if the container cannot reach the index;
            # the alias 'recoll' lives on dx-stack.network, not on the host port.
            # Query-less /json: a real query costs seconds when the index is busy
            # (measured 17 s for 'harness' after a reboot), which would turn a
            # readiness check into a timeout lottery.
            check_step "kb_chat -> recoll:8080/json (dx_stack, recoll_local_search)" \
                podman exec kb_chat python3 -c "import json,urllib.request; assert json.load(urllib.request.urlopen('http://recoll:8080/json', timeout=10))"
            if systemctl --user is-active --quiet llama-swap.service 2>/dev/null; then
                check_step "kb_chat -> llama:8080/v1/models (dx_stack)" \
                    podman exec kb_chat python3 -c "import urllib.request; urllib.request.urlopen('http://llama:8080/v1/models', timeout=5)"
            fi
        fi
        exit "$rc"
        ;;
    help | -h | --help)
        echo "Uso: ujust kb <status|up [svc]|down [svc]|restart [svc]|logs <svc>|remote <on|off|status> [svc]|boot <on|off|status> <svc>|prefetch [svc]|zim-fetch [preset|query|url]|zim-update [--dry-run]|zim-sync|zim-list|maps-fetch [url]|backup [dest]|verify-e2e>"
        ;;
    *)
        echo "❌ Ação desconhecida para kb: '$OPT'" >&2
        exit 64
        ;;
    esac
