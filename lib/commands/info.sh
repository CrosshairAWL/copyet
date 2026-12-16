# shellcheck shell=bash
# Read-only module inspector across all matching COPYET_MODULEPATH tiers.

__copyet_info_join_array() {
    local sep="$1"
    shift
    local joined="" item=""
    for item in "$@"; do
        if [ -z "$joined" ]; then
            joined="$item"
        else
            joined="${joined}${sep}${item}"
        fi
    done
    printf '%s' "$joined"
}

__copyet_cmd_info() {
    local query=""

    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h|--help)
                __copyet_ui_header "Usage: pyet info <module>"
                __copyet_ui_info "Inspect module spec, deps, flags, and [info] across all matching tiers (read-only)."
                return 0
                ;;
            -*)
                __copyet_ui_err "Unknown option for 'info': $1"
                return 2
                ;;
            *)
                if [ -z "$query" ]; then
                    query="$1"
                else
                    __copyet_ui_err "Unexpected extra argument for 'info': $1"
                    return 2
                fi
                shift
                ;;
        esac
    done

    if [ -z "$query" ]; then
        __copyet_ui_err "Usage: pyet info <module>"
        return 2
    fi

    __copyet_require_registry || return 1

    local rc=0
    __copyet_registry_find_all "$query" || rc=$?
    if [ "$rc" -eq 2 ]; then
        __copyet_ui_err "Invalid module identifier: '$query'"
        return 2
    elif [ "$rc" -ne 0 ]; then
        __copyet_ui_err "Module not found: '$query'"
        return 1
    fi

    if [ "${#__COPYET_FOUND_WARNINGS[@]}" -gt 0 ]; then
        local w=""
        for w in "${__COPYET_FOUND_WARNINGS[@]}"; do
            __copyet_ui_warn "$w"
        done
    fi

    local idx=0 id="" file="" tier="" is_def=0 header_text=""
    local prov_str="" joined="" env_idx=0 info_line="" first_info=1

    for idx in "${!__COPYET_FOUND_IDS[@]}"; do
        id="${__COPYET_FOUND_IDS[$idx]}"
        file="${__COPYET_FOUND_FILES[$idx]}"
        tier="${__COPYET_FOUND_TIERS[$idx]}"
        is_def="${__COPYET_FOUND_IS_DEFAULT[$idx]}"

        if [ "$idx" -gt 0 ]; then
            printf '\n'
        fi

        header_text="copyet module: ${id}"
        if [ "$is_def" -eq 1 ]; then
            header_text="${header_text} (D)"
        fi
        if [ "$idx" -gt 0 ]; then
            header_text="${header_text} (shadowed)"
        fi

        __copyet_ui_header "$header_text"
        __copyet_ui_kv "Tier" "$tier"
        __copyet_ui_kv "File" "$file"

        if ! __copyet_mod_read "$file"; then
            __copyet_ui_warn "Parse error: ${__COPYET_MOD_ERROR}"
            continue
        fi
        if ! __copyet_mod_validate; then
            __copyet_ui_warn "Schema warning: ${__COPYET_MOD_ERROR}"
        fi

        __copyet_ui_kv "Type" "$(__copyet_ui_type_text "${__COPYET_MOD_TYPE:-<missing>}")"

        prov_str="${__COPYET_MOD_PROVIDER:-<missing>}"
        if [ -n "${__COPYET_MOD_SOURCE:-}" ] && [ "$__COPYET_MOD_SOURCE" != "none" ]; then
            prov_str="${prov_str} (${__COPYET_MOD_SOURCE})"
        fi
        __copyet_ui_kv "Provider" "$prov_str"
        __copyet_ui_kv "Manager" "${__COPYET_MOD_MANAGER:-<missing>}"
        __copyet_ui_kv "Target" "${__COPYET_MOD_ENV_PATH:-<missing>}"

        if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
            joined="$(__copyet_info_join_array ", " "${__COPYET_MOD_DEPS_LMOD[@]}")"
            __copyet_ui_kv "Lmod deps" "$joined"
        fi
        if [ "${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}" -gt 0 ]; then
            joined="$(__copyet_info_join_array ":" "${__COPYET_MOD_DEPS_PATH_PREPEND[@]}")"
            __copyet_ui_kv "PATH prepend" "$joined"
        fi
        if [ "${#__COPYET_MOD_DEPS_PATH_APPEND[@]}" -gt 0 ]; then
            joined="$(__copyet_info_join_array ":" "${__COPYET_MOD_DEPS_PATH_APPEND[@]}")"
            __copyet_ui_kv "PATH append" "$joined"
        fi
        if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
            local env_pairs=()
            for env_idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                env_pairs+=("${__COPYET_MOD_ENV_KEYS[$env_idx]}=${__COPYET_MOD_ENV_VALS[$env_idx]}")
            done
            joined="$(__copyet_info_join_array ", " "${env_pairs[@]}")"
            __copyet_ui_kv "Env vars" "$joined"
        fi
        if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
            joined="$(__copyet_info_join_array " " "${__COPYET_MOD_FLAGS_LINES[@]}")"
            __copyet_ui_kv "Flags" "$joined"
        fi
        if [ -n "${__COPYET_MOD_TAGS:-}" ]; then
            __copyet_ui_kv "Tags" "$__COPYET_MOD_TAGS"
        fi
        if [ -n "${__COPYET_MOD_INFO:-}" ]; then
            first_info=1
            while IFS= read -r info_line || [ -n "$info_line" ]; do
                if [ "$first_info" -eq 1 ]; then
                    __copyet_ui_kv "Info" "$info_line"
                    first_info=0
                else
                    __copyet_ui_kv "" "$info_line"
                fi
            done <<< "$__COPYET_MOD_INFO"
        fi
    done

    return 0
}
