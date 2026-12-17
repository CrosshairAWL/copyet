# shellcheck shell=bash
# Declarative .copyet INI module parser, validator, tokenizer, and atomic writer.
# Never sources or evals module files. Safe under caller set -u.

# --- Internal String & Tokenizer Helpers ---

__copyet_mod_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

__copyet_mod_expand_val() {
    local val="$1"
    local env_path="${2:-}"
    local home_val="${HOME:-}"

    val="${val//\$\{HOME\}/$home_val}"
    val="${val//\$HOME/$home_val}"
    if [ -n "$env_path" ]; then
        val="${val//\$\{COPYET_ENV_PATH\}/$env_path}"
        val="${val//\$COPYET_ENV_PATH/$env_path}"
    fi
    printf '%s' "$val"
}

__copyet_mod_expand_path() {
    local val="$1"
    local home_val="${HOME:-}"

    val="${val//\$\{HOME\}/$home_val}"
    val="${val//\$HOME/$home_val}"
    if [ "$val" = "~" ]; then
        val="$home_val"
    elif [[ "$val" == \~/* ]]; then
        val="${home_val}/${val#\~/}"
    fi
    printf '%s' "$val"
}

# Quote-aware Pure Bash tokenizer for [flags] lines and COPYET_CONTAINER_FLAGS.
# Populates global array __COPYET_TOKENS. Never uses eval or command substitution.
# Returns 1 on unterminated quote.
__copyet_tokenize_flags() {
    local input="$1"
    local len="${#input}"
    local i=0
    local ch="" next_ch=""
    local quote=""
    local cur=""
    local in_token=0

    __COPYET_TOKENS=()

    while [ "$i" -lt "$len" ]; do
        ch="${input:i:1}"

        if [ -n "$quote" ]; then
            if [ "$ch" = "$quote" ]; then
                quote=""
            elif [ "$quote" = '"' ] && [ "$ch" = "\\" ] && [ $((i + 1)) -lt "$len" ]; then
                next_ch="${input:i+1:1}"
                if [ "$next_ch" = '"' ] || [ "$next_ch" = "\\" ]; then
                    cur="${cur}${next_ch}"
                    i=$((i + 1))
                else
                    cur="${cur}${ch}"
                fi
            else
                cur="${cur}${ch}"
            fi
        else
            case "$ch" in
                "'"|'"')
                    quote="$ch"
                    in_token=1
                    ;;
                "\\")
                    if [ $((i + 1)) -lt "$len" ]; then
                        i=$((i + 1))
                        cur="${cur}${input:i:1}"
                        in_token=1
                    else
                        cur="${cur}\\"
                        in_token=1
                    fi
                    ;;
                ' '|$'\t'|$'\n'|$'\r')
                    if [ "$in_token" -eq 1 ]; then
                        __COPYET_TOKENS+=("$cur")
                        cur=""
                        in_token=0
                    fi
                    ;;
                *)
                    cur="${cur}${ch}"
                    in_token=1
                    ;;
            esac
        fi

        i=$((i + 1))
    done

    if [ -n "$quote" ]; then
        __COPYET_TOKENS=()
        return 1
    fi

    if [ "$in_token" -eq 1 ]; then
        __COPYET_TOKENS+=("$cur")
    fi

    return 0
}

# --- Identifier Validation ---

__copyet_mod_validate_segment() {
    local seg="$1"
    local is_version="${2:-0}"

    if [ -z "$seg" ]; then
        return 1
    fi
    if [ "$seg" = "." ] || [ "$seg" = ".." ] || [[ "$seg" == *".."* ]]; then
        return 1
    fi
    if [ "${seg:0:1}" = "-" ]; then
        return 1
    fi
    if [[ ! "$seg" =~ ^[a-zA-Z0-9._+-]+$ ]]; then
        return 1
    fi
    if [ "$is_version" -eq 1 ] && [ "$seg" = "default" ]; then
        return 1
    fi
    return 0
}

# Validates <name> or <name>/<version>.
# Pass check_reserved=1 (for create/manage) to reject built-in CLI subcommands.
__copyet_mod_validate_id() {
    local mod_id="$1"
    local check_reserved="${2:-0}"
    local name="" ver=""

    if [ -z "$mod_id" ]; then
        return 1
    fi

    case "$mod_id" in
        */*/*)
            return 1
            ;;
        */*)
            name="${mod_id%%/*}"
            ver="${mod_id#*/}"
            __copyet_mod_validate_segment "$name" 0 || return 1
            __copyet_mod_validate_segment "$ver" 1 || return 1
            ;;
        *)
            name="$mod_id"
            __copyet_mod_validate_segment "$name" 0 || return 1
            ;;
    esac

    if [ "$check_reserved" -eq 1 ]; then
        if declare -F __copyet_is_reserved_command >/dev/null 2>&1; then
            if __copyet_is_reserved_command "$name"; then
                return 1
            fi
        fi
    fi

    return 0
}

