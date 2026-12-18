# shellcheck shell=bash
# Manage existing .copyet modules (rename, set-default, edit, delete) with
# symlink maintenance, shared-target scans, and safe underlying target handling.

__copyet_manage_usage() {
    __copyet_ui_header "Usage: pyet manage <action> [args] [options]"
    cat <<'EOF'

Run with no arguments (or --global [category]) for the interactive menu, or invoke an action directly:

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
  --add-lmod <mod>          Add Lmod dependency
  --rm-lmod <mod>           Remove Lmod dependency
  --add-path-prepend <dir>  Add PATH prepend directory
  --add-path-append <dir>   Add PATH append directory
  --add-env <KEY=VAL>       Add or update [env] entry
  --rm-env <KEY>            Remove [env] entry
  --add-flag <line>         Add [flags] line
  --rm-flag <line>          Remove [flags] line
EOF
}

__copyet_manage_resolve_scope() {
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

__copyet_manage_mod_file() {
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

__copyet_manage_set_default_link() {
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
__copyet_manage_find_shared_refs() {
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

__copyet_manage_cleanup_empty_dir() {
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

__copyet_manage_safe_delete_path() {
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

# Removes a deleted Conda env path from ~/.conda/environments.txt if present.
__copyet_manage_clean_conda_registry() {
    local target="$1"
    local reg_file="${HOME:-}/.conda/environments.txt"
    local norm_target="" line="" norm_line="" tmp_reg="" changed=0

    [ -n "$target" ] && [ -f "$reg_file" ] && [ -w "$reg_file" ] || return 0
    norm_target="$(__copyet_registry_norm_dir "$target")"
    tmp_reg="$(mktemp "${reg_file}.tmp.XXXXXX" 2>/dev/null || true)"
    [ -n "$tmp_reg" ] || return 0

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        [ -n "$line" ] || continue
        norm_line="$(__copyet_registry_norm_dir "$line")"
        if [ "$norm_line" = "$norm_target" ]; then
            changed=1
            continue
        fi
        printf '%s\n' "$line" >> "$tmp_reg"
    done < "$reg_file"

    if [ "$changed" -eq 1 ]; then
        mv -f -- "$tmp_reg" "$reg_file" 2>/dev/null || rm -f -- "$tmp_reg"
    else
        rm -f -- "$tmp_reg"
    fi
    return 0
}

# --- Interactive Module Picker & Lmod Helpers ---

# Scans scope_root and prompts user to pick a module by number (or name).
# Populates __COPYET_EM_PICKED_MOD. Set only_versioned=1 to filter to <name>/<ver>.
__copyet_manage_pick_module_interactive() {
    local scope_root="$1"
    local only_versioned="${2:-0}"
    local is_global="${3:-0}"
    local back_label="${4:-Cancel}"
    local idx=0 id="" f="" mtype="" is_def=0
    local cand_ids=()
    local cand_labels=()
    local default_num=0
    local active_mod="${COPYET_ACTIVE_MODULE:-}"

    __COPYET_EM_PICKED_MOD=""

    if [ ! -d "$scope_root" ]; then
        __copyet_ui_err "No modules directory found at: ${scope_root}"
        return 1
    fi

    __copyet_registry_scan_root "$scope_root" >/dev/null 2>&1 || true
    if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
        for idx in "${!__COPYET_SCAN_IDS[@]}"; do
            id="${__COPYET_SCAN_IDS[$idx]}"
            f="${__COPYET_SCAN_FILES[$idx]}"
            is_def="${__COPYET_SCAN_IS_DEFAULT[$idx]:-0}"

            if [ "$only_versioned" -eq 1 ]; then
                case "$id" in
                    */*) ;;
                    *) continue ;;
                esac
            fi

            mtype=""
            if __copyet_mod_read_meta "$f" 2>/dev/null; then
                mtype="$__COPYET_META_TYPE"
            fi

            local label="$id"
            [ "$is_def" -eq 1 ] && label="${label} (D)"
            [ -n "$mtype" ] && label="${label}  $(__copyet_ui_type_badge "$mtype")"
            if [ -n "$active_mod" ] && [ "$id" = "$active_mod" ]; then
                label="${label}  ${__COPYET_C_GREEN:-}(active)${__COPYET_C_RESET:-}"
                default_num=$(( ${#cand_ids[@]} + 1 ))
            fi

            cand_ids+=("$id")
            cand_labels+=("$label")
        done
    fi

    if [ "${#cand_ids[@]}" -eq 0 ]; then
        if [ "$only_versioned" -eq 1 ]; then
            __copyet_ui_err "No versioned (<name>/<version>) modules found in ${scope_root}."
        else
            __copyet_ui_err "No modules found in ${scope_root} (create one with 'pyet create')."
        fi
        return 1
    fi

    local display_root="$scope_root"
    if [ -n "${HOME:-}" ] && [[ "$display_root" == "${HOME}/"* ]]; then
        local tilde='~'
        display_root="${tilde}/${display_root#"${HOME}/"}"
    fi

    printf '\n'
    if [ "$is_global" -eq 1 ]; then
        __copyet_ui_header "Global modules (${display_root}):"
    else
        __copyet_ui_header "Your modules (${display_root}):"
    fi
    for idx in "${!cand_ids[@]}"; do
        __copyet_ui_info "($((idx + 1))) ${cand_labels[$idx]}"
    done
    if [ "$back_label" = "Back" ]; then
        __copyet_ui_nav_line "sub"
    else
        __copyet_ui_nav_line "top"
    fi

    local choice="" prompt_str=""
    if [ "$default_num" -gt 0 ]; then
        prompt_str="Select module [0-${#cand_ids[@]}] (default ${default_num}, or type name): "
    else
        prompt_str="Select module [0-${#cand_ids[@]}] (or type name): "
    fi

    while true; do
        printf '\n'
        if ! __copyet_ui_read choice "$prompt_str" 0; then
            if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                return 12
            fi
            return 11
        fi
        choice="$(__copyet_mod_trim "$choice")"

        if [ -z "$choice" ]; then
            if [ "$default_num" -gt 0 ]; then
                choice="$default_num"
            else
                [ "$back_label" != "Back" ] && __copyet_ui_info "Cancelled."
                return 10
            fi
        fi

        case "${choice,,}" in
            0|back|cancel|exit|quit)
                [ "$back_label" != "Back" ] && __copyet_ui_info "Cancelled."
                return 10
                ;;
        esac

        if [[ "$choice" =~ ^[0-9]+$ ]]; then
            if [ "$choice" -lt 1 ] || [ "$choice" -gt "${#cand_ids[@]}" ]; then
                __copyet_ui_err "Invalid choice '${choice}': enter 1-${#cand_ids[@]}, or '0' to ${back_label,,}."
                continue
            fi
            __COPYET_EM_PICKED_MOD="${cand_ids[$((choice - 1))]}"
        else
            __COPYET_EM_PICKED_MOD="$choice"
        fi
        return 0
    done
    return 0
}

__copyet_manage_lmod_contains() {
    local needle="$1"
    local m=""
    if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
        for m in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
            [ "$m" = "$needle" ] && return 0
        done
    fi
    return 1
}

# Detects Lmod modules loaded in the caller's shell beyond what copyet loaded
# and beyond what is already in [deps] lmod / [runtime] source.
__copyet_manage_detect_extra_lmod() {
    local loaded_parts=()
    local m="" line=""
    __COPYET_EM_EXTRA_LMOD=()

    [ -n "${LOADEDMODULES:-}" ] || return 0
    IFS=':' read -r -a loaded_parts <<< "$LOADEDMODULES"
    [ "${#loaded_parts[@]}" -gt 0 ] || return 0

    for m in "${loaded_parts[@]}"; do
        [ -n "$m" ] || continue
        # Skip module's own Lmod provider
        if [ "${__COPYET_MOD_PROVIDER:-}" = "lmod" ] && [ "${__COPYET_MOD_SOURCE:-}" = "$m" ]; then
            continue
        fi
        # Skip already-listed [deps] lmod
        if __copyet_manage_lmod_contains "$m"; then
            continue
        fi
        # Skip Lmod modules already tracked by active copyet load
        local in_active=0
        if [ -n "${COPYET_ACTIVE_LMOD_LOADED:-}" ]; then
            while IFS= read -r line; do
                [ "$line" = "$m" ] && in_active=1
            done <<< "$COPYET_ACTIVE_LMOD_LOADED"
        fi
        [ "$in_active" -eq 1 ] && continue
        __COPYET_EM_EXTRA_LMOD+=("$m")
    done
    return 0
}

__copyet_manage_scan_lmod_avail() {
    local filter="${1:-.}"
    local line="" trimmed=""
    local -A seen=()
    __COPYET_EM_AVAIL_LMOD=()

    if ! declare -F module >/dev/null 2>&1 && ! command -v module >/dev/null 2>&1; then
        return 1
    fi

    while IFS= read -r line; do
        line="${line%$'\r'}"
        trimmed="${line#"${line%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        [ -n "$trimmed" ] || continue
        case "$trimmed" in
            *:|*/|*"No module"*|*"Use \"module"*) continue ;;
        esac
        if printf '%s\n' "$trimmed" | grep -Eqi "$filter" 2>/dev/null; then
            if [ -z "${seen[$trimmed]+x}" ]; then
                seen["$trimmed"]=1
                __COPYET_EM_AVAIL_LMOD+=("$trimmed")
            fi
        fi
    done < <(module -t avail 2>&1 || true)
    return 0
}

__copyet_manage_edit_lmod_menu() {
    local sub="" item="" idx=0 m=""
    while true; do
        __copyet_manage_detect_extra_lmod

        printf '\n'
        __copyet_ui_header "Lmod Dependencies"
        if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
            for idx in "${!__COPYET_MOD_DEPS_LMOD[@]}"; do
                __copyet_ui_info "  [$((idx + 1))] ${__COPYET_MOD_DEPS_LMOD[$idx]}"
            done
        else
            __copyet_ui_info "  <none>"
        fi

        if [ "${#__COPYET_EM_EXTRA_LMOD[@]}" -gt 0 ]; then
            local extra_str="" colored_m=""
            for m in "${__COPYET_EM_EXTRA_LMOD[@]}"; do
                colored_m="${__COPYET_C_GREEN:-}${m}${__COPYET_C_RESET:-}"
                [ -n "$extra_str" ] && extra_str="${extra_str}, ${colored_m}" || extra_str="$colored_m"
            done
            __copyet_ui_info "Detected newly loaded in this shell: ${extra_str}"
        fi

        printf '\n'
        __copyet_ui_info "(1) Import newly loaded Lmod modules from this shell"
        __copyet_ui_info "(2) Search & pick from available Lmod modules (module avail)"
        __copyet_ui_info "(3) Type module name(s) manually (space-separated)"
        __copyet_ui_info "(4) Remove an existing Lmod dependency"
        __copyet_ui_info "(0) Back"
        printf '\n'
        if ! __copyet_ui_read sub "Select [0-4] (default 0): " 0; then
            __copyet_ui_was_interrupted && return 12
            return 0
        fi
        sub="$(__copyet_mod_trim "$sub")"
        [ -n "$sub" ] || sub="0"

        case "$sub" in
            0) return 0 ;;
            1)
                if [ "${#__COPYET_EM_EXTRA_LMOD[@]}" -eq 0 ]; then
                    __copyet_ui_warn "No extra Lmod modules detected in current shell (run 'module load <mod>' first, or use option 2/3)."
                else
                    for m in "${__COPYET_EM_EXTRA_LMOD[@]}"; do
                        if ! __copyet_manage_lmod_contains "$m"; then
                            __COPYET_MOD_DEPS_LMOD+=("$m")
                            __copyet_ui_ok "Added Lmod dependency: ${m}"
                        fi
                    done
                fi
                ;;
            2)
                local flt="" picks="" p=""
                printf '\n'
                if ! __copyet_ui_read flt "Filter pattern (e.g. cuda, mpi, or Enter for all): " 1; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                flt="$(__copyet_mod_trim "$flt")"
                [ -n "$flt" ] || flt="."
                if ! __copyet_manage_scan_lmod_avail "$flt"; then
                    __copyet_ui_warn "Lmod 'module' command not available in this shell."
                    continue
                fi
                if [ "${#__COPYET_EM_AVAIL_LMOD[@]}" -eq 0 ]; then
                    __copyet_ui_warn "No Lmod modules matched '${flt}'."
                    continue
                fi
                local show_max=30
                local total="${#__COPYET_EM_AVAIL_LMOD[@]}"
                local limit="$total"
                [ "$limit" -gt "$show_max" ] && limit="$show_max"
                printf '\n'
                for ((idx = 0; idx < limit; idx++)); do
                    __copyet_ui_info "($((idx + 1))) ${__COPYET_EM_AVAIL_LMOD[$idx]}"
                done
                if [ "$total" -gt "$show_max" ]; then
                    __copyet_ui_info "... showing ${show_max} of ${total} matches (enter a narrower filter to see more)"
                fi
                printf '\n'
                if ! __copyet_ui_read picks "Select number(s) (space-separated, Enter to cancel): " 0; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                local pick_arr=()
                read -r -a pick_arr <<< "$picks"
                if [ "${#pick_arr[@]}" -gt 0 ]; then
                    for p in "${pick_arr[@]}"; do
                        if [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -ge 1 ] && [ "$p" -le "$limit" ]; then
                            m="${__COPYET_EM_AVAIL_LMOD[$((p - 1))]}"
                            if ! __copyet_manage_lmod_contains "$m"; then
                                __COPYET_MOD_DEPS_LMOD+=("$m")
                                __copyet_ui_ok "Added Lmod dependency: ${m}"
                            fi
                        else
                            __copyet_ui_warn "Ignored invalid selection: '${p}'"
                        fi
                    done
                fi
                ;;
            3)
                local manual_in=""
                printf '\n'
                if ! __copyet_ui_read manual_in "Lmod module(s) (space-separated, e.g. CUDA/12.4.0 OpenMPI/5.0): " 1; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                local man_arr=()
                read -r -a man_arr <<< "$manual_in"
                if [ "${#man_arr[@]}" -gt 0 ]; then
                    for m in "${man_arr[@]}"; do
                        [ -n "$m" ] || continue
                        if ! __copyet_manage_lmod_contains "$m"; then
                            __COPYET_MOD_DEPS_LMOD+=("$m")
                            __copyet_ui_ok "Added Lmod dependency: ${m}"
                        fi
                    done
                fi
                ;;
            4)
                if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -eq 0 ]; then
                    __copyet_ui_warn "No Lmod dependencies to remove."
                    continue
                fi
                local rm_num="" kept_m=()
                printf '\n'
                if ! __copyet_ui_read rm_num "Number to remove [1-${#__COPYET_MOD_DEPS_LMOD[@]}]: " 0; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                rm_num="$(__copyet_mod_trim "$rm_num")"
                if [[ ! "$rm_num" =~ ^[0-9]+$ ]] || [ "$rm_num" -lt 1 ] || [ "$rm_num" -gt "${#__COPYET_MOD_DEPS_LMOD[@]}" ]; then
                    __copyet_ui_warn "Invalid number."
                    continue
                fi
                local drop_idx=$((rm_num - 1))
                for idx in "${!__COPYET_MOD_DEPS_LMOD[@]}"; do
                    [ "$idx" -eq "$drop_idx" ] && continue
                    kept_m+=("${__COPYET_MOD_DEPS_LMOD[$idx]}")
                done
                __COPYET_MOD_DEPS_LMOD=(${kept_m[@]+"${kept_m[@]}"})
                __copyet_ui_ok "Removed Lmod dependency."
                ;;
            *)
                __copyet_ui_warn "Invalid choice: '${sub}'"
                ;;
        esac
    done
}

