# shellcheck shell=bash
# Apptainer / Singularity runtime lifecycle:
#   - GPU auto-detection (NVIDIA --nv / AMD --rocm) with conflict warning & dedup
#   - Stateless-node TMPDIR / CACHEDIR guardrails
#   - Trap-safe interactive container shell with in-container `pyet exit` shim
#   - Non-interactive / Slurm batch mode arming `bin/pyet-run`
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_runtime_apptainer_require_provider() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"
    if [ "${__COPYET_CONT_PROV_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_container_provider_prepare >/dev/null 2>&1; then
        if [ ! -r "$root/lib/providers/container_provider.sh" ]; then
            __copyet_ui_err "Missing container provider library: $root/lib/providers/container_provider.sh"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$root/lib/providers/container_provider.sh" || return 1
        __COPYET_CONT_PROV_LOADED_KEY="$load_key"
    fi
    return 0
}

__copyet_runtime_apptainer_validate() {
    local env_path="$1"

    if [ -z "$env_path" ] || [ ! -e "$env_path" ]; then
        __copyet_ui_err "Container image not found: '${env_path}'"
        return 1
    fi
    if [ ! -f "$env_path" ] && [ ! -d "$env_path" ]; then
        __copyet_ui_err "Container target must be a .sif file or sandbox directory: '${env_path}'"
        return 1
    fi
    if [ ! -r "$env_path" ]; then
        __copyet_ui_err "Container image is not readable: '${env_path}'"
        return 1
    fi
    return 0
}

# --- GPU Auto-Detection & Flag Merging ---

__copyet_apptainer_detect_gpu() {
    local has_nvidia=0 has_amd=0
    local kfd_path="${COPYET_MOCK_KFD_PATH:-/dev/kfd}"

    __COPYET_GPU_FLAG=""
    __COPYET_GPU_VENDOR=""

    if [ -n "${CUDA_VISIBLE_DEVICES:-}" ] && [ "$CUDA_VISIBLE_DEVICES" != "NoDevFiles" ]; then
        has_nvidia=1
    elif command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
        has_nvidia=1
    fi

    if [ -n "${ROCR_VISIBLE_DEVICES:-}" ] || [ -e "$kfd_path" ]; then
        has_amd=1
    elif command -v rocm-smi >/dev/null 2>&1 && rocm-smi --showid >/dev/null 2>&1; then
        has_amd=1
    fi

    # Fallback: Slurm GPU allocation without vendor-specific vars/tools in test/minimal envs
    # Note: SLURM_JOB_GPUS holds GPU device indices (e.g. "0" or "0,1"), so "0" IS a valid GPU!
    if [ "$has_nvidia" -eq 0 ] && [ "$has_amd" -eq 0 ] && [ -n "${SLURM_JOB_GPUS:-}" ]; then
        case "${SLURM_JOB_GPUS,,}" in
            none|"") ;;
            *) has_nvidia=1 ;;
        esac
    fi

    if [ "$has_nvidia" -eq 1 ]; then
        __COPYET_GPU_FLAG="--nv"
        __COPYET_GPU_VENDOR="NVIDIA"
    elif [ "$has_amd" -eq 1 ]; then
        __COPYET_GPU_FLAG="--rocm"
        __COPYET_GPU_VENDOR="AMD"
    fi
}

__copyet_apptainer_flag_present() {
    local needle="$1"
    shift
    local f=""
    for f in "$@"; do
        if [ "$f" = "$needle" ]; then
            return 0
        fi
    done
    return 1
}

