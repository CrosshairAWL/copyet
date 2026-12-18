# shellcheck shell=bash
# Module discovery, COPYET_MODULEPATH management, and Lmod-style <name>/<version> resolution.
# Sourced into caller shell: never use set -e/-u/pipefail, exit, or shopt mutations.

# --- Path & Modulepath Helpers ---

__copyet_registry_norm_dir() {
    local d="$1"
    local home_val="${HOME:-}"

    if [ "$d" = "~" ]; then
        d="$home_val"
    elif [[ "$d" == \~/* ]]; then
        d="${home_val}/${d#\~/}"
    fi

    if [ -d "$d" ]; then
        local resolved=""
        if resolved="$(cd -L -- "$d" 2>/dev/null && pwd -L)"; then
            printf '%s' "$resolved"
            return 0
        fi
    fi

    while [ "${#d}" -gt 1 ] && [ "${d: -1}" = "/" ]; do
        d="${d%/}"
    done
    printf '%s' "$d"
}

__copyet_registry_append_unique() {
    local candidate="$1"
    local existing=""

    [ -n "$candidate" ] || return 0
    if [ "${#__COPYET_REG_TMP_LIST[@]}" -gt 0 ]; then
        for existing in "${__COPYET_REG_TMP_LIST[@]}"; do
            if [ "$existing" = "$candidate" ]; then
                return 0
            fi
        done
    fi
    __COPYET_REG_TMP_LIST+=("$candidate")
}

# Populates COPYET_MODULEPATH with default precedence order if unset.
__copyet_registry_init_modulepath() {
    if [ -n "${COPYET_MODULEPATH+x}" ]; then
        return 0
    fi

    local user_dir="${__COPYET_CFG_USER_MODULES_DIR:-}"
    local byadmin_dir="${__COPYET_CFG_BYADMIN_MODULES_DIR:-}"
    local global_dir="${__COPYET_CFG_GLOBAL_MODULES_DIR:-}"
    local default_cat="${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}"
    local norm="" cat_path="" sub=""
    local joined="" item=""

    __COPYET_REG_TMP_LIST=()

    if [ -n "$user_dir" ]; then
        norm="$(__copyet_registry_norm_dir "$user_dir")"
        __copyet_registry_append_unique "$norm"
    fi

    if [ -n "$byadmin_dir" ]; then
        norm="$(__copyet_registry_norm_dir "$byadmin_dir")"
        __copyet_registry_append_unique "$norm"
    fi

    if [ -n "$global_dir" ] && [ -d "$global_dir" ]; then
        global_dir="$(__copyet_registry_norm_dir "$global_dir")"
        cat_path="${global_dir}/${default_cat}"
        if [ -d "$cat_path" ]; then
            __copyet_registry_append_unique "$(__copyet_registry_norm_dir "$cat_path")"
        fi

        while IFS= read -r sub; do
            [ -n "$sub" ] || continue
            local base="${sub##*/}"
            case "$base" in
                .*) continue ;;
            esac
            [ "$base" = "$default_cat" ] && continue
            __copyet_registry_append_unique "$(__copyet_registry_norm_dir "$sub")"
        done < <(find "$global_dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort)
    fi

    if [ "${#__COPYET_REG_TMP_LIST[@]}" -gt 0 ]; then
        for item in "${__COPYET_REG_TMP_LIST[@]}"; do
            if [ -z "$joined" ]; then
                joined="$item"
            else
                joined="${joined}:${item}"
            fi
        done
    fi

    unset __COPYET_REG_TMP_LIST
    __COPYET_REG_AUTO_MP=1
    export COPYET_MODULEPATH="$joined"
    return 0
}

# Ensures a directory is present in COPYET_MODULEPATH (appending if missing).
__copyet_registry_ensure_in_modulepath() {
    local dir="$1"
    local norm="" padded=""

    [ -n "$dir" ] || return 0
    __copyet_registry_init_modulepath

    norm="$(__copyet_registry_norm_dir "$dir")"
    padded=":${COPYET_MODULEPATH:-}:"
    case "$padded" in
        *":${norm}:"*) return 0 ;;
    esac

    if [ -n "${COPYET_MODULEPATH:-}" ]; then
        export COPYET_MODULEPATH="${COPYET_MODULEPATH}:${norm}"
    else
        export COPYET_MODULEPATH="$norm"
    fi
    return 0
}