# Returns a concise, human-friendly reason why a category or module name is invalid.
# Usage: __copyet_mod_invalid_reason <value> <category|module>
__copyet_mod_invalid_reason() {
    local val="$1"
    local kind="${2:-module}"

    if [ -z "$val" ]; then
        printf 'cannot be empty'
        return 0
    fi

    if [[ "$val" =~ [[:space:]] ]]; then
        if [ "$kind" = "category" ]; then
            printf 'no spaces allowed (use one word, e.g., ai-ml or bio_tools)'
        else
            printf 'no spaces allowed (e.g., myenv or app/1.0)'
        fi
        return 0
    fi

    if [ "$kind" = "category" ]; then
        case "$val" in
            */*)
                printf "cannot contain '/' (enter a single folder name, e.g., ai-ml)"
                return 0
                ;;
            .|..|*..*)
                printf "cannot contain '..'"
                return 0
                ;;
            -*)
                printf "cannot start with '-'"
                return 0
                ;;
            *)
                printf "only letters, numbers, '.', '_', '+', and '-' are allowed (e.g., ai-ml)"
                return 0
                ;;
        esac
    fi

    # Module ID (<name> or <name>/<version>)
    case "$val" in
        */*/*)
            printf "too many '/' separators (use <name> or <name>/<version>)"
            return 0
            ;;
        /*|*/)
            printf "cannot start or end with '/' (use <name> or <name>/<version>)"
            return 0
            ;;
    esac

    local name="$val" ver=""
    if [[ "$val" == */* ]]; then
        name="${val%%/*}"
        ver="${val#*/}"
    fi

    if [ "$name" = "." ] || [ "$name" = ".." ] || [[ "$name" == *".."* ]] \
        || [ "$ver" = "." ] || [ "$ver" = ".." ] || [[ "$ver" == *".."* ]]; then
        printf "cannot contain '..'"
        return 0
    fi
    if [ "${name:0:1}" = "-" ] || { [ -n "$ver" ] && [ "${ver:0:1}" = "-" ]; }; then
        printf "cannot start with '-'"
        return 0
    fi
    if [ -n "$ver" ] && [ "$ver" = "default" ]; then
        printf "version cannot be 'default' (reserved for default symlink)"
        return 0
    fi
    if declare -F __copyet_is_reserved_command >/dev/null 2>&1 && __copyet_is_reserved_command "$name"; then
        printf "'%s' is a reserved CLI command name" "$name"
        return 0
    fi

    printf "only letters, numbers, '.', '_', '+', '-', and one '/' are allowed"
    return 0
}

# --- Module Data State & Parsing ---

__copyet_mod_reset() {
    __COPYET_MOD_FILE=""
    __COPYET_MOD_SCHEMA=""
    __COPYET_MOD_TYPE=""
    __COPYET_MOD_TAGS=""
    __COPYET_MOD_TAGS_ARR=()
    __COPYET_MOD_PROVIDER=""
    __COPYET_MOD_SOURCE=""
    __COPYET_MOD_MANAGER=""
    __COPYET_MOD_ENV_PATH=""
    __COPYET_MOD_ENV_PATH_RAW=""
    __COPYET_MOD_DEPS_LMOD=()
    __COPYET_MOD_DEPS_PATH_PREPEND=()
    __COPYET_MOD_DEPS_PATH_APPEND=()
    __COPYET_MOD_ENV_KEYS=()
    __COPYET_MOD_ENV_VALS=()
    __COPYET_MOD_ENV_RAW_VALS=()
    __COPYET_MOD_FLAGS_LINES=()
    __COPYET_MOD_FLAGS_TOKENS=()
    __COPYET_MOD_INFO=""
    __COPYET_MOD_ERROR=""
}