__copyet_manage_edit_path_menu() {
    local sub="" idx=0 p_in=""
    while true; do
        printf '\n'
        __copyet_ui_header "PATH Entries"
        local total_p=0
        if [ "${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}" -gt 0 ]; then
            for idx in "${!__COPYET_MOD_DEPS_PATH_PREPEND[@]}"; do
                total_p=$((total_p + 1))
                __copyet_ui_info "  [${total_p}] (prepend) ${__COPYET_MOD_DEPS_PATH_PREPEND[$idx]}"
            done
        fi
        if [ "${#__COPYET_MOD_DEPS_PATH_APPEND[@]}" -gt 0 ]; then
            for idx in "${!__COPYET_MOD_DEPS_PATH_APPEND[@]}"; do
                total_p=$((total_p + 1))
                __copyet_ui_info "  [${total_p}] (append)  ${__COPYET_MOD_DEPS_PATH_APPEND[$idx]}"
            done
        fi
        [ "$total_p" -eq 0 ] && __copyet_ui_info "  <none>"

        printf '\n'
        __copyet_ui_info "(1) Add path_prepend (higher priority; <TAB> completes paths)"
        __copyet_ui_info "(2) Add path_append  (fallback; <TAB> completes paths)"
        __copyet_ui_info "(3) Remove a PATH entry"
        __copyet_ui_info "(0) Back"
        printf '\n'
        if ! __copyet_ui_read sub "Select [0-3] (default 0): " 0; then
            __copyet_ui_was_interrupted && return 12
            return 0
        fi
        sub="$(__copyet_mod_trim "$sub")"
        [ -n "$sub" ] || sub="0"

        case "$sub" in
            0) return 0 ;;
            1|2)
                local kind="prepend"
                [ "$sub" -eq 2 ] && kind="append"
                while true; do
                    printf '\n'
                    if ! __copyet_ui_read p_in "Directory to ${kind} (e.g. \$HOME/bin; blank Enter to finish): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        break
                    fi
                    p_in="$(__copyet_mod_trim "$p_in")"
                    [ -n "$p_in" ] || break
                    if [ "$kind" = "prepend" ]; then
                        __COPYET_MOD_DEPS_PATH_PREPEND+=("$p_in")
                    else
                        __COPYET_MOD_DEPS_PATH_APPEND+=("$p_in")
                    fi
                    __copyet_ui_ok "Added path_${kind}: ${p_in}"
                done
                ;;
            3)
                if [ "$total_p" -eq 0 ]; then
                    __copyet_ui_warn "No PATH entries to remove."
                    continue
                fi
                local rm_num="" pre_cnt="${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}"
                printf '\n'
                if ! __copyet_ui_read rm_num "Number to remove [1-${total_p}]: " 0; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                rm_num="$(__copyet_mod_trim "$rm_num")"
                if [[ ! "$rm_num" =~ ^[0-9]+$ ]] || [ "$rm_num" -lt 1 ] || [ "$rm_num" -gt "$total_p" ]; then
                    __copyet_ui_warn "Invalid number."
                    continue
                fi
                local kept_p=()
                if [ "$rm_num" -le "$pre_cnt" ]; then
                    local drop_i=$((rm_num - 1))
                    for idx in "${!__COPYET_MOD_DEPS_PATH_PREPEND[@]}"; do
                        [ "$idx" -eq "$drop_i" ] && continue
                        kept_p+=("${__COPYET_MOD_DEPS_PATH_PREPEND[$idx]}")
                    done
                    __COPYET_MOD_DEPS_PATH_PREPEND=(${kept_p[@]+"${kept_p[@]}"})
                else
                    local drop_i=$((rm_num - pre_cnt - 1))
                    for idx in "${!__COPYET_MOD_DEPS_PATH_APPEND[@]}"; do
                        [ "$idx" -eq "$drop_i" ] && continue
                        kept_p+=("${__COPYET_MOD_DEPS_PATH_APPEND[$idx]}")
                    done
                    __COPYET_MOD_DEPS_PATH_APPEND=(${kept_p[@]+"${kept_p[@]}"})
                fi
                __copyet_ui_ok "Removed PATH entry."
                ;;
            *)
                __copyet_ui_warn "Invalid choice: '${sub}'"
                ;;
        esac
    done
}