# Splits COPYET_MODULEPATH into global array __COPYET_REG_ROOTS (deduplicated).
# When COPYET_MODULEPATH was auto-initialized in this shell, also discovers
# newly created global category subdirs unless explicitly removed via `pyet unuse`.
__copyet_registry_get_roots() {
    local raw_parts=()
    local part="" norm=""

    __copyet_registry_init_modulepath

    if [ "${__COPYET_REG_AUTO_MP:-0}" -eq 1 ]; then
        local global_dir="${__COPYET_CFG_GLOBAL_MODULES_DIR:-}"
        local default_cat="${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}"
        local sub="" base="" cat_norm="" padded=":${COPYET_MODULEPATH:-}:"
        local unused_padded=":${__COPYET_REG_UNUSED_DIRS:-}:"
        if [ -n "$global_dir" ] && [ -d "$global_dir" ]; then
            global_dir="$(__copyet_registry_norm_dir "$global_dir")"
            local cand_cats=()
            if [ -d "${global_dir}/${default_cat}" ]; then
                cand_cats+=("${global_dir}/${default_cat}")
            fi
            while IFS= read -r sub; do
                [ -n "$sub" ] || continue
                base="${sub##*/}"
                case "$base" in
                    .*) continue ;;
                esac
                [ "$base" = "$default_cat" ] && continue
                cand_cats+=("$sub")
            done < <(find "$global_dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort)

            if [ "${#cand_cats[@]}" -gt 0 ]; then
                for sub in "${cand_cats[@]}"; do
                    cat_norm="$(__copyet_registry_norm_dir "$sub")"
                    case "$padded" in
                        *":${cat_norm}:"*) continue ;;
                    esac
                    case "$unused_padded" in
                        *":${cat_norm}:"*) continue ;;
                    esac
                    if [ -n "${COPYET_MODULEPATH:-}" ]; then
                        export COPYET_MODULEPATH="${COPYET_MODULEPATH}:${cat_norm}"
                    else
                        export COPYET_MODULEPATH="$cat_norm"
                    fi
                    padded=":${COPYET_MODULEPATH}:"
                done
            fi
        fi
    fi

    __COPYET_REG_ROOTS=()
    __COPYET_REG_TMP_LIST=()

    if [ -n "${COPYET_MODULEPATH:-}" ]; then
        IFS=':' read -r -a raw_parts <<< "$COPYET_MODULEPATH"
        if [ "${#raw_parts[@]}" -gt 0 ]; then
            for part in "${raw_parts[@]}"; do
                [ -n "$part" ] || continue
                norm="$(__copyet_registry_norm_dir "$part")"
                __copyet_registry_append_unique "$norm"
            done
        fi
    fi

    if [ "${#__COPYET_REG_TMP_LIST[@]}" -gt 0 ]; then
        __COPYET_REG_ROOTS=("${__COPYET_REG_TMP_LIST[@]}")
    fi
    unset __COPYET_REG_TMP_LIST
    return 0
}

__copyet_registry_root_title() {
    local root_dir="$1"
    local header_file="${root_dir}/header.txt"
    local line="" trimmed=""

    if [ -r "$header_file" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            trimmed="${line#"${line%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            if [ -n "$trimmed" ]; then
                printf '%s' "$trimmed"
                return 0
            fi
        done < "$header_file"
    fi

    local norm_root norm_user norm_byadmin norm_global
    norm_root="$(__copyet_registry_norm_dir "$root_dir")"
    norm_user="$(__copyet_registry_norm_dir "${__COPYET_CFG_USER_MODULES_DIR:-}")"
    norm_byadmin="$(__copyet_registry_norm_dir "${__COPYET_CFG_BYADMIN_MODULES_DIR:-}")"
    norm_global=""
    if [ -n "${__COPYET_CFG_GLOBAL_MODULES_DIR:-}" ]; then
        norm_global="$(__copyet_registry_norm_dir "$__COPYET_CFG_GLOBAL_MODULES_DIR")"
    fi

    if [ -n "$norm_user" ] && [ "$norm_root" = "$norm_user" ]; then
        printf 'USER DEFINED'
    elif [ -n "$norm_byadmin" ] && [ "$norm_root" = "$norm_byadmin" ]; then
        printf 'BY ADMIN'
    elif [ -n "$norm_global" ] && [[ "$norm_root" == "${norm_global}/"* ]]; then
        local cat_name="${norm_root##*/}"
        printf '%s' "${cat_name^^}"
    else
        printf 'CUSTOM'
    fi
    return 0
}

# --- Versioned Directory Helpers ---

# Inspects <mod_dir>/default symlink.
# Prints resolved version name and returns 0 if valid; returns 1 if absent; returns 2 if dangling/invalid.
__copyet_registry_default_target() {
    local mod_dir="$1"
    local def_link="${mod_dir}/default"
    local target="" base="" ver="" resolved_path=""

    if [ ! -L "$def_link" ]; then
        return 1
    fi

    target="$(readlink "$def_link" 2>/dev/null || true)"
    if [ -z "$target" ]; then
        return 2
    fi

    if [ "${target:0:1}" = "/" ]; then
        resolved_path="$target"
    else
        resolved_path="${mod_dir}/${target}"
    fi

    if [ ! -f "$resolved_path" ] || [ ! -r "$resolved_path" ]; then
        return 2
    fi

    base="${target##*/}"
    case "$base" in
        *.copyet)
            ver="${base%.copyet}"
            ;;
        *)
            return 2
            ;;
    esac

    if ! __copyet_mod_validate_segment "$ver" 1; then
        return 2
    fi

    printf '%s' "$ver"
    return 0
}

