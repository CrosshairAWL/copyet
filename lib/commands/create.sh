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

# Interactive provider picker (no default on fresh entry; supports `0` Back and Ctrl-C).
# Args: mod_type [cur_prov] [cur_src] [cur_mgr]
# Returns 0 on selection, 10 on Back, 11 on EOF, 12 on Ctrl-C, 1 on error.
__copyet_create_pick_provider_interactive() {
    local mod_type="$1"
    local cur_prov="${2:-}"
    local cur_src="${3:-}"
    local cur_mgr="${4:-}"
    local idx=0 choice="" cur_idx=-1

    case "$mod_type" in
        conda)     __copyet_detect_conda_providers ;;
        venv)      __copyet_detect_python_providers ;;
        apptainer) __copyet_detect_container_providers ;;
        *)         return 1 ;;
    esac

    if [ "${#__COPYET_DET_PROVIDERS[@]}" -eq 0 ]; then
        printf '\n'
        __copyet_ui_warn "No ${mod_type} providers auto-detected. Enter manually:"
        __copyet_ui_nav_line "sub"
        printf '\n'
        if ! __copyet_ui_read __COPYET_EC_PROV "Provider (lmod|system|local|none): " 1; then
            __copyet_ui_was_interrupted && return 12
            return 11
        fi
        __COPYET_EC_PROV="$(__copyet_mod_trim "$__COPYET_EC_PROV")"
        [ "$__COPYET_EC_PROV" = "0" ] && return 10

        printf '\n'
        if ! __copyet_ui_read __COPYET_EC_SRC "Source (module name / path / none): " 1; then
            __copyet_ui_was_interrupted && return 12
            return 11
        fi
        __COPYET_EC_SRC="$(__copyet_mod_trim "$__COPYET_EC_SRC")"
        [ "$__COPYET_EC_SRC" = "0" ] && return 10

        printf '\n'
        if ! __copyet_ui_read __COPYET_EC_MGR "Manager: " 1; then
            __copyet_ui_was_interrupted && return 12
            return 11
        fi
        __COPYET_EC_MGR="$(__copyet_mod_trim "$__COPYET_EC_MGR")"
        [ "$__COPYET_EC_MGR" = "0" ] && return 10
        return 0
    fi

    printf '\n'
    __copyet_ui_header "Detected ${mod_type} providers:"
    for idx in "${!__COPYET_DET_PROVIDERS[@]}"; do
        local p_lbl=""
        p_lbl="$(__copyet_ui_style_trailing_badge "${__COPYET_DET_LABELS[$idx]}")"
        if [ -n "$cur_prov" ] \
            && [ "${__COPYET_DET_PROVIDERS[$idx]}" = "$cur_prov" ] \
            && [ "${__COPYET_DET_SOURCES[$idx]}" = "$cur_src" ] \
            && [ "${__COPYET_DET_MANAGERS[$idx]}" = "$cur_mgr" ]; then
            cur_idx="$idx"
            p_lbl="${p_lbl}  ${__COPYET_C_GREEN:-}(current)${__COPYET_C_RESET:-}"
        fi
        __copyet_ui_info "($((idx + 1))) ${p_lbl}"
    done
    if [ "$cur_idx" -ge 0 ]; then
        __copyet_ui_nav_line "sub" "(Enter to keep current)"
    else
        __copyet_ui_nav_line "sub"
    fi

    local p_count="${#__COPYET_DET_PROVIDERS[@]}"
    local p_prompt="Select provider [0-${p_count}]: "
    [ "$cur_idx" -ge 0 ] && p_prompt="Select provider [0-${p_count}] (current $((cur_idx + 1))): "

    while true; do
        printf '\n'
        if ! __copyet_ui_read choice "$p_prompt" 0; then
            __copyet_ui_was_interrupted && return 12
            return 11
        fi
        choice="$(__copyet_mod_trim "$choice")"

        if [ -z "$choice" ]; then
            if [ "$cur_idx" -ge 0 ]; then
                __COPYET_EC_PROV="${__COPYET_DET_PROVIDERS[$cur_idx]}"
                __COPYET_EC_SRC="${__COPYET_DET_SOURCES[$cur_idx]}"
                __COPYET_EC_MGR="${__COPYET_DET_MANAGERS[$cur_idx]}"
                return 0
            fi
            __copyet_ui_err "Selection required: enter 1-${p_count}, or '0' to go back."
            continue
        fi

        case "${choice,,}" in
            0|back)
                return 10
                ;;
        esac

        if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "$p_count" ]; then
            local sel=$((choice - 1))
            __COPYET_EC_PROV="${__COPYET_DET_PROVIDERS[$sel]}"
            __COPYET_EC_SRC="${__COPYET_DET_SOURCES[$sel]}"
            __COPYET_EC_MGR="${__COPYET_DET_MANAGERS[$sel]}"
            return 0
        fi

        __copyet_ui_err "Invalid choice '${choice}': enter 1-${p_count}, or '0' to go back."
    done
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

__copyet_create_tilde_path() {
    local p="$1"
    if [ -n "${HOME:-}" ] && [[ "$p" == "${HOME}/"* ]]; then
        local tilde='~'
        printf '%s/%s' "$tilde" "${p#"${HOME}/"}"
    else
        printf '%s' "$p"
    fi
}

