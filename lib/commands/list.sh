# shellcheck shell=bash
# List available copyet modules across COPYET_MODULEPATH with optional --tag filter.

__copyet_list_type_color() {
    local mod_type="$1"
    case "$mod_type" in
        conda)     printf '%s' "${__COPYET_C_GREEN:-}" ;;
        venv)      printf '%s' "${__COPYET_C_CYAN:-}" ;;
        apptainer) printf '%s' "${__COPYET_C_MAGENTA:-}" ;;
        *)         printf '%s' "${__COPYET_C_RED:-}" ;;
    esac
}

__copyet_list_has_tag() {
    local want_lc="${1,,}"
    local tag=""

    if [ "${#__COPYET_META_TAGS_ARR[@]}" -eq 0 ]; then
        return 1
    fi
    for tag in "${__COPYET_META_TAGS_ARR[@]}"; do
        if [ "${tag,,}" = "$want_lc" ]; then
            return 0
        fi
    done
    return 1
}

__copyet_cmd_list() {
    local filter_tag=""
    local arg=""

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_ui_header "Usage: pyet list [--tag <tag>]"
                __copyet_ui_info "List available modules grouped by COPYET_MODULEPATH root."
                return 0
                ;;
            --tag|-t)
                if [ "$#" -lt 2 ] || [ -z "$2" ]; then
                    __copyet_ui_err "Option '$arg' requires a tag value."
                    return 2
                fi
                filter_tag="$2"
                shift 2
                ;;
            --tag=*)
                filter_tag="${arg#--tag=}"
                if [ -z "$filter_tag" ]; then
                    __copyet_ui_err "Option '--tag=' requires a non-empty tag value."
                    return 2
                fi
                shift
                ;;
            *)
                __copyet_ui_err "Unknown argument for 'list': $arg"
                return 2
                ;;
        esac
    done

    __copyet_require_registry || return 1
    __copyet_registry_get_roots

    local root="" title="" idx=0
    local id="" file="" is_def=0 mod_type="" label="" color=""
    local total_shown=0 sections_printed=0
    local warnings=()
    local -A seen_ids=()

    if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
        for root in "${__COPYET_REG_ROOTS[@]}"; do
            [ -d "$root" ] || continue
            __copyet_registry_scan_root "$root"

            if [ "${#__COPYET_SCAN_WARNINGS[@]}" -gt 0 ]; then
                warnings+=("${__COPYET_SCAN_WARNINGS[@]}")
            fi

            local matched_labels=()
            local matched_types=()
            local max_w=28

            if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
                for idx in "${!__COPYET_SCAN_IDS[@]}"; do
                    id="${__COPYET_SCAN_IDS[$idx]}"
                    file="${__COPYET_SCAN_FILES[$idx]}"
                    is_def="${__COPYET_SCAN_IS_DEFAULT[$idx]}"

                    __copyet_mod_read_meta "$file" || true
                    mod_type="${__COPYET_META_TYPE:-invalid}"

                    local is_shadowed=0
                    if [ -n "${seen_ids[$id]+x}" ]; then
                        is_shadowed=1
                    else
                        seen_ids["$id"]="$root"
                    fi

                    if [ -n "$filter_tag" ]; then
                        __copyet_list_has_tag "$filter_tag" || continue
                    fi

                    if [ "$is_shadowed" -eq 1 ]; then
                        warnings+=("Shadowed module '${id}': ${seen_ids[$id]} hides ${root}")
                    fi

                    if [ "$is_def" -eq 1 ]; then
                        label="${id} (D)"
                    else
                        label="$id"
                    fi

                    if [ "${#label}" -gt "$max_w" ]; then
                        max_w="${#label}"
                    fi
                    matched_labels+=("$label")
                    matched_types+=("$mod_type")
                done
            fi

            if [ "${#matched_labels[@]}" -gt 0 ]; then
                title="$(__copyet_registry_root_title "$root")"
                if [ "$sections_printed" -gt 0 ]; then
                    printf '\n'
                fi
                __copyet_ui_section "$title" "$root"
                for idx in "${!matched_labels[@]}"; do
                    label="${matched_labels[$idx]}"
                    mod_type="${matched_types[$idx]}"
                    color="$(__copyet_list_type_color "$mod_type")"
                    printf '  %-*s  %s[%s]%s\n' \
                        "$max_w" "$label" \
                        "$color" "$mod_type" "${__COPYET_C_RESET:-}"
                done
                sections_printed=$((sections_printed + 1))
                total_shown=$((total_shown + ${#matched_labels[@]}))
            fi
        done
    fi

    if [ "$total_shown" -eq 0 ]; then
        if [ -n "$filter_tag" ]; then
            __copyet_ui_info "No copyet modules matching tag '${filter_tag}'."
        else
            __copyet_ui_info "No copyet modules found in COPYET_MODULEPATH."
        fi
    fi

    if [ "${#warnings[@]}" -gt 0 ]; then
        local w=""
        for w in "${warnings[@]}"; do
            __copyet_ui_warn "$w"
        done
    fi

    return 0
}
