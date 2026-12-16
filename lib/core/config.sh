# shellcheck shell=bash
# Safe data-only configuration loader for copyet.
# Load order: built-in defaults -> site copyet.conf -> local copyet.conf -> env overrides.
# Never sources or evals config files.

__copyet_config_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

__copyet_config_set_known() {
    local key="$1"
    local val="$2"

    case "$key" in
        COPYET_ADMIN_CONTACT)           __COPYET_CFG_ADMIN_CONTACT="$val" ;;
        COPYET_COLOR)                   __COPYET_CFG_COLOR="$val" ;;
        COPYET_LIMITER_ENABLE)          __COPYET_CFG_LIMITER_ENABLE="$val" ;;
        COPYET_LIMITER_CORES)           __COPYET_CFG_LIMITER_CORES="$val" ;;
        COPYET_WARN_LOGIN_BUILD)        __COPYET_CFG_WARN_LOGIN_BUILD="$val" ;;
        COPYET_USER_MODULES_DIR)        __COPYET_CFG_USER_MODULES_DIR="$val" ;;
        COPYET_BYADMIN_MODULES_DIR)     __COPYET_CFG_BYADMIN_MODULES_DIR="$val" ;;
        COPYET_GLOBAL_MODULES_DIR)      __COPYET_CFG_GLOBAL_MODULES_DIR="$val" ;;
        COPYET_DEFAULT_GLOBAL_CATEGORY) __COPYET_CFG_DEFAULT_GLOBAL_CATEGORY="$val" ;;
        COPYET_DEFAULT_CONDA_ENV_DIR)   __COPYET_CFG_DEFAULT_CONDA_ENV_DIR="$val" ;;
        COPYET_DEFAULT_ENV_DIR)         __COPYET_CFG_DEFAULT_ENV_DIR="$val" ;;
        COPYET_DEFAULT_IMAGE_DIR)       __COPYET_CFG_DEFAULT_IMAGE_DIR="$val" ;;
        COPYET_DEFAULT_PYTHON)          __COPYET_CFG_DEFAULT_PYTHON="$val" ;;
        COPYET_APPTAINER_TMPDIR)        __COPYET_CFG_APPTAINER_TMPDIR="$val" ;;
        COPYET_APPTAINER_CACHEDIR)      __COPYET_CFG_APPTAINER_CACHEDIR="$val" ;;
        *)
            return 1
            ;;
    esac
    return 0
}

__copyet_config_defaults() {
    local home_dir="${HOME:-}"
    local global_prefix="${COPYET_GLOBAL_PREFIX:-}"
    local global_mod_dir=""

    if [ -n "$global_prefix" ] && [ -d "$global_prefix/modules" ]; then
        global_mod_dir="$global_prefix/modules"
    elif [ "${COPYET_INSTALL_MODE:-}" = "global" ] && [ -n "${COPYET_PREFIX:-}" ]; then
        global_mod_dir="${COPYET_PREFIX}/modules"
    fi

    __COPYET_CFG_ADMIN_CONTACT=""
    __COPYET_CFG_COLOR="auto"
    __COPYET_CFG_LIMITER_ENABLE="0"
    __COPYET_CFG_LIMITER_CORES="4"
    __COPYET_CFG_WARN_LOGIN_BUILD="1"
    __COPYET_CFG_USER_MODULES_DIR="${home_dir}/.local/share/copyet/modules"
    __COPYET_CFG_BYADMIN_MODULES_DIR="${home_dir}/.local/share/copyet/modules-byadmin"
    __COPYET_CFG_GLOBAL_MODULES_DIR="$global_mod_dir"
    __COPYET_CFG_DEFAULT_GLOBAL_CATEGORY="core"
    __COPYET_CFG_DEFAULT_CONDA_ENV_DIR="${home_dir}/.conda/envs"
    __COPYET_CFG_DEFAULT_ENV_DIR="${home_dir}/copyet-envs"
    __COPYET_CFG_DEFAULT_IMAGE_DIR="${home_dir}/copyet-images"
    __COPYET_CFG_DEFAULT_PYTHON="latest"
    __COPYET_CFG_APPTAINER_TMPDIR="${home_dir}/.cache/copyet/tmp"
    __COPYET_CFG_APPTAINER_CACHEDIR="${home_dir}/.cache/copyet/apptainer"
    __COPYET_CFG_SITE_CONF_LOADED=""
    __COPYET_CFG_USER_CONF_LOADED=""
}

