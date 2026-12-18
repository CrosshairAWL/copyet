# shellcheck shell=bash
# Lmod-style `use` and `unuse` for mutating COPYET_MODULEPATH in the current shell.

__copyet_cmd_use() {
    local action="$1"
    shift

    local append_mode=0
    local target_dir=""
    local arg=""

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                if [ "$action" = "unuse" ]; then
                    __copyet_ui_header "Usage: pyet unuse <dir>"
                    __copyet_ui_info "Remove a module root directory from COPYET_MODULEPATH."
                else
                    __copyet_ui_header "Usage: pyet use [--append] [dir]"
                    __copyet_ui_info "Add a module root directory to COPYET_MODULEPATH (or show current roots)."
                fi
                return 0
                ;;
            -a|--append)
                if [ "$action" = "unuse" ]; then
                    __copyet_ui_err "Option '$arg' is not valid for 'unuse'."
                    return 2
                fi
                append_mode=1
                shift
                ;;
            -*)
                __copyet_ui_err "Unknown option for '${action}': $arg"
                return 2
                ;;
            *)
                if [ -z "$target_dir" ]; then
                    target_dir="$arg"
                else
                    __copyet_ui_err "Unexpected extra argument for '${action}': $arg"
                    return 2
                fi
                shift
                ;;
        esac
    done

    __copyet_require_registry || return 1
    __copyet_registry_get_roots

    # `pyet use` with no directory prints active COPYET_MODULEPATH entries
    if [ -z "$target_dir" ]; then
        if [ "$action" = "unuse" ]; then
            __copyet_ui_err "Usage: pyet unuse <dir>"
            return 2
        fi
        __copyet_ui_header "COPYET_MODULEPATH"
        if [ "${#__COPYET_REG_ROOTS[@]}" -eq 0 ]; then
            __copyet_ui_info "(empty)"
        else
            local idx=0 r="" title=""
            for idx in "${!__COPYET_REG_ROOTS[@]}"; do
                r="${__COPYET_REG_ROOTS[$idx]}"
                title="$(__copyet_registry_root_title "$r")"
                __copyet_ui_kv "$((idx + 1))" "${r} [${title}]" 3
            done
        fi
        return 0
    fi

    local norm_target=""
    norm_target="$(__copyet_registry_norm_dir "$target_dir")"

    if [ "$action" = "use" ]; then
        if [ ! -d "$norm_target" ]; then
            __copyet_ui_err "Module directory does not exist: $target_dir"
            return 1
        fi

        local new_roots=()
        local existing=""
        if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
            for existing in "${__COPYET_REG_ROOTS[@]}"; do
                [ "$existing" = "$norm_target" ] && continue
                new_roots+=("$existing")
            done
        fi

        if [ "$append_mode" -eq 1 ]; then
            new_roots+=("$norm_target")
        elif [ "${#new_roots[@]}" -gt 0 ]; then
            new_roots=("$norm_target" "${new_roots[@]}")
        else
            new_roots=("$norm_target")
        fi

        local joined="" item=""
        for item in "${new_roots[@]}"; do
            if [ -z "$joined" ]; then
                joined="$item"
            else
                joined="${joined}:${item}"
            fi
        done

        if [ -n "${__COPYET_REG_UNUSED_DIRS:-}" ]; then
            local u_pad=":${__COPYET_REG_UNUSED_DIRS}:"
            u_pad="${u_pad//":${norm_target}:"/:}"
            u_pad="${u_pad#:}"
            __COPYET_REG_UNUSED_DIRS="${u_pad%:}"
        fi

        export COPYET_MODULEPATH="$joined"
        if [ "$append_mode" -eq 1 ]; then
            __copyet_ui_ok "Appended module root: $norm_target"
        else
            __copyet_ui_ok "Prepended module root: $norm_target"
        fi
        return 0
    fi

    # action == unuse
    local kept_roots=()
    local found=0
    local existing=""
    if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
        for existing in "${__COPYET_REG_ROOTS[@]}"; do
            if [ "$existing" = "$norm_target" ]; then
                found=1
                continue
            fi
            kept_roots+=("$existing")
        done
    fi

    if [ "$found" -eq 0 ]; then
        __copyet_ui_warn "Module root not in COPYET_MODULEPATH: $norm_target"
        return 0
    fi

    local joined="" item=""
    if [ "${#kept_roots[@]}" -gt 0 ]; then
        for item in "${kept_roots[@]}"; do
            if [ -z "$joined" ]; then
                joined="$item"
            else
                joined="${joined}:${item}"
            fi
        done
    fi

    if [ -n "${__COPYET_REG_UNUSED_DIRS:-}" ]; then
        case ":${__COPYET_REG_UNUSED_DIRS}:" in
            *":${norm_target}:"*) ;;
            *) __COPYET_REG_UNUSED_DIRS="${__COPYET_REG_UNUSED_DIRS}:${norm_target}" ;;
        esac
    else
        __COPYET_REG_UNUSED_DIRS="$norm_target"
    fi

    export COPYET_MODULEPATH="$joined"
    __copyet_ui_ok "Removed module root: $norm_target"
    return 0
}