# Picks the active version inside <mod_dir>:
# 1. Valid `default` symlink
# 2. Highest numeric-leading version (^[0-9] via sort -V)
# 3. Highest non-numeric version (via sort -V) if no numeric versions exist
# Sets __COPYET_PICK_VERSION, __COPYET_PICK_IS_DEFAULT, __COPYET_PICK_WARNING.
__copyet_registry_pick_best_version() {
    local mod_dir="$1"
    local def_ver="" rc=0
    local entry="" base="" ver=""
    local num_vers=()
    local other_vers=()

    __COPYET_PICK_VERSION=""
    __COPYET_PICK_IS_DEFAULT=0
    __COPYET_PICK_WARNING=""

    def_ver="$(__copyet_registry_default_target "$mod_dir")" || rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$def_ver" ]; then
        __COPYET_PICK_VERSION="$def_ver"
        __COPYET_PICK_IS_DEFAULT=1
        return 0
    elif [ "$rc" -eq 2 ]; then
        __COPYET_PICK_WARNING="Dangling or invalid default symlink: ${mod_dir}/default"
    fi

    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        [ -f "$entry" ] && [ -r "$entry" ] || continue
        base="${entry##*/}"
        [ "$base" = "default" ] && continue
        case "$base" in
            *.copyet)
                ver="${base%.copyet}"
                ;;
            *)
                continue
                ;;
        esac
        __copyet_mod_validate_segment "$ver" 1 || continue
        if [[ "$ver" =~ ^[0-9] ]]; then
            num_vers+=("$ver")
        else
            other_vers+=("$ver")
        fi
    done < <(find "$mod_dir" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name '*.copyet' 2>/dev/null | LC_ALL=C sort)

    if [ "${#num_vers[@]}" -gt 0 ]; then
        __COPYET_PICK_VERSION="$(printf '%s\n' "${num_vers[@]}" | LC_ALL=C sort -V | tail -n 1)"
        return 0
    fi

    if [ "${#other_vers[@]}" -gt 0 ]; then
        __COPYET_PICK_VERSION="$(printf '%s\n' "${other_vers[@]}" | LC_ALL=C sort -V | tail -n 1)"
        return 0
    fi

    return 1
}

# --- Root Scanner ---

# Scans one module root directory.
# Populates __COPYET_SCAN_IDS, __COPYET_SCAN_FILES, __COPYET_SCAN_IS_DEFAULT, __COPYET_SCAN_WARNINGS.
__copyet_registry_scan_root() {
    local root_dir="$1"
    local entry="" base="" name=""
    local ver_file="" ver_base="" ver=""
    local def_ver="" def_rc=0

    __COPYET_SCAN_IDS=()
    __COPYET_SCAN_FILES=()
    __COPYET_SCAN_IS_DEFAULT=()
    __COPYET_SCAN_WARNINGS=()

    [ -d "$root_dir" ] || return 0

    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        base="${entry##*/}"
        case "$base" in
            .*|header.txt) continue ;;
        esac

        if [ -d "$entry" ]; then
            name="$base"
            __copyet_mod_validate_segment "$name" 0 || continue

            if [ -f "${root_dir}/${name}.copyet" ]; then
                __COPYET_SCAN_WARNINGS+=("Flat + folder collision in ${root_dir}: both '${name}.copyet' and '${name}/' exist")
            fi

            def_ver=""
            def_rc=0
            def_ver="$(__copyet_registry_default_target "$entry")" || def_rc=$?
            if [ "$def_rc" -eq 2 ]; then
                __COPYET_SCAN_WARNINGS+=("Dangling or invalid default symlink: ${entry}/default")
            fi

            local vers=() num_vers=() other_vers=() sorted_v=""
            while IFS= read -r ver_file; do
                [ -n "$ver_file" ] || continue
                [ -f "$ver_file" ] && [ -r "$ver_file" ] || continue
                ver_base="${ver_file##*/}"
                [ "$ver_base" = "default" ] && continue
                ver="${ver_base%.copyet}"
                __copyet_mod_validate_segment "$ver" 1 || continue
                if [[ "$ver" =~ ^[0-9] ]]; then
                    num_vers+=("$ver")
                else
                    other_vers+=("$ver")
                fi
            done < <(find "$entry" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name '*.copyet' 2>/dev/null)

            if [ "${#num_vers[@]}" -gt 0 ]; then
                while IFS= read -r sorted_v; do
                    [ -n "$sorted_v" ] && vers+=("$sorted_v")
                done < <(printf '%s\n' "${num_vers[@]}" | LC_ALL=C sort -V -r)
            fi
            if [ "${#other_vers[@]}" -gt 0 ]; then
                while IFS= read -r sorted_v; do
                    [ -n "$sorted_v" ] && vers+=("$sorted_v")
                done < <(printf '%s\n' "${other_vers[@]}" | LC_ALL=C sort -V -r)
            fi

            if [ "${#vers[@]}" -gt 0 ]; then
                for ver in "${vers[@]}"; do
                    __COPYET_SCAN_IDS+=("${name}/${ver}")
                    __COPYET_SCAN_FILES+=("${entry}/${ver}.copyet")
                    if [ "$def_rc" -eq 0 ] && [ "$ver" = "$def_ver" ]; then
                        __COPYET_SCAN_IS_DEFAULT+=("1")
                    else
                        __COPYET_SCAN_IS_DEFAULT+=("0")
                    fi
                done
            fi
        elif [ -f "$entry" ]; then
            case "$base" in
                *.copyet)
                    name="${base%.copyet}"
                    __copyet_mod_validate_segment "$name" 0 || continue
                    __COPYET_SCAN_IDS+=("$name")
                    __COPYET_SCAN_FILES+=("$entry")
                    __COPYET_SCAN_IS_DEFAULT+=("0")
                    ;;
            esac
        fi
    done < <(find "$root_dir" -mindepth 1 -maxdepth 1 2>/dev/null | LC_ALL=C sort)

    return 0
}

