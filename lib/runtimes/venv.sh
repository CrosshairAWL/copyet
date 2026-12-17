# shellcheck shell=bash
# Python Venv runtime lifecycle (validate, load, unload).
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_runtime_venv_require_provider() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"
    if [ "${__COPYET_PY_PROV_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_python_provider_prepare >/dev/null 2>&1; then
        if [ ! -r "$root/lib/providers/python_provider.sh" ]; then
            __copyet_ui_err "Missing Python provider library: $root/lib/providers/python_provider.sh"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$root/lib/providers/python_provider.sh" || return 1
        __COPYET_PY_PROV_LOADED_KEY="$load_key"
    fi
    return 0
}

__copyet_runtime_venv_validate() {
    local env_path="$1"

    if [ -z "$env_path" ] || [ ! -d "$env_path" ]; then
        __copyet_ui_err "Python venv directory not found: '${env_path}'"
        return 1
    fi
    if [ ! -r "${env_path}/bin/activate" ]; then
        __copyet_ui_err "Directory does not appear to be a valid Python venv (missing bin/activate): '${env_path}'"
        return 1
    fi
    return 0
}

__copyet_runtime_venv_load() {
    local provider="$1"
    local source_ref="$2"
    local env_path="$3"

    __copyet_runtime_venv_validate "$env_path" || return 1
    __copyet_runtime_venv_require_provider || return 1
    __copyet_python_provider_prepare "$provider" "$source_ref" || return 1

    # shellcheck source=/dev/null
    if ! source "${env_path}/bin/activate"; then
        __copyet_ui_err "Failed to source venv activation script: '${env_path}/bin/activate'"
        return 1
    fi

    if [ -z "${VIRTUAL_ENV:-}" ]; then
        __copyet_ui_err "Venv activation did not set VIRTUAL_ENV: '${env_path}'"
        return 1
    fi

    return 0
}

__copyet_runtime_venv_unload() {
    if declare -F deactivate >/dev/null 2>&1; then
        deactivate >/dev/null 2>&1 || true
    fi
    return 0
}

__copyet_runtime_venv_create() {
    local provider="$1"
    local source_ref="$2"
    local env_path="$3"
    local parent_dir=""

    if [ -e "$env_path" ]; then
        __copyet_ui_err "Target Python venv path already exists: '${env_path}'"
        return 1
    fi

    parent_dir="$(dirname -- "$env_path")"
    mkdir -p "$parent_dir" || {
        __copyet_ui_err "Cannot create parent directory: '${parent_dir}'"
        return 1
    }

    __copyet_runtime_venv_require_provider || return 1

    # Run creation inside a subshell so temporary Lmod loads never pollute caller shell
    (
        if [ "$provider" = "lmod" ]; then
            if declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1; then
                module load "$source_ref" || return 1
            else
                __copyet_ui_err "Lmod 'module' command not found while loading '${source_ref}'."
                return 1
            fi
        fi

        local py_bin=""
        if ! py_bin="$(__copyet_python_provider_resolve_bin "$provider" "$source_ref")"; then
            __copyet_ui_err "Could not locate python3 executable for provider '${provider}' (${source_ref})."
            return 1
        fi

        "$py_bin" -m venv "$env_path"
    )
}