__copyet_manage_edit_env_menu() {
    local sub="" idx=0 kv="" k="" v=""
    while true; do
        printf '\n'
        __copyet_ui_header "Environment Variables ([env])"
        if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
            for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                __copyet_ui_info "  [$((idx + 1))] ${__COPYET_MOD_ENV_KEYS[$idx]} = ${__COPYET_MOD_ENV_RAW_VALS[$idx]:-${__COPYET_MOD_ENV_VALS[$idx]:-}}"
            done
        else
            __copyet_ui_info "  <none>"
        fi

        printf '\n'
        __copyet_ui_info "(1) Add / update env variable(s) (KEY=VALUE)"
        __copyet_ui_info "(2) Remove an env variable"
        __copyet_ui_info "(0) Back"
        printf '\n'
        if ! __copyet_ui_read sub "Select [0-2] (default 0): " 0; then
            __copyet_ui_was_interrupted && return 12
            return 0
        fi
        sub="$(__copyet_mod_trim "$sub")"
        [ -n "$sub" ] || sub="0"

        case "$sub" in
            0) return 0 ;;
            1)
                while true; do
                    printf '\n'
                    if ! __copyet_ui_read kv "KEY=VALUE (e.g. HF_HOME=\$HOME/.cache/hf; blank Enter to finish): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        break
                    fi
                    kv="$(__copyet_mod_trim "$kv")"
                    [ -n "$kv" ] || break
                    case "$kv" in
                        *=*)
                            k="$(__copyet_mod_trim "${kv%%=*}")"
                            v="${kv#*=}"
                            if [[ ! "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
                                __copyet_ui_err "Invalid env var key: '${k}' (must match [A-Za-z_][A-Za-z0-9_]*)."
                                continue
                            fi
                            local replaced=0
                            if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
                                for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                                    if [ "${__COPYET_MOD_ENV_KEYS[$idx]}" = "$k" ]; then
                                        __COPYET_MOD_ENV_RAW_VALS[idx]="$v"
                                        __COPYET_MOD_ENV_VALS[idx]="$v"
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
                            __copyet_ui_ok "Set ${k}=${v}"
                            ;;
                        *)
                            __copyet_ui_err "Expected KEY=VALUE format (got '${kv}')."
                            ;;
                    esac
                done
                ;;
            2)
                if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -eq 0 ]; then
                    __copyet_ui_warn "No env variables to remove."
                    continue
                fi
                local rm_num=""
                printf '\n'
                if ! __copyet_ui_read rm_num "Number to remove [1-${#__COPYET_MOD_ENV_KEYS[@]}]: " 0; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                rm_num="$(__copyet_mod_trim "$rm_num")"
                if [[ ! "$rm_num" =~ ^[0-9]+$ ]] || [ "$rm_num" -lt 1 ] || [ "$rm_num" -gt "${#__COPYET_MOD_ENV_KEYS[@]}" ]; then
                    __copyet_ui_warn "Invalid number."
                    continue
                fi
                local drop_i=$((rm_num - 1))
                local nk=() nr=() nv=()
                for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                    [ "$idx" -eq "$drop_i" ] && continue
                    nk+=("${__COPYET_MOD_ENV_KEYS[$idx]}")
                    nr+=("${__COPYET_MOD_ENV_RAW_VALS[$idx]:-}")
                    nv+=("${__COPYET_MOD_ENV_VALS[$idx]:-}")
                done
                __COPYET_MOD_ENV_KEYS=(${nk[@]+"${nk[@]}"})
                __COPYET_MOD_ENV_RAW_VALS=(${nr[@]+"${nr[@]}"})
                __COPYET_MOD_ENV_VALS=(${nv[@]+"${nv[@]}"})
                __copyet_ui_ok "Removed env variable."
                ;;
            *)
                __copyet_ui_warn "Invalid choice: '${sub}'"
                ;;
        esac
    done
}

__copyet_manage_edit_flags_menu() {
    local sub="" idx=0 fl=""
    while true; do
        printf '\n'
        __copyet_ui_header "Container Flags ([flags])"
        if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
            for idx in "${!__COPYET_MOD_FLAGS_LINES[@]}"; do
                __copyet_ui_info "  [$((idx + 1))] ${__COPYET_MOD_FLAGS_LINES[$idx]}"
            done
        else
            __copyet_ui_info "  <none>"
        fi

        printf '\n'
        __copyet_ui_info "(1) Add flag line(s) (e.g. --bind /data:/data)"
        __copyet_ui_info "(2) Remove a flag line"
        __copyet_ui_info "(0) Back"
        printf '\n'
        if ! __copyet_ui_read sub "Select [0-2] (default 0): " 0; then
            __copyet_ui_was_interrupted && return 12
            return 0
        fi
        sub="$(__copyet_mod_trim "$sub")"
        [ -n "$sub" ] || sub="0"

        case "$sub" in
            0) return 0 ;;
            1)
                while true; do
                    printf '\n'
                    if ! __copyet_ui_read fl "Flag line (blank Enter to finish): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        break
                    fi
                    fl="$(__copyet_mod_trim "$fl")"
                    [ -n "$fl" ] || break
                    if ! __copyet_tokenize_flags "$fl"; then
                        __copyet_ui_err "Unterminated quote in flag line: '${fl}'"
                        continue
                    fi
                    __COPYET_MOD_FLAGS_LINES+=("$fl")
                    __copyet_ui_ok "Added flag: ${fl}"
                done
                ;;
            2)
                if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -eq 0 ]; then
                    __copyet_ui_warn "No flag lines to remove."
                    continue
                fi
                local rm_num="" kept_f=()
                printf '\n'
                if ! __copyet_ui_read rm_num "Number to remove [1-${#__COPYET_MOD_FLAGS_LINES[@]}]: " 0; then
                    __copyet_ui_was_interrupted && return 12
                    continue
                fi
                rm_num="$(__copyet_mod_trim "$rm_num")"
                if [[ ! "$rm_num" =~ ^[0-9]+$ ]] || [ "$rm_num" -lt 1 ] || [ "$rm_num" -gt "${#__COPYET_MOD_FLAGS_LINES[@]}" ]; then
                    __copyet_ui_warn "Invalid number."
                    continue
                fi
                local drop_i=$((rm_num - 1))
                for idx in "${!__COPYET_MOD_FLAGS_LINES[@]}"; do
                    [ "$idx" -eq "$drop_i" ] && continue
                    kept_f+=("${__COPYET_MOD_FLAGS_LINES[$idx]}")
                done
                __COPYET_MOD_FLAGS_LINES=(${kept_f[@]+"${kept_f[@]}"})
                __copyet_ui_ok "Removed flag line."
                ;;
            *)
                __copyet_ui_warn "Invalid choice: '${sub}'"
                ;;
        esac
    done
}