__copyet_mod_parse_tags() {
    local raw_tags="$1"
    local item trimmed
    local parts=()
    local cleaned=()

    __COPYET_MOD_TAGS_ARR=()
    __COPYET_MOD_TAGS=""

    if [ -z "$raw_tags" ]; then
        return 0
    fi

    IFS=',' read -r -a parts <<< "$raw_tags"
    if [ "${#parts[@]}" -gt 0 ]; then
        for item in "${parts[@]}"; do
            trimmed="$(__copyet_mod_trim "$item")"
            if [ -n "$trimmed" ]; then
                __COPYET_MOD_TAGS_ARR+=("$trimmed")
                cleaned+=("$trimmed")
            fi
        done
    fi

    if [ "${#cleaned[@]}" -gt 0 ]; then
        local joined=""
        for item in "${cleaned[@]}"; do
            if [ -z "$joined" ]; then
                joined="$item"
            else
                joined="${joined}, ${item}"
            fi
        done
        __COPYET_MOD_TAGS="$joined"
    fi
}

__copyet_mod_strip_inline_comment() {
    local val="$1"
    # Strip trailing "# ..." only when preceded by whitespace
    val="${val%%[[:space:]]#*}"
    __copyet_mod_trim "$val"
}

# Fast metadata-only reader for `pyet list` (reads only [meta]).
# Populates __COPYET_META_SCHEMA, __COPYET_META_TYPE, __COPYET_META_TAGS, __COPYET_META_TAGS_ARR.
__copyet_mod_read_meta() {
    local file="$1"
    local line trimmed section="" key val

    __COPYET_META_SCHEMA=""
    __COPYET_META_TYPE=""
    __COPYET_META_TAGS=""
    __COPYET_META_TAGS_ARR=()

    [ -r "$file" ] || return 1

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        trimmed="$(__copyet_mod_trim "$line")"
        [ -n "$trimmed" ] || continue
        case "$trimmed" in
            \#*) continue ;;
            \[*\])
                section="${trimmed#\[}"
                section="${section%\]}"
                section="$(__copyet_mod_trim "$section")"
                if [ "$section" != "meta" ] && [ -n "$__COPYET_META_TYPE" ]; then
                    break
                fi
                continue
                ;;
        esac

        if [ "$section" = "meta" ]; then
            case "$trimmed" in
                *=*)
                    key="$(__copyet_mod_trim "${trimmed%%=*}")"
                    val="$(__copyet_mod_strip_inline_comment "${trimmed#*=}")"
                    case "$key" in
                        schema) __COPYET_META_SCHEMA="$val" ;;
                        type)   __COPYET_META_TYPE="$val" ;;
                        tags)   __COPYET_META_TAGS="$val" ;;
                    esac
                    ;;
            esac
        fi
    done < "$file"

    if [ -n "$__COPYET_META_TAGS" ]; then
        local parts=() item t
        IFS=',' read -r -a parts <<< "$__COPYET_META_TAGS"
        if [ "${#parts[@]}" -gt 0 ]; then
            for item in "${parts[@]}"; do
                t="$(__copyet_mod_trim "$item")"
                if [ -n "$t" ]; then
                    __COPYET_META_TAGS_ARR+=("$t")
                fi
            done
        fi
    fi

    return 0
}

