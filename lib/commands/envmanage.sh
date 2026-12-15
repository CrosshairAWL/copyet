# shellcheck shell=bash
# Manage existing .copyet modules (rename, set-default, edit, delete) with
# symlink maintenance, shared-target scans, and safe underlying target handling.

__copyet_envmanage_usage() {
    __copyet_ui_header "Usage: pyet envmanage <action> [args] [options]"
    cat <<'EOF'

Run with no arguments for the interactive menu, or invoke an action directly:

Actions:
  rename <old> <new> [--rename-target]     Rename/promote module (updates default symlink)
  set-default <name>/<ver>                 Point <name>/default -> <ver>.copyet
  edit <mod> [--editor | field flags]      Edit fields interactively, via flags, or $EDITOR
  delete <mod> [--module-only|--delete-target]
                                           Delete module (and optionally underlying target)

Common Options:
  --global [category]    Operate on global module root (requires write permission)
  -y, --yes              Skip interactive confirmation prompts
  -h, --help             Show this help message

Edit Field Flags (non-interactive):
  --tags <t1,t2>         Replace [meta] tags
  --info <text>          Replace [info] description
  --provider <prov>      Update [runtime] provider
  --source <src>         Update [runtime] source
  --add-lmod <mod>       Add Lmod dependency
  --rm-lmod <mod>        Remove Lmod dependency
  --add-env <KEY=VAL>    Add or update [env] entry
  --rm-env <KEY>         Remove [env] entry
  --add-flag <line>      Add [flags] line
  --rm-flag <line>       Remove [flags] line
EOF
}

__copyet_envmanage_resolve_scope() {
    local is_global="$1"
    local global_cat="$2"

    __COPYET_EM_ROOT=""

    if [ "$is_global" -eq 1 ]; then
        if [ -z "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
            __copyet_ui_err "COPYET_GLOBAL_MODULES_DIR is not configured; cannot use --global."
            return 1
        fi
        [ -n "$global_cat" ] || global_cat="${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}"
        if ! __copyet_mod_validate_segment "$global_cat" 0; then
            __copyet_ui_err "Invalid global category: '${global_cat}'"
            return 2
        fi
        __COPYET_EM_ROOT="${__COPYET_CFG_GLOBAL_MODULES_DIR}/${global_cat}"
        if [ ! -d "$__COPYET_EM_ROOT" ]; then
            __copyet_ui_err "Global module category does not exist: ${__COPYET_EM_ROOT}"
            return 1
        fi
        if [ ! -w "$__COPYET_EM_ROOT" ]; then
            __copyet_ui_err "No write permission to global module root: ${__COPYET_EM_ROOT}"
            return 1
        fi
    else
        __COPYET_EM_ROOT="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"
    fi
    return 0
}

__copyet_envmanage_mod_file() {
    local root="$1"
    local mod_id="$2"

    case "$mod_id" in
        */*)
            printf '%s/%s/%s.copyet' "$root" "${mod_id%%/*}" "${mod_id#*/}"
            ;;
        *)
            printf '%s/%s.copyet' "$root" "$mod_id"
            ;;
    esac
}

__copyet_envmanage_set_default_link() {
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

# Scans all .copyet files under scope_root for references to target_path (excluding exclude_file).
# Populates __COPYET_EM_SHARED_REFS.
__copyet_envmanage_find_shared_refs() {
    local scope_root="$1"
    local target_path="$2"
    local exclude_file="$3"
    local f="" norm_target="" norm_exclude="" norm_f=""

    __COPYET_EM_SHARED_REFS=()
    [ -n "$target_path" ] && [ -d "$scope_root" ] || return 0

    norm_target="$(__copyet_registry_norm_dir "$target_path")"
    norm_exclude="$exclude_file"

    while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ -f "$f" ] && [ -r "$f" ] || continue
        [ "$f" = "$norm_exclude" ] && continue

        local line="" ep=""
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                env_path*=*)
                    ep="$(__copyet_mod_trim "${line#*=}")"
                    ep="$(__copyet_mod_strip_inline_comment "$ep")"
                    ep="$(__copyet_mod_expand_path "$ep")"
                    norm_f="$(__copyet_registry_norm_dir "$ep")"
                    if [ "$norm_f" = "$norm_target" ]; then
                        __COPYET_EM_SHARED_REFS+=("$f")
                    fi
                    break
                    ;;
            esac
        done < "$f"
    done < <(find "$scope_root" -maxdepth 2 -type f -name '*.copyet' 2>/dev/null | LC_ALL=C sort)
    return 0
}