# Interactive menu-driven editor for an already-loaded module struct.
# Returns 0 to save, 10 to discard without saving.
__copyet_manage_edit_interactive_menu() {
    local scope_root="$1"
    local mod_id="$2"
    local choice="" reply=""

    while true; do
        local lmod_sum="<none>"
        if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
            local lm=""
            lmod_sum=""
            for lm in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
                [ -n "$lmod_sum" ] && lmod_sum="${lmod_sum}, ${lm}" || lmod_sum="$lm"
            done
        fi
        local path_sum="${#__COPYET_MOD_DEPS_PATH_PREPEND[@]} prepend, ${#__COPYET_MOD_DEPS_PATH_APPEND[@]} append"
        local env_sum="${#__COPYET_MOD_ENV_KEYS[@]} set"
        local tags_sum="${__COPYET_MOD_TAGS:-<none>}"

        local box_lines=(
            "Type      : $(__copyet_ui_type_text "${__COPYET_MOD_TYPE:-unknown}") (${__COPYET_MOD_PROVIDER:-none}: ${__COPYET_MOD_SOURCE:-none})"
            "Lmod deps : ${lmod_sum}"
            "PATH      : ${path_sum}"
            "Env vars  : ${env_sum}"
            "Tags      : ${tags_sum}"
        )
        if [ "${__COPYET_MOD_TYPE:-}" = "apptainer" ] || [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
            box_lines+=("Flags     : ${#__COPYET_MOD_FLAGS_LINES[@]} line(s)")
        fi

        if [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 1 ]; then
            printf '\033[2J\033[H'
            if [ -n "${__COPYET_EM_UI_CRUMB_BASE:-}" ]; then
                __copyet_ui_breadcrumb "${__COPYET_EM_UI_CRUMB_BASE} > edit > ${mod_id}"
                printf '\n'
            fi
        else
            printf '\n'
        fi
        __copyet_ui_box "pyet manage edit: ${mod_id}" "${box_lines[@]}"

        printf '\n'
        __copyet_ui_info "Select what to edit:"
        __copyet_ui_info "(1) Save & exit"
        __copyet_ui_info "(2) Lmod modules     (import loaded / search / manual / remove)"
        __copyet_ui_info "(3) PATH entries     (prepend / append with <TAB> / remove)"
        __copyet_ui_info "(4) Env variables    (add KEY=VALUE / remove)"
        if [ "${__COPYET_MOD_TYPE:-}" = "apptainer" ] || [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
            __copyet_ui_info "(5) Container flags  (add / remove)"
        fi
        __copyet_ui_info "(6) Tags & description"
        __copyet_ui_info "(7) Open raw file in \$EDITOR (validated on save)"
        __copyet_ui_info "(0) Discard changes & exit"

        printf '\n'
        if ! __copyet_ui_read choice "Select [0-7] (default 1): " 0; then
            if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                return 12
            fi
            return 0
        fi
        choice="$(__copyet_mod_trim "$choice")"
        [ -n "$choice" ] || choice="1"

        case "$choice" in
            1) return 0 ;;
            0) return 10 ;;
            2) __copyet_manage_edit_lmod_menu; __copyet_ui_was_interrupted && return 12 ;;
            3) __copyet_manage_edit_path_menu; __copyet_ui_was_interrupted && return 12 ;;
            4) __copyet_manage_edit_env_menu; __copyet_ui_was_interrupted && return 12 ;;
            5) __copyet_manage_edit_flags_menu; __copyet_ui_was_interrupted && return 12 ;;
            6)
                printf '\n'
                if __copyet_ui_read reply "Tags [${__COPYET_MOD_TAGS:-<none>}] (Enter to keep, '-' to clear): " 1; then
                    reply="$(__copyet_mod_trim "$reply")"
                    if [ "$reply" = "-" ]; then
                        __copyet_mod_parse_tags ""
                    elif [ -n "$reply" ]; then
                        __copyet_mod_parse_tags "$reply"
                    fi
                elif __copyet_ui_was_interrupted; then
                    return 12
                fi

                printf '\n'
                if __copyet_ui_read reply "Description [${__COPYET_MOD_INFO:-<none>}] (Enter to keep, '-' to clear): " 1; then
                    reply="$(__copyet_mod_trim "$reply")"
                    if [ "$reply" = "-" ]; then
                        __COPYET_MOD_INFO=""
                    elif [ -n "$reply" ]; then
                        __COPYET_MOD_INFO="$reply"
                    fi
                elif __copyet_ui_was_interrupted; then
                    return 12
                fi
                ;;
            7)
                local ed="${VISUAL:-${EDITOR:-vi}}"
                local tmp_ed
                tmp_ed="$(mktemp "${scope_root}/.copyet.edit.XXXXXX")" || continue
                if ! __copyet_mod_write "$tmp_ed"; then
                    rm -f -- "$tmp_ed"
                    __copyet_ui_err "Failed to stage file for editor."
                    continue
                fi
                __copyet_ui_alt_pause
                local ed_rc=0
                "$ed" "$tmp_ed" || ed_rc=$?
                __copyet_ui_alt_resume
                if [ "$ed_rc" -ne 0 ]; then
                    rm -f -- "$tmp_ed"
                    __copyet_ui_err "Editor '${ed}' exited with an error; changes ignored."
                    continue
                fi
                if ! __copyet_mod_read "$tmp_ed" || ! __copyet_mod_validate; then
                    rm -f -- "$tmp_ed"
                    __copyet_ui_err "Validation failed (${__COPYET_MOD_ERROR}); changes ignored."
                    continue
                fi
                rm -f -- "$tmp_ed"
                __copyet_ui_ok "Loaded validated edits from ${ed} (choose 1 to Save & exit)."
                ;;
            *)
                __copyet_ui_warn "Invalid selection: '${choice}'"
                ;;
        esac
    done
}

# --- Action: set-default ---

__copyet_manage_set_default() {
    local scope_root="$1"
    local mod_id="$2"

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet manage set-default <name>/<version>"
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

    if ! __copyet_manage_set_default_link "${scope_root}/${base}" "$ver"; then
        __copyet_ui_err "Failed to update default symlink in ${scope_root}/${base}"
        return 1
    fi

    __copyet_ui_ok "Default for '${base}' set to '${ver}' (${scope_root}/${base}/default -> ${ver}.copyet)"
    return 0
}

# --- Action: rename ---

__copyet_manage_rename() {
    local scope_root="$1"
    local old_id="$2"
    local new_id="$3"
    local rename_target="$4"
    local auto_yes="$5"

    if [ -z "$old_id" ] || [ -z "$new_id" ]; then
        __copyet_ui_err "Usage: pyet manage rename <old> <new> [--rename-target]"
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
    old_file="$(__copyet_manage_mod_file "$scope_root" "$old_id")"
    new_file="$(__copyet_manage_mod_file "$scope_root" "$new_id")"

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

        __copyet_manage_find_shared_refs "$scope_root" "$old_target" "$old_file"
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
                printf '\n'
                __copyet_ui_warn "Conda target rename clones and removes the environment (slow; temporarily uses 2x disk)."
                local proceed=0
                if [ "$auto_yes" -eq 1 ]; then
                    proceed=1
                else
                    printf '\n'
                    if __copyet_ui_confirm "Proceed with Conda target rename (${old_target} -> ${new_target})?" "n"; then
                        proceed=1
                    fi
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
        __copyet_manage_cleanup_empty_dir "${scope_root}/${old_base}"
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
        __copyet_manage_set_default_link "${scope_root}/${new_base}" "$new_ver" || true
        __copyet_ui_ok "Updated default symlink: ${new_base}/default -> ${new_ver}.copyet"
    fi

    __copyet_ui_ok "Renamed module: ${old_id} -> ${new_id} (${new_file})"
    return 0
}

