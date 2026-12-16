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

__copyet_ui_info() {
    local msg="$1"
    printf '| %s\n' "$msg"
}

__copyet_ui_ok() {
    local msg="$1"
    printf '| %s[OK]%s %s\n' "${__COPYET_C_GREEN:-}" "${__COPYET_C_RESET:-}" "$msg"
}

__copyet_ui_warn() {
    local msg="$1"
    printf '| %s[WARN]%s %s\n' "${__COPYET_C_YELLOW:-}" "${__COPYET_C_RESET:-}" "$msg" >&2
}

__copyet_ui_err() {
    local msg="$1"
    printf '| %s[ERR]%s %s\n' "${__COPYET_C_RED:-}" "${__COPYET_C_RESET:-}" "$msg" >&2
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
__copyet_ui_read() {
    local out_var="$1"
    local prompt_text="$2"
    local enable_readline="${3:-0}"
    local reply=""

    if [ "$enable_readline" -eq 1 ] && [ -t 0 ]; then
        local rl_prompt="$prompt_text"
        if [ -n "${__COPYET_C_CYAN:-}" ]; then
            rl_prompt=$'\001'"${__COPYET_C_BOLD}${__COPYET_C_CYAN}"$'\002'"${prompt_text}"$'\001'"${__COPYET_C_RESET}"$'\002'
        fi
        if ! IFS= read -er -p "$rl_prompt" reply; then
            return 1
        fi
    else
        __copyet_ui_prompt "$prompt_text"
        if ! IFS= read -r reply; then
            return 1
        fi
    fi

    printf -v "$out_var" '%s' "$reply"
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

    __copyet_ui_prompt "${prompt} ${hint}: "
    if ! IFS= read -r reply; then
        reply=""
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
