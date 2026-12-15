# shellcheck shell=bash
# Unload active copyet module and strictly revert tracked env, PATH, Lmod, limiter, and PS1.

__copyet_cmd_unload() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h|--help)
                __copyet_ui_header "Usage: pyet unload | exit | quit"
                __copyet_ui_info "Deactivate the active module and restore prior shell state."
                return 0
                ;;
            *)
                __copyet_ui_err "Unknown argument for 'unload': $1"
                return 2
                ;;
        esac
    done

    __copyet_require_state || return 1

    if [ -n "${COPYET_ACTIVE_MODULE:-}" ]; then
        local mod_id="$COPYET_ACTIVE_MODULE"
        __copyet_state_rollback_all
        __copyet_ui_ok "Unloaded ${mod_id}"
        return 0
    fi

    if [ "${COPYET_ACTIVE_LIMITER_APPLIED:-0}" = "1" ]; then
        __copyet_state_rollback_all
        __copyet_ui_ok "Cleared inherited copyet session state."
        return 0
    fi

    if __copyet_state_deactivate_foreign_env; then
        __copyet_ui_ok "Deactivated active environment."
        return 0
    fi

    __copyet_ui_info "No active copyet module loaded."
    return 0
}
