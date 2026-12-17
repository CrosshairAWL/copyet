# shellcheck shell=bash
# copyet shell initialization hook.
# Sourced by /etc/profile.d/copyet.sh (global) or ~/.bashrc (local).
# Must remain silent on stdout and safe for non-Bash/non-interactive shells.

[ -n "${BASH_VERSION:-}" ] || return 0
# Inside an interactive copyet container, yield to the mounted exit shim
[ "${COPYET_IN_CONTAINER:-0}" != "1" ] || return 0

__copyet_profile_init() {
    local script_path="${BASH_SOURCE[0]}"
    local script_dir root_dir bin_dir mode prefix_dir

    if ! script_dir="$(cd -L -- "$(dirname -- "$script_path")" 2>/dev/null && pwd -L)"; then
        return 0
    fi
    if ! root_dir="$(cd -L -- "$script_dir/.." 2>/dev/null && pwd -L)"; then
        return 0
    fi

    # Detect install mode (local vs global vs repo dev checkout)
    mode="dev"
    prefix_dir="$root_dir"

    case "$root_dir" in
        */app/current)
            mode="local"
            prefix_dir="${root_dir%/app/current}"
            ;;
        */app/releases/*)
            mode="local"
            prefix_dir="${root_dir%/app/releases/*}"
            ;;
        */current)
            mode="global"
            prefix_dir="${root_dir%/current}"
            ;;
        */releases/*)
            mode="global"
            prefix_dir="${root_dir%/releases/*}"
            ;;
    esac

    # Preserve global prefix when a local install overrides a global install
    if [ "$mode" = "global" ]; then
        export COPYET_GLOBAL_PREFIX="$prefix_dir"
    elif [ "$mode" = "local" ]; then
        export COPYET_LOCAL_PREFIX="$prefix_dir"
    fi

    export COPYET_ROOT="$root_dir"
    export COPYET_PREFIX="$prefix_dir"
    export COPYET_INSTALL_MODE="$mode"

    # Prepend copyet bin/ to PATH (idempotent; keeps active bin/ first)
    bin_dir="$root_dir/bin"
    if [ -d "$bin_dir" ]; then
        local clean_path=":${PATH:-}:"
        while [[ "$clean_path" == *":$bin_dir:"* ]]; do
            clean_path="${clean_path//":$bin_dir:"/:}"
        done
        clean_path="${clean_path#:}"
        clean_path="${clean_path%:}"
        if [ -n "$clean_path" ]; then
            export PATH="$bin_dir:$clean_path"
        else
            export PATH="$bin_dir"
        fi
    fi

    # Register tab completion only in interactive shells
    if [[ $- == *i* ]] && [ -r "$root_dir/init/completion.bash" ]; then
        # shellcheck source=/dev/null
        source "$root_dir/init/completion.bash"
    fi
}

copyet() {
    if [ -z "${COPYET_ROOT:-}" ] || [ ! -r "$COPYET_ROOT/lib/core/dispatch.sh" ]; then
        printf 'copyet: installation root not found (COPYET_ROOT=%s)\n' "${COPYET_ROOT:-<unset>}" >&2
        return 1
    fi

    # Fingerprint resolved release directory (device:inode) so atomic symlink flips
    # and in-place release replacements hot-reload automatically in already-open shells.
    local rel_id="" load_key=""
    rel_id="$(stat -L -c '%d:%i' "$COPYET_ROOT" 2>/dev/null || readlink -f -- "$COPYET_ROOT" 2>/dev/null || printf '%s' "$COPYET_ROOT")"
    load_key="${COPYET_ROOT}|${rel_id}"

    if [ "${__COPYET_DISPATCH_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_dispatch >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        source "$COPYET_ROOT/lib/core/dispatch.sh" || return 1
        __COPYET_DISPATCH_LOADED_KEY="$load_key"
        if [[ $- == *i* ]] && [ -r "$COPYET_ROOT/init/completion.bash" ]; then
            # shellcheck source=/dev/null
            source "$COPYET_ROOT/init/completion.bash" || true
        fi
    fi

    __COPYET_ACTIVE_LOAD_KEY="$load_key"
    __copyet_dispatch "$@"
}

pyet() {
    copyet "$@"
}

__copyet_profile_init
unset -f __copyet_profile_init

# Export entrypoints for non-login/Slurm batch subshells (zero stdout)
export -f copyet pyet >/dev/null 2>&1
