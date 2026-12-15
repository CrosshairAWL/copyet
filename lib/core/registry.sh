# shellcheck shell=bash
# Module discovery, COPYET_MODULEPATH management, and Lmod-style <name>/<version> resolution.
# Sourced into caller shell: never use set -e/-u/pipefail, exit, or shopt mutations.

# --- Path & Modulepath Helpers ---

__copyet_registry_norm_dir() {
    local d="$1"
    local home_val="${HOME:-}"

    if [ "$d" = "~" ]; then
        d="$home_val"
    elif [[ "$d" == "~/"* ]]; then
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
    export COPYET_MODULEPATH="$joined"
    return 0
}

# Splits COPYET_MODULEPATH into global array __COPYET_REG_ROOTS (deduplicated).
__copyet_registry_get_roots() {
    local raw_parts=()
    local part="" norm=""

    __copyet_registry_init_modulepath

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

            local vers=()
            while IFS= read -r ver_file; do
                [ -n "$ver_file" ] || continue
                [ -f "$ver_file" ] && [ -r "$ver_file" ] || continue
                ver_base="${ver_file##*/}"
                [ "$ver_base" = "default" ] && continue
                ver="${ver_base%.copyet}"
                __copyet_mod_validate_segment "$ver" 1 || continue
                vers+=("$ver")
            done < <(find "$entry" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name '*.copyet' 2>/dev/null | LC_ALL=C sort -V)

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
