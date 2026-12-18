# shellcheck shell=bash
# TTY-aware terminal UI helpers for copyet.
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

__copyet_ui_init() {
    local mode="${1:-auto}"
    local enable=0

    case "$mode" in
        1|always|true|yes|on)
            enable=1
            ;;
        0|never|false|no|off)
            enable=0
            ;;
        *)
            if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != "dumb" ]; then
                enable=1
            fi
            ;;
    esac

    __COPYET_UI_COLOR_ON="$enable"
    if [ "$enable" -eq 1 ]; then
        __COPYET_C_RESET=$'\033[0m'
        __COPYET_C_BOLD=$'\033[1m'
        __COPYET_C_DIM=$'\033[2m'
        __COPYET_C_RED=$'\033[31m'
        __COPYET_C_GREEN=$'\033[32m'
        __COPYET_C_YELLOW=$'\033[33m'
        __COPYET_C_BLUE=$'\033[34m'
        __COPYET_C_MAGENTA=$'\033[35m'
        __COPYET_C_CYAN=$'\033[36m'
    else
        __COPYET_C_RESET=""
        __COPYET_C_BOLD=""
        __COPYET_C_DIM=""
        __COPYET_C_RED=""
        __COPYET_C_GREEN=""
        __COPYET_C_YELLOW=""
        __COPYET_C_BLUE=""
        __COPYET_C_MAGENTA=""
        __COPYET_C_CYAN=""
    fi
}

__copyet_ui_type_color() {
    local t="${1:-}"
    case "$t" in
        conda|mamba|micromamba) printf '%s' "${__COPYET_C_GREEN:-}" ;;
        venv)                   printf '%s' "${__COPYET_C_CYAN:-}" ;;
        apptainer|singularity)  printf '%s' "${__COPYET_C_MAGENTA:-}" ;;
        *)                      printf '%s' "${__COPYET_C_RED:-}" ;;
    esac
}

__copyet_ui_type_text() {
    local t="${1:-unknown}"
    local col=""
    col="$(__copyet_ui_type_color "$t")"
    printf '%s%s%s' "$col" "$t" "${__COPYET_C_RESET:-}"
}

__copyet_ui_type_badge() {
    local t="${1:-unknown}"
    local col=""
    col="$(__copyet_ui_type_color "$t")"
    printf '%s[%s]%s' "$col" "$t" "${__COPYET_C_RESET:-}"
}

# Highlights a trailing runtime badge such as "[conda]", "[venv]", "[apptainer]".
__copyet_ui_style_trailing_badge() {
    local text="$1"
    if [[ "$text" =~ ^(.*)\[(conda|mamba|micromamba|venv|apptainer|singularity)\]$ ]]; then
        printf '%s%s' "${BASH_REMATCH[1]}" "$(__copyet_ui_type_badge "${BASH_REMATCH[2]}")"
    else
        printf '%s' "$text"
    fi
}

__copyet_ui_header() {
    local title="$1"
    printf '| %s%s%s\n' "${__COPYET_C_BOLD:-}" "$title" "${__COPYET_C_RESET:-}"
}

__copyet_ui_kv() {
    local key="$1"
    local val="$2"
    local width="${3:-13}"
    printf '| %-*s : %s\n' "$width" "$key" "$val"
}

__COPYET_UI_MAX_WIDTH=72

