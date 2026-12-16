# shellcheck shell=bash
# Load a copyet module with tracked dependencies, env vars, runtime activation,
# login-node limiter, and atomic rollback on failure.

# Emits transparent warnings about pre-existing shell state (unrelated Lmod
# Conda/Python modules or leaking PYTHONHOME/PYTHONPATH) without silently
# mutating user-loaded Lmod modules.
__copyet_load_warn_shell_conflicts() {
    local mod_type="$1"
    local provider="$2"
    local source_ref="$3"
    local loaded_parts=() lm="" fam="" fam_lc=""

    if [ -n "${LOADEDMODULES:-}" ]; then
        IFS=':' read -r -a loaded_parts <<< "$LOADEDMODULES"
        if [ "${#loaded_parts[@]}" -gt 0 ]; then
            for lm in "${loaded_parts[@]}"; do
                [ -n "$lm" ] || continue
                fam="${lm%%/*}"
                fam_lc="${fam,,}"

                case "$mod_type" in
                    venv)
                        case "$fam_lc" in
                            *conda*|*miniforge*|*mamba*)
                                __copyet_ui_warn "Conda Lmod module '${lm}' is already loaded in this shell. Tools missing from this venv may fall back to it; run 'module unload ${lm}' for strict isolation."
                                ;;
                            python|python3)
                                if [ "$provider" != "lmod" ]; then
                                    __copyet_ui_warn "Python Lmod module '${lm}' is already loaded in this shell; run 'module unload ${lm}' if PATH conflicts occur."
                                fi
                                ;;
                        esac
                        ;;
                    conda)
                        case "$fam_lc" in
                            *conda*|*miniforge*|*mamba*)
                                if [ "$provider" = "lmod" ] && [ -n "$source_ref" ]; then
                                    # Same exact module (already our provider) or same family
                                    # (handled with explicit swap+restore warning by state.sh)
                                    if [ "$lm" = "$source_ref" ] || [ "$fam" = "${source_ref%%/*}" ]; then
                                        continue
                                    fi
                                fi
                                __copyet_ui_warn "Conda Lmod module '${lm}' is already loaded in this shell; run 'module unload ${lm}' if PATH or library conflicts occur."
                                ;;
                        esac
                        ;;
                esac
            done
        fi
    fi

    case "$mod_type" in
        conda|venv)
            if [ -n "${PYTHONHOME:-}" ]; then
                __copyet_ui_warn "PYTHONHOME is set (${PYTHONHOME}), which can break Python environment isolation; consider 'unset PYTHONHOME'."
            fi
            if [ -n "${PYTHONPATH:-}" ]; then
                __copyet_ui_warn "PYTHONPATH is set (${PYTHONPATH}); external packages may shadow packages inside this environment."
            fi
            ;;
        apptainer)
            local has_cleanenv=0 fl=""
            if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
                for fl in "${__COPYET_MOD_FLAGS_LINES[@]}"; do
                    case " ${fl} " in
                        *" --cleanenv "*|*" -e "*) has_cleanenv=1; break ;;
                    esac
                done
            fi
            if [ "$has_cleanenv" -eq 0 ] && { [ -n "${PYTHONPATH:-}" ] || [ -n "${PYTHONHOME:-}" ]; }; then
                __copyet_ui_warn "Host PYTHONPATH/PYTHONHOME is set in this shell and may leak into the container unless '--cleanenv' is used."
            fi
            ;;
    esac
    return 0
}

