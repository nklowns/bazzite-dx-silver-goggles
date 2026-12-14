# vim: set ft=make :
# ==============================================================================
# GROUP: services — Offline Knowledge Base Stack (Open WebUI, Kiwix, Martin, OpenZIM MCP)
#
# Common lifecycle (up/down/restart/status/logs/remote/boot/prefetch) delegates
# to /usr/libexec/dx-svc. Domain-specific ZIM management lives here.
# ==============================================================================

# Gerenciar Knowledge Base offline (chat/kiwix/maps/openzim-mcp). Opções: status | up [svc] | down [svc] | restart [svc] | logs <svc> | remote <on|off|status> [svc] | boot <on|off|status> <svc> | prefetch [svc] | zim-sync | zim-list | zim-fetch [preset|query|url] | maps-fetch [url]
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
                "status" "up" "down" "restart" "logs" "remote" "boot" "prefetch" "zim-fetch" "zim-sync" "zim-list" "maps-fetch")" || exit 0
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
    help | -h | --help)
        echo "Uso: ujust kb <status|up [svc]|down [svc]|restart [svc]|logs <svc>|remote <on|off|status> [svc]|boot <on|off|status> <svc>|prefetch [svc]|zim-fetch [preset|query|url]|zim-sync|zim-list|maps-fetch [url]>"
        ;;
    *)
        echo "❌ Ação desconhecida para kb: '$OPT'" >&2
        exit 2
        ;;
    esac
