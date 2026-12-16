# shellcheck shell=bash
# Slurm submit-script scanner (`pyet ss [script]`) for Open OnDemand Job Composer
# and interactive debugging. Safely extracts and replays only module/ml,
# COPYET_CONTAINER_FLAGS, and copyet/pyet lines (never sources or evals scripts).

__copyet_ss_has_shell_meta() {
    local line="$1"
    local len="${#line}"
    local i=0 ch="" quote=""

    while [ "$i" -lt "$len" ]; do
        ch="${line:i:1}"
        if [ -n "$quote" ]; then
            if [ "$ch" = "$quote" ]; then
                quote=""
            elif [ "$quote" = '"' ] && [ "$ch" = "\\" ] && [ $((i + 1)) -lt "$len" ]; then
                i=$((i + 1))
            elif [ "$quote" = '"' ]; then
                if [ "$ch" = '`' ]; then
                    return 0
                fi
                if [ "$ch" = '$' ] && [ $((i + 1)) -lt "$len" ] && [ "${line:i+1:1}" = '(' ]; then
                    return 0
                fi
            fi
        else
            case "$ch" in
                "'"|'"')
                    quote="$ch"
                    ;;
                "\\")
                    i=$((i + 1))
                    ;;
                ';'|'|'|'&'|'`'|'>'|'<')
                    return 0
                    ;;
                '$')
                    if [ $((i + 1)) -lt "$len" ] && [ "${line:i+1:1}" = '(' ]; then
                        return 0
                    fi
                    ;;
                '#')
                    # Unquoted comment starts here; ignore remainder of line
                    break
                    ;;
            esac
        fi
        i=$((i + 1))
    done

    return 1
}

__copyet_ss_strip_comment() {
    local line="$1"
    local len="${#line}"
    local i=0 ch="" quote="" out=""

    while [ "$i" -lt "$len" ]; do
        ch="${line:i:1}"
        if [ -n "$quote" ]; then
            out="${out}${ch}"
            if [ "$ch" = "$quote" ]; then
                quote=""
            elif [ "$quote" = '"' ] && [ "$ch" = "\\" ] && [ $((i + 1)) -lt "$len" ]; then
                i=$((i + 1))
                out="${out}${line:i:1}"
            fi
        else
            case "$ch" in
                "'"|'"')
                    quote="$ch"
                    out="${out}${ch}"
                    ;;
                "\\")
                    out="${out}${ch}"
                    if [ $((i + 1)) -lt "$len" ]; then
                        i=$((i + 1))
                        out="${out}${line:i:1}"
                    fi
                    ;;
                '#')
                    if [ "$i" -eq 0 ] || [[ "${line:i-1:1}" =~ [[:space:]] ]]; then
                        break
                    fi
                    out="${out}${ch}"
                    ;;
                *)
                    out="${out}${ch}"
                    ;;
            esac
        fi
        i=$((i + 1))
    done

    __copyet_mod_trim "$out"
}

__copyet_ss_detect_script() {
    local f="" base=""
    local candidates=()

    __COPYET_SS_TARGET=""

    while IFS= read -r f; do
        [ -n "$f" ] || continue
        base="${f#./}"
        case "$base" in
            .*) continue ;;
        esac
        [ -f "$base" ] && [ -r "$base" ] || continue
        if grep -Eq '^#SBATCH([[:space:]]|$)' "$base" 2>/dev/null; then
            candidates+=("$base")
        fi
    done < <(find . -maxdepth 1 -type f 2>/dev/null | LC_ALL=C sort)

    if [ "${#candidates[@]}" -eq 0 ]; then
        __copyet_ui_err "No Slurm submit script (#SBATCH) found in current directory."
        return 1
    fi

    if [ "${#candidates[@]}" -eq 1 ]; then
        __COPYET_SS_TARGET="${candidates[0]}"
        return 0
    fi

    # Multiple scripts found
    if [[ $- == *i* && -t 0 ]]; then
        local idx=0 choice=""
        __copyet_ui_header "Multiple Slurm submit scripts found:"
        for idx in "${!candidates[@]}"; do
            __copyet_ui_info "($((idx + 1))) ${candidates[$idx]}"
        done
        __copyet_ui_info "(0) Cancel"
        printf '\n'
        __copyet_ui_prompt "Select script [0-${#candidates[@]}]: "
        if ! IFS= read -r choice; then
            __copyet_ui_info "Cancelled."
            return 10
        fi
        case "$choice" in
            0|cancel|exit|quit|"")
                __copyet_ui_info "Cancelled."
                return 10
                ;;
        esac
        if [[ "$choice" =~ ^[0-9]+$ ]] \
            && [ "$choice" -ge 1 ] && [ "$choice" -le "${#candidates[@]}" ]; then
            __COPYET_SS_TARGET="${candidates[$((choice - 1))]}"
            printf '\n'
            return 0
        fi
        __copyet_ui_err "Invalid selection."
        return 1
    fi

    __copyet_ui_err "Multiple Slurm submit scripts found; specify one explicitly: pyet ss <script>"
    local c=""
    for c in "${candidates[@]}"; do
        __copyet_ui_info "  - $c" >&2
    done
    return 1
}