__copyet_envmanage_cleanup_empty_dir() {
    local mod_dir="$1"
    [ -d "$mod_dir" ] || return 0

    # Remove dangling default symlink if present
    if [ -L "${mod_dir}/default" ]; then
        local def_rc=0
        __copyet_registry_default_target "$mod_dir" >/dev/null || def_rc=$?
        if [ "$def_rc" -eq 2 ]; then
            rm -f "${mod_dir}/default"
        fi
    fi

    # Remove directory if completely empty
    local remaining=""
    remaining="$(find "$mod_dir" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1 || true)"
    if [ -z "$remaining" ]; then
        rmdir "$mod_dir" 2>/dev/null || true
    fi
}

__copyet_envmanage_safe_delete_path() {
    local p="$1"
    local norm="" home_norm=""

    [ -n "$p" ] || return 1
    norm="$(__copyet_registry_norm_dir "$p")"
    home_norm="$(__copyet_registry_norm_dir "${HOME:-}")"

    case "$norm" in
        "/"|"/home"|"/root"|"/usr"|"/etc"|"/var"|"/tmp"|"/opt"|"/share")
            __copyet_ui_err "Refusing to delete protected system path: '${norm}'"
            return 1
            ;;
    esac
    if [ -n "$home_norm" ] && [ "$norm" = "$home_norm" ]; then
        __copyet_ui_err "Refusing to delete HOME directory: '${norm}'"
        return 1
    fi

    rm -rf -- "$norm"
}

# --- Action: set-default ---

__copyet_envmanage_set_default() {
    local scope_root="$1"
    local mod_id="$2"

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet envmanage set-default <name>/<version>"
        return 2
    fi

    case "$mod_id" in
        */*) ;;
        *)
            __copyet_ui_err "set-default requires a versioned module '<name>/<version>' (got '${mod_id}')."
            return 2
            ;;
    esac

    if ! __copyet_mod_validate_id "$mod_id" 0; then
        __copyet_ui_err "Invalid module identifier: '${mod_id}'"
        return 2
    fi

    local base="${mod_id%%/*}"
    local ver="${mod_id#*/}"
    local mod_file="${scope_root}/${base}/${ver}.copyet"

    if [ ! -f "$mod_file" ]; then
        __copyet_ui_err "Module not found in ${scope_root}: '${mod_id}'"
        return 1
    fi

    if ! __copyet_envmanage_set_default_link "${scope_root}/${base}" "$ver"; then
        __copyet_ui_err "Failed to update default symlink in ${scope_root}/${base}"
        return 1
    fi

    __copyet_ui_ok "Default for '${base}' set to '${ver}' (${scope_root}/${base}/default -> ${ver}.copyet)"
    return 0
}

# --- Action: rename ---