# Builds deduplicated __COPYET_APPTAINER_FLAGS from module [flags], extra tokens, and GPU detection.
__copyet_apptainer_build_flags() {
    local extra_tokens=("$@")
    local raw_flags=()
    local explicit_nv=0 explicit_rocm=0
    local tok=""

    __COPYET_APPTAINER_FLAGS=()
    __COPYET_GPU_AUTO_ADDED=0

    if [ "${#__COPYET_MOD_FLAGS_TOKENS[@]}" -gt 0 ]; then
        raw_flags+=("${__COPYET_MOD_FLAGS_TOKENS[@]}")
    fi
    if [ "${#extra_tokens[@]}" -gt 0 ]; then
        raw_flags+=("${extra_tokens[@]}")
    fi

    if [ "${#raw_flags[@]}" -gt 0 ]; then
        for tok in "${raw_flags[@]}"; do
            case "$tok" in
                --nv)
                    explicit_nv=1
                    if ! __copyet_apptainer_flag_present "--nv" ${__COPYET_APPTAINER_FLAGS[@]+"${__COPYET_APPTAINER_FLAGS[@]}"}; then
                        __COPYET_APPTAINER_FLAGS+=("$tok")
                    fi
                    ;;
                --rocm)
                    explicit_rocm=1
                    if ! __copyet_apptainer_flag_present "--rocm" ${__COPYET_APPTAINER_FLAGS[@]+"${__COPYET_APPTAINER_FLAGS[@]}"}; then
                        __COPYET_APPTAINER_FLAGS+=("$tok")
                    fi
                    ;;
                --cleanenv|--containall|--contain|--fakeroot|--writable-tmpfs|--no-home)
                    if ! __copyet_apptainer_flag_present "$tok" ${__COPYET_APPTAINER_FLAGS[@]+"${__COPYET_APPTAINER_FLAGS[@]}"}; then
                        __COPYET_APPTAINER_FLAGS+=("$tok")
                    fi
                    ;;
                *)
                    __COPYET_APPTAINER_FLAGS+=("$tok")
                    ;;
            esac
        done
    fi

    __copyet_apptainer_detect_gpu
    if [ -n "$__COPYET_GPU_FLAG" ]; then
        if [ "$__COPYET_GPU_FLAG" = "--nv" ]; then
            if [ "$explicit_rocm" -eq 1 ] && [ "$explicit_nv" -eq 0 ]; then
                __copyet_ui_warn "Explicit '--rocm' conflicts with auto-detected NVIDIA GPU ('--nv'); keeping explicit flag."
            elif [ "$explicit_nv" -eq 0 ]; then
                __COPYET_APPTAINER_FLAGS+=("--nv")
                __COPYET_GPU_AUTO_ADDED=1
            fi
        elif [ "$__COPYET_GPU_FLAG" = "--rocm" ]; then
            if [ "$explicit_nv" -eq 1 ] && [ "$explicit_rocm" -eq 0 ]; then
                __copyet_ui_warn "Explicit '--nv' conflicts with auto-detected AMD GPU ('--rocm'); keeping explicit flag."
            elif [ "$explicit_rocm" -eq 0 ]; then
                __COPYET_APPTAINER_FLAGS+=("--rocm")
                __COPYET_GPU_AUTO_ADDED=1
            fi
        fi
    fi
}

# --- Stateless Node TMPDIR / CACHEDIR Guardrails ---

__copyet_apptainer_apply_dirs() {
    local tmp_dir="${__COPYET_CFG_APPTAINER_TMPDIR:-}"
    local cache_dir="${__COPYET_CFG_APPTAINER_CACHEDIR:-}"

    if [ -n "$tmp_dir" ]; then
        mkdir -p "$tmp_dir" 2>/dev/null || true
        if [ -z "${APPTAINER_TMPDIR:-}" ]; then
            __copyet_state_env_set "APPTAINER_TMPDIR" "$tmp_dir"
        fi
        if [ -z "${SINGULARITY_TMPDIR:-}" ]; then
            __copyet_state_env_set "SINGULARITY_TMPDIR" "$tmp_dir"
        fi
    fi

    if [ -n "$cache_dir" ]; then
        mkdir -p "$cache_dir" 2>/dev/null || true
        if [ -z "${APPTAINER_CACHEDIR:-}" ]; then
            __copyet_state_env_set "APPTAINER_CACHEDIR" "$cache_dir"
        fi
        if [ -z "${SINGULARITY_CACHEDIR:-}" ]; then
            __copyet_state_env_set "SINGULARITY_CACHEDIR" "$cache_dir"
        fi
    fi
}

# --- Trap-Safe Restore Helper (Zero eval) ---

__copyet_apptainer_restore_trap() {
    local sig="$1"
    local saved="$2"
    local body=""

    if [ -z "$saved" ]; then
        trap - "$sig"
        return 0
    fi

    # Format emitted by `trap -p <sig>` is: trap -- '<cmd>' SIG<SIG>
    body="${saved#trap -- \'}"
    body="${body%\' SIG*}"
    # Unescape Bash single-quote escape sequence '\'' -> '
    body="${body//\'\\\'\'/\'}"
    trap -- "$body" "$sig"
}

