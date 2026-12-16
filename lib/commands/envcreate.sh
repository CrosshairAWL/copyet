# shellcheck shell=bash
# Create a new Conda/Venv/Apptainer environment or adopt an existing one and
# generate a declarative .copyet module file (interactive wizard + CLI flags).

__copyet_envcreate_usage() {
    __copyet_ui_header "Usage: pyet envcreate [options]"
    cat <<'EOF'

Run with no arguments for the interactive wizard, or pass CLI flags:

Options:
  --mode create|adopt         Create new env/pull image OR adopt existing target
  --type conda|venv|apptainer Runtime type (auto-detected in adopt mode)
  --name <name[/ver]>         Module ID (flat or Lmod-style <name>/<version>)
  --path <dir|file>           Target env dir / .sif path (optional in create mode)
  --python <ver>              Python version for Conda env creation (e.g., 3.11)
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

__copyet_envcreate_require_detect() {
    local root="${COPYET_ROOT:-}"
    if ! declare -F __copyet_detect_adopt_target >/dev/null 2>&1; then
        if [ ! -r "$root/lib/providers/detect.sh" ]; then
            __copyet_ui_err "Missing detection library: $root/lib/providers/detect.sh"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$root/lib/providers/detect.sh" || return 1
    fi
    return 0
}

__copyet_envcreate_pick_provider_interactive() {
    local mod_type="$1"
    local idx=0 choice=""

    case "$mod_type" in
        conda)     __copyet_detect_conda_providers ;;
        venv)      __copyet_detect_python_providers ;;
        apptainer) __copyet_detect_container_providers ;;
        *)         return 1 ;;
    esac

    if [ "${#__COPYET_DET_PROVIDERS[@]}" -eq 0 ]; then
        __copyet_ui_warn "No ${mod_type} providers auto-detected. Enter manually:"
        printf '| Provider (lmod|system|local|none): '
        IFS= read -r __COPYET_EC_PROV || return 1
        printf '| Source (module name / path / none): '
        IFS= read -r __COPYET_EC_SRC || return 1
        printf '| Manager: '
        IFS= read -r __COPYET_EC_MGR || return 1
        return 0
    fi

    __copyet_ui_header "Detected ${mod_type} providers:"
    for idx in "${!__COPYET_DET_PROVIDERS[@]}"; do
        __copyet_ui_info "($((idx + 1))) ${__COPYET_DET_LABELS[$idx]}"
    done
    printf '| Select provider [1-%d] (default 1): ' "${#__COPYET_DET_PROVIDERS[@]}"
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