__copyet_config_parse_file() {
    local conf_file="$1"
    local prefix_val="${2:-${COPYET_PREFIX:-}}"
    local home_val="${HOME:-}"
    local line key val single_quoted

    [ -r "$conf_file" ] || return 1

    while IFS= read -r line || [ -n "$line" ]; do
        # Strip trailing CR for CRLF safety
        line="${line%$'\r'}"
        line="$(__copyet_config_trim "$line")"

        # Skip blank lines and comments
        [ -n "$line" ] || continue
        case "$line" in
            \#*) continue ;;
        esac

        # Require KEY=VALUE format
        case "$line" in
            *=*) ;;
            *) continue ;;
        esac

        key="$(__copyet_config_trim "${line%%=*}")"
        val="$(__copyet_config_trim "${line#*=}")"

        # Strip optional leading "export " for familiarity, without executing anything
        case "$key" in
            export\ *)
                key="$(__copyet_config_trim "${key#export }")"
                ;;
        esac

        single_quoted=0
        if [ "${#val}" -ge 2 ] && [ "${val:0:1}" = "'" ] && [ "${val: -1}" = "'" ]; then
            val="${val:1:${#val}-2}"
            single_quoted=1
        elif [ "${#val}" -ge 2 ] && [ "${val:0:1}" = '"' ] && [ "${val: -1}" = '"' ]; then
            val="${val:1:${#val}-2}"
        else
            # Strip unquoted inline comment preceded by whitespace
            val="${val%%[[:space:]]#*}"
            val="$(__copyet_config_trim "$val")"
        fi

        # Controlled placeholder expansion only (never eval or command substitution)
        if [ "$single_quoted" -eq 0 ]; then
            val="${val//\$\{HOME\}/$home_val}"
            val="${val//\$HOME/$home_val}"
            val="${val//\$\{COPYET_PREFIX\}/$prefix_val}"
            val="${val//\$COPYET_PREFIX/$prefix_val}"
            if [ "$val" = "~" ]; then
                val="$home_val"
            elif [[ "$val" == \~/* ]]; then
                val="${home_val}/${val#\~/}"
            fi
        fi

        __copyet_config_set_known "$key" "$val" || true
    done < "$conf_file"

    return 0
}

__copyet_config_apply_env_overrides() {
    [ -n "${COPYET_ADMIN_CONTACT+x}" ]           && __COPYET_CFG_ADMIN_CONTACT="$COPYET_ADMIN_CONTACT"
    [ -n "${COPYET_COLOR+x}" ]                   && __COPYET_CFG_COLOR="$COPYET_COLOR"
    [ -n "${COPYET_LIMITER_ENABLE+x}" ]          && __COPYET_CFG_LIMITER_ENABLE="$COPYET_LIMITER_ENABLE"
    [ -n "${COPYET_LIMITER_CORES+x}" ]           && __COPYET_CFG_LIMITER_CORES="$COPYET_LIMITER_CORES"
    [ -n "${COPYET_WARN_LOGIN_BUILD+x}" ]        && __COPYET_CFG_WARN_LOGIN_BUILD="$COPYET_WARN_LOGIN_BUILD"
    [ -n "${COPYET_USER_MODULES_DIR+x}" ]        && __COPYET_CFG_USER_MODULES_DIR="$COPYET_USER_MODULES_DIR"
    [ -n "${COPYET_BYADMIN_MODULES_DIR+x}" ]     && __COPYET_CFG_BYADMIN_MODULES_DIR="$COPYET_BYADMIN_MODULES_DIR"
    [ -n "${COPYET_GLOBAL_MODULES_DIR+x}" ]      && __COPYET_CFG_GLOBAL_MODULES_DIR="$COPYET_GLOBAL_MODULES_DIR"
    [ -n "${COPYET_DEFAULT_GLOBAL_CATEGORY+x}" ] && __COPYET_CFG_DEFAULT_GLOBAL_CATEGORY="$COPYET_DEFAULT_GLOBAL_CATEGORY"
    [ -n "${COPYET_DEFAULT_CONDA_ENV_DIR+x}" ]   && __COPYET_CFG_DEFAULT_CONDA_ENV_DIR="$COPYET_DEFAULT_CONDA_ENV_DIR"
    [ -n "${COPYET_DEFAULT_ENV_DIR+x}" ]         && __COPYET_CFG_DEFAULT_ENV_DIR="$COPYET_DEFAULT_ENV_DIR"
    [ -n "${COPYET_DEFAULT_IMAGE_DIR+x}" ]       && __COPYET_CFG_DEFAULT_IMAGE_DIR="$COPYET_DEFAULT_IMAGE_DIR"
    [ -n "${COPYET_DEFAULT_PYTHON+x}" ]          && __COPYET_CFG_DEFAULT_PYTHON="$COPYET_DEFAULT_PYTHON"
    [ -n "${COPYET_APPTAINER_TMPDIR+x}" ]        && __COPYET_CFG_APPTAINER_TMPDIR="$COPYET_APPTAINER_TMPDIR"
    [ -n "${COPYET_APPTAINER_CACHEDIR+x}" ]      && __COPYET_CFG_APPTAINER_CACHEDIR="$COPYET_APPTAINER_CACHEDIR"
    return 0
}

__copyet_config_load() {
    local site_prefix=""
    local site_conf=""
    local user_conf=""

    __copyet_config_defaults

    if [ -n "${COPYET_GLOBAL_PREFIX:-}" ]; then
        site_prefix="$COPYET_GLOBAL_PREFIX"
    elif [ "${COPYET_INSTALL_MODE:-}" = "global" ] && [ -n "${COPYET_PREFIX:-}" ]; then
        site_prefix="$COPYET_PREFIX"
    fi

    if [ -n "${COPYET_SITE_CONF:-}" ]; then
        site_conf="$COPYET_SITE_CONF"
    elif [ -n "$site_prefix" ]; then
        site_conf="${site_prefix}/etc/copyet.conf"
    fi

    if [ -n "${COPYET_USER_CONF:-}" ]; then
        user_conf="$COPYET_USER_CONF"
    else
        user_conf="${XDG_CONFIG_HOME:-${HOME:-}/.config}/copyet/copyet.conf"
    fi

    if [ -n "$site_conf" ] && [ -r "$site_conf" ]; then
        if __copyet_config_parse_file "$site_conf" "${site_prefix:-${COPYET_PREFIX:-}}"; then
            __COPYET_CFG_SITE_CONF_LOADED="$site_conf"
        fi
    fi

    if [ -n "$user_conf" ] && [ -r "$user_conf" ]; then
        if __copyet_config_parse_file "$user_conf" "${COPYET_PREFIX:-}"; then
            __COPYET_CFG_USER_CONF_LOADED="$user_conf"
        fi
    fi

    __copyet_config_apply_env_overrides
    return 0
}
