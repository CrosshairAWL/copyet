# shellcheck shell=bash
# Active module state management and exact rollback stack in COPYET_ACTIVE_*.
# Uses exported scalar strings (never exported arrays) so state survives into
# non-login subshells and Slurm batch jobs cleanly. Zero eval, safe under set -u.

# --- Internal List Helpers (Newline-Delimited Exported Strings) ---

__copyet_state_list_push() {
    local var_name="$1"
    local item="$2"
    local cur="${!var_name:-}"

    if [ -z "$cur" ]; then
        printf -v "$var_name" '%s' "$item"
    else
        printf -v "$var_name" '%s\n%s' "$cur" "$item"
    fi
    export "${var_name?}"
}

__copyet_state_list_contains() {
    local var_name="$1"
    local needle="$2"
    local cur="${!var_name:-}"
    local line=""

    [ -n "$cur" ] || return 1
    while IFS= read -r line; do
        if [ "$line" = "$needle" ]; then
            return 0
        fi
    done <<< "$cur"
    return 1
}

# --- Session Begin & Clear ---

__copyet_state_begin() {
    local mod_id="$1"
    local mod_file="$2"
    local mod_type="$3"
    local mod_provider="$4"
    local mod_source="$5"
    local mod_manager="$6"
    local mod_env_path="$7"

    export COPYET_ACTIVE_MODULE="$mod_id"
    export COPYET_ACTIVE_FILE="$mod_file"
    export COPYET_ACTIVE_TYPE="$mod_type"
    export COPYET_ACTIVE_PROVIDER="$mod_provider"
    export COPYET_ACTIVE_SOURCE="$mod_source"
    export COPYET_ACTIVE_MANAGER="$mod_manager"
    export COPYET_ACTIVE_ENV_PATH="$mod_env_path"
    export COPYET_ACTIVE_LMOD_LOADED=""
    export COPYET_ACTIVE_LMOD_RESTORE=""
    export COPYET_ACTIVE_PATH_PREPEND=""
    export COPYET_ACTIVE_PATH_APPEND=""
    export COPYET_ACTIVE_ENV_KEYS=""

    # Snapshot caller PS1 so rollback/unload can restore it if runtime activation leaves it dirty
    if [ -n "${PS1+x}" ]; then
        export COPYET_ACTIVE_SAVED_PS1_SET="1"
        export COPYET_ACTIVE_SAVED_PS1="$PS1"
    else
        export COPYET_ACTIVE_SAVED_PS1_SET="0"
        unset COPYET_ACTIVE_SAVED_PS1
    fi
}

__copyet_state_clear_all() {
    unset COPYET_ACTIVE_MODULE
    unset COPYET_ACTIVE_FILE
    unset COPYET_ACTIVE_TYPE
    unset COPYET_ACTIVE_PROVIDER
    unset COPYET_ACTIVE_SOURCE
    unset COPYET_ACTIVE_MANAGER
    unset COPYET_ACTIVE_ENV_PATH
    unset COPYET_ACTIVE_LMOD_LOADED
    unset COPYET_ACTIVE_LMOD_RESTORE
    unset COPYET_ACTIVE_PATH_PREPEND
    unset COPYET_ACTIVE_PATH_APPEND
    unset COPYET_ACTIVE_ENV_KEYS
    unset COPYET_ACTIVE_SAVED_PS1_SET
    unset COPYET_ACTIVE_SAVED_PS1
    unset COPYET_ACTIVE_LIMITER_APPLIED
    unset COPYET_ACTIVE_LIMITER_CORES
    unset COPYET_ACTIVE_CONTAINER_CMD
    unset COPYET_ACTIVE_CONTAINER_IMAGE
    unset COPYET_ACTIVE_CONTAINER_FLAGS
}

# --- Tracked Lmod Operations ---

__copyet_state_lmod_available() {
    declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1
}

__copyet_state_lmod_is_loaded() {
    local mod="$1"
    case ":${LOADEDMODULES:-}:" in
        *":${mod}:"*) return 0 ;;
        *) return 1 ;;
    esac
}

__copyet_state_lmod_find_same_family() {
    local target_mod="$1"
    local family="${target_mod%%/*}"
    local loaded_parts=() lm=""

    __COPYET_STATE_DISPLACED_LMOD=""
    [ -n "${LOADEDMODULES:-}" ] || return 1

    IFS=':' read -r -a loaded_parts <<< "$LOADEDMODULES"
    if [ "${#loaded_parts[@]}" -gt 0 ]; then
        for lm in "${loaded_parts[@]}"; do
            [ -n "$lm" ] || continue
            if [ "${lm%%/*}" = "$family" ] && [ "$lm" != "$target_mod" ]; then
                __COPYET_STATE_DISPLACED_LMOD="$lm"
                return 0
            fi
        done
    fi
    return 1
}

