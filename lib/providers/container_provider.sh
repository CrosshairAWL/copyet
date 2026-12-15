# shellcheck shell=bash
# Container runtime provider resolution (Phase 1: Apptainer / Singularity;
# Phase 2 extension points reserved for Docker / Podman).
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_container_provider_expand_path() {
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

# Locates container CLI executable into __COPYET_CONTAINER_BIN.
__copyet_container_provider_locate() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local expanded="" bin_path="" sibling=""

    __COPYET_CONTAINER_BIN=""

    if [ "$provider" = "local" ] || [ "$provider" = "system" ]; then
        if [ -n "$source_ref" ] && [ "$source_ref" != "none" ]; then
            expanded="$(__copyet_container_provider_expand_path "$source_ref")"
            if [ -x "$expanded" ] && [ ! -d "$expanded" ]; then
                bin_path="$expanded"
            elif [ -d "$expanded" ]; then
                if [ -x "${expanded}/bin/${manager}" ]; then
                    bin_path="${expanded}/bin/${manager}"
                elif [ -x "${expanded}/${manager}" ]; then
                    bin_path="${expanded}/${manager}"
                fi
            fi
        fi
    fi

    if [ -z "$bin_path" ]; then
        bin_path="$(type -P "$manager" 2>/dev/null || true)"
    fi

    # Graceful compatibility fallback between apptainer and singularity
    if [ -z "$bin_path" ]; then
        case "$manager" in
            apptainer)   sibling="singularity" ;;
            singularity) sibling="apptainer" ;;
        esac
        if [ -n "$sibling" ]; then
            bin_path="$(type -P "$sibling" 2>/dev/null || true)"
            if [ -n "$bin_path" ]; then
                __copyet_ui_warn "'${manager}' not found; falling back to '${sibling}' (${bin_path})"
            fi
        fi
    fi

    if [ -z "$bin_path" ]; then
        return 1
    fi

    __COPYET_CONTAINER_BIN="$bin_path"
    return 0
}

# Loads Lmod container module (if provider=lmod) and resolves executable.
__copyet_container_provider_prepare() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"

    case "$manager" in
        apptainer|singularity)
            ;;
        *)
            __copyet_ui_err "Unsupported Phase 1 container manager: '${manager}' (expected apptainer | singularity)."
            return 1
            ;;
    esac

    if [ "$provider" = "lmod" ]; then
        if [ -z "$source_ref" ] || [ "$source_ref" = "none" ]; then
            __copyet_ui_err "Missing Lmod module name in [runtime] source for container provider."
            return 1
        fi
        __copyet_state_lmod_load "$source_ref" || return 1
    fi

    if ! __copyet_container_provider_locate "$provider" "$source_ref" "$manager"; then
        __copyet_ui_err "Could not locate container runtime '${manager}' for provider '${provider}' (source: '${source_ref}')."
        return 1
    fi

    return 0
}
