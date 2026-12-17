# shellcheck shell=bash
# Global option parser and subcommand router for copyet / pyet.
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_load_core_libs() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"

    if [ "${__COPYET_CORE_LOADED_KEY:-}" = "$load_key" ] \
        && declare -F __copyet_ui_init >/dev/null 2>&1 \
        && declare -F __copyet_config_load >/dev/null 2>&1; then
        return 0
    fi

    if [ ! -r "$root/lib/core/ui.sh" ] || [ ! -r "$root/lib/core/config.sh" ]; then
        printf 'copyet: missing core libraries under %s/lib/core\n' "$root" >&2
        return 1
    fi

    # shellcheck source=/dev/null
    source "$root/lib/core/ui.sh" || return 1
    # shellcheck source=/dev/null
    source "$root/lib/core/config.sh" || return 1

    __COPYET_CORE_LOADED_KEY="$load_key"
    return 0
}

__copyet_require_registry() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"

    if [ "${__COPYET_REG_LOADED_KEY:-}" = "$load_key" ] \
        && declare -F __copyet_mod_read >/dev/null 2>&1 \
        && declare -F __copyet_registry_resolve >/dev/null 2>&1; then
        return 0
    fi

    if [ ! -r "$root/lib/core/module_io.sh" ] || [ ! -r "$root/lib/core/registry.sh" ]; then
        __copyet_ui_err "Missing module/registry libraries under $root/lib/core"
        return 1
    fi

    # shellcheck source=/dev/null
    source "$root/lib/core/module_io.sh" || return 1
    # shellcheck source=/dev/null
    source "$root/lib/core/registry.sh" || return 1

    __COPYET_REG_LOADED_KEY="$load_key"
    return 0
}

__copyet_require_state() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"

    if [ "${__COPYET_STATE_LOADED_KEY:-}" = "$load_key" ] \
        && declare -F __copyet_state_begin >/dev/null 2>&1 \
        && declare -F __copyet_limiter_apply >/dev/null 2>&1; then
        return 0
    fi

    if [ ! -r "$root/lib/core/state.sh" ] || [ ! -r "$root/lib/core/limiter.sh" ]; then
        __copyet_ui_err "Missing state/limiter libraries under $root/lib/core"
        return 1
    fi

    # shellcheck source=/dev/null
    source "$root/lib/core/state.sh" || return 1
    # shellcheck source=/dev/null
    source "$root/lib/core/limiter.sh" || return 1

    __COPYET_STATE_LOADED_KEY="$load_key"
    return 0
}

__copyet_read_version() {
    local ver_file="${COPYET_ROOT:-}/VERSION"
    local ver=""

    if [ -r "$ver_file" ]; then
        IFS= read -r ver < "$ver_file" || true
        ver="${ver%$'\r'}"
    fi

    if [ -z "$ver" ]; then
        ver="unknown"
    fi

    printf '%s' "$ver"
}

__copyet_is_reserved_command() {
    local name="$1"
    case "$name" in
        help|version|list|info|load|unload|exit|quit|active|act|use|unuse|doctor|ss|create|manage)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

__copyet_run_cmd_file() {
    local file_stem="$1"
    local fn_name="$2"
    shift 2

    local cmd_path="${COPYET_ROOT:-}/lib/commands/${file_stem}.sh"
    if [ ! -r "$cmd_path" ]; then
        __copyet_ui_err "Command '${file_stem}' is not available in this build."
        return 1
    fi

    # shellcheck source=/dev/null
    source "$cmd_path" || return 1
    if ! declare -F "$fn_name" >/dev/null 2>&1; then
        __copyet_ui_err "Internal error: command handler '${fn_name}' not defined."
        return 1
    fi

    "$fn_name" "$@"
}

__copyet_dispatch() {
    local color_override=""
    local cmd=""
    local arg

    __copyet_load_core_libs || return 1
    __copyet_config_load

    # Parse global flags before the subcommand
    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                shift
                cmd="help"
                break
                ;;
            -v|--version)
                shift
                cmd="version"
                break
                ;;
            --no-color)
                color_override="0"
                shift
                ;;
            --color)
                color_override="1"
                shift
                ;;
            --)
                shift
                break
                ;;
            -*)
                __copyet_ui_init "${color_override:-${__COPYET_CFG_COLOR:-auto}}"
                __copyet_ui_err "Unknown option: $arg (run 'pyet --help' for usage)"
                return 2
                ;;
            *)
                cmd="$arg"
                shift
                break
                ;;
        esac
    done

    __copyet_ui_init "${color_override:-${__COPYET_CFG_COLOR:-auto}}"

    if [ -z "$cmd" ]; then
        if [ "$#" -gt 0 ]; then
            cmd="$1"
            shift
        else
            cmd="help"
        fi
    fi

    # Standardize interactive spacing: single blank line before & after outermost command
    local depth="${__COPYET_DISPATCH_DEPTH:-0}"
    __COPYET_DISPATCH_DEPTH=$((depth + 1))
    local pad_tty=0
    if [ "$depth" -eq 0 ] && [ -t 1 ]; then
        pad_tty=1
        printf '\n'
    fi

    local rc=0
    case "$cmd" in
        help)
            __copyet_run_cmd_file "help" "__copyet_cmd_help" "$@" || rc=$?
            ;;
        version)
            __copyet_run_cmd_file "version" "__copyet_cmd_version" "$@" || rc=$?
            ;;
        list)
            __copyet_run_cmd_file "list" "__copyet_cmd_list" "$@" || rc=$?
            ;;
        info)
            __copyet_run_cmd_file "info" "__copyet_cmd_info" "$@" || rc=$?
            ;;
        load)
            __copyet_run_cmd_file "load" "__copyet_cmd_load" "$@" || rc=$?
            ;;
        unload|exit|quit)
            __copyet_run_cmd_file "unload" "__copyet_cmd_unload" "$@" || rc=$?
            ;;
        active|act)
            __copyet_run_cmd_file "active" "__copyet_cmd_active" "$@" || rc=$?
            ;;
        use)
            __copyet_run_cmd_file "use" "__copyet_cmd_use" "use" "$@" || rc=$?
            ;;
        unuse)
            __copyet_run_cmd_file "use" "__copyet_cmd_use" "unuse" "$@" || rc=$?
            ;;
        doctor)
            __copyet_run_cmd_file "doctor" "__copyet_cmd_doctor" "$@" || rc=$?
            ;;
        ss)
            __copyet_run_cmd_file "ss" "__copyet_cmd_ss" "$@" || rc=$?
            ;;
        create)
            __copyet_run_cmd_file "create" "__copyet_cmd_create" "$@" || rc=$?
            ;;
        manage)
            __copyet_run_cmd_file "manage" "__copyet_cmd_manage" "$@" || rc=$?
            ;;
        *)
            # Implicit load shorthand: `pyet <module>` -> `pyet load <module>`
            __copyet_run_cmd_file "load" "__copyet_cmd_load" "$cmd" "$@" || rc=$?
            ;;
    esac

    __COPYET_DISPATCH_DEPTH="$depth"
    if [ "$depth" -eq 0 ]; then
        unset __COPYET_DISPATCH_DEPTH
    fi
    if [ "$pad_tty" -eq 1 ]; then
        printf '\n'
    fi
    return "$rc"
}