__copyet_apptainer_cleanup_shim() {
    if [ -n "${__COPYET_SHIM_DIR:-}" ] && [ -d "$__COPYET_SHIM_DIR" ]; then
        rm -rf -- "$__COPYET_SHIM_DIR"
    fi
    unset __COPYET_SHIM_DIR
}

# --- Interactive Session ---

__copyet_apptainer_run_interactive() {
    local container_bin="$1"
    local env_path="$2"
    local extra_raw=""
    local extra_tokens=()
    local root="${COPYET_ROOT:-}"
    local shim_src="${root}/share/container-shims/exit-shim.sh"
    local shim_dir=""
    local container_shim_dir="/tmp/.copyet-shim"
    local saved_int_trap="" saved_term_trap=""
    local run_rc=0 exited_by_shim=0

    __copyet_ui_kv "Activating" "${COPYET_ACTIVE_MODULE:-unknown} $(__copyet_ui_type_badge "apptainer")"

    # Preview GPU detection before prompting for extra flags
    __copyet_apptainer_detect_gpu
    if [ -n "$__COPYET_GPU_FLAG" ]; then
        __copyet_ui_kv "GPU detect" "${__COPYET_GPU_VENDOR} GPU -> will auto-add ${__COPYET_GPU_FLAG} (unless overridden)"
    fi

    printf '\n'
    if __copyet_ui_read extra_raw "Extra Apptainer flags (Enter to skip): " 1; then
        extra_raw="${extra_raw%$'\r'}"
        if [ -n "$extra_raw" ]; then
            if ! __copyet_tokenize_flags "$extra_raw"; then
                __copyet_ui_err "Unterminated quote in extra Apptainer flags."
                return 1
            fi
            if [ "${#__COPYET_TOKENS[@]}" -gt 0 ]; then
                extra_tokens=("${__COPYET_TOKENS[@]}")
            fi
        fi
    fi
    printf '\n'

    # Build final merged & deduplicated flags once
    __copyet_apptainer_build_flags ${extra_tokens[@]+"${extra_tokens[@]}"}

    # Prepare temporary exit shim directory
    local shim_base="${TMPDIR:-/tmp}"
    if ! shim_dir="$(mktemp -d "${shim_base}/copyet-shim.XXXXXX" 2>/dev/null)"; then
        __copyet_ui_err "Failed to create temporary container shim directory in '${shim_base}'."
        return 1
    fi
    __COPYET_SHIM_DIR="$shim_dir"

    if [ -r "$shim_src" ]; then
        cp "$shim_src" "${shim_dir}/pyet"
        cp "$shim_src" "${shim_dir}/copyet"
        chmod 755 "${shim_dir}/pyet" "${shim_dir}/copyet"
    fi

    # Save prior bind, prepend-path & in-container marker vars (non-clobbering)
    local saved_ab_set=0 saved_ab_val=""
    local saved_sb_set=0 saved_sb_val=""
    local saved_ap_set=0 saved_ap_val=""
    local saved_sp_set=0 saved_sp_val=""
    local saved_aic_set=0 saved_aic_val=""
    local saved_sic_set=0 saved_sic_val=""

    [ -n "${APPTAINER_BIND+x}" ] && { saved_ab_set=1; saved_ab_val="$APPTAINER_BIND"; }
    [ -n "${SINGULARITY_BIND+x}" ] && { saved_sb_set=1; saved_sb_val="$SINGULARITY_BIND"; }
    [ -n "${APPTAINERENV_PREPEND_PATH+x}" ] && { saved_ap_set=1; saved_ap_val="$APPTAINERENV_PREPEND_PATH"; }
    [ -n "${SINGULARITYENV_PREPEND_PATH+x}" ] && { saved_sp_set=1; saved_sp_val="$SINGULARITYENV_PREPEND_PATH"; }
    [ -n "${APPTAINERENV_COPYET_IN_CONTAINER+x}" ] && { saved_aic_set=1; saved_aic_val="$APPTAINERENV_COPYET_IN_CONTAINER"; }
    [ -n "${SINGULARITYENV_COPYET_IN_CONTAINER+x}" ] && { saved_sic_set=1; saved_sic_val="$SINGULARITYENV_COPYET_IN_CONTAINER"; }

    local shim_bind="${shim_dir}:${container_shim_dir}"
    if [ -n "${APPTAINER_BIND:-}" ]; then
        export APPTAINER_BIND="${APPTAINER_BIND},${shim_bind}"
    else
        export APPTAINER_BIND="$shim_bind"
    fi
    if [ -n "${SINGULARITY_BIND:-}" ]; then
        export SINGULARITY_BIND="${SINGULARITY_BIND},${shim_bind}"
    else
        export SINGULARITY_BIND="$shim_bind"
    fi

    if [ -n "${APPTAINERENV_PREPEND_PATH:-}" ]; then
        export APPTAINERENV_PREPEND_PATH="${container_shim_dir}:${APPTAINERENV_PREPEND_PATH}"
    else
        export APPTAINERENV_PREPEND_PATH="$container_shim_dir"
    fi
    if [ -n "${SINGULARITYENV_PREPEND_PATH:-}" ]; then
        export SINGULARITYENV_PREPEND_PATH="${container_shim_dir}:${SINGULARITYENV_PREPEND_PATH}"
    else
        export SINGULARITYENV_PREPEND_PATH="$container_shim_dir"
    fi

    export APPTAINERENV_COPYET_IN_CONTAINER="1"
    export SINGULARITYENV_COPYET_IN_CONTAINER="1"

    # Save caller INT/TERM traps before setting temporary cleanup trap
    saved_int_trap="$(trap -p INT || true)"
    saved_term_trap="$(trap -p TERM || true)"
    trap '__copyet_apptainer_cleanup_shim' INT TERM

    # Run inside a subshell with host copyet/pyet functions unset so exported
    # BASH_FUNC_copyet%%/BASH_FUNC_pyet%% never shadow the in-container exit shim.
    # Avoid `exec` so Apptainer's SIGHUP exit returns status 129 cleanly without
    # the host shell printing a noisy multi-line `Hangup (...)` subshell dump.
    __copyet_ui_info "Launching interactive container shell (run 'pyet exit' or 'exit' to leave)..."
    (
        unset -f copyet pyet 2>/dev/null || true
        if [ "${#__COPYET_APPTAINER_FLAGS[@]}" -gt 0 ]; then
            "$container_bin" run "${__COPYET_APPTAINER_FLAGS[@]}" "$env_path"
        else
            "$container_bin" run "$env_path"
        fi
    ) || run_rc=$?

    # Detect intentional `pyet exit` before deleting temp shim dir
    if [ -e "${shim_dir}/.exited_by_shim" ]; then
        exited_by_shim=1
    fi

    # Restore caller traps, clean temp shim dir, and restore bind/path env vars
    __copyet_apptainer_restore_trap INT "$saved_int_trap"
    __copyet_apptainer_restore_trap TERM "$saved_term_trap"
    __copyet_apptainer_cleanup_shim

    if [ "$saved_ab_set" -eq 1 ]; then export APPTAINER_BIND="$saved_ab_val"; else unset APPTAINER_BIND; fi
    if [ "$saved_sb_set" -eq 1 ]; then export SINGULARITY_BIND="$saved_sb_val"; else unset SINGULARITY_BIND; fi
    if [ "$saved_ap_set" -eq 1 ]; then export APPTAINERENV_PREPEND_PATH="$saved_ap_val"; else unset APPTAINERENV_PREPEND_PATH; fi
    if [ "$saved_sp_set" -eq 1 ]; then export SINGULARITYENV_PREPEND_PATH="$saved_sp_val"; else unset SINGULARITYENV_PREPEND_PATH; fi
    if [ "$saved_aic_set" -eq 1 ]; then export APPTAINERENV_COPYET_IN_CONTAINER="$saved_aic_val"; else unset APPTAINERENV_COPYET_IN_CONTAINER; fi
    if [ "$saved_sic_set" -eq 1 ]; then export SINGULARITYENV_COPYET_IN_CONTAINER="$saved_sic_val"; else unset SINGULARITYENV_COPYET_IN_CONTAINER; fi

    # Clean up host-side module state since the interactive container session ended
    __copyet_state_rollback_all

    if [ "$exited_by_shim" -eq 1 ] && { [ "$run_rc" -eq 129 ] || [ "$run_rc" -eq 143 ]; }; then
        run_rc=0
    fi

    return "$run_rc"
}