__copyet_envmanage_rename() {
    local scope_root="$1"
    local old_id="$2"
    local new_id="$3"
    local rename_target="$4"
    local auto_yes="$5"

    if [ -z "$old_id" ] || [ -z "$new_id" ]; then
        __copyet_ui_err "Usage: pyet envmanage rename <old> <new> [--rename-target]"
        return 2
    fi

    if ! __copyet_mod_validate_id "$old_id" 0; then
        __copyet_ui_err "Invalid source module identifier: '${old_id}'"
        return 2
    fi
    if ! __copyet_mod_validate_id "$new_id" 1; then
        __copyet_ui_err "Invalid or reserved target module identifier: '${new_id}'"
        return 2
    fi
    if [ "$old_id" = "$new_id" ]; then
        __copyet_ui_err "Source and destination module names are identical: '${old_id}'"
        return 2
    fi

    local old_file new_file
    old_file="$(__copyet_envmanage_mod_file "$scope_root" "$old_id")"
    new_file="$(__copyet_envmanage_mod_file "$scope_root" "$new_id")"

    if [ ! -f "$old_file" ]; then
        __copyet_ui_err "Module not found in ${scope_root}: '${old_id}'"
        return 1
    fi
    if [ -e "$new_file" ]; then
        __copyet_ui_err "Destination module already exists: ${new_file}"
        return 1
    fi

    local old_is_ver=0 new_is_ver=0
    local old_base="$old_id" old_ver=""
    local new_base="$new_id" new_ver=""

    if [[ "$old_id" == */* ]]; then
        old_is_ver=1
        old_base="${old_id%%/*}"
        old_ver="${old_id#*/}"
    fi
    if [[ "$new_id" == */* ]]; then
        new_is_ver=1
        new_base="${new_id%%/*}"
        new_ver="${new_id#*/}"
    fi

    # Collision checks (allowing flat->versioned promotion of the SAME base name)
    if [ "$new_is_ver" -eq 1 ]; then
        if [ -f "${scope_root}/${new_base}.copyet" ] && ! { [ "$old_is_ver" -eq 0 ] && [ "$old_base" = "$new_base" ]; }; then
            __copyet_ui_err "Collision: flat module '${new_base}.copyet' exists in ${scope_root}."
            return 1
        fi
    else
        if [ -d "${scope_root}/${new_base}" ]; then
            if [ "$old_is_ver" -eq 1 ] && [ "$old_base" = "$new_base" ]; then
                local other_count
                other_count="$(find "${scope_root}/${old_base}" -mindepth 1 -maxdepth 1 -type f -name '*.copyet' ! -name "${old_ver}.copyet" 2>/dev/null | wc -l)"
                if [ "$other_count" -gt 0 ]; then
                    __copyet_ui_err "Cannot demote '${old_id}' to flat '${new_id}': other versions exist in '${old_base}/'."
                    return 1
                fi
            else
                __copyet_ui_err "Collision: versioned folder '${new_base}/' exists in ${scope_root}."
                return 1
            fi
        fi
    fi

    # Read module metadata before moving
    if ! __copyet_mod_read "$old_file"; then
        __copyet_ui_err "Failed to read module '${old_id}': ${__COPYET_MOD_ERROR}"
        return 1
    fi

    # Check whether old version was the active `default` symlink target
    local was_default=0
    if [ "$old_is_ver" -eq 1 ]; then
        local cur_def=""
        cur_def="$(__copyet_registry_default_target "${scope_root}/${old_base}" 2>/dev/null || true)"
        if [ "$cur_def" = "$old_ver" ]; then
            was_default=1
        fi
    fi

    # Optional underlying target rename
    local updated_env_path=""
    if [ "$rename_target" -eq 1 ]; then
        local old_target="$__COPYET_MOD_ENV_PATH"
        local target_dir="" new_slug="${new_id//\//_}"
        target_dir="$(dirname -- "$old_target")"

        __copyet_envmanage_find_shared_refs "$scope_root" "$old_target" "$old_file"
        if [ "${#__COPYET_EM_SHARED_REFS[@]}" -gt 0 ]; then
            __copyet_ui_warn "Other module(s) also reference '${old_target}': ${__COPYET_EM_SHARED_REFS[*]}"
        fi

        case "$__COPYET_MOD_TYPE" in
            venv)
                __copyet_ui_warn "Refusing to move Python venv directory (moving breaks hardcoded shebangs/VIRTUAL_ENV); renaming module file only."
                ;;
            apptainer)
                local ext="" new_target=""
                case "$old_target" in
                    *.sif)  ext=".sif" ;;
                    *.simg) ext=".simg" ;;
                esac
                new_target="${target_dir}/${new_slug}${ext}"
                if [ ! -e "$old_target" ]; then
                    __copyet_ui_warn "Underlying image not found at '${old_target}'; renaming module file only."
                elif [ -e "$new_target" ]; then
                    __copyet_ui_err "Destination image path already exists: '${new_target}'"
                    return 1
                else
                    mv -- "$old_target" "$new_target" || {
                        __copyet_ui_err "Failed to move image '${old_target}' -> '${new_target}'"
                        return 1
                    }
                    updated_env_path="$new_target"
                    __copyet_ui_ok "Renamed container image: ${old_target} -> ${new_target}"
                fi
                ;;
            conda)
                local new_target="${target_dir}/${new_slug}"
                __copyet_ui_warn "Conda target rename clones and removes the environment (slow; temporarily uses 2x disk)."
                local proceed=0
                if [ "$auto_yes" -eq 1 ]; then
                    proceed=1
                elif __copyet_ui_confirm "Proceed with Conda target rename (${old_target} -> ${new_target})?" "n"; then
                    proceed=1
                fi

                if [ "$proceed" -eq 1 ]; then
                    if [ -e "$new_target" ]; then
                        __copyet_ui_err "Destination Conda env path already exists: '${new_target}'"
                        return 1
                    fi
                    local root="${COPYET_ROOT:-}"
                    # shellcheck source=/dev/null
                    source "$root/lib/providers/conda_provider.sh" || return 1
                    local prov="$__COPYET_MOD_PROVIDER" src="$__COPYET_MOD_SOURCE" mgr="$__COPYET_MOD_MANAGER"
                    (
                        if [ "$prov" = "lmod" ] && { declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1; }; then
                            module load "$src" || return 1
                        fi
                        __copyet_conda_provider_locate "$prov" "$src" "$mgr" || return 1
                        [ -n "${__COPYET_CONDA_BIN:-}" ] || return 1
                        "$__COPYET_CONDA_BIN" rename -p "$old_target" "$new_target"
                    ) || {
                        __copyet_ui_err "Conda target rename failed; module was not renamed."
                        return 1
                    }
                    updated_env_path="$new_target"
                    __copyet_ui_ok "Renamed Conda environment: ${old_target} -> ${new_target}"
                else
                    __copyet_ui_info "Skipping Conda target rename; renaming module file only."
                fi
                ;;
        esac
    fi

    # Perform safe module file move (handles flat -> versioned same-name promotion cleanly)
    local tmp_stage
    tmp_stage="$(mktemp "${scope_root}/.copyet.rename.XXXXXX")" || {
        __copyet_ui_err "Cannot create temporary file in ${scope_root}"
        return 1
    }

    if [ -n "$updated_env_path" ]; then
        __COPYET_MOD_ENV_PATH="$updated_env_path"
        __COPYET_MOD_ENV_PATH_RAW="$updated_env_path"
        if ! __copyet_mod_write "$tmp_stage"; then
            rm -f -- "$tmp_stage"
            __copyet_ui_err "Failed to write updated module: ${__COPYET_MOD_ERROR}"
            return 1
        fi
        rm -f -- "$old_file"
    else
        mv -f -- "$old_file" "$tmp_stage" || {
            rm -f -- "$tmp_stage"
            __copyet_ui_err "Failed moving '${old_file}'"
            return 1
        }
    fi

    # Clean up old directory if demoting versioned -> flat with same base name
    if [ "$old_is_ver" -eq 1 ]; then
        if [ "$was_default" -eq 1 ] && ! { [ "$new_is_ver" -eq 1 ] && [ "$old_base" = "$new_base" ]; }; then
            rm -f "${scope_root}/${old_base}/default"
        fi
        __copyet_envmanage_cleanup_empty_dir "${scope_root}/${old_base}"
    fi

    mkdir -p "$(dirname -- "$new_file")" || {
        mv -f -- "$tmp_stage" "$old_file" 2>/dev/null || true
        __copyet_ui_err "Failed to create destination directory for '${new_file}'"
        return 1
    }

    mv -f -- "$tmp_stage" "$new_file" || {
        __copyet_ui_err "Failed to place renamed module at '${new_file}'"
        return 1
    }

    # Preserve default symlink when renaming version within the same module folder
    if [ "$was_default" -eq 1 ] && [ "$new_is_ver" -eq 1 ] && [ "$old_base" = "$new_base" ]; then
        __copyet_envmanage_set_default_link "${scope_root}/${new_base}" "$new_ver" || true
        __copyet_ui_ok "Updated default symlink: ${new_base}/default -> ${new_ver}.copyet"
    fi

    __copyet_ui_ok "Renamed module: ${old_id} -> ${new_id} (${new_file})"
    return 0
}