__copyet_state_lmod_load() {
    local mod="$1"
    local displaced=""

    if __copyet_state_lmod_is_loaded "$mod"; then
        return 0
    fi

    if ! __copyet_state_lmod_available; then
        __copyet_ui_err "Lmod 'module' command not found while loading dependency '${mod}'."
        return 1
    fi

    if __copyet_state_lmod_find_same_family "$mod"; then
        displaced="$__COPYET_STATE_DISPLACED_LMOD"
        __copyet_ui_warn "Swapping pre-loaded Lmod module '${displaced}' -> '${mod}' (will restore '${displaced}' on 'pyet unload')."
    fi

    if ! module load "$mod"; then
        __copyet_ui_err "Failed to load Lmod module '${mod}'."
        return 1
    fi

    __copyet_state_list_push "COPYET_ACTIVE_LMOD_LOADED" "$mod"
    if [ -n "$displaced" ] && ! __copyet_state_lmod_is_loaded "$displaced"; then
        __copyet_state_list_push "COPYET_ACTIVE_LMOD_RESTORE" "$displaced"
    fi
    return 0
}

__copyet_state_lmod_rollback() {
    local list="${COPYET_ACTIVE_LMOD_LOADED:-}"
    local restore_list="${COPYET_ACTIVE_LMOD_RESTORE:-}"
    local mods=() restore_mods=()
    local line="" idx=0

    if [ -n "$list" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] && mods+=("$line")
        done <<< "$list"
    fi

    if [ "${#mods[@]}" -gt 0 ] && __copyet_state_lmod_available; then
        # Unload in strict LIFO reverse order
        for ((idx = ${#mods[@]} - 1; idx >= 0; idx--)); do
            module unload "${mods[$idx]}" >/dev/null 2>&1 || true
        done
    fi

    if [ -n "$restore_list" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] && restore_mods+=("$line")
        done <<< "$restore_list"
    fi

    if [ "${#restore_mods[@]}" -gt 0 ] && __copyet_state_lmod_available; then
        for ((idx = ${#restore_mods[@]} - 1; idx >= 0; idx--)); do
            if ! __copyet_state_lmod_is_loaded "${restore_mods[$idx]}"; then
                if module load "${restore_mods[$idx]}" >/dev/null 2>&1; then
                    __copyet_ui_info "Restored prior Lmod module: ${restore_mods[$idx]}"
                else
                    __copyet_ui_warn "Could not restore prior Lmod module '${restore_mods[$idx]}'."
                fi
            fi
        done
    fi

    export COPYET_ACTIVE_LMOD_LOADED=""
    export COPYET_ACTIVE_LMOD_RESTORE=""
    return 0
}

# --- Tracked PATH Operations ---

__copyet_state_path_prepend() {
    local dir="$1"
    [ -n "$dir" ] || return 0

    if [ -n "${PATH:-}" ]; then
        export PATH="${dir}:${PATH}"
    else
        export PATH="$dir"
    fi
    __copyet_state_list_push "COPYET_ACTIVE_PATH_PREPEND" "$dir"
    return 0
}

__copyet_state_path_append() {
    local dir="$1"
    [ -n "$dir" ] || return 0

    if [ -n "${PATH:-}" ]; then
        export PATH="${PATH}:${dir}"
    else
        export PATH="$dir"
    fi
    __copyet_state_list_push "COPYET_ACTIVE_PATH_APPEND" "$dir"
    return 0
}

# Removes strictly ONE matching entry from PATH (from_end=0 removes first, from_end=1 removes last).
__copyet_state_path_remove_one() {
    local target="$1"
    local from_end="${2:-0}"
    local parts=()
    local kept=()
    local idx=0 match_idx=-1 joined="" p=""

    [ -n "${PATH:-}" ] || return 0
    IFS=':' read -r -a parts <<< "$PATH"

    if [ "$from_end" -eq 1 ]; then
        for ((idx = ${#parts[@]} - 1; idx >= 0; idx--)); do
            if [ "${parts[$idx]}" = "$target" ]; then
                match_idx="$idx"
                break
            fi
        done
    else
        for ((idx = 0; idx < ${#parts[@]}; idx++)); do
            if [ "${parts[$idx]}" = "$target" ]; then
                match_idx="$idx"
                break
            fi
        done
    fi

    [ "$match_idx" -ge 0 ] || return 0

    for ((idx = 0; idx < ${#parts[@]}; idx++)); do
        [ "$idx" -eq "$match_idx" ] && continue
        kept+=("${parts[$idx]}")
    done

    if [ "${#kept[@]}" -gt 0 ]; then
        for p in "${kept[@]}"; do
            if [ -z "$joined" ]; then
                joined="$p"
            else
                joined="${joined}:${p}"
            fi
        done
    fi
    export PATH="$joined"
    return 0
}

__copyet_state_path_rollback() {
    local line="" idx=0
    local entries=()

    if [ -n "${COPYET_ACTIVE_PATH_PREPEND:-}" ]; then
        entries=()
        while IFS= read -r line; do
            [ -n "$line" ] && entries+=("$line")
        done <<< "$COPYET_ACTIVE_PATH_PREPEND"
        for ((idx = ${#entries[@]} - 1; idx >= 0; idx--)); do
            __copyet_state_path_remove_one "${entries[$idx]}" 0
        done
    fi

    if [ -n "${COPYET_ACTIVE_PATH_APPEND:-}" ]; then
        entries=()
        while IFS= read -r line; do
            [ -n "$line" ] && entries+=("$line")
        done <<< "$COPYET_ACTIVE_PATH_APPEND"
        for ((idx = ${#entries[@]} - 1; idx >= 0; idx--)); do
            __copyet_state_path_remove_one "${entries[$idx]}" 1
        done
    fi

    export COPYET_ACTIVE_PATH_PREPEND=""
    export COPYET_ACTIVE_PATH_APPEND=""
    return 0
}

# --- Tracked Environment Variable Operations (Zero eval) ---

__copyet_state_env_set() {
    local key="$1"
    local val="$2"
    local set_var="COPYET_ACTIVE_SAVED_ENV_SET_${key}"
    local val_var="COPYET_ACTIVE_SAVED_ENV_VAL_${key}"

    # Save prior state only the first time this key is modified in this activation
    if ! __copyet_state_list_contains "COPYET_ACTIVE_ENV_KEYS" "$key"; then
        if [ -n "${!key+x}" ]; then
            printf -v "$set_var" '%s' "1"
            printf -v "$val_var" '%s' "${!key}"
            export "${set_var?}" "${val_var?}"
        else
            printf -v "$set_var" '%s' "0"
            export "${set_var?}"
            unset -- "$val_var"
        fi
        __copyet_state_list_push "COPYET_ACTIVE_ENV_KEYS" "$key"
    fi

    printf -v "$key" '%s' "$val"
    export "${key?}"
    return 0
}

__copyet_state_env_rollback() {
    local list="${COPYET_ACTIVE_ENV_KEYS:-}"
    local keys=()
    local line="" idx=0 key="" set_var="" val_var=""

    [ -n "$list" ] || return 0

    while IFS= read -r line; do
        [ -n "$line" ] && keys+=("$line")
    done <<< "$list"

    if [ "${#keys[@]}" -gt 0 ]; then
        for ((idx = ${#keys[@]} - 1; idx >= 0; idx--)); do
            key="${keys[$idx]}"
            set_var="COPYET_ACTIVE_SAVED_ENV_SET_${key}"
            val_var="COPYET_ACTIVE_SAVED_ENV_VAL_${key}"

            if [ "${!set_var:-0}" = "1" ]; then
                printf -v "$key" '%s' "${!val_var:-}"
                export "${key?}"
            else
                unset -- "$key"
            fi

            unset -- "$set_var" "$val_var"
        done
    fi

    export COPYET_ACTIVE_ENV_KEYS=""
    return 0
}

# --- Foreign / Existing Environment Deactivation (Standard Env Checks Only) ---

__copyet_state_deactivate_foreign_env() {
    local announce="${1:-0}"
    local deactivated=0
    local guard=0

    # Deactivate active Python Venv via standard $VIRTUAL_ENV
    if [ -n "${VIRTUAL_ENV:-}" ]; then
        local prior_venv="$VIRTUAL_ENV"
        if declare -F deactivate >/dev/null 2>&1; then
            [ "$announce" -eq 1 ] && __copyet_ui_info "Deactivating prior Python venv: ${prior_venv}"
            deactivate >/dev/null 2>&1 || true
            deactivated=1
        fi
        if [ -n "${VIRTUAL_ENV:-}" ]; then
            __copyet_ui_warn "External Python venv (${VIRTUAL_ENV}) could not be deactivated automatically; PATH may still reference it."
        fi
    fi

    # Deactivate active Conda/Mamba/Micromamba via standard $CONDA_PREFIX
    while [ -n "${CONDA_PREFIX:-}" ] && [ "$guard" -lt 10 ]; do
        guard=$((guard + 1))
        local prev_prefix="$CONDA_PREFIX"

        if declare -F micromamba >/dev/null 2>&1 && [ -n "${MAMBA_ROOT_PREFIX:-}" ]; then
            [ "$announce" -eq 1 ] && __copyet_ui_info "Deactivating prior Micromamba env: ${prev_prefix}"
            micromamba deactivate >/dev/null 2>&1 || true
        elif declare -F mamba >/dev/null 2>&1; then
            [ "$announce" -eq 1 ] && __copyet_ui_info "Deactivating prior Mamba env: ${prev_prefix}"
            mamba deactivate >/dev/null 2>&1 || true
        elif declare -F conda >/dev/null 2>&1; then
            [ "$announce" -eq 1 ] && __copyet_ui_info "Deactivating prior Conda env: ${prev_prefix}"
            conda deactivate >/dev/null 2>&1 || true
        else
            break
        fi

        deactivated=1
        # Stop if deactivate did not change CONDA_PREFIX (prevents infinite loop)
        if [ "${CONDA_PREFIX:-}" = "$prev_prefix" ]; then
            break
        fi
    done

    if [ -n "${CONDA_PREFIX:-}" ]; then
        __copyet_ui_warn "External Conda environment (${CONDA_PREFIX}) is still active and could not be deactivated automatically; run 'conda deactivate' if conflicts occur."
    fi

    if [ "$deactivated" -eq 1 ]; then
        return 0
    fi
    return 1
}

# --- Full Active State Unload / Rollback ---

__copyet_state_rollback_all() {
    local active_type="${COPYET_ACTIVE_TYPE:-}"
    local active_mgr="${COPYET_ACTIVE_MANAGER:-}"
    local root="${COPYET_ROOT:-}"

    # 1. Restore login-node thread limiter first (if applied)
    if declare -F __copyet_limiter_restore >/dev/null 2>&1; then
        __copyet_limiter_restore
    fi

    # 2. Deactivate active runtime cleanly
    case "$active_type" in
        conda)
            if [ -r "$root/lib/runtimes/conda.sh" ]; then
                # shellcheck source=/dev/null
                source "$root/lib/runtimes/conda.sh" || true
                if declare -F __copyet_runtime_conda_unload >/dev/null 2>&1; then
                    __copyet_runtime_conda_unload "$active_mgr" || true
                fi
            fi
            ;;
        venv)
            if [ -r "$root/lib/runtimes/venv.sh" ]; then
                # shellcheck source=/dev/null
                source "$root/lib/runtimes/venv.sh" || true
                if declare -F __copyet_runtime_venv_unload >/dev/null 2>&1; then
                    __copyet_runtime_venv_unload || true
                fi
            fi
            ;;
        apptainer)
            if [ -r "$root/lib/runtimes/apptainer.sh" ]; then
                # shellcheck source=/dev/null
                source "$root/lib/runtimes/apptainer.sh" || true
                if declare -F __copyet_runtime_apptainer_unload >/dev/null 2>&1; then
                    __copyet_runtime_apptainer_unload || true
                fi
            fi
            ;;
    esac

    # 3. Revert [env] overrides (restoring prior values or unsetting)
    __copyet_state_env_rollback

    # 4. Revert [deps] PATH prepend/append entries
    __copyet_state_path_rollback

    # 5. Revert [deps] + provider Lmod modules in reverse LIFO order
    __copyet_state_lmod_rollback

    # 6. Restore PS1 to pre-load snapshot
    if [ "${COPYET_ACTIVE_SAVED_PS1_SET:-0}" = "1" ]; then
        PS1="${COPYET_ACTIVE_SAVED_PS1:-}"
    elif [ "${COPYET_ACTIVE_SAVED_PS1_SET+x}" = "x" ]; then
        unset PS1
    fi

    # 7. Clear all COPYET_ACTIVE_* tracking variables
    __copyet_state_clear_all
    return 0
}
