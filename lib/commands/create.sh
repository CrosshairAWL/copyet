# shellcheck shell=bash
# Create a new Conda/Venv/Apptainer environment or adopt an existing one and
# generate a declarative .copyet module file (interactive wizard + CLI flags).

__copyet_create_usage() {
    __copyet_ui_header "Usage: pyet create [options]"
    cat <<'EOF'

Run with no arguments (or --global [category]) for the interactive wizard, or pass CLI flags:

Options:
  --mode create|adopt         Create new env/pull image OR adopt existing target
  --type conda|venv|apptainer Runtime type (auto-detected in adopt mode)
  --name <name[/ver]>         Module ID (flat or Lmod-style <name>/<version>)
  --path <dir|file>           Target env dir / .sif path (optional in create mode)
  --python <ver>              Python version for Conda (e.g., 3.11, 3.12, latest, none)
  --channel <ch>              Repeatable Conda channel (e.g., conda-forge)
  --override-channels         Ignore default Conda channels (use with --channel)
  --uri <uri>                 Container URI for Apptainer pull (e.g., docker://...)
  --provider <prov>           lmod | system | local | none
  --source <src>              Lmod module name, install root, binary path, or none
  --manager <mgr>             conda | mamba | micromamba | venv | apptainer | singularity
  --lmod <mod>                Repeatable Lmod dependency
  --path-prepend <dir>        Repeatable PATH prepend entry
  --path-append <dir>         Repeatable PATH append entry
  --env <KEY=VAL>             Repeatable [env] key=value pair
  --flag <flag-line>          Repeatable container [flags] line
  --tags <t1,t2,...>          Comma-separated tags for `pyet list --tag`
  --info <text>               Short module description
  --set-default               Set <name>/default symlink (versioned modules only)
  --global [category]         Create under global modules dir (default category: core)
  --force                     Overwrite existing .copyet file if present
  -y, --yes                   Skip interactive confirmation prompts
  -h, --help                  Show this help message
EOF
}

__copyet_create_require_detect() {
    local root="${COPYET_ROOT:-}"
    local load_key="${__COPYET_ACTIVE_LOAD_KEY:-$root}"
    if [ "${__COPYET_DETECT_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_detect_adopt_target >/dev/null 2>&1; then
        if [ ! -r "$root/lib/providers/detect.sh" ]; then
            __copyet_ui_err "Missing detection library: $root/lib/providers/detect.sh"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$root/lib/providers/detect.sh" || return 1
        __COPYET_DETECT_LOADED_KEY="$load_key"
    fi
    return 0
}

__copyet_create_pick_provider_interactive() {
    local mod_type="$1"
    local idx=0 choice=""

    case "$mod_type" in
        conda)     __copyet_detect_conda_providers ;;
        venv)      __copyet_detect_python_providers ;;
        apptainer) __copyet_detect_container_providers ;;
        *)         return 1 ;;
    esac

    if [ "${#__COPYET_DET_PROVIDERS[@]}" -eq 0 ]; then
        printf '\n'
        __copyet_ui_warn "No ${mod_type} providers auto-detected. Enter manually:"
        printf '\n'
        __copyet_ui_prompt "Provider (lmod|system|local|none): "
        IFS= read -r __COPYET_EC_PROV || return 1
        printf '\n'
        __copyet_ui_prompt "Source (module name / path / none): "
        IFS= read -r __COPYET_EC_SRC || return 1
        printf '\n'
        __copyet_ui_prompt "Manager: "
        IFS= read -r __COPYET_EC_MGR || return 1
        return 0
    fi

    printf '\n'
    __copyet_ui_header "Detected ${mod_type} providers:"
    for idx in "${!__COPYET_DET_PROVIDERS[@]}"; do
        __copyet_ui_info "($((idx + 1))) $(__copyet_ui_style_trailing_badge "${__COPYET_DET_LABELS[$idx]}")"
    done
    printf '\n'
    __copyet_ui_prompt "Select provider [1-${#__COPYET_DET_PROVIDERS[@]}] (default 1): "
    IFS= read -r choice || choice=""
    [ -n "$choice" ] || choice="1"

    if [[ ! "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#__COPYET_DET_PROVIDERS[@]}" ]; then
        __copyet_ui_err "Invalid provider selection."
        return 1
    fi

    local sel=$((choice - 1))
    __COPYET_EC_PROV="${__COPYET_DET_PROVIDERS[$sel]}"
    __COPYET_EC_SRC="${__COPYET_DET_SOURCES[$sel]}"
    __COPYET_EC_MGR="${__COPYET_DET_MANAGERS[$sel]}"
    return 0
}

__copyet_create_default_provider() {
    local mod_type="$1"
    local want_mgr="${2:-}"
    local idx=0

    case "$mod_type" in
        conda)     __copyet_detect_conda_providers ;;
        venv)      __copyet_detect_python_providers ;;
        apptainer) __copyet_detect_container_providers ;;
        *)         return 1 ;;
    esac

    if [ "${#__COPYET_DET_PROVIDERS[@]}" -eq 0 ]; then
        return 1
    fi

    if [ -n "$want_mgr" ]; then
        for idx in "${!__COPYET_DET_MANAGERS[@]}"; do
            if [ "${__COPYET_DET_MANAGERS[$idx]}" = "$want_mgr" ]; then
                __COPYET_EC_PROV="${__COPYET_DET_PROVIDERS[$idx]}"
                __COPYET_EC_SRC="${__COPYET_DET_SOURCES[$idx]}"
                __COPYET_EC_MGR="${__COPYET_DET_MANAGERS[$idx]}"
                return 0
            fi
        done
    fi

    __COPYET_EC_PROV="${__COPYET_DET_PROVIDERS[0]}"
    __COPYET_EC_SRC="${__COPYET_DET_SOURCES[0]}"
    __COPYET_EC_MGR="${__COPYET_DET_MANAGERS[0]}"
    return 0
}