__copyet_cmd_load() {
    local batch_mode=0
    local query=""
    local arg=""

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_ui_header "Usage: pyet load [--batch] <module>"
                __copyet_ui_info "Activate a module (shorthand: 'pyet <module>')."
                __copyet_ui_info "  --batch   Force non-interactive batch mode for container modules."
                return 0
                ;;
            --batch)
                batch_mode=1
                shift
                ;;
            -*)
                __copyet_ui_err "Unknown option for 'load': $arg"
                return 2
                ;;
            *)
                if [ -z "$query" ]; then
                    query="$arg"
                else
                    __copyet_ui_err "Unexpected extra argument for 'load': $arg"
                    return 2
                fi
                shift
                ;;
        esac
    done

    if [ -z "$query" ]; then
        __copyet_ui_err "Usage: pyet load [--batch] <module>"
        return 2
    fi

    __copyet_require_registry || return 1
    __copyet_require_state || return 1

    # 1. Resolve module before mutating the caller's environment
    local rc=0
    __copyet_registry_resolve "$query" || rc=$?
    if [ "$rc" -eq 2 ]; then
        __copyet_ui_err "Invalid module identifier: '$query'"
        return 2
    elif [ "$rc" -ne 0 ]; then
        __copyet_ui_err "Module not found: '$query' (run 'pyet list' to inspect available modules)"
        return 1
    fi

    local w=""
    if [ "${#__COPYET_RES_WARNINGS[@]}" -gt 0 ]; then
        for w in "${__COPYET_RES_WARNINGS[@]}"; do
            __copyet_ui_warn "$w"
        done
    fi

    if [ "${#__COPYET_RES_SHADOW_ROOTS[@]}" -gt 0 ]; then
        __copyet_ui_warn "Module '${__COPYET_RES_ID}' from ${__COPYET_RES_ROOT} shadows match in ${__COPYET_RES_SHADOW_ROOTS[0]}"
    fi

    # 2. Parse and validate .copyet metadata (strictly data-only)
    if ! __copyet_mod_read "$__COPYET_RES_FILE"; then
        __copyet_ui_err "Failed to parse module '${__COPYET_RES_ID}': ${__COPYET_MOD_ERROR}"
        return 1
    fi
    if ! __copyet_mod_validate; then
        __copyet_ui_err "Invalid module '${__COPYET_RES_ID}': ${__COPYET_MOD_ERROR}"
        return 1
    fi

    # 3. Load and pre-validate runtime before unloading any currently active env
    local mod_type="$__COPYET_MOD_TYPE"
    local runtime_file="${COPYET_ROOT:-}/lib/runtimes/${mod_type}.sh"
    if [ ! -r "$runtime_file" ]; then
        __copyet_ui_err "Runtime '${mod_type}' is not available in this build."
        return 1
    fi

    # shellcheck source=/dev/null
    source "$runtime_file" || return 1

    local validate_fn="__copyet_runtime_${mod_type}_validate"
    if declare -F "$validate_fn" >/dev/null 2>&1; then
        "$validate_fn" "$__COPYET_MOD_ENV_PATH" || return 1
    fi

    # 4. Unload any active copyet module (including LN-inherited sbatch state) or foreign env
    if [ -n "${COPYET_ACTIVE_MODULE:-}" ] || [ "${COPYET_ACTIVE_LIMITER_APPLIED:-0}" = "1" ]; then
        local prev_copyet_mod="${COPYET_ACTIVE_MODULE:-}"
        __copyet_state_rollback_all
        if [ -n "$prev_copyet_mod" ]; then
            __copyet_ui_info "Unloaded previous module: ${prev_copyet_mod}"
        fi
    fi
    __copyet_state_deactivate_foreign_env 1 || true

    # 4b. Warn transparently about remaining pre-existing shell conflicts
    __copyet_load_warn_shell_conflicts "$mod_type" "$__COPYET_MOD_PROVIDER" "$__COPYET_MOD_SOURCE"

    # 5. Begin tracked activation session
    __copyet_state_begin \
        "$__COPYET_RES_ID" \
        "$__COPYET_RES_FILE" \
        "$__COPYET_MOD_TYPE" \
        "$__COPYET_MOD_PROVIDER" \
        "$__COPYET_MOD_SOURCE" \
        "$__COPYET_MOD_MANAGER" \
        "$__COPYET_MOD_ENV_PATH"

    # 6. Apply [deps] lmod
    local dep=""
    if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
        for dep in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
            if ! __copyet_state_lmod_load "$dep"; then
                __copyet_state_rollback_all
                return 1
            fi
        done
    fi

    # 7. Apply [deps] path_prepend (reverse order so first listed has highest priority)
    local idx=0
    if [ "${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}" -gt 0 ]; then
        for ((idx = ${#__COPYET_MOD_DEPS_PATH_PREPEND[@]} - 1; idx >= 0; idx--)); do
            __copyet_state_path_prepend "${__COPYET_MOD_DEPS_PATH_PREPEND[$idx]}"
        done
    fi

    # 8. Apply [deps] path_append
    if [ "${#__COPYET_MOD_DEPS_PATH_APPEND[@]}" -gt 0 ]; then
        for dep in "${__COPYET_MOD_DEPS_PATH_APPEND[@]}"; do
            __copyet_state_path_append "$dep"
        done
    fi

    # 9. Apply [env] overrides (each prior value saved before mutation)
    if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
        for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
            __copyet_state_env_set "${__COPYET_MOD_ENV_KEYS[$idx]}" "${__COPYET_MOD_ENV_VALS[$idx]}"
        done
    fi

    # 10. Activate runtime (rolls back all prior steps on failure)
    local act_rc=0
    case "$mod_type" in
        conda)
            __copyet_runtime_conda_load \
                "$__COPYET_MOD_PROVIDER" \
                "$__COPYET_MOD_SOURCE" \
                "$__COPYET_MOD_MANAGER" \
                "$__COPYET_MOD_ENV_PATH" || act_rc=$?
            ;;
        venv)
            __copyet_runtime_venv_load \
                "$__COPYET_MOD_PROVIDER" \
                "$__COPYET_MOD_SOURCE" \
                "$__COPYET_MOD_ENV_PATH" || act_rc=$?
            ;;
        apptainer)
            __copyet_runtime_apptainer_load \
                "$__COPYET_MOD_PROVIDER" \
                "$__COPYET_MOD_SOURCE" \
                "$__COPYET_MOD_MANAGER" \
                "$__COPYET_MOD_ENV_PATH" \
                "$batch_mode" || act_rc=$?
            ;;
        *)
            __copyet_ui_err "Unsupported runtime type: '${mod_type}'"
            act_rc=1
            ;;
    esac

    if [ "$act_rc" -ne 0 ]; then
        __copyet_state_rollback_all
        return "$act_rc"
    fi

    # 11. Apply login-node thread limiter if enabled in copyet.conf and outside scheduler job
    __copyet_limiter_apply || true

    # For interactive Apptainer sessions (M4), runtime_apptainer_load cleans up on shell exit
    if [ -n "${COPYET_ACTIVE_MODULE:-}" ]; then
        __copyet_ui_ok "Loaded ${COPYET_ACTIVE_MODULE} $(__copyet_ui_type_badge "$COPYET_ACTIVE_TYPE")"
        if [ "${COPYET_ACTIVE_LIMITER_APPLIED:-0}" = "1" ]; then
            __copyet_ui_kv "Limiter" "active (${COPYET_ACTIVE_LIMITER_CORES:-4} threads; login node)"
        fi
    fi

    return 0
}