# --- Action: edit ---

__copyet_envmanage_edit() {
    local scope_root="$1"
    local mod_id="$2"
    local use_editor="$3"
    local has_cli_edits="$4"
    local set_tags="$5" new_tags="$6"
    local set_info="$7" new_info="$8"
    local new_prov="$9" new_src="${10}"
    shift 10

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet envmanage edit <module> [--editor | field flags]"
        return 2
    fi

    local mod_file
    mod_file="$(__copyet_envmanage_mod_file "$scope_root" "$mod_id")"
    if [ ! -f "$mod_file" ]; then
        __copyet_ui_err "Module not found in ${scope_root}: '${mod_id}'"
        return 1
    fi

    # Mode 1: $EDITOR with post-edit schema validation
    if [ "$use_editor" -eq 1 ]; then
        local ed="${VISUAL:-${EDITOR:-vi}}"
        local tmp_edit
        tmp_edit="$(mktemp "${scope_root}/.copyet.edit.XXXXXX")" || return 1
        cp "$mod_file" "$tmp_edit"

        if ! "$ed" "$tmp_edit"; then
            rm -f -- "$tmp_edit"
            __copyet_ui_err "Editor '${ed}' exited with an error; module unchanged."
            return 1
        fi

        if ! __copyet_mod_read "$tmp_edit" || ! __copyet_mod_validate; then
            rm -f -- "$tmp_edit"
            __copyet_ui_err "Validation failed after edit (${__COPYET_MOD_ERROR}); original module unchanged."
            return 1
        fi

        chmod 644 "$tmp_edit" 2>/dev/null || true
        mv -f -- "$tmp_edit" "$mod_file"
        __copyet_ui_ok "Updated and validated module: ${mod_file}"
        return 0
    fi

    if ! __copyet_mod_read "$mod_file"; then
        __copyet_ui_err "Failed to read module '${mod_id}': ${__COPYET_MOD_ERROR}"
        return 1
    fi

    # Mode 2: Non-interactive CLI field mutations
    if [ "$has_cli_edits" -eq 1 ]; then
        [ "$set_tags" -eq 1 ] && __copyet_mod_parse_tags "$new_tags"
        [ "$set_info" -eq 1 ] && __COPYET_MOD_INFO="$new_info"
        [ -n "$new_prov" ] && __COPYET_MOD_PROVIDER="$new_prov"
        [ -n "$new_src" ] && __COPYET_MOD_SOURCE="$new_src"

        local item="" k="" v="" idx=0
        if [ "${#__COPYET_EM_ADD_LMOD[@]}" -gt 0 ]; then
            for item in "${__COPYET_EM_ADD_LMOD[@]}"; do
                __COPYET_MOD_DEPS_LMOD+=("$item")
            done
        fi
        if [ "${#__COPYET_EM_RM_LMOD[@]}" -gt 0 ]; then
            local kept=()
            for item in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
                local drop=0 r=""
                for r in "${__COPYET_EM_RM_LMOD[@]}"; do
                    [ "$item" = "$r" ] && drop=1
                done
                [ "$drop" -eq 0 ] && kept+=("$item")
            done
            __COPYET_MOD_DEPS_LMOD=(${kept[@]+"${kept[@]}"})
        fi
        if [ "${#__COPYET_EM_ADD_ENV[@]}" -gt 0 ]; then
            for item in "${__COPYET_EM_ADD_ENV[@]}"; do
                k="${item%%=*}"
                v="${item#*=}"
                local replaced=0
                if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
                    for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                        if [ "${__COPYET_MOD_ENV_KEYS[$idx]}" = "$k" ]; then
                            __COPYET_MOD_ENV_RAW_VALS[$idx]="$v"
                            __COPYET_MOD_ENV_VALS[$idx]="$v"
                            replaced=1
                            break
                        fi
                    done
                fi
                if [ "$replaced" -eq 0 ]; then
                    __COPYET_MOD_ENV_KEYS+=("$k")
                    __COPYET_MOD_ENV_RAW_VALS+=("$v")
                    __COPYET_MOD_ENV_VALS+=("$v")
                fi
            done
        fi
        if [ "${#__COPYET_EM_RM_ENV[@]}" -gt 0 ]; then
            local kept_k=() kept_rv=() kept_v=()
            if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
                for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                    local drop=0 r=""
                    for r in "${__COPYET_EM_RM_ENV[@]}"; do
                        [ "${__COPYET_MOD_ENV_KEYS[$idx]}" = "$r" ] && drop=1
                    done
                    if [ "$drop" -eq 0 ]; then
                        kept_k+=("${__COPYET_MOD_ENV_KEYS[$idx]}")
                        kept_rv+=("${__COPYET_MOD_ENV_RAW_VALS[$idx]}")
                        kept_v+=("${__COPYET_MOD_ENV_VALS[$idx]}")
                    fi
                done
            fi
            __COPYET_MOD_ENV_KEYS=(${kept_k[@]+"${kept_k[@]}"})
            __COPYET_MOD_ENV_RAW_VALS=(${kept_rv[@]+"${kept_rv[@]}"})
            __COPYET_MOD_ENV_VALS=(${kept_v[@]+"${kept_v[@]}"})
        fi
        if [ "${#__COPYET_EM_ADD_FLAG[@]}" -gt 0 ]; then
            for item in "${__COPYET_EM_ADD_FLAG[@]}"; do
                __COPYET_MOD_FLAGS_LINES+=("$item")
            done
        fi
        if [ "${#__COPYET_EM_RM_FLAG[@]}" -gt 0 ]; then
            local kept_f=()
            if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
                for item in "${__COPYET_MOD_FLAGS_LINES[@]}"; do
                    local drop=0 r=""
                    for r in "${__COPYET_EM_RM_FLAG[@]}"; do
                        [ "$item" = "$r" ] && drop=1
                    done
                    [ "$drop" -eq 0 ] && kept_f+=("$item")
                done
            fi
            __COPYET_MOD_FLAGS_LINES=(${kept_f[@]+"${kept_f[@]}"})
        fi
    else
        # Mode 3: Interactive field editor
        local reply=""
        __copyet_ui_header "Editing module: ${mod_id}"
        printf '| Tags [%s] (Enter to keep): ' "${__COPYET_MOD_TAGS:-}"
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __copyet_mod_parse_tags "$reply"

        printf '| Info [%s] (Enter to keep): ' "${__COPYET_MOD_INFO:-}"
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __COPYET_MOD_INFO="$reply"

        printf '| Provider [%s] (Enter to keep): ' "${__COPYET_MOD_PROVIDER:-}"
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __COPYET_MOD_PROVIDER="$reply"

        printf '| Source [%s] (Enter to keep): ' "${__COPYET_MOD_SOURCE:-}"
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __COPYET_MOD_SOURCE="$reply"

        printf '| Add Lmod dep (Enter to skip): '
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __COPYET_MOD_DEPS_LMOD+=("$reply")

        printf '| Add env var KEY=VAL (Enter to skip): '
        IFS= read -r reply || reply=""
        if [[ "$reply" == *=* ]]; then
            __COPYET_MOD_ENV_KEYS+=("${reply%%=*}")
            __COPYET_MOD_ENV_RAW_VALS+=("${reply#*=}")
            __COPYET_MOD_ENV_VALS+=("${reply#*=}")
        fi

        printf '| Add container flag line (Enter to skip): '
        IFS= read -r reply || reply=""
        [ -n "$reply" ] && __COPYET_MOD_FLAGS_LINES+=("$reply")
    fi

    if ! __copyet_mod_write "$mod_file"; then
        __copyet_ui_err "Validation failed (${__COPYET_MOD_ERROR}); module unchanged."
        return 1
    fi

    __copyet_ui_ok "Updated module: ${mod_file}"
    return 0
}