__copyet_create_global_storage_base() {
    if [ -n "${COPYET_GLOBAL_PREFIX:-}" ]; then
        printf '%s' "$COPYET_GLOBAL_PREFIX"
    elif [ "${COPYET_INSTALL_MODE:-}" = "global" ] && [ -n "${COPYET_PREFIX:-}" ]; then
        printf '%s' "$COPYET_PREFIX"
    elif [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
        dirname -- "$__COPYET_CFG_GLOBAL_MODULES_DIR"
    fi
}

__copyet_create_default_target_path() {
    local mod_type="$1"
    local mod_name="$2"
    local is_global="$3"
    local global_base="${4:-}"
    local slug="${mod_name//\//_}"

    if [ "$is_global" -eq 1 ] && [ -n "$global_base" ]; then
        if [ "$mod_type" = "apptainer" ]; then
            printf '%s/images/%s.sif' "$global_base" "$slug"
        else
            printf '%s/envs/%s' "$global_base" "$slug"
        fi
        return 0
    fi

    case "$mod_type" in
        apptainer)
            printf '%s/%s.sif' "${__COPYET_CFG_DEFAULT_IMAGE_DIR:-${HOME}/copyet-images}" "$slug"
            ;;
        conda)
            printf '%s/%s' "${__COPYET_CFG_DEFAULT_CONDA_ENV_DIR:-${HOME}/.conda/envs}" "$slug"
            ;;
        *)
            printf '%s/%s' "${__COPYET_CFG_DEFAULT_ENV_DIR:-${HOME}/copyet-envs}" "$slug"
            ;;
    esac
}

__copyet_create_set_default_link() {
    local mod_dir="$1"
    local ver="$2"
    local tmp_link="${mod_dir}/.default.tmp.$$"

    rm -f "$tmp_link"
    ln -s "${ver}.copyet" "$tmp_link" || return 1
    mv -Tf "$tmp_link" "${mod_dir}/default" || {
        rm -f "$tmp_link"
        return 1
    }
    return 0
}