# Type-aware interactive rename flow:
#   - apptainer: offers (1) module only, (2) .sif file only, (3) both
#   - conda/venv: module name only (with brief explanation why target dir stays put)
__copyet_manage_rename_interactive() {
    local scope_root="$1"
    local old_id="$2"
    local old_file="" mod_type="" env_path="" new_mod=""

    old_file="$(__copyet_manage_mod_file "$scope_root" "$old_id")"
    if [ ! -f "$old_file" ]; then
        __copyet_ui_err "Module not found in ${scope_root}: '${old_id}'"
        return 1
    fi

    if ! __copyet_mod_read "$old_file"; then
        __copyet_ui_err "Failed to read module '${old_id}': ${__COPYET_MOD_ERROR}"
        return 1
    fi
    mod_type="${__COPYET_MOD_TYPE:-unknown}"
    env_path="${__COPYET_MOD_ENV_PATH:-}"

    printf '\n'
    __copyet_ui_header "Rename '${old_id}' $(__copyet_ui_type_badge "$mod_type")"

    case "$mod_type" in
        apptainer)
            local display_img="$env_path"
            if [ -n "${HOME:-}" ] && [[ "$display_img" == "${HOME}/"* ]]; then
                local tilde='~'
                display_img="${tilde}/${display_img#"${HOME}/"}"
            fi
            __copyet_ui_kv "Target" "${display_img:-<none>}" 8
            __copyet_ui_info "(1) Rename copyet module name only  (keep .sif file as-is)"
            __copyet_ui_info "(2) Rename container .sif file only (keep module, update env_path)"
            __copyet_ui_info "(3) Rename BOTH module AND .sif file"
            __copyet_ui_nav_line "sub"
            printf '\n'

            local r_sel=""
            if ! __copyet_ui_read r_sel "Select [0-3] (default 1): " 0; then
                __copyet_ui_was_interrupted && return 12
                return 0
            fi
            r_sel="$(__copyet_mod_trim "$r_sel")"
            [ -n "$r_sel" ] || r_sel="1"

            case "${r_sel,,}" in
                0|back)
                    return 10
                    ;;
                1)
                    printf '\n'
                    if ! __copyet_ui_read new_mod "New module name (e.g., app/2.0, '0' to go back): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        return 0
                    fi
                    new_mod="$(__copyet_mod_trim "$new_mod")"
                    [ "$new_mod" = "0" ] && return 10
                    if [ -z "$new_mod" ]; then
                        __copyet_ui_alt_leave
                        printf '\n'
                        __copyet_ui_info "Cancelled."
                        return 0
                    fi
                    __copyet_ui_alt_leave
                    printf '\n'
                    __copyet_manage_rename "$scope_root" "$old_id" "$new_mod" 0 0
                    return $?
                    ;;
                2)
                    if [ -z "$env_path" ] || [ ! -e "$env_path" ]; then
                        __copyet_ui_alt_leave
                        __copyet_ui_err "Underlying container image not found: '${env_path}'"
                        return 1
                    fi
                    __copyet_manage_find_shared_refs "$scope_root" "$env_path" "$old_file"
                    if [ "${#__COPYET_EM_SHARED_REFS[@]}" -gt 0 ]; then
                        printf '\n'
                        __copyet_ui_warn "Other module(s) also reference '${env_path}': ${__COPYET_EM_SHARED_REFS[*]}"
                    fi

                    local img_dir="" new_img="" new_target=""
                    img_dir="$(dirname -- "$env_path")"
                    printf '\n'
                    if ! __copyet_ui_read new_img "New image filename or full path ('0' to go back): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        return 0
                    fi
                    new_img="$(__copyet_mod_trim "$new_img")"
                    [ "$new_img" = "0" ] && return 10
                    if [ -z "$new_img" ]; then
                        __copyet_ui_alt_leave
                        printf '\n'
                        __copyet_ui_info "Cancelled."
                        return 0
                    fi
                    new_img="$(__copyet_mod_expand_path "$new_img")"
                    case "$new_img" in
                        */*) new_target="$new_img" ;;
                        *)   new_target="${img_dir}/${new_img}" ;;
                    esac
                    __copyet_ui_alt_leave
                    if [ "$new_target" = "$env_path" ]; then
                        __copyet_ui_info "Image path unchanged."
                        return 0
                    fi
                    if [ -e "$new_target" ]; then
                        __copyet_ui_err "Destination image path already exists: '${new_target}'"
                        return 1
                    fi
                    mkdir -p "$(dirname -- "$new_target")" || {
                        __copyet_ui_err "Cannot create destination directory for '${new_target}'"
                        return 1
                    }
                    mv -- "$env_path" "$new_target" || {
                        __copyet_ui_err "Failed to move image '${env_path}' -> '${new_target}'"
                        return 1
                    }
                    __COPYET_MOD_ENV_PATH="$new_target"
                    __COPYET_MOD_ENV_PATH_RAW="$new_target"
                    if ! __copyet_mod_write "$old_file"; then
                        mv -- "$new_target" "$env_path" 2>/dev/null || true
                        __copyet_ui_err "Failed to update module file (${__COPYET_MOD_ERROR}); restored original image path."
                        return 1
                    fi
                    printf '\n'
                    __copyet_ui_ok "Renamed container image: ${env_path} -> ${new_target}"
                    __copyet_ui_ok "Updated env_path in module: ${old_file}"
                    return 0
                    ;;
                3)
                    printf '\n'
                    if ! __copyet_ui_read new_mod "New module name (e.g., app/2.0, '0' to go back): " 1; then
                        __copyet_ui_was_interrupted && return 12
                        return 0
                    fi
                    new_mod="$(__copyet_mod_trim "$new_mod")"
                    [ "$new_mod" = "0" ] && return 10
                    if [ -z "$new_mod" ]; then
                        __copyet_ui_alt_leave
                        printf '\n'
                        __copyet_ui_info "Cancelled."
                        return 0
                    fi
                    __copyet_ui_alt_leave
                    printf '\n'
                    __copyet_manage_rename "$scope_root" "$old_id" "$new_mod" 1 0
                    return $?
                    ;;
                *)
                    __copyet_ui_alt_leave
                    __copyet_ui_err "Invalid selection: '${r_sel}'"
                    return 1
                    ;;
            esac
            ;;
        venv)
            __copyet_ui_info "Note: Python venv directories are kept in place (moving breaks hardcoded shebangs) — renaming copyet module name only."
            __copyet_ui_nav_line "sub"
            printf '\n'
            if ! __copyet_ui_read new_mod "New module name (e.g., app/2.0, '0' to go back): " 1; then
                __copyet_ui_was_interrupted && return 12
                return 0
            fi
            new_mod="$(__copyet_mod_trim "$new_mod")"
            [ "$new_mod" = "0" ] && return 10
            if [ -z "$new_mod" ]; then
                __copyet_ui_alt_leave
                printf '\n'
                __copyet_ui_info "Cancelled."
                return 0
            fi
            __copyet_ui_alt_leave
            printf '\n'
            __copyet_manage_rename "$scope_root" "$old_id" "$new_mod" 0 0
            return $?
            ;;
        conda)
            __copyet_ui_info "Note: Conda env directories are kept in place (renaming clones 2x disk) — renaming copyet module name only."
            __copyet_ui_nav_line "sub"
            printf '\n'
            if ! __copyet_ui_read new_mod "New module name (e.g., app/2.0, '0' to go back): " 1; then
                __copyet_ui_was_interrupted && return 12
                return 0
            fi
            new_mod="$(__copyet_mod_trim "$new_mod")"
            [ "$new_mod" = "0" ] && return 10
            if [ -z "$new_mod" ]; then
                __copyet_ui_alt_leave
                printf '\n'
                __copyet_ui_info "Cancelled."
                return 0
            fi
            __copyet_ui_alt_leave
            printf '\n'
            __copyet_manage_rename "$scope_root" "$old_id" "$new_mod" 0 0
            return $?
            ;;
        *)
            __copyet_ui_nav_line "sub"
            printf '\n'
            if ! __copyet_ui_read new_mod "New module name (e.g., app/2.0, '0' to go back): " 1; then
                __copyet_ui_was_interrupted && return 12
                return 0
            fi
            new_mod="$(__copyet_mod_trim "$new_mod")"
            [ "$new_mod" = "0" ] && return 10
            if [ -z "$new_mod" ]; then
                __copyet_ui_alt_leave
                printf '\n'
                __copyet_ui_info "Cancelled."
                return 0
            fi
            __copyet_ui_alt_leave
            printf '\n'
            __copyet_manage_rename "$scope_root" "$old_id" "$new_mod" 0 0
            return $?
            ;;
    esac
}

# --- Action: edit ---

__copyet_manage_edit() {
    local scope_root="$1"
    local mod_id="$2"
    local use_editor="$3"
    local has_cli_edits="$4"
    local set_tags="$5" new_tags="$6"
    local set_info="$7" new_info="$8"
    local new_prov="$9" new_src="${10}"
    shift 10

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet manage edit <module> [--editor | field flags]"
        return 2
    fi

    local mod_file
    mod_file="$(__copyet_manage_mod_file "$scope_root" "$mod_id")"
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
                            __COPYET_MOD_ENV_RAW_VALS[idx]="$v"
                            __COPYET_MOD_ENV_VALS[idx]="$v"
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
        if [ "${#__COPYET_EM_ADD_PATH_PRE[@]}" -gt 0 ]; then
            for item in "${__COPYET_EM_ADD_PATH_PRE[@]}"; do
                __COPYET_MOD_DEPS_PATH_PREPEND+=("$item")
            done
        fi
        if [ "${#__COPYET_EM_ADD_PATH_APP[@]}" -gt 0 ]; then
            for item in "${__COPYET_EM_ADD_PATH_APP[@]}"; do
                __COPYET_MOD_DEPS_PATH_APPEND+=("$item")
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
        # Mode 3: Interactive menu-driven field editor
        local edit_rc=0
        __copyet_manage_edit_interactive_menu "$scope_root" "$mod_id" || edit_rc=$?
        __copyet_ui_alt_leave
        if [ "$edit_rc" -eq 10 ]; then
            __copyet_ui_info "Discarded changes; module unchanged."
            return 0
        elif [ "$edit_rc" -eq 12 ]; then
            __copyet_ui_clear_interrupted
            __copyet_ui_info "Cancelled."
            return 0
        elif [ "$edit_rc" -ne 0 ]; then
            return "$edit_rc"
        fi
    fi

    __copyet_ui_alt_leave
    if ! __copyet_mod_write "$mod_file"; then
        __copyet_ui_err "Validation failed (${__COPYET_MOD_ERROR}); module unchanged."
        return 1
    fi

    __copyet_ui_ok "Updated module: ${mod_file}"
    if [ -n "${COPYET_ACTIVE_MODULE:-}" ] && [ "$COPYET_ACTIVE_MODULE" = "$mod_id" ]; then
        printf '| %s%sNote: '\''%s'\'' is currently active;%s\n' \
            "${__COPYET_C_BOLD:-}" "${__COPYET_C_YELLOW:-}" "$mod_id" "${__COPYET_C_RESET:-}"
        printf '| %s%srun '\''pyet load %s'\'' to reload with updated settings.%s\n' \
            "${__COPYET_C_BOLD:-}" "${__COPYET_C_YELLOW:-}" "$mod_id" "${__COPYET_C_RESET:-}"
    fi
    return 0
}

# --- Action: delete ---

__copyet_manage_delete() {
    local scope_root="$1"
    local mod_id="$2"
    local delete_target="$3"
    local module_only="$4"
    local auto_yes="$5"

    if [ -z "$mod_id" ]; then
        __copyet_ui_err "Usage: pyet manage delete <module> [--module-only | --delete-target]"
        return 2
    fi
    if ! __copyet_mod_validate_id "$mod_id" 0; then
        __copyet_ui_err "Invalid module identifier: '${mod_id}'"
        return 2
    fi

    local mod_file
    mod_file="$(__copyet_manage_mod_file "$scope_root" "$mod_id")"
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
        __copyet_manage_find_shared_refs "$scope_root" "$env_path" "$mod_file"
    else
        __COPYET_EM_SHARED_REFS=()
    fi

    if [ -n "${COPYET_ACTIVE_MODULE:-}" ] && [ "$COPYET_ACTIVE_MODULE" = "$mod_id" ]; then
        printf '\n'
        __copyet_ui_warn "Module '${mod_id}' is currently loaded in this shell; run 'pyet unload' after deleting."
    fi

    if [ "${#__COPYET_EM_SHARED_REFS[@]}" -gt 0 ]; then
        printf '\n'
        __copyet_ui_warn "Target '${env_path}' is ALSO referenced by: ${__COPYET_EM_SHARED_REFS[*]}"
    fi

    local remove_target=0
    if [ "$delete_target" -eq 1 ]; then
        remove_target=1
    elif [ "$module_only" -eq 1 ]; then
        if [ "$auto_yes" -eq 0 ]; then
            printf '\n'
            if ! __copyet_ui_confirm "Unregister module '${mod_id}' from copyet (keep '${env_path}')?" "n"; then
                printf '\n'
                __copyet_ui_info "Cancelled — nothing was deleted."
                return 0
            fi
        fi
        remove_target=0
    else
        if [ "$auto_yes" -eq 1 ]; then
            remove_target=0
        else
            local del_choice=""
            printf '\n'
            __copyet_ui_header "Delete '${mod_id}' (${mod_file})"
            __copyet_ui_info "(1) Unregister from copyet only   (keep ${env_path:-target} on disk)"
            __copyet_ui_info "(2) Delete permanently            (remove module AND ${env_path:-none})"
            __copyet_ui_nav_line "sub"
            printf '\n'
            if ! __copyet_ui_read del_choice "Select [0-2] (default 0): " 0; then
                __copyet_ui_alt_leave
                if __copyet_ui_was_interrupted; then
                    __copyet_ui_clear_interrupted
                    __copyet_ui_info "Cancelled — nothing was deleted."
                fi
                return 0
            fi
            del_choice="$(__copyet_mod_trim "$del_choice")"
            [ -n "$del_choice" ] || del_choice="0"
            case "${del_choice,,}" in
                0|back)
                    if [ "${__COPYET_EM_IN_INTERACTIVE:-0}" -eq 1 ]; then
                        return 10
                    fi
                    __copyet_ui_alt_leave
                    printf '\n'
                    __copyet_ui_info "Cancelled — nothing was deleted."
                    return 0
                    ;;
                1) remove_target=0 ;;
                2) remove_target=1 ;;
                *)
                    __copyet_ui_alt_leave
                    printf '\n'
                    __copyet_ui_info "Cancelled — nothing was deleted."
                    return 0
                    ;;
            esac
        fi
    fi

    # Final Danger Zone confirmation before permanent target deletion (unless -y)
    if [ "$remove_target" -eq 1 ] && [ "$auto_yes" -eq 0 ]; then
        local c_red="${__COPYET_C_BOLD:-}${__COPYET_C_RED:-}"
        local c_rst="${__COPYET_C_RESET:-}"
        local danger_reply=""
        printf '\n'
        __copyet_ui_box "${c_red}DANGER: Irreversible Deletion${c_rst}" \
            "${c_red}This will permanently delete:${c_rst}" \
            "  Module : ${mod_file}" \
            "  Target : ${env_path:-<none>}" \
            "${c_red}This action CANNOT be undone.${c_rst}"
        printf '\n'
        __copyet_ui_read danger_reply "Type 'yes' to confirm permanent deletion (Enter to cancel): " 0 || danger_reply=""
        if __copyet_ui_was_interrupted; then
            __copyet_ui_alt_leave
            __copyet_ui_clear_interrupted
            __copyet_ui_info "Cancelled — nothing was deleted."
            return 0
        fi
        danger_reply="$(__copyet_mod_trim "$danger_reply")"
        if [ "$danger_reply" != "yes" ]; then
            __copyet_ui_alt_leave
            printf '\n'
            __copyet_ui_info "Cancelled — nothing was deleted."
            return 0
        fi
    fi

    __copyet_ui_alt_leave
    if [ "$auto_yes" -eq 0 ]; then
        printf '\n'
    fi

    rm -f -- "$mod_file" || {
        __copyet_ui_err "Failed to remove module file: ${mod_file}"
        return 1
    }
    __copyet_ui_ok "Deleted module: ${mod_file}"

    # Clean dangling default symlink and empty version folder
    if [[ "$mod_id" == */* ]]; then
        local base="${mod_id%%/*}"
        __copyet_manage_cleanup_empty_dir "${scope_root}/${base}"
    fi

    if [ "$remove_target" -eq 1 ] && [ -n "$env_path" ]; then
        if [ -e "$env_path" ]; then
            if __copyet_manage_safe_delete_path "$env_path"; then
                if [ "$mod_type" = "conda" ]; then
                    __copyet_manage_clean_conda_registry "$env_path"
                fi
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