__copyet_create_render_step() {
    local step_label="$1"
    local show_splash="${__COPYET_EC_FIRST_DRAW:-0}"
    local crumb="pyet create"
    local summary=()

    if [ "${__COPYET_EC_S_SCOPE_SET:-0}" -eq 1 ]; then
        if [ "${__COPYET_EC_S_GLOBAL:-0}" -eq 1 ]; then
            crumb="${crumb} > Global"
            if [ -n "${__COPYET_EC_S_CAT:-}" ]; then
                summary+=("Scope    : Global (${__COPYET_EC_S_CAT})")
            else
                summary+=("Scope    : Global")
            fi
        else
            crumb="${crumb} > User"
            summary+=("Scope    : User defined")
        fi
    fi

    if [ -n "${__COPYET_EC_S_ACT_LBL:-}" ]; then
        crumb="${crumb} > ${__COPYET_EC_S_ACT_LBL}"
        local act_val="${__COPYET_EC_S_ACT_LBL}"
        if [ -n "${__COPYET_EC_S_TYPE:-}" ]; then
            act_val="${act_val} $(__copyet_ui_type_badge "${__COPYET_EC_S_TYPE}")"
        fi
        summary+=("Action   : ${act_val}")
    fi

    if [ -n "${__COPYET_EC_S_TARGET:-}" ]; then
        summary+=("Target   : $(__copyet_create_tilde_path "$__COPYET_EC_S_TARGET")")
    fi

    if [ -n "${__COPYET_EC_S_PROV:-}" ]; then
        summary+=("Provider : ${__COPYET_EC_S_PROV} (${__COPYET_EC_S_SRC:-none}) $(__copyet_ui_type_badge "${__COPYET_EC_S_MGR:-unknown}")")
    fi

    if [ -n "${__COPYET_EC_S_PYVER:-}" ]; then
        summary+=("Python   : ${__COPYET_EC_S_PYVER}")
    fi

    if [ -n "${__COPYET_EC_S_CHAN:-}" ]; then
        summary+=("Channels : ${__COPYET_EC_S_CHAN}")
    fi

    if [ -n "${__COPYET_EC_S_URI:-}" ]; then
        summary+=("URI      : ${__COPYET_EC_S_URI}")
    fi

    if [ -n "${__COPYET_EC_S_NAME:-}" ]; then
        local name_val="${__COPYET_EC_S_NAME}"
        [ "${__COPYET_EC_S_DEF:-0}" -eq 1 ] && name_val="${name_val} (default)"
        summary+=("Module   : ${name_val}")
    fi

    if [ -n "${__COPYET_EC_S_STORAGE:-}" ]; then
        summary+=("Storage  : $(__copyet_create_tilde_path "$__COPYET_EC_S_STORAGE")")
    fi

    if [ -n "${__COPYET_EC_S_TAGS:-}" ]; then
        summary+=("Tags     : ${__COPYET_EC_S_TAGS}")
    fi

    if [ -n "${__COPYET_EC_S_INFO:-}" ]; then
        summary+=("Info     : ${__COPYET_EC_S_INFO}")
    fi

    if [ -n "$step_label" ]; then
        crumb="${crumb} > ${step_label}"
    fi

    __copyet_ui_screen_header "$show_splash" \
        "pyet create" \
        "Create a new Python/container env or adopt an" \
        "existing one into a declarative copyet module." \
        "$crumb" \
        ${summary[@]+"${summary[@]}"}
    __COPYET_EC_FIRST_DRAW=0
}

__copyet_create_cat_redraw_cb() {
    __copyet_create_render_step "Category"
}