__copyet_cmd_create() {
    local interactive=0
    local has_cli_args=0
    local mode="" mod_type="" mod_name="" target_path=""
    local py_ver="" uri=""
    local provider="" source_ref="" manager=""
    local tags="" info_text=""
    local set_default=0 is_global=0 global_cat="" force=0 auto_yes=0
    local override_channels=0
    local conda_channels=()
    local deps_lmod=()
    local deps_pre=()
    local deps_app=()
    local env_keys=()
    local env_vals=()
    local flag_lines=()
    local arg=""

    __copyet_require_registry || return 1
    __copyet_create_require_detect || return 1

    if [ "$#" -eq 0 ]; then
        interactive=1
    fi

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_create_usage
                return 0
                ;;
            --mode)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--mode requires create|adopt"; return 2; }
                mode="$2"; has_cli_args=1
                shift 2
                ;;
            --type)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--type requires conda|venv|apptainer"; return 2; }
                mod_type="$2"; has_cli_args=1
                shift 2
                ;;
            --name)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--name requires <name[/ver]>"; return 2; }
                mod_name="$2"; has_cli_args=1
                shift 2
                ;;
            --path)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path requires a path"; return 2; }
                target_path="$2"; has_cli_args=1
                shift 2
                ;;
            --python)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--python requires a version"; return 2; }
                py_ver="$2"; has_cli_args=1
                shift 2
                ;;
            --channel|-c)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--channel requires a channel name or URL"; return 2; }
                conda_channels+=("$2"); has_cli_args=1
                shift 2
                ;;
            --override-channels)
                override_channels=1; has_cli_args=1
                shift
                ;;
            --uri)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--uri requires a container URI"; return 2; }
                uri="$2"; has_cli_args=1
                shift 2
                ;;
            --provider)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--provider requires lmod|system|local|none"; return 2; }
                provider="$2"; has_cli_args=1
                shift 2
                ;;
            --source)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--source requires a value"; return 2; }
                source_ref="$2"; has_cli_args=1
                shift 2
                ;;
            --manager)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--manager requires a manager name"; return 2; }
                manager="$2"; has_cli_args=1
                shift 2
                ;;
            --lmod)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--lmod requires a module name"; return 2; }
                deps_lmod+=("$2"); has_cli_args=1
                shift 2
                ;;
            --path-prepend)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path-prepend requires a directory"; return 2; }
                deps_pre+=("$2"); has_cli_args=1
                shift 2
                ;;
            --path-append)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path-append requires a directory"; return 2; }
                deps_app+=("$2"); has_cli_args=1
                shift 2
                ;;
            --env)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--env requires KEY=VAL"; return 2; }
                case "$2" in
                    *=*)
                        env_keys+=("${2%%=*}")
                        env_vals+=("${2#*=}")
                        has_cli_args=1
                        ;;
                    *)
                        __copyet_ui_err "Invalid --env argument (expected KEY=VAL): '$2'"
                        return 2
                        ;;
                esac
                shift 2
                ;;
            --flag)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--flag requires a flag string"; return 2; }
                flag_lines+=("$2"); has_cli_args=1
                shift 2
                ;;
            --tags)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--tags requires a comma-separated list"; return 2; }
                tags="$2"; has_cli_args=1
                shift 2
                ;;
            --info)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--info requires a description"; return 2; }
                info_text="$2"; has_cli_args=1
                shift 2
                ;;
            --set-default)
                set_default=1; has_cli_args=1
                shift
                ;;
            --global)
                is_global=1
                if [ "$#" -ge 2 ] && [ "${2:0:1}" != "-" ]; then
                    global_cat="$2"
                    shift 2
                else
                    shift
                fi
                ;;
            --force)
                force=1
                shift
                ;;
            -y|--yes)
                auto_yes=1; has_cli_args=1
                shift
                ;;
            *)
                __copyet_ui_err "Unknown option for 'create': $arg (run 'pyet create --help')"
                return 2
                ;;
        esac
    done

    # Allow `pyet create --global [category]` (without CLI action flags) to launch interactive wizard
    if [ "$has_cli_args" -eq 0 ]; then
        interactive=1
    fi

    # --- Interactive Wizard (Scope <-> Option A 2x2 Menu <-> Python Type -> Target -> Category -> Name) ---
    if [ "$interactive" -eq 1 ]; then
        local action_sel="" domain="" py_kind="" scope_rc=0
        local pre_global="$is_global" pre_cat="$global_cat" scope_prompted=0
        __copyet_ui_box "pyet create" \
            "Create a new Python/container env or adopt an" \
            "existing one into a declarative copyet module."

        while true; do
            is_global="$pre_global"
            global_cat="$pre_cat"
            scope_rc=0
            __copyet_registry_pick_scope_only 1 "$is_global" "$global_cat" || scope_rc=$?
            [ "$scope_rc" -eq 10 ] || [ "$scope_rc" -eq 11 ] && return 0
            [ "$scope_rc" -eq 0 ] || return "$scope_rc"
            is_global="$__COPYET_PICKED_IS_GLOBAL"
            global_cat="$__COPYET_PICKED_GLOBAL_CAT"
            scope_prompted="${__COPYET_SCOPE_PROMPTED:-0}"

            local back_to_scope=0
            while true; do
                printf '\n'
                if [ "$is_global" -eq 1 ]; then
                    if [ -n "$global_cat" ]; then
                        __copyet_ui_info "Scope: Global (${global_cat})"
                    else
                        __copyet_ui_info "Scope: Global (category chosen after selecting env/image)"
                    fi
                    printf '\n'
                fi

                local act_zero_lbl="Exit"
                [ "$scope_prompted" -eq 1 ] && act_zero_lbl="Back"

                __copyet_ui_info "What would you like to do?"
                __copyet_ui_info "(1) Create new Python environment (Conda / Mamba / Venv)"
                __copyet_ui_info "(2) Pull new container image (Apptainer / Singularity)"
                __copyet_ui_info "(3) Adopt existing Python environment into a module"
                __copyet_ui_info "(4) Adopt existing container image into a module"
                __copyet_ui_info "(0) ${act_zero_lbl}"

                local back_to_action=0
                while true; do
                    printf '\n'
                    __copyet_ui_prompt "Select [0-4]: "
                    IFS= read -r action_sel || { __copyet_ui_info "Exited."; return 0; }
                    action_sel="$(__copyet_mod_trim "$action_sel")"
                    case "${action_sel,,}" in
                        0|back|exit|quit|"")
                            if [ "$scope_prompted" -eq 1 ]; then
                                back_to_scope=1
                                break
                            fi
                            __copyet_ui_info "Exited."
                            return 0
                            ;;
                        1)
                            domain="python"
                            mode="create"
                            printf '\n'
                            __copyet_ui_info "Select Python environment type:"
                            __copyet_ui_info "(1) Conda / Mamba / Micromamba"
                            __copyet_ui_info "(2) Python venv"
                            __copyet_ui_info "(0) Back"
                            while true; do
                                printf '\n'
                                __copyet_ui_prompt "Select [0-2]: "
                                IFS= read -r py_kind || return 0
                                py_kind="$(__copyet_mod_trim "$py_kind")"
                                case "${py_kind,,}" in
                                    0|back|cancel|exit|quit|"")
                                        back_to_action=1
                                        break
                                        ;;
                                    1|conda|mamba) mod_type="conda"; break ;;
                                    2|venv)        mod_type="venv"; break ;;
                                    *)
                                        __copyet_ui_err "Invalid choice '${py_kind}': enter 1, 2, or 0 to go back."
                                        ;;
                                esac
                            done
                            break
                            ;;
                        2)
                            domain="container"
                            mode="create"
                            mod_type="apptainer"
                            break
                            ;;
                        3)
                            domain="python"
                            mode="adopt"
                            break
                            ;;
                        4)
                            domain="container"
                            mode="adopt"
                            break
                            ;;
                        *)
                            __copyet_ui_err "Invalid choice '${action_sel}': enter 1-4, or 0."
                            ;;
                    esac
                done

                [ "$back_to_action" -eq 1 ] && continue
                break
            done

            [ "$back_to_scope" -eq 1 ] && continue
            break
        done

        if [ "$mode" = "adopt" ]; then
            local adopt_mod_root=""
            local adopt_global_base=""
            if [ "$is_global" -eq 1 ]; then
                if [ -n "$global_cat" ] && [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
                    adopt_mod_root="${__COPYET_CFG_GLOBAL_MODULES_DIR}/${global_cat}"
                fi
                adopt_global_base="$(__copyet_create_global_storage_base)"
            else
                adopt_mod_root="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"
            fi

            if [ "$domain" = "python" ]; then
                __copyet_detect_unmanaged_python "$adopt_mod_root" "$adopt_global_base" "$is_global"
            else
                __copyet_detect_unmanaged_containers "$adopt_mod_root" "$adopt_global_base" "$is_global"
            fi

            printf '\n'
            if [ "${#__COPYET_UNMANAGED_PATHS[@]}" -gt 0 ]; then
                if [ "$domain" = "python" ]; then
                    __copyet_ui_header "Unmanaged Python environments found:"
                else
                    __copyet_ui_header "Unmanaged container images found:"
                fi

                local u_idx=0 u_limit="${#__COPYET_UNMANAGED_PATHS[@]}"
                [ "$u_limit" -gt 30 ] && u_limit=30
                for ((u_idx = 0; u_idx < u_limit; u_idx++)); do
                    local u_disp="${__COPYET_UNMANAGED_PATHS[$u_idx]}"
                    if [ -n "${HOME:-}" ] && [[ "$u_disp" == "${HOME}/"* ]]; then
                        local tilde='~'
                        u_disp="${tilde}/${u_disp#"${HOME}/"}"
                    fi
                    __copyet_ui_info "($((u_idx + 1))) ${u_disp}  $(__copyet_ui_type_badge "${__COPYET_UNMANAGED_TYPES[$u_idx]}")"
                done
                if [ "${#__COPYET_UNMANAGED_PATHS[@]}" -gt "$u_limit" ]; then
                    __copyet_ui_info "... showing ${u_limit} of ${#__COPYET_UNMANAGED_PATHS[@]} unmanaged targets (enter path manually for others)"
                fi
                __copyet_ui_info "(0) Enter custom path manually"

                local adopt_sel=""
                printf '\n'
                __copyet_ui_read adopt_sel "Select target [0-${u_limit}] (or type path): " 1 || return 1
                adopt_sel="$(__copyet_mod_trim "$adopt_sel")"

                if [ "$adopt_sel" = "0" ] || [ -z "$adopt_sel" ]; then
                    printf '\n'
                    if [ "$domain" = "python" ]; then
                        __copyet_ui_read target_path "Path to Python env or folder to scan (Enter to cancel): " 1 || return 0
                    else
                        __copyet_ui_read target_path "Path to container image (.sif/sandbox) or folder to scan (Enter to cancel): " 1 || return 0
                    fi
                elif [[ "$adopt_sel" =~ ^[0-9]+$ ]] && [ "$adopt_sel" -ge 1 ] && [ "$adopt_sel" -le "$u_limit" ]; then
                    target_path="${__COPYET_UNMANAGED_PATHS[$((adopt_sel - 1))]}"
                else
                    target_path="$adopt_sel"
                fi
            else
                if [ "$domain" = "python" ]; then
                    __copyet_ui_info "No unmanaged Python environments detected in standard folders."
                    printf '\n'
                    __copyet_ui_read target_path "Path to Python env or folder to scan (Enter to cancel): " 1 || return 0
                else
                    __copyet_ui_info "No unmanaged container images detected in standard folders."
                    printf '\n'
                    __copyet_ui_read target_path "Path to container image (.sif/sandbox) or folder to scan (Enter to cancel): " 1 || return 0
                fi
            fi
            target_path="$(__copyet_mod_trim "$target_path")"
            if [ -z "$target_path" ]; then
                __copyet_ui_info "Cancelled."
                return 0
            fi

            if ! __copyet_detect_adopt_target "$target_path"; then
                # If user entered a plain directory, scan 1 level deep and show a picker
                local scan_dir="$target_path"
                if [ "$scan_dir" = "~" ]; then
                    scan_dir="${HOME:-}"
                elif [[ "$scan_dir" == \~/* ]]; then
                    scan_dir="${HOME:-}/${scan_dir#\~/}"
                fi

                if [ -d "$scan_dir" ]; then
                    local resolved_scan=""
                    if resolved_scan="$(cd -L -- "$scan_dir" 2>/dev/null && pwd -L)"; then
                        scan_dir="$resolved_scan"
                    fi
                    __copyet_detect_scan_dir_targets "$scan_dir" "$domain" "$adopt_mod_root" "$is_global"

                    if [ "${#__COPYET_UNMANAGED_PATHS[@]}" -gt 0 ]; then
                        local d_disp="$scan_dir"
                        if [ -n "${HOME:-}" ] && [[ "$d_disp" == "${HOME}/"* ]]; then
                            local tilde='~'
                            d_disp="${tilde}/${d_disp#"${HOME}/"}"
                        fi
                        printf '\n'
                        if [ "$domain" = "python" ]; then
                            __copyet_ui_header "Unmanaged Python environments in ${d_disp}:"
                        else
                            __copyet_ui_header "Unmanaged container images in ${d_disp}:"
                        fi

                        local d_idx=0 d_limit="${#__COPYET_UNMANAGED_PATHS[@]}" d_base=""
                        [ "$d_limit" -gt 30 ] && d_limit=30
                        for ((d_idx = 0; d_idx < d_limit; d_idx++)); do
                            d_base="$(basename -- "${__COPYET_UNMANAGED_PATHS[$d_idx]}")"
                            __copyet_ui_info "($((d_idx + 1))) ${d_base}  $(__copyet_ui_type_badge "${__COPYET_UNMANAGED_TYPES[$d_idx]}")"
                        done
                        if [ "${#__COPYET_UNMANAGED_PATHS[@]}" -gt "$d_limit" ]; then
                            __copyet_ui_info "... showing ${d_limit} of ${#__COPYET_UNMANAGED_PATHS[@]} unmanaged targets (enter direct path for others)"
                        fi
                        if [ "${__COPYET_UNMANAGED_MANAGED_COUNT:-0}" -gt 0 ]; then
                            __copyet_ui_info "(${__COPYET_UNMANAGED_MANAGED_COUNT} already registered in copyet — hidden; pass a direct path to add another module)"
                        fi
                        __copyet_ui_info "(0) Cancel"

                        local dir_sel=""
                        while true; do
                            printf '\n'
                            __copyet_ui_prompt "Select target [0-${d_limit}]: "
                            IFS= read -r dir_sel || { __copyet_ui_info "Cancelled."; return 0; }
                            dir_sel="$(__copyet_mod_trim "$dir_sel")"
                            case "$dir_sel" in
                                0|cancel|exit|quit|"")
                                    __copyet_ui_info "Cancelled."
                                    return 0
                                    ;;
                            esac
                            if [[ "$dir_sel" =~ ^[0-9]+$ ]] && [ "$dir_sel" -ge 1 ] && [ "$dir_sel" -le "$d_limit" ]; then
                                break
                            fi
                            __copyet_ui_err "Invalid choice '${dir_sel}': enter 1-${d_limit}, or 0 to cancel."
                        done
                        target_path="${__COPYET_UNMANAGED_PATHS[$((dir_sel - 1))]}"
                        if ! __copyet_detect_adopt_target "$target_path"; then
                            __copyet_ui_err "$__COPYET_ADOPT_HINT"
                            return 1
                        fi
                    elif [ "${__COPYET_UNMANAGED_MANAGED_COUNT:-0}" -gt 0 ]; then
                        __copyet_ui_err "All ${__COPYET_UNMANAGED_MANAGED_COUNT} target(s) in '${scan_dir}' are already registered in copyet. Enter a direct file/env path to create another module."
                        return 1
                    else
                        if [ "$domain" = "python" ]; then
                            __copyet_ui_err "No Conda or Python venv environments found in '${scan_dir}'."
                        else
                            __copyet_ui_err "No Apptainer/Singularity images (.sif/.simg or sandbox) found in '${scan_dir}'."
                        fi
                        return 1
                    fi
                else
                    __copyet_ui_err "$__COPYET_ADOPT_HINT"
                    return 1
                fi
            fi

            target_path="$__COPYET_ADOPT_RESOLVED_PATH"
            mod_type="$__COPYET_ADOPT_TYPE"
            provider="$__COPYET_ADOPT_PROVIDER"
            source_ref="$__COPYET_ADOPT_SOURCE"
            manager="$__COPYET_ADOPT_MANAGER"

            printf '\n'
            if [ "$domain" = "python" ] && [ "$mod_type" = "apptainer" ]; then
                __copyet_ui_warn "Path looks like a container image; continuing adoption as 'apptainer'."
            elif [ "$domain" = "container" ] && [ "$mod_type" != "apptainer" ]; then
                __copyet_ui_warn "Path looks like a '${mod_type}' environment; continuing adoption as '${mod_type}'."
            fi

            __copyet_ui_kv "Detected target" "$(__copyet_ui_type_text "$mod_type")" 16
            __copyet_ui_kv "Inferred history" "$__COPYET_ADOPT_HINT" 16
            __copyet_ui_kv "Matched provider" "${provider} (${source_ref}) $(__copyet_ui_type_badge "$manager")" 16

            # Warn if adopting a private or non-world-readable target into a global module
            if [ "$is_global" -eq 1 ]; then
                if [ -n "${HOME:-}" ] && [[ "$target_path" == "${HOME}/"* ]]; then
                    __copyet_ui_warn "Target is inside your personal \$HOME directory; other users may not be able to read this global module."
                elif command -v stat >/dev/null 2>&1; then
                    local tmode=""
                    tmode="$(stat -L -c '%a' "$target_path" 2>/dev/null || true)"
                    if [[ "$tmode" =~ ^[0-7]+$ ]] && [ $(( 8#${tmode} & 8#004 )) -eq 0 ]; then
                        __copyet_ui_warn "Target lacks world-read permission (mode ${tmode}); other users may be unable to load this global module."
                    fi
                fi
            fi

            printf '\n'
            if [ "$__COPYET_ADOPT_AMBIGUOUS" -eq 1 ]; then
                __copyet_ui_warn "Original provider missing or ambiguous; choose a working provider below."
                __copyet_create_pick_provider_interactive "$mod_type" || return 1
                provider="$__COPYET_EC_PROV"
                source_ref="$__COPYET_EC_SRC"
                manager="$__COPYET_EC_MGR"
            elif ! __copyet_ui_confirm "Confirm provider?" "y"; then
                __copyet_create_pick_provider_interactive "$mod_type" || return 1
                provider="$__COPYET_EC_PROV"
                source_ref="$__COPYET_EC_SRC"
                manager="$__COPYET_EC_MGR"
            fi
        else
            __copyet_create_pick_provider_interactive "$mod_type" || return 1
            provider="$__COPYET_EC_PROV"
            source_ref="$__COPYET_EC_SRC"
            manager="$__COPYET_EC_MGR"

            if [ "$mod_type" = "conda" ]; then
                local def_py="${__COPYET_CFG_DEFAULT_PYTHON:-latest}"
                printf '\n'
                __copyet_ui_info "Python version for this Conda environment:"
                __copyet_ui_info "  - Specific version (e.g., 3.11, 3.12)"
                __copyet_ui_info "  - Press Enter or 'latest' for the newest compatible Python"
                __copyet_ui_info "  - 'none' for a non-Python environment"
                __copyet_ui_info "Tip: Match Python to the packages you plan to install (ML/GPU stacks often lag newest Python)."
                printf '\n'
                __copyet_ui_prompt "Python version [${def_py}]: "
                IFS= read -r py_ver || py_ver=""
                py_ver="$(__copyet_mod_trim "$py_ver")"
                [ -n "$py_ver" ] || py_ver="$def_py"

                local ch_sel="" custom_ch="" ch_item=""
                printf '\n'
                __copyet_ui_info "Conda channel source:"
                __copyet_ui_info "(1) conda-forge (recommended — open-source, avoids Anaconda ToS)"
                __copyet_ui_info "(2) Provider default channels (uses ~/.condarc or site .condarc)"
                __copyet_ui_info "(3) Custom channel(s)"
                printf '\n'
                __copyet_ui_prompt "Select [1-3] (default 1): "
                IFS= read -r ch_sel || ch_sel=""
                ch_sel="$(__copyet_mod_trim "$ch_sel")"
                [ -n "$ch_sel" ] || ch_sel="1"
                case "$ch_sel" in
                    1)
                        override_channels=1
                        conda_channels=("conda-forge")
                        ;;
                    2)
                        override_channels=0
                        conda_channels=()
                        ;;
                    3)
                        printf '\n'
                        __copyet_ui_prompt "Channel name(s) or URL(s) (space-separated): "
                        IFS= read -r custom_ch || custom_ch=""
                        local ch_parts=()
                        read -r -a ch_parts <<< "$custom_ch"
                        if [ "${#ch_parts[@]}" -gt 0 ]; then
                            for ch_item in "${ch_parts[@]}"; do
                                [ -n "$ch_item" ] && conda_channels+=("$ch_item")
                            done
                        fi
                        printf '\n'
                        if __copyet_ui_confirm "Override default channels?" "y"; then
                            override_channels=1
                        fi
                        ;;
                    *)
                        __copyet_ui_err "Invalid channel selection: '${ch_sel}'"
                        return 1
                        ;;
                esac
            elif [ "$mod_type" = "apptainer" ]; then
                printf '\n'
                __copyet_ui_prompt "Container URI (e.g. docker://repo/image:tag): "
                IFS= read -r uri || return 1
                uri="$(__copyet_mod_trim "$uri")"
            fi
        fi

        # For Global scope without pre-selected category, choose section/category now (right before naming)
        if [ "$is_global" -eq 1 ] && [ -z "$global_cat" ]; then
            local cat_rc=0
            __copyet_registry_pick_global_cat_interactive "create" "Cancel" || cat_rc=$?
            [ "$cat_rc" -eq 10 ] || [ "$cat_rc" -eq 11 ] && return 0
            [ "$cat_rc" -eq 0 ] || return "$cat_rc"
            global_cat="$__COPYET_PICKED_GLOBAL_CAT"
        fi

        # Resolve target module root early so we can list existing modules & validate immediately
        local check_root=""
        if [ "$is_global" -eq 1 ] && [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
            local check_cat="${global_cat:-${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}}"
            check_root="${__COPYET_CFG_GLOBAL_MODULES_DIR}/${check_cat}"
        else
            check_root="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"
        fi

        if [ "$is_global" -eq 1 ]; then
            printf '\n'
            __copyet_ui_info "Category: ${global_cat} (section only — include software name below)"
        fi

        if [ -d "$check_root" ]; then
            __copyet_registry_scan_root "$check_root" >/dev/null 2>&1 || true
            if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
                local existing_summary="" ex_id="" ex_cnt=0
                for ex_id in "${__COPYET_SCAN_IDS[@]}"; do
                    if [ "$ex_cnt" -ge 12 ]; then
                        existing_summary="${existing_summary}, ... (+$(( ${#__COPYET_SCAN_IDS[@]} - ex_cnt )) more)"
                        break
                    fi
                    if [ -z "$existing_summary" ]; then
                        existing_summary="$ex_id"
                    else
                        existing_summary="${existing_summary}, ${ex_id}"
                    fi
                    ex_cnt=$((ex_cnt + 1))
                done
                [ "$is_global" -eq 0 ] && printf '\n'
                __copyet_ui_info "Existing modules: ${existing_summary}"
            fi
        fi

        while true; do
            printf '\n'
            __copyet_ui_prompt "Module name (e.g., myenv or app/1.0): "
            IFS= read -r mod_name || return 1
            mod_name="$(__copyet_mod_trim "$mod_name")"

            if [ -z "$mod_name" ]; then
                __copyet_ui_err "Module name is required. Please enter a name."
                continue
            fi

            if ! __copyet_mod_validate_id "$mod_name" 1; then
                __copyet_ui_err "Invalid module name '${mod_name}': $(__copyet_mod_invalid_reason "$mod_name" "module")."
                continue
            fi

            local chk_base="" chk_ver="" chk_file=""
            case "$mod_name" in
                */*)
                    chk_base="${mod_name%%/*}"
                    chk_ver="${mod_name#*/}"
                    chk_file="${check_root}/${chk_base}/${chk_ver}.copyet"
                    if [ -f "${check_root}/${chk_base}.copyet" ]; then
                        __copyet_ui_err "Collision: flat module '${chk_base}.copyet' already exists under ${check_root}. Choose a different name or promote it with 'pyet manage rename'."
                        continue
                    fi
                    ;;
                *)
                    chk_base="$mod_name"
                    chk_file="${check_root}/${mod_name}.copyet"
                    if [ -d "${check_root}/${chk_base}" ]; then
                        __copyet_ui_err "Collision: versioned folder '${chk_base}/' already exists under ${check_root}. Use '${chk_base}/<version>' instead."
                        continue
                    fi
                    ;;
            esac

            if [ -e "$chk_file" ] && [ "$force" -eq 0 ]; then
                __copyet_ui_err "Module '${mod_name}' already exists (${chk_file}). Choose another name or re-run with --force."
                continue
            fi
            break
        done

        if [ "$mode" = "create" ] && [ -n "$mod_name" ]; then
            local preview_path="" display_path="" path_sel=""
            local preview_gbase=""
            if [ "$is_global" -eq 1 ] && [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
                preview_gbase="$(__copyet_create_global_storage_base)"
            fi
            preview_path="$(__copyet_create_default_target_path "$mod_type" "$mod_name" "$is_global" "$preview_gbase")"
            display_path="$preview_path"
            if [ -n "${HOME:-}" ] && [[ "$display_path" == "${HOME}/"* ]]; then
                local tilde='~'
                display_path="${tilde}/${display_path#"${HOME}/"}"
            fi

            printf '\n'
            __copyet_ui_info "Environment storage location:"
            __copyet_ui_info "(1) Default: ${display_path}"
            __copyet_ui_info "(2) Custom path"
            printf '\n'
            __copyet_ui_prompt "Select [1-2] (default 1): "
            IFS= read -r path_sel || path_sel="1"
            path_sel="$(__copyet_mod_trim "$path_sel")"
            [ -n "$path_sel" ] || path_sel="1"
            case "$path_sel" in
                1)
                    target_path=""
                    ;;
                2)
                    printf '\n'
                    __copyet_ui_read target_path "Custom path: " 1 || return 1
                    target_path="$(__copyet_mod_trim "$target_path")"
                    if [ -z "$target_path" ]; then
                        __copyet_ui_err "Custom path cannot be empty."
                        return 1
                    fi
                    ;;
                *)
                    __copyet_ui_err "Invalid selection: '${path_sel}'"
                    return 1
                    ;;
            esac
        fi

        printf '\n'
        __copyet_ui_prompt "Optional tags (comma-separated, Enter to skip): "
        IFS= read -r tags || tags=""

        printf '\n'
        __copyet_ui_prompt "Short description (optional, Enter to skip): "
        IFS= read -r info_text || info_text=""

        if [[ "$mod_name" == */* ]]; then
            printf '\n'
            if __copyet_ui_confirm "Set as default version for '${mod_name%%/*}'?" "n"; then
                set_default=1
            fi
        fi
    fi

    # --- Validate Mode & Module Name ---
    case "$mode" in
        create|adopt) ;;
        *)
            __copyet_ui_err "Missing or invalid --mode '${mode}' (expected create | adopt)."
            return 2
            ;;
    esac

    if [ -z "$mod_name" ]; then
        __copyet_ui_err "Module name (--name <name[/ver]>) is required."
        return 2
    fi

    if ! __copyet_mod_validate_id "$mod_name" 1; then
        __copyet_ui_err "Invalid or reserved module name: '${mod_name}' (allowed: [a-zA-Z0-9._+-], no '..', leading '-', 'default' version, or CLI subcommand names)."
        return 2
    fi

    # --- Resolve Destination Module Root & Collision Check ---
    local mod_root="" global_base=""
    if [ "$is_global" -eq 1 ]; then
        if [ -z "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
            __copyet_ui_err "COPYET_GLOBAL_MODULES_DIR is not configured; cannot use --global."
            return 1
        fi
        [ -n "$global_cat" ] || global_cat="${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}"
        if ! __copyet_mod_validate_segment "$global_cat" 0; then
            __copyet_ui_err "Invalid global category name: '${global_cat}'"
            return 2
        fi
        mod_root="${__COPYET_CFG_GLOBAL_MODULES_DIR}/${global_cat}"
        global_base="$(__copyet_create_global_storage_base)"
        if [ -d "$mod_root" ] && [ ! -w "$mod_root" ]; then
            __copyet_ui_err "No write permission to global module root: ${mod_root}"
            return 1
        elif [ ! -d "$mod_root" ] && [ ! -w "$__COPYET_CFG_GLOBAL_MODULES_DIR" ] && ! mkdir -p "$mod_root" 2>/dev/null; then
            __copyet_ui_err "No write permission to create global category: ${mod_root}"
            return 1
        fi
    else
        mod_root="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"
    fi

    local mod_file="" base_name="" ver_part=""
    case "$mod_name" in
        */*)
            base_name="${mod_name%%/*}"
            ver_part="${mod_name#*/}"
            if [ -f "${mod_root}/${base_name}.copyet" ]; then
                __copyet_ui_err "Collision in ${mod_root}: flat module '${base_name}.copyet' already exists. Run 'pyet manage rename ${base_name} ${base_name}/<ver>' first."
                return 1
            fi
            mod_file="${mod_root}/${base_name}/${ver_part}.copyet"
            ;;
        *)
            base_name="$mod_name"
            if [ -d "${mod_root}/${base_name}" ]; then
                __copyet_ui_err "Collision in ${mod_root}: versioned folder '${base_name}/' already exists; use '${base_name}/<version>'."
                return 1
            fi
            mod_file="${mod_root}/${base_name}.copyet"
            ;;
    esac

    if [ -e "$mod_file" ] && [ "$force" -eq 0 ]; then
        __copyet_ui_err "Module file already exists: ${mod_file} (pass --force to overwrite)"
        return 1
    fi

    # --- Adopt Auto-Detection (Non-Interactive CLI Path) ---
    if [ "$mode" = "adopt" ] && [ "$interactive" -eq 0 ]; then
        if [ -z "$target_path" ]; then
            __copyet_ui_err "--mode adopt requires --path <existing-env-or-image>."
            return 2
        fi
        if ! __copyet_detect_adopt_target "$target_path"; then
            __copyet_ui_err "$__COPYET_ADOPT_HINT"
            return 1
        fi
        target_path="$__COPYET_ADOPT_RESOLVED_PATH"
        [ -n "$mod_type" ] || mod_type="$__COPYET_ADOPT_TYPE"
        [ -n "$provider" ] || provider="$__COPYET_ADOPT_PROVIDER"
        [ -n "$source_ref" ] || source_ref="$__COPYET_ADOPT_SOURCE"
        [ -n "$manager" ] || manager="$__COPYET_ADOPT_MANAGER"

        __copyet_ui_kv "Detected target" "$(__copyet_ui_type_text "$mod_type") (${__COPYET_ADOPT_HINT})" 16
        if [ "$__COPYET_ADOPT_AMBIGUOUS" -eq 1 ] && [ "$auto_yes" -eq 0 ]; then
            __copyet_ui_warn "Original creator missing/ambiguous; using detected provider: ${provider} (${source_ref}) [${manager}]"
        fi
    fi

    # --- Create Mode Setup & Execution ---
    if [ "$mode" = "create" ]; then
        case "$mod_type" in
            conda|venv|apptainer) ;;
            *)
                __copyet_ui_err "--mode create requires --type conda|venv|apptainer."
                return 2
                ;;
        esac

        # Resolve default provider if not specified via CLI
        if [ -z "$provider" ] || [ -z "$source_ref" ]; then
            if ! __copyet_create_default_provider "$mod_type" "$manager"; then
                __copyet_ui_err "No '${mod_type}' provider detected. Pass --provider and --source explicitly."
                return 1
            fi
            [ -n "$provider" ] || provider="$__COPYET_EC_PROV"
            [ -n "$source_ref" ] || source_ref="$__COPYET_EC_SRC"
            [ -n "$manager" ] || manager="$__COPYET_EC_MGR"
        fi

        if [ -z "$manager" ]; then
            case "$mod_type" in
                conda)     manager="conda" ;;
                venv)      manager="venv" ;;
                apptainer) manager="apptainer" ;;
            esac
        fi

        # Default target path if --path omitted
        if [ -z "$target_path" ]; then
            target_path="$(__copyet_create_default_target_path "$mod_type" "$mod_name" "$is_global" "$global_base")"
        else
            target_path="$(__copyet_mod_expand_path "$target_path")"
        fi

        if [ "$interactive" -eq 1 ]; then
            printf '\n'
        fi

        # Optional login-node build warning (outside scheduler jobs)
        if [ "${__COPYET_CFG_WARN_LOGIN_BUILD:-1}" = "1" ] \
            && [ -z "${SLURM_JOB_ID:-}" ] && [ -z "${PBS_JOBID:-}" ] && [ -z "${LSB_JOBID:-}" ]; then
            __copyet_ui_warn "Building/pulling outside a scheduler job (login node); consider an interactive/compute node for heavy builds."
        fi

        local runtime_file="${COPYET_ROOT:-}/lib/runtimes/${mod_type}.sh"
        if [ ! -r "$runtime_file" ]; then
            __copyet_ui_err "Missing runtime library: ${runtime_file}"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$runtime_file" || return 1

        __copyet_ui_info "Creating ${mod_type} target at ${target_path}..."
        case "$mod_type" in
            conda)
                local conda_rc=0
                __copyet_runtime_conda_create "$provider" "$source_ref" "$manager" "$target_path" "$py_ver" "$override_channels" ${conda_channels[@]+"${conda_channels[@]}"} || conda_rc=$?
                if [ "$conda_rc" -eq 42 ]; then
                    if [ "$interactive" -eq 1 ] && [ "$auto_yes" -eq 0 ]; then
                        local tos_sel=""
                        printf '\n'
                        __copyet_ui_warn "Conda blocked creation because Anaconda default-channel Terms of Service are not accepted."
                        __copyet_ui_info "(1) Retry with conda-forge (--override-channels) [recommended]"
                        __copyet_ui_info "(2) Accept Anaconda ToS (pkgs/main & pkgs/r) now and retry"
                        __copyet_ui_info "(3) Cancel"
                        printf '\n'
                        __copyet_ui_prompt "Select [1-3] (default 1): "
                        IFS= read -r tos_sel || tos_sel="3"
                        tos_sel="$(__copyet_mod_trim "$tos_sel")"
                        [ -n "$tos_sel" ] || tos_sel="1"
                        case "$tos_sel" in
                            1)
                                __copyet_ui_info "Retrying with conda-forge..."
                                __copyet_runtime_conda_create "$provider" "$source_ref" "$manager" "$target_path" "$py_ver" 1 "conda-forge" || return 1
                                ;;
                            2)
                                __copyet_ui_info "Accepting Anaconda default-channel Terms of Service..."
                                __copyet_runtime_conda_accept_tos "$provider" "$source_ref" "$manager" || return 1
                                __copyet_ui_info "Retrying Conda environment creation..."
                                __copyet_runtime_conda_create "$provider" "$source_ref" "$manager" "$target_path" "$py_ver" "$override_channels" ${conda_channels[@]+"${conda_channels[@]}"} || return 1
                                ;;
                            *)
                                __copyet_ui_info "Cancelled."
                                return 1
                                ;;
                        esac
                    else
                        __copyet_ui_info "Hint: Re-run with '--channel conda-forge --override-channels', or accept Anaconda ToS once via 'conda tos accept'."
                        return 1
                    fi
                elif [ "$conda_rc" -ne 0 ]; then
                    return "$conda_rc"
                fi
                ;;
            venv)
                __copyet_runtime_venv_create "$provider" "$source_ref" "$target_path" || return 1
                ;;
            apptainer)
                __copyet_runtime_apptainer_pull "$provider" "$source_ref" "$manager" "$target_path" "$uri" || return 1
                ;;
        esac
    fi

    # --- Populate Module Struct & Write Atomically ---
    __copyet_mod_reset
    __COPYET_MOD_SCHEMA="1"
    __COPYET_MOD_TYPE="$mod_type"
    __copyet_mod_parse_tags "$tags"
    __COPYET_MOD_PROVIDER="$provider"
    __COPYET_MOD_SOURCE="$source_ref"
    __COPYET_MOD_MANAGER="$manager"
    __COPYET_MOD_ENV_PATH="$target_path"
    __COPYET_MOD_ENV_PATH_RAW="$target_path"

    if [ "${#deps_lmod[@]}" -gt 0 ]; then
        __COPYET_MOD_DEPS_LMOD=("${deps_lmod[@]}")
    fi
    if [ "${#deps_pre[@]}" -gt 0 ]; then
        __COPYET_MOD_DEPS_PATH_PREPEND=("${deps_pre[@]}")
    fi
    if [ "${#deps_app[@]}" -gt 0 ]; then
        __COPYET_MOD_DEPS_PATH_APPEND=("${deps_app[@]}")
    fi
    if [ "${#env_keys[@]}" -gt 0 ]; then
        __COPYET_MOD_ENV_KEYS=("${env_keys[@]}")
        __COPYET_MOD_ENV_RAW_VALS=("${env_vals[@]}")
        __COPYET_MOD_ENV_VALS=("${env_vals[@]}")
    fi
    if [ "${#flag_lines[@]}" -gt 0 ]; then
        __COPYET_MOD_FLAGS_LINES=("${flag_lines[@]}")
    fi
    __COPYET_MOD_INFO="$info_text"

    if ! __copyet_mod_write "$mod_file"; then
        __copyet_ui_err "Failed to write module file: ${__COPYET_MOD_ERROR}"
        return 1
    fi

    if [ "$set_default" -eq 1 ]; then
        if [ -n "$ver_part" ]; then
            if ! __copyet_create_set_default_link "${mod_root}/${base_name}" "$ver_part"; then
                __copyet_ui_warn "Module written, but failed to update default symlink."
            fi
        else
            __copyet_ui_warn "--set-default ignored for flat module '${mod_name}'."
        fi
    fi

    __copyet_ui_ok "Module created: ${mod_file}"
    if [ "$set_default" -eq 1 ] && [ -n "$ver_part" ]; then
        __copyet_ui_ok "Default symlink: ${mod_root}/${base_name}/default -> ${ver_part}.copyet"
    fi

    local c_act="${__COPYET_C_BOLD:-}${__COPYET_C_GREEN:-}"
    local c_note="${__COPYET_C_BOLD:-}${__COPYET_C_YELLOW:-}"
    local c_rst="${__COPYET_C_RESET:-}"
    local act_line="Activate   : ${c_act}pyet load ${mod_name}${c_rst}"
    if [ -n "$ver_part" ] && [ "$set_default" -eq 1 ]; then
        act_line="${act_line}  (or: ${c_act}pyet ${base_name}${c_rst})"
    elif [ -z "$ver_part" ]; then
        act_line="${act_line}  (or: ${c_act}pyet ${mod_name}${c_rst})"
    fi

    local note1="" note2=""
    case "$mod_type" in
        conda)
            note1="${c_note}Note: Use 'pyet load' (not 'conda activate') so${c_rst}"
            note2="${c_note}      copyet manages Lmod deps & clean rollback.${c_rst}"
            ;;
        venv)
            note1="${c_note}Note: Use 'pyet load' (not 'source activate') so${c_rst}"
            note2="${c_note}      copyet manages Lmod deps & clean rollback.${c_rst}"
            ;;
        apptainer)
            note1="${c_note}Note: 'pyet load' opens an interactive shell; use${c_rst}"
            note2="${c_note}      'pyet load --batch' + 'pyet-run' in jobs.${c_rst}"
            ;;
    esac

    printf '\n'
    __copyet_ui_box "Ready to Use" \
        "$act_line" \
        "Deactivate : pyet unload" \
        "Inspect    : pyet info ${mod_name}" \
        "Customize  : pyet manage edit ${mod_name}" \
        "$note1" \
        "$note2"

    return 0
}