# --- Multi-Tier Lookup & Resolution ---

# Finds all matching modules across COPYET_MODULEPATH in precedence order.
# Populates __COPYET_FOUND_{IDS,FILES,ROOTS,TIERS,IS_DEFAULT,WARNINGS}.
# Returns 0 if >=1 found, 1 if none found, 2 if query is invalid.
__copyet_registry_find_all() {
    local query="$1"
    local root="" tier="" name="" ver=""
    local target_file="" def_ver="" def_rc=0

    __COPYET_FOUND_IDS=()
    __COPYET_FOUND_FILES=()
    __COPYET_FOUND_ROOTS=()
    __COPYET_FOUND_TIERS=()
    __COPYET_FOUND_IS_DEFAULT=()
    __COPYET_FOUND_WARNINGS=()

    if ! __copyet_mod_validate_id "$query" 0; then
        return 2
    fi

    __copyet_registry_get_roots
    if [ "${#__COPYET_REG_ROOTS[@]}" -eq 0 ]; then
        return 1
    fi

    for root in "${__COPYET_REG_ROOTS[@]}"; do
        [ -d "$root" ] || continue
        tier="$(__copyet_registry_root_title "$root")"

        case "$query" in
            */*)
                name="${query%%/*}"
                ver="${query#*/}"
                target_file="${root}/${name}/${ver}.copyet"
                if [ -f "$target_file" ] && [ -r "$target_file" ]; then
                    def_ver=""
                    def_rc=0
                    def_ver="$(__copyet_registry_default_target "${root}/${name}")" || def_rc=$?
                    __COPYET_FOUND_IDS+=("${name}/${ver}")
                    __COPYET_FOUND_FILES+=("$target_file")
                    __COPYET_FOUND_ROOTS+=("$root")
                    __COPYET_FOUND_TIERS+=("$tier")
                    if [ "$def_rc" -eq 0 ] && [ "$def_ver" = "$ver" ]; then
                        __COPYET_FOUND_IS_DEFAULT+=("1")
                    else
                        __COPYET_FOUND_IS_DEFAULT+=("0")
                    fi
                fi
                ;;
            *)
                name="$query"
                local has_dir=0 has_flat=0
                [ -d "${root}/${name}" ] && has_dir=1
                [ -f "${root}/${name}.copyet" ] && [ -r "${root}/${name}.copyet" ] && has_flat=1

                if [ "$has_dir" -eq 1 ] && [ "$has_flat" -eq 1 ]; then
                    __COPYET_FOUND_WARNINGS+=("Flat + folder collision in ${root}: both '${name}.copyet' and '${name}/' exist (preferring folder)")
                fi

                if [ "$has_dir" -eq 1 ]; then
                    if __copyet_registry_pick_best_version "${root}/${name}"; then
                        if [ -n "${__COPYET_PICK_WARNING:-}" ]; then
                            __COPYET_FOUND_WARNINGS+=("$__COPYET_PICK_WARNING")
                        fi
                        __COPYET_FOUND_IDS+=("${name}/${__COPYET_PICK_VERSION}")
                        __COPYET_FOUND_FILES+=("${root}/${name}/${__COPYET_PICK_VERSION}.copyet")
                        __COPYET_FOUND_ROOTS+=("$root")
                        __COPYET_FOUND_TIERS+=("$tier")
                        __COPYET_FOUND_IS_DEFAULT+=("${__COPYET_PICK_IS_DEFAULT}")
                    elif [ -n "${__COPYET_PICK_WARNING:-}" ]; then
                        __COPYET_FOUND_WARNINGS+=("$__COPYET_PICK_WARNING")
                    fi
                elif [ "$has_flat" -eq 1 ]; then
                    __COPYET_FOUND_IDS+=("$name")
                    __COPYET_FOUND_FILES+=("${root}/${name}.copyet")
                    __COPYET_FOUND_ROOTS+=("$root")
                    __COPYET_FOUND_TIERS+=("$tier")
                    __COPYET_FOUND_IS_DEFAULT+=("0")
                fi
                ;;
        esac
    done

    if [ "${#__COPYET_FOUND_IDS[@]}" -gt 0 ]; then
        return 0
    fi
    return 1
}

