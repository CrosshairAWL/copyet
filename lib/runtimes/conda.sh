# shellcheck shell=bash
# Conda / Mamba / Micromamba runtime lifecycle (validate, load, unload).
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_runtime_conda_require_provider() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"
    if [ "${__COPYET_CONDA_PROV_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_conda_provider_prepare >/dev/null 2>&1; then
        if [ ! -r "$root/lib/providers/conda_provider.sh" ]; then
            __copyet_ui_err "Missing Conda provider library: $root/lib/providers/conda_provider.sh"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$root/lib/providers/conda_provider.sh" || return 1
        __COPYET_CONDA_PROV_LOADED_KEY="$load_key"
    fi
    return 0
}

__copyet_runtime_conda_validate() {
    local env_path="$1"

    if [ -z "$env_path" ] || [ ! -d "$env_path" ]; then
        __copyet_ui_err "Conda environment directory not found: '${env_path}'"
        return 1
    fi
    if [ ! -d "${env_path}/conda-meta" ]; then
        __copyet_ui_err "Directory does not appear to be a valid Conda environment (missing conda-meta/): '${env_path}'"
        return 1
    fi
    return 0
}

__copyet_runtime_conda_load() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local env_path="$4"

    __copyet_runtime_conda_validate "$env_path" || return 1
    __copyet_runtime_conda_require_provider || return 1
    __copyet_conda_provider_prepare "$provider" "$source_ref" "$manager" || return 1

    if ! "$manager" activate "$env_path"; then
        __copyet_ui_err "Failed to activate Conda environment '${env_path}' via '${manager}'."
        return 1
    fi

    return 0
}

__copyet_runtime_conda_unload() {
    local manager="${1:-conda}"
    local guard=0
    local prev_prefix=""

    while [ -n "${CONDA_PREFIX:-}" ] && [ "$guard" -lt 10 ]; do
        guard=$((guard + 1))
        prev_prefix="$CONDA_PREFIX"

        if [ -n "$manager" ] && declare -F "$manager" >/dev/null 2>&1; then
            "$manager" deactivate >/dev/null 2>&1 || true
        elif declare -F conda >/dev/null 2>&1; then
            conda deactivate >/dev/null 2>&1 || true
        elif declare -F mamba >/dev/null 2>&1; then
            mamba deactivate >/dev/null 2>&1 || true
        elif declare -F micromamba >/dev/null 2>&1; then
            micromamba deactivate >/dev/null 2>&1 || true
        else
            break
        fi

        if [ "${CONDA_PREFIX:-}" = "$prev_prefix" ]; then
            break
        fi
    done

    return 0
}

__copyet_runtime_conda_create() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local env_path="$4"
    local py_ver="${5:-}"
    local override_channels="${6:-0}"
    local extra_channels=()
    local parent_dir="" ch="" err_log="" rc=0 tos_err=0

    if [ "$#" -gt 6 ]; then
        shift 6
        extra_channels=("$@")
    fi

    if [ -e "$env_path" ]; then
        __copyet_ui_err "Target Conda environment path already exists: '${env_path}'"
        return 1
    fi

    parent_dir="$(dirname -- "$env_path")"
    mkdir -p "$parent_dir" || {
        __copyet_ui_err "Cannot create parent directory: '${parent_dir}'"
        return 1
    }

    __copyet_runtime_conda_require_provider || return 1

    err_log="$(mktemp "${TMPDIR:-/tmp}/copyet-conda-err.XXXXXX" 2>/dev/null || true)"

    # Run build inside a subshell so temporary Lmod/hook loads never pollute caller shell
    (
        if [ "$provider" = "lmod" ]; then
            if declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1; then
                module load "$source_ref" || return 1
            else
                __copyet_ui_err "Lmod 'module' command not found while loading '${source_ref}'."
                return 1
            fi
        fi

        if ! __copyet_conda_provider_locate "$provider" "$source_ref" "$manager" || [ -z "${__COPYET_CONDA_BIN:-}" ]; then
            __copyet_ui_err "Could not locate executable '${manager}' for provider '${provider}' (${source_ref})."
            return 1
        fi

        local args=(create -y -p "$env_path")
        if [ "$override_channels" -eq 1 ]; then
            args+=(--override-channels)
        fi
        if [ "${#extra_channels[@]}" -gt 0 ]; then
            for ch in "${extra_channels[@]}"; do
                args+=(-c "$ch")
            done
        fi
        if [ -n "$py_ver" ]; then
            case "${py_ver,,}" in
                latest) args+=("python") ;;
                none)   ;;
                *)      args+=("python=${py_ver}") ;;
            esac
        fi

        if [ -n "$err_log" ]; then
            "$__COPYET_CONDA_BIN" "${args[@]}" 2>"$err_log"
        else
            "$__COPYET_CONDA_BIN" "${args[@]}"
        fi
    ) || rc=$?

    if [ -n "$err_log" ]; then
        if [ -s "$err_log" ]; then
            cat "$err_log" >&2
            if [ "$rc" -ne 0 ] && grep -q 'CondaToSNonInteractiveError' "$err_log" 2>/dev/null; then
                tos_err=1
            fi
        fi
        rm -f -- "$err_log"
    fi

    if [ "$tos_err" -eq 1 ]; then
        # Clean up any partial empty target directory before possible retry
        rmdir "$env_path" 2>/dev/null || true
        return 42
    fi

    return "$rc"
}

# Accepts Anaconda default-channel Terms of Service ONLY after explicit user consent.
__copyet_runtime_conda_accept_tos() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"

    __copyet_runtime_conda_require_provider || return 1

    (
        if [ "$provider" = "lmod" ]; then
            if declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1; then
                module load "$source_ref" || return 1
            else
                __copyet_ui_err "Lmod 'module' command not found while loading '${source_ref}'."
                return 1
            fi
        fi

        if ! __copyet_conda_provider_locate "$provider" "$source_ref" "$manager" || [ -z "${__COPYET_CONDA_BIN:-}" ]; then
            __copyet_ui_err "Could not locate executable '${manager}' for provider '${provider}' (${source_ref})."
            return 1
        fi

        "$__COPYET_CONDA_BIN" tos accept --override-channels --channel https://repo.anaconda.com/pkgs/main || return 1
        "$__COPYET_CONDA_BIN" tos accept --override-channels --channel https://repo.anaconda.com/pkgs/r || return 1
    )
}