__copyet_ss_parse_container_flags_assign() {
    local line="$1"
    local val="" single_q=0

    # Strip optional leading "export "
    case "$line" in
        export\ *)
            line="$(__copyet_mod_trim "${line#export }")"
            ;;
    esac

    val="$(__copyet_mod_trim "${line#COPYET_CONTAINER_FLAGS=}")"
    if [ "${#val}" -ge 2 ] && [ "${val:0:1}" = "'" ] && [ "${val: -1}" = "'" ]; then
        val="${val:1:${#val}-2}"
        single_q=1
    elif [ "${#val}" -ge 2 ] && [ "${val:0:1}" = '"' ] && [ "${val: -1}" = '"' ]; then
        val="${val:1:${#val}-2}"
    fi

    if [ "$single_q" -eq 0 ]; then
        val="${val//\$\{HOME\}/${HOME:-}}"
        val="${val//\$HOME/${HOME:-}}"
        val="${val//\$\{PWD\}/${PWD:-}}"
        val="${val//\$PWD/${PWD:-}}"
    fi

    printf '%s' "$val"
}

__copyet_cmd_ss() {
    local dry_run=0
    local script_path=""
    local arg=""

    while [ "$#" -gt 0 ]; do
        arg="$1"
        case "$arg" in
            -h|--help)
                __copyet_ui_header "Usage: pyet ss [--dry-run] [script]"
                __copyet_ui_info "Scan a Slurm submit script (#SBATCH) and replay module/ml and copyet/pyet lines."
                __copyet_ui_info "  --dry-run   Preview matched directives without executing them."
                return 0
                ;;
            --dry-run|-n)
                dry_run=1
                shift
                ;;
            -*)
                __copyet_ui_err "Unknown option for 'ss': $arg"
                return 2
                ;;
            *)
                if [ -z "$script_path" ]; then
                    script_path="$arg"
                else
                    __copyet_ui_err "Unexpected extra argument for 'ss': $arg"
                    return 2
                fi
                shift
                ;;
        esac
    done

    __copyet_require_registry || return 1

    __copyet_ui_box "pyet ss" \
        "Auto-scan a Slurm submit script (#SBATCH) and" \
        "replay its Lmod and copyet modules into this shell."
    printf '\n'

    if [ -z "$script_path" ]; then
        local det_rc=0
        __copyet_ss_detect_script || det_rc=$?
        [ "$det_rc" -eq 10 ] && return 0
        [ "$det_rc" -eq 0 ] || return "$det_rc"
        script_path="$__COPYET_SS_TARGET"
    fi

    if [ ! -f "$script_path" ] || [ ! -r "$script_path" ]; then
        __copyet_ui_err "Submit script not readable: '$script_path'"
        return 1
    fi

    __copyet_ui_kv "Scanning" "$script_path"

    local raw_line="" acc_line="" trimmed="" clean=""
    local matched=0 line_no=0
    local first_tok="" sub_args=()

    while IFS= read -r raw_line || [ -n "$raw_line" ]; do
        line_no=$((line_no + 1))
        raw_line="${raw_line%$'\r'}"

        # Support trailing backslash line continuation
        if [ -n "$raw_line" ] && [ "${raw_line: -1}" = "\\" ]; then
            acc_line="${acc_line}${raw_line%\\} "
            continue
        fi
        if [ -n "$acc_line" ]; then
            raw_line="${acc_line}${raw_line}"
            acc_line=""
        fi

        trimmed="$(__copyet_mod_trim "$raw_line")"
        [ -n "$trimmed" ] || continue
        case "$trimmed" in
            \#*) continue ;;
        esac

        # Check only lines starting with module, ml, copyet, pyet, or COPYET_CONTAINER_FLAGS
        case "$trimmed" in
            export\ COPYET_CONTAINER_FLAGS=*|COPYET_CONTAINER_FLAGS=*)
                clean="$(__copyet_ss_strip_comment "$trimmed")"
                if __copyet_ss_has_shell_meta "$clean"; then
                    __copyet_ui_warn "${script_path}:${line_no}: skipped unsafe shell metacharacters in COPYET_CONTAINER_FLAGS"
                    continue
                fi
                local cf_val=""
                cf_val="$(__copyet_ss_parse_container_flags_assign "$clean")"
                matched=$((matched + 1))
                if [ "$dry_run" -eq 1 ]; then
                    __copyet_ui_info "[DRY] export COPYET_CONTAINER_FLAGS=${cf_val}"
                else
                    export COPYET_CONTAINER_FLAGS="$cf_val"
                    __copyet_ui_info "export COPYET_CONTAINER_FLAGS=${cf_val}"
                fi
                ;;
            module\ *|ml\ *|ml|copyet\ *|pyet\ *)
                clean="$(__copyet_ss_strip_comment "$trimmed")"
                if __copyet_ss_has_shell_meta "$clean"; then
                    __copyet_ui_warn "${script_path}:${line_no}: skipped unsafe shell metacharacters in '${clean}'"
                    continue
                fi
                if ! __copyet_tokenize_flags "$clean"; then
                    __copyet_ui_warn "${script_path}:${line_no}: skipped line with unterminated quote"
                    continue
                fi
                [ "${#__COPYET_TOKENS[@]}" -gt 0 ] || continue

                first_tok="${__COPYET_TOKENS[0]}"
                sub_args=()
                if [ "${#__COPYET_TOKENS[@]}" -gt 1 ]; then
                    sub_args=("${__COPYET_TOKENS[@]:1}")
                fi

                case "$first_tok" in
                    module|ml)
                        matched=$((matched + 1))
                        if [ "$dry_run" -eq 1 ]; then
                            __copyet_ui_info "[DRY] ${clean}"
                        else
                            if ! declare -F "$first_tok" >/dev/null 2>&1 && ! command -v "$first_tok" >/dev/null 2>&1; then
                                __copyet_ui_err "Command '${first_tok}' not found while replaying ${script_path}:${line_no}"
                                return 1
                            fi
                            __copyet_ui_info "Running: ${clean}"
                            "$first_tok" ${sub_args[@]+"${sub_args[@]}"} || return 1
                        fi
                        ;;
                    copyet|pyet)
                        if [ "${#sub_args[@]}" -gt 0 ] && [ "${sub_args[0]}" = "ss" ]; then
                            __copyet_ui_warn "${script_path}:${line_no}: skipped recursive 'ss' invocation"
                            continue
                        fi
                        matched=$((matched + 1))
                        if [ "$dry_run" -eq 1 ]; then
                            __copyet_ui_info "[DRY] ${clean}"
                        else
                            __copyet_ui_info "Running: ${clean}"
                            __copyet_dispatch ${sub_args[@]+"${sub_args[@]}"} || return 1
                        fi
                        ;;
                esac
                ;;
        esac
    done < "$script_path"

    if [ "$matched" -eq 0 ]; then
        __copyet_ui_info "No module/ml or copyet/pyet directives found in '${script_path}'."
    fi

    return 0
}