# Full .copyet parser. Populates __COPYET_MOD_* globals.
# Returns 0 on syntax success (call __copyet_mod_validate for schema checks).
__copyet_mod_read() {
    local file="$1"
    local line trimmed section="" key val line_no=0
    local info_lines=()

    __copyet_mod_reset
    __COPYET_MOD_FILE="$file"

    if [ ! -r "$file" ]; then
        __COPYET_MOD_ERROR="Module file not readable: $file"
        return 1
    fi

    while IFS= read -r line || [ -n "$line" ]; do
        line_no=$((line_no + 1))
        line="${line%$'\r'}"
        trimmed="$(__copyet_mod_trim "$line")"

        # Section headers switch sections (including from [info])
        if [[ "$trimmed" =~ ^\[([a-zA-Z0-9_-]+)\]$ ]]; then
            section="${BASH_REMATCH[1]}"
            continue
        fi

        if [ "$section" = "info" ]; then
            info_lines+=("$line")
            continue
        fi

        [ -n "$trimmed" ] || continue
        case "$trimmed" in
            \#*) continue ;;
        esac

        if [ "$section" = "flags" ]; then
            __COPYET_MOD_FLAGS_LINES+=("$trimmed")
            if ! __copyet_tokenize_flags "$trimmed"; then
                __COPYET_MOD_ERROR="${file}:${line_no}: unterminated quote in [flags]"
                return 1
            fi
            if [ "${#__COPYET_TOKENS[@]}" -gt 0 ]; then
                __COPYET_MOD_FLAGS_TOKENS+=("${__COPYET_TOKENS[@]}")
            fi
            continue
        fi

        case "$trimmed" in
            *=*)
                key="$(__copyet_mod_trim "${trimmed%%=*}")"
                val="$(__copyet_mod_trim "${trimmed#*=}")"
                ;;
            *)
                __COPYET_MOD_ERROR="${file}:${line_no}: expected 'key = value' under [${section:-root}]"
                return 1
                ;;
        esac

        case "$section" in
            meta)
                val="$(__copyet_mod_strip_inline_comment "$val")"
                case "$key" in
                    schema) __COPYET_MOD_SCHEMA="$val" ;;
                    type)   __COPYET_MOD_TYPE="$val" ;;
                    tags)   __copyet_mod_parse_tags "$val" ;;
                    *)
                        __COPYET_MOD_ERROR="${file}:${line_no}: unknown key '$key' in [meta]"
                        return 1
                        ;;
                esac
                ;;
            runtime)
                val="$(__copyet_mod_strip_inline_comment "$val")"
                case "$key" in
                    provider) __COPYET_MOD_PROVIDER="$val" ;;
                    source)   __COPYET_MOD_SOURCE="$val" ;;
                    manager)  __COPYET_MOD_MANAGER="$val" ;;
                    env_path)
                        __COPYET_MOD_ENV_PATH_RAW="$val"
                        __COPYET_MOD_ENV_PATH="$(__copyet_mod_expand_path "$val")"
                        ;;
                    *)
                        __COPYET_MOD_ERROR="${file}:${line_no}: unknown key '$key' in [runtime]"
                        return 1
                        ;;
                esac
                ;;
            deps)
                val="$(__copyet_mod_strip_inline_comment "$val")"
                case "$key" in
                    lmod)
                        [ -n "$val" ] && __COPYET_MOD_DEPS_LMOD+=("$val")
                        ;;
                    path_prepend)
                        [ -n "$val" ] && __COPYET_MOD_DEPS_PATH_PREPEND+=("$(__copyet_mod_expand_path "$val")")
                        ;;
                    path_append)
                        [ -n "$val" ] && __COPYET_MOD_DEPS_PATH_APPEND+=("$(__copyet_mod_expand_path "$val")")
                        ;;
                    *)
                        __COPYET_MOD_ERROR="${file}:${line_no}: unknown key '$key' in [deps]"
                        return 1
                        ;;
                esac
                ;;
            env)
                __COPYET_MOD_ENV_KEYS+=("$key")
                __COPYET_MOD_ENV_RAW_VALS+=("$val")
                ;;
            *)
                __COPYET_MOD_ERROR="${file}:${line_no}: key '$key' in unsupported section '[${section:-root}]'"
                return 1
                ;;
        esac
    done < "$file"

    # Expand [env] values after env_path is known (controlled $HOME and $COPYET_ENV_PATH only)
    local idx raw_v
    if [ "${#__COPYET_MOD_ENV_RAW_VALS[@]}" -gt 0 ]; then
        for idx in "${!__COPYET_MOD_ENV_RAW_VALS[@]}"; do
            raw_v="${__COPYET_MOD_ENV_RAW_VALS[$idx]}"
            __COPYET_MOD_ENV_VALS+=("$(__copyet_mod_expand_val "$raw_v" "$__COPYET_MOD_ENV_PATH")")
        done
    fi

    # Trim leading/trailing blank lines from [info]
    local start=0 end=$((${#info_lines[@]} - 1))
    while [ "$start" -le "$end" ] && [ -z "$(__copyet_mod_trim "${info_lines[$start]}")" ]; do
        start=$((start + 1))
    done
    while [ "$end" -ge "$start" ] && [ -z "$(__copyet_mod_trim "${info_lines[$end]}")" ]; do
        end=$((end - 1))
    done
    if [ "$start" -le "$end" ]; then
        local info_buf="" j
        for ((j = start; j <= end; j++)); do
            if [ "$j" -eq "$start" ]; then
                info_buf="${info_lines[$j]}"
            else
                info_buf="${info_buf}"$'\n'"${info_lines[$j]}"
            fi
        done
        __COPYET_MOD_INFO="$info_buf"
    fi

    return 0
}

# --- Schema Validation ---

__copyet_mod_validate() {
    __COPYET_MOD_ERROR=""

    if [ "${__COPYET_MOD_SCHEMA:-}" != "1" ]; then
        __COPYET_MOD_ERROR="Unsupported or missing [meta] schema='${__COPYET_MOD_SCHEMA:-}' (expected 1)"
        return 1
    fi

    case "${__COPYET_MOD_TYPE:-}" in
        conda|venv|apptainer)
            ;;
        *)
            __COPYET_MOD_ERROR="Unsupported or missing [meta] type='${__COPYET_MOD_TYPE:-}' (Phase 1: conda | venv | apptainer)"
            return 1
            ;;
    esac

    case "${__COPYET_MOD_PROVIDER:-}" in
        lmod|system|local|none)
            ;;
        *)
            __COPYET_MOD_ERROR="Invalid [runtime] provider='${__COPYET_MOD_PROVIDER:-}' (expected lmod | system | local | none)"
            return 1
            ;;
    esac

    if [ -z "${__COPYET_MOD_SOURCE:-}" ]; then
        __COPYET_MOD_ERROR="Missing [runtime] source"
        return 1
    fi

    case "${__COPYET_MOD_TYPE}" in
        conda)
            case "${__COPYET_MOD_MANAGER:-}" in
                conda|mamba|micromamba) ;;
                *)
                    __COPYET_MOD_ERROR="Invalid [runtime] manager='${__COPYET_MOD_MANAGER:-}' for type=conda"
                    return 1
                    ;;
            esac
            ;;
        venv)
            if [ "${__COPYET_MOD_MANAGER:-}" != "venv" ]; then
                __COPYET_MOD_ERROR="Invalid [runtime] manager='${__COPYET_MOD_MANAGER:-}' for type=venv (expected venv)"
                return 1
            fi
            ;;
        apptainer)
            case "${__COPYET_MOD_MANAGER:-}" in
                apptainer|singularity) ;;
                *)
                    __COPYET_MOD_ERROR="Invalid [runtime] manager='${__COPYET_MOD_MANAGER:-}' for type=apptainer"
                    return 1
                    ;;
            esac
            ;;
    esac

    if [ -z "${__COPYET_MOD_ENV_PATH:-}" ]; then
        __COPYET_MOD_ERROR="Missing [runtime] env_path"
        return 1
    fi

    local k
    if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
        for k in "${__COPYET_MOD_ENV_KEYS[@]}"; do
            if [[ ! "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
                __COPYET_MOD_ERROR="Invalid environment variable name in [env]: '$k'"
                return 1
            fi
        done
    fi

    return 0
}

# --- Atomic Writer ---

# Writes current __COPYET_MOD_* globals to target_file atomically.
__copyet_mod_write() {
    local target_file="$1"
    local parent_dir tmp_file item idx env_path_out

    __copyet_mod_validate || return 1

    parent_dir="$(dirname -- "$target_file")"
    if ! mkdir -p "$parent_dir" 2>/dev/null; then
        __COPYET_MOD_ERROR="Cannot create directory: $parent_dir"
        return 1
    fi

    if ! tmp_file="$(mktemp "${parent_dir}/.copyet.tmp.XXXXXX" 2>/dev/null)"; then
        __COPYET_MOD_ERROR="Cannot create temp file in: $parent_dir"
        return 1
    fi

    env_path_out="${__COPYET_MOD_ENV_PATH_RAW:-$__COPYET_MOD_ENV_PATH}"

    {
        printf '# copyet module file\n'
        printf '[meta]\n'
        printf 'schema = %s\n' "$__COPYET_MOD_SCHEMA"
        printf 'type = %s\n' "$__COPYET_MOD_TYPE"
        if [ -n "${__COPYET_MOD_TAGS:-}" ]; then
            printf 'tags = %s\n' "$__COPYET_MOD_TAGS"
        fi

        printf '\n[runtime]\n'
        printf 'provider = %s\n' "$__COPYET_MOD_PROVIDER"
        printf 'source = %s\n' "$__COPYET_MOD_SOURCE"
        printf 'manager = %s\n' "$__COPYET_MOD_MANAGER"
        printf 'env_path = %s\n' "$env_path_out"

        if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ] \
            || [ "${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}" -gt 0 ] \
            || [ "${#__COPYET_MOD_DEPS_PATH_APPEND[@]}" -gt 0 ]; then
            printf '\n[deps]\n'
            if [ "${#__COPYET_MOD_DEPS_LMOD[@]}" -gt 0 ]; then
                for item in "${__COPYET_MOD_DEPS_LMOD[@]}"; do
                    printf 'lmod = %s\n' "$item"
                done
            fi
            if [ "${#__COPYET_MOD_DEPS_PATH_PREPEND[@]}" -gt 0 ]; then
                for item in "${__COPYET_MOD_DEPS_PATH_PREPEND[@]}"; do
                    printf 'path_prepend = %s\n' "$item"
                done
            fi
            if [ "${#__COPYET_MOD_DEPS_PATH_APPEND[@]}" -gt 0 ]; then
                for item in "${__COPYET_MOD_DEPS_PATH_APPEND[@]}"; do
                    printf 'path_append = %s\n' "$item"
                done
            fi
        fi

        if [ "${#__COPYET_MOD_ENV_KEYS[@]}" -gt 0 ]; then
            printf '\n[env]\n'
            for idx in "${!__COPYET_MOD_ENV_KEYS[@]}"; do
                local out_val=""
                if [ "$idx" -lt "${#__COPYET_MOD_ENV_RAW_VALS[@]}" ]; then
                    out_val="${__COPYET_MOD_ENV_RAW_VALS[$idx]}"
                elif [ "$idx" -lt "${#__COPYET_MOD_ENV_VALS[@]}" ]; then
                    out_val="${__COPYET_MOD_ENV_VALS[$idx]}"
                fi
                printf '%s = %s\n' "${__COPYET_MOD_ENV_KEYS[$idx]}" "$out_val"
            done
        fi

        if [ "${#__COPYET_MOD_FLAGS_LINES[@]}" -gt 0 ]; then
            printf '\n[flags]\n'
            for item in "${__COPYET_MOD_FLAGS_LINES[@]}"; do
                printf '%s\n' "$item"
            done
        fi

        if [ -n "${__COPYET_MOD_INFO:-}" ]; then
            printf '\n[info]\n'
            printf '%s\n' "$__COPYET_MOD_INFO"
        fi
    } > "$tmp_file" || {
        rm -f -- "$tmp_file"
        __COPYET_MOD_ERROR="Failed writing temp file: $tmp_file"
        return 1
    }

    chmod 644 "$tmp_file" 2>/dev/null || true
    if ! mv -f -- "$tmp_file" "$target_file" 2>/dev/null; then
        rm -f -- "$tmp_file"
        __COPYET_MOD_ERROR="Failed moving temp file to: $target_file"
        return 1
    fi

    __COPYET_MOD_FILE="$target_file"
    return 0
}