# --- Interactive Global Category Management & Screen Chrome ---

__copyet_manage_render_screen() {
    local crumb_suffix="${1:-}"
    shift || true
    local extra_lines=("$@")
    local show_splash="${__COPYET_EM_FIRST_DRAW:-0}"
    local crumb="pyet manage"
    local summary=()

    if [ "${__COPYET_EM_UI_SCOPE_SET:-0}" -eq 1 ]; then
        if [ "${__COPYET_EM_UI_GLOBAL:-0}" -eq 1 ]; then
            crumb="${crumb} > Global"
            if [ -n "${__COPYET_EM_UI_CAT:-}" ]; then
                crumb="${crumb} > ${__COPYET_EM_UI_CAT}"
                summary+=("Scope: Global (${__COPYET_EM_UI_CAT})")
            else
                summary+=("Scope: Global")
            fi
        else
            crumb="${crumb} > User"
            summary+=("Scope: User defined")
        fi
    fi

    __COPYET_EM_UI_CRUMB_BASE="$crumb"
    if [ -n "$crumb_suffix" ]; then
        crumb="${crumb} > ${crumb_suffix}"
    fi

    if [ "${#extra_lines[@]}" -gt 0 ]; then
        local el=""
        for el in "${extra_lines[@]}"; do
            summary+=("$el")
        done
    fi

    __copyet_ui_screen_header "$show_splash" \
        "pyet manage" \
        "Edit dependencies/PATH/env/flags, set defaults," \
        "rename, or delete copyet modules." \
        "$crumb" \
        ${summary[@]+"${summary[@]}"}
    __COPYET_EM_FIRST_DRAW=0
}

__copyet_manage_cat_redraw_cb() {
    __copyet_manage_render_screen ""
}

__copyet_manage_cleanup_ui_vars() {
    unset __COPYET_EM_FIRST_DRAW __COPYET_EM_UI_SCOPE_SET \
        __COPYET_EM_UI_GLOBAL __COPYET_EM_UI_CAT __COPYET_EM_UI_CRUMB_BASE \
        __COPYET_EM_IN_INTERACTIVE
}

__copyet_manage_pick_writable_cat_from_list() {
    local prompt_label="${1:-Select category}"
    local idx=0 lbl="" count="${#__COPYET_WRITABLE_GLOBAL_CATS[@]}" sel=""

    __COPYET_EM_PICKED_CAT=""
    if [ "$count" -eq 0 ]; then
        __copyet_ui_err "No writable global categories found under: ${__COPYET_WRITABLE_GLOBAL_DIR}"
        return 1
    fi

    printf '\n'
    __copyet_ui_info "Writable categories (${__COPYET_WRITABLE_GLOBAL_DIR}):"
    for idx in "${!__COPYET_WRITABLE_GLOBAL_CATS[@]}"; do
        lbl="${__COPYET_WRITABLE_GLOBAL_CATS[$idx]}"
        if [ -n "${__COPYET_WRITABLE_GLOBAL_TITLES[$idx]}" ]; then
            lbl="${lbl} — ${__COPYET_WRITABLE_GLOBAL_TITLES[$idx]}"
        fi
        __copyet_ui_info "($((idx + 1))) ${lbl}"
    done
    __copyet_ui_nav_line "sub"

    while true; do
        printf '\n'
        if ! __copyet_ui_read sel "${prompt_label} [0-${count}]: " 0; then
            __copyet_ui_was_interrupted && return 12
            return 11
        fi
        sel="$(__copyet_mod_trim "$sel")"
        case "${sel,,}" in
            0|back|cancel|exit|quit|"")
                return 10
                ;;
        esac
        if [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "$count" ]; then
            __COPYET_EM_PICKED_CAT="${__COPYET_WRITABLE_GLOBAL_CATS[$((sel - 1))]}"
            __COPYET_EM_PICKED_CAT_TITLE="${__COPYET_WRITABLE_GLOBAL_TITLES[$((sel - 1))]}"
            return 0
        fi
        __copyet_ui_err "Invalid choice '${sel}': enter 1-${count}, or '0' to go back."
    done
}

