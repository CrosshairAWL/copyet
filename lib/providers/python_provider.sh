# shellcheck shell=bash
# Python provider resolution for Venv modules (Lmod, system, local, none).
# Safe under caller set -u; never uses exit or set -e.

__copyet_python_provider_expand_path() {
    local p="$1"
    local home_val="${HOME:-}"

    p="${p//\$\{HOME\}/$home_val}"
    p="${p//\$HOME/$home_val}"
    if [ "$p" = "~" ]; then
        p="$home_val"
    elif [[ "$p" == "~/"* ]]; then
        p="${home_val}/${p#\~/}"
    fi
    printf '%s' "$p"
}

# Loads required Lmod Python module (if provider=lmod) so shared libpython is available.
__copyet_python_provider_prepare() {
    local provider="$1"
    local source_ref="$2"

    case "$provider" in
        lmod)
            if [ -z "$source_ref" ] || [ "$source_ref" = "none" ]; then
                __copyet_ui_err "Missing Lmod module name in [runtime] source for Python provider."
                return 1
            fi
            __copyet_state_lmod_load "$source_ref" || return 1
            ;;
        system|local|none)
            ;;
        *)
            __copyet_ui_err "Unsupported Python provider: '${provider}'."
            return 1
            ;;
    esac

    return 0
}

# Resolves a python3 executable path for a provider + source (used by doctor / envcreate).
__copyet_python_provider_resolve_bin() {
    local provider="$1"
    local source_ref="$2"
    local expanded="" bin_path=""

    if [ "$provider" = "local" ] || [ "$provider" = "system" ]; then
        if [ -n "$source_ref" ] && [ "$source_ref" != "none" ]; then
            expanded="$(__copyet_python_provider_expand_path "$source_ref")"
            if [ -x "$expanded" ] && [ ! -d "$expanded" ]; then
                printf '%s' "$expanded"
                return 0
            elif [ -d "$expanded" ]; then
                if [ -x "${expanded}/bin/python3" ]; then
                    printf '%s' "${expanded}/bin/python3"
                    return 0
                elif [ -x "${expanded}/python3" ]; then
                    printf '%s' "${expanded}/python3"
                    return 0
                fi
            fi
        fi
    fi

    bin_path="$(type -P python3 2>/dev/null || type -P python 2>/dev/null || true)"
    if [ -n "$bin_path" ]; then
        printf '%s' "$bin_path"
        return 0
    fi
    return 1
}