# --- Batch Session (Arms bin/pyet-run) ---

__copyet_apptainer_arm_batch() {
    local container_bin="$1"
    local env_path="$2"
    local serialized="" tok=""

    __copyet_apptainer_build_flags

    if [ "${#__COPYET_APPTAINER_FLAGS[@]}" -gt 0 ]; then
        for tok in "${__COPYET_APPTAINER_FLAGS[@]}"; do
            if [ -z "$serialized" ]; then
                serialized="$tok"
            else
                serialized="${serialized}"$'\x1f'"${tok}"
            fi
        done
    fi

    export COPYET_ACTIVE_CONTAINER_CMD="$container_bin"
    export COPYET_ACTIVE_CONTAINER_IMAGE="$env_path"
    export COPYET_ACTIVE_CONTAINER_FLAGS="$serialized"
    return 0
}

# --- Runtime Entrypoints ---

__copyet_runtime_apptainer_load() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local env_path="$4"
    local batch_mode="${5:-0}"
    local is_interactive=0

    __copyet_runtime_apptainer_validate "$env_path" || return 1
    __copyet_runtime_apptainer_require_provider || return 1
    __copyet_container_provider_prepare "$provider" "$source_ref" "$manager" || return 1
    __copyet_apptainer_apply_dirs

    if [ "$batch_mode" -eq 0 ]; then
        if [[ $- == *i* && -t 0 ]] || [ "${COPYET_FORCE_INTERACTIVE:-0}" = "1" ]; then
            is_interactive=1
        fi
    fi

    if [ "$is_interactive" -eq 1 ]; then
        __copyet_apptainer_run_interactive "$__COPYET_CONTAINER_BIN" "$env_path"
    else
        __copyet_apptainer_arm_batch "$__COPYET_CONTAINER_BIN" "$env_path"
    fi
}

