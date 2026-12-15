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

__copyet_ui_confirm() {
    local prompt="$1"
    local default_ans="${2:-n}"
    local hint="[y/N]"
    local reply=""

    if [ "$default_ans" = "y" ] || [ "$default_ans" = "Y" ]; then
        hint="[Y/n]"
    fi

    printf '%s %s: ' "$prompt" "$hint"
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