# --- Action: delete ---

__copyet_envmanage_delete() {
    local scope_root="$1"
    local mod_id="$2"
    local delete_target="$3"
    local module_only="$4"
    local auto_yes="$5"

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet envmanage delete <module> [--module-only | --delete-target]"
        return 2
    fi
    if ! __copyet_mod_validate_id "$mod_id" 0; then
        __copyet_ui_err "Invalid module identifier: '${mod_id}'"
        return 2
    fi

    local mod_file
    mod_file="$(__copyet_envmanage_mod_file "$scope_root" "$mod_id")"
    if [ ! -f "$mod_file" ]; then
        __copyet_ui_err "Module not found in ${scope_root}: '${mod_id}'"
        return 1
    fi

    local env_path="" mod_type=""
    if __copyet_mod_read "$mod_file"; then
        env_path="$__COPYET_MOD_ENV_PATH"
        mod_type="$__COPYET_MOD_TYPE"
    fi

    if [ -n "$env_path" ]; then
        __copyet_envmanage_find_shared_refs "$scope_root" "$env_path" "$mod_file"
    else
        __COPYET_EM_SHARED_REFS=()
    fi

    if [ "${#__COPYET_EM_SHARED_REFS[@]}" -gt 0 ]; then
        __copyet_ui_warn "Target '${env_path}' is ALSO referenced by: ${__COPYET_EM_SHARED_REFS[*]}"
    fi

    local remove_target=0
    if [ "$delete_target" -eq 1 ]; then
        if [ "$auto_yes" -eq 0 ]; then
            if ! __copyet_ui_confirm "Delete module '${mod_id}' AND underlying ${mod_type:-target} '${env_path}'?" "n"; then
                __copyet_ui_info "Cancelled."
                return 0
            fi
        fi
        remove_target=1
    elif [ "$module_only" -eq 1 ]; then
        if [ "$auto_yes" -eq 0 ]; then
            if ! __copyet_ui_confirm "Delete module file '${mod_file}' (keeping target '${env_path}')?" "n"; then
                __copyet_ui_info "Cancelled."
                return 0
            fi
        fi
        remove_target=0
    else
        if [ "$auto_yes" -eq 1 ]; then
            remove_target=0
        else
            local del_choice=""
            __copyet_ui_header "Delete '${mod_id}' (${mod_file})"
            __copyet_ui_info "(1) Delete module file only (keep ${env_path:-target})"
            __copyet_ui_info "(2) Delete module file AND underlying target (${env_path:-none})"
            __copyet_ui_info "(3) Cancel"
            printf 'Select [1-3]: '
            IFS= read -r del_choice || return 0
            case "$del_choice" in
                1) remove_target=0 ;;
                2) remove_target=1 ;;
                *)
                    __copyet_ui_info "Cancelled."
                    return 0
                    ;;
            esac
        fi
    fi

    rm -f -- "$mod_file" || {
        __copyet_ui_err "Failed to remove module file: ${mod_file}"
        return 1
    }
    __copyet_ui_ok "Deleted module: ${mod_file}"

    # Clean dangling default symlink and empty version folder
    if [[ "$mod_id" == */* ]]; then
        local base="${mod_id%%/*}"
        __copyet_envmanage_cleanup_empty_dir "${scope_root}/${base}"
    fi

    if [ "$remove_target" -eq 1 ] && [ -n "$env_path" ]; then
        if [ -e "$env_path" ]; then
            if __copyet_envmanage_safe_delete_path "$env_path"; then
                __copyet_ui_ok "Deleted underlying target: ${env_path}"
            else
                return 1
            fi
        else
            __copyet_ui_warn "Underlying target already missing: ${env_path}"
        fi
    fi

    return 0
}

# --- Main CLI Parser ---

__copyet_cmd_envmanage() {
    local action=""
    local is_global=0 global_cat=""
    local auto_yes=0
    local rename_target=0
    local use_editor=0
    local delete_target=0 module_only=0
    local has_cli_edits=0
    local set_tags=0 new_tags=""
    local set_info=0 new_info=""
    local new_prov="" new_src=""
    local pos_args=()
    local arg=""

    __COPYET_EM_ADD_LMOD=()
    __COPYET_EM_RM_LMOD=()
    __COPYET_EM_ADD_ENV=()
    __COPYET_EM_RM_ENV=()
    __COPYET_EM_ADD_FLAG=()
    __COPYET_EM_RM_FLAG=()

    __copyet_require_registry || return 1

    # Interactive top-level menu when invoked with no arguments
    if [ "$#" -eq 0 ]; then
        local menu_sel="" m1="" m2=""
        __copyet_ui_header "copyet envmanage (user modules)"
        __copyet_ui_info "(1) rename       (2) set-default   (3) edit   (4) delete"
        printf 'Select action [1-4]: '
        IFS= read -r menu_sel || return 0
        case "$menu_sel" in
            1|rename)
                printf 'Current module name: '
                IFS= read -r m1 || return 0
                printf 'New module name: '
                IFS= read -r m2 || return 0
                __copyet_envmanage_resolve_scope 0 "" || return 1
                __copyet_envmanage_rename "$__COPYET_EM_ROOT" "$m1" "$m2" 0 0
                return $?
                ;;
            2|set-default)
                printf 'Versioned module (<name>/<ver>): '
                IFS= read -r m1 || return 0
                __copyet_envmanage_resolve_scope 0 "" || return 1
                __copyet_envmanage_set_default "$__COPYET_EM_ROOT" "$m1"
                return $?
                ;;
            3|edit)
                printf 'Module name to edit: '
                IFS= read -r m1 || return 0
                __copyet_envmanage_resolve_scope 0 "" || return 1
                __copyet_envmanage_edit "$__COPYET_EM_ROOT" "$m1" 0 0 0 "" 0 "" "" ""
                return $?
                ;;
            4|delete)
                printf 'Module name to delete: '
                IFS= read -r m1 || return 0
                __copyet_envmanage_resolve_scope 0 "" || return 1
                __copyet_envmanage_delete "$__COPYET_EM_ROOT" "$m1" 0 0 0
                return $?
                ;;
            *)
                __copyet_ui_err "Invalid action selection."
                return 1
                ;;
        esac
    fi

    case "$1" in
        -h|--help|help)
            __copyet_envmanage_usage
            return 0
            ;;
        rename|set-default|edit|delete)
            action="$1"
            shift
            ;;
        *)
            __copyet_ui_err "Unknown envmanage action: '$1' (expected rename | set-default | edit | delete)"
            return 2
            ;;
    esac

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_envmanage_usage
                return 0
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
            -y|--yes)
                auto_yes=1
                shift
                ;;
            --rename-target)
                rename_target=1
                shift
                ;;
            --editor)
                use_editor=1
                shift
                ;;
            --delete-target)
                delete_target=1
                shift
                ;;
            --module-only)
                module_only=1
                shift
                ;;
            --tags)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--tags requires a value"; return 2; }
                set_tags=1; new_tags="$2"; has_cli_edits=1
                shift 2
                ;;
            --info)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--info requires a value"; return 2; }
                set_info=1; new_info="$2"; has_cli_edits=1
                shift 2
                ;;
            --provider)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--provider requires a value"; return 2; }
                new_prov="$2"; has_cli_edits=1
                shift 2
                ;;
            --source)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--source requires a value"; return 2; }
                new_src="$2"; has_cli_edits=1
                shift 2
                ;;
            --add-lmod)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--add-lmod requires a module"; return 2; }
                __COPYET_EM_ADD_LMOD+=("$2"); has_cli_edits=1
                shift 2
                ;;
            --rm-lmod)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--rm-lmod requires a module"; return 2; }
                __COPYET_EM_RM_LMOD+=("$2"); has_cli_edits=1
                shift 2
                ;;
            --add-env)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--add-env requires KEY=VAL"; return 2; }
                case "$2" in
                    *=*) __COPYET_EM_ADD_ENV+=("$2"); has_cli_edits=1 ;;
                    *) __copyet_ui_err "Invalid --add-env (expected KEY=VAL): '$2'"; return 2 ;;
                esac
                shift 2
                ;;
            --rm-env)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--rm-env requires KEY"; return 2; }
                __COPYET_EM_RM_ENV+=("$2"); has_cli_edits=1
                shift 2
                ;;
            --add-flag)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--add-flag requires a flag line"; return 2; }
                __COPYET_EM_ADD_FLAG+=("$2"); has_cli_edits=1
                shift 2
                ;;
            --rm-flag)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--rm-flag requires a flag line"; return 2; }
                __COPYET_EM_RM_FLAG+=("$2"); has_cli_edits=1
                shift 2
                ;;
            -*)
                __copyet_ui_err "Unknown option for 'envmanage ${action}': $arg"
                return 2
                ;;
            *)
                pos_args+=("$arg")
                shift
                ;;
        esac
    done

    __copyet_envmanage_resolve_scope "$is_global" "$global_cat" || return $?

    case "$action" in
        set-default)
            __copyet_envmanage_set_default "$__COPYET_EM_ROOT" "${pos_args[0]:-}"
            ;;
        rename)
            __copyet_envmanage_rename "$__COPYET_EM_ROOT" "${pos_args[0]:-}" "${pos_args[1]:-}" "$rename_target" "$auto_yes"
            ;;
        edit)
            __copyet_envmanage_edit "$__COPYET_EM_ROOT" "${pos_args[0]:-}" "$use_editor" "$has_cli_edits" \
                "$set_tags" "$new_tags" "$set_info" "$new_info" "$new_prov" "$new_src"
            ;;
        delete)
            __copyet_envmanage_delete "$__COPYET_EM_ROOT" "${pos_args[0]:-}" "$delete_target" "$module_only" "$auto_yes"
            ;;
    esac
}
