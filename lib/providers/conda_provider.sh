# shellcheck shell=bash
# Conda / Mamba / Micromamba provider resolution and manager-native shell hooks.
# Never uses deprecated `source activate` or `eval`. Safe under caller set -u.

__copyet_conda_provider_expand_path() {
    local p="$1"
    local home_val="${HOME:-}"

    p="${p//\$\{HOME\}/$home_val}"
    p="${p//\$HOME/$home_val}"
    if [ "$p" = "~" ]; then
        p="$home_val"
    elif [[ "$p" == \~/* ]]; then
        p="${home_val}/${p#\~/}"
    fi
    printf '%s' "$p"
}

# Resolves manager binary and root directory from provider + source + manager.
# Populates __COPYET_CONDA_BIN and __COPYET_CONDA_ROOT.
__copyet_conda_provider_locate() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local expanded="" bin_path="" root_dir="" bin_dir=""

    __COPYET_CONDA_BIN=""
    __COPYET_CONDA_ROOT=""

    if [ "$provider" = "local" ] || [ "$provider" = "system" ]; then
        if [ -n "$source_ref" ] && [ "$source_ref" != "none" ]; then
            expanded="$(__copyet_conda_provider_expand_path "$source_ref")"
            if [ -x "$expanded" ] && [ ! -d "$expanded" ]; then
                bin_path="$expanded"
            elif [ -d "$expanded" ]; then
                root_dir="$expanded"
                if [ -x "${expanded}/condabin/${manager}" ]; then
                    bin_path="${expanded}/condabin/${manager}"
                elif [ -x "${expanded}/bin/${manager}" ]; then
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

    if [ -z "$root_dir" ] && [ -n "$bin_path" ]; then
        if ! bin_dir="$(cd -L -- "$(dirname -- "$bin_path")" 2>/dev/null && pwd -L)"; then
            bin_dir="$(dirname -- "$bin_path")"
        fi
        case "$bin_dir" in
            */bin|*/condabin)
                root_dir="${bin_dir%/*}"
                ;;
            *)
                root_dir="$bin_dir"
                ;;
        esac
    fi

    __COPYET_CONDA_BIN="$bin_path"
    __COPYET_CONDA_ROOT="$root_dir"

    if [ -n "$__COPYET_CONDA_BIN" ] || [ -r "${__COPYET_CONDA_ROOT}/etc/profile.d/${manager}.sh" ]; then
        return 0
    fi
    return 1
}

__copyet_conda_provider_source_hook_cmd() {
    local hook_out=""

    if ! hook_out="$("$@" 2>/dev/null)"; then
        return 1
    fi
    if [ -z "$hook_out" ]; then
        return 1
    fi

    # Load trusted manager hook output via process substitution (avoids eval)
    # shellcheck source=/dev/null
    source <(printf '%s\n' "$hook_out")
}

# Prepares provider (loads Lmod if needed) and initializes manager-native shell hook.
__copyet_conda_provider_prepare() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local conda_sh="" mamba_sh=""

    if [ "$provider" = "lmod" ]; then
        if [ -z "$source_ref" ] || [ "$source_ref" = "none" ]; then
            __copyet_ui_err "Missing Lmod module name in [runtime] source for Conda provider."
            return 1
        fi
        __copyet_state_lmod_load "$source_ref" || return 1
    fi

    if ! __copyet_conda_provider_locate "$provider" "$source_ref" "$manager"; then
        __copyet_ui_err "Could not locate '${manager}' for provider '${provider}' (source: '${source_ref}')."
        return 1
    fi

    conda_sh="${__COPYET_CONDA_ROOT}/etc/profile.d/conda.sh"
    mamba_sh="${__COPYET_CONDA_ROOT}/etc/profile.d/mamba.sh"

    local condabin_dir=""
    local had_condabin=0
    if [ -n "$__COPYET_CONDA_ROOT" ]; then
        condabin_dir="${__COPYET_CONDA_ROOT}/condabin"
        case ":${PATH:-}:" in
            *":${condabin_dir}:"*) had_condabin=1 ;;
        esac
    fi

    case "$manager" in
        conda)
            if [ -n "$__COPYET_CONDA_ROOT" ] && [ -r "$conda_sh" ]; then
                # shellcheck source=/dev/null
                source "$conda_sh" || return 1
            elif [ -n "$__COPYET_CONDA_BIN" ]; then
                __copyet_conda_provider_source_hook_cmd "$__COPYET_CONDA_BIN" shell.bash hook || {
                    __copyet_ui_err "Failed to initialize conda shell hook from '${__COPYET_CONDA_BIN}'."
                    return 1
                }
            else
                __copyet_ui_err "No conda.sh or conda executable found."
                return 1
            fi
            ;;
        mamba)
            if [ -n "$__COPYET_CONDA_ROOT" ] && [ -r "$mamba_sh" ]; then
                if [ -r "$conda_sh" ]; then
                    # shellcheck source=/dev/null
                    source "$conda_sh" || return 1
                fi
                # shellcheck source=/dev/null
                source "$mamba_sh" || return 1
            elif [ -n "$__COPYET_CONDA_BIN" ]; then
                if ! __copyet_conda_provider_source_hook_cmd "$__COPYET_CONDA_BIN" shell hook --shell bash; then
                    __copyet_conda_provider_source_hook_cmd "$__COPYET_CONDA_BIN" shell.bash hook || {
                        __copyet_ui_err "Failed to initialize mamba shell hook from '${__COPYET_CONDA_BIN}'."
                        return 1
                    }
                fi
            else
                __copyet_ui_err "No mamba.sh or mamba executable found."
                return 1
            fi
            ;;
        micromamba)
            if [ -n "$__COPYET_CONDA_BIN" ]; then
                __copyet_conda_provider_source_hook_cmd "$__COPYET_CONDA_BIN" shell hook --shell bash || {
                    __copyet_ui_err "Failed to initialize micromamba shell hook from '${__COPYET_CONDA_BIN}'."
                    return 1
                }
            else
                __copyet_ui_err "No micromamba executable found."
                return 1
            fi
            ;;
        *)
            __copyet_ui_err "Unsupported Conda manager: '${manager}'."
            return 1
            ;;
    esac

    # Track hook-added condabin on PATH so `pyet unload` restores caller PATH cleanly
    if [ -n "$condabin_dir" ] && [ "$had_condabin" -eq 0 ] && declare -F __copyet_state_list_push >/dev/null 2>&1; then
        case ":${PATH:-}:" in
            *":${condabin_dir}:"*)
                __copyet_state_list_push "COPYET_ACTIVE_PATH_PREPEND" "$condabin_dir"
                ;;
        esac
    fi

    if ! declare -F "$manager" >/dev/null 2>&1 && ! command -v "$manager" >/dev/null 2>&1; then
        __copyet_ui_err "Manager '${manager}' is not available after hook initialization."
        return 1
    fi

    return 0
}
