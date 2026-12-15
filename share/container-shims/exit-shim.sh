#!/usr/bin/env sh
# In-container copyet/pyet exit shim bound into interactive Apptainer sessions.
# Allows `pyet exit`, `pyet quit`, or `pyet unload` to exit the container cleanly.

set -eu

cmd="${1:-}"
shim_dir="$(dirname -- "$0")"

case "$cmd" in
    exit|quit|unload)
        # Mark intentional exit so host apptainer.sh maps SIGHUP(129)/SIGTERM(143) -> 0
        : > "${shim_dir}/.exited_by_shim" 2>/dev/null || true
        if [ -n "${PPID:-}" ] && [ "${PPID:-0}" -gt 1 ]; then
            kill -HUP "$PPID" 2>/dev/null || true
            kill -TERM "$PPID" 2>/dev/null || true
        fi
        exit 0
        ;;
    active|act)
        printf '| Inside copyet container: %s\n' "${COPYET_ACTIVE_MODULE:-unknown}"
        printf '| Image        : %s\n' "${COPYET_ACTIVE_ENV_PATH:-unknown}"
        printf '| Exit session : run "pyet exit" or "exit"\n'
        exit 0
        ;;
    -h|--help|help|"")
        printf '| Inside copyet container (%s)\n' "${COPYET_ACTIVE_MODULE:-unknown}"
        printf '| Available in-container commands:\n'
        printf '|   pyet exit | quit | unload   Exit the interactive container shell\n'
        printf '|   pyet active                 Show active container module info\n'
        exit 0
        ;;
    *)
        printf '| [WARN] Inside copyet container (%s): command "%s" is only available on the host.\n' \
            "${COPYET_ACTIVE_MODULE:-unknown}" "$cmd" >&2
        printf '| Run "pyet exit" (or "exit") to leave the container first.\n' >&2
        exit 1
        ;;
esac