# Resolves highest-precedence module for <query>.
# Populates __COPYET_RES_{ID,FILE,ROOT,TIER,IS_DEFAULT,WARNINGS} and __COPYET_RES_SHADOW_*.
__copyet_registry_resolve() {
    local query="$1"
    local rc=0 idx

    __COPYET_RES_ID=""
    __COPYET_RES_FILE=""
    __COPYET_RES_ROOT=""
    __COPYET_RES_TIER=""
    __COPYET_RES_IS_DEFAULT=0
    __COPYET_RES_WARNINGS=()
    __COPYET_RES_SHADOW_IDS=()
    __COPYET_RES_SHADOW_FILES=()
    __COPYET_RES_SHADOW_ROOTS=()
    __COPYET_RES_SHADOW_TIERS=()

    __copyet_registry_find_all "$query" || rc=$?
    if [ "$rc" -ne 0 ]; then
        return "$rc"
    fi

    __COPYET_RES_ID="${__COPYET_FOUND_IDS[0]}"
    __COPYET_RES_FILE="${__COPYET_FOUND_FILES[0]}"
    __COPYET_RES_ROOT="${__COPYET_FOUND_ROOTS[0]}"
    __COPYET_RES_TIER="${__COPYET_FOUND_TIERS[0]}"
    __COPYET_RES_IS_DEFAULT="${__COPYET_FOUND_IS_DEFAULT[0]}"

    if [ "${#__COPYET_FOUND_WARNINGS[@]}" -gt 0 ]; then
        __COPYET_RES_WARNINGS=("${__COPYET_FOUND_WARNINGS[@]}")
    fi

    if [ "${#__COPYET_FOUND_IDS[@]}" -gt 1 ]; then
        for ((idx = 1; idx < ${#__COPYET_FOUND_IDS[@]}; idx++)); do
            __COPYET_RES_SHADOW_IDS+=("${__COPYET_FOUND_IDS[$idx]}")
            __COPYET_RES_SHADOW_FILES+=("${__COPYET_FOUND_FILES[$idx]}")
            __COPYET_RES_SHADOW_ROOTS+=("${__COPYET_FOUND_ROOTS[$idx]}")
            __COPYET_RES_SHADOW_TIERS+=("${__COPYET_FOUND_TIERS[$idx]}")
        done
    fi

    return 0
}

# --- Writable Global Scope & Interactive Category Helpers ---

# Scans COPYET_GLOBAL_MODULES_DIR for POSIX write permissions.
# Populates __COPYET_WRITABLE_GLOBAL_DIR, __COPYET_WRITABLE_GLOBAL_PARENT (0|1),
# __COPYET_WRITABLE_GLOBAL_CATS, and __COPYET_WRITABLE_GLOBAL_TITLES.
# Returns 0 if user can write to the global dir or >=1 category subdir; 1 otherwise.
__copyet_registry_find_writable_global_cats() {
    local global_dir="${__COPYET_CFG_GLOBAL_MODULES_DIR:-}"
    local default_cat="${__COPYET_CFG_DEFAULT_GLOBAL_CATEGORY:-core}"
    local sub="" base="" title="" header_file="" line="" trimmed=""

    __COPYET_WRITABLE_GLOBAL_DIR=""
    __COPYET_WRITABLE_GLOBAL_PARENT=0
    __COPYET_WRITABLE_GLOBAL_CATS=()
    __COPYET_WRITABLE_GLOBAL_TITLES=()

    [ -n "$global_dir" ] && [ -d "$global_dir" ] || return 1
    global_dir="$(__copyet_registry_norm_dir "$global_dir")"
    __COPYET_WRITABLE_GLOBAL_DIR="$global_dir"

    if [ -w "$global_dir" ]; then
        __COPYET_WRITABLE_GLOBAL_PARENT=1
    fi

    # Put default category first when writable
    local ordered_dirs=()
    if [ -d "${global_dir}/${default_cat}" ] && [ -w "${global_dir}/${default_cat}" ]; then
        ordered_dirs+=("${global_dir}/${default_cat}")
    fi

    while IFS= read -r sub; do
        [ -n "$sub" ] || continue
        base="${sub##*/}"
        case "$base" in
            .*) continue ;;
        esac
        [ "$base" = "$default_cat" ] && continue
        [ -w "$sub" ] || continue
        ordered_dirs+=("$sub")
    done < <(find "$global_dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort)

    if [ "${#ordered_dirs[@]}" -gt 0 ]; then
        for sub in "${ordered_dirs[@]}"; do
            base="${sub##*/}"
            title=""
            header_file="${sub}/header.txt"
            if [ -r "$header_file" ]; then
                while IFS= read -r line || [ -n "$line" ]; do
                    line="${line%$'\r'}"
                    trimmed="${line#"${line%%[![:space:]]*}"}"
                    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
                    if [ -n "$trimmed" ]; then
                        title="$trimmed"
                        break
                    fi
                done < "$header_file"
            fi
            __COPYET_WRITABLE_GLOBAL_CATS+=("$base")
            __COPYET_WRITABLE_GLOBAL_TITLES+=("$title")
        done
    fi

    if [ "$__COPYET_WRITABLE_GLOBAL_PARENT" -eq 1 ] || [ "${#__COPYET_WRITABLE_GLOBAL_CATS[@]}" -gt 0 ]; then
        return 0
    fi
    return 1
}

# Interactive scope picker (User defined vs. Global) shared by `pyet create` & `pyet manage`.
# Usage: __copyet_registry_pick_scope_only <allow_new_cat:0|1> <pre_global:0|1> [pre_cat]
# Populates __COPYET_PICKED_IS_GLOBAL (0|1), __COPYET_PICKED_GLOBAL_CAT, and __COPYET_SCOPE_PROMPTED (0|1).
# Returns 0 on selection, 10 on Exit, 11 on EOF, 1 on error.
__copyet_registry_pick_scope_only() {
    local allow_new_cat="${1:-0}"
    local pre_global="${2:-0}"
    local pre_cat="${3:-}"
    local global_dir="${__COPYET_CFG_GLOBAL_MODULES_DIR:-}"
    local user_dir="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"

    __COPYET_PICKED_IS_GLOBAL=0
    __COPYET_PICKED_GLOBAL_CAT=""
    __COPYET_SCOPE_PROMPTED=0

    # Explicit `--global <cat>`: validate immediately without prompting
    if [ "$pre_global" -eq 1 ] && [ -n "$pre_cat" ]; then
        if [ -z "$global_dir" ]; then
            __copyet_ui_err "COPYET_GLOBAL_MODULES_DIR is not configured; cannot use --global."
            return 1
        fi
        if ! __copyet_mod_validate_segment "$pre_cat" 0; then
            __copyet_ui_err "Invalid category name '${pre_cat}': $(__copyet_mod_invalid_reason "$pre_cat" "category")."
            return 1
        fi
        global_dir="$(__copyet_registry_norm_dir "$global_dir")"
        local cat_path="${global_dir}/${pre_cat}"
        if [ -d "$cat_path" ]; then
            if [ ! -w "$cat_path" ]; then
                __copyet_ui_err "No write permission to global module category: ${cat_path}"
                return 1
            fi
        elif [ "$allow_new_cat" -eq 1 ]; then
            if [ ! -d "$global_dir" ] || [ ! -w "$global_dir" ]; then
                __copyet_ui_err "No write permission to create global category under: ${global_dir}"
                return 1
            fi
        else
            __copyet_ui_err "Global module category does not exist: ${cat_path}"
            return 1
        fi
        __COPYET_PICKED_IS_GLOBAL=1
        __COPYET_PICKED_GLOBAL_CAT="$pre_cat"
        return 0
    fi

    # Discover writable global categories (POSIX write check; zero site-specific logic)
    local can_global=0
    if __copyet_registry_find_writable_global_cats; then
        can_global=1
    fi

    if [ "$pre_global" -eq 1 ]; then
        if [ "$can_global" -eq 0 ]; then
            if [ -z "$global_dir" ]; then
                __copyet_ui_err "COPYET_GLOBAL_MODULES_DIR is not configured; cannot use --global."
            else
                __copyet_ui_err "No write permission to global modules directory: ${global_dir}"
            fi
            return 1
        fi
        if [ "$allow_new_cat" -eq 0 ] && [ "${#__COPYET_WRITABLE_GLOBAL_CATS[@]}" -eq 0 ]; then
            __copyet_ui_err "No writable global module categories found under: ${__COPYET_WRITABLE_GLOBAL_DIR}"
            return 1
        fi
        __COPYET_PICKED_IS_GLOBAL=1
        __COPYET_PICKED_GLOBAL_CAT=""
        return 0
    fi

    # Regular users without global write access skip scope selection completely
    if [ "$can_global" -eq 0 ]; then
        return 0
    fi
    if [ "$allow_new_cat" -eq 0 ] && [ "${#__COPYET_WRITABLE_GLOBAL_CATS[@]}" -eq 0 ]; then
        return 0
    fi

    __COPYET_SCOPE_PROMPTED=1

    local disp_user="$user_dir"
    if [ -n "${HOME:-}" ] && [[ "$disp_user" == "${HOME}/"* ]]; then
        local tilde='~'
        disp_user="${tilde}/${disp_user#"${HOME}/"}"
    fi

    printf '\n'
    __copyet_ui_info "Select module scope:"
    __copyet_ui_info "(1) User defined  (${disp_user})"
    __copyet_ui_info "(2) Global        (${__COPYET_WRITABLE_GLOBAL_DIR})"
    __copyet_ui_nav_line "top"

    local scope_sel=""
    while true; do
        printf '\n'
        if ! __copyet_ui_read scope_sel "Select scope [0-2] (default 1): " 0; then
            if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                return 12
            fi
            return 11
        fi
        scope_sel="$(__copyet_mod_trim "$scope_sel")"
        [ -n "$scope_sel" ] || scope_sel="1"

        case "$scope_sel" in
            0|exit|quit|q)
                return 10
                ;;
            1|user|local)
                __COPYET_PICKED_IS_GLOBAL=0
                __COPYET_PICKED_GLOBAL_CAT=""
                return 0
                ;;
            2|global)
                __COPYET_PICKED_IS_GLOBAL=1
                __COPYET_PICKED_GLOBAL_CAT=""
                return 0
                ;;
            *)
                __copyet_ui_err "Invalid choice '${scope_sel}': enter 1, 2, or 0 to exit."
                ;;
        esac
    done
}