__copyet_create_cleanup_wizard_vars() {
    unset __COPYET_EC_FIRST_DRAW __COPYET_EC_S_SCOPE_SET __COPYET_EC_S_GLOBAL \
        __COPYET_EC_S_CAT __COPYET_EC_S_ACT_LBL __COPYET_EC_S_TYPE \
        __COPYET_EC_S_TARGET __COPYET_EC_S_PROV __COPYET_EC_S_SRC __COPYET_EC_S_MGR \
        __COPYET_EC_S_PYVER __COPYET_EC_S_CHAN __COPYET_EC_S_URI \
        __COPYET_EC_S_NAME __COPYET_EC_S_DEF __COPYET_EC_S_STORAGE \
        __COPYET_EC_S_TAGS __COPYET_EC_S_INFO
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

    # --- Interactive Wizard (Step State Machine with Alt-Screen, Breadcrumbs & Full Back Nav) ---
    if [ "$interactive" -eq 1 ]; then
        local pre_global="$is_global" pre_cat="$global_cat"
        local scope_step_enabled=0
        local domain="" act_label=""
        local adopt_hint="" adopt_ambiguous=0
        local conda_chan_label="" storage_mode="" custom_target_path=""
        local step="" step_hist=()

        # Validate explicit --global [cat] upfront before entering Alt-screen
        if [ "$pre_global" -eq 1 ]; then
            local pre_rc=0
            __copyet_registry_pick_scope_only 1 "$pre_global" "$pre_cat" || pre_rc=$?
            [ "$pre_rc" -eq 0 ] || return "$pre_rc"
            is_global="$__COPYET_PICKED_IS_GLOBAL"
            global_cat="$__COPYET_PICKED_GLOBAL_CAT"
        else
            if __copyet_registry_find_writable_global_cats; then
                scope_step_enabled=1
            fi
        fi

        __COPYET_EC_FIRST_DRAW=1
        __COPYET_EC_S_SCOPE_SET=0
        __COPYET_EC_S_GLOBAL="$is_global"
        __COPYET_EC_S_CAT="$global_cat"
        __COPYET_EC_S_ACT_LBL=""
        __COPYET_EC_S_TYPE=""
        __COPYET_EC_S_TARGET=""
        __COPYET_EC_S_PROV=""
        __COPYET_EC_S_SRC=""
        __COPYET_EC_S_MGR=""
        __COPYET_EC_S_PYVER=""
        __COPYET_EC_S_CHAN=""
        __COPYET_EC_S_URI=""
        __COPYET_EC_S_NAME=""
        __COPYET_EC_S_DEF=0
        __COPYET_EC_S_STORAGE=""
        __COPYET_EC_S_TAGS=""
        __COPYET_EC_S_INFO=""

        if [ "$scope_step_enabled" -eq 1 ]; then
            step="scope"
        else
            __COPYET_EC_S_SCOPE_SET=1
            step="action"
        fi

        __copyet_ui_alt_enter

        local wiz_done=0 wiz_abort_msg="" wiz_abort_rc=0
        while [ "$wiz_done" -eq 0 ]; do
            if __copyet_ui_was_interrupted; then
                wiz_abort_msg="Cancelled."
                wiz_abort_rc=0
                break
            fi

            # Refresh live draft snapshot for current screen header
            __COPYET_EC_S_GLOBAL="$is_global"
            __COPYET_EC_S_CAT="$global_cat"
            __COPYET_EC_S_ACT_LBL="$act_label"
            __COPYET_EC_S_TYPE="$mod_type"
            if [ "$mode" = "adopt" ]; then
                __COPYET_EC_S_TARGET="$target_path"
            else
                __COPYET_EC_S_TARGET=""
            fi
            __COPYET_EC_S_PROV="$provider"
            __COPYET_EC_S_SRC="$source_ref"
            __COPYET_EC_S_MGR="$manager"
            __COPYET_EC_S_PYVER="$py_ver"
            __COPYET_EC_S_CHAN="$conda_chan_label"
            __COPYET_EC_S_URI="$uri"
            __COPYET_EC_S_NAME="$mod_name"
            __COPYET_EC_S_DEF="$set_default"
            if [ "$mode" = "create" ] && [ -n "$storage_mode" ] && [ -n "$mod_name" ]; then
                if [ "$storage_mode" = "custom" ]; then
                    __COPYET_EC_S_STORAGE="$custom_target_path"
                else
                    local s_gbase=""
                    [ "$is_global" -eq 1 ] && s_gbase="$(__copyet_create_global_storage_base)"
                    __COPYET_EC_S_STORAGE="$(__copyet_create_default_target_path "$mod_type" "$mod_name" "$is_global" "$s_gbase")"
                fi
            else
                __COPYET_EC_S_STORAGE=""
            fi
            __COPYET_EC_S_TAGS="$tags"
            __COPYET_EC_S_INFO="$info_text"

            case "$step" in
                scope)
                    __COPYET_EC_S_SCOPE_SET=0
                    __copyet_create_render_step ""
                    local prev_global="$is_global"
                    local scope_rc=0
                    __copyet_registry_pick_scope_only 1 0 "" || scope_rc=$?
                    if [ "$scope_rc" -eq 10 ] || [ "$scope_rc" -eq 11 ]; then
                        wiz_abort_msg="Exited."
                        wiz_abort_rc=0
                        break
                    elif [ "$scope_rc" -eq 12 ]; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    elif [ "$scope_rc" -ne 0 ]; then
                        wiz_abort_rc="$scope_rc"
                        break
                    fi
                    is_global="$__COPYET_PICKED_IS_GLOBAL"
                    __COPYET_EC_S_SCOPE_SET=1
                    if [ "$is_global" -ne "$prev_global" ]; then
                        global_cat=""
                        if [ "$mode" = "adopt" ]; then
                            target_path=""
                            provider=""
                            source_ref=""
                            manager=""
                        fi
                    fi
                    step_hist+=("scope")
                    step="action"
                    ;;

                action)
                    __copyet_create_render_step ""
                    printf '\n'
                    __copyet_ui_info "What would you like to do?"
                    __copyet_ui_info "(1) Create new Python environment (Conda / Mamba / Venv)"
                    __copyet_ui_info "(2) Pull new container image (Apptainer / Singularity)"
                    __copyet_ui_info "(3) Adopt existing Python environment into a module"
                    __copyet_ui_info "(4) Adopt existing container image into a module"
                    if [ "${#step_hist[@]}" -gt 0 ]; then
                        __copyet_ui_nav_line "sub"
                    else
                        __copyet_ui_nav_line "top"
                    fi

                    local action_sel="" new_domain="" new_mode="" new_act_lbl="" new_type=""
                    local act_prompt="Select [0-4]: "
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read action_sel "$act_prompt" 0; then
                            if __copyet_ui_was_interrupted; then
                                wiz_abort_msg="Cancelled."
                            else
                                wiz_abort_msg="Exited."
                            fi
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        action_sel="$(__copyet_mod_trim "$action_sel")"
                        case "${action_sel,,}" in
                            back)
                                if [ "${#step_hist[@]}" -gt 0 ]; then
                                    step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                    unset "step_hist[$((${#step_hist[@]} - 1))]"
                                    break
                                fi
                                __copyet_ui_err "Already at top level: enter 1-4, or 0 to exit."
                                ;;
                            0|exit|quit|q|"")
                                if [ "${#step_hist[@]}" -gt 0 ] && [ "$action_sel" != "q" ]; then
                                    step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                    unset "step_hist[$((${#step_hist[@]} - 1))]"
                                    break
                                fi
                                wiz_abort_msg="Exited."
                                wiz_abort_rc=0
                                step="ABORT"
                                break
                                ;;
                            1)
                                new_domain="python"; new_mode="create"; new_act_lbl="Create Python"; new_type=""
                                break
                                ;;
                            2)
                                new_domain="container"; new_mode="create"; new_act_lbl="Pull container"; new_type="apptainer"
                                break
                                ;;
                            3)
                                new_domain="python"; new_mode="adopt"; new_act_lbl="Adopt Python"; new_type=""
                                break
                                ;;
                            4)
                                new_domain="container"; new_mode="adopt"; new_act_lbl="Adopt container"; new_type=""
                                break
                                ;;
                            *)
                                __copyet_ui_err "Invalid choice '${action_sel}': enter 1-4."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    if [ -z "$new_mode" ]; then
                        continue
                    fi

                    if [ "$new_domain" != "$domain" ] || [ "$new_mode" != "$mode" ]; then
                        mod_type="$new_type"
                        provider=""; source_ref=""; manager=""
                        target_path=""; adopt_hint=""; adopt_ambiguous=0
                        py_ver=""; conda_chan_label=""; override_channels=0; conda_channels=()
                        uri=""; storage_mode=""; custom_target_path=""
                    fi
                    domain="$new_domain"
                    mode="$new_mode"
                    act_label="$new_act_lbl"
                    step_hist+=("action")
                    if [ "$mode" = "create" ] && [ "$domain" = "python" ]; then
                        step="py_kind"
                    elif [ "$mode" = "create" ]; then
                        step="provider"
                    else
                        step="adopt_target"
                    fi
                    ;;

                py_kind)
                    __copyet_create_render_step "Python type"
                    printf '\n'
                    __copyet_ui_info "Select Python environment type:"
                    __copyet_ui_info "(1) Conda / Mamba / Micromamba"
                    __copyet_ui_info "(2) Python venv"
                    __copyet_ui_nav_line "sub"

                    local py_kind="" picked_type=""
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read py_kind "Select [0-2]: " 0; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        py_kind="$(__copyet_mod_trim "$py_kind")"
                        case "${py_kind,,}" in
                            0|back)
                                step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                unset "step_hist[$((${#step_hist[@]} - 1))]"
                                break
                                ;;
                            1|conda|mamba) picked_type="conda"; break ;;
                            2|venv)        picked_type="venv"; break ;;
                            *)
                                __copyet_ui_err "Invalid choice '${py_kind}': enter 1, 2, or '0' to go back."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    [ -z "$picked_type" ] && continue
                    if [ "$picked_type" != "$mod_type" ]; then
                        mod_type="$picked_type"
                        provider=""; source_ref=""; manager=""
                        py_ver=""; conda_chan_label=""; override_channels=0; conda_channels=()
                        storage_mode=""; custom_target_path=""
                    fi
                    step_hist+=("py_kind")
                    step="provider"
                    ;;

                provider)
                    __copyet_create_render_step "Provider"
                    local prov_rc=0
                    __copyet_create_pick_provider_interactive "$mod_type" "$provider" "$source_ref" "$manager" || prov_rc=$?
                    if [ "$prov_rc" -eq 10 ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    elif [ "$prov_rc" -eq 11 ] || [ "$prov_rc" -eq 12 ]; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    elif [ "$prov_rc" -ne 0 ]; then
                        wiz_abort_rc="$prov_rc"
                        break
                    fi
                    provider="$__COPYET_EC_PROV"
                    source_ref="$__COPYET_EC_SRC"
                    manager="$__COPYET_EC_MGR"
                    step_hist+=("provider")
                    if [ "$mod_type" = "conda" ]; then
                        step="conda_py"
                    elif [ "$mod_type" = "apptainer" ]; then
                        step="uri"
                    elif [ "$is_global" -eq 1 ] && [ -z "$pre_cat" ]; then
                        step="category"
                    else
                        step="mod_name"
                    fi
                    ;;

                conda_py)
                    __copyet_create_render_step "Python version"
                    local def_py="${py_ver:-${__COPYET_CFG_DEFAULT_PYTHON:-latest}}"
                    printf '\n'
                    __copyet_ui_info "Python version for this Conda environment:"
                    __copyet_ui_info "  - Specific version (e.g., 3.11, 3.12)"
                    __copyet_ui_info "  - Press Enter or 'latest' for the newest compatible Python"
                    __copyet_ui_info "  - 'none' for a non-Python environment"
                    __copyet_ui_info "Tip: Match Python to the packages you plan to install (ML/GPU stacks often lag newest Python)."
                    __copyet_ui_nav_line "sub" "(Enter for ${def_py})"

                    local py_in=""
                    printf '\n'
                    if ! __copyet_ui_read py_in "Python version [${def_py}]: " 1; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    fi
                    py_in="$(__copyet_mod_trim "$py_in")"
                    if [ "$py_in" = "0" ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    fi
                    py_ver="${py_in:-$def_py}"
                    step_hist+=("conda_py")
                    step="conda_chan"
                    ;;

                conda_chan)
                    __copyet_create_render_step "Channels"
                    printf '\n'
                    __copyet_ui_info "Conda channel source:"
                    __copyet_ui_info "(1) conda-forge (recommended — open-source, avoids Anaconda ToS)"
                    __copyet_ui_info "(2) Provider default channels (uses ~/.condarc or site .condarc)"
                    __copyet_ui_info "(3) Custom channel(s)"
                    __copyet_ui_nav_line "sub"

                    local ch_sel="" custom_ch="" ch_item="" ch_done=0
                    while [ "$ch_done" -eq 0 ]; do
                        printf '\n'
                        if ! __copyet_ui_read ch_sel "Select [0-3] (default 1): " 0; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        ch_sel="$(__copyet_mod_trim "$ch_sel")"
                        [ -n "$ch_sel" ] || ch_sel="1"
                        case "${ch_sel,,}" in
                            0|back)
                                step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                unset "step_hist[$((${#step_hist[@]} - 1))]"
                                ch_done=2
                                ;;
                            1)
                                override_channels=1
                                conda_channels=("conda-forge")
                                conda_chan_label="conda-forge (--override-channels)"
                                ch_done=1
                                ;;
                            2)
                                override_channels=0
                                conda_channels=()
                                conda_chan_label="provider defaults"
                                ch_done=1
                                ;;
                            3)
                                printf '\n'
                                if ! __copyet_ui_read custom_ch "Channel name(s) or URL(s) (space-separated, '0' to go back): " 1; then
                                    wiz_abort_msg="Cancelled."
                                    wiz_abort_rc=0
                                    step="ABORT"
                                    break
                                fi
                                custom_ch="$(__copyet_mod_trim "$custom_ch")"
                                [ "$custom_ch" = "0" ] && continue
                                if [ -z "$custom_ch" ]; then
                                    __copyet_ui_err "Enter at least one channel, or '0' to go back."
                                    continue
                                fi
                                conda_channels=()
                                local ch_parts=()
                                read -r -a ch_parts <<< "$custom_ch"
                                if [ "${#ch_parts[@]}" -gt 0 ]; then
                                    for ch_item in "${ch_parts[@]}"; do
                                        [ -n "$ch_item" ] && conda_channels+=("$ch_item")
                                    done
                                fi
                                override_channels=0
                                printf '\n'
                                if __copyet_ui_confirm "Override default channels?" "y"; then
                                    override_channels=1
                                fi
                                if __copyet_ui_was_interrupted; then
                                    wiz_abort_msg="Cancelled."
                                    wiz_abort_rc=0
                                    step="ABORT"
                                    break
                                fi
                                conda_chan_label="${conda_channels[*]}"
                                [ "$override_channels" -eq 1 ] && conda_chan_label="${conda_chan_label} (--override-channels)"
                                ch_done=1
                                ;;
                            *)
                                __copyet_ui_err "Invalid choice '${ch_sel}': enter 1-3, or '0' to go back."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    [ "$ch_done" -eq 2 ] && continue
                    step_hist+=("conda_chan")
                    if [ "$is_global" -eq 1 ] && [ -z "$pre_cat" ]; then
                        step="category"
                    else
                        step="mod_name"
                    fi
                    ;;

                uri)
                    __copyet_create_render_step "Container URI"
                    printf '\n'
                    if [ -n "$uri" ]; then
                        __copyet_ui_nav_line "sub" "(Enter to keep current)"
                    else
                        __copyet_ui_nav_line "sub"
                    fi

                    local uri_in="" uri_prompt="Container URI (e.g. docker://repo/image:tag): "
                    [ -n "$uri" ] && uri_prompt="Container URI [${uri}]: "
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read uri_in "$uri_prompt" 1; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        uri_in="$(__copyet_mod_trim "$uri_in")"
                        if [ "$uri_in" = "0" ]; then
                            step="${step_hist[$((${#step_hist[@]} - 1))]}"
                            unset "step_hist[$((${#step_hist[@]} - 1))]"
                            uri_in="__BACK__"
                            break
                        fi
                        if [ -z "$uri_in" ]; then
                            if [ -n "$uri" ]; then
                                break
                            fi
                            __copyet_ui_err "Container URI is required (e.g., docker://repo/image:tag), or '0' to go back."
                            continue
                        fi
                        uri="$uri_in"
                        break
                    done
                    [ "$step" = "ABORT" ] && break
                    [ "$uri_in" = "__BACK__" ] && continue
                    step_hist+=("uri")
                    if [ "$is_global" -eq 1 ] && [ -z "$pre_cat" ]; then
                        step="category"
                    else
                        step="mod_name"
                    fi
                    ;;

                adopt_target)
                    __copyet_create_render_step "Select target"
                    local adopt_mod_root="" adopt_global_base=""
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

                    local raw_target="" at_had_err=0 at_reloop=0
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
                            local u_disp=""
                            u_disp="$(__copyet_create_tilde_path "${__COPYET_UNMANAGED_PATHS[$u_idx]}")"
                            __copyet_ui_info "($((u_idx + 1))) ${u_disp}  $(__copyet_ui_type_badge "${__COPYET_UNMANAGED_TYPES[$u_idx]}")"
                        done
                        if [ "${#__COPYET_UNMANAGED_PATHS[@]}" -gt "$u_limit" ]; then
                            __copyet_ui_info "... showing ${u_limit} of ${#__COPYET_UNMANAGED_PATHS[@]} unmanaged targets (enter path manually for others)"
                        fi
                        __copyet_ui_info "(c) Enter custom path manually"
                        __copyet_ui_nav_line "sub"

                        local adopt_sel=""
                        printf '\n'
                        if ! __copyet_ui_read adopt_sel "Select target [1-${u_limit}, c, 0] (or type path): " 1; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            break
                        fi
                        adopt_sel="$(__copyet_mod_trim "$adopt_sel")"
                        if [ "$adopt_sel" = "0" ]; then
                            step="${step_hist[$((${#step_hist[@]} - 1))]}"
                            unset "step_hist[$((${#step_hist[@]} - 1))]"
                            continue
                        elif [ "${adopt_sel,,}" = "c" ] || [ -z "$adopt_sel" ]; then
                            printf '\n'
                            local manual_prompt="Path to container image (.sif/sandbox) or folder to scan (Enter to cancel): "
                            [ "$domain" = "python" ] && manual_prompt="Path to Python env or folder to scan (Enter to cancel): "
                            if ! __copyet_ui_read raw_target "$manual_prompt" 1; then
                                wiz_abort_msg="Cancelled."
                                wiz_abort_rc=0
                                break
                            fi
                            raw_target="$(__copyet_mod_trim "$raw_target")"
                            if [ "$raw_target" = "0" ]; then
                                continue
                            elif [ -z "$raw_target" ]; then
                                wiz_abort_msg="Cancelled."
                                wiz_abort_rc=0
                                break
                            fi
                        elif [[ "$adopt_sel" =~ ^[0-9]+$ ]] && [ "$adopt_sel" -ge 1 ] && [ "$adopt_sel" -le "$u_limit" ]; then
                            raw_target="${__COPYET_UNMANAGED_PATHS[$((adopt_sel - 1))]}"
                        else
                            raw_target="$adopt_sel"
                        fi
                    else
                        if [ "$domain" = "python" ]; then
                            __copyet_ui_info "No unmanaged Python environments detected in standard folders."
                        else
                            __copyet_ui_info "No unmanaged container images detected in standard folders."
                        fi
                        __copyet_ui_nav_line "sub"
                        printf '\n'
                        local direct_prompt="Path to container image (.sif/sandbox) or folder to scan (Enter to cancel): "
                        [ "$domain" = "python" ] && direct_prompt="Path to Python env or folder to scan (Enter to cancel): "
                        if ! __copyet_ui_read raw_target "$direct_prompt" 1; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            break
                        fi
                        raw_target="$(__copyet_mod_trim "$raw_target")"
                        if [ "$raw_target" = "0" ]; then
                            step="${step_hist[$((${#step_hist[@]} - 1))]}"
                            unset "step_hist[$((${#step_hist[@]} - 1))]"
                            continue
                        elif [ -z "$raw_target" ]; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            break
                        fi
                    fi

                    if ! __copyet_detect_adopt_target "$raw_target"; then
                        local scan_dir="$raw_target"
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
                                local d_disp=""
                                d_disp="$(__copyet_create_tilde_path "$scan_dir")"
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
                                __copyet_ui_nav_line "sub"

                                local dir_sel=""
                                while true; do
                                    printf '\n'
                                    if ! __copyet_ui_read dir_sel "Select target [0-${d_limit}]: " 0; then
                                        wiz_abort_msg="Cancelled."
                                        wiz_abort_rc=0
                                        step="ABORT"
                                        break
                                    fi
                                    dir_sel="$(__copyet_mod_trim "$dir_sel")"
                                    case "${dir_sel,,}" in
                                        0|back)
                                            at_reloop=1
                                            break
                                            ;;
                                        "")
                                            wiz_abort_msg="Cancelled."
                                            wiz_abort_rc=0
                                            step="ABORT"
                                            break
                                            ;;
                                    esac
                                    if [[ "$dir_sel" =~ ^[0-9]+$ ]] && [ "$dir_sel" -ge 1 ] && [ "$dir_sel" -le "$d_limit" ]; then
                                        break
                                    fi
                                    __copyet_ui_err "Invalid choice '${dir_sel}': enter 1-${d_limit}, or '0' to go back."
                                done
                                [ "$step" = "ABORT" ] && break
                                [ "$at_reloop" -eq 1 ] && continue

                                raw_target="${__COPYET_UNMANAGED_PATHS[$((dir_sel - 1))]}"
                                if ! __copyet_detect_adopt_target "$raw_target"; then
                                    __copyet_ui_err "$__COPYET_ADOPT_HINT"
                                    at_had_err=1
                                fi
                            elif [ "${__COPYET_UNMANAGED_MANAGED_COUNT:-0}" -gt 0 ]; then
                                __copyet_ui_err "All ${__COPYET_UNMANAGED_MANAGED_COUNT} target(s) in '${scan_dir}' are already registered in copyet. Enter a direct file/env path to create another module."
                                at_had_err=1
                            else
                                if [ "$domain" = "python" ]; then
                                    __copyet_ui_err "No Conda or Python venv environments found in '${scan_dir}'."
                                else
                                    __copyet_ui_err "No Apptainer/Singularity images (.sif/.simg or sandbox) found in '${scan_dir}'."
                                fi
                                at_had_err=1
                            fi
                        else
                            __copyet_ui_err "$__COPYET_ADOPT_HINT"
                            at_had_err=1
                        fi
                    fi

                    if [ "$at_had_err" -eq 1 ]; then
                        if [ -t 0 ]; then
                            local err_pause=""
                            printf '\n'
                            if ! __copyet_ui_read err_pause "Press Enter to try another path (or '0' to go back): " 0; then
                                wiz_abort_msg="Cancelled."
                                wiz_abort_rc=0
                                break
                            fi
                            if [ "$(__copyet_mod_trim "$err_pause")" = "0" ]; then
                                step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                unset "step_hist[$((${#step_hist[@]} - 1))]"
                            fi
                            continue
                        fi
                        wiz_abort_rc=1
                        break
                    fi

                    target_path="$__COPYET_ADOPT_RESOLVED_PATH"
                    mod_type="$__COPYET_ADOPT_TYPE"
                    provider="$__COPYET_ADOPT_PROVIDER"
                    source_ref="$__COPYET_ADOPT_SOURCE"
                    manager="$__COPYET_ADOPT_MANAGER"
                    adopt_hint="$__COPYET_ADOPT_HINT"
                    adopt_ambiguous="$__COPYET_ADOPT_AMBIGUOUS"
                    step_hist+=("adopt_target")
                    step="adopt_provider"
                    ;;

                adopt_provider)
                    __copyet_create_render_step "Confirm provider"
                    printf '\n'
                    if [ "$domain" = "python" ] && [ "$mod_type" = "apptainer" ]; then
                        __copyet_ui_warn "Path looks like a container image; continuing adoption as 'apptainer'."
                    elif [ "$domain" = "container" ] && [ "$mod_type" != "apptainer" ]; then
                        __copyet_ui_warn "Path looks like a '${mod_type}' environment; continuing adoption as '${mod_type}'."
                    fi

                    __copyet_ui_kv "Detected target" "$(__copyet_ui_type_text "$mod_type")" 16
                    __copyet_ui_kv "Inferred history" "$adopt_hint" 16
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

                    if [ "$adopt_ambiguous" -eq 1 ]; then
                        printf '\n'
                        __copyet_ui_warn "Original provider missing or ambiguous; choose a working provider below."
                        local ap_rc=0
                        __copyet_create_pick_provider_interactive "$mod_type" "" "" "" || ap_rc=$?
                        if [ "$ap_rc" -eq 10 ]; then
                            step="${step_hist[$((${#step_hist[@]} - 1))]}"
                            unset "step_hist[$((${#step_hist[@]} - 1))]"
                            continue
                        elif [ "$ap_rc" -eq 11 ] || [ "$ap_rc" -eq 12 ]; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            break
                        elif [ "$ap_rc" -ne 0 ]; then
                            wiz_abort_rc="$ap_rc"
                            break
                        fi
                        provider="$__COPYET_EC_PROV"
                        source_ref="$__COPYET_EC_SRC"
                        manager="$__COPYET_EC_MGR"
                    else
                        printf '\n'
                        __copyet_ui_nav_line "sub"
                        local conf_ans="" ap_back=0 ap_reask=0
                        while true; do
                            printf '\n'
                            if ! __copyet_ui_read conf_ans "Confirm provider? [Y/n]: " 0; then
                                wiz_abort_msg="Cancelled."
                                wiz_abort_rc=0
                                step="ABORT"
                                break
                            fi
                            conf_ans="$(__copyet_mod_trim "$conf_ans")"
                            case "${conf_ans,,}" in
                                0|back)
                                    ap_back=1
                                    break
                                    ;;
                                ""|y|yes)
                                    break
                                    ;;
                                n|no)
                                    local ap_rc=0
                                    __copyet_create_pick_provider_interactive "$mod_type" "$provider" "$source_ref" "$manager" || ap_rc=$?
                                    if [ "$ap_rc" -eq 10 ]; then
                                        ap_reask=1
                                        break
                                    elif [ "$ap_rc" -eq 11 ] || [ "$ap_rc" -eq 12 ]; then
                                        wiz_abort_msg="Cancelled."
                                        wiz_abort_rc=0
                                        step="ABORT"
                                        break
                                    elif [ "$ap_rc" -ne 0 ]; then
                                        wiz_abort_rc="$ap_rc"
                                        step="ABORT"
                                        break
                                    fi
                                    provider="$__COPYET_EC_PROV"
                                    source_ref="$__COPYET_EC_SRC"
                                    manager="$__COPYET_EC_MGR"
                                    break
                                    ;;
                                *)
                                    __copyet_ui_err "Enter 'y', 'n', or '0' to go back."
                                    ;;
                            esac
                        done
                        [ "$step" = "ABORT" ] && break
                        [ "$ap_reask" -eq 1 ] && continue
                        if [ "$ap_back" -eq 1 ]; then
                            step="${step_hist[$((${#step_hist[@]} - 1))]}"
                            unset "step_hist[$((${#step_hist[@]} - 1))]"
                            continue
                        fi
                    fi

                    step_hist+=("adopt_provider")
                    if [ "$is_global" -eq 1 ] && [ -z "$pre_cat" ]; then
                        step="category"
                    else
                        step="mod_name"
                    fi
                    ;;

                category)
                    local cat_rc=0
                    __copyet_registry_pick_global_cat_interactive "create" "Back" "__copyet_create_cat_redraw_cb" "$global_cat" || cat_rc=$?
                    if [ "$cat_rc" -eq 10 ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    elif [ "$cat_rc" -eq 11 ] || [ "$cat_rc" -eq 12 ]; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    elif [ "$cat_rc" -ne 0 ]; then
                        wiz_abort_rc="$cat_rc"
                        break
                    fi
                    global_cat="$__COPYET_PICKED_GLOBAL_CAT"
                    step_hist+=("category")
                    step="mod_name"
                    ;;

                mod_name)
                    __copyet_create_render_step "Module name"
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
                            local ex_total="${#__COPYET_SCAN_IDS[@]}"
                            local ex_limit="$ex_total"
                            [ "$ex_limit" -gt 12 ] && ex_limit=12
                            local ex_idx=0 ex_lbl="" ex_type="" ex_max_w=18
                            local ex_labels=() ex_types=()

                            for ((ex_idx = 0; ex_idx < ex_limit; ex_idx++)); do
                                ex_lbl="${__COPYET_SCAN_IDS[$ex_idx]}"
                                [ "${__COPYET_SCAN_IS_DEFAULT[$ex_idx]:-0}" -eq 1 ] && ex_lbl="${ex_lbl} (D)"
                                ex_type=""
                                if __copyet_mod_read_meta "${__COPYET_SCAN_FILES[$ex_idx]}" 2>/dev/null; then
                                    ex_type="$__COPYET_META_TYPE"
                                fi
                                [ "${#ex_lbl}" -gt "$ex_max_w" ] && ex_max_w="${#ex_lbl}"
                                ex_labels+=("$ex_lbl")
                                ex_types+=("$ex_type")
                            done

                            printf '\n'
                            __copyet_ui_header "Existing modules (${ex_total}):"
                            for ((ex_idx = 0; ex_idx < ex_limit; ex_idx++)); do
                                if [ -n "${ex_types[$ex_idx]}" ]; then
                                    printf '|   %-*s  %s\n' "$ex_max_w" "${ex_labels[$ex_idx]}" \
                                        "$(__copyet_ui_type_badge "${ex_types[$ex_idx]}")"
                                else
                                    printf '|   %s\n' "${ex_labels[$ex_idx]}"
                                fi
                            done
                            if [ "$ex_total" -gt "$ex_limit" ]; then
                                printf '|   %s... (+%d more)%s\n' \
                                    "${__COPYET_C_DIM:-}" "$((ex_total - ex_limit))" "${__COPYET_C_RESET:-}"
                            fi
                        fi
                    fi

                    printf '\n'
                    if [ -n "$mod_name" ]; then
                        __copyet_ui_nav_line "sub" "(Enter to keep '${mod_name}')"
                    else
                        __copyet_ui_nav_line "sub"
                    fi

                    local mn_in="" mn_back=0
                    local mn_prompt="Module name (e.g., myenv or app/1.0): "
                    [ -n "$mod_name" ] && mn_prompt="Module name [${mod_name}]: "
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read mn_in "$mn_prompt" 1; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        mn_in="$(__copyet_mod_trim "$mn_in")"
                        if [ "$mn_in" = "0" ]; then
                            mn_back=1
                            break
                        fi
                        if [ -z "$mn_in" ]; then
                            if [ -n "$mod_name" ]; then
                                mn_in="$mod_name"
                            else
                                __copyet_ui_err "Module name is required. Please enter a name."
                                continue
                            fi
                        fi

                        if ! __copyet_mod_validate_id "$mn_in" 1; then
                            __copyet_ui_err "Invalid module name '${mn_in}': $(__copyet_mod_invalid_reason "$mn_in" "module")."
                            continue
                        fi

                        local chk_base="" chk_ver="" chk_file=""
                        case "$mn_in" in
                            */*)
                                chk_base="${mn_in%%/*}"
                                chk_ver="${mn_in#*/}"
                                chk_file="${check_root}/${chk_base}/${chk_ver}.copyet"
                                if [ -f "${check_root}/${chk_base}.copyet" ]; then
                                    __copyet_ui_err "Collision: flat module '${chk_base}.copyet' already exists under ${check_root}. Choose a different name or promote it with 'pyet manage rename'."
                                    continue
                                fi
                                ;;
                            *)
                                chk_base="$mn_in"
                                chk_file="${check_root}/${mn_in}.copyet"
                                if [ -d "${check_root}/${chk_base}" ]; then
                                    __copyet_ui_err "Collision: versioned folder '${chk_base}/' already exists under ${check_root}. Use '${chk_base}/<version>' instead."
                                    continue
                                fi
                                ;;
                        esac

                        if [ -e "$chk_file" ] && [ "$force" -eq 0 ]; then
                            __copyet_ui_err "Module '${mn_in}' already exists (${chk_file}). Choose another name or re-run with --force."
                            continue
                        fi
                        mod_name="$mn_in"
                        if [[ "$mod_name" != */* ]]; then
                            set_default=0
                        fi
                        break
                    done
                    [ "$step" = "ABORT" ] && break
                    if [ "$mn_back" -eq 1 ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    fi
                    step_hist+=("mod_name")
                    if [ "$mode" = "create" ]; then
                        step="storage"
                    else
                        step="tags"
                    fi
                    ;;

                storage)
                    __copyet_create_render_step "Storage location"
                    local preview_path="" display_path="" preview_gbase=""
                    if [ "$is_global" -eq 1 ] && [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
                        preview_gbase="$(__copyet_create_global_storage_base)"
                    fi
                    preview_path="$(__copyet_create_default_target_path "$mod_type" "$mod_name" "$is_global" "$preview_gbase")"
                    display_path="$(__copyet_create_tilde_path "$preview_path")"

                    printf '\n'
                    __copyet_ui_info "Environment storage location:"
                    __copyet_ui_info "(1) Default: ${display_path}"
                    if [ "$storage_mode" = "custom" ] && [ -n "$custom_target_path" ]; then
                        __copyet_ui_info "(2) Custom path  (current: $(__copyet_create_tilde_path "$custom_target_path"))"
                    else
                        __copyet_ui_info "(2) Custom path"
                    fi
                    __copyet_ui_nav_line "sub"

                    local path_sel="" st_done=0
                    while [ "$st_done" -eq 0 ]; do
                        printf '\n'
                        if ! __copyet_ui_read path_sel "Select [0-2] (default 1): " 0; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        path_sel="$(__copyet_mod_trim "$path_sel")"
                        [ -n "$path_sel" ] || path_sel="1"
                        case "${path_sel,,}" in
                            0|back)
                                step="${step_hist[$((${#step_hist[@]} - 1))]}"
                                unset "step_hist[$((${#step_hist[@]} - 1))]"
                                st_done=2
                                ;;
                            1)
                                storage_mode="default"
                                custom_target_path=""
                                target_path=""
                                st_done=1
                                ;;
                            2)
                                local cpath_in=""
                                local cpath_prompt="Custom path ('0' to go back): "
                                [ -n "$custom_target_path" ] && cpath_prompt="Custom path [${custom_target_path}]: "
                                printf '\n'
                                if ! __copyet_ui_read cpath_in "$cpath_prompt" 1; then
                                    wiz_abort_msg="Cancelled."
                                    wiz_abort_rc=0
                                    step="ABORT"
                                    break
                                fi
                                cpath_in="$(__copyet_mod_trim "$cpath_in")"
                                [ "$cpath_in" = "0" ] && continue
                                if [ -z "$cpath_in" ]; then
                                    if [ -n "$custom_target_path" ]; then
                                        cpath_in="$custom_target_path"
                                    else
                                        __copyet_ui_err "Custom path cannot be empty (or enter '0' to go back)."
                                        continue
                                    fi
                                fi
                                storage_mode="custom"
                                custom_target_path="$cpath_in"
                                target_path="$cpath_in"
                                st_done=1
                                ;;
                            *)
                                __copyet_ui_err "Invalid choice '${path_sel}': enter 1, 2, or '0' to go back."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    [ "$st_done" -eq 2 ] && continue
                    step_hist+=("storage")
                    step="tags"
                    ;;

                tags)
                    __copyet_create_render_step "Tags"
                    printf '\n'
                    if [ -n "$tags" ]; then
                        __copyet_ui_nav_line "sub" "(Enter to keep, '-' to clear)"
                    else
                        __copyet_ui_nav_line "sub" "(Enter to skip)"
                    fi
                    local tags_in=""
                    local tags_prompt="Optional tags (comma-separated, Enter to skip): "
                    [ -n "$tags" ] && tags_prompt="Optional tags [${tags}]: "
                    printf '\n'
                    if ! __copyet_ui_read tags_in "$tags_prompt" 1; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    fi
                    tags_in="$(__copyet_mod_trim "$tags_in")"
                    if [ "$tags_in" = "0" ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    elif [ "$tags_in" = "-" ]; then
                        tags=""
                    elif [ -n "$tags_in" ]; then
                        tags="$tags_in"
                    fi
                    step_hist+=("tags")
                    step="info"
                    ;;

                info)
                    __copyet_create_render_step "Description"
                    printf '\n'
                    if [ -n "$info_text" ]; then
                        __copyet_ui_nav_line "sub" "(Enter to keep, '-' to clear)"
                    else
                        __copyet_ui_nav_line "sub" "(Enter to skip)"
                    fi
                    local info_in=""
                    local info_prompt="Short description (optional, Enter to skip): "
                    [ -n "$info_text" ] && info_prompt="Short description [${info_text}]: "
                    printf '\n'
                    if ! __copyet_ui_read info_in "$info_prompt" 1; then
                        wiz_abort_msg="Cancelled."
                        wiz_abort_rc=0
                        break
                    fi
                    info_in="$(__copyet_mod_trim "$info_in")"
                    if [ "$info_in" = "0" ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    elif [ "$info_in" = "-" ]; then
                        info_text=""
                    elif [ -n "$info_in" ]; then
                        info_text="$info_in"
                    fi
                    step_hist+=("info")
                    if [[ "$mod_name" == */* ]]; then
                        step="set_default"
                    else
                        step="review"
                    fi
                    ;;

                set_default)
                    __copyet_create_render_step "Default version"
                    printf '\n'
                    __copyet_ui_nav_line "sub"
                    local def_hint="[y/N]" def_cur="n"
                    if [ "$set_default" -eq 1 ]; then
                        def_hint="[Y/n]"
                        def_cur="y"
                    fi
                    local def_in="" def_back=0
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read def_in "Set as default version for '${mod_name%%/*}'? ${def_hint}: " 0; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        def_in="$(__copyet_mod_trim "$def_in")"
                        case "${def_in,,}" in
                            0|back)
                                def_back=1
                                break
                                ;;
                            "")
                                [ "$def_cur" = "y" ] && set_default=1 || set_default=0
                                break
                                ;;
                            y|yes)
                                set_default=1
                                break
                                ;;
                            n|no)
                                set_default=0
                                break
                                ;;
                            *)
                                __copyet_ui_err "Enter 'y', 'n', or '0' to go back."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    if [ "$def_back" -eq 1 ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    fi
                    step_hist+=("set_default")
                    step="review"
                    ;;

                review)
                    __copyet_create_render_step "Review & Confirm"
                    local verb="create"
                    if [ "$mode" = "adopt" ]; then
                        verb="adopt"
                    elif [ "$mod_type" = "apptainer" ]; then
                        verb="pull & register"
                    else
                        verb="create & register"
                    fi

                    printf '\n'
                    __copyet_ui_info "(1) Confirm & ${verb}"
                    __copyet_ui_nav_line "sub"

                    local rev_in="" rev_back=0
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read rev_in "Proceed [0-1] (default 1, or '0' to edit): " 0; then
                            wiz_abort_msg="Cancelled."
                            wiz_abort_rc=0
                            step="ABORT"
                            break
                        fi
                        rev_in="$(__copyet_mod_trim "$rev_in")"
                        [ -n "$rev_in" ] || rev_in="1"
                        case "${rev_in,,}" in
                            1|y|yes)
                                wiz_done=1
                                break
                                ;;
                            0|back|n|no)
                                rev_back=1
                                break
                                ;;
                            *)
                                __copyet_ui_err "Enter 1 to proceed, or '0' to go back."
                                ;;
                        esac
                    done
                    [ "$step" = "ABORT" ] && break
                    if [ "$rev_back" -eq 1 ]; then
                        step="${step_hist[$((${#step_hist[@]} - 1))]}"
                        unset "step_hist[$((${#step_hist[@]} - 1))]"
                        continue
                    fi
                    ;;
            esac
        done

        # Always exit Alt-screen before running external build/pull tools or returning!
        __copyet_ui_alt_leave
        __copyet_create_cleanup_wizard_vars

        if [ "$wiz_done" -ne 1 ]; then
            if __copyet_ui_was_interrupted; then
                __copyet_ui_clear_interrupted
                __copyet_ui_info "Cancelled."
                return 0
            fi
            [ -n "$wiz_abort_msg" ] && __copyet_ui_info "$wiz_abort_msg"
            return "$wiz_abort_rc"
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

    if [ "$is_global" -eq 1 ]; then
        __copyet_registry_ensure_in_modulepath "$mod_root"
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