__copyet_envcreate_default_provider() {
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

__copyet_envcreate_set_default_link() {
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

__copyet_cmd_envcreate() {
    local interactive=0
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
    __copyet_envcreate_require_detect || return 1

    if [ "$#" -eq 0 ]; then
        interactive=1
    fi

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_envcreate_usage
                return 0
                ;;
            --mode)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--mode requires create|adopt"; return 2; }
                mode="$2"
                shift 2
                ;;
            --type)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--type requires conda|venv|apptainer"; return 2; }
                mod_type="$2"
                shift 2
                ;;
            --name)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--name requires <name[/ver]>"; return 2; }
                mod_name="$2"
                shift 2
                ;;
            --path)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path requires a path"; return 2; }
                target_path="$2"
                shift 2
                ;;
            --python)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--python requires a version"; return 2; }
                py_ver="$2"
                shift 2
                ;;
            --channel|-c)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--channel requires a channel name or URL"; return 2; }
                conda_channels+=("$2")
                shift 2
                ;;
            --override-channels)
                override_channels=1
                shift
                ;;
            --uri)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--uri requires a container URI"; return 2; }
                uri="$2"
                shift 2
                ;;
            --provider)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--provider requires lmod|system|local|none"; return 2; }
                provider="$2"
                shift 2
                ;;
            --source)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--source requires a value"; return 2; }
                source_ref="$2"
                shift 2
                ;;
            --manager)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--manager requires a manager name"; return 2; }
                manager="$2"
                shift 2
                ;;
            --lmod)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--lmod requires a module name"; return 2; }
                deps_lmod+=("$2")
                shift 2
                ;;
            --path-prepend)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path-prepend requires a directory"; return 2; }
                deps_pre+=("$2")
                shift 2
                ;;
            --path-append)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--path-append requires a directory"; return 2; }
                deps_app+=("$2")
                shift 2
                ;;
            --env)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--env requires KEY=VAL"; return 2; }
                case "$2" in
                    *=*)
                        env_keys+=("${2%%=*}")
                        env_vals+=("${2#*=}")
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
                flag_lines+=("$2")
                shift 2
                ;;
            --tags)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--tags requires a comma-separated list"; return 2; }
                tags="$2"
                shift 2
                ;;
            --info)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--info requires a description"; return 2; }
                info_text="$2"
                shift 2
                ;;
            --set-default)
                set_default=1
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
                auto_yes=1
                shift
                ;;
            *)
                __copyet_ui_err "Unknown option for 'envcreate': $arg (run 'pyet envcreate --help')"
                return 2
                ;;
        esac
    done

    # --- Interactive Wizard ---
    if [ "$interactive" -eq 1 ]; then
        local mode_sel=""
        __copyet_ui_header "copyet envcreate"
        __copyet_ui_info "(1) Create new Python env or pull container image + generate module"
        __copyet_ui_info "(2) Adopt existing Python env or container image (auto-detect)"
        printf 'Select [1-2]: '
        IFS= read -r mode_sel || return 1
        case "$mode_sel" in
            1) mode="create" ;;
            2) mode="adopt" ;;
            *)
                __copyet_ui_err "Invalid selection: '${mode_sel}'"
                return 1
                ;;
        esac

        if [ "$mode" = "adopt" ]; then
            printf 'Path to existing env directory or container image:\n> '
            IFS= read -r target_path || return 1
            target_path="$(__copyet_mod_trim "$target_path")"
            if [ -z "$target_path" ]; then
                __copyet_ui_err "Target path is required."
                return 1
            fi

            if ! __copyet_detect_adopt_target "$target_path"; then
                __copyet_ui_err "$__COPYET_ADOPT_HINT"
                return 1
            fi

            target_path="$__COPYET_ADOPT_RESOLVED_PATH"
            mod_type="$__COPYET_ADOPT_TYPE"
            provider="$__COPYET_ADOPT_PROVIDER"
            source_ref="$__COPYET_ADOPT_SOURCE"
            manager="$__COPYET_ADOPT_MANAGER"

            __copyet_ui_kv "Detected target" "$mod_type" 16
            __copyet_ui_kv "Inferred history" "$__COPYET_ADOPT_HINT" 16
            __copyet_ui_kv "Matched provider" "${provider} (${source_ref}) [${manager}]" 16

            if [ "$__COPYET_ADOPT_AMBIGUOUS" -eq 1 ]; then
                __copyet_ui_warn "Original provider missing or ambiguous; choose a working provider below."
                __copyet_envcreate_pick_provider_interactive "$mod_type" || return 1
                provider="$__COPYET_EC_PROV"
                source_ref="$__COPYET_EC_SRC"
                manager="$__COPYET_EC_MGR"
            elif ! __copyet_ui_confirm "Confirm provider?" "y"; then
                __copyet_envcreate_pick_provider_interactive "$mod_type" || return 1
                provider="$__COPYET_EC_PROV"
                source_ref="$__COPYET_EC_SRC"
                manager="$__COPYET_EC_MGR"
            fi
        else
            local type_sel=""
            __copyet_ui_info "(1) conda   (2) venv   (3) apptainer"
            printf 'Runtime type [1-3]: '
            IFS= read -r type_sel || return 1
            case "$type_sel" in
                1|conda)     mod_type="conda" ;;
                2|venv)      mod_type="venv" ;;
                3|apptainer) mod_type="apptainer" ;;
                *)
                    __copyet_ui_err "Invalid runtime type: '${type_sel}'"
                    return 1
                    ;;
            esac

            __copyet_envcreate_pick_provider_interactive "$mod_type" || return 1
            provider="$__COPYET_EC_PROV"
            source_ref="$__COPYET_EC_SRC"
            manager="$__COPYET_EC_MGR"

            if [ "$mod_type" = "conda" ]; then
                printf 'Python version (optional, e.g. 3.11; Enter to skip): '
                IFS= read -r py_ver || py_ver=""
            elif [ "$mod_type" = "apptainer" ]; then
                printf 'Container URI (e.g. docker://repo/image:tag): '
                IFS= read -r uri || return 1
            fi
        fi

        printf 'Module name (e.g., myenv or app/1.0): '
        IFS= read -r mod_name || return 1
        mod_name="$(__copyet_mod_trim "$mod_name")"

        if [ "$mode" = "create" ]; then
            printf 'Custom env/image path (Enter for default): '
            IFS= read -r target_path || target_path=""
            target_path="$(__copyet_mod_trim "$target_path")"
        fi

        printf 'Optional tags (comma-separated): '
        IFS= read -r tags || tags=""

        if __copyet_ui_confirm "Add Lmod / PATH / env dependencies?" "n"; then
            local dep_in=""
            printf 'Lmod modules (space-separated, Enter to skip): '
            IFS= read -r dep_in || dep_in=""
            if [ -n "$dep_in" ]; then
                local lmod_parts=() lm=""
                read -r -a lmod_parts <<< "$dep_in"
                for lm in "${lmod_parts[@]}"; do
                    [ -n "$lm" ] && deps_lmod+=("$lm")
                done
            fi
            printf 'Extra env var (KEY=VAL, Enter to skip): '
            IFS= read -r dep_in || dep_in=""
            if [[ "$dep_in" == *=* ]]; then
                env_keys+=("${dep_in%%=*}")
                env_vals+=("${dep_in#*=}")
            fi
        fi

        printf 'Short description (optional): '
        IFS= read -r info_text || info_text=""

        if [[ "$mod_name" == */* ]]; then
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
        global_base="$(dirname -- "$__COPYET_CFG_GLOBAL_MODULES_DIR")"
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
                __copyet_ui_err "Collision in ${mod_root}: flat module '${base_name}.copyet' already exists. Run 'pyet envmanage rename ${base_name} ${base_name}/<ver>' first."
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

        __copyet_ui_kv "Detected target" "${mod_type} (${__COPYET_ADOPT_HINT})" 16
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
            if ! __copyet_envcreate_default_provider "$mod_type" "$manager"; then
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
        local slug="${mod_name//\//_}"
        if [ -z "$target_path" ]; then
            if [ "$is_global" -eq 1 ] && [ -n "$global_base" ]; then
                if [ "$mod_type" = "apptainer" ]; then
                    target_path="${global_base}/images/${slug}.sif"
                else
                    target_path="${global_base}/envs/${slug}"
                fi
            else
                if [ "$mod_type" = "apptainer" ]; then
                    target_path="${__COPYET_CFG_DEFAULT_IMAGE_DIR:-${HOME}/copyet-images}/${slug}.sif"
                else
                    target_path="${__COPYET_CFG_DEFAULT_ENV_DIR:-${HOME}/copyet-envs}/${slug}"
                fi
            fi
        else
            target_path="$(__copyet_mod_expand_path "$target_path")"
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
                __copyet_runtime_conda_create "$provider" "$source_ref" "$manager" "$target_path" "$py_ver" "$override_channels" ${conda_channels[@]+"${conda_channels[@]}"} || return 1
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
            if ! __copyet_envcreate_set_default_link "${mod_root}/${base_name}" "$ver_part"; then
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

    return 0
}