__copyet_runtime_apptainer_unload() {
    unset COPYET_ACTIVE_CONTAINER_CMD
    unset COPYET_ACTIVE_CONTAINER_IMAGE
    unset COPYET_ACTIVE_CONTAINER_FLAGS
    return 0
}

__copyet_runtime_apptainer_pull() {
    local provider="$1"
    local source_ref="$2"
    local manager="$3"
    local image_path="$4"
    local uri="$5"
    local parent_dir=""

    if [ -z "$uri" ]; then
        __copyet_ui_err "Container pull requires a source URI (e.g., docker://repo/image:tag)."
        return 1
    fi

    if [ -e "$image_path" ]; then
        __copyet_ui_err "Target container image already exists: '${image_path}'"
        return 1
    fi

    parent_dir="$(dirname -- "$image_path")"
    mkdir -p "$parent_dir" || {
        __copyet_ui_err "Cannot create parent directory: '${parent_dir}'"
        return 1
    }

    __copyet_runtime_apptainer_require_provider || return 1

    # Run pull in subshell with TMPDIR/CACHEDIR guardrails (never pollutes caller shell)
    (
        if [ "$provider" = "lmod" ]; then
            if declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1; then
                module load "$source_ref" || return 1
            else
                __copyet_ui_err "Lmod 'module' command not found while loading '${source_ref}'."
                return 1
            fi
        fi

        if ! __copyet_container_provider_locate "$provider" "$source_ref" "$manager" || [ -z "${__COPYET_CONTAINER_BIN:-}" ]; then
            __copyet_ui_err "Could not locate '${manager}' executable for provider '${provider}' (${source_ref})."
            return 1
        fi

        if [ -z "${APPTAINER_TMPDIR:-}" ] && [ -n "${__COPYET_CFG_APPTAINER_TMPDIR:-}" ]; then
            mkdir -p "$__COPYET_CFG_APPTAINER_TMPDIR" 2>/dev/null || true
            export APPTAINER_TMPDIR="$__COPYET_CFG_APPTAINER_TMPDIR"
            export SINGULARITY_TMPDIR="$__COPYET_CFG_APPTAINER_TMPDIR"
        fi
        if [ -z "${APPTAINER_CACHEDIR:-}" ] && [ -n "${__COPYET_CFG_APPTAINER_CACHEDIR:-}" ]; then
            mkdir -p "$__COPYET_CFG_APPTAINER_CACHEDIR" 2>/dev/null || true
            export APPTAINER_CACHEDIR="$__COPYET_CFG_APPTAINER_CACHEDIR"
            export SINGULARITY_CACHEDIR="$__COPYET_CFG_APPTAINER_CACHEDIR"
        fi

        "$__COPYET_CONTAINER_BIN" pull "$image_path" "$uri"
    )
}