# Prints a message word-wrapped at __COPYET_UI_MAX_WIDTH total columns.
# Never breaks inside a single token (keeps long file paths/URIs copy-pasteable).
# Args: first_prefix cont_prefix prefix_width msg [fd]
__copyet_ui_wrap_emit() {
    local first_prefix="$1"
    local cont_prefix="$2"
    local prefix_width="$3"
    local text="$4"
    local fd="${5:-1}"
    local max_width="${__COPYET_UI_MAX_WIDTH:-72}"
    local max_body=$(( max_width - prefix_width ))
    [ "$max_body" -lt 20 ] && max_body=20

    local text_vlen=0
    if [[ "$text" == *$'\033'* ]]; then
        text_vlen="$(__copyet_ui_visible_len "$text")"
    else
        text_vlen="${#text}"
    fi

    if [ "$text_vlen" -le "$max_body" ]; then
        if [ "$fd" = "2" ]; then
            printf '%s%s\n' "$first_prefix" "$text" >&2
        else
            printf '%s%s\n' "$first_prefix" "$text"
        fi
        return 0
    fi

    # Keep compact "Short label: /path/to/file" confirmations on one line when
    # the only reason they exceed max_body is a single trailing path token.
    if [[ "$text" == *": "* ]]; then
        local lbl="${text%%: *}"
        local val="${text#*: }"
        if [ "${#lbl}" -le 32 ] && [[ "$val" != *" "* ]] && \
           [[ "$val" == /* || "$val" == ~/* || "$val" == "'/"* || "$val" == "'~/"* ]]; then
            if [ "$fd" = "2" ]; then
                printf '%s%s\n' "$first_prefix" "$text" >&2
            else
                printf '%s%s\n' "$first_prefix" "$text"
            fi
            return 0
        fi
    fi

    local line="" line_len=0 word="" word_len=0 rest="$text" first_line=1
    local cur_prefix="$first_prefix"
    while [ -n "$rest" ]; do
        if [[ "$rest" == *" "* ]]; then
            word="${rest%% *}"
            rest="${rest#* }"
        else
            word="$rest"
            rest=""
        fi

        [ -z "$word" ] && continue

        if [[ "$word" == *$'\033'* ]]; then
            word_len="$(__copyet_ui_visible_len "$word")"
        else
            word_len="${#word}"
        fi

        if [ "$line_len" -eq 0 ]; then
            line="$word"
            line_len="$word_len"
        elif [ $(( line_len + 1 + word_len )) -le "$max_body" ]; then
            line="${line} ${word}"
            line_len=$(( line_len + 1 + word_len ))
        else
            if [ "$fd" = "2" ]; then
                printf '%s%s\n' "$cur_prefix" "$line" >&2
            else
                printf '%s%s\n' "$cur_prefix" "$line"
            fi
            first_line=0
            cur_prefix="$cont_prefix"
            line="$word"
            line_len="$word_len"
        fi
    done

    if [ -n "$line" ] || [ "$first_line" -eq 1 ]; then
        if [ "$fd" = "2" ]; then
            printf '%s%s\n' "$cur_prefix" "$line" >&2
        else
            printf '%s%s\n' "$cur_prefix" "$line"
        fi
    fi
}

__copyet_ui_info() {
    local msg="$1"
    if [[ "$msg" =~ ^(\([0-9]+\)|\([a-zA-Z]\))([[:space:]].*)$ ]]; then
        printf '| %s%s%s%s%s\n' \
            "${__COPYET_C_BOLD:-}" "${__COPYET_C_CYAN:-}" \
            "${BASH_REMATCH[1]}" "${__COPYET_C_RESET:-}" \
            "${BASH_REMATCH[2]}"
        return 0
    fi
    if [[ "$msg" =~ ^([[:space:]]+)(\[[0-9]+\])([[:space:]].*)$ ]]; then
        printf '| %s%s%s%s%s%s\n' \
            "${BASH_REMATCH[1]}" \
            "${__COPYET_C_BOLD:-}" "${__COPYET_C_CYAN:-}" \
            "${BASH_REMATCH[2]}" "${__COPYET_C_RESET:-}" \
            "${BASH_REMATCH[3]}"
        return 0
    fi
    case "$msg" in
        " "*|"("*|"[DRY] "*|"Running: "*|"export "*|*$'\n'*)
            printf '| %s\n' "$msg"
            ;;
        *)
            __copyet_ui_wrap_emit '| ' '| ' 2 "$msg" 1
            ;;
    esac
}

__copyet_ui_ok() {
    local msg="$1"
    __copyet_ui_wrap_emit "| ${__COPYET_C_GREEN:-}[OK]${__COPYET_C_RESET:-} " '|      ' 7 "$msg" 1
}

__copyet_ui_warn() {
    local msg="$1"
    __copyet_ui_wrap_emit "| ${__COPYET_C_YELLOW:-}[WARN]${__COPYET_C_RESET:-} " '|        ' 9 "$msg" 2
}

__copyet_ui_err() {
    local msg="$1"
    __copyet_ui_wrap_emit "| ${__COPYET_C_RED:-}[ERR]${__COPYET_C_RESET:-} " '|       ' 8 "$msg" 2
}

__copyet_ui_section() {
    local title="$1"
    local subtitle="${2:-}"

    if [ -n "$subtitle" ]; then
        printf -- '--- %s%s%s %s(%s)%s\n' \
            "${__COPYET_C_BOLD:-}" "$title" "${__COPYET_C_RESET:-}" \
            "${__COPYET_C_DIM:-}" "$subtitle" "${__COPYET_C_RESET:-}"
    else
        printf -- '--- %s%s%s\n' \
            "${__COPYET_C_BOLD:-}" "$title" "${__COPYET_C_RESET:-}"
    fi
}

__copyet_ui_prompt() {
    local text="$1"
    printf '%s%s%s%s' "${__COPYET_C_BOLD:-}" "${__COPYET_C_CYAN:-}" "$text" "${__COPYET_C_RESET:-}"
}

# Reads a line into caller variable name via printf -v.
# When enable_readline=1 on an interactive TTY, enables Readline (<TAB> paths + arrows).
# Returns 0 on input, 1 on EOF/error, 130 if interrupted (Ctrl-C / SIGTERM).
__copyet_ui_read() {
    local __ui_out="$1"
    local __ui_prompt="$2"
    local __ui_rl="${3:-0}"
    local __ui_reply="" __ui_rc=0

    if __copyet_ui_was_interrupted; then
        return 130
    fi

    __COPYET_UI_IN_READ=1
    if [ "$__ui_rl" -eq 1 ] && [ -t 0 ]; then
        local __ui_rl_prompt="$__ui_prompt"
        if [ -n "${__COPYET_C_CYAN:-}" ]; then
            __ui_rl_prompt=$'\001'"${__COPYET_C_BOLD}${__COPYET_C_CYAN}"$'\002'"${__ui_prompt}"$'\001'"${__COPYET_C_RESET}"$'\002'
        fi
        IFS= read -er -p "$__ui_rl_prompt" __ui_reply || __ui_rc=$?
    else
        __copyet_ui_prompt "$__ui_prompt"
        IFS= read -r __ui_reply || __ui_rc=$?
    fi
    __COPYET_UI_IN_READ=0

    if __copyet_ui_was_interrupted; then
        return 130
    fi
    if [ "$__ui_rc" -ne 0 ]; then
        return 1
    fi

    printf -v "$__ui_out" '%s' "$__ui_reply"
    return 0
}

__copyet_ui_visible_len() {
    local s="$1"
    local plain=""
    plain="$(printf '%s' "$s" | sed $'s/\033\\[[0-9;]*m//g')"
    printf '%d' "${#plain}"
}

# Prints a compact bordered card:
#   | <title> --------------------------------------
#   | <line 1>                                     |
#   ------------------------------------------------
__copyet_ui_box() {
    local title="$1"
    shift
    local lines=("$@")
    local min_inner=52
    local max_len="$min_inner"
    local title_vlen=0
    title_vlen="$(__copyet_ui_visible_len "$title")"
    local title_min=$(( title_vlen + 6 ))
    local line="" vlen=0 pad=0 dashes=0 border=""

    if [ "$title_min" -gt "$max_len" ]; then
        max_len="$title_min"
    fi

    if [ "${#lines[@]}" -gt 0 ]; then
        for line in "${lines[@]}"; do
            vlen="$(__copyet_ui_visible_len "$line")"
            if [ "$vlen" -gt "$max_len" ]; then
                max_len="$vlen"
            fi
        done
    fi

    # Total width = "| " (2) + max_len + " |" (2) = max_len + 4
    local total_width=$(( max_len + 4 ))
    # Top line = "| " (2) + title + " " (1) + dashes
    dashes=$(( total_width - title_vlen - 3 ))
    [ "$dashes" -lt 3 ] && dashes=3
    printf -v border '%*s' "$dashes" ''
    border="${border// /-}"
    printf '| %s%s%s %s\n' "${__COPYET_C_BOLD:-}" "$title" "${__COPYET_C_RESET:-}" "$border"

    if [ "${#lines[@]}" -gt 0 ]; then
        for line in "${lines[@]}"; do
            vlen="$(__copyet_ui_visible_len "$line")"
            pad=$(( max_len - vlen ))
            [ "$pad" -lt 0 ] && pad=0
            printf '| %s%*s |\n' "$line" "$pad" ''
        done
    fi

    printf -v border '%*s' "$total_width" ''
    border="${border// /-}"
    printf '%s\n' "$border"
}

__copyet_ui_confirm() {
    local prompt="$1"
    local default_ans="${2:-n}"
    local hint="[y/N]"
    local reply=""

    if [ "$default_ans" = "y" ] || [ "$default_ans" = "Y" ]; then
        hint="[Y/n]"
    fi

    if ! __copyet_ui_read reply "${prompt} ${hint}: " 0; then
        return 1
    fi

    if [ -z "$reply" ]; then
        reply="$default_ans"
    fi

    case "$reply" in
        y|Y|yes|YES|Yes)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# --- Alt-Screen (ATM Mode), Breadcrumbs & Navigation Chrome ---

__copyet_ui_restore_trap() {
    local sig="$1"
    local saved="$2"
    local body=""

    if [ -z "$saved" ]; then
        trap - "$sig"
        return 0
    fi

    # Format emitted by `trap -p <sig>` is: trap -- '<cmd>' SIG<SIG>
    body="${saved#trap -- \'}"
    body="${body%\' SIG*}"
    body="${body//\'\\\'\'/\'}"
    trap -- "$body" "$sig"
}

__copyet_ui_alt_supported() {
    if [ "${COPYET_NO_ALTSCREEN:-0}" = "1" ]; then
        return 1
    fi
    if [ "${__COPYET_UI_COLOR_ON:-0}" -ne 1 ]; then
        return 1
    fi
    if [ -t 0 ] && [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
        return 0
    fi
    return 1
}

__copyet_ui_alt_on_signal() {
    __COPYET_UI_ALT_INTERRUPTED=1
    if [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 1 ]; then
        printf '\033[?1049l'
        __COPYET_UI_ALT_ACTIVE=0
    elif [ -t 1 ]; then
        printf '\n'
    fi
}

# Enters Alt-screen (when TTY + color supported) and installs INT/TERM cleanup traps.
# Safe to call in Scroll mode too: installs INT/TERM traps without emitting escapes.
__copyet_ui_alt_enter() {
    local depth="${__COPYET_UI_ALT_DEPTH:-0}"
    __COPYET_UI_ALT_DEPTH=$((depth + 1))

    if [ "$depth" -eq 0 ]; then
        __COPYET_UI_ALT_INTERRUPTED=0
        __COPYET_UI_IN_READ=0
        __COPYET_UI_ALT_SAVED_INT="$(trap -p INT || true)"
        __COPYET_UI_ALT_SAVED_TERM="$(trap -p TERM || true)"
        trap 'if [ "${__COPYET_UI_IN_READ:-0}" -eq 1 ]; then __COPYET_UI_IN_READ=0; __copyet_ui_alt_on_signal; return 130; else __copyet_ui_alt_on_signal; fi' INT TERM
        if __copyet_ui_alt_supported; then
            __COPYET_UI_ALT_WANTED=1
            __COPYET_UI_ALT_ACTIVE=1
            printf '\033[?1049h\033[2J\033[H'
        else
            __COPYET_UI_ALT_WANTED=0
            __COPYET_UI_ALT_ACTIVE=0
        fi
    fi
    return 0
}

# Temporarily exits Alt-screen before launching external tools ($EDITOR, conda, apptainer).
__copyet_ui_alt_pause() {
    if [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 1 ]; then
        printf '\033[?1049l'
        __COPYET_UI_ALT_ACTIVE=0
    fi
    return 0
}

# Resumes Alt-screen after an external tool returns.
__copyet_ui_alt_resume() {
    if [ "${__COPYET_UI_ALT_WANTED:-0}" -eq 1 ] && [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 0 ] \
        && [ "${__COPYET_UI_ALT_INTERRUPTED:-0}" -eq 0 ]; then
        __COPYET_UI_ALT_ACTIVE=1
        printf '\033[?1049h\033[2J\033[H'
    fi
    return 0
}

# Exits Alt-screen (if active), restores caller traps, and cleans tracking state.
__copyet_ui_alt_leave() {
    local depth="${__COPYET_UI_ALT_DEPTH:-0}"
    if [ "$depth" -gt 1 ]; then
        __COPYET_UI_ALT_DEPTH=$((depth - 1))
        return 0
    fi

    if [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 1 ]; then
        printf '\033[?1049l'
        __COPYET_UI_ALT_ACTIVE=0
    fi
    if [ "$depth" -eq 1 ]; then
        __copyet_ui_restore_trap INT "${__COPYET_UI_ALT_SAVED_INT:-}"
        __copyet_ui_restore_trap TERM "${__COPYET_UI_ALT_SAVED_TERM:-}"
    fi
    __COPYET_UI_ALT_DEPTH=0
    __COPYET_UI_ALT_WANTED=0
    __COPYET_UI_IN_READ=0
    unset __COPYET_UI_ALT_SAVED_INT __COPYET_UI_ALT_SAVED_TERM
    return 0
}

__copyet_ui_was_interrupted() {
    [ "${__COPYET_UI_ALT_INTERRUPTED:-0}" -eq 1 ]
}

__copyet_ui_clear_interrupted() {
    __COPYET_UI_ALT_INTERRUPTED=0
}

# Prints a single-line breadcrumb path: `| Path: pyet create > Global > ...`
__copyet_ui_breadcrumb() {
    local trail="$1"
    printf '| %sPath:%s %s\n' "${__COPYET_C_DIM:-}" "${__COPYET_C_RESET:-}" "$trail"
}

__copyet_ui_summary_rule() {
    printf '|----------------------------------------------------------------------\n'
}

# Renders the standard top-of-screen chrome for interactive flows:
#   - In Alt-screen: clears screen, draws splash card, breadcrumb, and optional summary lines.
#   - In Scroll mode: draws splash card once (caller tracks splash_shown), then breadcrumb + summary.
# Args: show_splash(0|1) title sub1 sub2 breadcrumb [summary_lines...]
__copyet_ui_screen_header() {
    local show_splash="$1"
    local title="$2"
    local sub1="$3"
    local sub2="$4"
    local breadcrumb="$5"
    shift 5
    local summary_lines=("$@")
    local sline=""

    if [ "${__COPYET_UI_ALT_ACTIVE:-0}" -eq 1 ]; then
        printf '\033[2J\033[H'
        if [ -n "$sub2" ]; then
            __copyet_ui_box "$title" "$sub1" "$sub2"
        elif [ -n "$sub1" ]; then
            __copyet_ui_box "$title" "$sub1"
        else
            __copyet_ui_box "$title"
        fi
    else
        if [ "$show_splash" -eq 1 ]; then
            if [ -n "$sub2" ]; then
                __copyet_ui_box "$title" "$sub1" "$sub2"
            elif [ -n "$sub1" ]; then
                __copyet_ui_box "$title" "$sub1"
            else
                __copyet_ui_box "$title"
            fi
        fi
        printf '\n'
    fi

    if [ -n "$breadcrumb" ]; then
        __copyet_ui_breadcrumb "$breadcrumb"
    fi

    if [ "${#summary_lines[@]}" -gt 0 ]; then
        printf '|\n'
        for sline in "${summary_lines[@]}"; do
            printf '| %s\n' "$sline"
        done
        __copyet_ui_summary_rule
    fi
}

# Prints unified navigation line:
#   mode="top" -> `| (0) Exit`
#   mode="sub" -> `| (0) Back   (Ctrl-C) Cancel` [+ optional extra hint]
__copyet_ui_nav_line() {
    local mode="${1:-sub}"
    local extra="${2:-}"
    local cb="${__COPYET_C_BOLD:-}${__COPYET_C_CYAN:-}"
    local cr="${__COPYET_C_RESET:-}"
    local cd="${__COPYET_C_DIM:-}"

    if [ "$mode" = "top" ]; then
        if [ -n "$extra" ]; then
            printf '| %s(0)%s Exit   %s%s%s\n' "$cb" "$cr" "$cd" "$extra" "$cr"
        else
            printf '| %s(0)%s Exit\n' "$cb" "$cr"
        fi
    else
        if [ -n "$extra" ]; then
            printf '| %s(0)%s Back   %s(Ctrl-C)%s Cancel   %s%s%s\n' "$cb" "$cr" "$cb" "$cr" "$cd" "$extra" "$cr"
        else
            printf '| %s(0)%s Back   %s(Ctrl-C)%s Cancel\n' "$cb" "$cr" "$cb" "$cr"
        fi
    fi
}