# Interactive global category picker with fixed action keys:
#   mode="create" -> `(n) + Create new category`
#   mode="manage" -> `(m) Manage categories (rename / edit title / delete empty)`
# Usage: __copyet_registry_pick_global_cat_interactive <create|manage> [back_label] [redraw_cb] [current_cat]
# Populates __COPYET_PICKED_GLOBAL_CAT.
# Returns 0 on category chosen, 10 on Back/Exit, 11 on EOF, 12 on Ctrl-C, 20 on `(m)` Manage categories, 1 on error.
__copyet_registry_pick_global_cat_interactive() {
    local mode="${1:-create}"
    local back_label="${2:-Back}"
    local redraw_cb="${3:-}"
    local current_cat="${4:-}"

    __COPYET_PICKED_GLOBAL_CAT=""

    while true; do
        if [ -n "$redraw_cb" ] && declare -F "$redraw_cb" >/dev/null 2>&1; then
            "$redraw_cb"
        fi

        if ! __copyet_registry_find_writable_global_cats; then
            __copyet_ui_err "No writable global modules directory found."
            return 1
        fi

        local cat_count="${#__COPYET_WRITABLE_GLOBAL_CATS[@]}"
        local allow_new=0 allow_manage=0
        if [ "$mode" = "create" ] && [ "$__COPYET_WRITABLE_GLOBAL_PARENT" -eq 1 ]; then
            allow_new=1
        elif [ "$mode" = "manage" ] && { [ "$__COPYET_WRITABLE_GLOBAL_PARENT" -eq 1 ] || [ "$cat_count" -gt 0 ]; }; then
            allow_manage=1
        fi

        if [ "$cat_count" -eq 0 ] && [ "$allow_new" -eq 0 ] && [ "$allow_manage" -eq 0 ]; then
            __copyet_ui_err "No writable global categories found under: ${__COPYET_WRITABLE_GLOBAL_DIR}"
            return 1
        fi

        local idx=0 lbl=""
        printf '\n'
        if [ "$mode" = "create" ]; then
            __copyet_ui_info "Select global section/category (groups modules in 'pyet list'; not part of the 'pyet load <name>' command):"
        else
            __copyet_ui_info "Select global section/category (${__COPYET_WRITABLE_GLOBAL_DIR}):"
        fi
        if [ "$cat_count" -gt 0 ]; then
            for idx in "${!__COPYET_WRITABLE_GLOBAL_CATS[@]}"; do
                lbl="${__COPYET_WRITABLE_GLOBAL_CATS[$idx]}"
                if [ -n "${__COPYET_WRITABLE_GLOBAL_TITLES[$idx]}" ]; then
                    lbl="${lbl} — ${__COPYET_WRITABLE_GLOBAL_TITLES[$idx]}"
                fi
                if [ -n "$current_cat" ] && [ "${__COPYET_WRITABLE_GLOBAL_CATS[$idx]}" = "$current_cat" ]; then
                    lbl="${lbl}  ${__COPYET_C_GREEN:-}(current)${__COPYET_C_RESET:-}"
                fi
                __copyet_ui_info "($((idx + 1))) ${lbl}"
            done
        fi
        if [ "$allow_new" -eq 1 ]; then
            __copyet_ui_info "(n) + Create new category"
        fi
        if [ "$allow_manage" -eq 1 ]; then
            __copyet_ui_info "(m) Manage categories (rename / edit title / delete empty)"
        fi
        if [ "$back_label" = "Exit" ]; then
            __copyet_ui_nav_line "top"
        else
            __copyet_ui_nav_line "sub"
        fi

        local hint=""
        if [ "$cat_count" -eq 1 ]; then
            hint="1"
        elif [ "$cat_count" -gt 1 ]; then
            hint="1-${cat_count}"
        fi
        if [ "$allow_new" -eq 1 ]; then
            [ -n "$hint" ] && hint="${hint}, n" || hint="n"
        fi
        if [ "$allow_manage" -eq 1 ]; then
            [ -n "$hint" ] && hint="${hint}, m" || hint="m"
        fi
        [ -n "$hint" ] && hint="${hint}, 0" || hint="0"

        local cat_sel="" redraw=0
        local prompt_suffix=""
        [ -n "$current_cat" ] && prompt_suffix=" (Enter to keep '${current_cat}')"
        while true; do
            printf '\n'
            if ! __copyet_ui_read cat_sel "Select category [${hint}]${prompt_suffix}: " 0; then
                if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                    return 12
                fi
                return 11
            fi
            cat_sel="$(__copyet_mod_trim "$cat_sel")"

            if [ -z "$cat_sel" ]; then
                if [ -n "$current_cat" ]; then
                    __COPYET_PICKED_GLOBAL_CAT="$current_cat"
                    return 0
                fi
                return 10
            fi

            case "${cat_sel,,}" in
                0|back|cancel|exit|quit)
                    return 10
                    ;;
                n|new)
                    if [ "$allow_new" -eq 1 ]; then
                        local new_cat="" new_title="" new_dir="" back_to_cats=0
                        while true; do
                            printf '\n'
                            __copyet_ui_nav_line "sub" "(Enter to go back)"
                            printf '\n'
                            if ! __copyet_ui_read new_cat "New category folder name (one word, e.g., ai-ml): " 1; then
                                if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                                    return 12
                                fi
                                return 11
                            fi
                            new_cat="$(__copyet_mod_trim "$new_cat")"
                            if [ -z "$new_cat" ] || [ "$new_cat" = "0" ]; then
                                back_to_cats=1
                                break
                            fi
                            if ! __copyet_mod_validate_segment "$new_cat" 0; then
                                __copyet_ui_err "Invalid category name '${new_cat}': $(__copyet_mod_invalid_reason "$new_cat" "category")."
                                continue
                            fi
                            break
                        done
                        if [ "$back_to_cats" -eq 1 ]; then
                            redraw=1
                            break
                        fi
                        new_dir="${__COPYET_WRITABLE_GLOBAL_DIR}/${new_cat}"
                        if [ ! -d "$new_dir" ]; then
                            if ! mkdir -p "$new_dir" 2>/dev/null; then
                                __copyet_ui_err "Failed to create category directory: ${new_dir}"
                                return 1
                            fi
                            chmod a+rX "$new_dir" 2>/dev/null || true
                            printf '\n'
                            if ! __copyet_ui_read new_title "Optional section title for 'pyet list' (Enter to skip): " 1; then
                                if declare -F __copyet_ui_was_interrupted >/dev/null 2>&1 && __copyet_ui_was_interrupted; then
                                    return 12
                                fi
                                new_title=""
                            fi
                            new_title="$(__copyet_mod_trim "$new_title")"
                            if [ -n "$new_title" ] && [ "$new_title" != "0" ]; then
                                printf '%s\n' "$new_title" > "${new_dir}/header.txt" 2>/dev/null || true
                                chmod 644 "${new_dir}/header.txt" 2>/dev/null || true
                            fi
                            __copyet_registry_ensure_in_modulepath "$new_dir"
                            __copyet_ui_ok "Created global category: ${new_dir}"
                        fi
                        __COPYET_PICKED_GLOBAL_CAT="$new_cat"
                        return 0
                    fi
                    __copyet_ui_err "Invalid choice '${cat_sel}': enter one of [${hint}]."
                    ;;
                m|manage)
                    if [ "$allow_manage" -eq 1 ]; then
                        return 20
                    fi
                    __copyet_ui_err "Invalid choice '${cat_sel}': enter one of [${hint}]."
                    ;;
                *)
                    if [[ "$cat_sel" =~ ^[0-9]+$ ]] && [ "$cat_sel" -ge 1 ] && [ "$cat_sel" -le "$cat_count" ]; then
                        __COPYET_PICKED_GLOBAL_CAT="${__COPYET_WRITABLE_GLOBAL_CATS[$((cat_sel - 1))]}"
                        return 0
                    fi
                    __copyet_ui_err "Invalid choice '${cat_sel}': enter one of [${hint}]."
                    ;;
            esac
        done
        [ "$redraw" -eq 1 ] && continue
    done
}
