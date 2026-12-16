# shellcheck shell=bash
# Display currently active copyet module, target path, loaded deps, and limiter status.

__copyet_cmd_active() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h|--help)
                __copyet_ui_header "Usage: pyet active | act"
                __copyet_ui_info "Show the active copyet module, environment path, and loaded deps."
                return 0
                ;;
            *)
                __copyet_ui_err "Unknown argument for 'active': $1"
                return 2
                ;;
        esac
    done

    if [ -z "${COPYET_ACTIVE_MODULE:-}" ]; then
        __copyet_ui_info "No active copyet module."
        if [ -n "${VIRTUAL_ENV:-}" ]; then
            __copyet_ui_kv "External venv" "$VIRTUAL_ENV"
        fi
        if [ -n "${CONDA_PREFIX:-}" ]; then
            __copyet_ui_kv "External conda" "$CONDA_PREFIX"
        fi
        return 0
    fi

    __copyet_ui_header "Active copyet module: ${COPYET_ACTIVE_MODULE}"
    __copyet_ui_kv "Type" "$(__copyet_ui_type_text "${COPYET_ACTIVE_TYPE:-unknown}")"
    __copyet_ui_kv "Manager" "${COPYET_ACTIVE_MANAGER:-unknown}"
    __copyet_ui_kv "Provider" "${COPYET_ACTIVE_PROVIDER:-unknown} (${COPYET_ACTIVE_SOURCE:-none})"
    __copyet_ui_kv "Target" "${COPYET_ACTIVE_ENV_PATH:-unknown}"
    __copyet_ui_kv "File" "${COPYET_ACTIVE_FILE:-unknown}"

    if [ -n "${COPYET_ACTIVE_LMOD_LOADED:-}" ]; then
        local deps_joined="" line=""
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            if [ -z "$deps_joined" ]; then
                deps_joined="$line"
            else
                deps_joined="${deps_joined}, ${line}"
            fi
        done <<< "$COPYET_ACTIVE_LMOD_LOADED"
        __copyet_ui_kv "Lmod deps" "$deps_joined"
    fi

    if [ "${COPYET_ACTIVE_LIMITER_APPLIED:-0}" = "1" ]; then
        __copyet_ui_kv "Limiter" "active (${COPYET_ACTIVE_LIMITER_CORES:-4} threads)"
    fi

    if [ -n "${COPYET_ACTIVE_CONTAINER_IMAGE:-}" ]; then
        __copyet_ui_kv "Batch runner" "pyet-run -> ${COPYET_ACTIVE_CONTAINER_IMAGE}"
    fi

    return 0
}
