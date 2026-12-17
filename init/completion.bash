# shellcheck shell=bash
# Bash tab completion for `copyet` and `pyet`.
# Registered only in interactive Bash shells by init/profile.sh.
# Never uses set -e/-u/pipefail, exit, or shopt mutations.

[ -n "${BASH_VERSION:-}" ] || return 0

__copyet_complete_list_modules() {
    local scope="${1:-all}"
    local root="${COPYET_ROOT:-}"
    local r="" id=""
    local roots=()

    [ -n "$root" ] && [ -r "$root/lib/core/dispatch.sh" ] || return 0

    # Ensure core + registry helpers match active release without side effects
    local rel_id="" load_key=""
    rel_id="$(stat -L -c '%d:%i' "$root" 2>/dev/null || readlink -f -- "$root" 2>/dev/null || printf '%s' "$root")"
    load_key="${root}|${rel_id}"
    if [ "${__COPYET_REG_LOADED_KEY:-}" != "$load_key" ] || ! declare -F __copyet_registry_scan_root >/dev/null 2>&1; then
        __COPYET_ACTIVE_LOAD_KEY="$load_key"
        # shellcheck source=/dev/null
        source "$root/lib/core/dispatch.sh" >/dev/null 2>&1 || return 0
        __COPYET_DISPATCH_LOADED_KEY="$load_key"
        __copyet_load_core_libs >/dev/null 2>&1 || return 0
        __copyet_config_load >/dev/null 2>&1 || return 0
        __copyet_require_registry >/dev/null 2>&1 || return 0
    fi

    if [ "$scope" = "user" ]; then
        local udir="${__COPYET_CFG_USER_MODULES_DIR:-${HOME}/.local/share/copyet/modules}"
        [ -d "$udir" ] && roots=("$udir")
    else
        __copyet_registry_get_roots >/dev/null 2>&1 || return 0
        if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
            roots=("${__COPYET_REG_ROOTS[@]}")
        fi
    fi

    local -A emitted=()
    if [ "${#roots[@]}" -gt 0 ]; then
        for r in "${roots[@]}"; do
            [ -d "$r" ] || continue
            __copyet_registry_scan_root "$r" >/dev/null 2>&1 || continue
            if [ "${#__COPYET_SCAN_IDS[@]}" -gt 0 ]; then
                for id in "${__COPYET_SCAN_IDS[@]}"; do
                    if [ -z "${emitted[$id]+x}" ]; then
                        emitted["$id"]=1
                        printf '%s\n' "$id"
                    fi
                    # Also offer unversioned base name for versioned modules
                    if [[ "$id" == */* ]]; then
                        local base="${id%%/*}"
                        if [ -z "${emitted[$base]+x}" ]; then
                            emitted["$base"]=1
                            printf '%s\n' "$base"
                        fi
                    fi
                done
            fi
        done
    fi
}

__copyet_complete_list_tags() {
    local root="${COPYET_ROOT:-}"
    local r="" f="" t=""

    if [ -z "$root" ] || ! declare -F __copyet_registry_get_roots >/dev/null 2>&1; then
        __copyet_complete_list_modules "all" >/dev/null
    fi
    declare -F __copyet_registry_get_roots >/dev/null 2>&1 || return 0
    __copyet_registry_get_roots >/dev/null 2>&1 || return 0

    local -A seen_tags=()
    if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
        for r in "${__COPYET_REG_ROOTS[@]}"; do
            [ -d "$r" ] || continue
            __copyet_registry_scan_root "$r" >/dev/null 2>&1 || continue
            if [ "${#__COPYET_SCAN_FILES[@]}" -gt 0 ]; then
                for f in "${__COPYET_SCAN_FILES[@]}"; do
                    __copyet_mod_read_meta "$f" >/dev/null 2>&1 || continue
                    if [ "${#__COPYET_META_TAGS_ARR[@]}" -gt 0 ]; then
                        for t in "${__COPYET_META_TAGS_ARR[@]}"; do
                            if [ -z "${seen_tags[$t]+x}" ]; then
                                seen_tags["$t"]=1
                                printf '%s\n' "$t"
                            fi
                        done
                    fi
                done
            fi
        done
    fi
}

__copyet_complete() {
    local cur="${COMP_WORDS[COMP_CWORD]:-}"
    local prev=""
    if [ "$COMP_CWORD" -gt 0 ]; then
        prev="${COMP_WORDS[COMP_CWORD - 1]:-}"
    fi

    local commands="help version list info load unload exit quit active act use unuse doctor ss create manage"
    local global_opts="-h --help -v --version --color --no-color"

    # Find subcommand (skipping leading global flags)
    local cmd="" cmd_idx=0 i=1 w=""
    for ((i = 1; i < COMP_CWORD; i++)); do
        w="${COMP_WORDS[$i]:-}"
        case "$w" in
            --color|--no-color) continue ;;
            -*) continue ;;
            *)
                cmd="$w"
                cmd_idx="$i"
                break
                ;;
        esac
    done

    COMPREPLY=()

    # Position 1 (no subcommand yet): complete subcommands, global opts, and module shorthands
    if [ -z "$cmd" ]; then
        if [[ "$cur" == -* ]]; then
            mapfile -t COMPREPLY < <(compgen -W "$global_opts" -- "$cur")
        else
            local mods=""
            mods="$(__copyet_complete_list_modules "all")"
            mapfile -t COMPREPLY < <(compgen -W "${commands} ${mods}" -- "$cur")
        fi
        return 0
    fi

    case "$cmd" in
        load)
            if [[ "$cur" == -* ]]; then
                mapfile -t COMPREPLY < <(compgen -W "--batch -h --help" -- "$cur")
            else
                local mods=""
                mods="$(__copyet_complete_list_modules "all")"
                mapfile -t COMPREPLY < <(compgen -W "$mods" -- "$cur")
            fi
            ;;
        info)
            local mods=""
            mods="$(__copyet_complete_list_modules "all")"
            mapfile -t COMPREPLY < <(compgen -W "$mods" -- "$cur")
            ;;
        list)
            if [ "$prev" = "--tag" ] || [ "$prev" = "-t" ]; then
                local tags=""
                tags="$(__copyet_complete_list_tags)"
                mapfile -t COMPREPLY < <(compgen -W "$tags" -- "$cur")
            else
                mapfile -t COMPREPLY < <(compgen -W "--tag -t -h --help" -- "$cur")
            fi
            ;;
        doctor)
            if [[ "$cur" == -* ]]; then
                mapfile -t COMPREPLY < <(compgen -W "--all -a -h --help" -- "$cur")
            else
                local mods=""
                mods="$(__copyet_complete_list_modules "all")"
                mapfile -t COMPREPLY < <(compgen -W "--all ${mods}" -- "$cur")
            fi
            ;;
        use)
            if [[ "$cur" == -* ]]; then
                mapfile -t COMPREPLY < <(compgen -W "--append -a -h --help" -- "$cur")
            else
                mapfile -t COMPREPLY < <(compgen -d -- "$cur")
            fi
            ;;
        unuse)
            if [ -n "${COPYET_MODULEPATH:-}" ]; then
                local mp_words="${COPYET_MODULEPATH//:/ }"
                mapfile -t COMPREPLY < <(compgen -W "$mp_words" -- "$cur")
            fi
            ;;
        ss)
            if [[ "$cur" == -* ]]; then
                mapfile -t COMPREPLY < <(compgen -W "--dry-run -n -h --help" -- "$cur")
            else
                mapfile -t COMPREPLY < <(compgen -f -- "$cur")
            fi
            ;;
        create)
            case "$prev" in
                --mode)     mapfile -t COMPREPLY < <(compgen -W "create adopt" -- "$cur") ;;
                --type)     mapfile -t COMPREPLY < <(compgen -W "conda venv apptainer" -- "$cur") ;;
                --provider) mapfile -t COMPREPLY < <(compgen -W "lmod system local none" -- "$cur") ;;
                --manager)  mapfile -t COMPREPLY < <(compgen -W "conda mamba micromamba venv apptainer singularity" -- "$cur") ;;
                --path)     mapfile -t COMPREPLY < <(compgen -f -- "$cur") ;;
                *)
                    mapfile -t COMPREPLY < <(compgen -W "--mode --type --name --path --python --channel --override-channels --uri --provider --source --manager --lmod --path-prepend --path-append --env --flag --tags --info --set-default --global --force --yes -h --help" -- "$cur")
                    ;;
            esac
            ;;
        manage)
            local sub="${COMP_WORDS[cmd_idx + 1]:-}"
            if [ "$COMP_CWORD" -eq $((cmd_idx + 1)) ]; then
                mapfile -t COMPREPLY < <(compgen -W "rename set-default edit delete -h --help" -- "$cur")
            else
                case "$sub" in
                    rename)
                        if [[ "$cur" == -* ]]; then
                            mapfile -t COMPREPLY < <(compgen -W "--rename-target --global --yes -h --help" -- "$cur")
                        else
                            local umods=""
                            umods="$(__copyet_complete_list_modules "user")"
                            mapfile -t COMPREPLY < <(compgen -W "$umods" -- "$cur")
                        fi
                        ;;
                    set-default)
                        if [[ "$cur" == -* ]]; then
                            mapfile -t COMPREPLY < <(compgen -W "--global -h --help" -- "$cur")
                        else
                            local umods=""
                            umods="$(__copyet_complete_list_modules "user")"
                            mapfile -t COMPREPLY < <(compgen -W "$umods" -- "$cur")
                        fi
                        ;;
                    edit)
                        if [[ "$cur" == -* ]]; then
                            mapfile -t COMPREPLY < <(compgen -W "--editor --tags --info --provider --source --add-lmod --rm-lmod --add-path-prepend --add-path-append --add-env --rm-env --add-flag --rm-flag --global -h --help" -- "$cur")
                        else
                            local umods=""
                            umods="$(__copyet_complete_list_modules "user")"
                            mapfile -t COMPREPLY < <(compgen -W "$umods" -- "$cur")
                        fi
                        ;;
                    delete)
                        if [[ "$cur" == -* ]]; then
                            mapfile -t COMPREPLY < <(compgen -W "--module-only --delete-target --global --yes -h --help" -- "$cur")
                        else
                            local umods=""
                            umods="$(__copyet_complete_list_modules "user")"
                            mapfile -t COMPREPLY < <(compgen -W "$umods" -- "$cur")
                        fi
                        ;;
                esac
            fi
            ;;
    esac
    return 0
}

complete -F __copyet_complete copyet pyet
