# shellcheck shell=bash
# Version and install-root reporting for copyet / pyet.

__copyet_cmd_version() {
    local ver mode root prefix global_prefix
    ver="$(__copyet_read_version)"
    mode="${COPYET_INSTALL_MODE:-dev}"
    root="${COPYET_ROOT:-unknown}"
    prefix="${COPYET_PREFIX:-$root}"
    global_prefix="${COPYET_GLOBAL_PREFIX:-}"

    __copyet_ui_header "copyet v${ver}"
    __copyet_ui_kv "Install mode" "$mode"
    __copyet_ui_kv "Active root" "$root"
    if [ "$prefix" != "$root" ]; then
        __copyet_ui_kv "Prefix" "$prefix"
    fi
    if [ "$mode" = "local" ] && [ -n "$global_prefix" ]; then
        __copyet_ui_kv "Global root" "$global_prefix"
    fi
    return 0
}