# Returns 0 on completed action, 10 on Back to category picker, 11 on EOF, 12 on Ctrl-C, 1 on error.
__copyet_manage_categories_interactive() {
    while true; do
        if ! __copyet_registry_find_writable_global_cats; then
            __copyet_ui_err "No writable global modules directory found."
            return 1
        fi

        local gdir="$__COPYET_WRITABLE_GLOBAL_DIR"
        local can_parent="$__COPYET_WRITABLE_GLOBAL_PARENT"
        local c_sel="" pick_rc=0

        __copyet_manage_render_screen "Manage categories"
        printf '\n'
        __copyet_ui_header "Manage Global Categories (${gdir})"
        if [ "$can_parent" -eq 1 ]; then
            __copyet_ui_info "(1) Rename category folder"
            __copyet_ui_info "(2) Edit category title (header.txt)"
            __copyet_ui_info "(3) Delete empty category"
        else
            __copyet_ui_info "(1) Edit category title (header.txt)"
        fi
        __copyet_ui_nav_line "sub"

        local max_c=3
        [ "$can_parent" -eq 0 ] && max_c=1

        local act_choice=""
        while true; do
            printf '\n'
            if ! __copyet_ui_read c_sel "Select action [0-${max_c}]: " 0; then
                __copyet_ui_was_interrupted && return 12
                return 11
            fi
            c_sel="$(__copyet_mod_trim "$c_sel")"
            case "${c_sel,,}" in
                0|back|exit|quit|cancel|"")
                    return 10
                    ;;
                1)
                    if [ "$can_parent" -eq 1 ]; then
                        act_choice="rename"
                    else
                        act_choice="title"
                    fi
                    break
                    ;;
                2)
                    if [ "$can_parent" -eq 1 ]; then
                        act_choice="title"
                        break
                    fi
                    __copyet_ui_err "Invalid choice '${c_sel}': enter 1, or '0' to go back."
                    ;;
                3)
                    if [ "$can_parent" -eq 1 ]; then
                        act_choice="delete"
                        break
                    fi
                    __copyet_ui_err "Invalid choice '${c_sel}': enter 1, or '0' to go back."
                    ;;
                *)
                    __copyet_ui_err "Invalid choice '${c_sel}': enter 1-${max_c}, or '0' to go back."
                    ;;
            esac
        done

        if [ "$act_choice" = "rename" ]; then
            __copyet_manage_render_screen "Manage categories > Rename"
            pick_rc=0
            __copyet_manage_pick_writable_cat_from_list "Select category to rename" || pick_rc=$?
            [ "$pick_rc" -eq 10 ] && continue
            [ "$pick_rc" -eq 11 ] || [ "$pick_rc" -eq 12 ] && return "$pick_rc"
            [ "$pick_rc" -eq 0 ] || return "$pick_rc"

            local old_cat="$__COPYET_EM_PICKED_CAT" new_cat="" back_flag=0
            while true; do
                printf '\n'
                __copyet_ui_nav_line "sub" "(Enter to go back)"
                printf '\n'
                if ! __copyet_ui_read new_cat "New folder name for '${old_cat}' (one word): " 1; then
                    __copyet_ui_was_interrupted && return 12
                    return 11
                fi
                new_cat="$(__copyet_mod_trim "$new_cat")"
                if [ -z "$new_cat" ] || [ "$new_cat" = "0" ]; then
                    back_flag=1
                    break
                fi
                if ! __copyet_mod_validate_segment "$new_cat" 0; then
                    __copyet_ui_err "Invalid category name '${new_cat}': $(__copyet_mod_invalid_reason "$new_cat" "category")."
                    continue
                fi
                if [ "$new_cat" = "$old_cat" ]; then
                    __copyet_ui_info "Unchanged."
                    back_flag=1
                    break
                fi
                if [ -e "${gdir}/${new_cat}" ]; then
                    __copyet_ui_err "Category '${new_cat}' already exists under ${gdir}. Choose another name."
                    continue
                fi
                break
            done
            [ "$back_flag" -eq 1 ] && continue

            __copyet_ui_alt_leave
            if ! mv "${gdir}/${old_cat}" "${gdir}/${new_cat}"; then
                __copyet_ui_err "Failed renaming '${old_cat}' -> '${new_cat}'."
                return 1
            fi
            if [ -n "${COPYET_MODULEPATH:-}" ]; then
                local old_p="${gdir}/${old_cat}" new_p="${gdir}/${new_cat}"
                local padded=":${COPYET_MODULEPATH}:"
                padded="${padded//":${old_p}:"/":${new_p}:"}"
                padded="${padded#:}"
                export COPYET_MODULEPATH="${padded%:}"
            fi
            __copyet_ui_ok "Renamed global category: ${old_cat} -> ${new_cat}"
            __copyet_ui_info "Existing modules keep their exact names; other open shells will see the new section on next login (or 'unset COPYET_MODULEPATH')."
            return 0
        fi

        if [ "$act_choice" = "title" ]; then
            __copyet_manage_render_screen "Manage categories > Edit title"
            pick_rc=0
            __copyet_manage_pick_writable_cat_from_list "Select category to edit title" || pick_rc=$?
            [ "$pick_rc" -eq 10 ] && continue
            [ "$pick_rc" -eq 11 ] || [ "$pick_rc" -eq 12 ] && return "$pick_rc"
            [ "$pick_rc" -eq 0 ] || return "$pick_rc"

            local t_cat="$__COPYET_EM_PICKED_CAT" cur_t="$__COPYET_EM_PICKED_CAT_TITLE" new_t=""
            printf '\n'
            __copyet_ui_info "Category     : ${t_cat}"
            __copyet_ui_info "Current title: ${cur_t:-<default: ${t_cat^^}>}"
            __copyet_ui_nav_line "sub" "(Enter to go back)"
            printf '\n'
            if ! __copyet_ui_read new_t "New display title ('clear' to remove header.txt): " 1; then
                __copyet_ui_was_interrupted && return 12
                return 11
            fi
            new_t="$(__copyet_mod_trim "$new_t")"
            if [ -z "$new_t" ] || [ "$new_t" = "0" ]; then
                continue
            fi
            __copyet_ui_alt_leave
            if [ "${new_t,,}" = "clear" ] || [ "$new_t" = "-" ]; then
                rm -f "${gdir}/${t_cat}/header.txt"
                __copyet_ui_ok "Cleared custom title for '${t_cat}' (now uses default '${t_cat^^}')."
            else
                printf '%s\n' "$new_t" > "${gdir}/${t_cat}/header.txt" || {
                    __copyet_ui_err "Failed writing ${gdir}/${t_cat}/header.txt"
                    return 1
                }
                chmod 644 "${gdir}/${t_cat}/header.txt" 2>/dev/null || true
                __copyet_ui_ok "Updated title for '${t_cat}': ${new_t}"
            fi
            return 0
        fi

        if [ "$act_choice" = "delete" ]; then
            __copyet_manage_render_screen "Manage categories > Delete empty"
            pick_rc=0
            __copyet_manage_pick_writable_cat_from_list "Select empty category to delete" || pick_rc=$?
            [ "$pick_rc" -eq 10 ] && continue
            [ "$pick_rc" -eq 11 ] || [ "$pick_rc" -eq 12 ] && return "$pick_rc"
            [ "$pick_rc" -eq 0 ] || return "$pick_rc"

            local d_cat="$__COPYET_EM_PICKED_CAT"
            local d_path="${gdir}/${d_cat}"
            __copyet_registry_scan_root "$d_path" >/dev/null 2>&1 || true
            if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
                __copyet_ui_alt_leave
                __copyet_ui_err "Category '${d_cat}' still contains ${#__COPYET_SCAN_IDS[@]} module(s). Delete or move them first."
                return 1
            fi
            printf '\n'
            if ! __copyet_ui_confirm "Delete empty category '${d_cat}' (${d_path})?" "n"; then
                if __copyet_ui_was_interrupted; then
                    return 12
                fi
                continue
            fi
            __copyet_ui_alt_leave
            rm -f "${d_path}/header.txt" 2>/dev/null || true
            if ! rmdir "$d_path" 2>/dev/null; then
                __copyet_ui_err "Could not remove '${d_path}' (directory is not empty)."
                return 1
            fi
            if [ -n "${COPYET_MODULEPATH:-}" ]; then
                local padded=":${COPYET_MODULEPATH}:"
                padded="${padded//":${d_path}:"/:}"
                padded="${padded#:}"
                export COPYET_MODULEPATH="${padded%:}"
            fi
            __copyet_ui_ok "Deleted empty global category: ${d_cat}"
            return 0
        fi
    done
}

# --- Main CLI Parser ---

