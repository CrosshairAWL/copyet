# shellcheck shell=bash
# Diagnostics and module validation (`pyet doctor [mod | --all]`).
# Read-only: never mutates modules or caller environment.

__copyet_doctor_require_helpers() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"

    __copyet_require_registry || return 1

    if [ "${__COPYET_DETECT_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_detect_conda_providers >/dev/null 2>&1; then
        if [ -r "$root/lib/providers/detect.sh" ]; then
            # shellcheck source=/dev/null
            source "$root/lib/providers/detect.sh" || return 1
            __COPYET_DETECT_LOADED_KEY="$load_key"
        fi
    fi

    if [ "${__COPYET_APPTAINER_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_apptainer_detect_gpu >/dev/null 2>&1; then
        if [ -r "$root/lib/runtimes/apptainer.sh" ]; then
            # shellcheck source=/dev/null
            source "$root/lib/runtimes/apptainer.sh" || return 1
            __COPYET_APPTAINER_LOADED_KEY="$load_key"
        fi
    fi
    return 0
}

__copyet_doctor_lmod_exists() {
    local want="$1"
    local m=""

    __copyet_detect_lmod_matching '.'
    if [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ]; then
        for m in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            if [ "$m" = "$want" ]; then
                return 0
            fi
        done
    fi
    return 1
}

# Validates a single .copyet module file.
# Increments __COPYET_DOC_ERRORS / __COPYET_DOC_WARNINGS.
__copyet_doctor_check_module_file() {
    local mod_id="$1"
    local file="$2"
    local errs=0 warns=0
    local msgs=()

    if ! __copyet_mod_read "$file"; then
        __copyet_ui_err "${mod_id}: parse error — ${__COPYET_MOD_ERROR} (${file})"
        __COPYET_DOC_ERRORS=$((__COPYET_DOC_ERRORS + 1))
        return 1
    fi

    if ! __copyet_mod_validate; then
        errs=$((errs + 1))
        msgs+=("ERR: schema invalid — ${__COPYET_MOD_ERROR}")
    fi

    # 1. Target env_path check
    local ep="${__COPYET_MOD_ENV_PATH:-}"
    case "${__COPYET_MOD_TYPE:-}" in
        conda)
            if [ ! -d "$ep" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: env_path not found: ${ep}")
            elif [ ! -d "${ep}/conda-meta" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: env_path missing conda-meta/: ${ep}")
            fi
            ;;
        venv)
            if [ ! -d "$ep" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: env_path not found: ${ep}")
            elif [ ! -r "${ep}/bin/activate" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: env_path missing bin/activate: ${ep}")
            fi
            ;;
        apptainer)
            if [ ! -e "$ep" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: container image not found: ${ep}")
            elif [ ! -r "$ep" ]; then
                errs=$((errs + 1))
                msgs+=("ERR: container image not readable: ${ep}")
            fi
            ;;
    esac

    # 2. Provider check
    local prov="${__COPYET_MOD_PROVIDER:-}"
    local src="${__COPYET_MOD_SOURCE:-}"
    local mgr="${__COPYET_MOD_MANAGER:-}"

    case "$prov" in
        lmod)
            if ! __copyet_detect_lmod_available; then
                warns=$((warns + 1))
                msgs+=("WARN: Lmod 'module' command unavailable to verify provider '${src}'")
            elif ! __copyet_doctor_lmod_exists "$src"; then
                errs=$((errs + 1))
                msgs+=("ERR: Lmod provider module not found: '${src}'")
            fi
            ;;
        local|system)
            if [ -n "$src" ] && [ "$src" != "none" ]; then
                local exp_src
                exp_src="$(__copyet_mod_expand_path "$src")"
                if [ ! -e "$exp_src" ] && ! type -P "$src" >/dev/null 2>&1 && ! type -P "$mgr" >/dev/null 2>&1; then
                    errs=$((errs + 1))
                    msgs+=("ERR: provider source not found: '${src}'")
                fi
            fi
            ;;
    esac

    # 3. [deps] lmod check
    if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
        local dep=""
        if ! __copyet_detect_lmod_available; then
            warns=$((warns + 1))
            msgs+=("WARN: Lmod unavailable to verify [deps] lmod (${__COPYET_MOD_DEPS_LMOD[*]})")
        else
            for dep in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
                if ! __copyet_doctor_lmod_exists "$dep"; then
                    errs=$((errs + 1))
                    msgs+=("ERR: Lmod dependency not found: '${dep}'")
                fi
            done
        fi
    fi

    __COPYET_DOC_ERRORS=$((__COPYET_DOC_ERRORS + errs))
    __COPYET_DOC_WARNINGS=$((__COPYET_DOC_WARNINGS + warns))

    if [ "$errs" -eq 0 ] && [ "$warns" -eq 0 ]; then
        __copyet_ui_ok "${mod_id} $(__copyet_ui_type_badge "$__COPYET_MOD_TYPE") (${file})"
        return 0
    fi

    local m=""
    if [ "$errs" -gt 0 ]; then
        __copyet_ui_err "${mod_id} $(__copyet_ui_type_badge "${__COPYET_MOD_TYPE:-invalid}") (${file})"
    else
        __copyet_ui_warn "${mod_id} $(__copyet_ui_type_badge "${__COPYET_MOD_TYPE:-invalid}") (${file})"
    fi
    for m in "${msgs[@]}"; do
        __copyet_ui_info "  ${m}"
    done

    [ "$errs" -eq 0 ]
}

__copyet_doctor_system_report() {
    local ver
    ver="$(__copyet_read_version)"

    __copyet_ui_box "pyet doctor" \
        "System & Environment Diagnostics — check install" \
        "health, detected providers, GPUs, and modules."
    printf '\n'
    __copyet_ui_kv "Version" "$ver"
    __copyet_ui_kv "Install mode" "${COPYET_INSTALL_MODE:-dev}"
    __copyet_ui_kv "Active root" "${COPYET_ROOT:-unknown}"
    __copyet_ui_kv "Site config" "${__COPYET_CFG_SITE_CONF_LOADED:-<none>}"
    __copyet_ui_kv "User config" "${__COPYET_CFG_USER_CONF_LOADED:-<none>}"
    if [ -n "${__COPYET_CFG_ADMIN_CONTACT:-}" ]; then
        __copyet_ui_kv "Admin contact" "$__COPYET_CFG_ADMIN_CONTACT"
    fi

    # Module roots
    __copyet_registry_get_roots
    printf '\n'
    __copyet_ui_section "COPYET_MODULEPATH"
    if [ "${#__COPYET_REG_ROOTS[@]}" -eq 0 ]; then
        __copyet_ui_warn "COPYET_MODULEPATH is empty."
    else
        local r="" title=""
        for r in "${__COPYET_REG_ROOTS[@]}"; do
            title="$(__copyet_registry_root_title "$r")"
            if [ -d "$r" ]; then
                __copyet_ui_ok "${r} [${title}]"
            else
                __copyet_ui_info "[--] ${r} [${title}] (not created yet)"
            fi
        done
    fi

    # Providers
    printf '\n'
    __copyet_ui_section "Detected Providers"

    __copyet_detect_conda_providers
    if [ "${#__COPYET_DET_LABELS[@]}" -gt 0 ]; then
        local lbl=""
        for lbl in "${__COPYET_DET_LABELS[@]}"; do
            __copyet_ui_kv "Conda" "$(__copyet_ui_style_trailing_badge "$lbl")"
        done
    else
        __copyet_ui_kv "Conda" "<none detected>"
    fi

    __copyet_detect_python_providers
    if [ "${#__COPYET_DET_LABELS[@]}" -gt 0 ]; then
        local lbl=""
        for lbl in "${__COPYET_DET_LABELS[@]}"; do
            __copyet_ui_kv "Python" "$(__copyet_ui_style_trailing_badge "$lbl")"
        done
    else
        __copyet_ui_kv "Python" "<none detected>"
    fi

    __copyet_detect_container_providers
    if [ "${#__COPYET_DET_LABELS[@]}" -gt 0 ]; then
        local lbl=""
        for lbl in "${__COPYET_DET_LABELS[@]}"; do
            __copyet_ui_kv "Container" "$(__copyet_ui_style_trailing_badge "$lbl")"
        done
    else
        __copyet_ui_kv "Container" "<none detected>"
    fi

    # GPU & Guardrails
    printf '\n'
    __copyet_ui_section "GPU & Runtime Guardrails"
    if declare -F __copyet_apptainer_detect_gpu >/dev/null 2>&1; then
        __copyet_apptainer_detect_gpu
        if [ -n "${__COPYET_GPU_FLAG:-}" ]; then
            __copyet_ui_kv "GPU detect" "${__COPYET_GPU_VENDOR} (${__COPYET_GPU_FLAG})" 15
        else
            __copyet_ui_kv "GPU detect" "none detected" 15
        fi
    fi

    __copyet_ui_kv "Limiter" "enabled=${__COPYET_CFG_LIMITER_ENABLE:-0}, cores=${__COPYET_CFG_LIMITER_CORES:-4}" 15
    __copyet_ui_kv "Apptainer tmp" "${__COPYET_CFG_APPTAINER_TMPDIR:-<unset>}" 15
    __copyet_ui_kv "Apptainer cache" "${__COPYET_CFG_APPTAINER_CACHEDIR:-<unset>}" 15
}

__copyet_cmd_doctor() {
    local check_all=0
    local target_mod=""
    local arg=""

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_ui_header "Usage: pyet doctor [module | --all]"
                __copyet_ui_info "Check install health, providers, GPUs, and optionally validate modules."
                return 0
                ;;
            --all|-a)
                check_all=1
                shift
                ;;
            -*)
                __copyet_ui_err "Unknown option for 'doctor': $arg"
                return 2
                ;;
            *)
                if [ -z "$target_mod" ]; then
                    target_mod="$arg"
                else
                    __copyet_ui_err "Unexpected extra argument for 'doctor': $arg"
                    return 2
                fi
                shift
                ;;
        esac
    done

    if [ "$check_all" -eq 1 ] && [ -n "$target_mod" ]; then
        __copyet_ui_err "Specify either a module name or --all, not both."
        return 2
    fi

    __copyet_doctor_require_helpers || return 1

    __COPYET_DOC_ERRORS=0
    __COPYET_DOC_WARNINGS=0

    # Single module validation
    if [ -n "$target_mod" ]; then
        local rc=0
        __copyet_registry_resolve "$target_mod" || rc=$?
        if [ "$rc" -eq 2 ]; then
            __copyet_ui_err "Invalid module identifier: '${target_mod}'"
            return 2
        elif [ "$rc" -ne 0 ]; then
            __copyet_ui_err "Module not found: '${target_mod}'"
            return 1
        fi

        if [ "${#__COPYET_RES_WARNINGS[@]}" -gt 0 ]; then
            local w=""
            for w in "${__COPYET_RES_WARNINGS[@]}"; do
                __copyet_ui_warn "$w"
                __COPYET_DOC_WARNINGS=$((__COPYET_DOC_WARNINGS + 1))
            done
        fi

        __copyet_doctor_check_module_file "$__COPYET_RES_ID" "$__COPYET_RES_FILE" || true
        [ "$__COPYET_DOC_ERRORS" -eq 0 ]
        return $?
    fi

    # System report (for bare `doctor` or `doctor --all`)
    __copyet_doctor_system_report

    if [ "$check_all" -eq 1 ]; then
        printf '\n'
        __copyet_ui_section "Module Validation (--all)"
        local checked=0 root="" idx=0 w=""

        if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
            for root in "${__COPYET_REG_ROOTS[@]}"; do
                [ -d "$root" ] || continue
                __copyet_registry_scan_root "$root"

                if [ "${#__COPYET_SCAN_WARNINGS[@]}" -gt 0 ]; then
                    for w in "${__COPYET_SCAN_WARNINGS[@]}"; do
                        __copyet_ui_warn "$w"
                        __COPYET_DOC_WARNINGS=$((__COPYET_DOC_WARNINGS + 1))
                    done
                fi

                if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
                    for idx in "${!__COPYET_SCAN_IDS[@]}"; do
                        checked=$((checked + 1))
                        __copyet_doctor_check_module_file \
                            "${__COPYET_SCAN_IDS[$idx]}" \
                            "${__COPYET_SCAN_FILES[$idx]}" || true
                    done
                fi
            done
        fi

        printf '\n'
        __copyet_ui_info "Audit complete: ${checked} module(s) checked, ${__COPYET_DOC_ERRORS} error(s), ${__COPYET_DOC_WARNINGS} warning(s)."
        [ "$__COPYET_DOC_ERRORS" -eq 0 ]
        return $?
    fi

    return 0
}