__copyet_cmd_manage() {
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
    __COPYET_EM_ADD_PATH_PRE=()
    __COPYET_EM_ADD_PATH_APP=()
    __COPYET_EM_ADD_ENV=()
    __COPYET_EM_RM_ENV=()
    __COPYET_EM_ADD_FLAG=()
    __COPYET_EM_RM_FLAG=()

    __copyet_require_registry || return 1

    # Interactive top-level menu when invoked with no arguments or only `--global [category]`
    local run_interactive=0
    local pre_global=0 pre_cat=""
    if [ "$#" -eq 0 ]; then
        run_interactive=1
    elif [ "$1" = "--global" ] && { [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "${2:0:1}" != "-" ]; }; }; then
        run_interactive=1
        pre_global=1
        if [ "$#" -eq 2 ]; then
            pre_cat="$2"
        fi
    fi

    if [ "$run_interactive" -eq 1 ]; then
        local menu_sel="" m1="" scope_rc=0 cat_rc=0 mcat_rc=0
        local scope_prompted=0 cat_prompted=0
        local can_global_scope=0

        # Validate explicit --global [cat] upfront before entering Alt-screen
        if [ "$pre_global" -eq 1 ]; then
            __copyet_registry_pick_scope_only 0 "$pre_global" "$pre_cat" || return $?
            is_global="$__COPYET_PICKED_IS_GLOBAL"
            global_cat="$__COPYET_PICKED_GLOBAL_CAT"
        else
            if __copyet_registry_find_writable_global_cats && [ "${#__COPYET_WRITABLE_GLOBAL_CATS[@]}" -gt 0 ]; then
                can_global_scope=1
            fi
        fi

        __COPYET_EM_FIRST_DRAW=1
        __COPYET_EM_UI_SCOPE_SET=0
        __COPYET_EM_UI_GLOBAL="$is_global"
        __COPYET_EM_UI_CAT="$global_cat"
        __COPYET_EM_UI_CRUMB_BASE="pyet manage"
        __COPYET_EM_IN_INTERACTIVE=1

        __copyet_ui_alt_enter

        local mg_exit_rc=0 mg_exit_msg=""
        while true; do
            is_global="$pre_global"
            global_cat="$pre_cat"
            scope_prompted=0

            if [ "$can_global_scope" -eq 1 ]; then
                __COPYET_EM_UI_SCOPE_SET=0
                __COPYET_EM_UI_GLOBAL=0
                __COPYET_EM_UI_CAT=""
                __copyet_manage_render_screen ""
                scope_rc=0
                __copyet_registry_pick_scope_only 0 0 "" || scope_rc=$?
                if [ "$scope_rc" -eq 10 ] || [ "$scope_rc" -eq 11 ]; then
                    mg_exit_msg="Exited."
                    break
                elif [ "$scope_rc" -eq 12 ]; then
                    mg_exit_msg="Cancelled."
                    break
                elif [ "$scope_rc" -ne 0 ]; then
                    mg_exit_rc="$scope_rc"
                    break
                fi
                is_global="$__COPYET_PICKED_IS_GLOBAL"
                global_cat="$__COPYET_PICKED_GLOBAL_CAT"
                scope_prompted=1
            fi

            __COPYET_EM_UI_SCOPE_SET=1
            __COPYET_EM_UI_GLOBAL="$is_global"
            __COPYET_EM_UI_CAT="$global_cat"

            local back_to_scope=0 mg_done=0
            while true; do
                cat_prompted=0
                if [ "$is_global" -eq 1 ] && [ -z "$pre_cat" ]; then
                    cat_prompted=1
                    __COPYET_EM_UI_CAT=""
                    local cat_back_lbl="Exit"
                    [ "$scope_prompted" -eq 1 ] && cat_back_lbl="Back"
                    cat_rc=0
                    __copyet_registry_pick_global_cat_interactive "manage" "$cat_back_lbl" "__copyet_manage_cat_redraw_cb" || cat_rc=$?
                    if [ "$cat_rc" -eq 11 ]; then
                        mg_exit_msg="Exited."
                        mg_done=1
                        break
                    elif [ "$cat_rc" -eq 12 ]; then
                        mg_exit_msg="Cancelled."
                        mg_done=1
                        break
                    elif [ "$cat_rc" -eq 10 ]; then
                        if [ "$scope_prompted" -eq 1 ]; then
                            back_to_scope=1
                            break
                        fi
                        mg_exit_msg="Exited."
                        mg_done=1
                        break
                    elif [ "$cat_rc" -eq 20 ]; then
                        mcat_rc=0
                        __copyet_manage_categories_interactive || mcat_rc=$?
                        [ "$mcat_rc" -eq 10 ] && continue
                        if [ "$mcat_rc" -eq 11 ] || [ "$mcat_rc" -eq 12 ]; then
                            mg_exit_msg="Cancelled."
                            mg_done=1
                            break
                        fi
                        mg_exit_rc="$mcat_rc"
                        mg_done=1
                        break
                    elif [ "$cat_rc" -ne 0 ]; then
                        mg_exit_rc="$cat_rc"
                        mg_done=1
                        break
                    fi
                    global_cat="$__COPYET_PICKED_GLOBAL_CAT"
                    __COPYET_EM_UI_CAT="$global_cat"
                fi

                if ! __copyet_manage_resolve_scope "$is_global" "$global_cat"; then
                    mg_exit_rc=1
                    mg_done=1
                    break
                fi

                local act_is_back=0
                if [ "$cat_prompted" -eq 1 ] || [ "$scope_prompted" -eq 1 ]; then
                    act_is_back=1
                fi

                local back_to_cat=0
                while true; do
                    __copyet_manage_render_screen ""
                    printf '\n'
                    __copyet_ui_info "Select action:"
                    __copyet_ui_info "(1) edit         Edit deps, PATH, env vars, flags, tags, or \$EDITOR"
                    __copyet_ui_info "(2) set-default  Switch default version for a module family"
                    __copyet_ui_info "(3) rename       Rename/promote a module (and optionally its target)"
                    __copyet_ui_info "(4) delete       Delete a module (and optionally its target)"
                    if [ "$act_is_back" -eq 1 ]; then
                        __copyet_ui_nav_line "sub"
                    else
                        __copyet_ui_nav_line "top"
                    fi

                    local pick_rc=0 chosen_act=""
                    local act_p="Select action [0-4]: "
                    while true; do
                        printf '\n'
                        if ! __copyet_ui_read menu_sel "$act_p" 0; then
                            if __copyet_ui_was_interrupted; then
                                mg_exit_msg="Cancelled."
                            else
                                mg_exit_msg="Exited."
                            fi
                            mg_done=1
                            break
                        fi
                        menu_sel="$(__copyet_mod_trim "$menu_sel")"
                        case "${menu_sel,,}" in
                            back)
                                if [ "$act_is_back" -eq 1 ]; then
                                    back_to_cat=1
                                    break
                                fi
                                __copyet_ui_err "Already at top level: enter 1-4, or 0 to exit."
                                ;;
                            0|exit|quit|q|"")
                                if [ "$act_is_back" -eq 1 ] && [ "$menu_sel" != "q" ]; then
                                    back_to_cat=1
                                    break
                                fi
                                mg_exit_msg="Exited."
                                mg_done=1
                                break
                                ;;
                            1|edit)        chosen_act="edit"; break ;;
                            2|set-default) chosen_act="set-default"; break ;;
                            3|rename)      chosen_act="rename"; break ;;
                            4|delete)      chosen_act="delete"; break ;;
                            *)
                                __copyet_ui_err "Invalid choice '${menu_sel}': enter 1-4."
                                ;;
                        esac
                    done

                    [ "$mg_done" -eq 1 ] && break
                    [ "$back_to_cat" -eq 1 ] && break

                    while true; do
                        __copyet_manage_render_screen "$chosen_act"
                        local only_ver=0
                        [ "$chosen_act" = "set-default" ] && only_ver=1
                        pick_rc=0
                        __copyet_manage_pick_module_interactive "$__COPYET_EM_ROOT" "$only_ver" "$is_global" "Back" || pick_rc=$?
                        if [ "$pick_rc" -eq 10 ]; then
                            break
                        elif [ "$pick_rc" -eq 11 ] || [ "$pick_rc" -eq 12 ]; then
                            mg_exit_msg="Cancelled."
                            mg_done=1
                            break
                        elif [ "$pick_rc" -ne 0 ]; then
                            mg_exit_rc="$pick_rc"
                            mg_done=1
                            break
                        fi

                        m1="$__COPYET_EM_PICKED_MOD"
                        local sub_rc=0
                        case "$chosen_act" in
                            edit)
                                __copyet_manage_edit "$__COPYET_EM_ROOT" "$m1" 0 0 0 "" 0 "" "" "" || sub_rc=$?
                                mg_exit_rc="$sub_rc"
                                mg_done=1
                                break
                                ;;
                            set-default)
                                __copyet_ui_alt_leave
                                printf '\n'
                                __copyet_manage_set_default "$__COPYET_EM_ROOT" "$m1" || sub_rc=$?
                                mg_exit_rc="$sub_rc"
                                mg_done=1
                                break
                                ;;
                            rename)
                                __copyet_manage_render_screen "rename > ${m1}" "Module: ${m1}"
                                __copyet_manage_rename_interactive "$__COPYET_EM_ROOT" "$m1" || sub_rc=$?
                                [ "$sub_rc" -eq 10 ] && continue
                                if [ "$sub_rc" -eq 12 ]; then
                                    mg_exit_msg="Cancelled."
                                    mg_done=1
                                    break
                                fi
                                mg_exit_rc="$sub_rc"
                                mg_done=1
                                break
                                ;;
                            delete)
                                __copyet_manage_render_screen "delete > ${m1}" "Module: ${m1}"
                                __copyet_manage_delete "$__COPYET_EM_ROOT" "$m1" 0 0 0 || sub_rc=$?
                                [ "$sub_rc" -eq 10 ] && continue
                                mg_exit_rc="$sub_rc"
                                mg_done=1
                                break
                                ;;
                        esac
                    done

                    [ "$mg_done" -eq 1 ] && break
                done

                [ "$mg_done" -eq 1 ] && break
                if [ "$back_to_cat" -eq 1 ]; then
                    if [ "$cat_prompted" -eq 1 ]; then
                        continue
                    elif [ "$scope_prompted" -eq 1 ]; then
                        back_to_scope=1
                        break
                    fi
                fi
                mg_done=1
                break
            done

            [ "$mg_done" -eq 1 ] && break
            [ "$back_to_scope" -eq 1 ] && continue
            break
        done

        __copyet_ui_alt_leave
        __copyet_manage_cleanup_ui_vars
        if __copyet_ui_was_interrupted; then
            __copyet_ui_clear_interrupted
            __copyet_ui_info "Cancelled."
            return 0
        fi
        [ -n "$mg_exit_msg" ] && __copyet_ui_info "$mg_exit_msg"
        return "$mg_exit_rc"
    fi

    case "$1" in
        -h|--help|help)
            __copyet_manage_usage
            return 0
            ;;
        rename|set-default|edit|delete)
            action="$1"
            shift
            ;;
        *)
            __copyet_ui_err "Unknown manage action: '$1' (expected rename | set-default | edit | delete)"
            return 2
            ;;
    esac

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_manage_usage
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
            --add-path-prepend)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--add-path-prepend requires a directory"; return 2; }
                __COPYET_EM_ADD_PATH_PRE+=("$2"); has_cli_edits=1
                shift 2
                ;;
            --add-path-append)
                [ "$#" -ge 2 ] || { __copyet_ui_err "--add-path-append requires a directory"; return 2; }
                __COPYET_EM_ADD_PATH_APP+=("$2"); has_cli_edits=1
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
                __copyet_ui_err "Unknown option for 'manage ${action}': $arg"
                return 2
                ;;
            *)
                pos_args+=("$arg")
                shift
                ;;
        esac
    done

    __copyet_manage_resolve_scope "$is_global" "$global_cat" || return $?

    # If an interactive TTY runs `pyet manage <action>` without naming a module,
    # offer the numbered module picker instead of failing with a usage error.
    local target_mod="${pos_args[0]:-}"
    if [ -z "$target_mod" ] && [ -t 0 ]; then
        local need_ver=0 pick_rc=0
        [ "$action" = "set-default" ] && need_ver=1
        __copyet_manage_pick_module_interactive "$__COPYET_EM_ROOT" "$need_ver" || pick_rc=$?
        [ "$pick_rc" -eq 10 ] && return 0
        [ "$pick_rc" -eq 0 ] || return "$pick_rc"
        target_mod="$__COPYET_EM_PICKED_MOD"
    fi

    case "$action" in
        set-default)
            __copyet_manage_set_default "$__COPYET_EM_ROOT" "$target_mod"
            ;;
        rename)
            local new_mod="${pos_args[1]:-}"
            if [ -z "$new_mod" ] && [ -n "$target_mod" ] && [ -t 0 ] && [ "$rename_target" -eq 0 ]; then
                __copyet_manage_rename_interactive "$__COPYET_EM_ROOT" "$target_mod"
            else
                if [ -z "$new_mod" ] && [ -n "$target_mod" ] && [ -t 0 ]; then
                    printf '\n'
                    __copyet_ui_read new_mod "New module name (e.g., app/2.0): " 1 || return 1
                    new_mod="$(__copyet_mod_trim "$new_mod")"
                fi
                __copyet_manage_rename "$__COPYET_EM_ROOT" "$target_mod" "$new_mod" "$rename_target" "$auto_yes"
            fi
            ;;
        edit)
            __copyet_manage_edit "$__COPYET_EM_ROOT" "$target_mod" "$use_editor" "$has_cli_edits" \
                "$set_tags" "$new_tags" "$set_info" "$new_info" "$new_prov" "$new_src"
            ;;
        delete)
            __copyet_manage_delete "$__COPYET_EM_ROOT" "$target_mod" "$delete_target" "$module_only" "$auto_yes"
            ;;
    esac
}
